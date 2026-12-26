import AppKit
import ApplicationServices

@MainActor
final class LiveOverlay {
    private static let badgeSize: CGFloat = 30

    private let panel: NSPanel
    private let badge = NSView()
    private let icon = NSImageView()
    private var enabledManualAXForPIDs: Set<pid_t> = []
    private var lastRepositionTime: TimeInterval = 0
    private var pendingRecheck: Task<Void, Never>?

    init() {
        let size = Self.badgeSize
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        badge.wantsLayer = true
        badge.layer?.cornerRadius = size / 2
        badge.layer?.masksToBounds = true
        badge.layer?.backgroundColor = NSColor.systemBlue.cgColor

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        icon.image = NSImage(systemSymbolName: "mic", accessibilityDescription: "録音中")?
            .withSymbolConfiguration(symbolConfig)
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        panel.contentView = badge
    }

    func show(isRecording: Bool, accessibilityTrusted: Bool, forceReposition: Bool = false) {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let symbolName = accessibilityTrusted ? "mic" : "mic.slash"
        icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "録音中")?
            .withSymbolConfiguration(symbolConfig)
        if !accessibilityTrusted {
            badge.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else if isRecording {
            badge.layer?.backgroundColor = NSColor.systemBlue.cgColor
        } else {
            badge.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.65).cgColor
        }

        let now = ProcessInfo.processInfo.systemUptime
        if !panel.isVisible || forceReposition || now - lastRepositionTime > 0.25 {
            lastRepositionTime = now
            let foundCaret = positionNearCaret()
            if !foundCaret && accessibilityTrusted {
                scheduleCaretRecheck()
            }
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        pendingRecheck?.cancel()
        pendingRecheck = nil
        panel.orderOut(nil)
    }

    private func scheduleCaretRecheck() {
        pendingRecheck?.cancel()
        pendingRecheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, self.panel.isVisible else { return }
            _ = self.positionNearCaret()
        }
    }

    @discardableResult
    private func positionNearCaret() -> Bool {
        let size = Self.badgeSize
        let margin: CGFloat = 6

        if let caret = activeCaretAnchor() {
            let screen = NSScreen.screens.first { $0.frame.intersects(caret.rect) } ?? NSScreen.main
            let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            var x = caret.x - size / 2
            var y = caret.rect.minY - margin - size
            if y < bounds.minY + 4 {
                y = caret.rect.maxY + margin
            }
            x = max(bounds.minX + 4, min(bounds.maxX - size - 4, x))
            y = max(bounds.minY + 4, min(bounds.maxY - size - 4, y))
            panel.setFrame(NSRect(x: round(x), y: round(y), width: size, height: size), display: true)
            return caret.isExact
        }

        // Fallback near current pointer if the frontmost app exposes no AX geometry.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return false }
        let x = max(visible.minX + 8, min(visible.maxX - size - 8, mouse.x - size / 2))
        let y = max(visible.minY + 8, min(visible.maxY - size - 8, mouse.y - size - 14))
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size, height: size), display: true)
        return false
    }

    private struct CaretAnchor {
        let rect: NSRect
        let x: CGFloat
        let isExact: Bool
    }

    private func activeCaretAnchor() -> CaretAnchor? {
        guard AXIsProcessTrusted() else { return nil }

        let focusedElement = resolveFocusedElement()
        guard let element = focusedElement else { return nil }

        // 1. WebKit / Chromium / Electron text marker range (Safari, Chrome, Antigravity, VS Code, Notion, Slack)
        if let rect = textMarkerCaretRect(for: element), let flipped = flipFromQuartz(rect) {
            let x = rect.width <= 4 ? flipped.midX : flipped.maxX
            return CaretAnchor(rect: flipped, x: x, isExact: true)
        }

        // 2. Standard AXSelectedTextRange bounds (AppKit apps + many Electron inputs)
        if let (rect, useRightEdge) = textRangeCaretRect(for: element), let flipped = flipFromQuartz(rect) {
            let x = useRightEdge ? flipped.maxX : (rect.width <= 4 ? flipped.midX : flipped.maxX)
            return CaretAnchor(rect: flipped, x: x, isExact: true)
        }

        // 3. Fallback: focused input box top-left (e.g., empty text field before caret bounds populate)
        if let frame = elementFrame(element), let flipped = flipFromQuartz(frame) {
            let lineHeight = min(frame.height, 26)
            let approxCaret = NSRect(x: flipped.minX + 16, y: flipped.maxY - lineHeight - 6, width: 2, height: lineHeight)
            return CaretAnchor(rect: approxCaret, x: approxCaret.midX, isExact: false)
        }

        return nil
    }

    private func resolveFocusedElement() -> AXUIElement? {
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.bundleIdentifier != Bundle.main.bundleIdentifier
        {
            let pid = frontApp.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)
            if !enabledManualAXForPIDs.contains(pid) {
                // Opt in to Chromium/Electron accessibility tree so text carets are exposed.
                AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                enabledManualAXForPIDs.insert(pid)
            }
            var focusedObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
               let focusedObj
            {
                return (focusedObj as! AXUIElement)
            }
        }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
              let focusedObj
        else { return nil }
        return (focusedObj as! AXUIElement)
    }

    private func textMarkerCaretRect(for element: AXUIElement) -> CGRect? {
        var markerRangeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRangeObj) == .success,
              let markerRangeObj
        else { return nil }

        var boundsObj: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXBoundsForTextMarkerRange" as CFString,
            markerRangeObj,
            &boundsObj
        ) == .success,
            let boundsObj,
            CFGetTypeID(boundsObj) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsObj as! AXValue, .cgRect, &rect),
              isValidCaretRect(rect)
        else { return nil }
        return rect
    }

    private func textRangeCaretRect(for element: AXUIElement) -> (CGRect, Bool)? {
        var rangeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeObj) == .success,
              let rangeObj,
              CFGetTypeID(rangeObj) == AXValueGetTypeID()
        else { return nil }

        if let rect = boundsForRange(rangeObj, in: element), isValidCaretRect(rect) {
            return (rect, false)
        }

        // Some apps return a zero rect for a 0-length caret; query the preceding character instead.
        var range = CFRange()
        if AXValueGetValue(rangeObj as! AXValue, .cfRange, &range), range.location > 0 {
            var prev = CFRange(location: range.location - 1, length: 1)
            if let prevVal = AXValueCreate(.cfRange, &prev),
               let rect = boundsForRange(prevVal, in: element),
               isValidCaretRect(rect)
            {
                return (rect, true)
            }
        }
        return nil
    }

    private func boundsForRange(_ rangeValue: CFTypeRef, in element: AXUIElement) -> CGRect? {
        var boundsObj: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsObj
        ) == .success,
            let boundsObj,
            CFGetTypeID(boundsObj) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsObj as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    private func elementFrame(_ element: AXUIElement) -> CGRect? {
        var posObj: CFTypeRef?
        var sizeObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posObj) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeObj) == .success,
              let posObj, let sizeObj,
              CFGetTypeID(posObj) == AXValueGetTypeID(),
              CFGetTypeID(sizeObj) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posObj as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeObj as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0,
              origin.x.isFinite, origin.y.isFinite
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func isValidCaretRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite &&
        rect.size.width.isFinite && rect.size.height.isFinite &&
        rect.size.height > 1 && rect.size.height <= 120 &&
        !(rect.origin.x == 0 && rect.origin.y == 0 && rect.size.width == 0)
    }

    private func flipFromQuartz(_ rect: CGRect) -> NSRect? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let appKitY = primaryHeight - rect.origin.y - rect.size.height
        return NSRect(x: rect.origin.x, y: appKitY, width: rect.size.width, height: rect.size.height)
    }
}

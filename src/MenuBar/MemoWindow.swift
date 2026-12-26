import AppKit

private final class MemoTextView: NSTextView {
    var onCommitMarkedText: (() -> Void)?

    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    override func unmarkText() {
        super.unmarkText()
        onCommitMarkedText?()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onCommitMarkedText?()
    }
}

@MainActor
final class MemoWindow: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSWindowDelegate {
    private static let editorFont = NSFont.systemFont(ofSize: 17)
    private static let autoSaveDelay: TimeInterval = 0.6

    private struct LiveSession {
        let id: URL
        let location: MemoLocation
        var insertedConfirmed = ""
        var hasStartedOutput = false
        var draftRange: NSRange?
        var pendingConfirmed: String?
        var pendingDraft: String?
        var pendingFinish = false
        var pendingFinalText: String?
        var pendingMustSaveMemo = false
    }

    private let window: NSWindow
    private let scroll = NSScrollView()
    private let text = MemoTextView(frame: NSRect(x: 0, y: 0, width: 588, height: 420))
    private let status = NSTextField(labelWithString: "")

    private var currentLocation: MemoLocation?
    private var liveSession: LiveSession?
    private var isUpdatingProgrammatically = false
    private var hasPendingEdit = false
    private var saveTimer: Timer?
    private var lastSyncedText = ""

    var onSave: ((MemoLocation, String) throws -> Void)?
    var onSaveError: ((String) -> Void)?

    var isVisible: Bool { window.isVisible }

    func isTrackingLive(recording: URL, location: MemoLocation) -> Bool {
        liveSession?.id == recording && liveSession?.location == location && currentLocation == location
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 480),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()

        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 220)
        window.center()
        window.delegate = self

        let body = NSView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.documentView = text

        text.delegate = self
        text.textStorage?.delegate = self
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = true
        text.importsGraphics = false
        text.usesRuler = false
        text.usesInspectorBar = false
        text.usesFontPanel = false
        text.usesFindBar = true
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.textContainer?.containerSize = NSSize(width: 588, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 4, height: 12)
        text.onCommitMarkedText = { [weak self] in
            self?.handleMarkedTextCommit()
        }
        applyEditorStyle()

        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        for view in [scroll, status] {
            view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: body.topAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: status.topAnchor, constant: -8),
            status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -12),
        ])
        window.contentView = body
    }

    func show(activate: Bool) {
        if activate {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            if text.isEditable {
                window.makeFirstResponder(text)
            }
        } else if !window.isVisible {
            window.orderFrontRegardless()
        }
    }

    func display(
        location: MemoLocation?,
        title: String,
        archive: String,
        editable: Bool,
        message: String
    ) {
        let locationChanged = currentLocation != location
        if locationChanged {
            if hasPendingEdit {
                _ = flushEdits(commitMarkedText: true)
            }
            if liveSession?.location != location {
                clearDraftRangeIfNeeded()
                liveSession = nil
            }
            saveTimer?.invalidate()
            saveTimer = nil
            hasPendingEdit = false
            window.isDocumentEdited = false
        }

        currentLocation = location
        window.title = title
        if !hasPendingEdit {
            status.stringValue = message
        }

        let canEdit = editable && location != nil
        text.isEditable = canEdit
        if canEdit { applyEditorStyle() }

        let isSameActiveLive = liveSession != nil && liveSession?.location == location
        guard locationChanged || (!isSameActiveLive && !hasPendingEdit && lastSyncedText != archive && text.string != archive) else {
            return
        }

        lastSyncedText = archive
        replaceAllText(archive)
        if locationChanged {
            text.undoManager?.removeAllActions()
        }
        text.scrollRangeToVisible(NSRange(location: (archive as NSString).length, length: 0))
    }

    func beginLive(recording: URL, location: MemoLocation) {
        guard currentLocation == location else { return }
        if liveSession?.id == recording { return }
        clearDraftRangeIfNeeded()
        liveSession = LiveSession(id: recording, location: location)
    }

    func updateLive(recording: URL, location: MemoLocation, confirmed: String, draft: String, message: String) {
        guard currentLocation == location else { return }
        if liveSession?.id != recording {
            beginLive(recording: recording, location: location)
        }
        if !hasPendingEdit {
            status.stringValue = message
        }
        if text.hasMarkedText() {
            liveSession?.pendingConfirmed = confirmed
            liveSession?.pendingDraft = draft
            return
        }
        applyLiveUpdate(confirmed: confirmed, draft: draft)
    }

    func finishLive(recording: URL, location: MemoLocation, finalText: String?, mustSaveMemo: Bool) {
        guard liveSession?.id == recording, liveSession?.location == location, currentLocation == location else { return }
        if text.hasMarkedText() {
            liveSession?.pendingFinish = true
            liveSession?.pendingFinalText = finalText
            liveSession?.pendingMustSaveMemo = mustSaveMemo
            return
        }
        completeLiveSession(finalText: finalText, mustSaveMemo: mustSaveMemo)
    }

    @discardableResult
    func flushEdits(commitMarkedText: Bool = true, forceSave: Bool = false) -> Bool {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let location = currentLocation, text.isEditable else { return true }
        if !commitMarkedText && text.hasMarkedText() { return true }
        if commitMarkedText && text.hasMarkedText() {
            isUpdatingProgrammatically = true
            text.unmarkText()
            isUpdatingProgrammatically = false
        }
        drainPendingLiveIfReady()
        guard hasPendingEdit || forceSave else { return true }
        let committed = committedDocumentText()
        do {
            try onSave?(location, committed)
            hasPendingEdit = false
            lastSyncedText = committed
            window.isDocumentEdited = false
            status.stringValue = "変更を保存しました"
            return true
        } catch {
            let message = "メモを保存できませんでした。\(error.localizedDescription)"
            status.stringValue = message
            onSaveError?(message)
            return false
        }
    }

    func textDidChange(_ notification: Notification) {
        guard !isUpdatingProgrammatically, text.isEditable, currentLocation != nil else { return }
        hasPendingEdit = true
        window.isDocumentEdited = true
        lastSyncedText = committedDocumentText()
        scheduleAutoSaveIfReady()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard text.isEditable else { return }
        applyEditorStyle()
    }

    nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            guard !isUpdatingProgrammatically, var session = liveSession, var draft = session.draftRange else { return }
            let storageLength = textStorage.length
            let oldLocation = editedRange.location
            let oldLength = max(0, editedRange.length - delta)
            let oldEnd = oldLocation + oldLength

            if oldEnd <= draft.location {
                draft.location = max(0, min(storageLength, draft.location + delta))
            } else if oldLocation >= NSMaxRange(draft) {
                draft.location = max(0, min(storageLength, draft.location))
                draft.length = max(0, min(storageLength - draft.location, draft.length))
            } else {
                // User edited inside the volatile draft region; detach it so user text is never overwritten.
                let anchor = max(0, min(storageLength, editedRange.location + editedRange.length))
                draft = NSRange(location: anchor, length: 0)
            }
            session.draftRange = draft
            liveSession = session
        }
    }

    func windowWillClose(_ notification: Notification) {
        _ = flushEdits(commitMarkedText: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        _ = flushEdits(commitMarkedText: true)
    }

    private func handleMarkedTextCommit() {
        guard !isUpdatingProgrammatically, text.isEditable, currentLocation != nil, !text.hasMarkedText() else { return }
        drainPendingLiveIfReady()
        scheduleAutoSaveIfReady()
    }

    private func drainPendingLiveIfReady() {
        guard !text.hasMarkedText(), let session = liveSession else { return }
        if let pendingConfirmed = session.pendingConfirmed, let pendingDraft = session.pendingDraft {
            liveSession?.pendingConfirmed = nil
            liveSession?.pendingDraft = nil
            applyLiveUpdate(confirmed: pendingConfirmed, draft: pendingDraft)
        }
        if let updated = liveSession, updated.pendingFinish {
            liveSession?.pendingFinish = false
            completeLiveSession(finalText: updated.pendingFinalText, mustSaveMemo: updated.pendingMustSaveMemo)
        }
    }

    private func applyLiveUpdate(confirmed: String, draft: String) {
        guard var session = liveSession, let storage = text.textStorage else { return }
        let deltaConfirmed: String
        if confirmed.hasPrefix(session.insertedConfirmed) {
            deltaConfirmed = String(confirmed.dropFirst(session.insertedConfirmed.count))
        } else {
            deltaConfirmed = confirmed
        }
        guard !deltaConfirmed.isEmpty || !draft.isEmpty || (session.draftRange?.length ?? 0) > 0 else { return }

        let oldLength = storage.length
        let oldSelection = text.selectedRange()
        let wasAtEnd = oldSelection.location == oldLength && oldSelection.length == 0

        let replacement = NSMutableAttributedString()
        let replaceRange: NSRange
        let confirmedStartInReplacement: Int

        if let existingRange = session.draftRange {
            let safeLoc = max(0, min(storage.length, existingRange.location))
            let safeLen = max(0, min(storage.length - safeLoc, existingRange.length))
            replaceRange = NSRange(location: safeLoc, length: safeLen)
            confirmedStartInReplacement = 0
        } else {
            replaceRange = NSRange(location: storage.length, length: 0)
            if !session.hasStartedOutput {
                let separator = MemoLocation.paragraphSeparator(after: text.string)
                if !separator.isEmpty {
                    replacement.append(NSAttributedString(
                        string: separator,
                        attributes: [.font: Self.editorFont, .foregroundColor: NSColor.labelColor]
                    ))
                }
            }
            confirmedStartInReplacement = replacement.length
        }

        if !deltaConfirmed.isEmpty {
            replacement.append(NSAttributedString(
                string: deltaConfirmed,
                attributes: [.font: Self.editorFont, .foregroundColor: NSColor.labelColor]
            ))
            session.insertedConfirmed = confirmed
        }
        let draftOffsetInReplacement = replacement.length
        if !draft.isEmpty {
            replacement.append(NSAttributedString(
                string: draft,
                attributes: [.font: Self.editorFont, .foregroundColor: NSColor.secondaryLabelColor]
            ))
        }
        session.hasStartedOutput = true
        let newDraftRange = NSRange(location: replaceRange.location + draftOffsetInReplacement,
                                    length: replacement.length - draftOffsetInReplacement)
        session.draftRange = newDraftRange
        liveSession = session

        let lengthDelta = replacement.length - replaceRange.length
        isUpdatingProgrammatically = true
        text.undoManager?.disableUndoRegistration()
        storage.replaceCharacters(in: replaceRange, with: replacement)
        applyEditorStyle()
        text.undoManager?.enableUndoRegistration()
        isUpdatingProgrammatically = false

        let newSelection = adjustedSelection(oldSelection: oldSelection, replacedRange: replaceRange,
                                             delta: lengthDelta, wasAtEnd: wasAtEnd,
                                             confirmedEnd: replaceRange.location + confirmedStartInReplacement + (deltaConfirmed as NSString).length,
                                             newLength: storage.length)
        text.setSelectedRange(newSelection)
        if wasAtEnd {
            text.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
        }
        if !deltaConfirmed.isEmpty {
            lastSyncedText = committedDocumentText()
        }
    }

    private func completeLiveSession(finalText: String?, mustSaveMemo: Bool) {
        guard let session = liveSession else { return }
        if let finalText, !finalText.isEmpty {
            if !session.hasStartedOutput {
                applyLiveUpdate(confirmed: finalText, draft: "")
            } else if finalText.hasPrefix(session.insertedConfirmed) {
                applyLiveUpdate(confirmed: finalText, draft: "")
            } else {
                clearDraftRangeIfNeeded()
            }
        } else {
            clearDraftRangeIfNeeded()
        }
        liveSession = nil

        let committed = committedDocumentText()
        lastSyncedText = committed
        if mustSaveMemo || hasPendingEdit {
            do {
                try onSave?(session.location, committed)
                hasPendingEdit = false
                window.isDocumentEdited = false
            } catch {
                let message = "メモを保存できませんでした。\(error.localizedDescription)"
                status.stringValue = message
                onSaveError?(message)
            }
        }
    }

    private func clearDraftRangeIfNeeded() {
        guard var session = liveSession, let draftRange = session.draftRange, draftRange.length > 0,
              let storage = text.textStorage else { return }
        let safeLoc = max(0, min(storage.length, draftRange.location))
        let safeLen = max(0, min(storage.length - safeLoc, draftRange.length))
        guard safeLen > 0 else { return }
        let removeRange = NSRange(location: safeLoc, length: safeLen)
        let oldSelection = text.selectedRange()
        let wasAtEnd = oldSelection.location == storage.length && oldSelection.length == 0

        isUpdatingProgrammatically = true
        text.undoManager?.disableUndoRegistration()
        storage.deleteCharacters(in: removeRange)
        applyEditorStyle()
        text.undoManager?.enableUndoRegistration()
        isUpdatingProgrammatically = false

        session.draftRange = NSRange(location: safeLoc, length: 0)
        liveSession = session

        let newSelection = adjustedSelection(oldSelection: oldSelection, replacedRange: removeRange,
                                             delta: -safeLen, wasAtEnd: wasAtEnd,
                                             confirmedEnd: safeLoc, newLength: storage.length)
        text.setSelectedRange(newSelection)
    }

    private func committedDocumentText() -> String {
        let full = text.string as NSString
        guard let draftRange = liveSession?.draftRange, draftRange.length > 0 else {
            return text.string
        }
        let safeLoc = max(0, min(full.length, draftRange.location))
        let safeLen = max(0, min(full.length - safeLoc, draftRange.length))
        guard safeLen > 0 else { return text.string }
        return full.replacingCharacters(in: NSRange(location: safeLoc, length: safeLen), with: "")
    }

    private func adjustedSelection(
        oldSelection: NSRange,
        replacedRange: NSRange,
        delta: Int,
        wasAtEnd: Bool,
        confirmedEnd: Int,
        newLength: Int
    ) -> NSRange {
        if NSMaxRange(oldSelection) <= replacedRange.location {
            return oldSelection
        }
        if oldSelection.location >= NSMaxRange(replacedRange) {
            return NSRange(location: max(0, min(newLength, oldSelection.location + delta)),
                           length: oldSelection.length)
        }
        return NSRange(location: max(0, min(newLength, confirmedEnd)), length: 0)
    }

    private func replaceAllText(_ value: String) {
        isUpdatingProgrammatically = true
        text.textStorage?.setAttributedString(NSAttributedString(
            string: value,
            attributes: [.font: Self.editorFont, .foregroundColor: NSColor.labelColor]
        ))
        applyEditorStyle()
        isUpdatingProgrammatically = false
    }

    private func scheduleAutoSaveIfReady() {
        guard !isUpdatingProgrammatically, text.isEditable, currentLocation != nil, hasPendingEdit else { return }
        saveTimer?.invalidate()
        saveTimer = nil
        if text.hasMarkedText() {
            status.stringValue = "編集中…"
            return
        }
        status.stringValue = "未保存の変更があります…"
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.autoSaveDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.flushEdits(commitMarkedText: false)
            }
        }
    }

    private func applyEditorStyle() {
        text.font = Self.editorFont
        text.textColor = .labelColor
        text.insertionPointColor = .labelColor
        text.typingAttributes = [.font: Self.editorFont, .foregroundColor: NSColor.labelColor]
    }
}

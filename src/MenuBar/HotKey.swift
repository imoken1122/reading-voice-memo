import AppKit
import Carbon.HIToolbox

enum RecordingShortcut: String, CaseIterable {
    case optionShiftSpace
    case controlOptionSpace

    var title: String {
        switch self {
        case .optionShiftSpace: "Option + Shift + Space"
        case .controlOptionSpace: "Control + Option + Space"
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionShiftSpace: UInt32(optionKey | shiftKey)
        case .controlOptionSpace: UInt32(controlKey | optionKey)
        }
    }
}

final class GlobalHotKey {
    private var eventHandler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private var held = false
    private var nextID: UInt32 = 0
    private var activeID: UInt32 = 0
    private let pressed: () -> Void
    private static let signature: OSType = 0x524D454D

    init(pressed: @escaping () -> Void) { self.pressed = pressed }

    func register(_ shortcut: RecordingShortcut) throws {
        if eventHandler == nil {
            var events = [
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
            ]
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                return hotKey.handle(event)
            }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }

        nextID += 1
        let identifier = EventHotKeyID(signature: Self.signature, id: nextID)
        var newRegistration: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_Space), shortcut.modifiers, identifier,
                                        GetApplicationEventTarget(), 0, &newRegistration)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        if let registration { UnregisterEventHotKey(registration) }
        registration = newRegistration
        activeID = nextID
        held = false
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var identifier = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &identifier)
        guard status == noErr, identifier.signature == Self.signature,
              identifier.id == activeID else { return OSStatus(eventNotHandledErr) }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            held = false
        } else if !held {
            held = true
            pressed()
        }
        return noErr
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }
}

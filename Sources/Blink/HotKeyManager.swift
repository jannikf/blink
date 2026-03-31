import Cocoa
import Carbon

class HotKeyManager {
    private var hotKeys: [UInt32: () -> Void] = [:]
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var nextHotKeyID: UInt32 = 1
    private var handlerPtr: UnsafeMutablePointer<HotKeyManager>?

    struct Modifiers: OptionSet {
        let rawValue: UInt32

        static let command = Modifiers(rawValue: UInt32(cmdKey))
        static let shift = Modifiers(rawValue: UInt32(shiftKey))
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let control = Modifiers(rawValue: UInt32(controlKey))
    }

    init() {
        setupEventHandler()
    }

    deinit {
        // Unregister all hotkeys
        for hotKeyRef in hotKeyRefs {
            UnregisterEventHotKey(hotKeyRef)
        }

        if let handler = eventHandler {
            RemoveEventHandler(handler)
        }

        handlerPtr?.deallocate()
    }

    private func setupEventHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))

        handlerPtr = UnsafeMutablePointer<HotKeyManager>.allocate(capacity: 1)
        handlerPtr?.initialize(to: self)

        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, event, userData) -> OSStatus in
                guard let userData = userData else { return OSStatus(eventNotHandledErr) }
                let manager = userData.assumingMemoryBound(to: HotKeyManager.self).pointee

                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )

                if let handler = manager.hotKeys[hotKeyID.id] {
                    DispatchQueue.main.async {
                        handler()
                    }
                }

                return noErr
            },
            1,
            &eventType,
            handlerPtr,
            &eventHandler
        )
    }

    func register(keyCode: UInt32, modifiers: Modifiers, handler: @escaping () -> Void) {
        let hotKeyID = EventHotKeyID(signature: OSType(0x474C4E43), id: nextHotKeyID) // 'GLNC'
        var hotKeyRef: EventHotKeyRef?

        let status = RegisterEventHotKey(
            keyCode,
            modifiers.rawValue,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )

        if status == noErr, let ref = hotKeyRef {
            hotKeys[nextHotKeyID] = handler
            hotKeyRefs.append(ref)
            nextHotKeyID += 1
        } else {
            print("Failed to register hotkey: \(status)")
        }
    }
}

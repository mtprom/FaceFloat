import Carbon.HIToolbox
import Foundation

/// A system-wide keyboard shortcut using Carbon's RegisterEventHotKey.
/// Unlike an NSEvent global monitor, this needs no Accessibility permission and also
/// works while another app (e.g. a fullscreen movie player) is frontmost.
/// The action runs on the main thread. Create and release on the main thread.
final class HotKey {
    /// Four-char code identifying our hot keys: 'FFLT'.
    private static let signature: OSType = 0x4646_4C54
    private static var nextID: UInt32 = 1

    private let id: UInt32
    private let action: () -> Void
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    /// True if both the event handler and the hot key were registered
    /// (false e.g. when another app already owns the same shortcut).
    private(set) var isRegistered = false

    /// - Parameters:
    ///   - keyCode: virtual key code, e.g. `UInt32(kVK_ANSI_F)`.
    ///   - carbonModifiers: Carbon modifier mask, e.g. `UInt32(controlKey | optionKey)`.
    init(keyCode: UInt32, carbonModifiers: UInt32, action: @escaping () -> Void) {
        self.id = HotKey.nextID
        HotKey.nextID += 1
        self.action = action

        // Passed back to the C callback so it can find this instance. Unretained: the
        // handler is removed in deinit, before the object goes away.
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let installStatus = InstallEventHandler(GetApplicationEventTarget(),
                                                HotKey.eventHandler,
                                                1,
                                                &eventType,
                                                userData,
                                                &handlerRef)
        guard installStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: HotKey.signature, id: id)
        let registerStatus = RegisterEventHotKey(keyCode,
                                                 carbonModifiers,
                                                 hotKeyID,
                                                 GetApplicationEventTarget(),
                                                 0,
                                                 &hotKeyRef)
        isRegistered = registerStatus == noErr
    }

    deinit {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let handlerRef = handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    /// C callback (no captures allowed). Every HotKey instance installs one; each handles
    /// only its own ID and passes other hot keys on to the next handler.
    private static let eventHandler: EventHandlerUPP = { _, event, userData in
        guard let event = event, let userData = userData else {
            return OSStatus(eventNotHandledErr)
        }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event,
                                       EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID),
                                       nil,
                                       MemoryLayout<EventHotKeyID>.size,
                                       nil,
                                       &hotKeyID)
        guard status == noErr else { return status }

        let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
        guard hotKeyID.signature == HotKey.signature, hotKeyID.id == hotKey.id else {
            return OSStatus(eventNotHandledErr)
        }
        hotKey.action()
        return noErr
    }
}

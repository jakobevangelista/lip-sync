import Carbon.HIToolbox
import Foundation

/// Registers global macOS shortcuts via Carbon `RegisterEventHotKey`.
///
/// Unlike `NSEvent.addGlobalMonitorForEvents`, Carbon hotkeys **intercept** the key combo so
/// pressing `⌘⇧S` never leaks "Save As…" to the foreground application, and they work without
/// requiring Input Monitoring permission.
@MainActor
public final class HotKeyManager {
    private static let signature: OSType = 0x4C535943 // 'LSYC'
    private static let dictateHotKeyID: UInt32 = 1
    private static let cancelHotKeyID: UInt32 = 2
    private static let settingsHotKeyID: UInt32 = 3

    private var eventHandlerRef: EventHandlerRef?
    private var dictateHotKeyRef: EventHotKeyRef?
    private var cancelHotKeyRef: EventHotKeyRef?
    private var settingsHotKeyRef: EventHotKeyRef?

    public var onDictatePressed: (() -> Void)?
    public var onDictateReleased: (() -> Void)?
    public var onCancelPressed: (() -> Void)?
    public var onOpenSettingsPressed: (() -> Void)?

    public init() {}

    deinit {
        // Explicit cleanup should happen via `unregisterAll()` before teardown.
    }

    /// Installs the Carbon event handler and registers `⌘⇧S` (dictate) and `⌥⌘⇧S` (History & Settings).
    @discardableResult
    public func registerDictationHotKey() -> Bool {
        installHandlerIfNeeded()
        unregisterDictationHotKey()
        unregisterSettingsHotKey()

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.dictateHotKeyID)
        let modifiers = UInt32(cmdKey | shiftKey)
        let keyCode = UInt32(kVK_ANSI_S)

        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        let settingsID = EventHotKeyID(signature: Self.signature, id: Self.settingsHotKeyID)
        var settingsRef: EventHotKeyRef?
        let settingsStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_S),
            UInt32(cmdKey | shiftKey | optionKey),
            settingsID,
            GetApplicationEventTarget(),
            0,
            &settingsRef
        )
        if settingsStatus == noErr {
            settingsHotKeyRef = settingsRef
        }

        if status == noErr {
            dictateHotKeyRef = ref
            return true
        }
        return false
    }

    /// Temporarily captures `Esc` while actively dictating so the user can abort cleanly.
    public func setCancelHotKeyEnabled(_ enabled: Bool) {
        if enabled {
            guard cancelHotKeyRef == nil else { return }
            installHandlerIfNeeded()
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.cancelHotKeyID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(kVK_Escape),
                0,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr {
                cancelHotKeyRef = ref
            }
        } else if let ref = cancelHotKeyRef {
            UnregisterEventHotKey(ref)
            cancelHotKeyRef = nil
        }
    }

    public func unregisterAll() {
        setCancelHotKeyEnabled(false)
        unregisterDictationHotKey()
        unregisterSettingsHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func unregisterSettingsHotKey() {
        if let ref = settingsHotKeyRef {
            UnregisterEventHotKey(ref)
            settingsHotKeyRef = nil
        }
    }

    private func unregisterDictationHotKey() {
        if let ref = dictateHotKeyRef {
            UnregisterEventHotKey(ref)
            dictateHotKeyRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpecs = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            ),
        ]

        let userData = Unmanaged.passUnretained(self).toOpaque()
        var ref: EventHandlerRef?

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonHotKeyCallback,
            eventSpecs.count,
            &eventSpecs,
            userData,
            &ref
        )

        if status == noErr {
            eventHandlerRef = ref
        }
    }

    private func handleEvent(hotKeyID: UInt32, kind: UInt32) {
        switch (hotKeyID, kind) {
        case (Self.dictateHotKeyID, UInt32(kEventHotKeyPressed)):
            onDictatePressed?()
        case (Self.dictateHotKeyID, UInt32(kEventHotKeyReleased)):
            onDictateReleased?()
        case (Self.cancelHotKeyID, UInt32(kEventHotKeyPressed)):
            onCancelPressed?()
        case (Self.settingsHotKeyID, UInt32(kEventHotKeyPressed)):
            onOpenSettingsPressed?()
        default:
            break
        }
    }

    private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else {
            return OSStatus(eventNotHandledErr)
        }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard status == noErr, hotKeyID.signature == HotKeyManager.signature else {
            return OSStatus(eventNotHandledErr)
        }

        let kind = GetEventKind(event)
        let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()

        MainActor.assumeIsolated {
            manager.handleEvent(hotKeyID: hotKeyID.id, kind: kind)
        }

        return noErr
    }
}

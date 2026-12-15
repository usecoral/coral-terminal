import AppKit
import Carbon.HIToolbox
import Observation
import os

/// Screenshot anywhere's key (T5.21 phase 4, Figma LP8): ⌃⇧⌘S unless set otherwise on the Shortcuts page, heard in
/// every app. A Carbon hot key: macOS hands Coral that one combination only, with no Accessibility or Input
/// Monitoring permission and nothing else typed seen. Set again whenever the person changes it.
@MainActor
enum ScreenshotKey {
    private static var log: Logger { ScreenCapture.log }
    private static var hotKey: EventHotKeyRef?
    private static var handler: EventHandlerRef?
    private static var registered: KeyCombo?
    /// 'CRLS'
    private static let signature: OSType = 0x4352_4C53

    static func start() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == 0x4352_4C53 else { return OSStatus(eventNotHandledErr) }
            Task { @MainActor in ScreenshotFlow.start() }
            return noErr
        }, 1, &spec, nil, &handler)
        if status != noErr { log.error("Couldn't listen for the screenshot key: \(status, privacy: .public)") }
        apply()
        follow()
    }

    /// The Carbon modifiers for a combo.
    static func modifiers(_ combo: KeyCombo) -> UInt32 {
        var mods: UInt32 = 0
        if combo.command { mods |= UInt32(cmdKey) }
        if combo.shift { mods |= UInt32(shiftKey) }
        if combo.option { mods |= UInt32(optionKey) }
        if combo.control { mods |= UInt32(controlKey) }
        return mods
    }

    private static func apply() {
        let combo = ShortcutMap.combo(.screenshot, overrides: TerminalSettings.shared.shortcuts)
        guard combo != registered else { return }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registered = combo
        guard let code = ShortcutKeys.keyCode(combo.key) else {
            log.error("No key code for the screenshot key \(combo.shown, privacy: .public)")
            return
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(code), modifiers(combo), EventHotKeyID(signature: signature, id: 1),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKey = ref
        } else {
            // Another app holds it: the window's own key still works while Coral is in front.
            log.error("Couldn't take \(combo.shown, privacy: .public) for screenshots: \(status, privacy: .public)")
        }
    }

    /// Sets the key again each time the person's shortcuts change.
    private static func follow() {
        withObservationTracking {
            _ = TerminalSettings.shared.shortcuts
        } onChange: {
            Task { @MainActor in
                apply()
                follow()
            }
        }
    }
}

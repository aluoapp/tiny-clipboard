import AppKit
import Carbon
import Foundation
import TinyClipboardCore

public enum HotkeyActionID: String, CaseIterable, Sendable {
    case togglePanel
    case areaScreenshot
    case scrollScreenshot
}

@MainActor
public final class HotkeyManager {
    private static let hotKeySignature: OSType = 0x5443_4C50 // "TCLP"

    private struct Registration {
        let id: UInt32
        let ref: EventHotKeyRef
        let config: HotkeyConfig
        let handler: () -> Void
    }

    private var registrations: [HotkeyActionID: Registration] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private var nextHotKeyID: UInt32 = 1
    private var suppressUntil: CFAbsoluteTime = 0

    public var onTrigger: (() -> Void)?

    public init() {
        installEventHandler()
    }

    deinit {
        for reg in registrations.values {
            UnregisterEventHotKey(reg.ref)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    /// Temporarily suppresses global hotkey triggers (e.g. while dispatching synthetic Cmd+V auto-paste).
    public func suppressTriggers(for duration: TimeInterval) {
        let deadline = CFAbsoluteTimeGetCurrent() + duration
        if deadline > suppressUntil {
            suppressUntil = deadline
        }
    }

    @discardableResult
    public func register(_ config: HotkeyConfig) -> Bool {
        registerAction(.togglePanel, config: config) { [weak self] in
            self?.onTrigger?()
        }
    }

    @discardableResult
    public func registerAction(
        _ action: HotkeyActionID,
        config: HotkeyConfig,
        handler: @escaping () -> Void
    ) -> Bool {
        guard config.carbonModifiers != 0, !config.isReservedSystemShortcut else {
            NSLog("[Clipo] Rejected reserved/invalid hotkey \(config.displayString) for \(action.rawValue)")
            return false
        }

        // Prevent duplicate collision against another registered action
        if registrations.contains(where: { $0.key != action && $0.value.config == config }) {
            NSLog("[Clipo] Hotkey conflict \(config.displayString) for \(action.rawValue)")
            return false
        }

        let previous = registrations[action]
        unregisterAction(action)

        let assignedID = nextHotKeyID
        nextHotKeyID &+= 1
        if nextHotKeyID == 0 { nextHotKeyID = 1 }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: assignedID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            config.keyCode,
            config.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        if status == noErr, let ref {
            registrations[action] = Registration(
                id: assignedID,
                ref: ref,
                config: config,
                handler: handler
            )
            return true
        } else {
            NSLog("[Clipo] Failed to register hotkey \(config.displayString) for \(action.rawValue), OSStatus=\(status)")
            // Roll back to previous working hotkey so user is never left without a shortcut
            if let previous, previous.config != config {
                _ = registerAction(action, config: previous.config, handler: previous.handler)
            }
            return false
        }
    }

    public func unregisterAction(_ action: HotkeyActionID) {
        if let existing = registrations.removeValue(forKey: action) {
            UnregisterEventHotKey(existing.ref)
        }
    }

    public func unregister() {
        unregisterAction(.togglePanel)
    }

    public func unregisterAll() {
        for action in Array(registrations.keys) {
            unregisterAction(action)
        }
    }

    private func handleCarbonTrigger(id: UInt32) {
        guard id != 0 else { return }
        guard CFAbsoluteTimeGetCurrent() >= suppressUntil else { return }
        if let match = registrations.values.first(where: { $0.id == id }) {
            match.handler()
        }
    }

    private func installEventHandler() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, eventRef, userData in
            guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard status == noErr, hkID.signature == HotkeyManager.hotKeySignature else {
                return OSStatus(eventNotHandledErr)
            }

            let triggeredID = hkID.id
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async {
                manager.handleCarbonTrigger(id: triggeredID)
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= HotkeyConfig.cmdMask }
        if flags.contains(.shift) { result |= HotkeyConfig.shiftMask }
        if flags.contains(.option) { result |= HotkeyConfig.optionMask }
        if flags.contains(.control) { result |= HotkeyConfig.controlMask }
        return result
    }
}

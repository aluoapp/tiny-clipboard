import AppKit
import Carbon
import Foundation
import TinyClipboardCore

@MainActor
public final class HotkeyManager {
    private static let hotKeySignature: OSType = 0x5443_4C50 // "TCLP"

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var activeHotKeyID: UInt32 = 0
    private var nextHotKeyID: UInt32 = 1
    private var registeredConfig: HotkeyConfig?
    private var suppressUntil: CFAbsoluteTime = 0

    public var onTrigger: (() -> Void)?

    public init() {
        installEventHandler()
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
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
        guard config.carbonModifiers != 0, !config.isReservedSystemShortcut else {
            NSLog("[Clipo] Rejected reserved/invalid hotkey \(config.displayString)")
            return false
        }

        let previous = registeredConfig
        unregister()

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
            self.hotKeyRef = ref
            self.activeHotKeyID = assignedID
            self.registeredConfig = config
            return true
        } else {
            NSLog("[Clipo] Failed to register hotkey \(config.displayString), OSStatus=\(status)")
            // Roll back to previous working hotkey so user is never left without a shortcut
            if let previous, previous != config {
                _ = register(previous)
            }
            return false
        }
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        activeHotKeyID = 0
    }

    private func handleCarbonTrigger(id: UInt32) {
        guard id != 0, id == activeHotKeyID else { return }
        guard CFAbsoluteTimeGetCurrent() >= suppressUntil else { return }
        onTrigger?()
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

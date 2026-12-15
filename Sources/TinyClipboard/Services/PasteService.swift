import AppKit
import Carbon
import Foundation
import TinyClipboardCore

public enum PasteOutcome: Sendable {
    case pastedDirectly
    case copiedOnly
    case copiedFallbackNeedsAccessibility
}

@MainActor
public final class PasteService {
    private let pasteboard: NSPasteboard
    private let imageStore: ImageStore
    private let settings: AppSettings

    public init(
        pasteboard: NSPasteboard = .general,
        imageStore: ImageStore,
        settings: AppSettings
    ) {
        self.pasteboard = pasteboard
        self.imageStore = imageStore
        self.settings = settings
    }

    public var isAccessibilityTrusted: Bool {
        #if APP_STORE
        return false
        #else
        return AXIsProcessTrusted()
        #endif
    }

    public func requestAccessibilityPermission() {
        #if !APP_STORE
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        #endif
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Copies an arbitrary auxiliary string (e.g., RGB color or file path) without triggering self-capture.
    public func copyAuxiliaryString(_ text: String, onSelfWrite: ((Int) -> Void)? = nil) {
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            onSelfWrite?(pasteboard.changeCount)
        }
    }

    /// Writes `item` into the system pasteboard and notifies `onSelfWrite` with the new changeCount.
    @discardableResult
    public func writeToPasteboard(
        item: ClipboardItem,
        plainTextOnly: Bool = false,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> Bool {
        pasteboard.clearContents()

        var success = false

        switch item.type {
        case .text, .link:
            if let text = item.textContent {
                success = pasteboard.setString(text, forType: .string)
            }

        case .image:
            if plainTextOnly {
                if let url = imageStore.url(forRelativePath: item.imagePath) {
                    success = pasteboard.setString(url.path, forType: .string)
                }
            } else if let url = imageStore.url(forRelativePath: item.imagePath),
                      let pngData = try? Data(contentsOf: url) {
                let pbItem = NSPasteboardItem()
                pbItem.setData(pngData, forType: .png)
                if let image = NSImage(data: pngData), let tiff = image.tiffRepresentation {
                    pbItem.setData(tiff, forType: .tiff)
                }
                success = pasteboard.writeObjects([pbItem])
            }

        case .file:
            if plainTextOnly {
                let joined = item.fileURLs.joined(separator: "\n")
                success = pasteboard.setString(joined, forType: .string)
            } else {
                let urls = item.fileURLs.map { NSURL(fileURLWithPath: $0) }
                if !urls.isEmpty {
                    success = pasteboard.writeObjects(urls)
                } else if let text = item.textContent {
                    success = pasteboard.setString(text, forType: .string)
                }
            }
        }

        if success {
            onSelfWrite?(pasteboard.changeCount)
        }
        return success
    }

    /// Executes copy-only or direct paste depending on build configuration, user setting, and Accessibility status.
    public func performAction(
        item: ClipboardItem,
        forceCopyOnly: Bool = false,
        plainTextOnly: Bool = false,
        targetApp: NSRunningApplication?,
        hidePanel: () -> Void,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> PasteOutcome {
        // `plainTextByDefault` applies to text/links/files, never converting normal image paste into an internal path.
        let effectivePlainText = plainTextOnly || (settings.plainTextByDefault && item.type != .image)
        let written = writeToPasteboard(
            item: item,
            plainTextOnly: effectivePlainText,
            onSelfWrite: onSelfWrite
        )
        guard written else {
            hidePanel()
            return .copiedOnly
        }

        let wantsDirectPaste = !forceCopyOnly && settings.effectivePasteMode == .pasteDirectly

        #if APP_STORE
        hidePanel()
        return .copiedOnly
        #else
        guard wantsDirectPaste else {
            hidePanel()
            return .copiedOnly
        }

        guard AXIsProcessTrusted() else {
            hidePanel()
            return .copiedFallbackNeedsAccessibility
        }

        hidePanel()

        // Only reactivate targetApp if it isn't already frontmost (non-activating panel keeps it frontmost)
        if let targetApp,
           !targetApp.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier {
            targetApp.activate(options: [])
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            Self.postCommandV()
        }

        return .pastedDirectly
        #endif
    }

    #if !APP_STORE
    private static func postCommandV() {
        // Isolated private event source prevents held physical modifiers (e.g. Shift/Option)
        // from mutating synthetic Cmd+V into Cmd+Shift+V.
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        let cmdKeyCode = CGKeyCode(kVK_Command)
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: false) else {
            return
        }

        cmdDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        cmdUp.flags = []

        cmdDown.post(tap: .cgSessionEventTap)
        vDown.post(tap: .cgSessionEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) {
            vUp.post(tap: .cgSessionEventTap)
            cmdUp.post(tap: .cgSessionEventTap)
        }
    }
    #endif
}

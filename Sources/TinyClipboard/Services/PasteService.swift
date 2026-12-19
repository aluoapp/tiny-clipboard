import AppKit
import Carbon
import Foundation
import ImageIO
import TinyClipboardCore
import UniformTypeIdentifiers

public enum PasteOutcome: Sendable {
    case pastedDirectly
    case copiedOnly
    case copiedFallbackNeedsAccessibility
}

public enum RemotePasteOutcome: Sendable {
    case pasted
    case pastedAndEntered
    case copied
    case copiedFallbackNeedsAccessibility
    case copiedFallbackAppStore
    case copiedFallbackPrivacy
    case historyOnly

    public var wireValue: String {
        switch self {
        case .pasted: return "pasted"
        case .pastedAndEntered: return "pasted_and_entered"
        case .copied: return "copied"
        case .copiedFallbackNeedsAccessibility: return "copied_fallback_accessibility"
        case .copiedFallbackAppStore: return "copied_fallback_appstore"
        case .copiedFallbackPrivacy: return "copied_fallback_privacy"
        case .historyOnly: return "history_only"
        }
    }

    public var hudSymbol: String {
        switch self {
        case .pasted, .pastedAndEntered: return "keyboard.fill"
        case .copied, .copiedFallbackNeedsAccessibility, .copiedFallbackAppStore, .copiedFallbackPrivacy:
            return "doc.on.clipboard.fill"
        case .historyOnly: return "clock.arrow.circlepath"
        }
    }

    public func hudMessage(language: ResolvedLanguage) -> String {
        switch self {
        case .pasted:
            return L10n.string("sync.outcome.pasted", language: language)
        case .pastedAndEntered:
            return L10n.string("sync.outcome.pasted_entered", language: language)
        case .copied:
            return L10n.string("sync.outcome.copied", language: language)
        case .copiedFallbackNeedsAccessibility:
            return L10n.string("sync.outcome.copied_need_ax", language: language)
        case .copiedFallbackAppStore:
            return L10n.string("sync.outcome.copied", language: language)
        case .copiedFallbackPrivacy:
            return L10n.string("sync.outcome.copied_privacy", language: language)
        case .historyOnly:
            return L10n.string("sync.outcome.history_only", language: language)
        }
    }
}

/// Lazy pasteboard data provider so legacy AppKit apps requesting TIFF still receive it on demand
/// without blocking the main thread or Mach IPC with 4-20 MB uncompressed TIFF blobs upfront.
private final class ImagePasteboardDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff,
           let image = NSImage(data: pngData),
           let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}

/// Lazy pasteboard data provider for single image files copied as `.file` (e.g., from Finder or legacy WeChat entries),
/// providing `public.png` and `public.tiff` on demand without blocking Finder file paste.
private final class ImageFilePasteboardDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .png {
            if fileURL.pathExtension.lowercased() == "png",
               let raw = try? Data(contentsOf: fileURL) {
                item.setData(raw, forType: .png)
                return
            }
            if let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
               let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                let out = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) {
                    CGImageDestinationAddImage(dest, cgImage, nil)
                    if CGImageDestinationFinalize(dest) {
                        item.setData(out as Data, forType: .png)
                    }
                }
            }
        } else if type == .tiff,
                  let image = NSImage(contentsOf: fileURL),
                  let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}

@MainActor
public final class PasteService {
    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tif", "tiff"
    ]

    private let pasteboard: NSPasteboard
    private let imageStore: ImageStore
    private let settings: AppSettings
    private var activeImageDataProvider: (any NSPasteboardItemDataProvider)?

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
        activeImageDataProvider = nil
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            onSelfWrite?(pasteboard.changeCount)
        }
    }

    /// Writes a transformed text string and optionally auto-pastes it into the active app.
    public func pasteTransformedText(
        _ text: String,
        targetApp: NSRunningApplication?,
        hidePanel: () -> Void,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> PasteOutcome {
        copyAuxiliaryString(text, onSelfWrite: onSelfWrite)
        let wantsDirectPaste = settings.effectivePasteMode == .pasteDirectly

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

    /// Writes `item` into the system pasteboard and notifies `onSelfWrite` with the new changeCount.
    @discardableResult
    public func writeToPasteboard(
        item: ClipboardItem,
        plainTextOnly: Bool = false,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> Bool {
        activeImageDataProvider = nil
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
                // 1. Eager compressed PNG (highest priority for Chrome / Electron / WeChat / Slack / Notion)
                pbItem.setData(pngData, forType: .png)
                // 2. File URL pointing to the cached PNG (matches Raycast; enables apps that paste image files)
                pbItem.setString(url.absoluteString, forType: .fileURL)
                // 3. Lazy TIFF on demand for legacy AppKit apps without upfront 4-20 MB IPC stall
                let provider = ImagePasteboardDataProvider(pngData: pngData)
                pbItem.setDataProvider(provider, forTypes: [.tiff])
                activeImageDataProvider = provider
                success = pasteboard.writeObjects([pbItem])
            }

        case .file:
            if plainTextOnly {
                let joined = item.fileURLs.joined(separator: "\n")
                success = pasteboard.setString(joined, forType: .string)
            } else if item.fileURLs.count == 1,
                      let path = item.fileURLs.first,
                      FileManager.default.fileExists(atPath: path),
                      Self.supportedImageExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
                // Single image file: provide file-url + lazy PNG/TIFF so both Finder and chat/browser/Electron
                // input fields accept it cleanly!
                let fileURL = URL(fileURLWithPath: path)
                let pbItem = NSPasteboardItem()
                pbItem.setString(fileURL.absoluteString, forType: .fileURL)
                let provider = ImageFilePasteboardDataProvider(fileURL: fileURL)
                pbItem.setDataProvider(provider, forTypes: [.png, .tiff])
                activeImageDataProvider = provider
                success = pasteboard.writeObjects([pbItem])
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

        // Fast IPC settle window: 35ms for text, 65ms for images (lazy TIFF eliminates upfront stall)
        let delay: TimeInterval = (item.type == .image) ? 0.065 : 0.035
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Self.postCommandV()
        }

        return .pastedDirectly
        #endif
    }

    /// Fallback for apps (such as Electron / VS Code / Antigravity custom chat inputs) that reject
    /// native macOS `text/plain` drags (`operation == []`). Clicks the exact drop coordinate to place
    /// focus in the target input box, writes the item to pasteboard, and dispatches synthetic `⌘V`.
    @discardableResult
    public func performDropFallbackPaste(
        item: ClipboardItem,
        atCGPoint cgPoint: CGPoint,
        targetApp: NSRunningApplication?,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> PasteOutcome {
        let written = writeToPasteboard(
            item: item,
            plainTextOnly: item.type != .image,
            onSelfWrite: onSelfWrite
        )
        guard written else { return .copiedOnly }

        #if APP_STORE
        return .copiedOnly
        #else
        guard AXIsProcessTrusted() else {
            return .copiedFallbackNeedsAccessibility
        }

        if let targetApp,
           !targetApp.isTerminated,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApp.processIdentifier {
            targetApp.activate(options: [])
        }

        Self.postLeftClick(at: cgPoint)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.085) {
            Self.postCommandV()
        }
        return .pastedDirectly
        #endif
    }

    /// Handles an item arriving from a paired LAN Sync phone: optionally writes to pasteboard and
    /// dispatches synthetic `⌘V` (plus optional Return key) directly into the currently focused app.
    @discardableResult
    public func performRemoteAction(
        item: ClipboardItem,
        receiveAction: RemoteReceiveAction,
        autoEnter: Bool,
        onSelfWrite: ((Int) -> Void)? = nil
    ) -> RemotePasteOutcome {
        if receiveAction == .historyOnly {
            return .historyOnly
        }

        let written = writeToPasteboard(
            item: item,
            plainTextOnly: false,
            onSelfWrite: onSelfWrite
        )
        guard written else { return .historyOnly }

        guard receiveAction == .pasteDirectly else {
            return .copied
        }

        #if APP_STORE
        return .copiedFallbackAppStore
        #else
        guard AXIsProcessTrusted() else {
            return .copiedFallbackNeedsAccessibility
        }

        // Privacy safety guard: never auto-paste into ignored/password-manager apps.
        if let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           settings.ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(frontBundle) == .orderedSame }) {
            return .copiedFallbackPrivacy
        }

        let pasteDelay: TimeInterval = (item.type == .image) ? 0.065 : 0.035
        DispatchQueue.main.asyncAfter(deadline: .now() + pasteDelay) {
            Self.postCommandV()
            if autoEnter {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) {
                    Self.postReturnKey()
                }
            }
        }
        return autoEnter ? .pastedAndEntered : .pasted
        #endif
    }

    #if !APP_STORE
    private static func postLeftClick(at point: CGPoint) {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        guard let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ),
        let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }

        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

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

    private static func postReturnKey() {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        let returnKeyCode = CGKeyCode(kVK_Return)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: false) else {
            return
        }
        down.flags = []
        up.flags = []
        down.post(tap: .cgSessionEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) {
            up.post(tap: .cgSessionEventTap)
        }
    }
    #endif
}

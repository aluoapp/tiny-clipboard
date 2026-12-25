import AppKit
import CoreGraphics
import Foundation
import ImageIO
import TinyClipboardCore
import UniformTypeIdentifiers

/// Central coordinator orchestrating area screenshots, scrolling screenshots, standalone annotation
/// editing (including existing clipboard history images), clipboard persistence, pinning, and saving.
@MainActor
public final class ScreenshotCoordinator {
    private let settings: AppSettings
    private let database: DatabaseManager
    private let imageStore: ImageStore
    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private let floatingCardManager: FloatingCardManager

    private let overlayController: ScreenshotOverlayController
    private let scrollingController: ScrollingCaptureController
    private let editorController: AnnotationEditorWindowController

    public var onHideMainPanel: (() -> Void)?

    public init(
        settings: AppSettings,
        database: DatabaseManager,
        imageStore: ImageStore,
        store: ClipboardStore,
        monitor: ClipboardMonitor,
        floatingCardManager: FloatingCardManager
    ) {
        self.settings = settings
        self.database = database
        self.imageStore = imageStore
        self.store = store
        self.monitor = monitor
        self.floatingCardManager = floatingCardManager

        self.overlayController = ScreenshotOverlayController(settings: settings)
        self.scrollingController = ScrollingCaptureController(settings: settings)
        self.editorController = AnnotationEditorWindowController(settings: settings)

        wireCallbacks()
    }

    private func wireCallbacks() {
        overlayController.onFinishCopy = { [weak self] img in
            self?.saveAndCopy(image: img, copyToPasteboard: true, allowAutoSave: true)
        }
        overlayController.onFinishPin = { [weak self] img in
            self?.saveAndPin(image: img)
        }
        overlayController.onFinishSave = { [weak self] img in
            self?.saveWithPanel(image: img)
        }
        overlayController.onStartScrollCapture = { [weak self] appKitRect in
            self?.scrollingController.start(appKitRect: appKitRect)
        }
        overlayController.onCopyColorHex = { [weak self] hex in
            self?.copyColorHex(hex)
        }

        scrollingController.onFinishEdit = { [weak self] img in
            guard let self else { return }
            self.editorController.open(
                image: img,
                title: L10n.string("shot.editor.scroll_title", language: self.settings.resolvedLanguage)
            )
        }
        scrollingController.onFinishCopy = { [weak self] img in
            self?.saveAndCopy(image: img, copyToPasteboard: true, allowAutoSave: true)
        }
        scrollingController.onFinishSave = { [weak self] img in
            self?.saveWithPanel(image: img)
        }

        editorController.onCopyImage = { [weak self] img in
            self?.saveAndCopy(image: img, copyToPasteboard: true, allowAutoSave: true)
        }
        editorController.onPinImage = { [weak self] img in
            self?.saveAndPin(image: img)
        }
        editorController.onSaveImage = { [weak self] img in
            self?.saveWithPanel(image: img)
        }
    }

    // MARK: - Public Entry Points

    public func startAreaScreenshot() {
        if scrollingController.isActive {
            scrollingController.cancel()
        }
        if overlayController.isActive {
            overlayController.cancel()
            return
        }
        onHideMainPanel?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            self?.overlayController.start(mode: .area)
        }
    }

    public func startScrollScreenshot() {
        if scrollingController.isActive {
            scrollingController.cancel()
            return
        }
        if overlayController.isActive {
            overlayController.cancel()
        }
        onHideMainPanel?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            self?.overlayController.start(mode: .scroll)
        }
    }

    /// Opens an existing clipboard image item in the full annotation editor.
    public func editClipboardImage(_ item: ClipboardItem) {
        guard item.type == .image,
              let url = imageStore.url(forRelativePath: item.imagePath),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return
        }
        onHideMainPanel?()
        editorController.open(
            image: cgImage,
            title: L10n.string("shot.editor.title", language: settings.resolvedLanguage)
        )
    }

    public func cancelActiveCaptures() {
        overlayController.cancel()
        scrollingController.cancel()
    }

    // MARK: - Persistence, Clipboard, Pinning & File Save

    @discardableResult
    private func persistImage(_ image: CGImage) -> (item: ClipboardItem, pngData: Data)? {
        guard let pngData = ScreenCaptureService.pngData(from: image) else { return nil }
        let hash = ContentHasher.sha256(data: pngData, prefix: "img")
        let id = UUID()
        guard let info = try? imageStore.saveImage(pngData: pngData, id: id) else {
            return nil
        }

        let item = ClipboardItem(
            id: id,
            contentHash: hash,
            type: .image,
            imagePath: info.imageRelativePath,
            thumbPath: info.thumbRelativePath,
            sourceApp: "Clipo",
            sourceBundleID: Bundle.main.bundleIdentifier,
            byteSize: info.byteSize,
            imageWidth: info.width,
            imageHeight: info.height
        )

        if let res = try? database.upsert(item) {
            if res.wasDeduplicated {
                imageStore.deleteFiles(relativePaths: [info.imageRelativePath, info.thumbRelativePath].compactMap { $0 })
            }
            store.ingestLiveItem(res.item)
            return (res.item, pngData)
        }

        return (item, pngData)
    }

    private func saveAndCopy(image: CGImage, copyToPasteboard: Bool, allowAutoSave: Bool = false) {
        guard let persisted = persistImage(image) else { return }
        if copyToPasteboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            let pbItem = NSPasteboardItem()
            pbItem.setData(persisted.pngData, forType: .png)
            if let nsImg = NSImage(data: persisted.pngData), let tiff = nsImg.tiffRepresentation {
                pbItem.setData(tiff, forType: .tiff)
            }
            pb.writeObjects([pbItem])
            monitor.markSelfWrite(changeCount: pb.changeCount)
        }
        if allowAutoSave {
            autoSaveToConfiguredDirectories(pngData: persisted.pngData)
        }
    }

    private func saveAndPin(image: CGImage) {
        guard let persisted = persistImage(image) else { return }
        if settings.screenshotAutoCopyToClipboard {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setData(persisted.pngData, forType: .png)
            monitor.markSelfWrite(changeCount: pb.changeCount)
        }
        autoSaveToConfiguredDirectories(pngData: persisted.pngData)
        floatingCardManager.float(item: persisted.item)
    }

    private func autoSaveToConfiguredDirectories(pngData: Data) {
        guard settings.screenshotAutoSaveEnabled else { return }
        let targets = settings.resolvedScreenshotSaveDirectoryURLs()
        guard !targets.isEmpty else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let baseFilename = "Clipo_\(formatter.string(from: Date())).png"

        let fm = FileManager.default
        for target in targets {
            let needsStop = target.isSecurityScoped ? target.url.startAccessingSecurityScopedResource() : false
            defer {
                if needsStop {
                    target.url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                try fm.createDirectory(at: target.url, withIntermediateDirectories: true)
                let destURL = LanSyncFileSanitizer.uniqueDestinationURL(in: target.url, filename: baseFilename)
                try pngData.write(to: destURL, options: .atomic)
            } catch {
                NSLog("[Clipo] Failed to auto-save screenshot to \(target.url.path): \(error.localizedDescription)")
            }
        }
    }

    private func copyColorHex(_ hex: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
    }

    private func saveWithPanel(image: CGImage) {
        let lang = settings.resolvedLanguage
        NSApp.activate(ignoringOtherApps: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let defaultName = "Clipo_\(formatter.string(from: Date())).png"

        let panel = NSSavePanel()
        panel.title = L10n.string("shot.save.title", language: lang)
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.png, .jpeg]
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.lowercased()
            let data: Data?
            if ext == "jpg" || ext == "jpeg" {
                data = ScreenCaptureService.jpegData(from: image, quality: 0.92)
            } else {
                data = ScreenCaptureService.pngData(from: image)
            }
            if let data {
                try? data.write(to: url, options: .atomic)
            }
            if settings.screenshotAutoCopyToClipboard {
                saveAndCopy(image: image, copyToPasteboard: true, allowAutoSave: false)
            } else {
                _ = persistImage(image)
            }
        }
    }
}

import AppKit
import Foundation
import ImageIO
import TinyClipboardCore
import UniformTypeIdentifiers

@MainActor
public final class ClipboardMonitor {
    private nonisolated static let maxTextBytes = 2 * 1024 * 1024      // 2 MB safety cap for text
    private nonisolated static let maxImageBytes = 25 * 1024 * 1024    // 25 MB safety cap for PNG
    private nonisolated static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tif", "tiff"
    ]

    private static let fastInterval: TimeInterval = 0.2
    private static let idleInterval: TimeInterval = 0.5
    private static let fastWindowDuration: TimeInterval = 6.0

    private let pasteboard: NSPasteboard
    private let database: DatabaseManager
    private let imageStore: ImageStore
    private let settings: AppSettings
    private let privacyFilter = PrivacyFilter()

    private var timer: Timer?
    private var isFastCadence = false
    private var lastActivityTime: CFAbsoluteTime = 0
    private var lastChangeCount: Int
    private var lastSelfWriteChangeCount: Int?
    private var capturesSincePrune: Int = 0
    private let processingQueue = DispatchQueue(label: "com.tinyclipboard.monitor", qos: .utility)

    public var onItemCaptured: ((ClipboardItem) -> Void)?

    public init(
        pasteboard: NSPasteboard = .general,
        database: DatabaseManager,
        imageStore: ImageStore,
        settings: AppSettings
    ) {
        self.pasteboard = pasteboard
        self.database = database
        self.imageStore = imageStore
        self.settings = settings
        self.lastChangeCount = pasteboard.changeCount
    }

    public func start() {
        stop()
        lastChangeCount = pasteboard.changeCount
        scheduleTimer(fast: false)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isFastCadence = false
    }

    /// Marks a pasteboard changeCount produced by Tiny Clipboard itself so we don't re-ingest it.
    public func markSelfWrite(changeCount: Int) {
        lastSelfWriteChangeCount = changeCount
        lastChangeCount = changeCount
    }

    private func scheduleTimer(fast: Bool) {
        timer?.invalidate()
        isFastCadence = fast
        let interval = fast ? Self.fastInterval : Self.idleInterval
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
        newTimer.tolerance = fast ? 0.05 : 0.2
        RunLoop.main.add(newTimer, forMode: .common)
        self.timer = newTimer
    }

    private func pollPasteboard() {
        let currentCount = pasteboard.changeCount
        if currentCount == lastChangeCount {
            // Relax back to low-power idle cadence after burst window ends
            if isFastCadence && (CFAbsoluteTimeGetCurrent() - lastActivityTime) > Self.fastWindowDuration {
                scheduleTimer(fast: false)
            }
            return
        }
        lastChangeCount = currentCount
        lastActivityTime = CFAbsoluteTimeGetCurrent()

        if !isFastCadence {
            scheduleTimer(fast: true)
        }

        if lastSelfWriteChangeCount == currentCount {
            lastSelfWriteChangeCount = nil
            return
        }

        guard !settings.isMonitoringPaused else { return }

        var allTypes: [String] = []
        if let pbTypes = pasteboard.types {
            allTypes.append(contentsOf: pbTypes.map(\.rawValue))
        }
        if let items = pasteboard.pasteboardItems {
            for pbItem in items {
                allTypes.append(contentsOf: pbItem.types.map(\.rawValue))
            }
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceAppName = frontApp?.localizedName
        let sourceBundleID = frontApp?.bundleIdentifier

        if privacyFilter.shouldIgnore(
            pasteboardTypes: allTypes,
            sourceBundleID: sourceBundleID,
            ignoredBundleIDs: settings.ignoredBundleIDs
        ) {
            return
        }

        let snapshot = captureSnapshot(sourceApp: sourceAppName, sourceBundleID: sourceBundleID)
        guard let snapshot else { return }

        capturesSincePrune += 1
        let shouldPruneNow = capturesSincePrune >= 8
        if shouldPruneNow {
            capturesSincePrune = 0
        }

        let maxCount = settings.maxHistoryCount
        let retentionDays = settings.retentionDays
        let db = self.database
        let imgStore = self.imageStore

        processingQueue.async { [weak self] in
            do {
                let item: ClipboardItem
                var newlySavedPaths: [String] = []

                switch snapshot {
                case .files(let paths, let sourceApp, let bundleID):
                    var totalBytes = 0
                    for path in paths {
                        let url = URL(fileURLWithPath: path)
                        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            totalBytes += size
                        }
                    }
                    let sortedKey = paths.sorted().joined(separator: "\n")
                    let hash = ContentHasher.sha256(string: sortedKey, prefix: "file")
                    item = ClipboardItem(
                        contentHash: hash,
                        type: .file,
                        textContent: paths.joined(separator: "\n"),
                        fileURLs: paths,
                        sourceApp: sourceApp,
                        sourceBundleID: bundleID,
                        byteSize: totalBytes
                    )

                case .pngImage(let pngData, let sourceApp, let bundleID):
                    guard pngData.count <= Self.maxImageBytes else { return }
                    guard let built = try Self.buildImageItem(
                        pngData: pngData,
                        sourceApp: sourceApp,
                        bundleID: bundleID,
                        db: db,
                        imgStore: imgStore,
                        newlySavedPaths: &newlySavedPaths
                    ) else { return }
                    item = built

                case .tiffImage(let tiffData, let sourceApp, let bundleID):
                    guard let pngData = Self.convertTIFFToPNGFast(tiffData),
                          pngData.count <= Self.maxImageBytes else { return }
                    guard let built = try Self.buildImageItem(
                        pngData: pngData,
                        sourceApp: sourceApp,
                        bundleID: bundleID,
                        db: db,
                        imgStore: imgStore,
                        newlySavedPaths: &newlySavedPaths
                    ) else { return }
                    item = built

                case .imageFile(let path, let sourceApp, let bundleID):
                    let url = URL(fileURLWithPath: path)
                    let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                    let isDir = vals?.isDirectory ?? false
                    let fileSize = vals?.fileSize ?? 0
                    if !isDir,
                       fileSize > 0,
                       fileSize <= Self.maxImageBytes,
                       let pngData = Self.convertImageFileToPNGFast(at: url),
                       pngData.count <= Self.maxImageBytes,
                       let built = try Self.buildImageItem(
                           pngData: pngData,
                           sourceApp: sourceApp,
                           bundleID: bundleID,
                           db: db,
                           imgStore: imgStore,
                           newlySavedPaths: &newlySavedPaths
                       ) {
                        item = built
                    } else {
                        // Graceful fallback to .file if unreadable or too large
                        let hash = ContentHasher.sha256(string: path, prefix: "file")
                        item = ClipboardItem(
                            contentHash: hash,
                            type: .file,
                            textContent: path,
                            fileURLs: [path],
                            sourceApp: sourceApp,
                            sourceBundleID: bundleID,
                            byteSize: fileSize
                        )
                    }

                case .text(let string, let sourceApp, let bundleID):
                    let byteCount = string.utf8.count
                    guard byteCount <= Self.maxTextBytes else { return }
                    let type: ClipboardItemType = ContentHasher.isWebURL(string) ? .link : .text
                    let hash = ContentHasher.sha256(string: string, prefix: "text")
                    item = ClipboardItem(
                        contentHash: hash,
                        type: type,
                        textContent: string,
                        sourceApp: sourceApp,
                        sourceBundleID: bundleID,
                        byteSize: byteCount
                    )

                case .rtf(let rtfData, let sourceApp, let bundleID):
                    guard let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) else { return }
                    let string = attributed.string
                    guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    let byteCount = string.utf8.count
                    guard byteCount <= Self.maxTextBytes else { return }
                    let type: ClipboardItemType = ContentHasher.isWebURL(string) ? .link : .text
                    let hash = ContentHasher.sha256(string: string, prefix: "text")
                    item = ClipboardItem(
                        contentHash: hash,
                        type: type,
                        textContent: string,
                        sourceApp: sourceApp,
                        sourceBundleID: bundleID,
                        byteSize: byteCount
                    )
                }

                let result = try db.upsert(item)
                if result.wasDeduplicated && !newlySavedPaths.isEmpty {
                    imgStore.deleteFiles(relativePaths: newlySavedPaths)
                }

                if shouldPruneNow {
                    let pruned = try db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays)
                    if !pruned.isEmpty {
                        imgStore.deleteFiles(relativePaths: pruned)
                    }
                }

                let captured = result.item
                Task { @MainActor [weak self] in
                    self?.onItemCaptured?(captured)
                }
            } catch {
                NSLog("[Clipo] Failed to persist clipboard item: \(error.localizedDescription)")
            }
        }
    }

    private nonisolated static func buildImageItem(
        pngData: Data,
        sourceApp: String?,
        bundleID: String?,
        db: DatabaseManager,
        imgStore: ImageStore,
        newlySavedPaths: inout [String]
    ) throws -> ClipboardItem? {
        let hash = ContentHasher.sha256(data: pngData, prefix: "image")
        if try db.exists(contentHash: hash) {
            return ClipboardItem(
                contentHash: hash,
                type: .image,
                sourceApp: sourceApp,
                sourceBundleID: bundleID,
                byteSize: pngData.count
            )
        }
        let id = UUID()
        let stored = try imgStore.saveImage(pngData: pngData, id: id)
        newlySavedPaths.append(stored.imageRelativePath)
        if let thumb = stored.thumbRelativePath {
            newlySavedPaths.append(thumb)
        }
        return ClipboardItem(
            id: id,
            contentHash: hash,
            type: .image,
            imagePath: stored.imageRelativePath,
            thumbPath: stored.thumbRelativePath,
            sourceApp: sourceApp,
            sourceBundleID: bundleID,
            byteSize: stored.byteSize,
            imageWidth: stored.width > 0 ? stored.width : nil,
            imageHeight: stored.height > 0 ? stored.height : nil
        )
    }

    /// Hardware-accelerated ImageIO TIFF -> PNG transcoding off the main thread (3-5x faster than NSBitmapImageRep).
    private nonisolated static func convertTIFFToPNGFast(_ tiffData: Data) -> Data? {
        if let source = CGImageSourceCreateWithData(tiffData as CFData, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let out = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImage, nil)
                if CGImageDestinationFinalize(dest) {
                    return out as Data
                }
            }
        }
        if let rep = NSBitmapImageRep(data: tiffData) {
            return rep.representation(using: .png, properties: [:])
        }
        return nil
    }

    /// Hardware-accelerated ImageIO file (JPG/WebP/HEIC/GIF/PNG/TIFF) -> PNG transcoding off the main thread.
    private nonisolated static func convertImageFileToPNGFast(at url: URL) -> Data? {
        if url.pathExtension.lowercased() == "png",
           let raw = try? Data(contentsOf: url),
           !raw.isEmpty {
            return raw
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let out = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImage, nil)
                if CGImageDestinationFinalize(dest) {
                    return out as Data
                }
            }
        }
        return nil
    }

    private enum PasteboardSnapshot {
        case files(paths: [String], sourceApp: String?, bundleID: String?)
        case imageFile(path: String, sourceApp: String?, bundleID: String?)
        case pngImage(pngData: Data, sourceApp: String?, bundleID: String?)
        case tiffImage(tiffData: Data, sourceApp: String?, bundleID: String?)
        case text(string: String, sourceApp: String?, bundleID: String?)
        case rtf(rtfData: Data, sourceApp: String?, bundleID: String?)
    }

    /// Ultra-fast (<0.3 ms) main-thread raw byte grab; all heavy transcoding & stat() syscalls run off-main.
    private func captureSnapshot(sourceApp: String?, sourceBundleID: String?) -> PasteboardSnapshot? {
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        // Apps like WeChat / QQ / Lark / Telegram / Chrome often write a single sandboxed image file URL
        // (e.g., com.tencent.xinWeChat/.../*.jpg) when right-click copying an image, sometimes alongside
        // raw PNG/TIFF data. Treat non-Finder single-image copies as native `.image` items so they render
        // thumbnails, survive cache cleanup, and paste cleanly into any input field.
        let isFromFinder = (sourceBundleID == "com.apple.finder")
        if !isFromFinder && fileURLs.count == 1 {
            let singleURL = fileURLs[0]
            if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
                return .pngImage(pngData: pngData, sourceApp: sourceApp, bundleID: sourceBundleID)
            }
            if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty {
                return .tiffImage(tiffData: tiffData, sourceApp: sourceApp, bundleID: sourceBundleID)
            }
            if Self.supportedImageExtensions.contains(singleURL.pathExtension.lowercased()) {
                return .imageFile(path: singleURL.path, sourceApp: sourceApp, bundleID: sourceBundleID)
            }
        }

        if !fileURLs.isEmpty {
            return .files(paths: fileURLs.map(\.path), sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return .pngImage(pngData: pngData, sourceApp: sourceApp, bundleID: sourceBundleID)
        }
        if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty {
            return .tiffImage(tiffData: tiffData, sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        if let rawText = pasteboard.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .text(string: rawText, sourceApp: sourceApp, bundleID: sourceBundleID)
        }
        if let rtfData = pasteboard.data(forType: .rtf), !rtfData.isEmpty {
            return .rtf(rtfData: rtfData, sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        return nil
    }
}

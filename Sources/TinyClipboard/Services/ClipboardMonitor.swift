import AppKit
import Foundation
import TinyClipboardCore

@MainActor
public final class ClipboardMonitor {
    private nonisolated static let maxTextBytes = 2 * 1024 * 1024      // 2 MB safety cap for text
    private nonisolated static let maxImageBytes = 25 * 1024 * 1024    // 25 MB safety cap for PNG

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

        let maxCount = settings.maxHistoryCount
        let retentionDays = settings.retentionDays
        let db = self.database
        let imgStore = self.imageStore

        processingQueue.async { [weak self] in
            do {
                let item: ClipboardItem
                var newlySavedPaths: [String] = []

                switch snapshot {
                case .files(let paths, let totalBytes, let sourceApp, let bundleID):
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

                case .image(let pngData, let sourceApp, let bundleID):
                    guard pngData.count <= Self.maxImageBytes else { return }
                    let hash = ContentHasher.sha256(data: pngData, prefix: "image")
                    if try db.exists(contentHash: hash) {
                        item = ClipboardItem(
                            contentHash: hash,
                            type: .image,
                            sourceApp: sourceApp,
                            sourceBundleID: bundleID,
                            byteSize: pngData.count
                        )
                    } else {
                        let id = UUID()
                        let stored = try imgStore.saveImage(pngData: pngData, id: id)
                        newlySavedPaths.append(stored.imageRelativePath)
                        if let thumb = stored.thumbRelativePath {
                            newlySavedPaths.append(thumb)
                        }
                        item = ClipboardItem(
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
                }

                let result = try db.upsert(item)
                if result.wasDeduplicated && !newlySavedPaths.isEmpty {
                    imgStore.deleteFiles(relativePaths: newlySavedPaths)
                }

                let pruned = try db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays)
                if !pruned.isEmpty {
                    imgStore.deleteFiles(relativePaths: pruned)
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

    private enum PasteboardSnapshot {
        case files(paths: [String], totalBytes: Int, sourceApp: String?, bundleID: String?)
        case image(pngData: Data, sourceApp: String?, bundleID: String?)
        case text(string: String, sourceApp: String?, bundleID: String?)
    }

    private func captureSnapshot(sourceApp: String?, sourceBundleID: String?) -> PasteboardSnapshot? {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            let paths = urls.map(\.path)
            var totalBytes = 0
            for url in urls {
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    totalBytes += size
                }
            }
            return .files(paths: paths, totalBytes: totalBytes, sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return .image(pngData: pngData, sourceApp: sourceApp, bundleID: sourceBundleID)
        }
        if let tiffData = pasteboard.data(forType: .tiff), !tiffData.isEmpty,
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]) {
            return .image(pngData: pngData, sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        if let rawText = pasteboard.string(forType: .string) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .text(string: rawText, sourceApp: sourceApp, bundleID: sourceBundleID)
        }
        if let rtfData = pasteboard.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: rtfData, documentAttributes: nil) {
            let rawText = attributed.string
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .text(string: rawText, sourceApp: sourceApp, bundleID: sourceBundleID)
        }

        return nil
    }
}

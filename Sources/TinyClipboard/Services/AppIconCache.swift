import AppKit
import Foundation

@MainActor
public final class AppIconCache: ObservableObject {
    public static let shared = AppIconCache()

    /// Incremented whenever an off-main image decode finishes; avoids per-row ObservableObject churn.
    @Published public private(set) var imageRevision: UInt64 = 0

    private var iconCache: [String: NSImage] = [:]
    private var cachedMascot: NSImage?
    private var cachedTemplateMark: NSImage?
    private var inFlightPaths: Set<String> = []
    private let decodeQueue = DispatchQueue(label: "com.clipo.image.decode", qos: .userInitiated, attributes: .concurrent)

    private let thumbCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 200
        c.totalCostLimit = 8 * 1024 * 1024 // ~8 MB max for thumbnails
        return c
    }()

    private let previewImageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 8
        c.totalCostLimit = 18 * 1024 * 1024 // ~18 MB max for full previews while panel is open
        return c
    }()

    private init() {}

    public var mascotLogo: NSImage? {
        if let cachedMascot { return cachedMascot }
        if let url = Bundle.main.url(forResource: "MascotLogo", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            cachedMascot = img
            return img
        }
        return NSApp.applicationIconImage
    }

    public var templateMark: NSImage? {
        if let cachedTemplateMark { return cachedTemplateMark }
        if let url = Bundle.main.url(forResource: "SearchIcon@2x", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.isTemplate = true
            cachedTemplateMark = img
            return img
        }
        return nil
    }

    public func icon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let cached = iconCache[bundleID] {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 18, height: 18)
        iconCache[bundleID] = icon
        return icon
    }

    /// O(1) cache lookup; schedules off-main decoding automatically on cache miss with zero per-row allocations.
    public func thumbnail(for url: URL?) -> NSImage? {
        guard let url else { return nil }
        let key = url.path
        if let hit = thumbCache.object(forKey: key as NSString) {
            return hit
        }
        scheduleDecode(url: url, isThumbnail: true)
        return nil
    }

    /// O(1) cache lookup for full-resolution preview image; schedules background decode on miss.
    public func previewImage(for url: URL?) -> NSImage? {
        guard let url else { return nil }
        let key = url.path
        if let hit = previewImageCache.object(forKey: key as NSString) {
            return hit
        }
        scheduleDecode(url: url, isThumbnail: false)
        return nil
    }

    /// Pre-warms visible thumbnails off the main thread when the panel opens.
    public func prewarmThumbnails(urls: [URL]) {
        for url in urls {
            let key = url.path
            if thumbCache.object(forKey: key as NSString) == nil {
                scheduleDecode(url: url, isThumbnail: true)
            }
        }
    }

    private func scheduleDecode(url: URL, isThumbnail: Bool) {
        let flightKey = (isThumbnail ? "t:" : "p:") + url.path
        guard !inFlightPaths.contains(flightKey) else { return }
        inFlightPaths.insert(flightKey)
        let pathKey = url.path

        decodeQueue.async { [weak self] in
            let decoded: NSImage?
            let cost: Int
            if let image = NSImage(contentsOf: url) {
                _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                cost = max(1, Int(image.size.width * image.size.height * 4))
                decoded = image
            } else {
                cost = 0
                decoded = nil
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlightPaths.remove(flightKey)
                if let decoded {
                    if isThumbnail {
                        self.thumbCache.setObject(decoded, forKey: pathKey as NSString, cost: cost)
                    } else {
                        self.previewImageCache.setObject(decoded, forKey: pathKey as NSString, cost: cost)
                    }
                    self.imageRevision &+= 1
                }
            }
        }
    }

    public func evictImage(at url: URL) {
        let key = url.path as NSString
        thumbCache.removeObject(forKey: key)
        previewImageCache.removeObject(forKey: key)
    }

    /// Frees full-resolution preview bitmaps when the panel hides to keep idle RAM ultra-low.
    public func evictPreviewCache() {
        previewImageCache.removeAllObjects()
    }

    public func clearImageCaches() {
        thumbCache.removeAllObjects()
        previewImageCache.removeAllObjects()
        imageRevision &+= 1
    }
}

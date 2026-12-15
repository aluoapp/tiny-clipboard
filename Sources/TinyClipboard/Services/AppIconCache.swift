import AppKit
import Foundation

@MainActor
public final class AppIconCache {
    public static let shared = AppIconCache()
    private var iconCache: [String: NSImage] = [:]
    private var cachedMascot: NSImage?
    private var cachedTemplateMark: NSImage?
    private let decodeQueue = DispatchQueue(label: "com.tinyclipboard.image.decode", qos: .userInitiated, attributes: .concurrent)

    private let thumbCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 160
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

    public func cachedThumbnail(at url: URL) -> NSImage? {
        thumbCache.object(forKey: url.path as NSString)
    }

    public func loadThumbnailAsync(at url: URL, completion: @escaping @MainActor (NSImage?) -> Void) {
        let pathKey = url.path
        if let cached = thumbCache.object(forKey: pathKey as NSString) {
            completion(cached)
            return
        }
        decodeQueue.async { [weak self] in
            guard let image = NSImage(contentsOf: url) else {
                Task { @MainActor in completion(nil) }
                return
            }
            _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let cost = max(1, Int(image.size.width * image.size.height * 4))
            Task { @MainActor [weak self] in
                self?.thumbCache.setObject(image, forKey: pathKey as NSString, cost: cost)
                completion(image)
            }
        }
    }

    public func cachedPreviewImage(at url: URL) -> NSImage? {
        previewImageCache.object(forKey: url.path as NSString)
    }

    public func loadPreviewImageAsync(at url: URL, completion: @escaping @MainActor (NSImage?) -> Void) {
        let pathKey = url.path
        if let cached = previewImageCache.object(forKey: pathKey as NSString) {
            completion(cached)
            return
        }
        decodeQueue.async { [weak self] in
            guard let image = NSImage(contentsOf: url) else {
                Task { @MainActor in completion(nil) }
                return
            }
            _ = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let cost = max(1, Int(image.size.width * image.size.height * 4))
            Task { @MainActor [weak self] in
                self?.previewImageCache.setObject(image, forKey: pathKey as NSString, cost: cost)
                completion(image)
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
    }
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct StoredImageInfo: Sendable {
    public let imageRelativePath: String
    public let thumbRelativePath: String?
    public let width: Int
    public let height: Int
    public let byteSize: Int
}

public final class ImageStore: @unchecked Sendable {
    public let baseDirectory: URL
    private let imagesDirectory: URL
    private let thumbsDirectory: URL
    private let fileManager: FileManager

    public init(baseDirectory: URL, fileManager: FileManager = .default) throws {
        self.baseDirectory = baseDirectory
        self.imagesDirectory = baseDirectory.appendingPathComponent("images", isDirectory: true)
        self.thumbsDirectory = baseDirectory.appendingPathComponent("thumbs", isDirectory: true)
        self.fileManager = fileManager

        try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
    }

    public func saveImage(pngData: Data, id: UUID = UUID()) throws -> StoredImageInfo {
        let imageRel = "images/\(id.uuidString).png"
        let imageURL = baseDirectory.appendingPathComponent(imageRel)
        try pngData.write(to: imageURL, options: .atomic)

        var width = 0
        var height = 0
        var thumbRel: String?

        if let source = CGImageSourceCreateWithData(pngData as CFData, nil) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 180
            ]
            if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let candidateRel = "thumbs/\(id.uuidString).jpg"
                let thumbURL = baseDirectory.appendingPathComponent(candidateRel)
                if let dest = CGImageDestinationCreateWithURL(
                    thumbURL as CFURL,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) {
                    let saveProps: [CFString: Any] = [
                        kCGImageDestinationLossyCompressionQuality: 0.78
                    ]
                    CGImageDestinationAddImage(dest, cgThumb, saveProps as CFDictionary)
                    if CGImageDestinationFinalize(dest) {
                        thumbRel = candidateRel
                    }
                }
            }
        }

        return StoredImageInfo(
            imageRelativePath: imageRel,
            thumbRelativePath: thumbRel,
            width: width,
            height: height,
            byteSize: pngData.count
        )
    }

    public func url(forRelativePath relativePath: String?) -> URL? {
        guard let relativePath, !relativePath.isEmpty else { return nil }
        return baseDirectory.appendingPathComponent(relativePath)
    }

    public func deleteFiles(relativePaths: [String]) {
        for path in relativePaths where !path.isEmpty {
            let fullURL = baseDirectory.appendingPathComponent(path)
            try? fileManager.removeItem(at: fullURL)
        }
    }

    public func totalDiskUsageBytes() -> Int64 {
        var total: Int64 = 0
        for dir in [imagesDirectory, thumbsDirectory] {
            guard let enumerator = fileManager.enumerator(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
        }
        return total
    }
}

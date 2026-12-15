import CryptoKit
import Foundation

public enum ClipboardItemType: String, Codable, CaseIterable, Sendable {
    case text
    case link
    case image
    case file

    public var displayName: String {
        displayName(in: .zhHans)
    }

    public func displayName(in language: ResolvedLanguage) -> String {
        L10n.string("type.\(rawValue)", language: language)
    }

    public var symbolName: String {
        switch self {
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

public enum ClipboardFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case text
    case link
    case image
    case file
    case pinned

    public var id: String { rawValue }

    public var title: String {
        title(in: .zhHans)
    }

    public func title(in language: ResolvedLanguage) -> String {
        L10n.string("filter.\(rawValue)", language: language)
    }

    public var symbolName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .text: return "doc.text"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "folder"
        case .pinned: return "pin.fill"
        }
    }

    public var itemType: ClipboardItemType? {
        switch self {
        case .text: return .text
        case .link: return .link
        case .image: return .image
        case .file: return .file
        case .all, .pinned: return nil
        }
    }
}

public struct ClipboardItem: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let contentHash: String
    public let type: ClipboardItemType
    public let textContent: String?
    public let imagePath: String?
    public let thumbPath: String?
    public let fileURLs: [String]
    public let sourceApp: String?
    public let sourceBundleID: String?
    public let byteSize: Int
    public let imageWidth: Int?
    public let imageHeight: Int?
    public var isPinned: Bool
    public let createdAt: Date
    public var lastUsedAt: Date

    public init(
        id: UUID = UUID(),
        contentHash: String,
        type: ClipboardItemType,
        textContent: String? = nil,
        imagePath: String? = nil,
        thumbPath: String? = nil,
        fileURLs: [String] = [],
        sourceApp: String? = nil,
        sourceBundleID: String? = nil,
        byteSize: Int = 0,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        isPinned: Bool = false,
        createdAt: Date = Date(),
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.contentHash = contentHash
        self.type = type
        self.textContent = textContent
        self.imagePath = imagePath
        self.thumbPath = thumbPath
        self.fileURLs = fileURLs
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public var previewTitle: String {
        previewTitle(in: .zhHans)
    }

    /// Concise single/two-line display title for the history list.
    public func previewTitle(in language: ResolvedLanguage) -> String {
        switch type {
        case .text, .link:
            guard let text = textContent else { return L10n.string("item.empty", language: language) }
            let lines = text
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let joined = lines.prefix(2).joined(separator: " ")
            if joined.isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return String(joined.prefix(160))
        case .image:
            if let w = imageWidth, let h = imageHeight {
                return L10n.format("item.image_size", language: language, w, h)
            }
            return L10n.string("item.image", language: language)
        case .file:
            if fileURLs.count == 1, let first = fileURLs.first {
                return URL(fileURLWithPath: first).lastPathComponent
            } else if fileURLs.count > 1, let first = fileURLs.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                let others = language == .en ? (fileURLs.count - 1) : fileURLs.count
                return L10n.format("item.multi_files", language: language, name, others)
            }
            return textContent ?? L10n.string("type.file", language: language)
        }
    }

    public var characterCount: Int {
        textContent?.count ?? 0
    }

    public var lineCount: Int {
        guard let text = textContent, !text.isEmpty else { return 0 }
        return text.components(separatedBy: .newlines).count
    }

    public var urlHost: String? {
        guard type == .link,
              let raw = textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw) else {
            return nil
        }
        return url.host
    }

    /// Detects a standalone hex color string like #FF5733 or #38BDF8AA.
    public var hexColorComponents: (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard type == .text, let raw = textContent?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        guard raw.hasPrefix("#") else { return nil }
        let hex = String(raw.dropFirst())
        guard hex.count == 6 || hex.count == 8,
              hex.allSatisfy({ $0.isHexDigit }),
              let value = UInt64(hex, radix: 16) else {
            return nil
        }
        if hex.count == 6 {
            let r = Double((value & 0xFF0000) >> 16) / 255.0
            let g = Double((value & 0x00FF00) >> 8) / 255.0
            let b = Double(value & 0x0000FF) / 255.0
            return (r, g, b, 1.0)
        } else {
            let r = Double((value & 0xFF000000) >> 24) / 255.0
            let g = Double((value & 0x00FF0000) >> 16) / 255.0
            let b = Double((value & 0x0000FF00) >> 8) / 255.0
            let a = Double(value & 0x000000FF) / 255.0
            return (r, g, b, a)
        }
    }

    public var formattedSize: String {
        formattedSize(in: .zhHans)
    }

    public func formattedSize(in language: ResolvedLanguage) -> String {
        switch type {
        case .text, .link:
            return L10n.format("item.chars", language: language, characterCount)
        case .image, .file:
            return ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
        }
    }

    public func relativeTimeString(now: Date = Date(), language: ResolvedLanguage = .zhHans) -> String {
        L10n.relativeTime(from: lastUsedAt, now: now, language: language)
    }
}

public enum ContentHasher {
    public static func sha256(string: String, prefix: String = "") -> String {
        let combined = prefix.isEmpty ? string : "\(prefix)::\(string)"
        return sha256(data: Data(combined.utf8))
    }

    public static func sha256(data: Data, prefix: String = "") -> String {
        var hasher = SHA256()
        if !prefix.isEmpty {
            hasher.update(data: Data("\(prefix)::".utf8))
        }
        hasher.update(data: data)
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func isWebURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              host.contains(".") || host == "localhost" else {
            return false
        }
        return true
    }
}

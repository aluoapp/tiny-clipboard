import Foundation

/// A single titlebar color swatch (background + high-contrast foreground text/icon hex).
public struct FloatingCardSwatch: Equatable, Sendable {
    public let name: String
    public let backgroundHex: String
    public let foregroundHex: String
    public let borderHex: String

    public init(name: String, backgroundHex: String, foregroundHex: String, borderHex: String? = nil) {
        self.name = name
        self.backgroundHex = backgroundHex
        self.foregroundHex = foregroundHex
        self.borderHex = borderHex ?? backgroundHex
    }

    public var backgroundRGB: (r: Double, g: Double, b: Double) {
        Self.parseHex(backgroundHex)
    }

    public var foregroundRGB: (r: Double, g: Double, b: Double) {
        Self.parseHex(foregroundHex)
    }

    public var borderRGB: (r: Double, g: Double, b: Double) {
        Self.parseHex(borderHex)
    }

    public static func parseHex(_ hex: String) -> (r: Double, g: Double, b: Double) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return (0.5, 0.5, 0.5)
        }
        return (
            Double((val >> 16) & 0xFF) / 255.0,
            Double((val >> 8) & 0xFF) / 255.0,
            Double(val & 0xFF) / 255.0
        )
    }
}

/// Curated multi-card titlebar color combinations inspired by Executive Business & Campus Morandi palettes.
public enum FloatingCardPalette: String, CaseIterable, Codable, Identifiable, Sendable {
    case morandi
    case business
    case campusVivid
    case campusPastel
    case minimal

    public var id: String { rawValue }

    public func title(in language: ResolvedLanguage) -> String {
        L10n.string("float.palette.\(rawValue).title", language: language)
    }

    public func subtitle(in language: ResolvedLanguage) -> String {
        L10n.string("float.palette.\(rawValue).desc", language: language)
    }

    /// Ordered distinct titlebar swatches cycled across popped-out floating cards.
    /// Empty for `.minimal`, which falls back to native translucent glass.
    public var swatches: [FloatingCardSwatch] {
        switch self {
        case .morandi:
            // Curated low-saturation midtones from Executive Business & Campus Morandi guides
            return [
                FloatingCardSwatch(name: "冷静灰蓝", backgroundHex: "#4B748F", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "墨绿柔雾", backgroundHex: "#4D7A6D", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "烟熏酒粉", backgroundHex: "#A84E58", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "暖调驼棕", backgroundHex: "#876C5A", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "紫藤柔紫", backgroundHex: "#9C6FC9", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "古籍苔绿", backgroundHex: "#67754A", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "深海靛蓝", backgroundHex: "#4B72A7", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "冷调石墨", backgroundHex: "#565D68", foregroundHex: "#FFFFFF")
            ]

        case .business:
            // Deep executive tones from 《职场高级商务风配色方案》
            return [
                FloatingCardSwatch(name: "冷静钢蓝", backgroundHex: "#284D67", foregroundHex: "#F4F7FA"),
                FloatingCardSwatch(name: "墨绿商务", backgroundHex: "#2A574A", foregroundHex: "#F2F7F5"),
                FloatingCardSwatch(name: "酒红商务", backgroundHex: "#8C2D38", foregroundHex: "#FFF5F6"),
                FloatingCardSwatch(name: "棕金商务", backgroundHex: "#634C3D", foregroundHex: "#FAF6F2"),
                FloatingCardSwatch(name: "深海商务蓝", backgroundHex: "#22497E", foregroundHex: "#F2F6FC"),
                FloatingCardSwatch(name: "普鲁士蓝", backgroundHex: "#1B3B55", foregroundHex: "#F0F5FA"),
                FloatingCardSwatch(name: "藏青雅灰", backgroundHex: "#26425B", foregroundHex: "#F2F6FA"),
                FloatingCardSwatch(name: "炭灰商务", backgroundHex: "#373F4A", foregroundHex: "#F4F6F8")
            ]

        case .campusVivid:
            // Expressive tones from 《校园美学渐变色彩风格》
            return [
                FloatingCardSwatch(name: "泳池水青", backgroundHex: "#357191", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "樱粉步道", backgroundHex: "#E75BA1", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "晴空球场", backgroundHex: "#3A92E6", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "古籍苔绿", backgroundHex: "#67754A", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "橘子汽水", backgroundHex: "#E66A34", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "紫藤花廊", backgroundHex: "#6A4BA8", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "礼堂幕红", backgroundHex: "#8B2A2A", foregroundHex: "#FFFFFF"),
                FloatingCardSwatch(name: "旧书纸棕", backgroundHex: "#B98B1A", foregroundHex: "#FFFFFF")
            ]

        case .campusPastel:
            // Soft pastel sticky-note tints from 《校园美学渐变色彩风格》 with crisp deep text
            return [
                FloatingCardSwatch(name: "水青浅蓝", backgroundHex: "#AFDCEC", foregroundHex: "#144D5C", borderHex: "#6BC0D1"),
                FloatingCardSwatch(name: "樱粉薄雾", backgroundHex: "#F6C9D5", foregroundHex: "#7A1F4D", borderHex: "#F090B0"),
                FloatingCardSwatch(name: "晴空云蓝", backgroundHex: "#99D0FF", foregroundHex: "#124285", borderHex: "#3A92E6"),
                FloatingCardSwatch(name: "苔绿浅芽", backgroundHex: "#D9D9AF", foregroundHex: "#3A4A33", borderHex: "#9BAB52"),
                FloatingCardSwatch(name: "汽水暖橙", backgroundHex: "#FFE9A6", foregroundHex: "#7A3B10", borderHex: "#F8B36B"),
                FloatingCardSwatch(name: "紫藤淡雾", backgroundHex: "#D3CFFD", foregroundHex: "#3E2873", borderHex: "#9C6FC9"),
                FloatingCardSwatch(name: "书纸奶咖", backgroundHex: "#D8CFC5", foregroundHex: "#4E341E", borderHex: "#C2B9A3"),
                FloatingCardSwatch(name: "幕红浅樱", backgroundHex: "#E2A9A9", foregroundHex: "#501313", borderHex: "#AB6363")
            ]

        case .minimal:
            return []
        }
    }

    public func swatch(at index: Int) -> FloatingCardSwatch? {
        let list = swatches
        guard !list.isEmpty else { return nil }
        let safeIdx = ((index % list.count) + list.count) % list.count
        return list[safeIdx]
    }
}

/// Default or uniform size preset for floating desktop cards.
public enum FloatingCardSizePreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto
    case compact
    case medium
    case large

    public var id: String { rawValue }

    /// Concrete fixed dimensions when not `.auto`.
    public var fixedSize: (width: Double, height: Double)? {
        switch self {
        case .auto: return nil
        case .compact: return (240, 140)
        case .medium: return (300, 200)
        case .large: return (420, 300)
        }
    }

    /// Concrete size used for uniform-sizing actions (falls back to `.medium` if `.auto`).
    public var uniformSize: (width: Double, height: Double) {
        fixedSize ?? (300, 200)
    }

    public func title(in language: ResolvedLanguage) -> String {
        L10n.string("float.size.\(rawValue)", language: language)
    }

    public static let explicitPresets: [FloatingCardSizePreset] = [.compact, .medium, .large]
}

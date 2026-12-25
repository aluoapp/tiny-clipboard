import CoreGraphics
import Foundation

public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case select
    case rect
    case ellipse
    case arrow
    case line
    case pen
    case highlighter
    case mosaic
    case text
    case step

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .mosaic: return "checkerboard.rectangle"
        case .text: return "textformat"
        case .step: return "1.circle.fill"
        }
    }

    public var shortcutHint: String {
        switch self {
        case .select: return "V"
        case .rect: return "1"
        case .ellipse: return "2"
        case .arrow: return "3"
        case .line: return "4"
        case .pen: return "5"
        case .highlighter: return "6"
        case .mosaic: return "7"
        case .text: return "8"
        case .step: return "9"
        }
    }

    public var supportsStrokeColor: Bool {
        self != .mosaic && self != .select
    }

    public var supportsLineWidth: Bool {
        switch self {
        case .rect, .ellipse, .arrow, .line, .pen, .highlighter, .mosaic:
            return true
        case .select, .text, .step:
            return false
        }
    }

    public var supportsFillToggle: Bool {
        self == .rect || self == .ellipse
    }
}

public enum MosaicStyle: String, CaseIterable, Identifiable, Sendable {
    case pixelate
    case blur

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .pixelate: return "square.grid.3x3.fill"
        case .blur: return "drop.fill"
        }
    }
}

public struct AnnotationColor: Equatable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public static let red = AnnotationColor(red: 0.96, green: 0.24, blue: 0.24)
    public static let orange = AnnotationColor(red: 1.00, green: 0.56, blue: 0.14)
    public static let yellow = AnnotationColor(red: 1.00, green: 0.82, blue: 0.14)
    public static let green = AnnotationColor(red: 0.19, green: 0.78, blue: 0.35)
    public static let blue = AnnotationColor(red: 0.11, green: 0.53, blue: 0.98)
    public static let purple = AnnotationColor(red: 0.69, green: 0.32, blue: 0.87)
    public static let white = AnnotationColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let black = AnnotationColor(red: 0.08, green: 0.08, blue: 0.10)

    public static let palette: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black
    ]
}

public enum AnnotationLineWidth: CGFloat, CaseIterable, Identifiable, Sendable {
    case thin = 2.5
    case medium = 4.5
    case thick = 8.0

    public var id: CGFloat { rawValue }

    public var dotSize: CGFloat {
        switch self {
        case .thin: return 5
        case .medium: return 8
        case .thick: return 12
        }
    }

    public var mosaicScale: CGFloat {
        switch self {
        case .thin: return 12
        case .medium: return 20
        case .thick: return 32
        }
    }

    public var highlighterWidth: CGFloat {
        switch self {
        case .thin: return 12
        case .medium: return 20
        case .thick: return 30
        }
    }
}

public struct CodablePoint: Equatable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

/// Immutable annotation element stored in top-left image/canvas coordinates (origin at top-left, +y downward).
public struct AnnotationItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var tool: AnnotationTool
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var color: AnnotationColor
    public var lineWidth: CGFloat
    public var isFilled: Bool
    public var mosaicStyle: MosaicStyle
    public var text: String
    public var fontSize: CGFloat
    public var stepNumber: Int

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        startPoint: CGPoint,
        endPoint: CGPoint,
        points: [CGPoint] = [],
        color: AnnotationColor = .red,
        lineWidth: CGFloat = AnnotationLineWidth.medium.rawValue,
        isFilled: Bool = false,
        mosaicStyle: MosaicStyle = .pixelate,
        text: String = "",
        fontSize: CGFloat = 18,
        stepNumber: Int = 1
    ) {
        self.id = id
        self.tool = tool
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.color = color
        self.lineWidth = lineWidth
        self.isFilled = isFilled
        self.mosaicStyle = mosaicStyle
        self.text = text
        self.fontSize = fontSize
        self.stepNumber = stepNumber
    }

    public var normalizedRect: CGRect {
        let x = min(startPoint.x, endPoint.x)
        let y = min(startPoint.y, endPoint.y)
        let w = abs(endPoint.x - startPoint.x)
        let h = abs(endPoint.y - startPoint.y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public func translated(by delta: CGPoint) -> AnnotationItem {
        var copy = self
        copy.startPoint = CGPoint(x: startPoint.x + delta.x, y: startPoint.y + delta.y)
        copy.endPoint = CGPoint(x: endPoint.x + delta.x, y: endPoint.y + delta.y)
        copy.points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        return copy
    }

    /// Bounding box in canvas coordinates including stroke padding for hit-testing & selection handles.
    public var boundingBox: CGRect {
        switch tool {
        case .select:
            return .zero
        case .rect, .ellipse, .mosaic:
            if points.count >= 2 && tool == .mosaic {
                return Self.pointsBounds(points).insetBy(dx: -lineWidth * 2.5, dy: -lineWidth * 2.5)
            }
            return normalizedRect.insetBy(dx: -max(4, lineWidth), dy: -max(4, lineWidth))
        case .arrow, .line:
            return normalizedRect.insetBy(dx: -max(10, lineWidth * 2), dy: -max(10, lineWidth * 2))
        case .pen, .highlighter:
            let pad = tool == .highlighter ? max(12, lineWidth) : max(6, lineWidth)
            return Self.pointsBounds(points).insetBy(dx: -pad, dy: -pad)
        case .text:
            let lines = max(1, text.components(separatedBy: "\n").count)
            let maxLineChars = max(1, text.components(separatedBy: "\n").map(\.count).max() ?? 1)
            let estW = max(60, CGFloat(maxLineChars) * fontSize * 0.65 + 16)
            let estH = max(fontSize * 1.45, CGFloat(lines) * fontSize * 1.32 + 8)
            return CGRect(x: startPoint.x, y: startPoint.y, width: estW, height: estH)
        case .step:
            let r: CGFloat = max(13, lineWidth * 2.8)
            return CGRect(x: startPoint.x - r, y: startPoint.y - r, width: r * 2, height: r * 2)
        }
    }

    public func hitTest(point: CGPoint, tolerance: CGFloat = 10) -> Bool {
        switch tool {
        case .select:
            return false
        case .rect:
            let r = normalizedRect
            if isFilled {
                return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
            }
            let outer = r.insetBy(dx: -tolerance, dy: -tolerance)
            let inner = r.insetBy(dx: tolerance, dy: tolerance)
            return outer.contains(point) && (inner.isEmpty || !inner.contains(point))
        case .ellipse:
            let r = normalizedRect
            guard r.width > 0, r.height > 0 else { return false }
            let cx = r.midX, cy = r.midY
            let rx = max(1, r.width / 2), ry = max(1, r.height / 2)
            let nx = (point.x - cx) / rx
            let ny = (point.y - cy) / ry
            let dist = sqrt(nx * nx + ny * ny)
            if isFilled {
                return dist <= 1.0 + tolerance / min(rx, ry)
            }
            let band = tolerance / max(1, min(rx, ry))
            return abs(dist - 1.0) <= max(0.18, band)
        case .arrow, .line:
            return Self.distanceFromPoint(point, toSegmentA: startPoint, b: endPoint) <= max(tolerance, lineWidth + 4)
        case .pen, .highlighter:
            guard points.count >= 1 else { return false }
            if points.count == 1 {
                return hypot(point.x - points[0].x, point.y - points[0].y) <= max(tolerance, lineWidth + 4)
            }
            let thresh = max(tolerance, lineWidth + 4)
            for i in 1..<points.count {
                if Self.distanceFromPoint(point, toSegmentA: points[i - 1], b: points[i]) <= thresh {
                    return true
                }
            }
            return false
        case .mosaic:
            if points.count >= 2 {
                let thresh = max(tolerance, lineWidth * 3.0)
                for i in 1..<points.count {
                    if Self.distanceFromPoint(point, toSegmentA: points[i - 1], b: points[i]) <= thresh {
                        return true
                    }
                }
                return false
            }
            return normalizedRect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .text:
            return boundingBox.insetBy(dx: -4, dy: -4).contains(point)
        case .step:
            let r: CGFloat = max(14, lineWidth * 2.8) + 4
            return hypot(point.x - startPoint.x, point.y - startPoint.y) <= r
        }
    }

    private static func pointsBounds(_ pts: [CGPoint]) -> CGRect {
        guard let first = pts.first else { return .zero }
        var minX = first.x, maxX = first.x
        var minY = first.y, maxY = first.y
        for p in pts.dropFirst() {
            minX = min(minX, p.x)
            maxX = max(maxX, p.x)
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentA a: CGPoint, b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }
}

public extension HotkeyConfig {
    /// Default shortcut for area screenshot: Option + A (kVK_ANSI_A = 0)
    static let defaultScreenshot = HotkeyConfig(keyCode: 0, carbonModifiers: optionMask)

    /// Default shortcut for scrolling screenshot: Option + S (kVK_ANSI_S = 1)
    static let defaultScrollScreenshot = HotkeyConfig(keyCode: 1, carbonModifiers: optionMask)

    static let screenshotPresets: [(label: String, config: HotkeyConfig)] = [
        ("⌥ A", HotkeyConfig(keyCode: 0, carbonModifiers: optionMask)),
        ("⌘ ⇧ A", HotkeyConfig(keyCode: 0, carbonModifiers: cmdMask | shiftMask)),
        ("⌃ ⌥ A", HotkeyConfig(keyCode: 0, carbonModifiers: controlMask | optionMask))
    ]

    static let scrollScreenshotPresets: [(label: String, config: HotkeyConfig)] = [
        ("⌥ S", HotkeyConfig(keyCode: 1, carbonModifiers: optionMask)),
        ("⌘ ⇧ S", HotkeyConfig(keyCode: 1, carbonModifiers: cmdMask | shiftMask)),
        ("⌃ ⌥ S", HotkeyConfig(keyCode: 1, carbonModifiers: controlMask | optionMask))
    ]
}

public struct ScreenshotSaveDirectory: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var path: String
    public var bookmarkData: Data?

    public init(id: UUID = UUID(), path: String, bookmarkData: Data? = nil) {
        self.id = id
        self.path = path
        self.bookmarkData = bookmarkData
    }

    public var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

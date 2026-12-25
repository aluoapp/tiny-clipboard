import AppKit
import CoreGraphics
import CoreImage
import Foundation
import TinyClipboardCore

/// Renders all screenshot annotations in top-left canvas coordinates (origin top-left, +y downward).
/// Shared between interactive preview canvas and final high-resolution export so WYSIWYG matches 100%.
public final class AnnotationRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var mosaicCache: [MosaicCacheKey: CGImage] = [:]

    private struct MosaicCacheKey: Hashable {
        let style: MosaicStyle
        let scale: Int
    }

    public init() {}

    public func invalidateCache() {
        mosaicCache.removeAll()
    }

    /// Generates and caches a full pixelated or blurred version of the base image for ultra-fast mosaic brush/rect drawing.
    private func filteredMosaicImage(baseImage: CGImage, style: MosaicStyle, lineWidth: CGFloat) -> CGImage? {
        let scaleVal = Int(max(8, min(40, (lineWidth * 4.0).rounded())))
        let key = MosaicCacheKey(style: style, scale: scaleVal)
        if let cached = mosaicCache[key] {
            return cached
        }

        let input = CIImage(cgImage: baseImage)
        let extent = input.extent
        let output: CIImage?

        switch style {
        case .pixelate:
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(input, forKey: kCIInputImageKey)
            filter?.setValue(CGFloat(scaleVal), forKey: kCIInputScaleKey)
            filter?.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            output = filter?.outputImage?.cropped(to: extent)
        case .blur:
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(CGFloat(scaleVal) * 0.65, forKey: kCIInputRadiusKey)
            output = filter?.outputImage?.cropped(to: extent)
        }

        guard let out = output, let cg = Self.ciContext.createCGImage(out, from: extent) else {
            return nil
        }
        mosaicCache[key] = cg
        return cg
    }

    /// Draws the list of annotations into a **flipped** (`isFlipped == true`, origin top-left, +y down) CGContext.
    /// `canvasSize` is the logical size in points matching the annotation coordinate space.
    public func drawAnnotations(
        _ annotations: [AnnotationItem],
        activeDraft: AnnotationItem? = nil,
        selectedID: UUID? = nil,
        baseImage: CGImage,
        in ctx: CGContext,
        canvasSize: CGSize
    ) {
        let all = activeDraft.map { annotations + [$0] } ?? annotations
        for item in all {
            drawSingle(item, baseImage: baseImage, in: ctx, canvasSize: canvasSize)
            if item.id == selectedID {
                drawSelectionOutline(for: item, in: ctx)
            }
        }
    }

    /// Composites the base image and all annotations into a crisp full-resolution `CGImage`.
    public func renderCompositeImage(
        baseImage: CGImage,
        annotations: [AnnotationItem],
        logicalCanvasSize: CGSize
    ) -> CGImage? {
        let pxW = baseImage.width
        let pxH = baseImage.height
        guard pxW > 0, pxH > 0 else { return nil }
        if annotations.isEmpty {
            return baseImage
        }

        let colorSpace = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Draw base image in native unflipped coordinates
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))

        // Switch context to flipped top-left logical canvas space so annotation coordinates match 1:1
        ctx.saveGState()
        let scaleX = CGFloat(pxW) / max(1, logicalCanvasSize.width)
        let scaleY = CGFloat(pxH) / max(1, logicalCanvasSize.height)
        ctx.translateBy(x: 0, y: CGFloat(pxH))
        ctx.scaleBy(x: scaleX, y: -scaleY)

        drawAnnotations(
            annotations,
            activeDraft: nil,
            selectedID: nil,
            baseImage: baseImage,
            in: ctx,
            canvasSize: logicalCanvasSize
        )

        ctx.restoreGState()
        return ctx.makeImage()
    }

    // MARK: - Individual Tool Renderers

    private func drawSingle(_ item: AnnotationItem, baseImage: CGImage, in ctx: CGContext, canvasSize: CGSize) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch item.tool {
        case .select:
            break

        case .rect:
            let r = item.normalizedRect
            guard r.width > 0.5 || r.height > 0.5 else { return }
            let path = CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)
            if item.isFilled {
                ctx.setFillColor(item.color.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(item.color.cgColor)
                ctx.setLineWidth(item.lineWidth)
                ctx.setLineJoin(.round)
                ctx.addPath(path)
                ctx.strokePath()
            }

        case .ellipse:
            let r = item.normalizedRect
            guard r.width > 0.5 || r.height > 0.5 else { return }
            if item.isFilled {
                ctx.setFillColor(item.color.cgColor)
                ctx.fillEllipse(in: r)
            } else {
                ctx.setStrokeColor(item.color.cgColor)
                ctx.setLineWidth(item.lineWidth)
                ctx.strokeEllipse(in: r)
            }

        case .line:
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.move(to: item.startPoint)
            ctx.addLine(to: item.endPoint)
            ctx.strokePath()

        case .arrow:
            drawArrow(from: item.startPoint, to: item.endPoint, color: item.color.cgColor, lineWidth: item.lineWidth, in: ctx)

        case .pen:
            guard !item.points.isEmpty else { return }
            ctx.setStrokeColor(item.color.cgColor)
            ctx.setLineWidth(item.lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            strokeSmoothPath(item.points, in: ctx)

        case .highlighter:
            guard !item.points.isEmpty else { return }
            let alphaColor = CGColor(
                red: item.color.red,
                green: item.color.green,
                blue: item.color.blue,
                alpha: 0.36
            )
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(alphaColor)
            ctx.setLineWidth(max(12, item.lineWidth * 4.2))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            strokeSmoothPath(item.points, in: ctx)

        case .mosaic:
            drawMosaic(item, baseImage: baseImage, in: ctx, canvasSize: canvasSize)

        case .text:
            guard !item.text.isEmpty else { return }
            drawText(item, in: ctx)

        case .step:
            drawStepBadge(item, in: ctx)
        }
    }

    private func drawArrow(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(14, lineWidth * 4.0)
        let headWidth = max(10, lineWidth * 3.0)
        let shaftEndLen = max(0, length - headLength * 0.7)
        let shaftEnd = CGPoint(
            x: start.x + cos(angle) * shaftEndLen,
            y: start.y + sin(angle) * shaftEndLen
        )

        // Slight crisp white outer halo for readability on any background
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.5, color: CGColor(gray: 0, alpha: 0.25))

        // Tapered shaft
        let startHalfW = max(1.0, lineWidth * 0.35)
        let endHalfW = max(1.8, lineWidth * 0.85)
        let perpX = -sin(angle)
        let perpY = cos(angle)

        let p1 = CGPoint(x: start.x + perpX * startHalfW, y: start.y + perpY * startHalfW)
        let p2 = CGPoint(x: start.x - perpX * startHalfW, y: start.y - perpY * startHalfW)
        let p3 = CGPoint(x: shaftEnd.x - perpX * endHalfW, y: shaftEnd.y - perpY * endHalfW)
        let p4 = CGPoint(x: shaftEnd.x + perpX * endHalfW, y: shaftEnd.y + perpY * endHalfW)

        let headLeft = CGPoint(
            x: end.x - cos(angle) * headLength + perpX * (headWidth * 0.55),
            y: end.y - sin(angle) * headLength + perpY * (headWidth * 0.55)
        )
        let headRight = CGPoint(
            x: end.x - cos(angle) * headLength - perpX * (headWidth * 0.55),
            y: end.y - sin(angle) * headLength - perpY * (headWidth * 0.55)
        )

        ctx.setFillColor(color)
        ctx.beginPath()
        ctx.move(to: p1)
        ctx.addLine(to: p4)
        ctx.addLine(to: headLeft)
        ctx.addLine(to: end)
        ctx.addLine(to: headRight)
        ctx.addLine(to: p3)
        ctx.addLine(to: p2)
        ctx.closePath()
        ctx.fillPath()
    }

    private func strokeSmoothPath(_ pts: [CGPoint], in ctx: CGContext) {
        if pts.count == 1 {
            let p = pts[0]
            ctx.move(to: p)
            ctx.addLine(to: CGPoint(x: p.x + 0.1, y: p.y + 0.1))
            ctx.strokePath()
            return
        }
        ctx.beginPath()
        ctx.move(to: pts[0])
        if pts.count == 2 {
            ctx.addLine(to: pts[1])
        } else {
            for i in 1..<(pts.count - 1) {
                let mid = CGPoint(
                    x: (pts[i].x + pts[i + 1].x) * 0.5,
                    y: (pts[i].y + pts[i + 1].y) * 0.5
                )
                ctx.addQuadCurve(to: mid, control: pts[i])
            }
            if let last = pts.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()
    }

    private func drawMosaic(_ item: AnnotationItem, baseImage: CGImage, in ctx: CGContext, canvasSize: CGSize) {
        guard let filtered = filteredMosaicImage(baseImage: baseImage, style: item.mosaicStyle, lineWidth: item.lineWidth) else {
            return
        }

        let clipPath = CGMutablePath()
        if item.points.count >= 2 {
            let strokeW = max(18, item.lineWidth * 5.0)
            let rawPath = CGMutablePath()
            rawPath.move(to: item.points[0])
            for p in item.points.dropFirst() {
                rawPath.addLine(to: p)
            }
            let stroked = rawPath.copy(strokingWithWidth: strokeW, lineCap: .round, lineJoin: .round, miterLimit: 2)
            clipPath.addPath(stroked)
        } else {
            let r = item.normalizedRect
            guard r.width > 1 && r.height > 1 else { return }
            clipPath.addRoundedRect(in: r, cornerWidth: 3, cornerHeight: 3)
        }

        ctx.addPath(clipPath)
        ctx.clip()

        // Draw filtered image aligned with the canvas rect (handling flipped CGContext!)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: canvasSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(filtered, in: CGRect(origin: .zero, size: canvasSize))
        ctx.restoreGState()
    }

    private func drawText(_ item: AnnotationItem, in ctx: CGContext) {
        let nsColor = NSColor(red: item.color.red, green: item.color.green, blue: item.color.blue, alpha: item.color.alpha)
        let font = NSFont.systemFont(ofSize: item.fontSize, weight: .semibold)
        let shadow = NSShadow()
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: nsColor,
            .shadow: shadow
        ]
        let attrStr = NSAttributedString(string: item.text, attributes: attrs)

        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.current = nsCtx
        attrStr.draw(at: item.startPoint)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawStepBadge(_ item: AnnotationItem, in ctx: CGContext) {
        let radius: CGFloat = max(13, item.lineWidth * 2.8)
        let rect = CGRect(
            x: item.startPoint.x - radius,
            y: item.startPoint.y - radius,
            width: radius * 2,
            height: radius * 2
        )

        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3, color: CGColor(gray: 0, alpha: 0.30))
        ctx.setFillColor(item.color.cgColor)
        ctx.fillEllipse(in: rect)

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.92))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.75, dy: 0.75))

        let label = "\(item.stepNumber)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: radius * 1.15, weight: .bold)
        let textColor: NSColor = (item.color.red * 0.299 + item.color.green * 0.587 + item.color.blue * 0.114) > 0.72
            ? .black
            : .white
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let size = (label as NSString).size(withAttributes: attrs)
        let drawPt = CGPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (label as NSString).draw(at: drawPt, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSelectionOutline(for item: AnnotationItem, in ctx: CGContext) {
        let box = item.boundingBox.insetBy(dx: -3, dy: -3)
        guard !box.isEmpty else { return }

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(box)
        ctx.setLineDash(phase: 0, lengths: [])

        // Small corner dots
        let handleR: CGFloat = 3.5
        let corners = [
            CGPoint(x: box.minX, y: box.minY),
            CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.minX, y: box.maxY),
            CGPoint(x: box.maxX, y: box.maxY)
        ]
        for c in corners {
            let hr = CGRect(x: c.x - handleR, y: c.y - handleR, width: handleR * 2, height: handleR * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: hr)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: hr)
        }
        ctx.restoreGState()
    }
}

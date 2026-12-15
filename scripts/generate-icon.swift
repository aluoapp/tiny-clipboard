#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS Sequoia/Big Sur squircle icon, automatically cropping excess whitespace
// around the foreground artwork so the silhouette fills the squircle boldly (~78% width).
// Usage: generate-icon.swift <source-image-path> <output-png-path> <pixel-size>
let args = CommandLine.arguments
guard args.count >= 4, let size = Int(args[3]) else {
    fputs("Usage: generate-icon.swift <source-image-path> <output-png-path> <pixel-size>\n", stderr)
    exit(1)
}

let sourcePath = args[1]
let outputPath = args[2]
let s = CGFloat(size)

guard let nsImage = NSImage(contentsOfFile: sourcePath),
      let srcCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image at \(sourcePath)\n", stderr)
    exit(1)
}

// 1. Detect tight bounding box of dark ink foreground on the light background
func detectInkBounds(of cg: CGImage) -> CGRect {
    let w = cg.width
    let h = cg.height
    let cs = CGColorSpaceCreateDeviceRGB()
    var pixels = [UInt8](repeating: 255, count: w * h * 4)
    guard let scanCtx = CGContext(
        data: &pixels, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return CGRect(x: 0, y: 0, width: w, height: h)
    }
    scanCtx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

    var minX = w, minY = h, maxX = 0, maxY = 0
    for y in 0..<h {
        let rowOffset = y * w * 4
        for x in 0..<w {
            let idx = rowOffset + x * 4
            let lum = 0.299 * Double(pixels[idx]) + 0.587 * Double(pixels[idx + 1]) + 0.114 * Double(pixels[idx + 2])
            if lum < 210.0 { // Ink pixel
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    guard maxX > minX, maxY > minY else {
        return CGRect(x: 0, y: 0, width: w, height: h)
    }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

let inkRect = detectInkBounds(of: srcCG)
let croppedCG = srcCG.cropping(to: inkRect) ?? srcCG

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

// macOS App Icon grid: ~8.5% outer safe margin, continuous-like rounded squircle radius (~22.5%)
let pad = s * 0.085
let iconRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
let radius = iconRect.width * 0.225
let squirclePath = CGPath(roundedRect: iconRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Subtle neutral studio shadow
ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -s * 0.014),
    blur: s * 0.032,
    color: CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.20)
)
ctx.addPath(squirclePath)
ctx.setFillColor(CGColor(red: 0.97, green: 0.97, blue: 0.975, alpha: 1.0))
ctx.fillPath()
ctx.restoreGState()

// Clip to squircle, paint soft off-white vertical gradient matching the artwork's native background
ctx.saveGState()
ctx.addPath(squirclePath)
ctx.clip()

let bgColors = [
    CGColor(red: 0.985, green: 0.985, blue: 0.988, alpha: 1.0),
    CGColor(red: 0.935, green: 0.938, blue: 0.945, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.midX, y: iconRect.minY),
        options: []
    )
}

// Convert cropped artwork background to transparent so it blends seamlessly onto the squircle gradient
let cw = croppedCG.width
let ch = croppedCG.height
var fgPixels = [UInt8](repeating: 0, count: cw * ch * 4)
if let fgCtx = CGContext(
    data: &fgPixels, width: cw, height: ch,
    bitsPerComponent: 8, bytesPerRow: cw * 4,
    space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) {
    fgCtx.draw(croppedCG, in: CGRect(x: 0, y: 0, width: cw, height: ch))
    for i in 0..<(cw * ch) {
        let idx = i * 4
        let lum = (0.299 * Double(fgPixels[idx]) + 0.587 * Double(fgPixels[idx + 1]) + 0.114 * Double(fgPixels[idx + 2])) / 255.0
        let alpha = max(0.0, min(1.0, (0.88 - lum) / (0.88 - 0.25)))
        let ink = UInt8(round(20.0 * alpha)) // #141416 premultiplied
        fgPixels[idx] = ink
        fgPixels[idx + 1] = ink
        fgPixels[idx + 2] = UInt8(round(22.0 * alpha))
        fgPixels[idx + 3] = UInt8(round(alpha * 255.0))
    }
    if let transparentInk = fgCtx.makeImage() {
        // Fill ~80% of squircle width/height (optical bold presence matching Apple & indie icons)
        let maxW = iconRect.width * 0.80
        let maxH = iconRect.height * 0.78
        let aspect = CGFloat(cw) / CGFloat(ch)
        var drawW = maxW
        var drawH = drawW / aspect
        if drawH > maxH {
            drawH = maxH
            drawW = drawH * aspect
        }
        let drawRect = CGRect(
            x: iconRect.midX - drawW / 2.0,
            y: iconRect.midY - drawH / 2.0 + iconRect.height * 0.01,
            width: drawW,
            height: drawH
        )
        ctx.draw(transparentInk, in: drawRect)
    }
}
ctx.restoreGState()

// Crisp neutral hairline border
ctx.saveGState()
ctx.addPath(squirclePath)
ctx.setStrokeColor(CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.08))
ctx.setLineWidth(max(1.0, s * 0.008))
ctx.strokePath()
ctx.restoreGState()

guard let cgImage = ctx.makeImage(),
      let pngData = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

try pngData.write(to: URL(fileURLWithPath: outputPath))

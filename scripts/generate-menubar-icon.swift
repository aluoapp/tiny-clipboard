#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Auto-crops to the tight ink bounding box and renders a crisp, full-bodied transparent
// monochrome template icon at requested width x height pixels.
// Usage: generate-menubar-icon.swift <source-image-path> <output-png-path> [width-px] [height-px]
let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: generate-menubar-icon.swift <source-image-path> <output-png-path> [width-px] [height-px]\n", stderr)
    exit(1)
}

let srcPath = args[1]
let outPath = args[2]
let outW = args.count >= 4 ? (Int(args[3]) ?? 48) : 48
let outH = args.count >= 5 ? (Int(args[4]) ?? 40) : 40

guard let nsImg = NSImage(contentsOfFile: srcPath),
      let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source image at \(srcPath)\n", stderr)
    exit(1)
}

let cs = CGColorSpaceCreateDeviceRGB()

// 1. Detect tight ink bounding box
let sw = cg.width
let sh = cg.height
var scanPixels = [UInt8](repeating: 255, count: sw * sh * 4)
guard let scanCtx = CGContext(
    data: &scanPixels, width: sw, height: sh,
    bitsPerComponent: 8, bytesPerRow: sw * 4,
    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }
scanCtx.draw(cg, in: CGRect(x: 0, y: 0, width: sw, height: sh))

var minX = sw, minY = sh, maxX = 0, maxY = 0
for y in 0..<sh {
    let row = y * sw * 4
    for x in 0..<sw {
        let idx = row + x * 4
        let lum = 0.299 * Double(scanPixels[idx]) + 0.587 * Double(scanPixels[idx + 1]) + 0.114 * Double(scanPixels[idx + 2])
        if lum < 210.0 {
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
    }
}

let cropRect = (maxX > minX && maxY > minY)
    ? CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    : CGRect(x: 0, y: 0, width: sw, height: sh)
let cropped = cg.cropping(to: cropRect) ?? cg

// 2. Render full-width (~92% of target canvas) centered cleanly
guard let ctx = CGContext(
    data: nil, width: outW, height: outH,
    bitsPerComponent: 8, bytesPerRow: outW * 4,
    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }

// Fill white first so luminance thresholding cleanly separates ink from transparent margin
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
ctx.interpolationQuality = .high

let availW = CGFloat(outW) * 0.92
let availH = CGFloat(outH) * 0.88
let aspect = CGFloat(cropped.width) / CGFloat(cropped.height)
var drawW = availW
var drawH = drawW / aspect
if drawH > availH {
    drawH = availH
    drawW = drawH * aspect
}
let drawRect = CGRect(
    x: (CGFloat(outW) - drawW) / 2.0,
    y: (CGFloat(outH) - drawH) / 2.0,
    width: drawW,
    height: drawH
)
ctx.draw(cropped, in: drawRect)

// 3. Convert to crisp black template alpha (slightly punchy curve for razor-sharp Retina menu bar weight)
if let data = ctx.data {
    let ptr = data.bindMemory(to: UInt8.self, capacity: outW * outH * 4)
    for i in 0..<(outW * outH) {
        let idx = i * 4
        let lum = (0.299 * Double(ptr[idx]) + 0.587 * Double(ptr[idx + 1]) + 0.114 * Double(ptr[idx + 2])) / 255.0
        let alpha = max(0.0, min(1.0, (0.86 - lum) / (0.86 - 0.42)))
        ptr[idx] = 0
        ptr[idx + 1] = 0
        ptr[idx + 2] = 0
        ptr[idx + 3] = UInt8(round(alpha * 255.0))
    }
}

guard let outCG = ctx.makeImage(),
      let pngData = NSBitmapImageRep(cgImage: outCG).representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}

try pngData.write(to: URL(fileURLWithPath: outPath))

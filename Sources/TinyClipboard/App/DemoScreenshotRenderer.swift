#if DEBUG
import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import TinyClipboardCore

@MainActor
enum DemoScreenshotRenderer {
    static func run(outputDirectory: String) {
        let outDir = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipoDemoShots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let suiteName = "com.clipo.demo.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let settings = AppSettings(defaults: defaults)
            settings.language = .en
            settings.pasteActionMode = .pasteDirectly

            let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("demo.sqlite"))
            let imgStore = try ImageStore(baseDirectory: tempDir)
            let pasteService = PasteService(imageStore: imgStore, settings: settings)

            let now = Date()

            // Create a crisp demo illustration image for the image entry
            let demoPNG = makeDemoImagePNG(width: 640, height: 380)
            let imgID = UUID()
            let storedImg = try imgStore.saveImage(pngData: demoPNG, id: imgID)

            let items: [ClipboardItem] = [
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: "https://github.com/aluoapp/tiny-clipboard?utm_source=demo", prefix: "text"),
                    type: .link,
                    textContent: "https://github.com/aluoapp/tiny-clipboard?utm_source=demo",
                    sourceApp: "Google Chrome",
                    sourceBundleID: "com.google.Chrome",
                    byteSize: 55,
                    isPinned: true,
                    createdAt: now.addingTimeInterval(-3600),
                    lastUsedAt: now.addingTimeInterval(-120)
                ),
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: "#38BDF8", prefix: "text"),
                    type: .text,
                    textContent: "#38BDF8",
                    sourceApp: "Figma",
                    sourceBundleID: "com.figma.Desktop",
                    byteSize: 7,
                    createdAt: now.addingTimeInterval(-180),
                    lastUsedAt: now.addingTimeInterval(-40)
                ),
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: #"{"app":"Clipo","searchLatencyUs":6,"dependencies":0,"languages":["en","zh-Hans","zh-Hant","ja"]}"#, prefix: "text"),
                    type: .text,
                    textContent: #"{"app":"Clipo","searchLatencyUs":6,"dependencies":0,"languages":["en","zh-Hans","zh-Hant","ja"]}"#,
                    sourceApp: "Xcode",
                    sourceBundleID: "com.apple.dt.Xcode",
                    byteSize: 96,
                    createdAt: now.addingTimeInterval(-420),
                    lastUsedAt: now.addingTimeInterval(-300)
                ),
                ClipboardItem(
                    id: imgID,
                    contentHash: ContentHasher.sha256(data: demoPNG, prefix: "image"),
                    type: .image,
                    imagePath: storedImg.imageRelativePath,
                    thumbPath: storedImg.thumbRelativePath,
                    sourceApp: "Preview",
                    sourceBundleID: "com.apple.Preview",
                    byteSize: storedImg.byteSize,
                    imageWidth: storedImg.width,
                    imageHeight: storedImg.height,
                    createdAt: now.addingTimeInterval(-720),
                    lastUsedAt: now.addingTimeInterval(-600)
                ),
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: "swift-snippet", prefix: "text"),
                    type: .text,
                    textContent: "func search(_ query: String) -> [ClipboardItem] {\n    engine.search(query: query, filter: .all)\n}",
                    sourceApp: "Terminal",
                    sourceBundleID: "com.apple.Terminal",
                    byteSize: 94,
                    createdAt: now.addingTimeInterval(-1200),
                    lastUsedAt: now.addingTimeInterval(-1200)
                ),
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: "cn-sample", prefix: "text"),
                    type: .text,
                    textContent: "Clipo 轻量级历史剪贴板 — 支持拼音首字母直搜与 4 语言实时切换",
                    sourceApp: "Notes",
                    sourceBundleID: "com.apple.Notes",
                    byteSize: 82,
                    createdAt: now.addingTimeInterval(-2400),
                    lastUsedAt: now.addingTimeInterval(-2400)
                ),
                ClipboardItem(
                    contentHash: ContentHasher.sha256(string: "files-demo", prefix: "file"),
                    type: .file,
                    textContent: "/Applications/Clipo.app",
                    fileURLs: ["/Applications/Clipo.app"],
                    sourceApp: "Finder",
                    sourceBundleID: "com.apple.finder",
                    byteSize: 3_048_576,
                    createdAt: now.addingTimeInterval(-5400),
                    lastUsedAt: now.addingTimeInterval(-5400)
                )
            ]

            for item in items {
                try db.upsert(item)
            }

            // Pre-load mascot & template icons from installed bundle or local build dir
            let store = ClipboardStore(
                settings: settings,
                database: db,
                imageStore: imgStore,
                pasteService: pasteService
            )
            // Populate synchronously via ingestLiveItem so RAM index is immediately warm
            for item in items.reversed() {
                store.ingestLiveItem(item)
            }

            // Wait briefly for thumbnail decode
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))

            // 1. Light Mode Main Panel (Hex color swatch selected)
            store.selectedItemID = items[1].id
            store.isActionMenuOpen = false
            renderFramedWindow(
                view: ClipboardView(store: store).environment(\.colorScheme, .light),
                size: PanelController.panelSize,
                appearanceName: .aqua,
                backdropTop: NSColor(calibratedRed: 0.87, green: 0.91, blue: 0.97, alpha: 1.0),
                backdropBottom: NSColor(calibratedRed: 0.94, green: 0.92, blue: 0.96, alpha: 1.0),
                cornerRadius: 14,
                outputURL: outDir.appendingPathComponent("screenshot-light.png")
            )

            // 2. Dark Mode Main Panel with ⌘K Quick Actions open (JSON item selected!)
            store.selectedItemID = items[2].id
            store.isActionMenuOpen = true
            store.actionMenuIndex = 3 // Highlight "Paste Formatted JSON"
            renderFramedWindow(
                view: ClipboardView(store: store).environment(\.colorScheme, .dark),
                size: PanelController.panelSize,
                appearanceName: .darkAqua,
                backdropTop: NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.24, alpha: 1.0),
                backdropBottom: NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.14, alpha: 1.0),
                cornerRadius: 14,
                outputURL: outDir.appendingPathComponent("screenshot-dark-actions.png")
            )

            // 3. Preferences Window (Dark Mode)
            store.isActionMenuOpen = false
            let vm = SettingsViewModel()
            let demoServer = LanSyncServer(settings: settings)
            let settingsView = SettingsView(
                store: store,
                settings: settings,
                lanSyncServer: demoServer,
                viewModel: vm,
                onHotkeyChanged: { _ in true },
                onHotkeyRecordingChanged: { _ in },
                onScreenshotHotkeyChanged: { _ in true },
                onScrollScreenshotHotkeyChanged: { _ in true },
                onLaunchAtLoginChanged: { _ in },
                onUniformAllFloats: {},
                onArrangeAllFloats: {}
            ).environment(\.colorScheme, .dark)

            renderFramedWindow(
                view: settingsView,
                size: NSSize(width: 520, height: 470),
                appearanceName: .darkAqua,
                backdropTop: NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.20, alpha: 1.0),
                backdropBottom: NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 1.0),
                cornerRadius: 12,
                outputURL: outDir.appendingPathComponent("screenshot-settings.png")
            )

            print("Exported demo screenshots to \(outDir.path)")
        } catch {
            fputs("DemoScreenshotRenderer error: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func renderFramedWindow<V: View>(
        view: V,
        size: NSSize,
        appearanceName: NSAppearance.Name,
        backdropTop: NSColor,
        backdropBottom: NSColor,
        cornerRadius: CGFloat,
        outputURL: URL
    ) {
        let appearance = NSAppearance(named: appearanceName)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.appearance = appearance
        win.isOpaque = false
        win.backgroundColor = .clear

        let hosting = NSHostingView(rootView: view)
        hosting.appearance = appearance
        hosting.frame = NSRect(origin: .zero, size: size)
        win.contentView = hosting
        win.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        // Capture @2x Retina bitmap of the SwiftUI hosting view
        let scale: CGFloat = 2.0
        let winW = Int(size.width * scale)
        let winH = Int(size.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: winW,
            pixelsHigh: winH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        // Composite onto a clean showcase backdrop with subtle macOS window shadow
        let padX: CGFloat = 36
        let padY: CGFloat = 34
        let canvasSize = NSSize(width: size.width + padX * 2, height: size.height + padY * 2)
        let outW = Int(canvasSize.width * scale)
        let outH = Int(canvasSize.height * scale)

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let winCG = rep.cgImage else { return }

        ctx.scaleBy(x: scale, y: scale)

        // Background gradient with subtle rounded outer corners
        let outerRect = CGRect(origin: .zero, size: canvasSize)
        let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 18, cornerHeight: 18, transform: nil)
        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: cs,
            colors: [backdropTop.cgColor, backdropBottom.cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: canvasSize.height),
                end: CGPoint(x: canvasSize.width, y: 0),
                options: []
            )
        }
        ctx.restoreGState()

        // Draw window drop shadow + clipped Retina window image
        let targetRect = CGRect(x: padX, y: padY, width: size.width, height: size.height)
        let winPath = CGPath(roundedRect: targetRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -10),
            blur: 24,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.28)
        )
        ctx.addPath(winPath)
        ctx.setFillColor(appearanceName == .darkAqua
            ? CGColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1.0)
            : CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(winPath)
        ctx.clip()
        ctx.draw(winCG, in: targetRect)
        ctx.restoreGState()

        guard let finalCG = ctx.makeImage(),
              let png = NSBitmapImageRep(cgImage: finalCG).representation(using: .png, properties: [:]) else {
            return
        }
        try? png.write(to: outputURL)
    }

    private static func makeDemoImagePNG(width: Int, height: Int) -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let colors = [
            CGColor(red: 0.14, green: 0.45, blue: 0.92, alpha: 1),
            CGColor(red: 0.35, green: 0.78, blue: 0.96, alpha: 1)
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: width, y: height), options: [])
        }
        // Subtle geometric cards inside the demo image
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.addPath(CGPath(roundedRect: CGRect(x: 48, y: 54, width: width - 96, height: height - 108), cornerWidth: 18, cornerHeight: 18, transform: nil))
        ctx.fillPath()
        let cg = ctx.makeImage()!
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!
    }
}
#endif

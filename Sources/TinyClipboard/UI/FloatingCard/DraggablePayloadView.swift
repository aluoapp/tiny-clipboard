import AppKit
import SwiftUI
import TinyClipboardCore

/// Lazy TIFF data provider retained during an active cross-app image drag session.
private final class DragImageDataProvider: NSObject, NSPasteboardItemDataProvider {
    private let pngData: Data

    init(pngData: Data) {
        self.pngData = pngData
        super.init()
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if type == .tiff,
           let image = NSImage(data: pngData),
           let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
    }
}

// MARK: - Top Titlebar Window Mover

/// Transparent AppKit hit-surface placed behind the floating card's titlebar so dragging it
/// smoothly repositions the non-activating floating card anywhere across screens.
struct WindowDragHeaderView: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragHeaderNSView {
        WindowDragHeaderNSView()
    }

    func updateNSView(_ nsView: WindowDragHeaderNSView, context: Context) {}
}

final class WindowDragHeaderNSView: NSView {
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        NSCursor.closedHand.set()
        window?.performDrag(with: event)
        NSCursor.openHand.set()
    }
}

// MARK: - Cross-App Native NSDraggingSource Overlay

/// Transparent AppKit overlay covering the floating card's content body.
/// Initiates a native macOS `NSDraggingSession` when dragged > 3.5pt so text, links, images,
/// and files can be dropped directly into any app's input field (WeChat, Chrome, Electron,
/// Antigravity, Slack, Notion, Figma, Terminal, Notes, Finder, etc.) without stealing focus.
struct DraggablePayloadOverlay: NSViewRepresentable {
    let item: ClipboardItem
    let imageStore: ImageStore
    let previewImage: NSImage?
    let onHoverChanged: (Bool) -> Void
    let onDraggingChanged: (Bool) -> Void
    let onDoubleClick: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void
    let onCloseAll: () -> Void
    let language: ResolvedLanguage

    func makeNSView(context: Context) -> DraggablePayloadNSView {
        let view = DraggablePayloadNSView()
        applyProperties(to: view)
        return view
    }

    func updateNSView(_ nsView: DraggablePayloadNSView, context: Context) {
        applyProperties(to: nsView)
    }

    private func applyProperties(to view: DraggablePayloadNSView) {
        view.item = item
        view.imageStore = imageStore
        view.previewImage = previewImage
        view.onHoverChanged = onHoverChanged
        view.onDraggingChanged = onDraggingChanged
        view.onDoubleClick = onDoubleClick
        view.onCopy = onCopy
        view.onClose = onClose
        view.onCloseAll = onCloseAll
        view.language = language
    }
}

final class DraggablePayloadNSView: NSView, NSDraggingSource {
    var item: ClipboardItem?
    var imageStore: ImageStore?
    var previewImage: NSImage?
    var onHoverChanged: ((Bool) -> Void)?
    var onDraggingChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var language: ResolvedLanguage = .en

    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var trackingAreaRef: NSTrackingArea?
    private var activeDataProviders: [DragImageDataProvider] = []

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, let item else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 3.5 else { return }

        didStartDrag = true
        beginDragSession(for: item, event: event, at: current)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            didStartDrag = false
            NSCursor.openHand.set()
        }
        if !didStartDrag && event.clickCount == 2 {
            onDoubleClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copyTitle = L10n.string("context.copy_only", language: language)
        let copyItem = NSMenuItem(title: copyTitle, action: #selector(handleContextCopy), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let closeTitle = L10n.string("float.close", language: language)
        let closeItem = NSMenuItem(title: closeTitle, action: #selector(handleContextClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        let closeAllTitle = L10n.format("menu.close_floats", language: language, 0)
            .replacingOccurrences(of: " (0)", with: "")
        let closeAllItem = NSMenuItem(title: closeAllTitle, action: #selector(handleContextCloseAll), keyEquivalent: "")
        closeAllItem.target = self
        menu.addItem(closeAllItem)
        return menu
    }

    @objc private func handleContextCopy() { onCopy?() }
    @objc private func handleContextClose() { onClose?() }
    @objc private func handleContextCloseAll() { onCloseAll?() }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Always .copy so Finder / apps never move cached Clipo images or original user files.
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        activeDataProviders.removeAll()
        onDraggingChanged?(false)
        NSCursor.arrow.set()
    }

    // MARK: - Dragging Item Construction

    private func beginDragSession(for item: ClipboardItem, event: NSEvent, at point: NSPoint) {
        activeDataProviders.removeAll()
        let draggingItems = buildDraggingItems(for: item, around: point)
        guard !draggingItems.isEmpty else {
            didStartDrag = false
            return
        }

        onDraggingChanged?(true)
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
    }

    private func buildDraggingItems(for item: ClipboardItem, around point: NSPoint) -> [NSDraggingItem] {
        switch item.type {
        case .text:
            guard let text = item.textContent, !text.isEmpty else { return [] }
            let pbItem = NSPasteboardItem()
            pbItem.setString(text, forType: .string)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makePillDragImage(
                symbol: item.type.symbolName,
                text: item.previewTitle(in: language),
                accentSwatch: item.hexColorComponents
            )
            dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: point), contents: ghost)
            return [dragItem]

        case .link:
            guard let raw = item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return [] }
            let pbItem = NSPasteboardItem()
            // Provide both plain string (for text boxes/chat inputs) and URL (for browsers/bookmarks)
            pbItem.setString(raw, forType: .string)
            pbItem.setString(raw, forType: .URL)
            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makePillDragImage(
                symbol: "link",
                text: item.urlHost ?? raw,
                accentSwatch: nil
            )
            dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: point), contents: ghost)
            return [dragItem]

        case .image:
            guard let imageStore,
                  let url = imageStore.url(forRelativePath: item.imagePath),
                  let pngData = try? Data(contentsOf: url) else {
                return []
            }
            let pbItem = NSPasteboardItem()
            // 1. File URL -> Chrome/Electron/WeChat/Antigravity/Slack/Notion/Figma/Finder get an actual PNG file
            pbItem.setString(url.absoluteString, forType: .fileURL)
            // 2. Eager compressed PNG -> native/web image drop targets
            pbItem.setData(pngData, forType: .png)
            // 3. Lazy TIFF -> legacy AppKit rich-text drop targets without upfront IPC stall
            let provider = DragImageDataProvider(pngData: pngData)
            pbItem.setDataProvider(provider, forTypes: [.tiff])
            activeDataProviders.append(provider)

            let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
            let ghost = makeImageDragGhost(sourceImage: previewImage ?? NSImage(data: pngData))
            dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: point), contents: ghost)
            return [dragItem]

        case .file:
            let paths = item.fileURLs
            guard !paths.isEmpty else {
                guard let fallback = item.textContent, !fallback.isEmpty else { return [] }
                let pbItem = NSPasteboardItem()
                pbItem.setString(fallback, forType: .string)
                let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                let ghost = makePillDragImage(symbol: "doc", text: fallback, accentSwatch: nil)
                dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: point), contents: ghost)
                return [dragItem]
            }

            var results: [NSDraggingItem] = []
            for (idx, path) in paths.enumerated() {
                let pbItem = NSPasteboardItem()
                if FileManager.default.fileExists(atPath: path) {
                    let fileURL = URL(fileURLWithPath: path)
                    pbItem.setString(fileURL.absoluteString, forType: .fileURL)
                }
                pbItem.setString(path, forType: .string)

                let dragItem = NSDraggingItem(pasteboardWriter: pbItem)
                let name = URL(fileURLWithPath: path).lastPathComponent
                let ghost = makePillDragImage(symbol: "doc.fill", text: name, accentSwatch: nil)
                let offset = CGFloat(min(idx, 4)) * 4
                let shifted = NSPoint(x: point.x + offset, y: point.y - offset)
                dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: shifted), contents: ghost)
                results.append(dragItem)
            }
            return results
        }
    }

    private func centeredRect(size: NSSize, around point: NSPoint) -> NSRect {
        NSRect(
            x: round(point.x - size.width / 2),
            y: round(point.y - size.height / 2),
            width: size.width,
            height: size.height
        )
    }

    // MARK: - Crisp Retina Drag Ghost Rendering

    private func makeImageDragGhost(sourceImage: NSImage?) -> NSImage {
        let maxDim: CGFloat = 132
        guard let sourceImage else {
            return makePillDragImage(symbol: "photo", text: "Image", accentSwatch: nil)
        }

        let srcSize = sourceImage.size
        let safeW = max(srcSize.width, 1)
        let safeH = max(srcSize.height, 1)
        let scale = min(maxDim / safeW, maxDim / safeH, 1.0)
        let drawSize = NSSize(width: max(44, round(safeW * scale)), height: max(44, round(safeH * scale)))
        let pad: CGFloat = 4
        let canvasSize = NSSize(width: drawSize.width + pad * 2, height: drawSize.height + pad * 2)

        return NSImage(size: canvasSize, flipped: false) { _ in
            let rect = NSRect(origin: NSPoint(x: pad, y: pad), size: drawSize)
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            sourceImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.94)
            NSGraphicsContext.restoreGraphicsState()

            NSColor.white.withAlphaComponent(0.75).setStroke()
            path.lineWidth = 1.5
            path.stroke()
            return true
        }
    }

    private func makePillDragImage(
        symbol: String,
        text: String,
        accentSwatch: (red: Double, green: Double, blue: Double, alpha: Double)?
    ) -> NSImage {
        let truncated = text.count > 34 ? String(text.prefix(34)) + "…" : text
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let textSize = (truncated as NSString).size(withAttributes: attrs)
        let width = min(260, max(96, ceil(textSize.width) + 42))
        let height: CGFloat = 32
        let size = NSSize(width: width, height: height)

        return NSImage(size: size, flipped: false) { rect in
            let pillRect = rect.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)

            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            path.fill()

            NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
            path.lineWidth = 1.2
            path.stroke()

            if let swatch = accentSwatch {
                let swatchRect = NSRect(x: 10, y: 9, width: 14, height: 14)
                let swatchPath = NSBezierPath(roundedRect: swatchRect, xRadius: 3.5, yRadius: 3.5)
                NSColor(
                    red: swatch.red,
                    green: swatch.green,
                    blue: swatch.blue,
                    alpha: swatch.alpha
                ).setFill()
                swatchPath.fill()
            } else if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let styled = icon.withSymbolConfiguration(cfg) ?? icon
                let iconRect = NSRect(x: 10, y: 9, width: 14, height: 14)
                styled.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 0.85)
            }

            let textRect = NSRect(
                x: 30,
                y: (height - textSize.height) / 2,
                width: width - 40,
                height: textSize.height
            )
            (truncated as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attrs
            )
            return true
        }
    }
}

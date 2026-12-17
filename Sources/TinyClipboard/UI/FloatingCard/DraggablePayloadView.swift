import AppKit
import os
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
    let onDropFallback: (NSPoint) -> Void
    let onCopy: () -> Void
    let onCycleColor: () -> Void
    let onResizePreset: (FloatingCardSizePreset) -> Void
    let onUniformAllToThisSize: () -> Void
    let onArrangeAll: () -> Void
    let onMinimizeAllToOrb: () -> Void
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
        view.onDropFallback = onDropFallback
        view.onCopy = onCopy
        view.onCycleColor = onCycleColor
        view.onResizePreset = onResizePreset
        view.onUniformAllToThisSize = onUniformAllToThisSize
        view.onArrangeAll = onArrangeAll
        view.onMinimizeAllToOrb = onMinimizeAllToOrb
        view.onClose = onClose
        view.onCloseAll = onCloseAll
        view.language = language
    }
}

final class DraggablePayloadNSView: NSView, NSDraggingSource {
    private static let logger = Logger(subsystem: "com.clipo.app", category: "drag")
    private static var didSweepStagingDir = false

    var item: ClipboardItem?
    var imageStore: ImageStore?
    var previewImage: NSImage?
    var onHoverChanged: ((Bool) -> Void)?
    var onDraggingChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDropFallback: ((NSPoint) -> Void)?
    var onCopy: (() -> Void)?
    var onCycleColor: (() -> Void)?
    var onResizePreset: ((FloatingCardSizePreset) -> Void)?
    var onUniformAllToThisSize: (() -> Void)?
    var onArrangeAll: (() -> Void)?
    var onMinimizeAllToOrb: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var language: ResolvedLanguage = .en

    private var mouseDownPoint: NSPoint?
    private var mouseDownEvent: NSEvent?
    private var didStartDrag = false
    private var activeDragItemType: ClipboardItemType?
    private var activeDragTextNeedle: String = ""
    private var trackingAreaRef: NSTrackingArea?
    private var activeDataProviders: [DragImageDataProvider] = []
    private let axVerifier = AXDropVerifier()
    private var lastHoverSnapshot: AXDropVerifier.Snapshot?
    private var lastSnapshotTime: CFAbsoluteTime = 0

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
        mouseDownEvent = event
        didStartDrag = false
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, let item else { return }
        let current = convert(event.locationInWindow, from: nil)
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 3.5 else { return }

        didStartDrag = true
        beginDragSession(for: item, event: mouseDownEvent ?? event, at: current)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            mouseDownEvent = nil
            didStartDrag = false
            NSCursor.openHand.set()
        }
        if !didStartDrag && event.clickCount == 2 {
            onDoubleClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let copyItem = NSMenuItem(
            title: L10n.string("context.copy_only", language: language),
            action: #selector(handleContextCopy),
            keyEquivalent: ""
        )
        copyItem.target = self
        menu.addItem(copyItem)

        let colorItem = NSMenuItem(
            title: L10n.string("float.cycle_color", language: language),
            action: #selector(handleContextCycleColor),
            keyEquivalent: ""
        )
        colorItem.target = self
        menu.addItem(colorItem)

        menu.addItem(.separator())

        let sizeCompact = NSMenuItem(
            title: L10n.string("float.menu.size_compact", language: language),
            action: #selector(handleSizeCompact),
            keyEquivalent: ""
        )
        sizeCompact.target = self
        menu.addItem(sizeCompact)

        let sizeMedium = NSMenuItem(
            title: L10n.string("float.menu.size_medium", language: language),
            action: #selector(handleSizeMedium),
            keyEquivalent: ""
        )
        sizeMedium.target = self
        menu.addItem(sizeMedium)

        let sizeLarge = NSMenuItem(
            title: L10n.string("float.menu.size_large", language: language),
            action: #selector(handleSizeLarge),
            keyEquivalent: ""
        )
        sizeLarge.target = self
        menu.addItem(sizeLarge)

        menu.addItem(.separator())

        let uniformItem = NSMenuItem(
            title: L10n.string("float.menu.uniform_all", language: language),
            action: #selector(handleUniformAll),
            keyEquivalent: ""
        )
        uniformItem.target = self
        menu.addItem(uniformItem)

        let arrangeItem = NSMenuItem(
            title: L10n.string("float.menu.arrange_all", language: language),
            action: #selector(handleArrangeAll),
            keyEquivalent: ""
        )
        arrangeItem.target = self
        menu.addItem(arrangeItem)

        let minimizeItem = NSMenuItem(
            title: L10n.string("float.minimize_orb", language: language),
            action: #selector(handleMinimizeAll),
            keyEquivalent: ""
        )
        minimizeItem.target = self
        menu.addItem(minimizeItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(
            title: L10n.string("float.close", language: language),
            action: #selector(handleContextClose),
            keyEquivalent: ""
        )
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
    @objc private func handleContextCycleColor() { onCycleColor?() }
    @objc private func handleSizeCompact() { onResizePreset?(.compact) }
    @objc private func handleSizeMedium() { onResizePreset?(.medium) }
    @objc private func handleSizeLarge() { onResizePreset?(.large) }
    @objc private func handleUniformAll() { onUniformAllToThisSize?() }
    @objc private func handleArrangeAll() { onArrangeAll?() }
    @objc private func handleMinimizeAll() { onMinimizeAllToOrb?() }
    @objc private func handleContextClose() { onClose?() }
    @objc private func handleContextCloseAll() { onCloseAll?() }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Chromium / Electron / VS Code (including Antigravity) map NSDragOperationGeneric to
        // HTML5 DRAG_MOVE. Returning only .copy causes webview / Lexical / React drop zones that
        // don't explicitly force dropEffect="copy" to intersect to 0 and reject the drop.
        // - .text / .link: no backing file, so [.copy, .generic, .link, .move] is 100% safe.
        // - .image: uses an APFS copy-on-write staging clone in tmp, so Clipo's cached image
        //   is never moved even if Finder performs a move operation.
        // - .file: omit .move so Finder never moves the user's real file, while keeping .generic
        //   so Electron / Chromium drop targets still accept it.
        switch activeDragItemType {
        case .file:
            return [.copy, .generic, .link]
        case .text, .link, .image, .none:
            return [.copy, .generic, .link, .move]
        }
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
        guard activeDragItemType == .text || activeDragItemType == .link else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastSnapshotTime >= 0.12 else { return }
        lastSnapshotTime = now
        if let snap = axVerifier.captureSnapshot(atMouseLocation: NSEvent.mouseLocation) {
            lastHoverSnapshot = snap
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let draggedType = activeDragItemType
        let needle = activeDragTextNeedle
        let beforeSnapshot = lastHoverSnapshot
        let dropCursorPoint = NSEvent.mouseLocation

        activeDataProviders.removeAll()
        activeDragItemType = nil
        activeDragTextNeedle = ""
        lastHoverSnapshot = nil
        onDraggingChanged?(false)
        NSCursor.arrow.set()

        Self.logger.notice("drag ended: type=\(draggedType?.rawValue ?? "nil", privacy: .public) op=\(operation.rawValue) cursor=(\(Int(dropCursorPoint.x)),\(Int(dropCursorPoint.y))) beforeRole=\(beforeSnapshot?.role ?? "nil", privacy: .public) beforeLen=\(beforeSnapshot?.text.count ?? -1)")

        guard draggedType == .text || draggedType == .link else { return }

        // Path 1: Target app explicitly rejected native text/link drop (operation == []) -> immediate Drop-to-Paste
        if operation.isEmpty {
            onDropFallback?(dropCursorPoint)
            return
        }

        // Path 2: Target app returned op != 0 (e.g. Electron / Antigravity React DropZone returning op=1
        // on dragOver yet calling e.preventDefault() on drop and ignoring text/plain).
        // Wait 110ms, then verify via Accessibility whether the target input box actually received the text.
        // If text is unchanged (swallowed), seamlessly perform Drop-to-Paste without ever double-pasting
        // in apps like WeChat/Chrome where native drop already modified the text.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
            guard let self else { return }
            let afterSnapshot = self.axVerifier.captureSnapshot(atMouseLocation: dropCursorPoint)

            let swallowed: Bool
            if let after = afterSnapshot, after.isTextDropCandidate {
                if let before = beforeSnapshot, before.pid == after.pid, before.isTextDropCandidate {
                    swallowed = (before.text == after.text)
                } else if !needle.isEmpty {
                    swallowed = !after.text.contains(needle)
                } else {
                    swallowed = false
                }
            } else {
                swallowed = false
            }

            Self.logger.notice("drop verify: owner=\(afterSnapshot?.ownerName ?? "nil", privacy: .public) role=\(afterSnapshot?.role ?? "nil", privacy: .public) afterLen=\(afterSnapshot?.text.count ?? -1) swallowed=\(swallowed)")

            if swallowed {
                self.onDropFallback?(dropCursorPoint)
            }
        }
    }

    // MARK: - Dragging Item Construction

    private func beginDragSession(for item: ClipboardItem, event: NSEvent, at point: NSPoint) {
        activeDataProviders.removeAll()
        activeDragItemType = item.type
        lastHoverSnapshot = nil
        lastSnapshotTime = 0

        if item.type == .text || item.type == .link {
            axVerifier.warmUpFrontmostApp()
            let firstNonEmptyLine = (item.textContent ?? "")
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            activeDragTextNeedle = String(firstNonEmptyLine.prefix(16))
        } else {
            activeDragTextNeedle = ""
        }

        let draggingItems = buildDraggingItems(for: item, around: point)
        guard !draggingItems.isEmpty else {
            didStartDrag = false
            activeDragItemType = nil
            return
        }

        onDraggingChanged?(true)
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        // Disable fly-back animation for text/link so Drop-to-Paste feels completely seamless
        session.animatesToStartingPositionsOnCancelOrFail = (item.type != .text && item.type != .link)
        session.draggingFormation = .pile
    }

    private func buildDraggingItems(for item: ClipboardItem, around point: NSPoint) -> [NSDraggingItem] {
        switch item.type {
        case .text:
            guard let text = item.textContent, !text.isEmpty else { return [] }
            let dragItem = NSDraggingItem(pasteboardWriter: text as NSString)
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
                  let sourceURL = imageStore.url(forRelativePath: item.imagePath),
                  let pngData = try? Data(contentsOf: sourceURL) else {
                return []
            }
            // Stage an instant APFS copy-on-write clone in a clean temp path (no spaces) so:
            // 1. Finder can never move/delete our real cached PNG inside Application Support/Clipo.
            // 2. Dropped image attachments get a clean filename (Clipo-Image-xxxx.png).
            let dragFileURL = makeStagingImageURL(from: sourceURL, itemID: item.id) ?? sourceURL

            let pbItem = NSPasteboardItem()
            // 1. File URL -> Chrome/Electron/WeChat/Antigravity/Slack/Notion/Figma/Finder get an actual PNG file
            pbItem.setString(dragFileURL.absoluteString, forType: .fileURL)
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
                let dragItem = NSDraggingItem(pasteboardWriter: fallback as NSString)
                let ghost = makePillDragImage(symbol: "doc", text: fallback, accentSwatch: nil)
                dragItem.setDraggingFrame(centeredRect(size: ghost.size, around: point), contents: ghost)
                return [dragItem]
            }

            var results: [NSDraggingItem] = []
            for (idx, path) in paths.enumerated() {
                let dragItem: NSDraggingItem
                if FileManager.default.fileExists(atPath: path) {
                    // Use NSURL directly (100% identical to Finder file drags) so Electron/Antigravity/
                    // Chrome/WeChat/Terminal all handle the dropped file natively without text/file conflict.
                    dragItem = NSDraggingItem(pasteboardWriter: NSURL(fileURLWithPath: path))
                } else {
                    dragItem = NSDraggingItem(pasteboardWriter: path as NSString)
                }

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

    private func makeStagingImageURL(from sourceURL: URL, itemID: UUID) -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("ClipoDrag", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Sweep old staging clones once per session off the main thread (zero drag-start I/O stall)
        if !Self.didSweepStagingDir {
            Self.didSweepStagingDir = true
            DispatchQueue.global(qos: .utility).async {
                let bgFM = FileManager.default
                if let existing = try? bgFM.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: .skipsHiddenFiles
                ) {
                    let cutoff = Date().addingTimeInterval(-600)
                    for file in existing {
                        if let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                           mtime < cutoff {
                            try? bgFM.removeItem(at: file)
                        }
                    }
                }
            }
        }

        let shortID = String(itemID.uuidString.prefix(8))
        let dest = dir.appendingPathComponent("Clipo-Image-\(shortID).png")
        // Fast reuse: skip APFS copy if already staged with identical size
        if let srcSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           let dstSize = (try? dest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           srcSize == dstSize {
            return dest
        }
        try? fm.removeItem(at: dest)
        do {
            try fm.copyItem(at: sourceURL, to: dest)
            return dest
        } catch {
            return nil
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

// MARK: - Bottom-Right Free Resize Corner Grip

/// Tactile bottom-right corner grip that lets users freely drag-resize any floating card
/// while keeping its top-left corner smoothly anchored (works on first click without activating app).
struct CardResizeHandleView: NSViewRepresentable {
    let toolTip: String

    func makeNSView(context: Context) -> CardResizeHandleNSView {
        let view = CardResizeHandleNSView()
        view.toolTip = toolTip
        return view
    }

    func updateNSView(_ nsView: CardResizeHandleNSView, context: Context) {
        nsView.toolTip = toolTip
    }
}

final class CardResizeHandleNSView: NSView {
    private var startMouseScreen: NSPoint = .zero
    private var startWindowFrame: NSRect = .zero
    private var isHovered = false
    private var isResizing = false
    private var trackingAreaRef: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        isHovered = true
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        if !isResizing {
            NSCursor.arrow.set()
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startMouseScreen = NSEvent.mouseLocation
        startWindowFrame = window.frame
        isResizing = true
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isResizing, let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startMouseScreen.x
        let dy = startMouseScreen.y - current.y // downward drag increases height

        let minS = window.minSize
        let maxS = window.maxSize
        let newWidth = max(minS.width, min(maxS.width, round(startWindowFrame.width + dx)))
        let newHeight = max(minS.height, min(maxS.height, round(startWindowFrame.height + dy)))

        // Anchor top-left corner (maxY stays fixed while height changes)
        let newOriginY = startWindowFrame.maxY - newHeight
        let newFrame = NSRect(x: startWindowFrame.minX, y: newOriginY, width: newWidth, height: newHeight)
        window.setFrame(newFrame, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        isResizing = false
        if !isHovered {
            NSCursor.arrow.set()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = (isHovered || isResizing)
            ? NSColor.controlAccentColor.withAlphaComponent(0.90)
            : NSColor.tertiaryLabelColor.withAlphaComponent(0.70)
        color.setStroke()

        let path = NSBezierPath()
        path.lineWidth = 1.25
        path.lineCapStyle = .round

        // Two crisp diagonal resize grip ticks in the bottom-right corner
        let w = bounds.width
        path.move(to: NSPoint(x: w - 10, y: 3))
        path.line(to: NSPoint(x: w - 3, y: 10))
        path.move(to: NSPoint(x: w - 6, y: 3))
        path.line(to: NSPoint(x: w - 3, y: 6))
        path.stroke()
    }
}

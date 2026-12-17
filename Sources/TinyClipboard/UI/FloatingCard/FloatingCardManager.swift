import AppKit
import Combine
import SwiftUI
import TinyClipboardCore

/// Manages one or multiple always-on-top desktop floating clipboard cards.
/// Assigns distinct titlebar colors from the active palette, supports live hot-reloading of palettes,
/// quick size presets, one-click uniform sizing, tidy screen-edge arrangement, and clean teardown.
@MainActor
public final class FloatingCardManager {
    private struct CardEntry {
        let id: UUID
        let panel: FloatingCardPanel
        let viewModel: FloatingCardViewModel
    }

    private let settings: AppSettings
    private let imageStore: ImageStore
    private var entries: [UUID: CardEntry] = [:]
    private var creationOrder: [UUID] = []
    private var cascadeStep: Int = 0
    private var nextColorIndex: Int = 0
    private var cancellables: Set<AnyCancellable> = []

    public var onCopyItem: ((ClipboardItem) -> Void)?
    public var onDoubleClickItem: ((ClipboardItem) -> Void)?
    public var onDropFallbackItem: ((ClipboardItem, NSPoint) -> Void)?
    public var onCountChanged: ((Int) -> Void)?

    public var openCount: Int { entries.count }

    public func isFloating(_ id: UUID) -> Bool {
        entries[id] != nil
    }

    public init(settings: AppSettings, imageStore: ImageStore) {
        self.settings = settings
        self.imageStore = imageStore

        settings.$language
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newLang in
                guard let self else { return }
                let resolved = newLang.resolved
                for entry in self.entries.values {
                    entry.viewModel.language = resolved
                }
            }
            .store(in: &cancellables)

        settings.$floatingCardPalette
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newPalette in
                guard let self else { return }
                for entry in self.entries.values {
                    entry.viewModel.palette = newPalette
                }
            }
            .store(in: &cancellables)
    }

    /// Pops out `item` as a free-floating always-on-top desktop card.
    /// If `item` is already floating, brings it to front and highlights it instead of duplicating.
    public func float(item: ClipboardItem, avoidFrame: NSRect? = nil) {
        if let existing = entries[item.id] {
            existing.panel.orderFrontRegardless()
            existing.viewModel.pulseHighlight()
            return
        }

        let size = preferredSize(for: item)
        let origin = nextOrigin(for: size, avoidFrame: avoidFrame)
        let frame = NSRect(origin: origin, size: size)

        let panel = FloatingCardPanel(contentRect: frame)
        let assignedColorIndex = nextColorIndex
        nextColorIndex += 1

        let viewModel = FloatingCardViewModel(
            item: item,
            imageStore: imageStore,
            language: settings.resolvedLanguage,
            palette: settings.floatingCardPalette,
            colorIndex: assignedColorIndex
        )

        let itemID = item.id
        let cardView = FloatingCardView(
            viewModel: viewModel,
            onCopy: { [weak self] in
                self?.onCopyItem?(item)
            },
            onDoubleClick: { [weak self] in
                self?.onDoubleClickItem?(item)
            },
            onDropFallback: { [weak self] mouseLocation in
                self?.onDropFallbackItem?(item, mouseLocation)
            },
            onCycleColor: { [weak self] in
                self?.cycleColor(id: itemID)
            },
            onCycleSize: { [weak self] in
                self?.cycleSize(id: itemID)
            },
            onResizePreset: { [weak self] preset in
                let dim = preset.uniformSize
                self?.resizeCard(id: itemID, to: NSSize(width: dim.width, height: dim.height))
            },
            onUniformAllToThisSize: { [weak self] in
                self?.uniformAllCardsToMatch(id: itemID)
            },
            onArrangeAll: { [weak self] in
                self?.arrangeAllCards(uniformSize: nil)
            },
            onClose: { [weak self] in
                self?.close(id: itemID)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            }
        )

        let hostingView = NSHostingView(rootView: cardView)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = 12
        hostingView.layer?.masksToBounds = true
        panel.contentView = hostingView

        entries[itemID] = CardEntry(id: itemID, panel: panel, viewModel: viewModel)
        creationOrder.append(itemID)
        cascadeStep += 1

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        onCountChanged?(entries.count)
    }

    // MARK: - Color & Size Quick Actions

    public func cycleColor(id: UUID) {
        guard let entry = entries[id] else { return }
        entry.viewModel.colorIndex += 1
    }

    public func resizeCard(id: UUID, to targetSize: NSSize) {
        guard let entry = entries[id] else { return }
        let clamped = clampedSize(targetSize, for: entry.panel)
        let current = entry.panel.frame
        let newFrame = NSRect(
            x: current.minX,
            y: current.maxY - clamped.height,
            width: clamped.width,
            height: clamped.height
        )
        entry.panel.setFrame(newFrame, display: true, animate: true)
    }

    /// Smoothly cycles a single card through Compact (240×140) -> Standard (300×200) -> Large (420×300).
    public func cycleSize(id: UUID) {
        guard let entry = entries[id] else { return }
        let w = entry.panel.frame.width
        let nextPreset: FloatingCardSizePreset
        if w < 270 {
            nextPreset = .medium
        } else if w < 365 {
            nextPreset = .large
        } else {
            nextPreset = .compact
        }
        let dim = nextPreset.uniformSize
        resizeCard(id: id, to: NSSize(width: dim.width, height: dim.height))
    }

    /// Resizes EVERY open floating card to match the exact width & height of `id`!
    public func uniformAllCardsToMatch(id: UUID) {
        guard let reference = entries[id] else { return }
        uniformAllCards(to: reference.panel.frame.size)
    }

    /// Resizes EVERY open floating card to a uniform width & height (keeping each card's top-left anchor).
    public func uniformAllCards(to targetSize: NSSize) {
        for entry in entries.values {
            let clamped = clampedSize(targetSize, for: entry.panel)
            let current = entry.panel.frame
            let newFrame = NSRect(
                x: current.minX,
                y: current.maxY - clamped.height,
                width: clamped.width,
                height: clamped.height
            )
            entry.panel.setFrame(newFrame, display: true, animate: true)
        }
    }

    /// Resizes all open cards to the user's configured default size preset (or Standard 300×200 if Auto).
    public func uniformAllCardsToPreset(_ preset: FloatingCardSizePreset? = nil) {
        let dim = (preset ?? settings.floatingCardSizePreset).uniformSize
        uniformAllCards(to: NSSize(width: dim.width, height: dim.height))
    }

    /// Neatly arranges all open floating cards along the right side of the active screen
    /// in tidy non-overlapping columns (optionally unifying their size at the same time).
    public func arrangeAllCards(uniformSize: NSSize? = nil) {
        let ordered = creationOrder.compactMap { entries[$0] }
        guard !ordered.isEmpty else { return }

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 18
        let gap: CGFloat = 12

        var colRightX = visible.maxX - margin
        var cursorTopY = visible.maxY - margin
        var currentColMaxWidth: CGFloat = 0

        for entry in ordered {
            let size = clampedSize(uniformSize ?? entry.panel.frame.size, for: entry.panel)
            if cursorTopY - size.height < visible.minY + margin && currentColMaxWidth > 0 {
                // Start next column to the left
                colRightX -= (currentColMaxWidth + gap)
                cursorTopY = visible.maxY - margin
                currentColMaxWidth = 0
            }

            let originX = max(visible.minX + margin, colRightX - size.width)
            let originY = max(visible.minY + margin, cursorTopY - size.height)
            let targetFrame = NSRect(x: round(originX), y: round(originY), width: size.width, height: size.height)
            entry.panel.setFrame(targetFrame, display: true, animate: true)
            entry.panel.orderFrontRegardless()

            cursorTopY = originY - gap
            currentColMaxWidth = max(currentColMaxWidth, size.width)
        }
    }

    public func uniformAndArrangeAll() {
        let dim = settings.floatingCardSizePreset.uniformSize
        arrangeAllCards(uniformSize: NSSize(width: dim.width, height: dim.height))
    }

    public func close(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        creationOrder.removeAll { $0 == id }
        entry.panel.orderOut(nil)
        if entries.isEmpty {
            cascadeStep = 0
        }
        onCountChanged?(entries.count)
    }

    public func closeAll() {
        guard !entries.isEmpty else { return }
        let panels = entries.values.map { $0.panel }
        entries.removeAll()
        creationOrder.removeAll()
        cascadeStep = 0
        for panel in panels {
            panel.orderOut(nil)
        }
        onCountChanged?(0)
    }

    // MARK: - Smart Sizing & Cascading Placement

    private func clampedSize(_ size: NSSize, for panel: NSPanel) -> NSSize {
        NSSize(
            width: round(max(panel.minSize.width, min(panel.maxSize.width, size.width))),
            height: round(max(panel.minSize.height, min(panel.maxSize.height, size.height)))
        )
    }

    private func preferredSize(for item: ClipboardItem) -> NSSize {
        if let fixed = settings.floatingCardSizePreset.fixedSize {
            return NSSize(width: fixed.width, height: fixed.height)
        }

        switch item.type {
        case .image:
            if let w = item.imageWidth, let h = item.imageHeight, w > 0, h > 0 {
                let ratio = CGFloat(w) / CGFloat(h)
                let contentW: CGFloat
                let contentH: CGFloat
                if ratio >= 1.0 {
                    contentW = min(320, max(220, CGFloat(w)))
                    contentH = max(120, min(240, contentW / ratio))
                } else {
                    contentH = min(250, max(160, CGFloat(h)))
                    contentW = max(210, min(300, contentH * ratio))
                }
                return NSSize(width: round(contentW + 16), height: round(contentH + 68))
            }
            return NSSize(width: 280, height: 220)

        case .text:
            if item.hexColorComponents != nil {
                return NSSize(width: 252, height: 120)
            }
            let lines = item.lineCount
            let chars = item.characterCount
            if lines <= 2 && chars <= 60 {
                return NSSize(width: 268, height: 128)
            }
            let height = min(230, max(150, CGFloat(min(lines, 8)) * 20 + 82))
            return NSSize(width: 292, height: round(height))

        case .link:
            return NSSize(width: 292, height: 152)

        case .file:
            let rows = min(max(item.fileURLs.count, 1), 3)
            let height = CGFloat(rows) * 44 + 78
            return NSSize(width: 290, height: round(height))
        }
    }

    private func nextOrigin(for size: NSSize, avoidFrame: NSRect?) -> NSPoint {
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 20
        let step = cascadeStep % 7
        let offsetX = CGFloat(step) * 26
        let offsetY = CGFloat(step) * 30

        var baseX: CGFloat
        var baseY: CGFloat

        if let avoid = avoidFrame, avoid.maxX + margin + size.width <= visible.maxX - margin {
            baseX = avoid.maxX + 18 + offsetX
            baseY = avoid.maxY - size.height - offsetY
        } else {
            baseX = visible.maxX - size.width - margin - offsetX
            baseY = visible.maxY - size.height - margin - offsetY
        }

        let clampedX = max(visible.minX + margin, min(baseX, visible.maxX - size.width - margin))
        let clampedY = max(visible.minY + margin, min(baseY, visible.maxY - size.height - margin))
        return NSPoint(x: round(clampedX), y: round(clampedY))
    }
}

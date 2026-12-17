import AppKit
import Combine
import SwiftUI
import TinyClipboardCore

/// Manages one or multiple always-on-top desktop floating clipboard cards.
/// Supports smart cascading placement, hot-reloading language changes, deduplication
/// (re-floating an already open item brings it forward with a pulse), and clean teardown.
@MainActor
public final class FloatingCardManager {
    private struct CardEntry {
        let panel: FloatingCardPanel
        let viewModel: FloatingCardViewModel
    }

    private let settings: AppSettings
    private let imageStore: ImageStore
    private var entries: [UUID: CardEntry] = [:]
    private var cascadeStep: Int = 0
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
        let viewModel = FloatingCardViewModel(
            item: item,
            imageStore: imageStore,
            language: settings.resolvedLanguage
        )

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
            onClose: { [weak self] in
                self?.close(id: item.id)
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

        entries[item.id] = CardEntry(panel: panel, viewModel: viewModel)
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

    public func close(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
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
        cascadeStep = 0
        for panel in panels {
            panel.orderOut(nil)
        }
        onCountChanged?(0)
    }

    // MARK: - Smart Sizing & Cascading Placement

    private func preferredSize(for item: ClipboardItem) -> NSSize {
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
                return NSSize(width: 244, height: 118)
            }
            let lines = item.lineCount
            let chars = item.characterCount
            if lines <= 2 && chars <= 60 {
                return NSSize(width: 260, height: 126)
            }
            let height = min(230, max(150, CGFloat(min(lines, 8)) * 20 + 82))
            return NSSize(width: 290, height: round(height))

        case .link:
            return NSSize(width: 292, height: 152)

        case .file:
            let rows = min(max(item.fileURLs.count, 1), 3)
            let height = CGFloat(rows) * 44 + 78
            return NSSize(width: 288, height: round(height))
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

        // Prefer placing beside the main Clipo panel (to its right, or top-right of screen)
        // so popping multiple cards in a row is immediately visible alongside the search window.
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

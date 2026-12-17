import AppKit
import Combine
import SwiftUI
import TinyClipboardCore

/// Manages one or multiple always-on-top desktop floating clipboard cards,
/// plus the collapsible Floating Minimize Orb and glued vertical snap-stack layout.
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

    // Collapsible Floating Orb state
    private var orbPanel: FloatingOrbPanel?
    private var orbViewModel: FloatingOrbViewModel?
    private var savedOrbOrigin: NSPoint?
    public private(set) var isCollapsedToOrb: Bool = false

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
                self.orbViewModel?.language = resolved
            }
            .store(in: &cancellables)

        settings.$floatingCardPalette
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newPalette in
                guard let self else { return }
                for entry in self.entries.values {
                    entry.viewModel.palette = newPalette
                }
                self.orbViewModel?.palette = newPalette
            }
            .store(in: &cancellables)
    }

    /// Pops out `item` as a free-floating always-on-top desktop card.
    /// If cards were collapsed into the floating orb, automatically restores them so the new card is visible.
    public func float(item: ClipboardItem, avoidFrame: NSRect? = nil) {
        if isCollapsedToOrb {
            restoreAllFromOrb(snapStack: false)
        }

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
            onMinimizeAllToOrb: { [weak self] in
                self?.minimizeAllToOrb(anchorCardID: itemID)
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

    // MARK: - Collapsible Floating Orb (Minimize & Restore All Cards)

    public func minimizeAllToOrb(anchorCardID: UUID? = nil) {
        guard !entries.isEmpty, !isCollapsedToOrb else { return }
        isCollapsedToOrb = true

        let anchorFrame = anchorCardID.flatMap { entries[$0]?.panel.frame }
            ?? creationOrder.first.flatMap { entries[$0]?.panel.frame }

        for entry in entries.values {
            entry.panel.orderOut(nil)
        }

        let orbOrigin = resolvedOrbOrigin(anchorFrame: anchorFrame)
        ensureOrbPanel(at: orbOrigin)
        orbViewModel?.count = entries.count
        orbViewModel?.language = settings.resolvedLanguage
        orbViewModel?.palette = settings.floatingCardPalette

        if let orb = orbPanel {
            orb.setFrameOrigin(orbOrigin)
            orb.alphaValue = 0
            orb.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                orb.animator().alphaValue = 1
            }
        }

        onCountChanged?(entries.count)
    }

    public func restoreAllFromOrb(snapStack: Bool = false) {
        guard isCollapsedToOrb else { return }
        isCollapsedToOrb = false
        orbPanel?.orderOut(nil)

        let ordered = creationOrder.compactMap { entries[$0] }
        for entry in ordered {
            entry.panel.alphaValue = 0
            entry.panel.orderFrontRegardless()
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for entry in ordered {
                entry.panel.animator().alphaValue = 1
            }
        }

        if snapStack {
            uniformAndArrangeAll()
        }

        onCountChanged?(entries.count)
    }

    private func ensureOrbPanel(at origin: NSPoint) {
        if orbPanel != nil { return }
        let vm = FloatingOrbViewModel(
            count: entries.count,
            language: settings.resolvedLanguage,
            palette: settings.floatingCardPalette
        )
        let orbView = FloatingOrbView(
            viewModel: vm,
            onClick: { [weak self] in
                self?.restoreAllFromOrb(snapStack: false)
            },
            onRestoreAndStack: { [weak self] in
                self?.restoreAllFromOrb(snapStack: true)
            },
            onCloseAll: { [weak self] in
                self?.closeAll()
            },
            onPositionChanged: { [weak self] newOrigin in
                self?.savedOrbOrigin = newOrigin
            }
        )
        let panel = FloatingOrbPanel(origin: origin)
        let hostingView = NSHostingView(rootView: orbView)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        self.orbViewModel = vm
        self.orbPanel = panel
    }

    private func resolvedOrbOrigin(anchorFrame: NSRect?) -> NSPoint {
        let size = FloatingOrbPanel.orbSize
        if let saved = savedOrbOrigin,
           NSScreen.screens.contains(where: { $0.visibleFrame.intersects(NSRect(origin: saved, size: size)) }) {
            return saved
        }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let targetX: CGFloat
        let targetY: CGFloat
        if let anchor = anchorFrame {
            targetX = anchor.maxX - size.width
            targetY = anchor.maxY - size.height
        } else {
            targetX = visible.maxX - size.width - 20
            targetY = visible.maxY - size.height - 20
        }

        let clampedX = max(visible.minX + 8, min(targetX, visible.maxX - size.width - 8))
        let clampedY = max(visible.minY + 8, min(targetY, visible.maxY - size.height - 8))
        return NSPoint(x: round(clampedX), y: round(clampedY))
    }

    // MARK: - Color, Size & Glued Vertical Snap-Stack Quick Actions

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

    /// Unifies EVERY open floating card to `id`'s exact size AND snaps them vertically into a tight,
    /// edge-to-edge aligned column right where the cards sit (Image 1 -> Image 2!).
    public func uniformAllCardsToMatch(id: UUID) {
        guard let reference = entries[id] else { return }
        if isCollapsedToOrb {
            restoreAllFromOrb(snapStack: false)
        }
        let targetSize = reference.panel.frame.size
        let anchorX = reference.panel.frame.minX
        let screen = reference.panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        snapStackAllCards(uniformSize: targetSize, anchorLeftX: anchorX, preferredScreen: screen)
    }

    /// Resizes & snap-stacks all open cards to the user's configured default size preset (or Standard 300×200).
    public func uniformAllCardsToPreset(_ preset: FloatingCardSizePreset? = nil) {
        if isCollapsedToOrb {
            restoreAllFromOrb(snapStack: false)
        }
        let dim = (preset ?? settings.floatingCardSizePreset).uniformSize
        snapStackAllCards(uniformSize: NSSize(width: dim.width, height: dim.height), anchorLeftX: nil, preferredScreen: nil)
    }

    /// Neatly snaps all open floating cards vertically into a glued column (gap = 2pt),
    /// preserving top-to-bottom visual order and wrapping cleanly into a second column if needed.
    public func arrangeAllCards(uniformSize: NSSize? = nil) {
        if isCollapsedToOrb {
            restoreAllFromOrb(snapStack: false)
        }
        snapStackAllCards(uniformSize: uniformSize, anchorLeftX: nil, preferredScreen: nil)
    }

    public func uniformAndArrangeAll() {
        let dim = settings.floatingCardSizePreset.uniformSize
        arrangeAllCards(uniformSize: NSSize(width: dim.width, height: dim.height))
    }

    private func snapStackAllCards(
        uniformSize: NSSize?,
        anchorLeftX: CGFloat?,
        preferredScreen: NSScreen?
    ) {
        let allEntries = creationOrder.compactMap { entries[$0] }
        guard !allEntries.isEmpty else { return }

        // Preserve current top-to-bottom visual order on screen so cards feel naturally magnetized together
        let ordered = allEntries.sorted { lhs, rhs in
            if abs(lhs.panel.frame.maxY - rhs.panel.frame.maxY) > 6 {
                return lhs.panel.frame.maxY > rhs.panel.frame.maxY
            }
            let lIdx = creationOrder.firstIndex(of: lhs.id) ?? 0
            let rIdx = creationOrder.firstIndex(of: rhs.id) ?? 0
            return lIdx < rIdx
        }

        let mouseLoc = NSEvent.mouseLocation
        let screen = preferredScreen
            ?? NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let margin: CGFloat = 14
        let verticalSnapGap: CGFloat = 2   // Glued vertically edge-to-edge (crisp 2pt seam)
        let columnGap: CGFloat = 4

        let firstSize = clampedSize(uniformSize ?? ordered[0].panel.frame.size, for: ordered[0].panel)
        let baseLeftX: CGFloat
        if let anchorLeftX {
            baseLeftX = max(visible.minX + margin, min(anchorLeftX, visible.maxX - firstSize.width - margin))
        } else {
            baseLeftX = max(visible.minX + margin, visible.maxX - firstSize.width - margin)
        }

        // Compute total single-column height to decide optimal starting top Y (keep near top card if it fits!)
        let totalHeight = ordered.reduce(CGFloat(0)) { acc, entry in
            acc + clampedSize(uniformSize ?? entry.panel.frame.size, for: entry.panel).height
        } + CGFloat(max(0, ordered.count - 1)) * verticalSnapGap

        let naturalTopY = ordered.first?.panel.frame.maxY ?? (visible.maxY - margin)
        let startTopY: CGFloat
        if anchorLeftX != nil && (naturalTopY - totalHeight) >= visible.minY + margin && naturalTopY <= visible.maxY - margin {
            startTopY = naturalTopY
        } else {
            startTopY = visible.maxY - margin
        }

        var currentColLeftX = baseLeftX
        var cursorTopY = startTopY
        var currentColWidth: CGFloat = 0
        var targetFrames: [(FloatingCardPanel, NSRect)] = []
        targetFrames.reserveCapacity(ordered.count)

        for entry in ordered {
            let size = clampedSize(uniformSize ?? entry.panel.frame.size, for: entry.panel)
            if cursorTopY - size.height < visible.minY + margin && currentColWidth > 0 {
                // Overflow to adjacent glued column (grow leftward if near right edge, else rightward)
                let candidateLeft = currentColLeftX - size.width - columnGap
                if candidateLeft >= visible.minX + margin {
                    currentColLeftX = candidateLeft
                } else {
                    currentColLeftX = min(visible.maxX - size.width - margin, currentColLeftX + currentColWidth + columnGap)
                }
                cursorTopY = visible.maxY - margin
                currentColWidth = 0
            }

            let x = round(max(visible.minX + margin, min(currentColLeftX, visible.maxX - size.width - margin)))
            let y = round(max(visible.minY + margin, cursorTopY - size.height))
            targetFrames.append((entry.panel, NSRect(x: x, y: y, width: size.width, height: size.height)))

            cursorTopY = y - verticalSnapGap
            currentColWidth = max(currentColWidth, size.width)
        }

        // Synchronized smooth magnet-snap animation across all cards in one CoreAnimation transaction
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for (panel, frame) in targetFrames {
                panel.animator().setFrame(frame, display: true)
            }
        }
        for (panel, _) in targetFrames {
            panel.orderFrontRegardless()
        }
    }

    public func close(id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        creationOrder.removeAll { $0 == id }
        entry.panel.orderOut(nil)
        if entries.isEmpty {
            cascadeStep = 0
            isCollapsedToOrb = false
            orbPanel?.orderOut(nil)
        } else {
            orbViewModel?.count = entries.count
        }
        onCountChanged?(entries.count)
    }

    public func closeAll() {
        let hadAny = !entries.isEmpty || isCollapsedToOrb
        guard hadAny else { return }
        let panels = entries.values.map { $0.panel }
        entries.removeAll()
        creationOrder.removeAll()
        cascadeStep = 0
        isCollapsedToOrb = false
        orbPanel?.orderOut(nil)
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

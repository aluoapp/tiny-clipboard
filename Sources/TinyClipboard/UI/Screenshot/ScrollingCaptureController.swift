import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import TinyClipboardCore

@MainActor
final class ScrollingCaptureHUDState: ObservableObject {
    @Published var width: Int = 0
    @Published var height: Int = 0
    @Published var sliceCount: Int = 0
    @Published var previewImage: NSImage?
    @Published var isAutoScrolling: Bool = false
    @Published var isPaused: Bool = false
    @Published var statusKey: String = "shot.scroll.status_ready"
    @Published var reachedLimit: Bool = false
    @Published var reachedBottom: Bool = false
    let canAutoScroll: Bool

    init(canAutoScroll: Bool) {
        self.canAutoScroll = canAutoScroll
    }
}

/// Manages live scrolling screenshot capture with a click-through selection frame,
/// external floating HUD with live stitched preview, manual scroll capture, and optional
/// Accessibility-backed auto-scrolling (Direct build only).
@MainActor
public final class ScrollingCaptureController {
    private var frameWindow: NSPanel?
    private var hudWindow: NSPanel?
    private var captureTask: Task<Void, Never>?
    private var autoScrollTask: Task<Void, Never>?
    private var escGlobalMonitor: Any?
    private var escLocalMonitor: Any?

    private let settings: AppSettings
    private let stitcher = ImageStitcher(maxOutputHeight: 24_000)
    private let stitchingQueue = DispatchQueue(label: "com.clipo.screenshot.stitch", qos: .userInitiated)
    private var hudState: ScrollingCaptureHUDState?
    private var captureRect: CGRect = .zero
    private var unchangedTicksDuringAutoScroll = 0
    private var autoScrollAnchorIndex = 0
    private var lastPreviewRefresh: CFAbsoluteTime = 0

    public var isActive: Bool { captureTask != nil }

    public var onFinishEdit: ((CGImage) -> Void)?
    public var onFinishCopy: ((CGImage) -> Void)?
    public var onFinishSave: ((CGImage) -> Void)?

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public func start(appKitRect: CGRect) {
        cancel()
        guard appKitRect.width >= 40, appKitRect.height >= 60 else { return }

        self.captureRect = appKitRect
        stitcher.reset()
        unchangedTicksDuringAutoScroll = 0
        autoScrollAnchorIndex = 0
        lastPreviewRefresh = 0

        let canAuto = !BuildChannel.isAppStore && AXIsProcessTrusted()
        let state = ScrollingCaptureHUDState(canAutoScroll: canAuto)
        state.width = Int(appKitRect.width)
        state.height = Int(appKitRect.height)
        self.hudState = state

        showFrameOverlay(around: appKitRect)
        showHUD(nextTo: appKitRect, state: state)
        installEscapeMonitors()

        // Capture loop using ScreenCaptureKit session on macOS 14+ (low overhead)
        captureTask = Task { @MainActor [weak self] in
            // Wait 1–2 VSync frames (~75ms) so WindowServer finishes removing the selection overlay
            // before grabbing Frame 0 (prevents the selection overlay's orange dashed rect from leaking in).
            try? await Task.sleep(nanoseconds: 75_000_000)
            guard let self, !Task.isCancelled else { return }

            var session: Any?
            if #available(macOS 14.0, *) {
                var excluded: [CGWindowID] = []
                if let fw = self.frameWindow { excluded.append(CGWindowID(fw.windowNumber)) }
                if let hw = self.hudWindow { excluded.append(CGWindowID(hw.windowNumber)) }
                session = await ScreenCaptureService.shared.makeScrollingSession(
                    appKitRect: appKitRect,
                    excludingWindowIDs: excluded
                )
            }

            while !Task.isCancelled {
                if self.hudState?.isPaused == true {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    continue
                }

                let cgFrame: CGImage?
                if #available(macOS 14.0, *), let scSession = session as? ScreenCaptureService.ScrollingCaptureSession {
                    cgFrame = await scSession.grabFrame()
                } else {
                    var excluded: [CGWindowID] = []
                    if let fw = self.frameWindow { excluded.append(CGWindowID(fw.windowNumber)) }
                    if let hw = self.hudWindow { excluded.append(CGWindowID(hw.windowNumber)) }
                    cgFrame = await ScreenCaptureService.shared.captureRegion(
                        appKitRect: appKitRect,
                        excludingWindowIDs: excluded
                    )
                }

                if let cgFrame {
                    await self.processFrame(cgFrame)
                }

                // High-responsiveness ~20 fps pacing (safe because ImageStitcher is now < 1.5 ms/frame)
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
        }
    }

    public func cancel() {
        stopAutoScroll()
        captureTask?.cancel()
        captureTask = nil

        if let m = escGlobalMonitor {
            NSEvent.removeMonitor(m)
            escGlobalMonitor = nil
        }
        if let m = escLocalMonitor {
            NSEvent.removeMonitor(m)
            escLocalMonitor = nil
        }

        frameWindow?.orderOut(nil)
        frameWindow?.contentView = nil
        frameWindow = nil

        hudWindow?.orderOut(nil)
        hudWindow?.contentView = nil
        hudWindow = nil
        hudState = nil
    }

    // MARK: - Frame Stitching Pipeline

    private func processFrame(_ frame: CGImage) async {
        let stitcherRef = self.stitcher
        let nowForPreview = CFAbsoluteTimeGetCurrent()
        let allowPreviewRender = (nowForPreview - lastPreviewRefresh) >= 0.12
        let result: (StitchAppendResult, CGImage?) = await withCheckedContinuation { cont in
            stitchingQueue.async {
                let res = stitcherRef.append(frame: frame)
                var preview: CGImage?
                let shouldRefreshPreview: Bool
                switch res {
                case .initialized, .reachedMaxHeight:
                    shouldRefreshPreview = true
                case .appended:
                    shouldRefreshPreview = allowPreviewRender
                default:
                    shouldRefreshPreview = false
                }
                if shouldRefreshPreview {
                    preview = stitcherRef.renderPreviewThumbnail(maxWidth: 210, maxHeight: 720)
                }
                cont.resume(returning: (res, preview))
            }
        }

        guard let state = self.hudState else { return }
        let (appendResult, previewCG) = result

        switch appendResult {
        case .initialized(let w, let h):
            state.width = w
            state.height = h
            state.statusKey = "shot.scroll.status_ready"
            if let previewCG {
                lastPreviewRefresh = CFAbsoluteTimeGetCurrent()
                state.previewImage = NSImage(cgImage: previewCG, size: NSSize(width: previewCG.width, height: previewCG.height))
            }

        case .appended(_, let totalH, _):
            state.height = totalH
            state.sliceCount = stitcher.appendedSliceCount
            state.statusKey = "shot.scroll.status_capturing"
            state.reachedBottom = false
            unchangedTicksDuringAutoScroll = 0

            if let previewCG {
                lastPreviewRefresh = CFAbsoluteTimeGetCurrent()
                state.previewImage = NSImage(cgImage: previewCG, size: NSSize(width: previewCG.width, height: previewCG.height))
            }

        case .unchanged:
            if state.isAutoScrolling {
                unchangedTicksDuringAutoScroll += 1
                // If an embedded iframe/video (e.g. YouTube) swallows scroll events at the current anchor,
                // probe alternate left/right/center anchors before concluding we truly hit page bottom.
                if unchangedTicksDuringAutoScroll == 6 || unchangedTicksDuringAutoScroll == 12 {
                    autoScrollAnchorIndex = (autoScrollAnchorIndex + 1) % 3
                } else if unchangedTicksDuringAutoScroll >= 20 {
                    stopAutoScroll()
                    state.reachedBottom = true
                    state.statusKey = "shot.scroll.status_bottom"
                }
            }

        case .scrolledUp:
            state.statusKey = "shot.scroll.status_scroll_down"

        case .reachedMaxHeight(let totalH):
            state.height = totalH
            state.reachedLimit = true
            state.statusKey = "shot.scroll.status_limit"
            stopAutoScroll()
            if let previewCG {
                state.previewImage = NSImage(cgImage: previewCG, size: NSSize(width: previewCG.width, height: previewCG.height))
            }

        case .noMatch:
            break
        }
    }

    // MARK: - Auto-Scroll (Direct Build + Accessibility)

    private func toggleAutoScroll() {
        guard let state = hudState else { return }
        if state.isAutoScrolling {
            stopAutoScroll()
            return
        }

        if BuildChannel.isAppStore {
            return
        }

        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            state.statusKey = "shot.scroll.status_need_ax"
            return
        }

        unchangedTicksDuringAutoScroll = 0
        autoScrollAnchorIndex = 0
        state.isPaused = false
        state.isAutoScrolling = true
        state.reachedBottom = false
        state.statusKey = "shot.scroll.status_auto"

        let inset = min(44.0, captureRect.width * 0.12)
        let candidateAppKitPoints: [CGPoint] = [
            CGPoint(x: captureRect.minX + inset, y: captureRect.midY),
            CGPoint(x: captureRect.maxX - inset, y: captureRect.midY),
            CGPoint(x: captureRect.midX, y: captureRect.midY)
        ]
        let primaryH = ScreenCaptureService.primaryScreenHeight
        let candidateQuartzPoints = candidateAppKitPoints.map { pt in
            CGPoint(x: pt.x, y: primaryH - pt.y)
        }

        autoScrollTask = Task { @MainActor [weak self] in
            var lastWarpedIndex = -1
            while !Task.isCancelled {
                guard let self, let st = self.hudState, st.isAutoScrolling, !st.isPaused else { break }
                let idx = self.autoScrollAnchorIndex % candidateQuartzPoints.count
                let targetPt = candidateQuartzPoints[idx]
                if idx != lastWarpedIndex {
                    CGWarpMouseCursorPosition(targetPt)
                    lastWarpedIndex = idx
                    try? await Task.sleep(nanoseconds: 80_000_000)
                }
                if let scrollEvent = CGEvent(
                    scrollWheelEvent2Source: nil,
                    units: .pixel,
                    wheelCount: 1,
                    wheel1: -145,
                    wheel2: 0,
                    wheel3: 0
                ) {
                    scrollEvent.location = targetPt
                    scrollEvent.post(tap: .cghidEventTap)
                }
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        hudState?.isAutoScrolling = false
        if hudState?.statusKey == "shot.scroll.status_auto" {
            hudState?.statusKey = "shot.scroll.status_ready"
        }
    }

    // MARK: - Finalize Actions

    private func finalize(mode: FinalizeAction) {
        stopAutoScroll()
        captureTask?.cancel()
        captureTask = nil

        let stitcherRef = self.stitcher
        stitchingQueue.async { [weak self] in
            let rendered = stitcherRef.renderStitchedImage()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.cancel()
                guard let finalImage = rendered else { return }
                if self.settings.screenshotPlaySound {
                    ScreenCaptureService.playShutterSound()
                }
                switch mode {
                case .edit:
                    self.onFinishEdit?(finalImage)
                case .copy:
                    self.onFinishCopy?(finalImage)
                case .save:
                    self.onFinishSave?(finalImage)
                }
            }
        }
    }

    private enum FinalizeAction {
        case edit, copy, save
    }

    // MARK: - Overlay Windows

    private func showFrameOverlay(around appKitRect: CGRect) {
        // Place the dashed stroke strictly OUTSIDE appKitRect (3+ pt outer clearance) so even
        // on fallback capture paths it can never overlap a single pixel of the captured region.
        let pad: CGFloat = 7
        let outerFrame = appKitRect.insetBy(dx: -pad, dy: -pad)

        let panel = NSPanel(
            contentRect: outerFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false

        let borderView = ScrollFrameBorderView(frame: CGRect(origin: .zero, size: outerFrame.size), padding: pad)
        panel.contentView = borderView
        panel.orderFrontRegardless()
        self.frameWindow = panel
    }

    private func showHUD(nextTo appKitRect: CGRect, state: ScrollingCaptureHUDState) {
        let hudW: CGFloat = 236
        let hudH: CGFloat = 390
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: appKitRect.midX, y: appKitRect.midY)) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        var hx = appKitRect.maxX + 14
        if hx + hudW > vf.maxX - 8 {
            if appKitRect.minX - hudW - 14 >= vf.minX + 8 {
                hx = appKitRect.minX - hudW - 14
            } else {
                hx = vf.maxX - hudW - 16
            }
        }
        var hy = appKitRect.midY - hudH / 2
        hy = max(vf.minY + 12, min(vf.maxY - hudH - 12, hy))

        let panel = NSPanel(
            contentRect: CGRect(x: hx, y: hy, width: hudW, height: hudH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating + 1
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        // CRITICAL: Keep false on borderless NSHostingView panels! macOS 15+ AppKit's
        // _resetDragMargins -> _regionForOpaqueViewsBlockingDraggableFrame triggers re-entrant
        // SwiftUI AttributeGraph updates inside NSDisplayCycleFlush and crashes with SIGTRAP.
        // Header dragging is handled safely via WindowDragHeaderView.
        panel.isMovableByWindowBackground = false

        let view = ScrollingCaptureHUDView(
            state: state,
            language: settings.resolvedLanguage,
            onToggleAutoScroll: { [weak self] in
                self?.toggleAutoScroll()
            },
            onTogglePause: { [weak self] in
                guard let st = self?.hudState else { return }
                st.isPaused.toggle()
                if st.isPaused {
                    self?.stopAutoScroll()
                    st.statusKey = "shot.scroll.status_paused"
                } else {
                    st.statusKey = "shot.scroll.status_ready"
                }
            },
            onEdit: { [weak self] in
                self?.finalize(mode: .edit)
            },
            onSave: { [weak self] in
                self?.finalize(mode: .save)
            },
            onCopy: { [weak self] in
                self?.finalize(mode: .copy)
            },
            onCancel: { [weak self] in
                self?.cancel()
            }
        )

        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: CGSize(width: hudW, height: hudH))
        panel.contentView = host
        panel.orderFrontRegardless()
        self.hudWindow = panel
    }

    private func installEscapeMonitors() {
        escGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in self?.cancel() }
            }
        }
        escLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancel()
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                self?.finalize(mode: .copy)
                return nil
            }
            return event
        }
    }
}

private final class ScrollFrameBorderView: NSView {
    private let padding: CGFloat

    init(frame: NSRect, padding: CGFloat) {
        self.padding = padding
        super.init(frame: frame)
        self.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let borderRect = bounds.insetBy(dx: 2.0, dy: 2.0)
        ctx.setStrokeColor(NSColor.systemOrange.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [7, 4])
        ctx.addPath(CGPath(roundedRect: borderRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.strokePath()
    }
}

private struct ScrollingCaptureHUDView: View {
    @ObservedObject var state: ScrollingCaptureHUDState
    let language: ResolvedLanguage
    let onToggleAutoScroll: () -> Void
    let onTogglePause: () -> Void
    let onEdit: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void

    private func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    var body: some View {
        VStack(spacing: 8) {
            // Header (safely draggable via WindowDragHeaderView without isMovableByWindowBackground crash)
            ZStack {
                WindowDragHeaderView()
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.isPaused ? Color.gray : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(t("shot.scroll.hud_title"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text("\(state.width)×\(state.height)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.68))
                }
                .allowsHitTesting(false)
            }
            .frame(height: 20)

            // Live stitched preview thumbnail (auto-scrolls to bottom as new content arrives)
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                if let img = state.previewImage {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(spacing: 0) {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .cornerRadius(4)
                                Color.clear.frame(height: 1).id("scrollBottom")
                            }
                        }
                        .padding(4)
                        .onChange(of: state.height) { _ in
                            proxy.scrollTo("scrollBottom", anchor: .bottom)
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(t("shot.scroll.waiting"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
            )

            // Status caption
            Text(t(state.statusKey))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(state.reachedBottom || state.reachedLimit ? Color.orange : Color.white.opacity(0.78))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            // Control row
            HStack(spacing: 6) {
                if !BuildChannel.isAppStore {
                    Button(action: onToggleAutoScroll) {
                        HStack(spacing: 4) {
                            Image(systemName: state.isAutoScrolling ? "stop.fill" : "arrow.down.circle.fill")
                                .font(.system(size: 11))
                            Text(t(state.isAutoScrolling ? "shot.scroll.stop_auto" : "shot.scroll.auto"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(state.isAutoScrolling ? Color.red.opacity(0.85) : Color.white.opacity(0.14))
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onTogglePause) {
                    Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 30, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help(t(state.isPaused ? "shot.scroll.resume" : "shot.scroll.pause"))
            }

            // Action row
            HStack(spacing: 6) {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.red.opacity(0.9))
                        .frame(width: 30, height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help(t("shot.action.cancel"))

                Button(action: onSave) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 30, height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
                .help(t("shot.action.save"))

                Button(action: onEdit) {
                    Text(t("shot.scroll.edit"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)

                Button(action: onCopy) {
                    Text(t("shot.action.done"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(red: 0.11, green: 0.12, blue: 0.14).opacity(0.93))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
    }
}

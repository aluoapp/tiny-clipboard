import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI
import TinyClipboardCore

public enum ScreenshotCaptureMode: Sendable {
    case area
    case scroll
}

@MainActor
public final class ScreenshotOverlayController {
    private var windows: [ScreenshotOverlayWindow] = []
    private var overlayViews: [ScreenshotOverlayView] = []
    private var mode: ScreenshotCaptureMode = .area
    private var activeScreenID: CGDirectDisplayID?

    private let settings: AppSettings
    public var onFinishCopy: ((CGImage) -> Void)?
    public var onFinishPin: ((CGImage) -> Void)?
    public var onFinishSave: ((CGImage) -> Void)?
    public var onStartScrollCapture: ((CGRect) -> Void)?
    public var onCopyColorHex: ((String) -> Void)?

    public var isActive: Bool { !windows.isEmpty }

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public func start(mode: ScreenshotCaptureMode) {
        guard !isActive else { return }
        self.mode = mode

        Task { @MainActor [weak self] in
            guard let self else { return }
            let hasPerm = ScreenCaptureService.shared.hasScreenRecordingPermission
            if !hasPerm {
                _ = ScreenCaptureService.shared.requestScreenRecordingPermission()
                self.showPermissionAlert()
                return
            }

            let snapshots = await ScreenCaptureService.shared.captureAllScreens()
            guard !snapshots.isEmpty else {
                self.showPermissionAlert()
                return
            }

            let detectedWindows = ScreenCaptureService.onScreenWindows()
            self.presentOverlays(snapshots: snapshots, windows: detectedWindows)
        }
    }

    public func cancel() {
        for win in windows {
            win.orderOut(nil)
            win.contentView = nil
        }
        windows.removeAll()
        overlayViews.removeAll()
        activeScreenID = nil
    }

    private func presentOverlays(snapshots: [ScreenSnapshot], windows detectedWindows: [CapturedWindowInfo]) {
        NSCursor.crosshair.set()

        for snap in snapshots {
            let win = ScreenshotOverlayWindow(
                contentRect: snap.appKitFrame,
                screen: snap.screen
            )
            let view = ScreenshotOverlayView(
                snapshot: snap,
                detectedWindows: detectedWindows,
                mode: mode,
                settings: settings,
                onCancel: { [weak self] in
                    self?.cancel()
                },
                onSelectionClaimed: { [weak self] claimedID in
                    self?.handleSelectionClaimed(displayID: claimedID)
                },
                onModeChanged: { [weak self] newMode in
                    self?.handleModeChanged(newMode)
                },
                onCopyImage: { [weak self] img in
                    self?.cancel()
                    if self?.settings.screenshotPlaySound == true {
                        ScreenCaptureService.playShutterSound()
                    }
                    self?.onFinishCopy?(img)
                },
                onPinImage: { [weak self] img in
                    self?.cancel()
                    if self?.settings.screenshotPlaySound == true {
                        ScreenCaptureService.playShutterSound()
                    }
                    self?.onFinishPin?(img)
                },
                onSaveImage: { [weak self] img in
                    self?.cancel()
                    self?.onFinishSave?(img)
                },
                onStartScroll: { [weak self] appKitRect in
                    self?.cancel()
                    self?.onStartScrollCapture?(appKitRect)
                },
                onCopyColorHex: { [weak self] hex in
                    self?.cancel()
                    self?.onCopyColorHex?(hex)
                }
            )
            win.contentView = view
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(view)
            self.windows.append(win)
            self.overlayViews.append(view)
        }

        // Focus the window currently under the mouse cursor
        let mouseLoc = NSEvent.mouseLocation
        if let idx = snapshots.firstIndex(where: { $0.appKitFrame.contains(mouseLoc) }) {
            let win = windows[idx]
            win.makeKeyAndOrderFront(nil)
            win.makeFirstResponder(overlayViews[idx])
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleSelectionClaimed(displayID: CGDirectDisplayID) {
        activeScreenID = displayID
        for view in overlayViews where view.snapshot.displayID != displayID {
            view.setDimmedOnly(true)
        }
    }

    private func handleModeChanged(_ newMode: ScreenshotCaptureMode) {
        self.mode = newMode
        for view in overlayViews {
            view.setMode(newMode)
        }
    }

    private func showPermissionAlert() {
        let lang = settings.resolvedLanguage
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.string("shot.perm.title", language: lang)
        alert.informativeText = L10n.string("shot.perm.body", language: lang)
        alert.addButton(withTitle: L10n.string("shot.perm.open_settings", language: lang))
        alert.addButton(withTitle: L10n.string("shot.action.cancel", language: lang))
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCaptureService.shared.openScreenRecordingSettings()
        }
    }
}

private final class ScreenshotOverlayWindow: NSPanel {
    init(contentRect: NSRect, screen: NSScreen) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.setFrame(contentRect, display: false)
        self.level = .screenSaver
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isOpaque = true
        self.hasShadow = false
        self.backgroundColor = .clear
        self.acceptsMouseMovedEvents = true
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private enum ResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func cursor() -> NSCursor {
        switch self {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }
}

@MainActor
private final class ScreenshotOverlayView: NSView, NSTextViewDelegate {
    let snapshot: ScreenSnapshot
    private let detectedWindows: [CapturedWindowInfo]
    private var mode: ScreenshotCaptureMode
    private let settings: AppSettings
    private let annotationState = AnnotationSessionState(initialTool: .select)
    private let renderer = AnnotationRenderer()

    private let onCancel: () -> Void
    private let onSelectionClaimed: (CGDirectDisplayID) -> Void
    private let onModeChanged: (ScreenshotCaptureMode) -> Void
    private let onCopyImage: (CGImage) -> Void
    private let onPinImage: (CGImage) -> Void
    private let onSaveImage: (CGImage) -> Void
    private let onStartScroll: (CGRect) -> Void
    private let onCopyColorHex: (String) -> Void

    private var dimmedOnly = false
    private var hoverPoint: CGPoint = .zero
    private var hasHoverPoint = false
    private var hoveredWindowRect: CGRect? // top-left local coords

    // Selection rect in flipped top-left local view coordinates
    private var selectionRect: CGRect?
    private var isCreatingSelection = false
    private var selectionAnchor: CGPoint = .zero
    private var isMovingSelection = false
    private var moveStartPoint: CGPoint = .zero
    private var moveStartRect: CGRect = .zero
    private var activeResizeHandle: ResizeHandle?

    // Annotation drawing inside selection (coords relative to selectionRect.origin!)
    private var isAnnotationMode = false
    private var activeDraft: AnnotationItem?
    private var draggingAnnotationID: UUID?
    private var draggingOriginalAnnotation: AnnotationItem?
    private var didPushUndoForDrag = false

    private var inlineTextView: NSTextView?
    private var inlineTextLocalOrigin: CGPoint = .zero // relative to selectionRect.origin
    private var editingExistingTextID: UUID?

    private var toolbarHostView: NSHostingView<AnyView>?
    private var scrollConfirmHostView: NSHostingView<AnyView>?
    private var trackingArea: NSTrackingArea?
    private var cancellables: Set<AnyCancellable> = []
    private var cachedCropRect: CGRect = .zero
    private var cachedCropImage: CGImage?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        snapshot: ScreenSnapshot,
        detectedWindows: [CapturedWindowInfo],
        mode: ScreenshotCaptureMode,
        settings: AppSettings,
        onCancel: @escaping () -> Void,
        onSelectionClaimed: @escaping (CGDirectDisplayID) -> Void,
        onModeChanged: @escaping (ScreenshotCaptureMode) -> Void,
        onCopyImage: @escaping (CGImage) -> Void,
        onPinImage: @escaping (CGImage) -> Void,
        onSaveImage: @escaping (CGImage) -> Void,
        onStartScroll: @escaping (CGRect) -> Void,
        onCopyColorHex: @escaping (String) -> Void
    ) {
        self.snapshot = snapshot
        self.detectedWindows = detectedWindows
        self.mode = mode
        self.settings = settings
        self.onCancel = onCancel
        self.onSelectionClaimed = onSelectionClaimed
        self.onModeChanged = onModeChanged
        self.onCopyImage = onCopyImage
        self.onPinImage = onPinImage
        self.onSaveImage = onSaveImage
        self.onStartScroll = onStartScroll
        self.onCopyColorHex = onCopyColorHex

        super.init(frame: CGRect(origin: .zero, size: snapshot.appKitFrame.size))
        self.wantsLayer = true

        annotationState.$annotations
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)

        annotationState.$selectedID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)

        annotationState.$tool
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTool in
                guard let self else { return }
                self.isAnnotationMode = (newTool != .select)
                if newTool != .text {
                    self.commitInlineTextIfNeeded()
                }
                self.needsDisplay = true
            }
            .store(in: &cancellables)

        let initialMouse = NSEvent.mouseLocation
        if snapshot.appKitFrame.contains(initialMouse) {
            hoverPoint = localTopLeft(fromAppKitGlobal: initialMouse)
            hasHoverPoint = true
            hoveredWindowRect = windowRectUnder(localPoint: hoverPoint)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setDimmedOnly(_ flag: Bool) {
        dimmedOnly = flag
        needsDisplay = true
    }

    func setMode(_ newMode: ScreenshotCaptureMode) {
        guard mode != newMode else { return }
        mode = newMode
        if let sel = selectionRect, !isCreatingSelection, activeResizeHandle == nil, !isMovingSelection {
            if mode == .scroll {
                showScrollConfirmBar(for: sel)
            } else {
                showAnnotationToolbar(for: sel)
            }
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Coordinate Conversion

    private func localTopLeft(fromAppKitGlobal pt: CGPoint) -> CGPoint {
        let localX = pt.x - snapshot.appKitFrame.origin.x
        let localY = snapshot.appKitFrame.maxY - pt.y
        return CGPoint(x: localX, y: localY)
    }

    private func appKitGlobalRect(fromLocalTopLeft rect: CGRect) -> CGRect {
        let globalX = snapshot.appKitFrame.origin.x + rect.origin.x
        let globalY = snapshot.appKitFrame.maxY - rect.maxY
        return CGRect(x: globalX, y: globalY, width: rect.width, height: rect.height)
    }

    private func pixelRect(fromLocalTopLeft rect: CGRect) -> CGRect {
        let scaleX = CGFloat(snapshot.image.width) / max(1, bounds.width)
        let scaleY = CGFloat(snapshot.image.height) / max(1, bounds.height)
        return CGRect(
            x: (rect.origin.x * scaleX).rounded(),
            y: (rect.origin.y * scaleY).rounded(),
            width: max(1, (rect.width * scaleX).rounded()),
            height: max(1, (rect.height * scaleY).rounded())
        ).intersection(CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height))
    }

    private func windowRectUnder(localPoint: CGPoint) -> CGRect? {
        let appKitPt = CGPoint(
            x: snapshot.appKitFrame.origin.x + localPoint.x,
            y: snapshot.appKitFrame.maxY - localPoint.y
        )
        for win in detectedWindows {
            if win.appKitFrame.contains(appKitPt) {
                let clipped = win.appKitFrame.intersection(snapshot.appKitFrame)
                guard clipped.width >= 20, clipped.height >= 20 else { continue }
                let localOrigin = localTopLeft(fromAppKitGlobal: CGPoint(x: clipped.minX, y: clipped.maxY))
                return CGRect(origin: localOrigin, size: clipped.size)
            }
        }
        return nil
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Draw full frozen screen snapshot upright inside flipped view
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(snapshot.image, in: bounds)
        ctx.restoreGState()

        if dimmedOnly {
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
            ctx.fill(bounds)
            return
        }

        // 2. Dim outside active selection (or hovered window)
        let cutoutRect = selectionRect ?? hoveredWindowRect
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: selectionRect == nil ? 0.34 : 0.44))
        if let cutout = cutoutRect, cutout.width > 1, cutout.height > 1 {
            ctx.beginPath()
            ctx.addRect(bounds)
            ctx.addRect(cutout)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 3. Draw hovered window outline before selection starts
        if selectionRect == nil, let hw = hoveredWindowRect {
            ctx.saveGState()
            let strokeColor = mode == .scroll ? NSColor.systemOrange.cgColor : NSColor.controlAccentColor.cgColor
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(hw.insetBy(dx: 1, dy: 1))
            ctx.restoreGState()
        }

        // 4. Draw committed + active annotations clipped inside selectionRect
        if let sel = selectionRect, sel.width > 2, sel.height > 2 {
            if (!annotationState.annotations.isEmpty || activeDraft != nil),
               let cropped = croppedBaseImage(for: sel) {
                ctx.saveGState()
                ctx.clip(to: sel)
                ctx.translateBy(x: sel.origin.x, y: sel.origin.y)
                renderer.drawAnnotations(
                    annotationState.annotations,
                    activeDraft: activeDraft,
                    selectedID: annotationState.selectedID,
                    baseImage: cropped,
                    in: ctx,
                    canvasSize: sel.size
                )
                ctx.restoreGState()
            }

            // Selection border
            ctx.saveGState()
            let borderColor = mode == .scroll ? NSColor.systemOrange.cgColor : NSColor.controlAccentColor.cgColor
            ctx.setStrokeColor(borderColor)
            ctx.setLineWidth(mode == .scroll ? 2.0 : 1.5)
            if mode == .scroll {
                ctx.setLineDash(phase: 0, lengths: [6, 4])
            }
            ctx.stroke(sel)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.restoreGState()

            // Resize handles (only when not mid-draw)
            if !isCreatingSelection {
                drawResizeHandles(for: sel, in: ctx)
            }

            // Dimensions badge
            let px = pixelRect(fromLocalTopLeft: sel)
            let dimText = mode == .scroll
                ? "\(Int(px.width)) × \(Int(px.height))  ·  \(L10n.string("shot.scroll.area_badge", language: settings.resolvedLanguage))"
                : "\(Int(px.width)) × \(Int(px.height))"
            drawBadge(text: dimText, aboveOrInside: sel, in: ctx)
        }

        // 5. Draw magnifier loupe while hovering or creating/resizing selection
        if settings.screenshotShowMagnifier,
           hasHoverPoint,
           (selectionRect == nil || isCreatingSelection || activeResizeHandle != nil) {
            drawMagnifierLoupe(near: hoverPoint, in: ctx)
        }

        // 6. Subtle instruction hint pill at top of screen before selection
        if selectionRect == nil {
            let hintKey = mode == .scroll ? "shot.scroll.hint_select" : "shot.hint.select"
            drawTopHint(L10n.string(hintKey, language: settings.resolvedLanguage), in: ctx)
        }
    }

    private func drawResizeHandles(for rect: CGRect, in ctx: CGContext) {
        let r: CGFloat = 4.0
        for (_, pt) in handlePoints(for: rect) {
            let hr = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: hr)
            ctx.setStrokeColor(mode == .scroll ? NSColor.systemOrange.cgColor : NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: hr)
        }
    }

    private func handlePoints(for rect: CGRect) -> [(ResizeHandle, CGPoint)] {
        [
            (.topLeft, CGPoint(x: rect.minX, y: rect.minY)),
            (.top, CGPoint(x: rect.midX, y: rect.minY)),
            (.topRight, CGPoint(x: rect.maxX, y: rect.minY)),
            (.right, CGPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)),
            (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)),
            (.left, CGPoint(x: rect.minX, y: rect.midY))
        ]
    }

    private func handleHit(at pt: CGPoint, for rect: CGRect) -> ResizeHandle? {
        for (handle, hp) in handlePoints(for: rect) {
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func drawBadge(text: String, aboveOrInside rect: CGRect, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 8, padY: CGFloat = 3.5
        let bw = sz.width + padX * 2
        let bh = sz.height + padY * 2
        let by = (rect.minY >= bh + 8) ? rect.minY - bh - 6 : rect.minY + 6
        let bx = max(6, min(bounds.width - bw - 6, rect.minX))
        let pill = CGRect(x: bx, y: by, width: bw, height: bh)

        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 0.86))
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + padY), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawTopHint(_ text: String, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14, padY: CGFloat = 6
        let bw = sz.width + padX * 2
        let bh = sz.height + padY * 2
        let pill = CGRect(x: (bounds.width - bw) / 2, y: 26, width: bw, height: bh)

        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 0.82))
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: bh / 2, cornerHeight: bh / 2, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
        ctx.setLineWidth(0.75)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: bh / 2, cornerHeight: bh / 2, transform: nil))
        ctx.strokePath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + padY), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawMagnifierLoupe(near pt: CGPoint, in ctx: CGContext) {
        let loupeW: CGFloat = 128
        let loupeH: CGFloat = 128
        let infoH: CGFloat = 40
        let offset: CGFloat = 20

        var lx = pt.x + offset
        var ly = pt.y + offset
        if lx + loupeW + 8 > bounds.width { lx = pt.x - loupeW - offset }
        if ly + loupeH + infoH + 8 > bounds.height { ly = pt.y - loupeH - infoH - offset }
        lx = max(6, lx)
        ly = max(6, ly)

        let imgRect = CGRect(x: lx, y: ly, width: loupeW, height: loupeH)
        let cardRect = CGRect(x: lx, y: ly, width: loupeW, height: loupeH + infoH)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 12, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 0.94))
        ctx.addPath(CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()

        // Crop zoomed pixel block around cursor
        let scaleX = CGFloat(snapshot.image.width) / max(1, bounds.width)
        let scaleY = CGFloat(snapshot.image.height) / max(1, bounds.height)
        let centerPxX = Int((pt.x * scaleX).rounded())
        let centerPxY = Int((pt.y * scaleY).rounded())
        let sampleSpan = 19 // odd number for exact center pixel
        let half = sampleSpan / 2
        let srcX = max(0, min(snapshot.image.width - sampleSpan, centerPxX - half))
        let srcY = max(0, min(snapshot.image.height - sampleSpan, centerPxY - half))

        if let zoomCrop = snapshot.image.cropping(to: CGRect(x: srcX, y: srcY, width: sampleSpan, height: sampleSpan)) {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: imgRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.clip()
            ctx.translateBy(x: imgRect.minX, y: imgRect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .none
            ctx.draw(zoomCrop, in: CGRect(origin: .zero, size: imgRect.size))
            ctx.restoreGState()
        }

        // Crosshair over center pixel
        let cellW = loupeW / CGFloat(sampleSpan)
        let cellH = loupeH / CGFloat(sampleSpan)
        let midRect = CGRect(
            x: imgRect.minX + CGFloat(half) * cellW,
            y: imgRect.minY + CGFloat(half) * cellH,
            width: cellW,
            height: cellH
        )
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.2)
        ctx.stroke(CGRect(x: imgRect.minX, y: midRect.midY - 0.5, width: loupeW, height: 1))
        ctx.stroke(CGRect(x: midRect.midX - 0.5, y: imgRect.minY, width: 1, height: loupeH))
        ctx.stroke(midRect)

        // Color readout bar
        let sampled = ScreenCaptureService.samplePixelColor(
            in: snapshot.image,
            topLeftPoint: CGPoint(x: centerPxX, y: centerPxY)
        )
        let hex = sampled?.hex ?? "#000000"
        let swatchRect = CGRect(x: lx + 8, y: ly + loupeH + 8, width: 12, height: 12)
        if let s = sampled {
            ctx.setFillColor(CGColor(red: CGFloat(s.r) / 255, green: CGFloat(s.g) / 255, blue: CGFloat(s.b) / 255, alpha: 1))
            ctx.addPath(CGPath(roundedRect: swatchRect, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.fillPath()
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let hexAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        (hex as NSString).draw(at: CGPoint(x: lx + 25, y: ly + loupeH + 6), withAttributes: hexAttrs)

        let posStr = "\(centerPxX), \(centerPxY)  [C]"
        let posAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.68)
        ]
        (posStr as NSString).draw(at: CGPoint(x: lx + 8, y: ly + loupeH + 22), withAttributes: posAttrs)
        NSGraphicsContext.restoreGraphicsState()

        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.25))
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: cardRect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.strokePath()
    }

    // MARK: - Pointer Events

    override func mouseMoved(with event: NSEvent) {
        guard !dimmedOnly else { return }
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        hasHoverPoint = true

        if selectionRect == nil {
            hoveredWindowRect = windowRectUnder(localPoint: pt)
            needsDisplay = true
        } else if let sel = selectionRect {
            if let handle = handleHit(at: pt, for: sel) {
                handle.cursor().set()
            } else if sel.contains(pt) {
                switch annotationState.tool {
                case .select: NSCursor.openHand.set()
                case .text: NSCursor.iBeam.set()
                default: NSCursor.crosshair.set()
                }
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !dimmedOnly else { return }
        let pt = convert(event.locationInWindow, from: nil)
        hoverPoint = pt
        hasHoverPoint = true

        // Double-click inside finalized area selection copies immediately!
        if event.clickCount == 2, let sel = selectionRect, sel.contains(pt), mode == .area, !isAnnotationMode {
            performCopyDone()
            return
        }

        // First selection drag
        if selectionRect == nil {
            onSelectionClaimed(snapshot.displayID)
            selectionAnchor = pt
            isCreatingSelection = true
            hoveredWindowRect = windowRectUnder(localPoint: pt)
            needsDisplay = true
            return
        }

        guard let sel = selectionRect else { return }

        // Check resize handles first (even while annotating, corners still resize nicely)
        if let handle = handleHit(at: pt, for: sel) {
            commitInlineTextIfNeeded()
            activeResizeHandle = handle
            moveStartPoint = pt
            moveStartRect = sel
            hideToolbarsTemporarily()
            return
        }

        // Inside selection
        if sel.contains(pt) {
            let localPt = CGPoint(x: pt.x - sel.origin.x, y: pt.y - sel.origin.y)
            if mode == .area && isAnnotationMode {
                handleAnnotationMouseDown(localPt: localPt, sel: sel, clickCount: event.clickCount)
                return
            }

            if mode == .area && annotationState.tool == .select {
                // Hit existing annotation first
                if let hit = annotationState.annotations.reversed().first(where: { $0.hitTest(point: localPt) }) {
                    annotationState.selectedID = hit.id
                    if event.clickCount == 2 && hit.tool == .text {
                        beginInlineTextEdit(localOrigin: hit.startPoint, sel: sel, existing: hit)
                        return
                    }
                    draggingAnnotationID = hit.id
                    draggingOriginalAnnotation = hit
                    moveStartPoint = localPt
                    didPushUndoForDrag = false
                    return
                }
                annotationState.selectedID = nil
            }

            // Otherwise move the whole selection rect
            commitInlineTextIfNeeded()
            isMovingSelection = true
            moveStartPoint = pt
            moveStartRect = sel
            hideToolbarsTemporarily()
            return
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dimmedOnly else { return }
        let pt = clamped(convert(event.locationInWindow, from: nil))
        hoverPoint = pt

        if isCreatingSelection {
            let dx = abs(pt.x - selectionAnchor.x)
            let dy = abs(pt.y - selectionAnchor.y)
            if dx >= 4 || dy >= 4 {
                selectionRect = CGRect(
                    x: min(selectionAnchor.x, pt.x),
                    y: min(selectionAnchor.y, pt.y),
                    width: dx,
                    height: dy
                )
            }
            needsDisplay = true
            return
        }

        if let handle = activeResizeHandle {
            selectionRect = resizedRect(from: moveStartRect, handle: handle, to: pt)
            needsDisplay = true
            return
        }

        if isMovingSelection {
            let dx = pt.x - moveStartPoint.x
            let dy = pt.y - moveStartPoint.y
            var next = moveStartRect.offsetBy(dx: dx, dy: dy)
            next.origin.x = max(0, min(bounds.width - next.width, next.origin.x))
            next.origin.y = max(0, min(bounds.height - next.height, next.origin.y))
            selectionRect = next
            needsDisplay = true
            return
        }

        guard let sel = selectionRect else { return }
        let localPt = CGPoint(
            x: max(0, min(sel.width, pt.x - sel.origin.x)),
            y: max(0, min(sel.height, pt.y - sel.origin.y))
        )

        if let id = draggingAnnotationID, let original = draggingOriginalAnnotation {
            let dx = localPt.x - moveStartPoint.x
            let dy = localPt.y - moveStartPoint.y
            if !didPushUndoForDrag && (abs(dx) > 1.5 || abs(dy) > 1.5) {
                annotationState.pushSnapshotForUndo()
                didPushUndoForDrag = true
            }
            if didPushUndoForDrag {
                annotationState.replace(id: id, with: original.translated(by: CGPoint(x: dx, y: dy)))
            }
            return
        }

        if var draft = activeDraft {
            switch draft.tool {
            case .pen, .highlighter, .mosaic:
                if let last = draft.points.last, hypot(localPt.x - last.x, localPt.y - last.y) >= 2.0 {
                    draft.points.append(localPt)
                    draft.endPoint = localPt
                }
            default:
                draft.endPoint = localPt
            }
            activeDraft = draft
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard !dimmedOnly else { return }

        if isCreatingSelection {
            isCreatingSelection = false
            if selectionRect == nil, let hw = hoveredWindowRect {
                // Single-click picks the hovered window!
                selectionRect = hw
            }
            if let sel = selectionRect, sel.width >= 8, sel.height >= 8 {
                if mode == .scroll {
                    showScrollConfirmBar(for: sel)
                } else {
                    showAnnotationToolbar(for: sel)
                }
            } else {
                selectionRect = nil
            }
            needsDisplay = true
            return
        }

        if activeResizeHandle != nil {
            activeResizeHandle = nil
            if let sel = selectionRect {
                if mode == .scroll {
                    showScrollConfirmBar(for: sel)
                } else {
                    showAnnotationToolbar(for: sel)
                }
            }
            needsDisplay = true
            return
        }

        if isMovingSelection {
            isMovingSelection = false
            if let sel = selectionRect {
                if mode == .scroll {
                    showScrollConfirmBar(for: sel)
                } else {
                    showAnnotationToolbar(for: sel)
                }
            }
            needsDisplay = true
            return
        }

        if draggingAnnotationID != nil {
            draggingAnnotationID = nil
            draggingOriginalAnnotation = nil
            didPushUndoForDrag = false
            return
        }

        if let draft = activeDraft {
            activeDraft = nil
            let shouldCommit: Bool
            switch draft.tool {
            case .rect, .ellipse:
                let r = draft.normalizedRect
                shouldCommit = r.width >= 3 || r.height >= 3
            case .arrow, .line:
                shouldCommit = hypot(draft.endPoint.x - draft.startPoint.x, draft.endPoint.y - draft.startPoint.y) >= 4
            case .pen, .highlighter, .mosaic:
                shouldCommit = !draft.points.isEmpty
            default:
                shouldCommit = false
            }
            if shouldCommit {
                annotationState.add(draft)
            }
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if inlineTextView != nil {
            commitInlineTextIfNeeded()
            return
        }
        onCancel()
    }

    // MARK: - Annotation Helpers inside Selection

    private func handleAnnotationMouseDown(localPt: CGPoint, sel: CGRect, clickCount: Int) {
        let tool = annotationState.tool
        if tool != .text {
            commitInlineTextIfNeeded()
        }

        switch tool {
        case .select:
            break
        case .text:
            if inlineTextView != nil {
                commitInlineTextIfNeeded()
                return
            }
            if let hit = annotationState.annotations.reversed().first(where: { $0.tool == .text && $0.hitTest(point: localPt) }) {
                beginInlineTextEdit(localOrigin: hit.startPoint, sel: sel, existing: hit)
            } else {
                beginInlineTextEdit(localOrigin: localPt, sel: sel, existing: nil)
            }
        case .step:
            let item = AnnotationItem(
                tool: .step,
                startPoint: localPt,
                endPoint: localPt,
                color: annotationState.color,
                lineWidth: annotationState.lineWidth.rawValue,
                stepNumber: annotationState.nextStepNumber
            )
            annotationState.add(item)
        case .pen, .highlighter, .mosaic:
            activeDraft = AnnotationItem(
                tool: tool,
                startPoint: localPt,
                endPoint: localPt,
                points: [localPt],
                color: annotationState.color,
                lineWidth: annotationState.lineWidth.rawValue,
                isFilled: annotationState.isFilled,
                mosaicStyle: annotationState.mosaicStyle
            )
            needsDisplay = true
        case .rect, .ellipse, .arrow, .line:
            activeDraft = AnnotationItem(
                tool: tool,
                startPoint: localPt,
                endPoint: localPt,
                color: annotationState.color,
                lineWidth: annotationState.lineWidth.rawValue,
                isFilled: annotationState.isFilled,
                mosaicStyle: annotationState.mosaicStyle
            )
            needsDisplay = true
        }
    }

    private func beginInlineTextEdit(localOrigin: CGPoint, sel: CGRect, existing: AnnotationItem?) {
        commitInlineTextIfNeeded()
        inlineTextLocalOrigin = localOrigin
        editingExistingTextID = existing?.id

        let fontSize = existing?.fontSize ?? annotationState.fontSize
        let color = existing?.color ?? annotationState.color
        let nsColor = NSColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)

        let viewOrigin = CGPoint(x: sel.origin.x + localOrigin.x, y: sel.origin.y + localOrigin.y)
        let tvW = max(120, min(300, sel.maxX - viewOrigin.x - 6))
        let tvH = max(fontSize * 1.6, 32)

        let tv = NSTextView(frame: CGRect(x: viewOrigin.x, y: viewOrigin.y, width: tvW, height: tvH))
        tv.isRichText = false
        tv.drawsBackground = true
        tv.backgroundColor = NSColor.black.withAlphaComponent(0.32)
        tv.textColor = nsColor
        tv.insertionPointColor = nsColor
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = true
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainerInset = NSSize(width: 4, height: 2)
        tv.wantsLayer = true
        tv.layer?.cornerRadius = 4
        tv.layer?.borderWidth = 1.2
        tv.layer?.borderColor = NSColor.controlAccentColor.cgColor
        tv.string = existing?.text ?? ""
        tv.delegate = self

        addSubview(tv)
        window?.makeFirstResponder(tv)
        self.inlineTextView = tv
    }

    private func commitInlineTextIfNeeded() {
        guard let tv = inlineTextView else { return }
        let content = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingExistingTextID
        let origin = inlineTextLocalOrigin

        tv.removeFromSuperview()
        inlineTextView = nil
        editingExistingTextID = nil

        if let existingID {
            if content.isEmpty {
                annotationState.selectedID = existingID
                annotationState.deleteSelected()
            } else if let idx = annotationState.annotations.firstIndex(where: { $0.id == existingID }) {
                var updated = annotationState.annotations[idx]
                updated.text = content
                updated.color = annotationState.color
                updated.fontSize = annotationState.fontSize
                annotationState.replace(id: existingID, with: updated, recordUndo: true)
            }
        } else if !content.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                startPoint: origin,
                endPoint: origin,
                color: annotationState.color,
                text: content,
                fontSize: annotationState.fontSize
            )
            annotationState.add(item)
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            textView.removeFromSuperview()
            inlineTextView = nil
            editingExistingTextID = nil
            window?.makeFirstResponder(self)
            needsDisplay = true
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) {
            commitInlineTextIfNeeded()
            return true
        }
        return false
    }

    func textDidEndEditing(_ notification: Notification) {
        commitInlineTextIfNeeded()
    }

    // MARK: - Toolbars

    private func hideToolbarsTemporarily() {
        toolbarHostView?.removeFromSuperview()
        toolbarHostView = nil
        scrollConfirmHostView?.removeFromSuperview()
        scrollConfirmHostView = nil
    }

    private func showAnnotationToolbar(for sel: CGRect) {
        hideToolbarsTemporarily()
        let barView = AnnotationToolbarView(
            state: annotationState,
            language: settings.resolvedLanguage,
            showScrollCaptureButton: true,
            onToolSelected: { [weak self] _ in
                self?.window?.makeFirstResponder(self)
            },
            onStartScrollCapture: { [weak self] in
                guard let self, let currentSel = self.selectionRect else { return }
                self.onStartScroll(self.appKitGlobalRect(fromLocalTopLeft: currentSel))
            },
            onPin: { [weak self] in
                self?.performPin()
            },
            onSave: { [weak self] in
                self?.performSave()
            },
            onCancel: { [weak self] in
                self?.onCancel()
            },
            onCopyDone: { [weak self] in
                self?.performCopyDone()
            }
        )

        let host = NSHostingView(rootView: AnyView(barView))
        let fitted = host.fittingSize
        let desiredW: CGFloat = max(620, fitted.width + 8)
        let desiredH: CGFloat = max(86, fitted.height + 4)
        var tx = sel.maxX - desiredW
        tx = max(10, min(bounds.width - desiredW - 10, tx))
        var ty = sel.maxY + 8
        if ty + desiredH > bounds.height - 8 {
            if sel.minY >= desiredH + 10 {
                ty = sel.minY - desiredH - 6
            } else {
                ty = max(10, bounds.height - desiredH - 12)
            }
        }
        host.frame = CGRect(x: tx, y: ty, width: desiredW, height: desiredH)
        addSubview(host)
        toolbarHostView = host
        window?.makeFirstResponder(self)
    }

    private func showScrollConfirmBar(for sel: CGRect) {
        hideToolbarsTemporarily()
        let lang = settings.resolvedLanguage
        let bar = HStack(spacing: 8) {
            Image(systemName: "arrow.up.and.down.text.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
            Text(L10n.string("shot.scroll.ready", language: lang))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
            Spacer().frame(width: 4)
            Button(L10n.string("shot.action.cancel", language: lang)) { [weak self] in
                self?.onCancel()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.10)))

            Button { [weak self] in
                guard let self, let current = self.selectionRect else { return }
                self.onStartScroll(self.appKitGlobalRect(fromLocalTopLeft: current))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10))
                    Text(L10n.string("shot.scroll.start", language: lang))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.15).opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)

        let host = NSHostingView(rootView: AnyView(bar))
        let bw: CGFloat = 380
        let bh: CGFloat = 44
        let tx = max(10, min(bounds.width - bw - 10, sel.midX - bw / 2))
        var ty = sel.maxY + 10
        if ty + bh > bounds.height - 10 {
            ty = sel.minY >= bh + 12 ? sel.minY - bh - 10 : max(10, bounds.height - bh - 14)
        }
        host.frame = CGRect(x: tx, y: ty, width: bw, height: bh)
        addSubview(host)
        scrollConfirmHostView = host
        window?.makeFirstResponder(self)
    }

    // MARK: - Finalize Actions

    private func croppedBaseImage(for sel: CGRect) -> CGImage? {
        let px = pixelRect(fromLocalTopLeft: sel)
        guard px.width >= 1, px.height >= 1 else { return nil }
        if px == cachedCropRect, let cached = cachedCropImage {
            return cached
        }
        let img = snapshot.image.cropping(to: px)
        cachedCropRect = px
        cachedCropImage = img
        return img
    }

    private func renderedFinalImage() -> CGImage? {
        commitInlineTextIfNeeded()
        guard let sel = selectionRect, let base = croppedBaseImage(for: sel) else { return nil }
        return renderer.renderCompositeImage(
            baseImage: base,
            annotations: annotationState.annotations,
            logicalCanvasSize: sel.size
        )
    }

    private func performCopyDone() {
        guard let img = renderedFinalImage() else { return }
        onCopyImage(img)
    }

    private func performPin() {
        guard let img = renderedFinalImage() else { return }
        onPinImage(img)
    }

    private func performSave() {
        guard let img = renderedFinalImage() else { return }
        onSaveImage(img)
    }

    // MARK: - Keyboard Shortcuts

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            if inlineTextView != nil {
                commitInlineTextIfNeeded()
            } else {
                onCancel()
            }
            return
        }

        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if let sel = selectionRect {
                if mode == .scroll {
                    onStartScroll(appKitGlobalRect(fromLocalTopLeft: sel))
                } else {
                    performCopyDone()
                }
            }
            return
        }

        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Press S (without modifiers, and not typing in text annotation) to switch into Scrolling Screenshot
        // — matches iShot ergonomics:
        //   1. If an area is already selected -> start live scrolling capture on that exact area immediately.
        //   2. If no area is selected yet -> toggle overlay between Area and Scroll mode in place.
        if inlineTextView == nil && mods.isEmpty && (event.keyCode == 1 || ch == "s") {
            if let sel = selectionRect {
                let globalRect = appKitGlobalRect(fromLocalTopLeft: sel)
                if globalRect.width >= 40 && globalRect.height >= 60 {
                    onStartScroll(globalRect)
                } else {
                    onModeChanged(.scroll)
                }
            } else {
                onModeChanged(mode == .scroll ? .area : .scroll)
            }
            return
        }

        if selectionRect == nil && mods.isEmpty && (event.keyCode == 8 || ch == "c") && hasHoverPoint {
            let scaleX = CGFloat(snapshot.image.width) / max(1, bounds.width)
            let scaleY = CGFloat(snapshot.image.height) / max(1, bounds.height)
            let pxPt = CGPoint(x: hoverPoint.x * scaleX, y: hoverPoint.y * scaleY)
            if let sampled = ScreenCaptureService.samplePixelColor(in: snapshot.image, topLeftPoint: pxPt) {
                onCopyColorHex(sampled.hex)
            }
            return
        }

        if mods.contains(.command) && ch == "z" {
            if mods.contains(.shift) {
                annotationState.redo()
            } else {
                annotationState.undo()
            }
            return
        }

        if mods == .command && (event.keyCode == 1 || ch == "s") && selectionRect != nil && mode == .area {
            performSave()
            return
        }

        if event.keyCode == 51 || event.keyCode == 117 { // Delete
            if annotationState.selectedID != nil {
                annotationState.deleteSelected()
                return
            }
        }

        if selectionRect != nil && mode == .area && mods.isEmpty {
            switch ch {
            case "v": annotationState.tool = .select; return
            case "1", "r": annotationState.tool = .rect; return
            case "2", "o": annotationState.tool = .ellipse; return
            case "3", "a": annotationState.tool = .arrow; return
            case "4", "l": annotationState.tool = .line; return
            case "5", "p": annotationState.tool = .pen; return
            case "6", "h": annotationState.tool = .highlighter; return
            case "7", "m": annotationState.tool = .mosaic; return
            case "8", "t": annotationState.tool = .text; return
            case "9", "n": annotationState.tool = .step; return
            default: break
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Geometry Helpers

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    private func resizedRect(from start: CGRect, handle: ResizeHandle, to pt: CGPoint) -> CGRect {
        var minX = start.minX, maxX = start.maxX
        var minY = start.minY, maxY = start.maxY
        switch handle {
        case .topLeft: minX = pt.x; minY = pt.y
        case .top: minY = pt.y
        case .topRight: maxX = pt.x; minY = pt.y
        case .right: maxX = pt.x
        case .bottomRight: maxX = pt.x; maxY = pt.y
        case .bottom: maxY = pt.y
        case .bottomLeft: minX = pt.x; maxY = pt.y
        case .left: minX = pt.x
        }
        return CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: max(12, abs(maxX - minX)),
            height: max(12, abs(maxY - minY))
        )
    }
}

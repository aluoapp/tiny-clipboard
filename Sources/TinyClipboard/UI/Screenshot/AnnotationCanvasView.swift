import AppKit
import Combine
import CoreGraphics
import Foundation
import TinyClipboardCore

/// Reusable flipped AppKit view for drawing, selecting, dragging, and inline text-editing annotations
/// over a captured `CGImage`. Used in both the standalone editor window (scrolling screenshots & clipboard
/// image editing) and as the core rendering engine for the live selection overlay.
@MainActor
public final class AnnotationCanvasView: NSView, NSTextViewDelegate {
    public let baseImage: CGImage
    public let state: AnnotationSessionState
    public let renderer = AnnotationRenderer()

    private var activeDraft: AnnotationItem?
    private var draggingAnnotationID: UUID?
    private var draggingOriginalItem: AnnotationItem?
    private var dragStartPoint: CGPoint = .zero
    private var didPushUndoForDrag = false

    private var inlineTextView: NSTextView?
    private var inlineTextOrigin: CGPoint = .zero
    private var editingExistingTextID: UUID?

    private var cancellables: Set<AnyCancellable> = []

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public init(baseImage: CGImage, state: AnnotationSessionState, logicalSize: CGSize) {
        self.baseImage = baseImage
        self.state = state
        super.init(frame: CGRect(origin: .zero, size: logicalSize))
        self.wantsLayer = true

        state.$annotations
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)

        state.$selectedID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.needsDisplay = true }
            .store(in: &cancellables)

        state.$tool
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newTool in
                guard let self else { return }
                if newTool != .text {
                    self.commitInlineTextIfNeeded()
                }
                self.window?.invalidateCursorRects(for: self)
            }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func renderFinalImage() -> CGImage? {
        commitInlineTextIfNeeded()
        return renderer.renderCompositeImage(
            baseImage: baseImage,
            annotations: state.annotations,
            logicalCanvasSize: bounds.size
        )
    }

    public override func resetCursorRects() {
        let cursor: NSCursor
        switch state.tool {
        case .select: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Draw base image upright inside flipped NSView
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: bounds)
        ctx.restoreGState()

        renderer.drawAnnotations(
            state.annotations,
            activeDraft: activeDraft,
            selectedID: state.selectedID,
            baseImage: baseImage,
            in: ctx,
            canvasSize: bounds.size
        )
    }

    // MARK: - Pointer Handling

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }

        if state.tool != .text {
            commitInlineTextIfNeeded()
        }

        switch state.tool {
        case .select:
            if let hit = state.annotations.reversed().first(where: { $0.hitTest(point: point) }) {
                state.selectedID = hit.id
                if event.clickCount == 2 && hit.tool == .text {
                    beginInlineTextEdit(at: hit.startPoint, existing: hit)
                    return
                }
                draggingAnnotationID = hit.id
                draggingOriginalItem = hit
                dragStartPoint = point
                didPushUndoForDrag = false
            } else {
                state.selectedID = nil
            }
            needsDisplay = true

        case .text:
            if inlineTextView != nil {
                commitInlineTextIfNeeded()
                return
            }
            if let hit = state.annotations.reversed().first(where: { $0.tool == .text && $0.hitTest(point: point) }) {
                beginInlineTextEdit(at: hit.startPoint, existing: hit)
            } else {
                beginInlineTextEdit(at: point, existing: nil)
            }

        case .step:
            let stepItem = AnnotationItem(
                tool: .step,
                startPoint: point,
                endPoint: point,
                color: state.color,
                lineWidth: state.lineWidth.rawValue,
                stepNumber: state.nextStepNumber
            )
            state.add(stepItem)

        case .pen, .highlighter, .mosaic:
            dragStartPoint = point
            activeDraft = AnnotationItem(
                tool: state.tool,
                startPoint: point,
                endPoint: point,
                points: [point],
                color: state.color,
                lineWidth: state.lineWidth.rawValue,
                isFilled: state.isFilled,
                mosaicStyle: state.mosaicStyle
            )
            needsDisplay = true

        case .rect, .ellipse, .arrow, .line:
            dragStartPoint = point
            activeDraft = AnnotationItem(
                tool: state.tool,
                startPoint: point,
                endPoint: point,
                color: state.color,
                lineWidth: state.lineWidth.rawValue,
                isFilled: state.isFilled,
                mosaicStyle: state.mosaicStyle
            )
            needsDisplay = true
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = clampedPoint(convert(event.locationInWindow, from: nil))

        if state.tool == .select, let id = draggingAnnotationID, let original = draggingOriginalItem {
            let dx = point.x - dragStartPoint.x
            let dy = point.y - dragStartPoint.y
            if !didPushUndoForDrag && (abs(dx) > 1.5 || abs(dy) > 1.5) {
                state.pushSnapshotForUndo()
                didPushUndoForDrag = true
            }
            if didPushUndoForDrag {
                state.replace(id: id, with: original.translated(by: CGPoint(x: dx, y: dy)), recordUndo: false)
            }
            return
        }

        guard var draft = activeDraft else { return }
        switch draft.tool {
        case .pen, .highlighter, .mosaic:
            if let last = draft.points.last, hypot(point.x - last.x, point.y - last.y) >= 2.0 {
                draft.points.append(point)
                draft.endPoint = point
            }
        default:
            draft.endPoint = point
        }
        activeDraft = draft
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        if state.tool == .select {
            draggingAnnotationID = nil
            draggingOriginalItem = nil
            didPushUndoForDrag = false
            return
        }

        guard let draft = activeDraft else { return }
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
        case .text, .step, .select:
            shouldCommit = false
        }

        if shouldCommit {
            state.add(draft)
        }
        needsDisplay = true
    }

    // MARK: - Inline Text Editor

    private func beginInlineTextEdit(at origin: CGPoint, existing: AnnotationItem?) {
        commitInlineTextIfNeeded()

        inlineTextOrigin = origin
        editingExistingTextID = existing?.id

        let fontSize = existing?.fontSize ?? state.fontSize
        let color = existing?.color ?? state.color
        let nsColor = NSColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)

        let tvWidth: CGFloat = max(140, min(320, bounds.width - origin.x - 10))
        let tvHeight: CGFloat = max(fontSize * 1.6, 34)
        let tv = NSTextView(frame: CGRect(x: origin.x, y: origin.y, width: tvWidth, height: tvHeight))
        tv.isRichText = false
        tv.drawsBackground = true
        tv.backgroundColor = NSColor.black.withAlphaComponent(0.28)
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

    public func commitInlineTextIfNeeded() {
        guard let tv = inlineTextView else { return }
        let content = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingExistingTextID
        let origin = inlineTextOrigin

        tv.removeFromSuperview()
        inlineTextView = nil
        editingExistingTextID = nil

        if let existingID {
            if content.isEmpty {
                state.selectedID = existingID
                state.deleteSelected()
            } else if let idx = state.annotations.firstIndex(where: { $0.id == existingID }) {
                var updated = state.annotations[idx]
                updated.text = content
                updated.color = state.color
                updated.fontSize = state.fontSize
                state.replace(id: existingID, with: updated, recordUndo: true)
            }
        } else if !content.isEmpty {
            let item = AnnotationItem(
                tool: .text,
                startPoint: origin,
                endPoint: origin,
                color: state.color,
                text: content,
                fontSize: state.fontSize
            )
            state.add(item)
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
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

    public func textDidEndEditing(_ notification: Notification) {
        commitInlineTextIfNeeded()
    }

    public func textDidChange(_ notification: Notification) {
        guard let tv = inlineTextView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let newW = max(120, used.width + 18)
        let newH = max(tv.font?.pointSize ?? 20 * 1.5, used.height + 10)
        tv.frame.size = NSSize(width: min(newW, bounds.width - tv.frame.origin.x - 4), height: newH)
    }

    // MARK: - Keyboard Shortcuts

    public override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "z" {
            if flags.contains(.shift) {
                state.redo()
            } else {
                state.undo()
            }
            return
        }

        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Forward Delete
            if state.selectedID != nil {
                state.deleteSelected()
                return
            }
        }

        if let ch = event.charactersIgnoringModifiers?.lowercased(), !flags.contains(.command) {
            switch ch {
            case "v": state.tool = .select; return
            case "1", "r": state.tool = .rect; return
            case "2", "o": state.tool = .ellipse; return
            case "3", "a": state.tool = .arrow; return
            case "4", "l": state.tool = .line; return
            case "5", "p": state.tool = .pen; return
            case "6", "h": state.tool = .highlighter; return
            case "7", "m": state.tool = .mosaic; return
            case "8", "t": state.tool = .text; return
            case "9", "n": state.tool = .step; return
            default: break
            }
        }

        super.keyDown(with: event)
    }

    private func clampedPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(bounds.width, p.x)),
            y: max(0, min(bounds.height, p.y))
        )
    }
}

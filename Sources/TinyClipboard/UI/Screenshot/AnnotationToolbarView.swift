import AppKit
import SwiftUI
import TinyClipboardCore

@MainActor
public final class AnnotationSessionState: ObservableObject {
    @Published public var tool: AnnotationTool = .arrow
    @Published public var color: AnnotationColor = .red
    @Published public var lineWidth: AnnotationLineWidth = .medium
    @Published public var isFilled: Bool = false
    @Published public var mosaicStyle: MosaicStyle = .pixelate
    @Published public var fontSize: CGFloat = 20

    @Published public private(set) var annotations: [AnnotationItem] = []
    @Published public var selectedID: UUID?
    @Published public private(set) var canUndo: Bool = false
    @Published public private(set) var canRedo: Bool = false
    @Published public var nextStepNumber: Int = 1

    private var undoStack: [[AnnotationItem]] = []
    private var redoStack: [[AnnotationItem]] = []

    public init(initialTool: AnnotationTool = .rect) {
        self.tool = initialTool
    }

    public func pushSnapshotForUndo() {
        undoStack.append(annotations)
        if undoStack.count > 60 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        syncUndoFlags()
    }

    public func add(_ item: AnnotationItem) {
        pushSnapshotForUndo()
        annotations.append(item)
        if item.tool == .step {
            nextStepNumber = max(nextStepNumber, item.stepNumber + 1)
        }
    }

    public func replace(id: UUID, with updated: AnnotationItem, recordUndo: Bool = false) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo {
            pushSnapshotForUndo()
        }
        annotations[idx] = updated
    }

    public func deleteSelected() {
        guard let selectedID else { return }
        pushSnapshotForUndo()
        annotations.removeAll { $0.id == selectedID }
        self.selectedID = nil
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = previous
        if let sid = selectedID, !annotations.contains(where: { $0.id == sid }) {
            selectedID = nil
        }
        syncUndoFlags()
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        syncUndoFlags()
    }

    public func applyColorToSelectionIfNeeded(_ newColor: AnnotationColor) {
        color = newColor
        guard let selectedID, let idx = annotations.firstIndex(where: { $0.id == selectedID }) else { return }
        var item = annotations[idx]
        if item.tool.supportsStrokeColor {
            pushSnapshotForUndo()
            item.color = newColor
            annotations[idx] = item
        }
    }

    public func applyLineWidthToSelectionIfNeeded(_ newWidth: AnnotationLineWidth) {
        lineWidth = newWidth
        guard let selectedID, let idx = annotations.firstIndex(where: { $0.id == selectedID }) else { return }
        var item = annotations[idx]
        if item.tool.supportsLineWidth {
            pushSnapshotForUndo()
            item.lineWidth = newWidth.rawValue
            annotations[idx] = item
        }
    }

    public func applyFillToSelectionIfNeeded(_ filled: Bool) {
        isFilled = filled
        guard let selectedID, let idx = annotations.firstIndex(where: { $0.id == selectedID }) else { return }
        var item = annotations[idx]
        if item.tool.supportsFillToggle {
            pushSnapshotForUndo()
            item.isFilled = filled
            annotations[idx] = item
        }
    }

    public func applyMosaicStyleToSelectionIfNeeded(_ style: MosaicStyle) {
        mosaicStyle = style
        guard let selectedID, let idx = annotations.firstIndex(where: { $0.id == selectedID }) else { return }
        var item = annotations[idx]
        if item.tool == .mosaic {
            pushSnapshotForUndo()
            item.mosaicStyle = style
            annotations[idx] = item
        }
    }

    private func syncUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }
}

public struct AnnotationToolbarView: View {
    @ObservedObject var state: AnnotationSessionState
    let language: ResolvedLanguage
    let showScrollCaptureButton: Bool
    let onToolSelected: ((AnnotationTool) -> Void)?
    let onStartScrollCapture: (() -> Void)?
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onCopyDone: () -> Void

    public init(
        state: AnnotationSessionState,
        language: ResolvedLanguage,
        showScrollCaptureButton: Bool,
        onToolSelected: ((AnnotationTool) -> Void)? = nil,
        onStartScrollCapture: (() -> Void)? = nil,
        onPin: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onCopyDone: @escaping () -> Void
    ) {
        self.state = state
        self.language = language
        self.showScrollCaptureButton = showScrollCaptureButton
        self.onToolSelected = onToolSelected
        self.onStartScrollCapture = onStartScrollCapture
        self.onPin = onPin
        self.onSave = onSave
        self.onCancel = onCancel
        self.onCopyDone = onCopyDone
    }

    private func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    public var body: some View {
        VStack(spacing: 6) {
            mainBar
            if shouldShowStyleBar {
                styleBar
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: shouldShowStyleBar)
        .animation(.easeOut(duration: 0.12), value: state.tool)
    }

    private var shouldShowStyleBar: Bool {
        state.tool != .select
    }

    private var mainBar: some View {
        HStack(spacing: 3) {
            ForEach(AnnotationTool.allCases) { tool in
                toolButton(tool)
            }

            barDivider

            actionIconButton(
                symbol: "arrow.uturn.backward",
                help: t("shot.tool.undo"),
                disabled: !state.canUndo
            ) {
                state.undo()
            }

            actionIconButton(
                symbol: "arrow.uturn.forward",
                help: t("shot.tool.redo"),
                disabled: !state.canRedo
            ) {
                state.redo()
            }

            barDivider

            if showScrollCaptureButton, let onStartScrollCapture {
                actionIconButton(
                    symbol: "arrow.up.and.down.text.horizontal",
                    help: t("shot.action.scroll_capture")
                ) {
                    onStartScrollCapture()
                }
            }

            actionIconButton(
                symbol: "pin",
                help: t("shot.action.pin")
            ) {
                onPin()
            }

            actionIconButton(
                symbol: "square.and.arrow.down",
                help: t("shot.action.save")
            ) {
                onSave()
            }

            actionIconButton(
                symbol: "xmark",
                help: t("shot.action.cancel"),
                tint: .red.opacity(0.9)
            ) {
                onCancel()
            }

            Button(action: onCopyDone) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                    Text(t("shot.action.done"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor)
                )
            }
            .buttonStyle(.plain)
            .help(t("shot.action.copy_done"))
            .padding(.leading, 2)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(toolbarBackdrop)
        .overlay(toolbarBorder)
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }

    private var styleBar: some View {
        HStack(spacing: 8) {
            if state.tool.supportsLineWidth {
                HStack(spacing: 4) {
                    ForEach(AnnotationLineWidth.allCases) { width in
                        let selected = state.lineWidth == width
                        Button {
                            state.applyLineWidthToSelectionIfNeeded(width)
                        } label: {
                            Circle()
                                .fill(selected ? Color.white : Color.white.opacity(0.55))
                                .frame(width: width.dotSize, height: width.dotSize)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(selected ? Color.white.opacity(0.22) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if state.tool.supportsFillToggle {
                smallDivider
                Button {
                    state.applyFillToSelectionIfNeeded(!state.isFilled)
                } label: {
                    Image(systemName: state.isFilled ? "square.fill" : "square")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(state.isFilled ? Color.accentColor : Color.white.opacity(0.85))
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(state.isFilled ? Color.white.opacity(0.20) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(t("shot.style.fill"))
            }

            if state.tool == .mosaic {
                ForEach(MosaicStyle.allCases) { style in
                    let active = state.mosaicStyle == style
                    Button {
                        state.applyMosaicStyleToSelectionIfNeeded(style)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: style.symbolName)
                                .font(.system(size: 10.5))
                            Text(t(style == .pixelate ? "shot.style.pixelate" : "shot.style.blur"))
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                        }
                        .foregroundStyle(active ? .white : .white.opacity(0.72))
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(active ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.08))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if state.tool == .text {
                HStack(spacing: 4) {
                    Button {
                        state.fontSize = max(12, state.fontSize - 2)
                    } label: {
                        Text("A-")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 22)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)

                    Text("\(Int(state.fontSize))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(minWidth: 22)

                    Button {
                        state.fontSize = min(48, state.fontSize + 2)
                    } label: {
                        Text("A+")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 22)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
            }

            if state.tool.supportsStrokeColor {
                if state.tool.supportsLineWidth || state.tool == .text {
                    smallDivider
                }
                HStack(spacing: 5) {
                    ForEach(Array(AnnotationColor.palette.enumerated()), id: \.offset) { _, swatch in
                        let selected = state.color == swatch
                        Button {
                            state.applyColorToSelectionIfNeeded(swatch)
                        } label: {
                            Circle()
                                .fill(Color(red: swatch.red, green: swatch.green, blue: swatch.blue))
                                .frame(width: 15, height: 15)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            selected ? Color.white : Color.white.opacity(0.28),
                                            lineWidth: selected ? 2.2 : 0.8
                                        )
                                )
                                .shadow(color: selected ? .black.opacity(0.5) : .clear, radius: 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(toolbarBackdrop)
        .overlay(toolbarBorder)
        .shadow(color: .black.opacity(0.26), radius: 8, y: 3)
    }

    private func toolButton(_ tool: AnnotationTool) -> some View {
        let active = state.tool == tool
        return Button {
            state.tool = tool
            if tool != .select {
                state.selectedID = nil
            }
            onToolSelected?(tool)
        } label: {
            Image(systemName: tool.symbolName)
                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.84))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(active ? Color.accentColor : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help("\(t("shot.tool.\(tool.rawValue)")) (\(tool.shortcutHint))")
    }

    private func actionIconButton(
        symbol: String,
        help: String,
        tint: Color = Color.white.opacity(0.88),
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(disabled ? Color.white.opacity(0.28) : tint)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.001))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 3)
    }

    private var smallDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 14)
    }

    private var toolbarBackdrop: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color(red: 0.12, green: 0.13, blue: 0.15).opacity(0.92))
    }

    private var toolbarBorder: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
    }
}

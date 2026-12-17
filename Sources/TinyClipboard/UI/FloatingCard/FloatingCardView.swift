import AppKit
import ImageIO
import SwiftUI
import TinyClipboardCore

@MainActor
final class FloatingCardViewModel: ObservableObject {
    @Published var language: ResolvedLanguage
    @Published var palette: FloatingCardPalette
    @Published var colorIndex: Int
    @Published var isBodyHovered: Bool = false
    @Published var isDragging: Bool = false
    @Published var didJustCopy: Bool = false
    @Published var isPulsing: Bool = false
    @Published var loadedImage: NSImage?
    @Published var imageFailed: Bool = false

    let item: ClipboardItem
    let imageStore: ImageStore

    private var copyResetWorkItem: DispatchWorkItem?

    var activeSwatch: FloatingCardSwatch? {
        palette.swatch(at: colorIndex)
    }

    init(
        item: ClipboardItem,
        imageStore: ImageStore,
        language: ResolvedLanguage,
        palette: FloatingCardPalette,
        colorIndex: Int
    ) {
        self.item = item
        self.imageStore = imageStore
        self.language = language
        self.palette = palette
        self.colorIndex = colorIndex

        if item.type == .image {
            loadOwnImage()
        }
    }

    func flashCopiedFeedback() {
        copyResetWorkItem?.cancel()
        didJustCopy = true
        let work = DispatchWorkItem { [weak self] in
            self?.didJustCopy = false
        }
        copyResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    func pulseHighlight() {
        isPulsing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            self?.isPulsing = false
        }
    }

    /// Decodes a dedicated crisp bitmap (up to 1200px) owned by this floating card so
    /// closing the main Clipo panel (which evicts shared preview caches) never causes flicker.
    private func loadOwnImage() {
        guard let url = imageStore.url(forRelativePath: item.imagePath) else {
            imageFailed = true
            return
        }
        if let cached = AppIconCache.shared.previewImage(for: url) {
            self.loadedImage = cached
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let decoded = Self.decodeImage(at: url, maxPixelSize: 1200)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let decoded {
                    self.loadedImage = decoded
                } else {
                    self.imageFailed = true
                }
            }
        }
    }

    private nonisolated static func decodeImage(at url: URL, maxPixelSize: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return NSImage(contentsOf: url)
    }
}

/// First-click-responsive AppKit button so floating card actions always trigger
/// on the very first click even while another app (Chrome, WeChat, Antigravity) is active.
private struct FirstClickIconButton: NSViewRepresentable {
    let symbolName: String
    let tintColor: NSColor
    let hoverFillColor: NSColor
    let toolTip: String
    let onClick: () -> Void

    func makeNSView(context: Context) -> FirstClickIconButtonNSView {
        let view = FirstClickIconButtonNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: FirstClickIconButtonNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: FirstClickIconButtonNSView) {
        view.symbolName = symbolName
        view.tintColor = tintColor
        view.hoverFillColor = hoverFillColor
        view.toolTip = toolTip
        view.onClick = onClick
    }
}

private final class FirstClickIconButtonNSView: NSView {
    var symbolName: String = "" {
        didSet { if oldValue != symbolName { needsDisplay = true } }
    }
    var tintColor: NSColor = .secondaryLabelColor {
        didSet { if oldValue != tintColor { needsDisplay = true } }
    }
    var hoverFillColor: NSColor = NSColor.labelColor.withAlphaComponent(0.12) {
        didSet { if oldValue != hoverFillColor { needsDisplay = true } }
    }
    var onClick: (() -> Void)?

    private var isHovered = false
    private var isPressed = false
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
        NSCursor.pointingHand.set()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(local)
        isPressed = false
        needsDisplay = true
        if inside {
            onClick?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered || isPressed {
            let color = isPressed ? hoverFillColor.withAlphaComponent(min(0.32, hoverFillColor.alphaComponent * 1.6)) : hoverFillColor
            color.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
        }

        if let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip) {
            let config = NSImage.SymbolConfiguration(pointSize: 10.2, weight: .semibold)
            let styled = base.withSymbolConfiguration(config) ?? base
            let tinted = styled.tinted(with: tintColor)
            let imgSize = tinted.size
            let drawRect = NSRect(
                x: round((bounds.width - imgSize.width) / 2),
                y: round((bounds.height - imgSize.height) / 2),
                width: imgSize.width,
                height: imgSize.height
            )
            tinted.draw(in: drawRect)
        }
    }
}

private extension NSImage {
    func tinted(with color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }
}

// MARK: - Floating Card SwiftUI View

struct FloatingCardView: View {
    @ObservedObject var viewModel: FloatingCardViewModel
    let onCopy: () -> Void
    let onDoubleClick: () -> Void
    let onDropFallback: (NSPoint) -> Void
    let onCycleColor: () -> Void
    let onCycleSize: () -> Void
    let onResizePreset: (FloatingCardSizePreset) -> Void
    let onUniformAllToThisSize: () -> Void
    let onArrangeAll: () -> Void
    let onMinimizeAllToOrb: () -> Void
    let onClose: () -> Void
    let onCloseAll: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var item: ClipboardItem { viewModel.item }
    private var lang: ResolvedLanguage { viewModel.language }
    private var swatch: FloatingCardSwatch? { viewModel.activeSwatch }

    private var headerBackground: Color {
        if let swatch {
            let rgb = swatch.backgroundRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.04)
    }

    private var headerForegroundSwiftUI: Color {
        if let swatch {
            let rgb = swatch.foregroundRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return Color.primary.opacity(0.88)
    }

    private var headerForegroundNS: NSColor {
        if let swatch {
            let rgb = swatch.foregroundRGB
            return NSColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.92)
        }
        return .secondaryLabelColor
    }

    private var headerButtonHoverNS: NSColor {
        if let swatch {
            let rgb = swatch.foregroundRGB
            return NSColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 0.16)
        }
        return NSColor.labelColor.withAlphaComponent(0.10)
    }

    private var footerBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035)
    }

    private var bodyBackground: Color {
        colorScheme == .dark ? Color.black.opacity(0.10) : Color.white.opacity(0.72)
    }

    private var borderStrokeColor: Color {
        if viewModel.isPulsing || viewModel.isDragging {
            return Color.accentColor.opacity(0.88)
        }
        if viewModel.isBodyHovered {
            if let swatch {
                let rgb = swatch.borderRGB
                return Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(0.85)
            }
            return Color.accentColor.opacity(0.55)
        }
        if let swatch {
            let rgb = swatch.borderRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b).opacity(colorScheme == .dark ? 0.55 : 0.48)
        }
        return colorScheme == .dark ? Color.white.opacity(0.20) : Color.black.opacity(0.14)
    }

    var body: some View {
        ZStack {
            VisualEffectBackground(
                material: colorScheme == .dark ? .hudWindow : .popover,
                blendingMode: .behindWindow
            )

            VStack(spacing: 0) {
                titleBar
                Divider().opacity(swatch != nil ? 0.16 : (colorScheme == .dark ? 0.35 : 0.20))
                draggableBody
                Divider().opacity(colorScheme == .dark ? 0.25 : 0.14)
                bottomHintBar
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderStrokeColor, lineWidth: viewModel.isPulsing || viewModel.isDragging ? 2 : 1.1)
        )
        .opacity(viewModel.isDragging ? 0.72 : 1.0)
        .animation(.easeOut(duration: 0.14), value: viewModel.isDragging)
        .animation(.easeOut(duration: 0.14), value: viewModel.isBodyHovered)
        .animation(.easeOut(duration: 0.18), value: viewModel.isPulsing)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Top Move Handle Bar (Themed Color)

    private var titleBar: some View {
        HStack(spacing: 2) {
            ZStack(alignment: .leading) {
                WindowDragHeaderView()
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(headerForegroundSwiftUI.opacity(0.65))
                    Image(systemName: item.type.symbolName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(headerForegroundSwiftUI.opacity(0.90))
                    Text(headerTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(headerForegroundSwiftUI)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                }
                .padding(.leading, 9)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help(L10n.string("float.drag_to_move", language: lang))

            HStack(spacing: 1) {
                if swatch != nil {
                    FirstClickIconButton(
                        symbolName: "paintpalette",
                        tintColor: headerForegroundNS,
                        hoverFillColor: headerButtonHoverNS,
                        toolTip: L10n.string("float.cycle_color", language: lang),
                        onClick: onCycleColor
                    )
                    .frame(width: 21, height: 22)
                }

                FirstClickIconButton(
                    symbolName: "arrow.up.left.and.arrow.down.right",
                    tintColor: headerForegroundNS,
                    hoverFillColor: headerButtonHoverNS,
                    toolTip: L10n.string("float.cycle_size", language: lang),
                    onClick: onCycleSize
                )
                .frame(width: 21, height: 22)

                FirstClickIconButton(
                    symbolName: "rectangle.3.group",
                    tintColor: headerForegroundNS,
                    hoverFillColor: headerButtonHoverNS,
                    toolTip: L10n.string("float.menu.uniform_all", language: lang),
                    onClick: onUniformAllToThisSize
                )
                .frame(width: 20, height: 22)

                FirstClickIconButton(
                    symbolName: "minus",
                    tintColor: headerForegroundNS,
                    hoverFillColor: headerButtonHoverNS,
                    toolTip: L10n.string("float.minimize_orb", language: lang),
                    onClick: onMinimizeAllToOrb
                )
                .frame(width: 20, height: 22)

                FirstClickIconButton(
                    symbolName: viewModel.didJustCopy ? "checkmark" : "doc.on.doc",
                    tintColor: viewModel.didJustCopy ? .systemGreen : headerForegroundNS,
                    hoverFillColor: headerButtonHoverNS,
                    toolTip: L10n.string("preview.copy_only", language: lang),
                    onClick: {
                        onCopy()
                        viewModel.flashCopiedFeedback()
                    }
                )
                .frame(width: 20, height: 22)

                FirstClickIconButton(
                    symbolName: "xmark",
                    tintColor: headerForegroundNS,
                    hoverFillColor: headerButtonHoverNS,
                    toolTip: L10n.string("float.close", language: lang),
                    onClick: onClose
                )
                .frame(width: 20, height: 22)
            }
            .padding(.trailing, 5)
        }
        .frame(height: 30)
        .background(
            ZStack {
                headerBackground
                if swatch != nil {
                    LinearGradient(
                        colors: [Color.white.opacity(0.12), Color.clear, Color.black.opacity(0.08)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        )
    }

    private var headerTitle: String {
        if item.type == .image, let w = item.imageWidth, let h = item.imageHeight {
            return "\(w) × \(h)"
        }
        if let app = item.sourceApp, !app.isEmpty {
            return app
        }
        return item.type.displayName(in: lang)
    }

    // MARK: - Draggable Content Body

    private var draggableBody: some View {
        ZStack {
            contentBody
                .allowsHitTesting(false)

            DraggablePayloadOverlay(
                item: item,
                imageStore: viewModel.imageStore,
                previewImage: viewModel.loadedImage,
                onHoverChanged: { hovered in
                    viewModel.isBodyHovered = hovered
                },
                onDraggingChanged: { dragging in
                    viewModel.isDragging = dragging
                },
                onDoubleClick: {
                    onDoubleClick()
                    viewModel.flashCopiedFeedback()
                },
                onDropFallback: onDropFallback,
                onCopy: {
                    onCopy()
                    viewModel.flashCopiedFeedback()
                },
                onCycleColor: onCycleColor,
                onResizePreset: onResizePreset,
                onUniformAllToThisSize: onUniformAllToThisSize,
                onArrangeAll: onArrangeAll,
                onMinimizeAllToOrb: onMinimizeAllToOrb,
                onClose: onClose,
                onCloseAll: onCloseAll,
                language: lang
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bodyBackground)
    }

    @ViewBuilder
    private var contentBody: some View {
        switch item.type {
        case .text:
            textCardBody
        case .link:
            linkCardBody
        case .image:
            imageCardBody
        case .file:
            fileCardBody
        }
    }

    private var textCardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rgba = item.hexColorComponents {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha))
                        .frame(width: 34, height: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text((item.textContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
                            .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                        Text("rgb(\(Int(round(rgba.red * 255))), \(Int(round(rgba.green * 255))), \(Int(round(rgba.blue * 255))))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            } else {
                Text(item.textContent ?? "")
                    .font(.system(size: 12.5, design: looksLikeCode(item.textContent) ? .monospaced : .default))
                    .foregroundStyle(.primary)
                    .lineSpacing(2.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var linkCardBody: some View {
        let raw = item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: "globe")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Text(item.urlHost ?? L10n.string("preview.link_title", language: lang))
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
            Text(raw)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary.opacity(0.9))
                .underline(true, color: Color.accentColor.opacity(0.55))
                .lineLimit(6)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(7)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var imageCardBody: some View {
        ZStack {
            CheckerboardBackdrop()
            if let img = viewModel.loadedImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
                    .shadow(color: Color.black.opacity(0.12), radius: 4, y: 1)
            } else if viewModel.imageFailed {
                VStack(spacing: 5) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    Text(L10n.string("preview.image_missing", language: lang))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileCardBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(item.fileURLs.prefix(4)), id: \.self) { path in
                let url = URL(fileURLWithPath: path)
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable()
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(url.lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
            if item.fileURLs.count > 4 {
                Text("+\(item.fileURLs.count - 4)")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Bottom Micro Drag Hint Strip + Free Resize Corner Handle

    private var bottomHintBar: some View {
        HStack(spacing: 5) {
            if viewModel.didJustCopy {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                Text(L10n.string("float.copied", language: lang))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.green)
            } else {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 9.5))
                    .foregroundStyle(viewModel.isBodyHovered ? Color.accentColor : Color.secondary)
                Text(L10n.string("float.drag_hint", language: lang))
                    .font(.system(size: 10))
                    .foregroundStyle(viewModel.isBodyHovered ? Color.primary.opacity(0.85) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            CardResizeHandleView(toolTip: L10n.string("float.resize_hint", language: lang))
                .frame(width: 18, height: 18)
        }
        .padding(.leading, 10)
        .padding(.trailing, 3)
        .frame(height: 22)
        .background(footerBackground)
    }

    private func looksLikeCode(_ text: String?) -> Bool {
        guard let text else { return false }
        let signals = ["{", "}", "func ", "const ", "import ", "SELECT ", "def ", "=>", "```"]
        return signals.contains { text.contains($0) }
    }
}

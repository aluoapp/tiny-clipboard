import AppKit
import SwiftUI
import TinyClipboardCore

/// Always-on-top, non-activating circular floating orb panel that holds minimized floating cards.
public final class FloatingOrbPanel: NSPanel {
    public static let orbSize = NSSize(width: 58, height: 58)

    public init(origin: NSPoint) {
        super.init(
            contentRect: NSRect(origin: origin, size: Self.orbSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false // SwiftUI draws a crisp circular shadow without square window artifacts
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingOrbViewModel: ObservableObject {
    @Published var count: Int = 0
    @Published var language: ResolvedLanguage
    @Published var palette: FloatingCardPalette
    @Published var isHovered: Bool = false
    @Published var isPressed: Bool = false

    init(count: Int, language: ResolvedLanguage, palette: FloatingCardPalette) {
        self.count = count
        self.language = language
        self.palette = palette
    }
}

/// First-click responsive drag-or-click overlay for the floating orb.
/// Distinguishes cleanly between dragging the orb (>= 4pt) and clicking it to restore all cards.
private struct OrbInteractionOverlay: NSViewRepresentable {
    let language: ResolvedLanguage
    let count: Int
    let onHoverChanged: (Bool) -> Void
    let onPressedChanged: (Bool) -> Void
    let onClick: () -> Void
    let onRestoreAndStack: () -> Void
    let onCloseAll: () -> Void
    let onPositionChanged: (NSPoint) -> Void

    func makeNSView(context: Context) -> OrbInteractionNSView {
        let view = OrbInteractionNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: OrbInteractionNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: OrbInteractionNSView) {
        view.language = language
        view.count = count
        view.toolTip = L10n.format("float.orb.tooltip", language: language, count)
        view.onHoverChanged = onHoverChanged
        view.onPressedChanged = onPressedChanged
        view.onClick = onClick
        view.onRestoreAndStack = onRestoreAndStack
        view.onCloseAll = onCloseAll
        view.onPositionChanged = onPositionChanged
    }
}

private final class OrbInteractionNSView: NSView {
    var language: ResolvedLanguage = .en
    var count: Int = 0
    var onHoverChanged: ((Bool) -> Void)?
    var onPressedChanged: ((Bool) -> Void)?
    var onClick: (() -> Void)?
    var onRestoreAndStack: (() -> Void)?
    var onCloseAll: (() -> Void)?
    var onPositionChanged: ((NSPoint) -> Void)?

    private var startMouseScreen: NSPoint = .zero
    private var startWindowOrigin: NSPoint = .zero
    private var didDrag = false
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
        onHoverChanged?(true)
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        onPressedChanged?(false)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startMouseScreen = NSEvent.mouseLocation
        startWindowOrigin = window.frame.origin
        didDrag = false
        onPressedChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startMouseScreen.x
        let dy = current.y - startMouseScreen.y
        if !didDrag && hypot(dx, dy) < 4.0 {
            return
        }
        if !didDrag {
            didDrag = true
            NSCursor.closedHand.set()
        }

        var nextOrigin = NSPoint(x: round(startWindowOrigin.x + dx), y: round(startWindowOrigin.y + dy))
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(current, $0.frame, false) }) ?? window.screen {
            let visible = screen.visibleFrame
            let size = window.frame.size
            nextOrigin.x = max(visible.minX + 4, min(nextOrigin.x, visible.maxX - size.width - 4))
            nextOrigin.y = max(visible.minY + 4, min(nextOrigin.y, visible.maxY - size.height - 4))
        }
        window.setFrameOrigin(nextOrigin)
        onPositionChanged?(nextOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDrag = didDrag
        didDrag = false
        onPressedChanged?(false)
        NSCursor.pointingHand.set()
        if !wasDrag {
            onClick?()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let restore = NSMenuItem(
            title: L10n.format("float.orb.restore_all", language: language, count),
            action: #selector(handleRestore),
            keyEquivalent: ""
        )
        restore.target = self
        menu.addItem(restore)

        let stack = NSMenuItem(
            title: L10n.string("float.orb.restore_stack", language: language),
            action: #selector(handleRestoreStack),
            keyEquivalent: ""
        )
        stack.target = self
        menu.addItem(stack)

        menu.addItem(.separator())

        let closeAll = NSMenuItem(
            title: L10n.format("menu.close_floats", language: language, count),
            action: #selector(handleCloseAll),
            keyEquivalent: ""
        )
        closeAll.target = self
        menu.addItem(closeAll)
        return menu
    }

    @objc private func handleRestore() { onClick?() }
    @objc private func handleRestoreStack() { onRestoreAndStack?() }
    @objc private func handleCloseAll() { onCloseAll?() }
}

struct FloatingOrbView: View {
    @ObservedObject var viewModel: FloatingOrbViewModel
    let onClick: () -> Void
    let onRestoreAndStack: () -> Void
    let onCloseAll: () -> Void
    let onPositionChanged: (NSPoint) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var ringColors: [Color] {
        let swatches = viewModel.palette.swatches
        guard !swatches.isEmpty else {
            return [Color.accentColor.opacity(0.85), Color.primary.opacity(0.35), Color.accentColor.opacity(0.85)]
        }
        let picked = swatches.prefix(4).map { swatch -> Color in
            let rgb = swatch.backgroundRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return picked + [picked[0]]
    }

    private var badgeFillColor: Color {
        if let first = viewModel.palette.swatches.first {
            let rgb = first.backgroundRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return Color.accentColor
    }

    private var badgeTextColor: Color {
        if let first = viewModel.palette.swatches.first {
            let rgb = first.foregroundRGB
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
        return .white
    }

    var body: some View {
        ZStack {
            // Circular frosted glass orb with palette gradient ring
            ZStack {
                Circle()
                    .fill(
                        colorScheme == .dark
                            ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(0.92)
                            : Color.white.opacity(0.94)
                    )
                    .frame(width: 44, height: 44)
                    .shadow(color: Color.black.opacity(viewModel.isHovered ? 0.34 : 0.24), radius: viewModel.isHovered ? 7 : 5, y: 2)

                Circle()
                    .strokeBorder(
                        AngularGradient(colors: ringColors, center: .center),
                        lineWidth: viewModel.isHovered ? 2.8 : 2.2
                    )
                    .frame(width: 44, height: 44)

                if let mark = AppIconCache.shared.templateMark {
                    Image(nsImage: mark)
                        .renderingMode(.template)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 18)
                        .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.82))
                } else {
                    Image(systemName: "pip.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                // Floating card count badge in top-right corner of the orb
                Text("\(viewModel.count)")
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(badgeTextColor)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(badgeFillColor))
                    .overlay(
                        Capsule()
                            .strokeBorder(colorScheme == .dark ? Color.black.opacity(0.55) : Color.white, lineWidth: 1.5)
                    )
                    .offset(x: 15, y: -15)
            }
            .scaleEffect(viewModel.isPressed ? 0.92 : (viewModel.isHovered ? 1.06 : 1.0))
            .animation(.easeOut(duration: 0.14), value: viewModel.isHovered)
            .animation(.easeOut(duration: 0.10), value: viewModel.isPressed)
            .allowsHitTesting(false)

            OrbInteractionOverlay(
                language: viewModel.language,
                count: viewModel.count,
                onHoverChanged: { viewModel.isHovered = $0 },
                onPressedChanged: { viewModel.isPressed = $0 },
                onClick: onClick,
                onRestoreAndStack: onRestoreAndStack,
                onCloseAll: onCloseAll,
                onPositionChanged: onPositionChanged
            )
            .frame(width: 58, height: 58)
        }
        .frame(width: 58, height: 58)
    }
}

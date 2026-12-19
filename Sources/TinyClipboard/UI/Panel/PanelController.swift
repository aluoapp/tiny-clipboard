import AppKit
import SwiftUI

@MainActor
public final class PanelController: NSObject, NSWindowDelegate {
    public static let panelSize = NSSize(width: 780, height: 620)

    private let panel: FloatingPanel
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    public private(set) var previousApp: NSRunningApplication?
    public var onShow: (() -> Void)?
    public var onHide: (() -> Void)?
    public var onKeyDown: ((NSEvent) -> Bool)?

    public var isVisible: Bool {
        panel.isVisible
    }

    public var currentFrame: NSRect? {
        panel.isVisible ? panel.frame : nil
    }

    public init<Content: View>(rootView: Content) {
        let initialRect = NSRect(origin: .zero, size: Self.panelSize)
        self.panel = FloatingPanel(contentRect: initialRect)
        super.init()

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = 14
        hostingView.layer?.masksToBounds = true
        panel.contentView = hostingView
        panel.delegate = self
    }

    deinit {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
    }

    public func toggle() {
        if panel.isVisible {
            hide(restorePreviousApp: true)
        } else {
            show()
        }
    }

    public func show() {
        let currentFront = NSWorkspace.shared.frontmostApplication
        if currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = currentFront
        }

        positionOnActiveScreen()
        onShow?()

        panel.alphaValue = 0
        // Non-activating panel: becomes key for search/keyboard input WITHOUT stealing
        // active application focus from the user's current text field (just like Raycast).
        panel.orderFrontRegardless()
        panel.makeKey()

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.055
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installMonitors()
    }

    public func hide(restorePreviousApp: Bool = false) {
        guard panel.isVisible else { return }
        removeMonitors()
        panel.orderOut(nil)
        AppIconCache.shared.evictPreviewCache()
        onHide?()

        // Only reactivate previousApp if TinyClipboard somehow became the active app
        if restorePreviousApp,
           NSApp.isActive,
           let previousApp,
           !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible {
            hide(restorePreviousApp: false)
        }
    }

    private func positionOnActiveScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen = activeScreen else {
            panel.center()
            return
        }

        let visible = screen.visibleFrame
        let width = min(Self.panelSize.width, max(620, visible.width - 40))
        let height = min(Self.panelSize.height, max(440, visible.height - 72))
        let size = NSSize(width: round(width), height: round(height))
        let x = visible.minX + (visible.width - size.width) / 2
        // Slightly above geometric center, matching Spotlight / Raycast ergonomics
        let y = visible.minY + (visible.height - size.height) * 0.58
        panel.setFrame(NSRect(x: round(x), y: round(y), width: size.width, height: size.height), display: true)
    }

    private func installMonitors() {
        removeMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                if !self.panel.frame.contains(mouseLoc) {
                    self.hide(restorePreviousApp: false)
                }
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, event.window === self.panel else {
                return event
            }
            if let handled = self.onKeyDown?(event), handled {
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }
}

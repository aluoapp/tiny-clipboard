import AppKit
import SwiftUI

public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    ) {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// AppKit-backed search field that cleanly accepts focus whenever the floating panel opens
/// and dynamically updates its placeholder when switching languages.
public struct FocusableSearchField: NSViewRepresentable {
    @Binding public var text: String
    public var placeholder: String
    public var focusTrigger: Int

    public init(text: Binding<String>, placeholder: String, focusTrigger: Int) {
        self._text = text
        self.placeholder = placeholder
        self.focusTrigger = focusTrigger
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    public func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        return field
    }

    public func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectedRange = NSRange(location: nsView.stringValue.count, length: 0)
                }
            }
        }
    }

    public final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding var text: String
        var lastFocusTrigger: Int = -1

        init(text: Binding<String>) {
            self._text = text
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if text != field.stringValue {
                text = field.stringValue
            }
        }
    }
}

/// Zero-allocation thumbnail view backed by shared AppIconCache (eliminates per-row ObservableObject churn).
struct AsyncThumbnailImage: View {
    let url: URL?
    @ObservedObject private var cache = AppIconCache.shared

    var body: some View {
        let _ = cache.imageRevision
        if let img = cache.thumbnail(for: url) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color.primary.opacity(0.06)
                Image(systemName: "photo")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Zero-allocation preview image view backed by shared AppIconCache.
struct AsyncPreviewImage: View {
    let url: URL?
    let missingText: String
    let maxSize: CGSize
    @ObservedObject private var cache = AppIconCache.shared

    var body: some View {
        let _ = cache.imageRevision
        if let img = cache.previewImage(for: url) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: maxSize.width, maxHeight: maxSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: Color.black.opacity(0.14), radius: 8, y: 3)
        } else if let url, !cache.isPreviewFailed(for: url), FileManager.default.fileExists(atPath: url.path) {
            ProgressView()
                .controlSize(.small)
        } else {
            VStack(spacing: 6) {
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                Text(missingText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Single-draw-call GPU checkerboard pattern for transparent PNG previews (120Hz smooth resizing).
struct CheckerboardBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint = colorScheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.03)
        Canvas { context, size in
            let tile: CGFloat = 10
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            var combined = Path()
            for r in 0..<rows {
                let y = CGFloat(r) * tile
                var c = r & 1
                while c < cols {
                    combined.addRect(CGRect(x: CGFloat(c) * tile, y: y, width: tile, height: tile))
                    c += 2
                }
            }
            context.fill(combined, with: .color(tint))
        }
    }
}

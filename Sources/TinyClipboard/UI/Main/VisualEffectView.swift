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

/// Non-blocking image loader using NSCache + background decoding (avoids main-thread stalls).
@MainActor
final class AsyncImageLoader: ObservableObject {
    @Published var image: NSImage?
    private var loadedURL: URL?

    func load(url: URL?, isThumbnail: Bool) {
        guard let url else {
            loadedURL = nil
            image = nil
            return
        }
        if loadedURL == url, image != nil { return }
        loadedURL = url

        if isThumbnail {
            if let hit = AppIconCache.shared.cachedThumbnail(at: url) {
                self.image = hit
                return
            }
            self.image = nil
            AppIconCache.shared.loadThumbnailAsync(at: url) { [weak self] decoded in
                guard let self, self.loadedURL == url else { return }
                self.image = decoded
            }
        } else {
            if let hit = AppIconCache.shared.cachedPreviewImage(at: url) {
                self.image = hit
                return
            }
            self.image = nil
            AppIconCache.shared.loadPreviewImageAsync(at: url) { [weak self] decoded in
                guard let self, self.loadedURL == url else { return }
                self.image = decoded
            }
        }
    }
}

struct AsyncThumbnailImage: View {
    let url: URL?
    @ObservedObject private var loader: AsyncImageLoader

    init(url: URL?) {
        self.url = url
        let l = AsyncImageLoader()
        if let url, let cached = AppIconCache.shared.cachedThumbnail(at: url) {
            l.image = cached
        }
        self._loader = ObservedObject(wrappedValue: l)
    }

    var body: some View {
        Group {
            if let img = loader.image {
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
        .onAppear {
            loader.load(url: url, isThumbnail: true)
        }
    }
}

struct AsyncPreviewImage: View {
    let url: URL?
    let missingText: String
    let maxSize: CGSize
    @ObservedObject private var loader: AsyncImageLoader

    init(url: URL?, missingText: String, maxSize: CGSize) {
        self.url = url
        self.missingText = missingText
        self.maxSize = maxSize
        let l = AsyncImageLoader()
        if let url, let cached = AppIconCache.shared.cachedPreviewImage(at: url) {
            l.image = cached
        }
        self._loader = ObservedObject(wrappedValue: l)
    }

    var body: some View {
        Group {
            if let img = loader.image {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: maxSize.width, maxHeight: maxSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
            } else if let url, FileManager.default.fileExists(atPath: url.path) {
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
        .onAppear {
            loader.load(url: url, isThumbnail: false)
        }
    }
}

/// Subtle checkerboard pattern for transparent PNG previews.
struct CheckerboardBackdrop: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0..<rows {
                for c in 0..<cols where (r + c).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)
                    context.fill(Path(rect), with: .color(Color.primary.opacity(0.035)))
                }
            }
        }
    }
}

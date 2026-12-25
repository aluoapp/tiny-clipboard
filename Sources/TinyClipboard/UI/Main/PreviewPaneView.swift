import AppKit
import SwiftUI
import TinyClipboardCore

struct PreviewPaneView: View {
    @ObservedObject var store: ClipboardStore
    @Environment(\.colorScheme) private var colorScheme

    private var previewSurfaceColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.03) : Color.white.opacity(0.72)
    }

    private var metaFooterColor: Color {
        colorScheme == .dark ? Color.black.opacity(0.16) : Color.black.opacity(0.025)
    }

    var body: some View {
        Group {
            if let item = store.selectedItem {
                VStack(spacing: 0) {
                    previewHeader(for: item)
                    Divider().opacity(colorScheme == .dark ? 0.35 : 0.25)
                    previewContent(for: item)
                    Divider().opacity(colorScheme == .dark ? 0.35 : 0.25)
                    metadataFooter(for: item)
                }
            } else {
                VStack(spacing: 10) {
                    if let mascot = AppIconCache.shared.mascotLogo {
                        Image(nsImage: mascot)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 54, height: 54)
                            .opacity(0.85)
                    } else {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.tertiary)
                    }
                    Text(store.t("preview.empty"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(previewSurfaceColor)
    }

    private func previewHeader(for item: ClipboardItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: item.type.symbolName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(item.type.displayName(in: store.language))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            if item.isPinned {
                Label(store.t("preview.pinned_badge"), systemImage: "pin.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
            }

            Spacer()

            if item.type == .link,
               let raw = item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: raw) {
                headerIconButton(systemName: "safari", help: store.t("preview.open_browser")) {
                    NSWorkspace.shared.open(url)
                    store.onHidePanel?(false)
                }
            }

            if item.type == .image,
               let url = store.imageStore.url(forRelativePath: item.imagePath),
               FileManager.default.fileExists(atPath: url.path) {
                headerIconButton(systemName: "pencil.and.outline", help: store.t("actions.annotate_image")) {
                    store.annotateImage(item)
                }
                headerIconButton(systemName: "square.and.arrow.down", help: store.t("actions.save_image")) {
                    store.saveImageAs(item)
                }
                headerIconButton(systemName: "arrow.up.forward.square", help: store.t("preview.open_preview")) {
                    store.openSelectedExternal(item)
                }
            }

            if item.type == .file, let first = item.fileURLs.first {
                headerIconButton(systemName: "doc.plaintext", help: store.t("preview.copy_path")) {
                    store.copyAuxiliaryText(item.fileURLs.joined(separator: "\n"))
                }
                headerIconButton(systemName: "folder", help: store.t("preview.reveal_finder")) {
                    let urls = item.fileURLs.map { URL(fileURLWithPath: $0) }
                    NSWorkspace.shared.activateFileViewerSelecting(urls)
                    store.onHidePanel?(false)
                }
                .disabled(!FileManager.default.fileExists(atPath: first))
            }

            headerIconButton(
                systemName: "pip.enter",
                help: store.t("actions.float_desktop")
            ) {
                store.floatItem(item)
            }

            headerIconButton(
                systemName: item.isPinned ? "pin.slash" : "pin",
                help: item.isPinned ? store.t("preview.unpin") : store.t("preview.pin")
            ) {
                store.togglePin(item)
            }

            headerIconButton(systemName: "doc.on.doc", help: store.t("preview.copy_only")) {
                store.paste(item: item, forceCopyOnly: true)
            }

            headerIconButton(systemName: "trash", help: store.t("preview.delete")) {
                store.deleteItem(item)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func headerIconButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder
    private func previewContent(for item: ClipboardItem) -> some View {
        switch item.type {
        case .text:
            textPreview(for: item)
        case .link:
            linkPreview(for: item)
        case .image:
            imagePreview(for: item)
        case .file:
            filePreview(for: item)
        }
    }

    private func textPreview(for item: ClipboardItem) -> some View {
        let isCode = looksLikeCode(item.textContent)
        return ScrollView([.vertical], showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                if let hex = item.hexColorComponents {
                    colorSwatchCard(rawHex: item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", rgba: hex)
                }

                Text(item.textContent ?? "")
                    .font(.system(size: isCode ? 12.5 : 13, design: isCode ? .monospaced : .default))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineSpacing(3)
                    .padding(isCode ? 10 : 0)
                    .background(
                        Group {
                            if isCode {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.045))
                            }
                        }
                    )
            }
            .padding(14)
        }
        .id(item.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func colorSwatchCard(rawHex: String, rgba: (red: Double, green: Double, blue: Double, alpha: Double)) -> some View {
        let r = Int(round(rgba.red * 255))
        let g = Int(round(rgba.green * 255))
        let b = Int(round(rgba.blue * 255))
        let rgbString = "rgb(\(r), \(g), \(b))"
        let hsl = rgbToHSL(r: rgba.red, g: rgba.green, b: rgba.blue)
        let hslString = "hsl(\(hsl.h), \(hsl.s)%, \(hsl.l)%)"

        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha))
                .frame(width: 52, height: 52)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(rawHex.uppercased())
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                HStack(spacing: 8) {
                    colorCopyChip(rgbString)
                    colorCopyChip(hslString)
                }
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func colorCopyChip(_ value: String) -> some View {
        Button {
            store.copyAuxiliaryText(value)
        } label: {
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                )
        }
        .buttonStyle(.plain)
        .help(store.t("preview.color.copy_rgb"))
    }

    private func linkPreview(for item: ClipboardItem) -> some View {
        let raw = item.textContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.15))
                            .frame(width: 36, height: 36)
                        Image(systemName: "globe")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.urlHost ?? store.t("preview.link_title"))
                            .font(.system(size: 14, weight: .semibold))
                        Text(store.t("preview.link_hint"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Text(raw)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.primary)
                    .underline(true, color: Color.accentColor.opacity(0.65))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
            }
            .padding(14)
        }
        .id(item.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func imagePreview(for item: ClipboardItem) -> some View {
        GeometryReader { geo in
            ZStack {
                CheckerboardBackdrop()
                AsyncPreviewImage(
                    url: store.imageStore.url(forRelativePath: item.imagePath),
                    missingText: store.t("preview.image_missing"),
                    maxSize: CGSize(width: max(40, geo.size.width - 28), height: max(40, geo.size.height - 28))
                )
                .id(item.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func filePreview(for item: ClipboardItem) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(item.fileURLs, id: \.self) { path in
                    let exists = FileManager.default.fileExists(atPath: path)
                    let url = URL(fileURLWithPath: path)
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                            .resizable()
                            .frame(width: 28, height: 28)
                            .opacity(exists ? 1.0 : 0.45)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(url.lastPathComponent)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                if !exists {
                                    Text(store.t("preview.file_missing"))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.red)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.red.opacity(0.12)))
                                }
                            }
                            Text(path)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        Spacer()
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                }
            }
            .padding(14)
        }
        .id(item.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func metadataFooter(for item: ClipboardItem) -> some View {
        let lang = store.language
        return VStack(spacing: 5) {
            metaRow(store.t("preview.meta.source"), value: item.sourceApp ?? store.t("preview.meta.unknown"))
            metaRow(store.t("preview.meta.time"), value: Self.fullDateFormatter.string(from: item.lastUsedAt))
            if item.type == .image, let w = item.imageWidth, let h = item.imageHeight {
                metaRow(store.t("preview.meta.dimensions"), value: "\(w) × \(h) px  (\(item.formattedSize(in: lang)))")
            } else if item.type == .text {
                let chars = L10n.format("item.chars", language: lang, item.characterCount)
                let lines = L10n.format("item.lines", language: lang, item.lineCount)
                metaRow(store.t("preview.meta.stats"), value: "\(chars) · \(lines)")
            } else if item.type == .file {
                let countStr = L10n.format("item.items_count", language: lang, item.fileURLs.count)
                metaRow(store.t("preview.meta.files"), value: "\(countStr)  (\(item.formattedSize(in: lang)))")
            } else {
                metaRow(store.t("preview.meta.size"), value: item.formattedSize(in: lang))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(metaFooterColor)
    }

    private func metaRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
        }
    }

    private func looksLikeCode(_ text: String?) -> Bool {
        guard let text else { return false }
        let signals = ["{", "}", "func ", "const ", "import ", "SELECT ", "def ", "=>", "://", "```"]
        return signals.contains { text.contains($0) }
    }

    private func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Int, s: Int, l: Int) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        var h = 0.0
        var s = 0.0
        if delta > 0.0001 {
            s = delta / (1.0 - abs(2.0 * l - 1.0))
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        return (Int(round(h)), Int(round(s * 100)), Int(round(l * 100)))
    }

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}

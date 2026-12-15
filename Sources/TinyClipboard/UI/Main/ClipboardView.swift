import SwiftUI
import TinyClipboardCore

public struct ClipboardView: View {
    @ObservedObject var store: ClipboardStore

    public init(store: ClipboardStore) {
        self.store = store
    }

    public var body: some View {
        ZStack {
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)

            VStack(spacing: 0) {
                searchHeader
                Divider().opacity(0.45)
                filterBar
                Divider().opacity(0.35)

                HStack(spacing: 0) {
                    HistoryListView(store: store)
                        .frame(width: 300)
                    Divider().opacity(0.45)
                    PreviewPaneView(store: store)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)

                Divider().opacity(0.45)
                footerBar
            }

            if let toast = store.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.black.opacity(0.78))
                        )
                        .shadow(radius: 6)
                        .padding(.bottom, 42)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .animation(.easeOut(duration: 0.14), value: store.toastMessage)
            }
        }
        .frame(width: PanelController.panelSize.width, height: PanelController.panelSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            if let mark = AppIconCache.shared.templateMark {
                Image(nsImage: mark)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 20)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            FocusableSearchField(
                text: $store.searchText,
                placeholder: store.t("search.placeholder"),
                focusTrigger: store.focusSearchTrigger
            )
            .frame(height: 24)

            if !store.searchText.isEmpty {
                Button {
                    store.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if store.settings.isMonitoringPaused {
                Label(store.t("status.paused"), systemImage: "pause.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.orange.opacity(0.15)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(ClipboardFilter.allCases) { filter in
                let active = store.selectedFilter == filter
                Button {
                    store.selectedFilter = filter
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: filter.symbolName)
                            .font(.system(size: 10.5))
                        Text(filter.title(in: store.language))
                            .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    }
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text(L10n.format("list.count", language: store.language, store.items.count))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var footerBar: some View {
        HStack(spacing: 11) {
            shortcutHint(key: "↵", label: store.settings.effectivePasteMode.shortActionLabel(in: store.language))
            shortcutHint(key: "⇧↵", label: store.t("footer.plain_text"))
            shortcutHint(key: "⌘C", label: store.t("footer.copy"))
            shortcutHint(key: "⌘P", label: store.t("footer.pin"))
            shortcutHint(key: "⌘⌫", label: store.t("footer.delete"))
            shortcutHint(key: "Tab", label: store.t("footer.tab"))

            Spacer()

            if !BuildChannel.isAppStore &&
                store.settings.effectivePasteMode == .pasteDirectly &&
                !store.accessibilityTrusted {
                Button {
                    store.pasteService.requestAccessibilityPermission()
                    store.pasteService.openAccessibilitySettings()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                        Text(store.t("footer.grant_ax"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help(store.t("footer.grant_ax_help"))
            }

            Button {
                store.onHidePanel?(false)
                store.onOpenSettings?()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11))
                    Text("⌘,")
                        .font(.system(size: 10.5, design: .rounded))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(store.t("footer.settings"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }

    private func shortcutHint(key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

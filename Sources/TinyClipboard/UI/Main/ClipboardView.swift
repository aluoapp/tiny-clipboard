import SwiftUI
import TinyClipboardCore

public struct ClipboardView: View {
    @ObservedObject var store: ClipboardStore
    @Environment(\.colorScheme) private var colorScheme

    public init(store: ClipboardStore) {
        self.store = store
    }

    private var baseTint: Color {
        colorScheme == .dark
            ? Color(red: 0.10, green: 0.11, blue: 0.13).opacity(0.68)
            : Color.white.opacity(0.68)
    }

    private var headerTint: Color {
        colorScheme == .dark ? Color.white.opacity(0.025) : Color.white.opacity(0.50)
    }

    private var sidebarTint: Color {
        colorScheme == .dark ? Color.black.opacity(0.10) : Color.black.opacity(0.018)
    }

    private var footerTint: Color {
        colorScheme == .dark ? Color.black.opacity(0.22) : Color.white.opacity(0.55)
    }

    private var hairlineOpacity: Double {
        colorScheme == .dark ? 0.32 : 0.22
    }

    public var body: some View {
        ZStack {
            VisualEffectBackground(
                material: colorScheme == .dark ? .hudWindow : .popover,
                blendingMode: .behindWindow
            )
            baseTint

            VStack(spacing: 0) {
                searchHeader
                    .background(ZStack { headerTint; WindowDragHeaderView() })
                Divider().opacity(hairlineOpacity)
                filterBar
                    .background(ZStack { headerTint.opacity(0.6); WindowDragHeaderView() })
                Divider().opacity(hairlineOpacity)

                HStack(spacing: 0) {
                    HistoryListView(store: store)
                        .frame(width: 300)
                        .background(sidebarTint)
                    Divider().opacity(hairlineOpacity)
                    PreviewPaneView(store: store)
                        .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)

                Divider().opacity(hairlineOpacity)
                footerBar
            }

            if store.isActionMenuOpen {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.isActionMenuOpen = false
                    }

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        quickActionsOverlay
                            .padding(.trailing, 12)
                            .padding(.bottom, 40)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                .animation(.easeOut(duration: 0.11), value: store.isActionMenuOpen)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 1
                )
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

            HStack(spacing: 4) {
                Button {
                    store.onStartAreaScreenshot?()
                } label: {
                    Image(systemName: "camera.viewfinder")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .help("\(store.t("menu.screenshot")) (\(store.settings.screenshotHotkey.displayString))")

                Button {
                    store.onStartScrollScreenshot?()
                } label: {
                    Image(systemName: "arrow.up.and.down.text.horizontal")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
                .buttonStyle(.plain)
                .help("\(store.t("menu.scroll_screenshot")) (\(store.settings.scrollScreenshotHotkey.displayString))")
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
        HStack(spacing: 10) {
            shortcutHint(key: "↵", label: store.settings.effectivePasteMode.shortActionLabel(in: store.language))
            shortcutHint(key: "⇧↵", label: store.t("footer.plain_text"))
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

            if store.selectedItem != nil {
                Button {
                    store.toggleActionMenu()
                } label: {
                    HStack(spacing: 4) {
                        Text(store.t("footer.actions"))
                            .font(.system(size: 11, weight: .medium))
                        Text("⌘K")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(store.isActionMenuOpen ? 0.18 : 0.08))
                            )
                    }
                    .foregroundStyle(store.isActionMenuOpen ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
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
        .background(footerTint)
    }

    private var quickActionsOverlay: some View {
        let actions = store.quickActionsForSelected()
        return VStack(alignment: .leading, spacing: 2) {
            Text(store.t("actions.title"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 3)

            Divider().opacity(0.4)

            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                let isActive = store.actionMenuIndex == idx
                Button {
                    action.perform()
                    store.isActionMenuOpen = false
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: action.symbolName)
                            .font(.system(size: 11.5))
                            .foregroundStyle(action.isDestructive ? .red : (isActive ? Color.accentColor : .secondary))
                            .frame(width: 16)
                        Text(action.title)
                            .font(.system(size: 12, weight: isActive ? .medium : .regular))
                            .foregroundStyle(action.isDestructive ? .red : .primary)
                            .lineLimit(1)
                        Spacer(minLength: 10)
                        if let shortcut = action.shortcut {
                            Text(shortcut)
                                .font(.system(size: 10, design: .rounded))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isActive ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 5)
        .frame(width: 248)
        .background(
            ZStack {
                VisualEffectBackground(material: .popover, blendingMode: .withinWindow)
                Color.primary.opacity(0.04)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 14, y: 6)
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

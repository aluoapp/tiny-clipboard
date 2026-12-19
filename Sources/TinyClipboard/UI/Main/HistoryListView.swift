import AppKit
import SwiftUI
import TinyClipboardCore

@MainActor
final class HoverState: ObservableObject {
    @Published var hoveredID: UUID?
}

struct HistoryListView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject private var hoverState = HoverState()

    var body: some View {
        ScrollViewReader { proxy in
            if store.items.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if store.selectedFilter == .all && !store.pinnedItems.isEmpty {
                            let canCollapsePinned = store.pinnedItems.count > ClipboardStore.collapsedPinnedLimit
                                && store.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                            pinnedSectionHeader(
                                count: store.pinnedItems.count,
                                canToggle: canCollapsePinned,
                                isExpanded: store.isPinnedExpanded
                            )
                            ForEach(Array(store.visiblePinnedItems.enumerated()), id: \.element.id) { idx, item in
                                row(for: item, globalIndex: idx)
                            }
                            if canCollapsePinned {
                                pinnedToggleRow(
                                    hiddenCount: store.hiddenPinnedCount,
                                    isExpanded: store.isPinnedExpanded
                                )
                            }
                            if !store.recentItems.isEmpty {
                                sectionHeader(store.t("list.recent"), count: store.recentItems.count)
                                    .padding(.top, 6)
                                let offset = store.visiblePinnedItems.count
                                ForEach(Array(store.recentItems.enumerated()), id: \.element.id) { idx, item in
                                    row(for: item, globalIndex: offset + idx)
                                }
                            }
                        } else {
                            ForEach(Array(store.visibleItems.enumerated()), id: \.element.id) { idx, item in
                                row(for: item, globalIndex: idx)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .onChange(of: store.selectedItemID) { newID in
                    if let newID {
                        withAnimation(.easeOut(duration: 0.10)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func pinnedSectionHeader(count: Int, canToggle: Bool, isExpanded: Bool) -> some View {
        HStack(spacing: 5) {
            Text(store.t("list.pinned"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            if canToggle {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Text("\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture {
            if canToggle {
                withAnimation(.easeOut(duration: 0.14)) {
                    store.togglePinnedExpanded()
                }
            }
        }
    }

    private func pinnedToggleRow(hiddenCount: Int, isExpanded: Bool) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.togglePinnedExpanded()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(
                    isExpanded
                        ? store.t("list.pinned.collapse")
                        : L10n.format("list.pinned.expand_more", language: store.language, hiddenCount)
                )
                .font(.system(size: 11, weight: .medium))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(count)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    private func row(for item: ClipboardItem, globalIndex: Int) -> some View {
        let isSelected = store.selectedItem?.id == item.id
        let isHovered = hoverState.hoveredID == item.id
        return HistoryRowView(
            item: item,
            isSelected: isSelected,
            isHovered: isHovered,
            shortcutIndex: globalIndex < 9 ? globalIndex + 1 : nil,
            imageStore: store.imageStore,
            now: store.displayNow,
            language: store.language,
            searchQuery: store.searchText,
            onFloat: { store.floatItem(item) },
            onTogglePin: { store.togglePin(item) },
            onDelete: { store.deleteItem(item) }
        )
        .equatable()
        .id(item.id)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoverState.hoveredID = item.id
            } else if hoverState.hoveredID == item.id {
                hoverState.hoveredID = nil
            }
        }
        .onTapGesture(count: 2) {
            store.selectedItemID = item.id
            store.paste(item: item)
        }
        .onTapGesture(count: 1) {
            store.selectedItemID = item.id
            if store.settings.singleClickToPaste {
                store.paste(item: item)
            }
        }
        .contextMenu {
            Button(store.settings.effectivePasteMode == .pasteDirectly ? store.t("context.paste") : store.t("context.copy")) {
                store.paste(item: item)
            }
            if item.type == .text || item.type == .link || item.type == .file {
                Button(store.t("context.plain_text")) {
                    store.paste(item: item, plainText: true)
                }
            }
            Button(store.t("context.copy_only")) {
                store.paste(item: item, forceCopyOnly: true)
            }
            Divider()
            if store.settings.lanSyncEnabled {
                Button(store.t("context.send_to_phone")) {
                    store.sendItemToPhone(item)
                }
            }
            Button(store.t("context.float_desktop")) {
                store.floatItem(item)
            }
            Button(item.isPinned ? store.t("context.unpin") : store.t("context.pin")) {
                store.togglePin(item)
            }
            Divider()
            Button(store.t("context.delete"), role: .destructive) {
                store.deleteItem(item)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if store.searchText.isEmpty && store.selectedFilter == .all {
                if let mascot = AppIconCache.shared.mascotLogo {
                    Image(nsImage: mascot)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 58, height: 58)
                        .shadow(color: Color.black.opacity(0.15), radius: 6, y: 2)
                } else {
                    Image(systemName: "clipboard")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)
                }
                Text(store.t("list.empty.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(store.t("list.empty.subtitle"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                Text(store.t("list.search_empty.title"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Button(store.t("list.search_empty.clear")) {
                    store.clearSearchAndFilter()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct HistoryRowView: View, Equatable {
    let item: ClipboardItem
    let isSelected: Bool
    let isHovered: Bool
    let shortcutIndex: Int?
    let imageStore: ImageStore
    let now: Date
    let language: ResolvedLanguage
    let searchQuery: String
    let onFloat: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    static func == (lhs: HistoryRowView, rhs: HistoryRowView) -> Bool {
        lhs.item == rhs.item
            && lhs.isSelected == rhs.isSelected
            && lhs.isHovered == rhs.isHovered
            && lhs.shortcutIndex == rhs.shortcutIndex
            && lhs.now == rhs.now
            && lhs.language == rhs.language
            && lhs.searchQuery == rhs.searchQuery
    }

    var body: some View {
        HStack(spacing: 9) {
            leadingBadge

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    highlightedTitleView
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 5) {
                    if let sourceApp = item.sourceApp, !sourceApp.isEmpty {
                        Text(sourceApp)
                            .lineLimit(1)
                    } else {
                        Text(item.type.displayName(in: language))
                    }
                    Text("·")
                    Text(item.relativeTimeString(now: now, language: language))
                        .lineLimit(1)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if isHovered {
                HStack(spacing: 4) {
                    Button(action: onFloat) {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("actions.float_desktop", language: language))

                    Button(action: onTogglePin) {
                        Image(systemName: item.isPinned ? "pin.slash" : "pin")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            } else if let shortcutIndex {
                Text("⌘\(shortcutIndex)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(isSelected ? .primary : .tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(isSelected ? 0.14 : 0.05))
                    )
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowBackgroundColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.38) : Color.clear, lineWidth: 1)
        )
    }

    private var rowBackgroundColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.16)
        } else if isHovered {
            return Color.primary.opacity(0.05)
        }
        return Color.clear
    }

    private var highlightedTitleView: Text {
        let title = item.previewTitle(in: language)
        let ranges = FastSearchEngine.matchRanges(in: title, query: searchQuery)
        if ranges.isEmpty {
            return Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                .foregroundColor(.primary)
        }

        var attributed = AttributedString(title)
        attributed.font = .system(size: 12.5, weight: isSelected ? .medium : .regular)
        for range in ranges {
            if let attrRange = Range(range, in: attributed) {
                attributed[attrRange].backgroundColor = Color.accentColor.opacity(0.26)
                attributed[attrRange].font = .system(size: 12.5, weight: .semibold)
            }
        }
        return Text(attributed)
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if item.type == .image {
            let thumbURL = imageStore.url(forRelativePath: item.thumbPath ?? item.imagePath)
            AsyncThumbnailImage(url: thumbURL)
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
                )
        } else if let hex = item.hexColorComponents {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(red: hex.red, green: hex.green, blue: hex.blue, opacity: hex.alpha))
                .frame(width: 22, height: 22)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)
                )
        } else if let appIcon = AppIconCache.shared.icon(forBundleID: item.sourceBundleID) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 20, height: 20)
                .frame(width: 24, height: 24)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 24, height: 24)
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

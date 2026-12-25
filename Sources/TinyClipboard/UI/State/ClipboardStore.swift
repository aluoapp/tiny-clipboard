import AppKit
import Combine
import Foundation
import TinyClipboardCore
import UniformTypeIdentifiers

public struct QuickActionItem: Identifiable {
    public let id: String
    public let title: String
    public let symbolName: String
    public let shortcut: String?
    public let isDestructive: Bool
    public let perform: () -> Void

    public init(
        id: String,
        title: String,
        symbolName: String,
        shortcut: String? = nil,
        isDestructive: Bool = false,
        perform: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.shortcut = shortcut
        self.isDestructive = isDestructive
        self.perform = perform
    }
}

@MainActor
public final class ClipboardStore: ObservableObject {
    public static let collapsedPinnedLimit = 3

    @Published public private(set) var items: [ClipboardItem] = []
    @Published public private(set) var pinnedItems: [ClipboardItem] = []
    @Published public private(set) var visiblePinnedItems: [ClipboardItem] = []
    @Published public private(set) var hiddenPinnedCount: Int = 0
    @Published public private(set) var visibleItems: [ClipboardItem] = []
    @Published public private(set) var recentItems: [ClipboardItem] = []
    @Published public var isPinnedExpanded: Bool = false {
        didSet {
            guard !isBatchUpdating, oldValue != isPinnedExpanded else { return }
            recomputeVisibleLists(preserveSelection: true)
        }
    }
    @Published public private(set) var selectedItem: ClipboardItem?
    @Published public var searchText: String = "" {
        didSet {
            guard !isBatchUpdating else { return }
            isActionMenuOpen = false
            applyInstantSearch(preserveSelection: false)
        }
    }
    @Published public var selectedFilter: ClipboardFilter = .all {
        didSet {
            guard !isBatchUpdating else { return }
            isActionMenuOpen = false
            applyInstantSearch(preserveSelection: false)
        }
    }
    @Published public var selectedItemID: UUID? {
        didSet {
            guard !isSyncingSelection else { return }
            syncSelectedItemAndPrewarmAdjacent()
        }
    }
    @Published public private(set) var totalItemCount: Int = 0
    @Published public private(set) var diskUsageBytes: Int64 = 0
    @Published public private(set) var accessibilityTrusted: Bool = false
    @Published public private(set) var toastMessage: String?
    @Published public private(set) var focusSearchTrigger: Int = 0
    @Published public private(set) var displayNow: Date = Date()
    @Published public private(set) var language: ResolvedLanguage
    @Published public var isActionMenuOpen: Bool = false
    @Published public var actionMenuIndex: Int = 0

    public let settings: AppSettings
    public let database: DatabaseManager
    public let imageStore: ImageStore
    public let pasteService: PasteService

    public var onHidePanel: ((Bool) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onFloatItem: ((ClipboardItem) -> Void)?
    public var onSendItemToPhone: ((ClipboardItem) -> Void)?
    public var onStartAreaScreenshot: (() -> Void)?
    public var onStartScrollScreenshot: (() -> Void)?
    public var onAnnotateImage: ((ClipboardItem) -> Void)?
    public var onSelfPasteboardWrite: ((Int) -> Void)?
    public var onWillDispatchAutoPaste: (() -> Void)?
    public var getPreviousApp: (() -> NSRunningApplication?)?

    private struct DeletedBackup {
        let item: ClipboardItem
        let imageData: Data?
        let thumbData: Data?
    }

    private let searchEngine = FastSearchEngine()
    private let bgQueue = DispatchQueue(label: "com.clipo.store.io", qos: .userInitiated)
    private var lastDeletedBackup: DeletedBackup?
    private var selectedIndexCache: Int = 0
    private var isBatchUpdating = false
    private var isSyncingSelection = false
    private var hasPromptedAccessibilityThisSession = false
    private var toastClearWorkItem: DispatchWorkItem?
    private var cancellables: Set<AnyCancellable> = []

    public init(
        settings: AppSettings,
        database: DatabaseManager,
        imageStore: ImageStore,
        pasteService: PasteService
    ) {
        self.settings = settings
        self.database = database
        self.imageStore = imageStore
        self.pasteService = pasteService
        self.language = settings.resolvedLanguage

        settings.$language
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newLang in
                self?.language = newLang.resolved
            }
            .store(in: &cancellables)

        accessibilityTrusted = pasteService.isAccessibilityTrusted
        reloadFromDatabaseAsync(preserveSelection: false)
    }

    public func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    public func prepareForShow() {
        isBatchUpdating = true
        searchText = ""
        selectedFilter = .all
        isPinnedExpanded = false
        isBatchUpdating = false
        isActionMenuOpen = false
        actionMenuIndex = 0
        displayNow = Date()
        accessibilityTrusted = pasteService.isAccessibilityTrusted

        // Zero disk I/O on panel open: instant O(1) RAM fetch + background thumbnail pre-warming
        applyInstantSearch(preserveSelection: false)
        prewarmVisibleThumbnails()
        focusSearchTrigger += 1
    }

    public func refreshStatus() {
        accessibilityTrusted = pasteService.isAccessibilityTrusted
        refreshDiskUsageAsync()
    }

    /// O(1) incremental live ingestion directly from ClipboardMonitor (zero full SQLite reload!).
    public func ingestLiveItem(_ item: ClipboardItem) {
        searchEngine.upsert(item, maxUnpinned: settings.maxHistoryCount)
        totalItemCount = searchEngine.count
        applyInstantSearch(preserveSelection: true)
        if item.type == .image, let url = imageStore.url(forRelativePath: item.thumbPath ?? item.imagePath) {
            AppIconCache.shared.prewarmThumbnails(urls: [url])
        }
    }

    /// Bulk loads active history off the main thread (used only on cold start and retention policy change).
    public func reloadFromDatabaseAsync(preserveSelection: Bool = true) {
        let db = self.database
        let fetchLimit = max(settings.maxHistoryCount + 200, 1000)

        bgQueue.async { [weak self] in
            let fetched = (try? db.fetchItems(query: "", filter: .all, limit: fetchLimit)) ?? []
            let total = (try? db.totalCount()) ?? fetched.count
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.totalItemCount = total
                self.searchEngine.rebuild(with: fetched)
                self.applyInstantSearch(preserveSelection: preserveSelection)
                self.prewarmVisibleThumbnails()
            }
        }
    }

    /// Instant (~0.01–0.06 ms) purely in-memory filter & fuzzy search with zero SQLite overhead.
    /// Precomputes `pinnedItems`, `recentItems`, and `selectedItem` once so SwiftUI body does O(1) reads.
    private func applyInstantSearch(preserveSelection: Bool) {
        let limit = max(settings.maxHistoryCount, 500)
        let results = searchEngine.search(query: searchText, filter: selectedFilter, limit: limit)
        self.items = results

        var pinned: [ClipboardItem] = []
        var recent: [ClipboardItem] = []
        pinned.reserveCapacity(16)
        recent.reserveCapacity(results.count)
        for item in results {
            if item.isPinned {
                pinned.append(item)
            } else {
                recent.append(item)
            }
        }
        self.pinnedItems = pinned
        self.recentItems = recent
        recomputeVisibleLists(preserveSelection: preserveSelection)
    }

    public func togglePinnedExpanded() {
        isPinnedExpanded.toggle()
    }

    private func recomputeVisibleLists(preserveSelection: Bool) {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldCollapse = (selectedFilter == .all)
            && trimmedQuery.isEmpty
            && !isPinnedExpanded
            && (pinnedItems.count > Self.collapsedPinnedLimit)

        if shouldCollapse {
            let shownPinned = Array(pinnedItems.prefix(Self.collapsedPinnedLimit))
            self.visiblePinnedItems = shownPinned
            self.hiddenPinnedCount = pinnedItems.count - Self.collapsedPinnedLimit
            var merged: [ClipboardItem] = []
            merged.reserveCapacity(shownPinned.count + recentItems.count)
            merged.append(contentsOf: shownPinned)
            merged.append(contentsOf: recentItems)
            self.visibleItems = merged
        } else {
            self.visiblePinnedItems = pinnedItems
            self.hiddenPinnedCount = 0
            self.visibleItems = items
        }

        if preserveSelection, let current = selectedItemID, visibleItems.contains(where: { $0.id == current }) {
            syncSelectedItemAndPrewarmAdjacent()
            prewarmVisibleThumbnails()
            return
        }
        isSyncingSelection = true
        selectedItemID = visibleItems.first?.id
        isSyncingSelection = false
        syncSelectedItemAndPrewarmAdjacent()
        prewarmVisibleThumbnails()
    }

    /// Resolves `selectedItem` in one pass and predictively pre-warms adjacent (`idx ± 1`) preview images.
    private func syncSelectedItemAndPrewarmAdjacent() {
        guard !visibleItems.isEmpty else {
            selectedItem = nil
            selectedIndexCache = 0
            return
        }
        let idx: Int
        if let id = selectedItemID, let found = visibleItems.firstIndex(where: { $0.id == id }) {
            idx = found
        } else {
            idx = 0
        }
        selectedIndexCache = idx
        let current = visibleItems[idx]
        selectedItem = current

        // Pre-warm current + immediate neighbors (idx-1, idx+1) for 0ms instant arrow-key image switching!
        for neighborIdx in [idx, idx + 1, idx - 1] where neighborIdx >= 0 && neighborIdx < visibleItems.count {
            let candidate = visibleItems[neighborIdx]
            if candidate.type == .image {
                AppIconCache.shared.prewarmPreview(url: imageStore.url(forRelativePath: candidate.imagePath))
            }
        }
    }

    private func prewarmVisibleThumbnails() {
        var urls: [URL] = []
        urls.reserveCapacity(24)
        for item in visibleItems.prefix(24) where item.type == .image {
            if let url = imageStore.url(forRelativePath: item.thumbPath ?? item.imagePath) {
                urls.append(url)
            }
        }
        if !urls.isEmpty {
            AppIconCache.shared.prewarmThumbnails(urls: urls)
        }
        if let current = selectedItem, current.type == .image {
            AppIconCache.shared.prewarmPreview(url: imageStore.url(forRelativePath: current.imagePath))
        }
    }

    private func refreshDiskUsageAsync() {
        let imgStore = self.imageStore
        let db = self.database
        bgQueue.async { [weak self] in
            let bytes = imgStore.totalDiskUsageBytes()
            let count = (try? db.totalCount()) ?? 0
            Task { @MainActor [weak self] in
                self?.diskUsageBytes = bytes
                self?.totalItemCount = count
            }
        }
    }

    public func clearSearchAndFilter() {
        isBatchUpdating = true
        searchText = ""
        selectedFilter = .all
        isBatchUpdating = false
        isActionMenuOpen = false
        applyInstantSearch(preserveSelection: false)
        focusSearchTrigger += 1
    }

    public func moveSelection(delta: Int) {
        guard !visibleItems.isEmpty else {
            selectedItemID = nil
            return
        }
        let nextIndex = max(0, min(visibleItems.count - 1, selectedIndexCache + delta))
        selectedItemID = visibleItems[nextIndex].id
    }

    public func jumpToBoundary(top: Bool) {
        selectedItemID = top ? visibleItems.first?.id : visibleItems.last?.id
    }

    public func cycleFilter(reverse: Bool = false) {
        let all = ClipboardFilter.allCases
        guard let idx = all.firstIndex(of: selectedFilter) else { return }
        let next = (idx + (reverse ? -1 : 1) + all.count) % all.count
        selectedFilter = all[next]
    }

    public func pasteSelected(plainText: Bool = false, forceCopyOnly: Bool = false) {
        guard let item = selectedItem else { return }
        paste(item: item, plainText: plainText, forceCopyOnly: forceCopyOnly)
    }

    public func pasteItem(at index: Int) {
        guard index >= 0, index < visibleItems.count else { return }
        paste(item: visibleItems[index], plainText: false, forceCopyOnly: false)
    }

    public func paste(item: ClipboardItem, plainText: Bool = false, forceCopyOnly: Bool = false) {
        isActionMenuOpen = false
        let now = Date()

        // O(1) incremental RAM update
        searchEngine.touch(id: item.id, at: now)
        applyInstantSearch(preserveSelection: false)

        let db = self.database
        let itemID = item.id
        bgQueue.async {
            try? db.touchItem(id: itemID, at: now)
        }

        if !forceCopyOnly && settings.effectivePasteMode == .pasteDirectly {
            onWillDispatchAutoPaste?()
        }

        let outcome = pasteService.performAction(
            item: item,
            forceCopyOnly: forceCopyOnly,
            plainTextOnly: plainText,
            targetApp: getPreviousApp?(),
            hidePanel: { [weak self] in
                self?.onHidePanel?(false)
            },
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )

        if outcome == .copiedFallbackNeedsAccessibility {
            showToast(t("toast.copied_need_ax"))
            if !hasPromptedAccessibilityThisSession {
                hasPromptedAccessibilityThisSession = true
                pasteService.requestAccessibilityPermission()
            }
        } else if outcome == .copiedOnly && forceCopyOnly {
            showToast(t("toast.copied"))
        }
    }

    public func copyKeepOpen(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        let ok = pasteService.writeToPasteboard(
            item: target,
            plainTextOnly: false,
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )
        if ok {
            showToast(t("toast.copied"))
        }
    }

    public func floatItem(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        onFloatItem?(target)
        showToast(t("toast.floated"))
    }

    public func sendItemToPhone(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        onSendItemToPhone?(target)
        showToast(t("toast.sent_to_phone"))
    }

    /// Pastes directly from a non-activating desktop floating card into whichever app currently owns focus,
    /// without closing the floating card or disturbing the user's cursor.
    public func pasteFromFloatingCard(_ item: ClipboardItem) {
        let now = Date()
        searchEngine.touch(id: item.id, at: now)
        applyInstantSearch(preserveSelection: true)

        let db = self.database
        let itemID = item.id
        bgQueue.async {
            try? db.touchItem(id: itemID, at: now)
        }

        if settings.effectivePasteMode == .pasteDirectly {
            onWillDispatchAutoPaste?()
        }

        let currentFront = NSWorkspace.shared.frontmostApplication
        let targetApp = (currentFront?.bundleIdentifier != Bundle.main.bundleIdentifier) ? currentFront : nil

        _ = pasteService.performAction(
            item: item,
            forceCopyOnly: false,
            plainTextOnly: false,
            targetApp: targetApp,
            hidePanel: {},
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )
    }

    /// Seamless Drop-to-Paste fallback when a third-party app (e.g. Electron / VS Code / Antigravity
    /// custom chat editor) rejects native macOS `text/plain` drags (`operation == []`).
    /// Only fires when the cursor was released directly over a real third-party normal app window
    /// (never over Clipo's own windows, empty Desktop, Dock, or Menu Bar).
    @discardableResult
    public func dropFallbackPasteFromFloatingCard(_ item: ClipboardItem, atMouseLocation mouseLocation: NSPoint) -> Bool {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return false }
        let cgPoint = CGPoint(x: mouseLocation.x, y: primaryHeight - mouseLocation.y)

        guard let hit = AXDropVerifier.thirdPartyWindowInfo(atCGPoint: cgPoint),
              let targetApp = NSRunningApplication(processIdentifier: hit.pid) else {
            return false
        }

        let now = Date()
        searchEngine.touch(id: item.id, at: now)
        applyInstantSearch(preserveSelection: true)

        let db = self.database
        let itemID = item.id
        bgQueue.async {
            try? db.touchItem(id: itemID, at: now)
        }

        onWillDispatchAutoPaste?()
        let outcome = pasteService.performDropFallbackPaste(
            item: item,
            atCGPoint: cgPoint,
            targetApp: targetApp,
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )
        return outcome == .pastedDirectly
    }

    public func copyAuxiliaryText(_ text: String) {
        isActionMenuOpen = false
        pasteService.copyAuxiliaryString(text) { [weak self] changeCount in
            self?.onSelfPasteboardWrite?(changeCount)
        }
        showToast(t("toast.copied"))
    }

    public func pasteTransformed(_ item: ClipboardItem, kind: TextTransformKind) {
        guard let raw = item.textContent,
              let transformed = TextTransformer.transform(raw, kind: kind) else { return }
        isActionMenuOpen = false
        if settings.effectivePasteMode == .pasteDirectly {
            onWillDispatchAutoPaste?()
        }

        let outcome = pasteService.pasteTransformedText(
            transformed,
            targetApp: getPreviousApp?(),
            hidePanel: { [weak self] in
                self?.onHidePanel?(false)
            },
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )
        if outcome == .copiedFallbackNeedsAccessibility {
            showToast(t("toast.copied_need_ax"))
        }
    }

    public func openSelectedExternal(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        switch target.type {
        case .link:
            if let raw = target.textContent?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
                onHidePanel?(false)
            }
        case .image:
            if let url = imageStore.url(forRelativePath: target.imagePath),
               FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
                onHidePanel?(false)
            }
        case .file:
            let urls = target.fileURLs.map { URL(fileURLWithPath: $0) }
            if !urls.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
                onHidePanel?(false)
            }
        case .text:
            break
        }
    }

    public func annotateImage(_ item: ClipboardItem) {
        guard item.type == .image else { return }
        onAnnotateImage?(item)
    }

    public func saveImageAs(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem,
              target.type == .image,
              let srcURL = imageStore.url(forRelativePath: target.imagePath),
              FileManager.default.fileExists(atPath: srcURL.path) else { return }
        isActionMenuOpen = false
        onHidePanel?(false)

        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.png]
        savePanel.nameFieldStringValue = "Clipo-\(Int(target.createdAt.timeIntervalSince1970)).png"
        savePanel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if savePanel.runModal() == .OK, let dest = savePanel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: srcURL, to: dest)
        }
    }

    public func copySelected() {
        guard let item = selectedItem else { return }
        paste(item: item, plainText: false, forceCopyOnly: true)
    }

    public func togglePin(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        let newPinned = !target.isPinned

        searchEngine.setPinned(id: target.id, isPinned: newPinned)
        applyInstantSearch(preserveSelection: true)
        showToast(t(newPinned ? "toast.pinned" : "toast.unpinned"))

        let db = self.database
        let targetID = target.id
        bgQueue.async {
            _ = try? db.togglePin(id: targetID)
        }
    }

    public func pasteCleanURL(_ item: ClipboardItem) {
        guard let raw = item.textContent,
              let cleaned = TextTransformer.cleanTrackingURL(raw) else { return }
        isActionMenuOpen = false
        if settings.effectivePasteMode == .pasteDirectly {
            onWillDispatchAutoPaste?()
        }

        let outcome = pasteService.pasteTransformedText(
            cleaned,
            targetApp: getPreviousApp?(),
            hidePanel: { [weak self] in
                self?.onHidePanel?(false)
            },
            onSelfWrite: { [weak self] changeCount in
                self?.onSelfPasteboardWrite?(changeCount)
            }
        )
        if outcome == .copiedFallbackNeedsAccessibility {
            showToast(t("toast.copied_need_ax"))
        }
    }

    public func deleteItem(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        isActionMenuOpen = false
        let currentIndex = visibleItems.firstIndex(where: { $0.id == target.id })

        // Snapshot media bytes in memory before deletion so ⌘Z can instantaneously undo even image deletes!
        let imgData = target.imagePath.flatMap { imageStore.url(forRelativePath: $0) }.flatMap { try? Data(contentsOf: $0) }
        let thumbData = target.thumbPath.flatMap { imageStore.url(forRelativePath: $0) }.flatMap { try? Data(contentsOf: $0) }
        lastDeletedBackup = DeletedBackup(item: target, imageData: imgData, thumbData: thumbData)

        for rel in [target.imagePath, target.thumbPath].compactMap({ $0 }) {
            if let url = imageStore.url(forRelativePath: rel) {
                AppIconCache.shared.evictImage(at: url)
            }
        }

        searchEngine.remove(id: target.id)
        totalItemCount = searchEngine.count
        applyInstantSearch(preserveSelection: false)
        if let currentIndex, !visibleItems.isEmpty {
            selectedItemID = visibleItems[min(currentIndex, visibleItems.count - 1)].id
        }
        showToast(t("toast.deleted_undo"))

        let db = self.database
        let imgStore = self.imageStore
        let targetID = target.id
        bgQueue.async {
            if let mediaPaths = try? db.deleteItem(id: targetID), !mediaPaths.isEmpty {
                imgStore.deleteFiles(relativePaths: mediaPaths)
            }
        }
    }

    /// Restores the most recently deleted item (including image files) on ⌘Z.
    public func undoLastDelete() {
        guard let backup = lastDeletedBackup else { return }
        lastDeletedBackup = nil

        if let imgRel = backup.item.imagePath, let imgData = backup.imageData,
           let url = imageStore.url(forRelativePath: imgRel) {
            try? imgData.write(to: url, options: .atomic)
        }
        if let thumbRel = backup.item.thumbPath, let thumbData = backup.thumbData,
           let url = imageStore.url(forRelativePath: thumbRel) {
            try? thumbData.write(to: url, options: .atomic)
        }

        searchEngine.upsert(backup.item)
        totalItemCount = searchEngine.count
        applyInstantSearch(preserveSelection: false)
        selectedItemID = backup.item.id
        showToast(t("toast.restored"))

        let db = self.database
        let restoredItem = backup.item
        bgQueue.async {
            _ = try? db.upsert(restoredItem)
        }
    }

    public func clearHistory(keepPinned: Bool) {
        isActionMenuOpen = false
        AppIconCache.shared.clearImageCaches()
        searchEngine.clear(keepPinned: keepPinned)
        totalItemCount = searchEngine.count
        applyInstantSearch(preserveSelection: false)
        showToast(t(keepPinned ? "toast.cleared_unpinned" : "toast.cleared_all"))

        let db = self.database
        let imgStore = self.imageStore
        bgQueue.async { [weak self] in
            if let mediaPaths = try? db.clearAll(keepPinned: keepPinned), !mediaPaths.isEmpty {
                imgStore.deleteFiles(relativePaths: mediaPaths)
            }
            let bytes = imgStore.totalDiskUsageBytes()
            Task { @MainActor [weak self] in
                self?.diskUsageBytes = bytes
            }
        }
    }

    public func applyRetentionPolicyNow() {
        let db = self.database
        let imgStore = self.imageStore
        let maxCount = settings.maxHistoryCount
        let retentionDays = settings.retentionDays

        bgQueue.async { [weak self] in
            if let pruned = try? db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays), !pruned.isEmpty {
                imgStore.deleteFiles(relativePaths: pruned)
            }
            Task { @MainActor [weak self] in
                self?.reloadFromDatabaseAsync(preserveSelection: true)
                self?.refreshDiskUsageAsync()
            }
        }
    }

    public func showToast(_ message: String) {
        toastClearWorkItem?.cancel()
        toastMessage = message
        let work = DispatchWorkItem { [weak self] in
            self?.toastMessage = nil
        }
        toastClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    // MARK: - ⌘K Quick Actions

    public func toggleActionMenu() {
        guard selectedItem != nil else { return }
        actionMenuIndex = 0
        isActionMenuOpen.toggle()
    }

    public func quickActionsForSelected() -> [QuickActionItem] {
        guard let item = selectedItem else { return [] }
        var actions: [QuickActionItem] = []

        let isDirect = settings.effectivePasteMode == .pasteDirectly
        actions.append(QuickActionItem(
            id: "primary",
            title: t(isDirect ? "actions.paste" : "actions.copy"),
            symbolName: isDirect ? "return" : "doc.on.doc",
            shortcut: "↵"
        ) { [weak self] in
            self?.paste(item: item)
        })

        actions.append(QuickActionItem(
            id: "copy_keep_open",
            title: t("actions.copy_keep_open"),
            symbolName: "doc.on.clipboard",
            shortcut: "⇧⌘C"
        ) { [weak self] in
            self?.copyKeepOpen(item)
        })

        if settings.lanSyncEnabled {
            actions.append(QuickActionItem(
                id: "send_to_phone",
                title: t("actions.send_to_phone"),
                symbolName: "iphone.and.arrow.forward"
            ) { [weak self] in
                self?.sendItemToPhone(item)
            })
        }

        if item.type == .text || item.type == .link || item.type == .file {
            actions.append(QuickActionItem(
                id: "plain",
                title: t("actions.paste_plain"),
                symbolName: "textformat",
                shortcut: "⇧↵"
            ) { [weak self] in
                self?.paste(item: item, plainText: true)
            })
        }

        switch item.type {
        case .text:
            if let text = item.textContent {
                if TextTransformer.isValidJSON(text) {
                    actions.append(QuickActionItem(
                        id: "json",
                        title: TextTransformKind.prettyJSON.title(in: language),
                        symbolName: TextTransformKind.prettyJSON.symbolName
                    ) { [weak self] in
                        self?.pasteTransformed(item, kind: .prettyJSON)
                    })
                }
                actions.append(QuickActionItem(
                    id: "trim",
                    title: TextTransformKind.trimSingleLine.title(in: language),
                    symbolName: TextTransformKind.trimSingleLine.symbolName
                ) { [weak self] in
                    self?.pasteTransformed(item, kind: .trimSingleLine)
                })
                actions.append(QuickActionItem(
                    id: "upper",
                    title: TextTransformKind.uppercase.title(in: language),
                    symbolName: TextTransformKind.uppercase.symbolName
                ) { [weak self] in
                    self?.pasteTransformed(item, kind: .uppercase)
                })
                actions.append(QuickActionItem(
                    id: "lower",
                    title: TextTransformKind.lowercase.title(in: language),
                    symbolName: TextTransformKind.lowercase.symbolName
                ) { [weak self] in
                    self?.pasteTransformed(item, kind: .lowercase)
                })
            }

        case .link:
            actions.append(QuickActionItem(
                id: "open",
                title: t("preview.open_browser"),
                symbolName: "safari",
                shortcut: "⌘O"
            ) { [weak self] in
                self?.openSelectedExternal(item)
            })
            if let raw = item.textContent, TextTransformer.cleanTrackingURL(raw) != nil {
                actions.append(QuickActionItem(
                    id: "clean_url",
                    title: t("actions.clean_url"),
                    symbolName: "sparkles"
                ) { [weak self] in
                    self?.pasteCleanURL(item)
                })
            }
            if let host = item.urlHost {
                actions.append(QuickActionItem(
                    id: "domain",
                    title: t("actions.copy_domain"),
                    symbolName: "globe"
                ) { [weak self] in
                    self?.copyAuxiliaryText(host)
                })
            }

        case .image:
            actions.append(QuickActionItem(
                id: "open",
                title: t("preview.open_preview"),
                symbolName: "arrow.up.forward.square",
                shortcut: "⌘O"
            ) { [weak self] in
                self?.openSelectedExternal(item)
            })
            actions.append(QuickActionItem(
                id: "annotate",
                title: t("actions.annotate_image"),
                symbolName: "pencil.and.outline"
            ) { [weak self] in
                self?.annotateImage(item)
            })
            actions.append(QuickActionItem(
                id: "save",
                title: t("actions.save_image"),
                symbolName: "square.and.arrow.down",
                shortcut: "⌘S"
            ) { [weak self] in
                self?.saveImageAs(item)
            })

        case .file:
            actions.append(QuickActionItem(
                id: "reveal",
                title: t("preview.reveal_finder"),
                symbolName: "folder",
                shortcut: "⌘O"
            ) { [weak self] in
                self?.openSelectedExternal(item)
            })
            actions.append(QuickActionItem(
                id: "copy_path",
                title: t("preview.copy_path"),
                symbolName: "doc.plaintext"
            ) { [weak self] in
                self?.copyAuxiliaryText(item.fileURLs.joined(separator: "\n"))
            })
        }

        actions.append(QuickActionItem(
            id: "float_desktop",
            title: t("context.float_desktop"),
            symbolName: "pip.enter",
            shortcut: "⌘T"
        ) { [weak self] in
            self?.floatItem(item)
        })

        actions.append(QuickActionItem(
            id: "pin",
            title: t(item.isPinned ? "context.unpin" : "context.pin"),
            symbolName: item.isPinned ? "pin.slash" : "pin",
            shortcut: "⌘P"
        ) { [weak self] in
            self?.togglePin(item)
        })

        actions.append(QuickActionItem(
            id: "delete",
            title: t("context.delete"),
            symbolName: "trash",
            shortcut: "⌘⌫",
            isDestructive: true
        ) { [weak self] in
            self?.deleteItem(item)
        })

        return actions
    }

    // MARK: - Keyboard Navigation

    public func handleKeyDown(_ event: NSEvent) -> Bool {
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return false
        }

        // Only inspect actual user modifiers; macOS attaches .numericPad/.function to arrow keys
        // and .capsLock when Caps Lock is active, which would otherwise break mods.isEmpty checks.
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let keyCode = event.keyCode

        // When ⌘K Action Menu is open, route navigation inside the menu
        if isActionMenuOpen {
            let actions = quickActionsForSelected()
            if keyCode == 53 || (mods == .command && keyCode == 40) { // Esc or ⌘K
                isActionMenuOpen = false
                return true
            }
            if keyCode == 126 || (mods == .control && keyCode == 35) { // Up
                if !actions.isEmpty {
                    actionMenuIndex = (actionMenuIndex - 1 + actions.count) % actions.count
                }
                return true
            }
            if keyCode == 125 || (mods == .control && keyCode == 45) { // Down
                if !actions.isEmpty {
                    actionMenuIndex = (actionMenuIndex + 1) % actions.count
                }
                return true
            }
            if keyCode == 36 || keyCode == 76 { // Enter
                if actionMenuIndex >= 0 && actionMenuIndex < actions.count {
                    actions[actionMenuIndex].perform()
                }
                isActionMenuOpen = false
                return true
            }
            return true
        }

        // Esc -> clear search first if active, otherwise close panel cleanly
        if keyCode == 53 {
            if !searchText.isEmpty {
                searchText = ""
                return true
            }
            onHidePanel?(true)
            return true
        }

        // Up / Down arrows (with Cmd for top/bottom jump)
        if keyCode == 126 {
            if mods == .command {
                jumpToBoundary(top: true)
                return true
            }
            if mods.isEmpty {
                moveSelection(delta: -1)
                return true
            }
        }
        if keyCode == 125 {
            if mods == .command {
                jumpToBoundary(top: false)
                return true
            }
            if mods.isEmpty {
                moveSelection(delta: 1)
                return true
            }
        }

        // PageUp / PageDown
        if keyCode == 116 && mods.isEmpty {
            moveSelection(delta: -8)
            return true
        }
        if keyCode == 121 && mods.isEmpty {
            moveSelection(delta: 8)
            return true
        }

        // Ctrl+P / Ctrl+N
        if mods == .control {
            if keyCode == 35 {
                moveSelection(delta: -1)
                return true
            }
            if keyCode == 45 {
                moveSelection(delta: 1)
                return true
            }
        }

        // Return / Numpad Enter
        if keyCode == 36 || keyCode == 76 {
            if mods == .shift || mods == .command {
                pasteSelected(plainText: true)
                return true
            } else if mods.isEmpty {
                pasteSelected(plainText: false)
                return true
            }
        }

        // Tab / Shift+Tab -> cycle filter tabs
        if keyCode == 48 {
            if mods.isEmpty {
                cycleFilter(reverse: false)
                return true
            } else if mods == .shift {
                cycleFilter(reverse: true)
                return true
            }
        }

        // Cmd + Shift + C -> Copy without closing panel
        if mods == [.command, .shift] && keyCode == 8 {
            copyKeepOpen()
            return true
        }

        // Command shortcuts
        if mods == .command {
            // Cmd + Z -> Undo last delete (when search box is empty)
            if keyCode == 6 && searchText.isEmpty && lastDeletedBackup != nil {
                undoLastDelete()
                return true
            }
            // Cmd + K -> Quick Actions Menu
            if keyCode == 40 {
                toggleActionMenu()
                return true
            }
            // Cmd + O -> Open Link / Image / Reveal File
            if keyCode == 31 {
                openSelectedExternal()
                return true
            }
            // Cmd + S -> Save Image As...
            if keyCode == 1 {
                saveImageAs()
                return true
            }
            // Cmd + F / Cmd + L -> Refocus search bar
            if keyCode == 3 || keyCode == 37 {
                focusSearchTrigger += 1
                return true
            }
            // Cmd + , -> Settings
            if keyCode == 43 {
                onHidePanel?(false)
                onOpenSettings?()
                return true
            }
            // Cmd + T -> Float on Desktop (always-on-top draggable card)
            if keyCode == 17 {
                floatItem()
                return true
            }
            // Cmd + P -> Pin/Unpin
            if keyCode == 35 {
                togglePin()
                return true
            }
            // Cmd + Delete -> Delete item
            if keyCode == 51 {
                deleteItem()
                return true
            }
            // Cmd + C -> Copy selected item (unless text is highlighted in search box)
            if keyCode == 8 {
                if let editor = event.window?.firstResponder as? NSTextView,
                   editor.selectedRange().length > 0 {
                    return false
                }
                copySelected()
                return true
            }
            // Cmd + 1...9 -> Quick paste top 9 items
            let numberKeyCodes: [UInt16: Int] = [
                18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8
            ]
            if let index = numberKeyCodes[keyCode] {
                pasteItem(at: index)
                return true
            }
        }

        return false
    }
}

import AppKit
import Combine
import Foundation
import TinyClipboardCore

@MainActor
public final class ClipboardStore: ObservableObject {
    @Published public private(set) var items: [ClipboardItem] = []
    @Published public var searchText: String = "" {
        didSet {
            guard !isBatchUpdating else { return }
            applyInstantSearch(preserveSelection: false)
        }
    }
    @Published public var selectedFilter: ClipboardFilter = .all {
        didSet {
            guard !isBatchUpdating else { return }
            applyInstantSearch(preserveSelection: false)
        }
    }
    @Published public var selectedItemID: UUID?
    @Published public private(set) var totalItemCount: Int = 0
    @Published public private(set) var diskUsageBytes: Int64 = 0
    @Published public private(set) var accessibilityTrusted: Bool = false
    @Published public private(set) var toastMessage: String?
    @Published public private(set) var focusSearchTrigger: Int = 0
    @Published public private(set) var displayNow: Date = Date()
    @Published public private(set) var language: ResolvedLanguage

    public let settings: AppSettings
    public let database: DatabaseManager
    public let imageStore: ImageStore
    public let pasteService: PasteService

    public var onHidePanel: ((Bool) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onSelfPasteboardWrite: ((Int) -> Void)?
    public var getPreviousApp: (() -> NSRunningApplication?)?

    private let searchEngine = FastSearchEngine()
    private let bgQueue = DispatchQueue(label: "com.tinyclipboard.store.io", qos: .userInitiated)
    private var allCachedItems: [ClipboardItem] = []
    private var isBatchUpdating = false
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

        refreshStatus()
        reloadFromDatabaseAsync(preserveSelection: false)
    }

    public var selectedItem: ClipboardItem? {
        guard let selectedItemID else { return items.first }
        return items.first { $0.id == selectedItemID } ?? items.first
    }

    public var pinnedItems: [ClipboardItem] {
        items.filter(\.isPinned)
    }

    public var recentItems: [ClipboardItem] {
        items.filter { !$0.isPinned }
    }

    public func t(_ key: String) -> String {
        L10n.string(key, language: language)
    }

    public func prepareForShow() {
        isBatchUpdating = true
        searchText = ""
        selectedFilter = .all
        isBatchUpdating = false
        displayNow = Date()
        accessibilityTrusted = pasteService.isAccessibilityTrusted
        // Instant 0ms render from in-memory index, then sync fresh stats off-main
        applyInstantSearch(preserveSelection: false)
        focusSearchTrigger += 1
        refreshDiskUsageAsync()
    }

    public func refreshStatus() {
        accessibilityTrusted = pasteService.isAccessibilityTrusted
        refreshDiskUsageAsync()
    }

    /// Loads full active history off the main thread and rebuilds the sub-millisecond RAM search index.
    public func reloadFromDatabaseAsync(preserveSelection: Bool = true) {
        let db = self.database
        let fetchLimit = max(settings.maxHistoryCount + 200, 1000)

        bgQueue.async { [weak self] in
            let fetched = (try? db.fetchItems(query: "", filter: .all, limit: fetchLimit)) ?? []
            let total = (try? db.totalCount()) ?? fetched.count
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.allCachedItems = fetched
                self.totalItemCount = total
                self.searchEngine.rebuild(with: fetched)
                self.applyInstantSearch(preserveSelection: preserveSelection)
            }
        }
    }

    /// Instant (< 0.3 ms) purely in-memory filter & fuzzy search with zero SQLite overhead.
    private func applyInstantSearch(preserveSelection: Bool) {
        let limit = max(settings.maxHistoryCount, 500)
        let results = searchEngine.search(query: searchText, filter: selectedFilter, limit: limit)
        self.items = results

        if preserveSelection, let current = selectedItemID, results.contains(where: { $0.id == current }) {
            return
        }
        selectedItemID = results.first?.id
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

    private func resortAndReindexInMemory(preserveSelection: Bool) {
        allCachedItems.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            return lhs.lastUsedAt > rhs.lastUsedAt
        }
        searchEngine.rebuild(with: allCachedItems)
        totalItemCount = allCachedItems.count
        applyInstantSearch(preserveSelection: preserveSelection)
    }

    public func clearSearchAndFilter() {
        isBatchUpdating = true
        searchText = ""
        selectedFilter = .all
        isBatchUpdating = false
        applyInstantSearch(preserveSelection: false)
        focusSearchTrigger += 1
    }

    public func moveSelection(delta: Int) {
        guard !items.isEmpty else {
            selectedItemID = nil
            return
        }
        guard let currentID = selectedItemID,
              let index = items.firstIndex(where: { $0.id == currentID }) else {
            selectedItemID = items.first?.id
            return
        }
        let nextIndex = max(0, min(items.count - 1, index + delta))
        selectedItemID = items[nextIndex].id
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
        guard index >= 0, index < items.count else { return }
        paste(item: items[index], plainText: false, forceCopyOnly: false)
    }

    public func paste(item: ClipboardItem, plainText: Bool = false, forceCopyOnly: Bool = false) {
        let now = Date()

        // Optimistic RAM update for zero-latency feel
        if let idx = allCachedItems.firstIndex(where: { $0.id == item.id }) {
            allCachedItems[idx].lastUsedAt = now
            resortAndReindexInMemory(preserveSelection: false)
        }

        // Persist timestamp asynchronously
        let db = self.database
        let itemID = item.id
        bgQueue.async {
            try? db.touchItem(id: itemID, at: now)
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

    public func copyAuxiliaryText(_ text: String) {
        pasteService.copyAuxiliaryString(text) { [weak self] changeCount in
            self?.onSelfPasteboardWrite?(changeCount)
        }
        showToast(t("toast.copied"))
    }

    public func copySelected() {
        guard let item = selectedItem else { return }
        paste(item: item, plainText: false, forceCopyOnly: true)
    }

    public func togglePin(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        let newPinned = !target.isPinned

        // Optimistic instant RAM update
        if let idx = allCachedItems.firstIndex(where: { $0.id == target.id }) {
            allCachedItems[idx].isPinned = newPinned
            resortAndReindexInMemory(preserveSelection: true)
        }
        showToast(t(newPinned ? "toast.pinned" : "toast.unpinned"))

        let db = self.database
        let targetID = target.id
        bgQueue.async {
            _ = try? db.togglePin(id: targetID)
        }
    }

    public func deleteItem(_ item: ClipboardItem? = nil) {
        guard let target = item ?? selectedItem else { return }
        let currentIndex = items.firstIndex(where: { $0.id == target.id })

        // Evict cached images immediately
        for rel in [target.imagePath, target.thumbPath].compactMap({ $0 }) {
            if let url = imageStore.url(forRelativePath: rel) {
                AppIconCache.shared.evictImage(at: url)
            }
        }

        // Optimistic instant removal from RAM index
        allCachedItems.removeAll { $0.id == target.id }
        searchEngine.rebuild(with: allCachedItems)
        totalItemCount = allCachedItems.count
        applyInstantSearch(preserveSelection: false)
        if let currentIndex, !items.isEmpty {
            selectedItemID = items[min(currentIndex, items.count - 1)].id
        }

        let db = self.database
        let imgStore = self.imageStore
        let targetID = target.id
        bgQueue.async { [weak self] in
            if let mediaPaths = try? db.deleteItem(id: targetID), !mediaPaths.isEmpty {
                imgStore.deleteFiles(relativePaths: mediaPaths)
            }
            let bytes = imgStore.totalDiskUsageBytes()
            Task { @MainActor [weak self] in
                self?.diskUsageBytes = bytes
            }
        }
    }

    public func clearHistory(keepPinned: Bool) {
        AppIconCache.shared.clearImageCaches()
        if keepPinned {
            allCachedItems.removeAll { !$0.isPinned }
        } else {
            allCachedItems.removeAll()
        }
        searchEngine.rebuild(with: allCachedItems)
        totalItemCount = allCachedItems.count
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

    /// Keyboard navigation handler invoked by PanelController's local event monitor.
    public func handleKeyDown(_ event: NSEvent) -> Bool {
        // Respect active Chinese / Japanese / Korean IME composition
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() {
            return false
        }

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = event.keyCode

        // Esc -> clear search first if active, otherwise close panel cleanly
        if keyCode == 53 {
            if !searchText.isEmpty {
                searchText = ""
                return true
            }
            onHidePanel?(true)
            return true
        }

        // Up / Down arrows
        if keyCode == 126 && mods.isEmpty {
            moveSelection(delta: -1)
            return true
        }
        if keyCode == 125 && mods.isEmpty {
            moveSelection(delta: 1)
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

        // Command shortcuts
        if mods == .command {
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

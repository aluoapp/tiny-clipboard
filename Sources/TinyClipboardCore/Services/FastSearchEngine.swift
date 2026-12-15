import Foundation

/// Ultra-fast in-memory search & fuzzy-ranking engine powered by contiguous UTF-8 byte scanning
/// and O(1)/O(N) incremental updates (no full rebuilds on copy, pin, touch, or delete).
/// Supports `@app` prefix filtering (e.g., `@chrome swift`) and ASCII shorthand fuzzy matching.
public final class FastSearchEngine {
    private struct Entry {
        var item: ClipboardItem
        let titleBytes: [UInt8]
        let textBytes: [UInt8]
        let sourceBytes: [UInt8]
        let filesBytes: [UInt8]
    }

    private var entries: [Entry] = []

    public init() {}

    public var count: Int { entries.count }

    public var allItems: [ClipboardItem] {
        entries.map(\.item)
    }

    /// Bulk-builds the index from pre-sorted items (pinned DESC, lastUsedAt DESC).
    public func rebuild(with items: [ClipboardItem]) {
        entries.removeAll(keepingCapacity: true)
        entries.reserveCapacity(items.count)
        for item in items {
            entries.append(makeEntry(for: item))
        }
    }

    /// Incrementally inserts or updates a single item without re-encoding all other items.
    public func upsert(_ item: ClipboardItem, maxUnpinned: Int? = nil) {
        if let idx = entries.firstIndex(where: { $0.item.id == item.id || $0.item.contentHash == item.contentHash }) {
            entries.remove(at: idx)
        }
        let newEntry = makeEntry(for: item)
        insertSorted(newEntry)

        if let maxUnpinned, maxUnpinned > 0 {
            var unpinnedSeen = 0
            entries.removeAll { entry in
                if entry.item.isPinned { return false }
                unpinnedSeen += 1
                return unpinnedSeen > maxUnpinned
            }
        }
    }

    /// Incrementally toggles pin state and repositions the single affected item.
    public func setPinned(id: UUID, isPinned: Bool) {
        guard let idx = entries.firstIndex(where: { $0.item.id == id }) else { return }
        var entry = entries.remove(at: idx)
        entry.item.isPinned = isPinned
        insertSorted(entry)
    }

    /// Incrementally updates `lastUsedAt` and bubbles the item up within its pin group.
    public func touch(id: UUID, at date: Date) {
        guard let idx = entries.firstIndex(where: { $0.item.id == id }) else { return }
        var entry = entries.remove(at: idx)
        entry.item.lastUsedAt = date
        insertSorted(entry)
    }

    /// Incrementally removes one item in O(N) pointer shift with zero re-encoding.
    public func remove(id: UUID) {
        entries.removeAll { $0.item.id == id }
    }

    /// Incrementally clears unpinned or all entries.
    public func clear(keepPinned: Bool) {
        if keepPinned {
            entries.removeAll { !$0.item.isPinned }
        } else {
            entries.removeAll(keepingCapacity: true)
        }
    }

    public func search(
        query: String = "",
        filter: ClipboardFilter = .all,
        limit: Int = 500
    ) -> [ClipboardItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // Fast path: no search query — entries are already maintained in exact sorted order
        if trimmed.isEmpty {
            if filter == .all {
                let count = min(limit, entries.count)
                var out: [ClipboardItem] = []
                out.reserveCapacity(count)
                for i in 0..<count {
                    out.append(entries[i].item)
                }
                return out
            }
            var out: [ClipboardItem] = []
            out.reserveCapacity(min(limit, entries.count))
            for entry in entries {
                if matchesFilter(entry.item, filter: filter) {
                    out.append(entry.item)
                    if out.count >= limit { break }
                }
            }
            return out
        }

        // Parse tokens; `@app` targets sourceApp specifically
        struct ParsedToken {
            let bytes: [UInt8]
            let sourceOnly: Bool
        }

        let tokens: [ParsedToken] = trimmed
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { rawSub in
                if rawSub.hasPrefix("@") {
                    let stripped = rawSub.dropFirst()
                    guard !stripped.isEmpty else { return nil }
                    return ParsedToken(bytes: Array(stripped.utf8), sourceOnly: true)
                }
                return ParsedToken(bytes: Array(rawSub.utf8), sourceOnly: false)
            }

        guard !tokens.isEmpty else {
            return search(query: "", filter: filter, limit: limit)
        }

        var scored: [(item: ClipboardItem, score: Int)] = []
        scored.reserveCapacity(64)

        for entry in entries {
            guard matchesFilter(entry.item, filter: filter) else { continue }
            var totalScore = 0
            var matchedAll = true

            for token in tokens {
                var tokenScore = 0
                if token.sourceOnly {
                    if hasPrefixBytes(entry.sourceBytes, prefix: token.bytes) {
                        tokenScore = 90
                    } else if containsBytes(entry.sourceBytes, needle: token.bytes) {
                        tokenScore = 65
                    } else if token.bytes.count >= 2 && token.bytes.count <= 16 && isPureASCII(token.bytes),
                              let fuzzyApp = fuzzyASCIIScore(needle: token.bytes, haystack: entry.sourceBytes) {
                        tokenScore = fuzzyApp
                    }
                } else {
                    if hasPrefixBytes(entry.titleBytes, prefix: token.bytes) {
                        tokenScore = 100
                    } else if containsBytes(entry.titleBytes, needle: token.bytes) {
                        tokenScore = 75
                    }

                    if tokenScore == 0, containsBytes(entry.textBytes, needle: token.bytes) {
                        tokenScore = 55
                    }

                    if tokenScore < 65, hasPrefixBytes(entry.sourceBytes, prefix: token.bytes) {
                        tokenScore = max(tokenScore, 65)
                    } else if tokenScore < 45, containsBytes(entry.sourceBytes, needle: token.bytes) {
                        tokenScore = max(tokenScore, 45)
                    }

                    if tokenScore == 0, !entry.filesBytes.isEmpty, containsBytes(entry.filesBytes, needle: token.bytes) {
                        tokenScore = 50
                    }

                    if tokenScore == 0, token.bytes.count >= 2, token.bytes.count <= 16, isPureASCII(token.bytes) {
                        if let fuzzy = fuzzyASCIIScore(needle: token.bytes, haystack: entry.titleBytes) {
                            tokenScore = fuzzy
                        } else if let fuzzyApp = fuzzyASCIIScore(needle: token.bytes, haystack: entry.sourceBytes) {
                            tokenScore = fuzzyApp
                        }
                    }
                }

                if tokenScore == 0 {
                    matchedAll = false
                    break
                }
                totalScore += tokenScore
            }

            if matchedAll {
                scored.append((entry.item, totalScore))
            }
        }

        scored.sort { lhs, rhs in
            if lhs.item.isPinned != rhs.item.isPinned {
                return lhs.item.isPinned && !rhs.item.isPinned
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.item.lastUsedAt > rhs.item.lastUsedAt
        }

        let count = min(limit, scored.count)
        var out: [ClipboardItem] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            out.append(scored[i].item)
        }
        return out
    }

    /// Returns case-insensitive substring ranges for highlighting matched query terms in UI.
    public static func matchRanges(in text: String, query: String) -> [Range<String.Index>] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .filter { !$0.hasPrefix("@") }
            .map(String.init)
        guard !tokens.isEmpty, !text.isEmpty else { return [] }

        var ranges: [Range<String.Index>] = []
        for token in tokens {
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let range = text.range(
                    of: token,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchStart..<text.endIndex
                  ) {
                ranges.append(range)
                searchStart = range.upperBound
                if ranges.count >= 16 { break }
            }
        }
        return ranges
    }

    // MARK: - Private Helpers

    private func makeEntry(for item: ClipboardItem) -> Entry {
        let titleBytes = Array(item.previewTitle.lowercased().utf8)
        let textBytes: [UInt8]
        if let raw = item.textContent {
            let slice = raw.count > 4096 ? String(raw.prefix(4096)) : raw
            textBytes = Array(slice.lowercased().utf8)
        } else {
            textBytes = []
        }
        let sourceBytes = item.sourceApp.map { Array($0.lowercased().utf8) } ?? []
        let filesBytes = item.fileURLs.isEmpty
            ? []
            : Array(item.fileURLs.joined(separator: "\n").lowercased().utf8)

        return Entry(
            item: item,
            titleBytes: titleBytes,
            textBytes: textBytes,
            sourceBytes: sourceBytes,
            filesBytes: filesBytes
        )
    }

    private func insertSorted(_ entry: Entry) {
        let insertIndex = entries.firstIndex { existing in
            if entry.item.isPinned != existing.item.isPinned {
                return entry.item.isPinned && !existing.item.isPinned
            }
            return entry.item.lastUsedAt >= existing.item.lastUsedAt
        } ?? entries.endIndex
        entries.insert(entry, at: insertIndex)
    }

    @inline(__always)
    private func matchesFilter(_ item: ClipboardItem, filter: ClipboardFilter) -> Bool {
        switch filter {
        case .all: return true
        case .pinned: return item.isPinned
        case .text: return item.type == .text
        case .link: return item.type == .link
        case .image: return item.type == .image
        case .file: return item.type == .file
        }
    }

    @inline(__always)
    private func hasPrefixBytes(_ haystack: [UInt8], prefix: [UInt8]) -> Bool {
        let pCount = prefix.count
        guard pCount > 0, haystack.count >= pCount else { return false }
        for i in 0..<pCount {
            if haystack[i] != prefix[i] { return false }
        }
        return true
    }

    @inline(__always)
    private func containsBytes(_ haystack: [UInt8], needle: [UInt8]) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return false }
        let first = needle[0]
        let lastStart = hCount - nCount
        return haystack.withUnsafeBufferPointer { hBuf in
            needle.withUnsafeBufferPointer { nBuf in
                guard let hPtr = hBuf.baseAddress, let nPtr = nBuf.baseAddress else { return false }
                var i = 0
                while i <= lastStart {
                    if hPtr[i] == first {
                        var j = 1
                        while j < nCount && hPtr[i + j] == nPtr[j] {
                            j += 1
                        }
                        if j == nCount { return true }
                    }
                    i += 1
                }
                return false
            }
        }
    }

    @inline(__always)
    private func isPureASCII(_ bytes: [UInt8]) -> Bool {
        for b in bytes {
            if b >= 0x80 { return false }
        }
        return true
    }

    @inline(__always)
    private func fuzzyASCIIScore(needle: [UInt8], haystack: [UInt8]) -> Int? {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return nil }
        return haystack.withUnsafeBufferPointer { hBuf in
            needle.withUnsafeBufferPointer { nBuf in
                guard let hPtr = hBuf.baseAddress, let nPtr = nBuf.baseAddress else { return nil }
                var ni = 0
                var hi = 0
                var consecutive = 0
                var bonus = 0
                var prevMatched = false
                while ni < nCount && hi < hCount {
                    if nPtr[ni] == hPtr[hi] {
                        if prevMatched {
                            consecutive += 1
                            bonus += consecutive * 3
                        } else {
                            consecutive = 1
                        }
                        prevMatched = true
                        ni += 1
                    } else {
                        prevMatched = false
                    }
                    hi += 1
                }
                guard ni == nCount else { return nil }
                return min(40, 15 + bonus)
            }
        }
    }
}

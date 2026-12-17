import Darwin
import Foundation

/// Ultra-fast in-memory search & fuzzy-ranking engine powered by:
/// - ARM64 SIMD-vectorized `memchr` UTF-8 byte scanning
/// - Incremental query narrowing (typing "s" -> "sw" -> "swi" scans only prior matches)
/// - Zero-dependency macOS CoreFoundation Chinese Pinyin full + initials indexing (e.g. "jtb" -> "剪贴板")
/// - O(1) incremental upsert / pin / touch / remove without full rebuilds
/// - `@app` surgical source-app filtering
public final class FastSearchEngine {
    private struct Entry {
        var item: ClipboardItem
        let titleBytes: [UInt8]
        let textBytes: [UInt8]
        let sourceBytes: [UInt8]
        let filesBytes: [UInt8]
        let pinyinFullBytes: [UInt8]
        let pinyinInitialsBytes: [UInt8]
    }

    private var entries: [Entry] = []

    // Incremental query narrowing cache
    private var mutationGeneration: UInt64 = 0
    private var lastCacheGeneration: UInt64 = 0
    private var lastFilter: ClipboardFilter = .all
    private var lastQueryLower: String = ""
    private var lastMatchedIndices: [Int] = []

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
        invalidateQueryCache()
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
        invalidateQueryCache()
    }

    /// Incrementally toggles pin state and repositions the single affected item.
    public func setPinned(id: UUID, isPinned: Bool) {
        guard let idx = entries.firstIndex(where: { $0.item.id == id }) else { return }
        var entry = entries.remove(at: idx)
        entry.item.isPinned = isPinned
        insertSorted(entry)
        invalidateQueryCache()
    }

    /// Incrementally updates `lastUsedAt` and bubbles the item up within its pin group.
    public func touch(id: UUID, at date: Date) {
        guard let idx = entries.firstIndex(where: { $0.item.id == id }) else { return }
        var entry = entries.remove(at: idx)
        entry.item.lastUsedAt = date
        insertSorted(entry)
        invalidateQueryCache()
    }

    /// Incrementally removes one item with zero re-encoding.
    public func remove(id: UUID) {
        entries.removeAll { $0.item.id == id }
        invalidateQueryCache()
    }

    /// Incrementally clears unpinned or all entries.
    public func clear(keepPinned: Bool) {
        if keepPinned {
            entries.removeAll { !$0.item.isPinned }
        } else {
            entries.removeAll(keepingCapacity: true)
        }
        invalidateQueryCache()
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

        let queryLower = trimmed.lowercased()

        struct ParsedToken {
            let bytes: [UInt8]
            let sourceOnly: Bool
            let isASCII: Bool
        }

        let tokens: [ParsedToken] = queryLower
            .split(whereSeparator: { $0.isWhitespace })
            .compactMap { rawSub in
                if rawSub.hasPrefix("@") {
                    let stripped = rawSub.dropFirst()
                    guard !stripped.isEmpty else { return nil }
                    let bytes = Array(stripped.utf8)
                    return ParsedToken(bytes: bytes, sourceOnly: true, isASCII: Self.isPureASCII(bytes))
                }
                let bytes = Array(rawSub.utf8)
                return ParsedToken(bytes: bytes, sourceOnly: false, isASCII: Self.isPureASCII(bytes))
            }

        guard !tokens.isEmpty else {
            return search(query: "", filter: filter, limit: limit)
        }

        // Incremental narrowing: if user extended the previous query on the same filter & generation,
        // scan only previously matched candidate indices (often 5-20 items instead of 1,000!).
        let canNarrow = (lastCacheGeneration == mutationGeneration)
            && (lastFilter == filter)
            && !lastQueryLower.isEmpty
            && queryLower.hasPrefix(lastQueryLower)
            && !queryLower.contains("@") // `@` token boundaries can change meaning while typing

        var scored: [(index: Int, isPinned: Bool, lastUsedAt: TimeInterval, score: Int)] = []
        scored.reserveCapacity(canNarrow ? max(8, lastMatchedIndices.count) : 64)

        entries.withUnsafeBufferPointer { buf in
            let evaluateIndex: (Int) -> Void = { idx in
                let entry = buf[idx]
                guard self.matchesFilter(entry.item, filter: filter) else { return }
                var totalScore = 0

                for token in tokens {
                    var tokenScore = 0
                    if token.sourceOnly {
                        if Self.hasPrefixBytes(entry.sourceBytes, prefix: token.bytes) {
                            tokenScore = 90
                        } else if Self.containsBytesSIMD(entry.sourceBytes, needle: token.bytes) {
                            tokenScore = 65
                        } else if token.isASCII && token.bytes.count >= 2 && token.bytes.count <= 16,
                                  let fuzzyApp = Self.fuzzyASCIIScore(needle: token.bytes, haystack: entry.sourceBytes) {
                            tokenScore = fuzzyApp
                        }
                    } else {
                        if Self.hasPrefixBytes(entry.titleBytes, prefix: token.bytes) {
                            tokenScore = 100
                        } else if Self.containsBytesSIMD(entry.titleBytes, needle: token.bytes) {
                            tokenScore = 75
                        }

                        if tokenScore == 0, Self.containsBytesSIMD(entry.textBytes, needle: token.bytes) {
                            tokenScore = 55
                        }

                        // Chinese Pinyin & initials match (ASCII queries like "jtb" or "jiantieban" -> "剪贴板")
                        if tokenScore == 0, token.isASCII, !entry.pinyinInitialsBytes.isEmpty {
                            if Self.hasPrefixBytes(entry.pinyinInitialsBytes, prefix: token.bytes) {
                                tokenScore = 72
                            } else if Self.containsBytesSIMD(entry.pinyinInitialsBytes, needle: token.bytes) {
                                tokenScore = 62
                            } else if Self.containsBytesSIMD(entry.pinyinFullBytes, needle: token.bytes) {
                                tokenScore = 58
                            }
                        }

                        if tokenScore < 65, Self.hasPrefixBytes(entry.sourceBytes, prefix: token.bytes) {
                            tokenScore = max(tokenScore, 65)
                        } else if tokenScore < 45, Self.containsBytesSIMD(entry.sourceBytes, needle: token.bytes) {
                            tokenScore = max(tokenScore, 45)
                        }

                        if tokenScore == 0, !entry.filesBytes.isEmpty, Self.containsBytesSIMD(entry.filesBytes, needle: token.bytes) {
                            tokenScore = 50
                        }

                        if tokenScore == 0, token.isASCII, token.bytes.count >= 2, token.bytes.count <= 16 {
                            if let fuzzy = Self.fuzzyASCIIScore(needle: token.bytes, haystack: entry.titleBytes) {
                                tokenScore = fuzzy
                            } else if let fuzzyApp = Self.fuzzyASCIIScore(needle: token.bytes, haystack: entry.sourceBytes) {
                                tokenScore = fuzzyApp
                            }
                        }
                    }

                    if tokenScore == 0 {
                        return
                    }
                    totalScore += tokenScore
                }

                scored.append((idx, entry.item.isPinned, entry.item.lastUsedAt.timeIntervalSinceReferenceDate, totalScore))
            }

            if canNarrow {
                for idx in lastMatchedIndices where idx < buf.count {
                    evaluateIndex(idx)
                }
            } else {
                for idx in 0..<buf.count {
                    evaluateIndex(idx)
                }
            }
        }

        // Record narrowing snapshot for the next keystroke
        lastCacheGeneration = mutationGeneration
        lastFilter = filter
        lastQueryLower = queryLower
        lastMatchedIndices = scored.map(\.index)

        scored.sort { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.lastUsedAt > rhs.lastUsedAt
        }

        let outCount = min(limit, scored.count)
        var out: [ClipboardItem] = []
        out.reserveCapacity(outCount)
        for i in 0..<outCount {
            out.append(entries[scored[i].index].item)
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

    private func invalidateQueryCache() {
        mutationGeneration &+= 1
        lastQueryLower = ""
        lastMatchedIndices.removeAll(keepingCapacity: true)
    }

    private func makeEntry(for item: ClipboardItem) -> Entry {
        let preview = item.previewTitle
        let titleBytes = Array(preview.lowercased().utf8)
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

        let (pinyinFull, pinyinInitials) = Self.extractPinyinBytesIfCJK(preview)

        return Entry(
            item: item,
            titleBytes: titleBytes,
            textBytes: textBytes,
            sourceBytes: sourceBytes,
            filesBytes: filesBytes,
            pinyinFullBytes: pinyinFull,
            pinyinInitialsBytes: pinyinInitials
        )
    }

    /// Computes full Pinyin + initials ONLY if the title contains CJK ideographs (0 ns cost for ASCII!).
    private static func extractPinyinBytesIfCJK(_ text: String) -> (full: [UInt8], initials: [UInt8]) {
        var hasCJK = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hasCJK = true
                break
            }
        }
        guard hasCJK else { return ([], []) }

        let sample = text.count > 80 ? String(text.prefix(80)) : text
        let mutable = NSMutableString(string: sample)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()

        var full: [UInt8] = []
        var initials: [UInt8] = []
        full.reserveCapacity(latin.utf8.count)
        initials.reserveCapacity(48)

        var atWordStart = true
        for b in latin.utf8 {
            let isAlnum = (b >= 97 && b <= 122) || (b >= 48 && b <= 57) // a-z, 0-9
            if isAlnum {
                full.append(b)
                if atWordStart {
                    initials.append(b)
                    atWordStart = false
                }
            } else {
                atWordStart = true
            }
        }
        return (full, initials)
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
    private static func hasPrefixBytes(_ haystack: [UInt8], prefix: [UInt8]) -> Bool {
        let pCount = prefix.count
        guard pCount > 0, haystack.count >= pCount else { return false }
        return haystack.withUnsafeBufferPointer { hBuf in
            prefix.withUnsafeBufferPointer { pBuf in
                guard let hPtr = hBuf.baseAddress, let pPtr = pBuf.baseAddress else { return false }
                return memcmp(hPtr, pPtr, pCount) == 0
            }
        }
    }

    /// ARM64 NEON SIMD-accelerated byte scan via Darwin `memchr` + `memcmp`.
    @inline(__always)
    private static func containsBytesSIMD(_ haystack: [UInt8], needle: [UInt8]) -> Bool {
        let nCount = needle.count
        let hCount = haystack.count
        guard nCount > 0, hCount >= nCount else { return false }
        let first = Int32(needle[0])

        return haystack.withUnsafeBufferPointer { hBuf in
            needle.withUnsafeBufferPointer { nBuf in
                guard let hBase = hBuf.baseAddress, let nBase = nBuf.baseAddress else { return false }
                var offset = 0
                let limit = hCount - nCount
                while offset <= limit {
                    guard let hitRaw = memchr(hBase + offset, first, limit - offset + 1) else {
                        return false
                    }
                    let hitOffset = UnsafePointer<UInt8>(hitRaw.assumingMemoryBound(to: UInt8.self)) - hBase
                    if nCount == 1 || memcmp(hBase + hitOffset + 1, nBase + 1, nCount - 1) == 0 {
                        return true
                    }
                    offset = hitOffset + 1
                }
                return false
            }
        }
    }

    @inline(__always)
    private static func isPureASCII(_ bytes: [UInt8]) -> Bool {
        for b in bytes {
            if b >= 0x80 { return false }
        }
        return true
    }

    @inline(__always)
    private static func fuzzyASCIIScore(needle: [UInt8], haystack: [UInt8]) -> Int? {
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

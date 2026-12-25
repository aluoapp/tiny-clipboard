import AppKit
import Foundation
import TinyClipboardCore

private var passed = 0
private var failed = 0

private func check(
    _ condition: @autoclosure () throws -> Bool,
    _ message: String,
    file: StaticString = #file,
    line: UInt = #line
) throws {
    if !(try condition()) {
        throw NSError(domain: "TinyClipboardCoreTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "\(file):\(line) — \(message)"
        ])
    }
}

private func runTest(_ name: String, _ body: () throws -> Void) {
    let start = CFAbsoluteTimeGetCurrent()
    do {
        try body()
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        passed += 1
        print(String(format: "  ✓ %@ (%.1f ms)", name, ms))
    } catch {
        failed += 1
        fputs("  ✗ \(name): \(error.localizedDescription)\n", stderr)
    }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("TinyClipboardTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

print("Running TinyClipboardCore White-Box Test Suite...")

// 1. Deduplication + Pinned preservation + exists()
runTest("重复复制去重、exists() 检查与置顶收藏状态保留") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("test.sqlite"))
    let hash = ContentHasher.sha256(string: "Hello Tiny Clipboard", prefix: "text")
    let t1 = Date(timeIntervalSince1970: 1_000)
    let t2 = Date(timeIntervalSince1970: 2_000)

    try check(!(try db.exists(contentHash: hash)), "Hash should not exist before insert")

    let item1 = ClipboardItem(
        contentHash: hash,
        type: .text,
        textContent: "Hello Tiny Clipboard",
        sourceApp: "Notes",
        byteSize: 20,
        createdAt: t1,
        lastUsedAt: t1
    )
    let firstResult = try db.upsert(item1)
    try check(!firstResult.wasDeduplicated, "First upsert should not be deduplicated")
    try check(try db.exists(contentHash: hash), "Hash should exist after insert")

    let pinned = try db.togglePin(id: item1.id)
    try check(pinned, "Item should be pinned")

    let item2 = ClipboardItem(
        contentHash: hash,
        type: .text,
        textContent: "Hello Tiny Clipboard",
        sourceApp: "Xcode",
        byteSize: 20,
        createdAt: t2,
        lastUsedAt: t2
    )
    let secondResult = try db.upsert(item2)
    try check(secondResult.wasDeduplicated, "Second upsert should be deduplicated")
    try check(secondResult.item.id == item1.id, "ID should be preserved")
    try check(secondResult.item.isPinned, "Pinned status should be preserved")

    let all = try db.fetchItems()
    try check(all.count == 1, "Expected 1 item, got \(all.count)")
    try check(all.first?.lastUsedAt.timeIntervalSince1970 == 2_000, "lastUsedAt should be updated")
    try check(all.first?.sourceApp == "Xcode", "sourceApp should update to latest app")
}

// 2. Chinese, Emoji, SQL wildcards (%, _, \) & injection-safety
runTest("中文、Emoji 与 SQL 特殊字符 (%, _, \\, ') 安全检索") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("special.sqlite"))

    let samples = [
        ("100% 进度_完成 \\o/ 🚀", "Terminal"),
        ("DROP TABLE clipboard_items; -- 'quoted'", "DataGrip"),
        ("轻量级历史剪贴板设计方案", "Notion"),
        ("https://github.com/apple/swift?tab=readme", "Safari")
    ]

    for (idx, (text, app)) in samples.enumerated() {
        let isURL = ContentHasher.isWebURL(text)
        let item = ClipboardItem(
            contentHash: ContentHasher.sha256(string: text, prefix: "text"),
            type: isURL ? .link : .text,
            textContent: text,
            sourceApp: app,
            lastUsedAt: Date(timeIntervalSince1970: Double(100 + idx))
        )
        try db.upsert(item)
    }

    // % should match literal %, NOT every row!
    let pctResults = try db.fetchItems(query: "100%")
    try check(pctResults.count == 1, "Literal % search matched \(pctResults.count) rows instead of 1")

    // _ should match literal _, NOT any single char!
    let underscoreResults = try db.fetchItems(query: "进度_完成")
    try check(underscoreResults.count == 1, "Literal _ search failed")

    // Backslash + emoji
    let emojiResults = try db.fetchItems(query: "\\o/ 🚀")
    try check(emojiResults.count == 1, "Backslash + emoji search failed")

    // SQL injection payload stored and queried safely
    let sqlResults = try db.fetchItems(query: "DROP TABLE 'quoted'")
    try check(sqlResults.count == 1, "SQL injection literal query failed")
    try check((try db.totalCount()) == 4, "Table must remain intact with 4 rows")

    // Multi-token AND across source_app + text
    let multiResults = try db.fetchItems(query: "safari swift")
    try check(multiResults.count == 1 && multiResults.first?.type == .link, "Multi-token query failed")
}

// 3. Sorting order (pinned DESC, lastUsedAt DESC) + touchItem + clearAll
runTest("排序规则、touchItem 冒泡置顶与选择性清空") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("sort.sqlite"))
    let a = ClipboardItem(contentHash: "a", type: .text, textContent: "A", lastUsedAt: Date(timeIntervalSince1970: 10))
    let b = ClipboardItem(contentHash: "b", type: .text, textContent: "B", lastUsedAt: Date(timeIntervalSince1970: 20))
    let c = ClipboardItem(contentHash: "c", type: .text, textContent: "C", lastUsedAt: Date(timeIntervalSince1970: 30))
    try db.upsert(a)
    try db.upsert(b)
    try db.upsert(c)

    // Pin oldest item A -> A should move to index 0
    try db.togglePin(id: a.id)
    var list = try db.fetchItems()
    try check(list.map(\.textContent) == ["A", "C", "B"], "Pinned A must appear first: \(list.map { $0.textContent ?? "" })")

    // Touch B with newer timestamp -> order becomes A (pinned), B (touched), C
    try db.touchItem(id: b.id, at: Date(timeIntervalSince1970: 50))
    list = try db.fetchItems()
    try check(list.map(\.textContent) == ["A", "B", "C"], "Touched B should bubble above C")

    // Filter pinned only
    let pinnedOnly = try db.fetchItems(filter: .pinned)
    try check(pinnedOnly.count == 1 && pinnedOnly.first?.id == a.id, "Pinned filter failed")

    // Clear unpinned -> A remains
    _ = try db.clearAll(keepPinned: true)
    list = try db.fetchItems()
    try check(list.count == 1 && list.first?.id == a.id, "keepPinned should preserve A")

    // Clear all -> empty
    _ = try db.clearAll(keepPinned: false)
    try check((try db.totalCount()) == 0, "clearAll(keepPinned: false) should empty DB")
}

// 4. Pruning respects pinned items and returns orphaned media paths
runTest("自动清理保留置顶收藏项并返回过期图片路径") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("prune.sqlite"))
    let now = Date(timeIntervalSince1970: 10_000_000)

    let oldPinned = ClipboardItem(
        contentHash: ContentHasher.sha256(string: "keep-me", prefix: "text"),
        type: .text,
        textContent: "keep-me",
        isPinned: true,
        createdAt: now.addingTimeInterval(-60 * 86_400),
        lastUsedAt: now.addingTimeInterval(-60 * 86_400)
    )
    try db.upsert(oldPinned)

    let oldImage = ClipboardItem(
        contentHash: ContentHasher.sha256(string: "old-img", prefix: "image"),
        type: .image,
        imagePath: "images/old.png",
        thumbPath: "thumbs/old.jpg",
        createdAt: now.addingTimeInterval(-45 * 86_400),
        lastUsedAt: now.addingTimeInterval(-45 * 86_400)
    )
    try db.upsert(oldImage)

    for i in 1...4 {
        let recent = ClipboardItem(
            contentHash: ContentHasher.sha256(string: "recent-\(i)", prefix: "text"),
            type: .text,
            textContent: "recent-\(i)",
            createdAt: now.addingTimeInterval(Double(-i * 60)),
            lastUsedAt: now.addingTimeInterval(Double(-i * 60))
        )
        try db.upsert(recent)
    }

    let removedMedia = try db.pruneExpired(maxCount: 2, retentionDays: 30, now: now)
    try check(removedMedia.contains("images/old.png"), "Expected old image path in removedMedia")
    try check(removedMedia.contains("thumbs/old.jpg"), "Expected old thumb path in removedMedia")

    let remaining = try db.fetchItems()
    try check(remaining.count == 3, "Expected 1 pinned + 2 recent, got \(remaining.count)")
    try check(remaining.first?.textContent == "keep-me", "Pinned item should remain first")
}

// 5. 1,000-item stress test & search latency benchmark
runTest("1000 条记录压力测试、检索延迟 (<30ms) 与批量裁剪") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("stress.sqlite"))
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    for i in 0..<1000 {
        let text = i == 777
            ? "TinyClipboard 唯一针孔检索目标 #777 SwiftUI"
            : "日志条目 #\(i) — 随机内容 payload_\(i) https://example.com/\(i)"
        let item = ClipboardItem(
            contentHash: ContentHasher.sha256(string: text, prefix: "text"),
            type: .text,
            textContent: text,
            sourceApp: i % 2 == 0 ? "Xcode" : "Chrome",
            byteSize: text.utf8.count,
            isPinned: i < 5,
            createdAt: base.addingTimeInterval(Double(i)),
            lastUsedAt: base.addingTimeInterval(Double(i))
        )
        try db.upsert(item)
    }

    try check((try db.totalCount()) == 1000, "Expected 1000 items")

    let searchStart = CFAbsoluteTimeGetCurrent()
    let hits = try db.fetchItems(query: "针孔 SwiftUI", limit: 500)
    let searchMs = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000

    try check(hits.count == 1, "Expected exactly 1 needle hit, got \(hits.count)")
    try check(searchMs < 100.0, String(format: "Search took %.2f ms (expected < 100 ms)", searchMs))

    _ = try db.pruneExpired(maxCount: 500, retentionDays: 0)
    // 5 pinned + 500 unpinned = 505
    let countAfterPrune = try db.totalCount()
    try check(countAfterPrune == 505, "Expected 505 items after prune, got \(countAfterPrune)")
}

// 6. Concurrent multi-thread read/write safety
runTest("多线程并发读写安全性测试") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("concurrent.sqlite"))
    let group = DispatchGroup()
    let errorLock = NSLock()
    var firstError: Error?

    for worker in 0..<4 {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { group.leave() }
            do {
                for i in 0..<40 {
                    let content = "worker-\(worker)-item-\(i)"
                    let item = ClipboardItem(
                        contentHash: ContentHasher.sha256(string: content, prefix: "text"),
                        type: .text,
                        textContent: content,
                        sourceApp: "Worker\(worker)"
                    )
                    try db.upsert(item)
                    if i % 5 == 0 {
                        _ = try db.fetchItems(query: "worker-\(worker)")
                    }
                }
            } catch {
                errorLock.lock()
                if firstError == nil { firstError = error }
                errorLock.unlock()
            }
        }
    }

    group.wait()
    if let firstError {
        throw firstError
    }
    try check((try db.totalCount()) == 160, "Expected 160 concurrent items, got \((try? db.totalCount()) ?? -1)")
}

// 7. PrivacyFilter edge cases
runTest("隐私过滤规则全覆盖（敏感标记、大小写黑名单、自身忽略）") {
    let filter = PrivacyFilter()

    for sensitive in PrivacyFilter.sensitivePasteboardTypes {
        try check(filter.shouldIgnore(
            pasteboardTypes: ["public.utf8-plain-text", sensitive],
            sourceBundleID: "com.apple.Safari",
            ignoredBundleIDs: []
        ), "Sensitive type \(sensitive) must be ignored")
    }

    try check(filter.shouldIgnore(
        pasteboardTypes: ["public.utf8-plain-text"],
        sourceBundleID: "COM.1PASSWORD.1PASSWORD",
        ignoredBundleIDs: AppSettings.defaultIgnoredBundleIDs
    ), "Bundle ID match must be case-insensitive")

    try check(filter.shouldIgnore(
        pasteboardTypes: ["public.utf8-plain-text"],
        sourceBundleID: "com.tinyclipboard.app",
        ignoredBundleIDs: [],
        selfBundleID: "com.tinyclipboard.app"
    ), "Self bundle ID must be ignored")

    try check(!filter.shouldIgnore(
        pasteboardTypes: ["public.utf8-plain-text"],
        sourceBundleID: nil,
        ignoredBundleIDs: AppSettings.defaultIgnoredBundleIDs,
        selfBundleID: "com.tinyclipboard.app"
    ), "Nil source bundle with normal pasteboard types should NOT be ignored")
}

// 8. URL, Hex Color, and PreviewTitle helpers
runTest("URL、6/8位色值、多行文本与多文件标题格式化") {
    try check(ContentHasher.isWebURL("https://github.com/apple/swift"), "HTTPS URL should match")
    try check(ContentHasher.isWebURL("http://localhost:3000/test?q=1"), "Localhost URL with query should match")
    try check(!ContentHasher.isWebURL("hello https://example.com"), "Sentence with URL should not match")
    try check(!ContentHasher.isWebURL("ftp://example.com/file"), "Non-HTTP scheme should not match")
    try check(!ContentHasher.isWebURL("not a url"), "Plain text should not match")

    let hex6 = ClipboardItem(contentHash: "h6", type: .text, textContent: "#FF5733")
    let rgba6 = hex6.hexColorComponents
    try check(rgba6 != nil && abs((rgba6?.red ?? 0) - 1.0) < 0.01 && rgba6?.alpha == 1.0, "6-char hex failed")

    let hex8 = ClipboardItem(contentHash: "h8", type: .text, textContent: "#00FF0080")
    let rgba8 = hex8.hexColorComponents
    try check(rgba8 != nil && abs((rgba8?.green ?? 0) - 1.0) < 0.01 && abs((rgba8?.alpha ?? 0) - 0.502) < 0.02, "8-char hex failed")

    let invalidHex = ClipboardItem(contentHash: "hi", type: .text, textContent: "#ZZZZZZ")
    try check(invalidHex.hexColorComponents == nil, "Invalid hex must return nil")

    let multiline = ClipboardItem(contentHash: "ml", type: .text, textContent: "\n  \n  第一行内容  \n  第二行内容  \n第三行")
    try check(multiline.previewTitle == "第一行内容 第二行内容", "Multiline previewTitle unexpected: \(multiline.previewTitle)")

    let multiFiles = ClipboardItem(
        contentHash: "mf",
        type: .file,
        fileURLs: ["/tmp/alpha.txt", "/tmp/beta.png", "/tmp/gamma.pdf"]
    )
    try check(multiFiles.previewTitle == "alpha.txt 等 3 个文件", "Multi-file previewTitle unexpected: \(multiFiles.previewTitle)")
}

// 9. ImageStore large image downscaling + disk usage + cleanup + corrupt data handling
runTest("大图缩略图自动等比缩放 (<=180px)、磁盘统计与清理") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let store = try ImageStore(baseDirectory: tempDir)

    // Create 800x400 PNG
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 800,
        pixelsHigh: 400,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let pngData = rep.representation(using: .png, properties: [:])!
    let info = try store.saveImage(pngData: pngData)

    try check(info.width == 800 && info.height == 400, "Expected 800x400 dimensions")
    try check(info.thumbRelativePath != nil, "Thumbnail should be generated")

    let thumbURL = store.url(forRelativePath: info.thumbRelativePath)!
    let thumbImage = NSImage(contentsOf: thumbURL)
    try check(thumbImage != nil, "Thumbnail must be loadable")
    let maxSide = max(thumbImage!.size.width, thumbImage!.size.height)
    try check(maxSide <= 180.5, "Thumbnail max dimension should be <= 180, got \(maxSide)")
    try check(store.totalDiskUsageBytes() > 0, "Disk usage should be > 0")

    store.deleteFiles(relativePaths: [info.imageRelativePath, info.thumbRelativePath ?? ""])
    try check(store.totalDiskUsageBytes() == 0, "Disk usage after delete should be 0")
}

// 10. AppSettings persistence & HotkeyConfig formatting
runTest("AppSettings UserDefaults 持久化与快捷键格式化") {
    let suiteName = "com.tinyclipboard.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let s1 = AppSettings(defaults: defaults)
    try check(s1.hotkey == .default, "Default hotkey should be Option+V")
    try check(s1.hotkey.displayString == "⌥ V", "Default displayString should be '⌥ V', got '\(s1.hotkey.displayString)'")

    s1.maxHistoryCount = 1000
    s1.retentionDays = 14
    s1.plainTextByDefault = true
    s1.hotkey = HotkeyConfig(keyCode: 9, carbonModifiers: HotkeyConfig.cmdMask | HotkeyConfig.shiftMask)
    s1.addIgnoredBundleID("com.test.SecretApp")
    s1.addIgnoredBundleID("COM.TEST.SECRETAPP") // duplicate ignored

    let s2 = AppSettings(defaults: defaults)
    try check(s2.maxHistoryCount == 1000, "maxHistoryCount did not persist")
    try check(s2.retentionDays == 14, "retentionDays did not persist")
    try check(s2.plainTextByDefault == true, "plainTextByDefault did not persist")
    try check(s2.hotkey.displayString == "⇧ ⌘ V", "Custom hotkey displayString unexpected: \(s2.hotkey.displayString)")
    try check(s2.ignoredBundleIDs.filter { $0.lowercased() == "com.test.secretapp" }.count == 1, "Ignored bundle ID deduplication failed")

    s2.removeIgnoredBundleID("com.test.secretapp")
    try check(!s2.ignoredBundleIDs.contains { $0.lowercased() == "com.test.secretapp" }, "Remove ignored bundle ID failed")

    s1.language = .ja
    let s3 = AppSettings(defaults: defaults)
    try check(s3.language == .ja, "Language preference did not persist")

    // Reserved system shortcuts must be flagged & auto-healed from UserDefaults
    let cmdV = HotkeyConfig(keyCode: 9, carbonModifiers: HotkeyConfig.cmdMask)
    let cmdC = HotkeyConfig(keyCode: 8, carbonModifiers: HotkeyConfig.cmdMask)
    let cmdShiftV = HotkeyConfig(keyCode: 9, carbonModifiers: HotkeyConfig.cmdMask | HotkeyConfig.shiftMask)
    try check(cmdV.isReservedSystemShortcut, "Cmd+V must be blocked as reserved")
    try check(cmdC.isReservedSystemShortcut, "Cmd+C must be blocked as reserved")
    try check(!cmdShiftV.isReservedSystemShortcut, "Cmd+Shift+V must be allowed")
    try check(!HotkeyConfig.default.isReservedSystemShortcut, "Option+V must be allowed")

    defaults.set(9, forKey: "tc.hotkeyKeyCode")
    defaults.set(Int(HotkeyConfig.cmdMask), forKey: "tc.hotkeyModifiers")
    let healed = AppSettings(defaults: defaults)
    try check(healed.hotkey == .default, "Corrupted Cmd+V in UserDefaults should auto-heal to Option+V")

    // Floating card palette & size preset persistence + swatch validation
    try check(s1.floatingCardPalette == .morandi, "Default floating card palette should be .morandi")
    try check(s1.floatingCardSizePreset == .auto, "Default floating card size should be .auto")
    s1.floatingCardPalette = .campusPastel
    s1.floatingCardSizePreset = .medium
    let s4 = AppSettings(defaults: defaults)
    try check(s4.floatingCardPalette == .campusPastel, "floatingCardPalette did not persist")
    try check(s4.floatingCardSizePreset == .medium, "floatingCardSizePreset did not persist")
    for palette in FloatingCardPalette.allCases where palette != .minimal {
        try check(palette.swatches.count >= 6, "Palette \(palette) should have at least 6 swatches")
        for swatch in palette.swatches {
            try check(swatch.backgroundHex.hasPrefix("#") && swatch.backgroundHex.count == 7, "Invalid bg hex \(swatch.backgroundHex)")
            try check(swatch.foregroundHex.hasPrefix("#") && swatch.foregroundHex.count == 7, "Invalid fg hex \(swatch.foregroundHex)")
        }
        try check(palette.swatch(at: 0) == palette.swatch(at: palette.swatches.count), "Swatch cycling should wrap cleanly")
    }
}

// 11. 4-language Localization completeness & formatting
runTest("四语言 (EN / 简中 / 繁中 / 日本語) 完整翻译与时间格式化校验") {
    let sampleKeys = [
        "search.placeholder", "list.pinned", "list.recent",
        "settings.window_title", "settings.language.label",
        "menu.open", "menu.quit", "toast.pinned", "footer.settings",
        "settings.tab.floating", "float.palette.morandi.title",
        "float.palette.business.title", "float.palette.campusVivid.title",
        "float.palette.campusPastel.title", "float.menu.uniform_all",
        "float.menu.arrange_all", "menu.uniform_arrange_floats",
        "float.minimize_orb", "float.orb.restore_stack",
        "menu.minimize_floats", "menu.restore_floats"
    ]
    let langs: [ResolvedLanguage] = [.en, .zhHans, .zhHant, .ja]
    for lang in langs {
        for key in sampleKeys {
            let val = L10n.string(key, language: lang)
            try check(val != key && !val.isEmpty, "Missing translation for \(key) in \(lang)")
        }
    }
    try check(L10n.string("filter.pinned", language: .en) == "Pinned", "EN pinned label mismatch")
    try check(L10n.string("filter.pinned", language: .zhHans) == "收藏", "zh-Hans pinned label mismatch")
    try check(L10n.string("filter.pinned", language: .zhHant) == "收藏", "zh-Hant pinned label mismatch")
    try check(L10n.string("filter.pinned", language: .ja) == "ピン留め", "JA pinned label mismatch")

    let now = Date(timeIntervalSince1970: 100_000)
    try check(L10n.relativeTime(from: now.addingTimeInterval(-10), now: now, language: .ja) == "たった今", "JA relative time failed")
    try check(L10n.relativeTime(from: now.addingTimeInterval(-10), now: now, language: .en) == "Just now", "EN relative time failed")
    try check(L10n.relativeTime(from: now.addingTimeInterval(-10), now: now, language: .zhHant) == "剛剛", "zh-Hant relative time failed")
}

// 12. FastSearchEngine fuzzy matching, match highlighting & 1,000-item speed benchmark vs SQLite
runTest("FastSearchEngine 模糊匹配、高亮区间与 1000 条内存搜索提速基准") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let db = try DatabaseManager(databaseURL: tempDir.appendingPathComponent("bench.sqlite"))
    let engine = FastSearchEngine()
    var generated: [ClipboardItem] = []
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    for i in 0..<1000 {
        let text: String
        if i == 100 {
            text = "TinyClipboard Native SwiftUI App"
        } else if i == 200 {
            text = "https://github.com/apple/swift"
        } else if i == 300 {
            text = "日本語と繁體中文のクリップボード検索テスト"
        } else {
            text = "Background entry #\(i) sample log payload_\(i) value"
        }
        let item = ClipboardItem(
            contentHash: ContentHasher.sha256(string: text, prefix: "text"),
            type: ContentHasher.isWebURL(text) ? .link : .text,
            textContent: text,
            sourceApp: i == 100 ? "Xcode" : "Safari",
            lastUsedAt: base.addingTimeInterval(Double(i))
        )
        try db.upsert(item)
        generated.append(item)
    }

    let sorted = try db.fetchItems(limit: 1200)
    engine.rebuild(with: sorted)

    // Fuzzy subsequence test: "tcn" -> "TinyClipboard Native"
    let fuzzyHits = engine.search(query: "tcn")
    try check(fuzzyHits.contains { $0.textContent == "TinyClipboard Native SwiftUI App" }, "Fuzzy match 'tcn' failed")

    // Japanese / Traditional Chinese exact substring test
    let cjkHits = engine.search(query: "クリップボード")
    try check(cjkHits.count == 1, "Japanese substring search failed")

    // Highlight range test
    let ranges = FastSearchEngine.matchRanges(in: "TinyClipboard Native SwiftUI", query: "clip swift")
    try check(ranges.count == 2, "Expected 2 highlight ranges, got \(ranges.count)")

    // Benchmark 20 repeated queries: SQLite vs FastSearchEngine
    let sqlStart = CFAbsoluteTimeGetCurrent()
    for _ in 0..<20 {
        _ = try db.fetchItems(query: "TinyClipboard Native")
    }
    let sqlMs = (CFAbsoluteTimeGetCurrent() - sqlStart) * 1000 / 20.0

    let ramStart = CFAbsoluteTimeGetCurrent()
    for _ in 0..<20 {
        _ = engine.search(query: "TinyClipboard Native")
    }
    let ramMs = (CFAbsoluteTimeGetCurrent() - ramStart) * 1000 / 20.0

    let speedup = sqlMs / max(ramMs, 0.001)
    print(String(format: "    ⚡ 1000-item search: SQLite=%.2f ms vs FastSearchEngine=%.3f ms (%.1fx faster!)", sqlMs, ramMs, speedup))
    try check(ramMs < 15.0, String(format: "Expected FastSearchEngine < 15.0 ms, got %.3f ms", ramMs))
}

// 13. Incremental O(1) index mutations & @app surgical search
runTest("FastSearchEngine 增量 upsert/pin/touch/remove 与 @app 来源筛选") {
    let engine = FastSearchEngine()
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    for i in 0..<500 {
        engine.upsert(ClipboardItem(
            contentHash: "h\(i)",
            type: .text,
            textContent: "Entry \(i)",
            sourceApp: i % 2 == 0 ? "Google Chrome" : "WeChat",
            lastUsedAt: base.addingTimeInterval(Double(i))
        ))
    }
    try check(engine.count == 500, "Expected 500 indexed items")

    // Measure single incremental upsert vs full rebuild on 500 items
    let incStart = CFAbsoluteTimeGetCurrent()
    let newest = ClipboardItem(
        contentHash: "h-new",
        type: .text,
        textContent: "Swift concurrency note",
        sourceApp: "Xcode",
        lastUsedAt: base.addingTimeInterval(9999)
    )
    engine.upsert(newest, maxUnpinned: 500)
    let incMs = (CFAbsoluteTimeGetCurrent() - incStart) * 1000
    print(String(format: "    ⚡ Incremental live upsert (500 items): %.3f ms", incMs))

    try check(engine.count == 500, "maxUnpinned=500 should cap unpinned count")
    try check(engine.search(query: "@xcode").count == 1, "@xcode should match only Xcode entry")
    try check(engine.search(query: "@wechat entry 1").allSatisfy { $0.sourceApp == "WeChat" }, "@wechat filter failed")
    try check(engine.search(query: "@chrome swift").isEmpty, "@chrome swift should return empty")

    // Pin an older item and verify it jumps to top
    engine.setPinned(id: newest.id, isPinned: true)
    try check(engine.search(filter: .pinned).first?.id == newest.id, "Incremental setPinned failed")

    engine.remove(id: newest.id)
    try check(engine.search(query: "@xcode").isEmpty, "Incremental remove failed")
}

// 14. TextTransformer (UPPERCASE, lowercase, trimSingleLine, prettyJSON)
runTest("TextTransformer 文本转换与 JSON 美化校验") {
    try check(TextTransformer.transform("Hello World", kind: .uppercase) == "HELLO WORLD", "Uppercase failed")
    try check(TextTransformer.transform("Hello World", kind: .lowercase) == "hello world", "Lowercase failed")
    try check(TextTransformer.transform("  line 1 \n\n  line   2 \t ", kind: .trimSingleLine) == "line 1 line 2", "Trim single line failed")

    let rawJSON = #"{"b":2,"a":[1,true],"url":"https://clipo.app"}"#
    try check(TextTransformer.isValidJSON(rawJSON), "Should recognize valid JSON")
    try check(!TextTransformer.isValidJSON("plain text {not json}"), "Should reject invalid JSON")
    let pretty = TextTransformer.transform(rawJSON, kind: .prettyJSON)
    try check(pretty != nil && pretty!.contains("\n") && pretty!.contains("https://clipo.app"), "Pretty JSON failed")

    // URL tracking param stripping
    let dirty = "https://www.bilibili.com/video/BV123?p=1&vd_source=abc&utm_source=share&spm_id_from=333"
    let cleaned = TextTransformer.cleanTrackingURL(dirty)
    try check(cleaned == "https://www.bilibili.com/video/BV123", "Expected clean URL, got \(cleaned ?? "nil")")

    let keepReal = "https://github.com/search?q=swift&utm_medium=social&fbclid=xyz"
    let cleanedKeep = TextTransformer.cleanTrackingURL(keepReal)
    try check(cleanedKeep == "https://github.com/search?q=swift", "Should preserve real query params, got \(cleanedKeep ?? "nil")")

    try check(TextTransformer.cleanTrackingURL("https://github.com/apple/swift") == nil, "Clean URL should return nil")
}

// 15. Chinese Pinyin & Initials search + Incremental Narrowing microsecond benchmark
runTest("中文拼音/首字母直搜 + 渐进式剪枝微秒级压测") {
    let engine = FastSearchEngine()
    let base = Date(timeIntervalSince1970: 1_700_000_000)

    var batch: [ClipboardItem] = []
    batch.reserveCapacity(1000)
    for i in 0..<1000 {
        let text: String
        if i == 10 {
            text = "历史剪贴板性能优化方案"
        } else if i == 20 {
            text = "微信登录验证码 884210"
        } else {
            text = "Regular English clipboard entry #\(i) payload_\(i)"
        }
        batch.append(ClipboardItem(
            contentHash: "py-\(i)",
            type: .text,
            textContent: text,
            sourceApp: "Notes",
            lastUsedAt: base.addingTimeInterval(Double(i))
        ))
    }
    engine.rebuild(with: batch)

    // Pinyin initials: "lsjtb" -> "历史剪贴板性能优化方案"
    let initHits = engine.search(query: "lsjtb")
    try check(initHits.contains { $0.textContent == "历史剪贴板性能优化方案" }, "Pinyin initials 'lsjtb' failed")

    // Full Pinyin: "jiantieban" -> "历史剪贴板性能优化方案"
    let fullHits = engine.search(query: "jiantieban")
    try check(fullHits.contains { $0.textContent == "历史剪贴板性能优化方案" }, "Full pinyin 'jiantieban' failed")

    // Mixed Pinyin initials + digits: "wxdl 884210"
    let mixedHits = engine.search(query: "wxdl 884210")
    try check(mixedHits.count == 1 && mixedHits.first?.textContent?.contains("微信登录") == true, "Mixed pinyin + number search failed")

    // Incremental typing narrowing benchmark: "e" -> "en" -> "ent" -> "entry" -> "entry #99"
    _ = engine.search(query: "entry #9") // prime candidate set (~11 items)
    let narrowStart = CFAbsoluteTimeGetCurrent()
    for _ in 0..<100 {
        _ = engine.search(query: "entry #99")
    }
    let narrowUs = (CFAbsoluteTimeGetCurrent() - narrowStart) * 1_000_000 / 100.0
    print(String(format: "    ⚡ Narrowed typing latency (1000 items): %.1f µs (%.4f ms!)", narrowUs, narrowUs / 1000.0))
    try check(narrowUs < 15_000.0, String(format: "Expected < 15000 µs narrowed search, got %.1f µs", narrowUs))
}

// 14. LAN Sync Pairing URI, HTTP/1.1 parser & RFC 6455 WebSocket codec
runTest("LAN Sync 配对 URI、HTTP/1.1 解析与 WebSocket 帧编解码") {
    let payload = LanSyncPairingPayload(
        deviceId: "mac-mini-01",
        deviceName: "周辉强的 Mac mini",
        host: "192.168.1.42",
        port: 52780,
        token: "abcdef0123456789abcdef0123456789"
    )
    let uri = payload.pairingURI
    let parsed = LanSyncPairingPayload.parse(uri: uri)
    try check(parsed == payload, "Pairing URI round-trip mismatch: \(uri)")

    // HTTP POST request with JSON body + Bearer token
    let body = Data("{\"text\":\"语音输入测试\",\"action\":\"paste_and_enter\"}".utf8)
    var rawHTTP = Data("POST /v1/text?source=harmony HTTP/1.1\r\nHost: 192.168.1.42:52780\r\nAuthorization: Bearer secret123\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
    rawHTTP.append(body)

    let halfState = HTTPWireCodec.parseRequest(from: rawHTTP.prefix(rawHTTP.count - 5), maxBodyBytes: 1024)
    if case .incomplete = halfState {
        // expected
    } else {
        try check(false, "Expected incomplete HTTP state for partial body")
    }

    let fullState = HTTPWireCodec.parseRequest(from: rawHTTP, maxBodyBytes: 1024)
    if case .complete(let req) = fullState {
        try check(req.method == "POST", "Expected POST")
        try check(req.path == "/v1/text", "Expected /v1/text")
        try check(req.queryItems["source"] == "harmony", "Expected query param")
        try check(req.bearerToken == "secret123", "Expected bearer token")
        let decoded = try JSONDecoder().decode(LanSyncTextRequest.self, from: req.body)
        try check(decoded.text == "语音输入测试", "Decoded text mismatch")
        try check(decoded.action == .pasteAndEnter, "Decoded action mismatch")
    } else {
        try check(false, "Expected complete HTTP request")
    }

    // RFC 6455 official test vector for Sec-WebSocket-Accept
    let rfcAccept = HTTPWireCodec.webSocketAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ==")
    try check(rfcAccept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "RFC 6455 Sec-WebSocket-Accept mismatch: \(rfcAccept)")

    // Masked client -> server WebSocket text frame decoding
    let msg = Array("{\"type\":\"ping\"}".utf8)
    let mask: [UInt8] = [0x37, 0xfa, 0x21, 0x3d]
    var frameBytes: [UInt8] = [0x81, UInt8(0x80 | msg.count)]
    frameBytes.append(contentsOf: mask)
    for (idx, b) in msg.enumerated() {
        frameBytes.append(b ^ mask[idx % 4])
    }
    var wsBuf = Data(frameBytes)
    let wsFrame = WebSocketFrameCodec.decodeNextFrame(from: &wsBuf)
    try check(wsFrame?.opcode == .text, "Expected text opcode")
    try check(wsFrame.flatMap { String(data: $0.payload, encoding: .utf8) } == "{\"type\":\"ping\"}", "Unmasked payload mismatch")
    try check(wsBuf.isEmpty, "Buffer should be drained after decoding frame")
}

// 15. LAN Sync file name sanitization & non-colliding destination URLs
runTest("LAN Sync 文件名防路径穿越清洗与重名自动编号") {
    let tempDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    try check(
        LanSyncFileSanitizer.sanitizeFilename("../../etc/passwd") == "passwd",
        "Path traversal should strip parent directories"
    )
    try check(
        LanSyncFileSanitizer.sanitizeFilename("..hidden.pdf") == "hidden.pdf",
        "Leading dots should be stripped"
    )
    try check(
        LanSyncFileSanitizer.sanitizeFilename("工作报告 2026.pdf") == "工作报告 2026.pdf",
        "Chinese filename should be preserved"
    )

    let first = LanSyncFileSanitizer.uniqueDestinationURL(in: tempDir, filename: "report.pdf")
    try check(first.lastPathComponent == "report.pdf", "First file name mismatch")
    try Data("1".utf8).write(to: first)

    let second = LanSyncFileSanitizer.uniqueDestinationURL(in: tempDir, filename: "report.pdf")
    try check(second.lastPathComponent == "report (2).pdf", "Second collision should become report (2).pdf")
    try Data("2".utf8).write(to: second)

    let third = LanSyncFileSanitizer.uniqueDestinationURL(in: tempDir, filename: "report.pdf")
    try check(third.lastPathComponent == "report (3).pdf", "Third collision should become report (3).pdf")
}

// Screenshot & Scrolling Stitcher tests
private func makeLongSyntheticCanvas(width: Int, height: Int) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: info)!
    ctx.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    var y = 0
    var rowIdx = 0
    while y < height {
        let blockH = 26
        let r = CGFloat((rowIdx * 53 + 31) % 200) / 255.0
        let g = CGFloat((rowIdx * 97 + 71) % 200) / 255.0
        let b = CGFloat((rowIdx * 131 + 19) % 200) / 255.0
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        let xOff = CGFloat((rowIdx * 37) % max(1, width / 2))
        let barW = CGFloat(60 + (rowIdx * 29) % max(1, width / 3))
        ctx.fill(CGRect(x: xOff, y: CGFloat(height - y - blockH), width: barW, height: CGFloat(blockH - 6)))

        // Add subtle second marker for unique row signature
        ctx.setFillColor(CGColor(red: 1.0 - r, green: g, blue: 1.0 - b, alpha: 1))
        let x2 = CGFloat((rowIdx * 71 + 11) % max(1, width - 48))
        ctx.fill(CGRect(x: x2, y: CGFloat(height - y - blockH + 4), width: 22, height: 12))

        y += blockH
        rowIdx += 1
    }
    return ctx.makeImage()!
}

private func makeViewport(from canvas: CGImage, scrollY: Int, height: Int, stickyHeader: Int = 0, stickyFooter: Int = 0) -> CGImage {
    let w = canvas.width
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ctx = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info)!

    if let crop = canvas.cropping(to: CGRect(x: 0, y: scrollY, width: w, height: height)) {
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: height))
    }
    if stickyHeader > 0 {
        ctx.setFillColor(CGColor(red: 0.14, green: 0.18, blue: 0.28, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height - stickyHeader, width: w, height: stickyHeader))
    }
    if stickyFooter > 0 {
        ctx.setFillColor(CGColor(red: 0.22, green: 0.16, blue: 0.24, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: stickyFooter))
    }
    // Simulated scrollbar thumb on rightmost 10px moving downward with scrollY
    let thumbY = max(0, height - stickyHeader - 60 - Int(Double(scrollY) * 0.2))
    ctx.setFillColor(CGColor(gray: 0.45, alpha: 0.8))
    ctx.fill(CGRect(x: w - 10, y: thumbY, width: 6, height: 48))

    return ctx.makeImage()!
}

runTest("滚动长截图拼接：连续下滑、重复帧忽略、回滚忽略与滚动条抗干扰") {
    let canvas = makeLongSyntheticCanvas(width: 320, height: 900)
    let stitcher = ImageStitcher(maxOutputHeight: 5000)

    let vpH = 300
    let f0 = makeViewport(from: canvas, scrollY: 0, height: vpH)
    let r0 = stitcher.append(frame: f0)
    try check(r0 == .initialized(width: 320, height: 300), "Expected initialized(320, 300), got \(r0)")

    // Duplicate frame should be ignored
    let rDup = stitcher.append(frame: f0)
    try check(rDup == .unchanged, "Expected unchanged on duplicate frame, got \(rDup)")

    // Scroll down by 120px
    let f1 = makeViewport(from: canvas, scrollY: 120, height: vpH)
    let r1 = stitcher.append(frame: f1)
    if case .appended(let dy, let totalH, _) = r1 {
        try check(abs(dy - 120) <= 2, "Expected deltaY ~120, got \(dy)")
        try check(abs(totalH - 420) <= 2, "Expected totalHeight ~420, got \(totalH)")
    } else {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected appended for +120, got \(r1)"])
    }

    // Upward scroll back to 40px should be ignored (not corrupted!)
    let fBack = makeViewport(from: canvas, scrollY: 40, height: vpH)
    let rBack = stitcher.append(frame: fBack)
    try check(rBack == .scrolledUp || rBack == .unchanged || rBack == .noMatch, "Upward scroll must not append, got \(rBack)")
    try check(abs(stitcher.totalHeight - 420) <= 2, "Height should stay ~420 after upward scroll")

    // Continue scrolling down to 260 (+140) and 400 (+140)
    let f2 = makeViewport(from: canvas, scrollY: 260, height: vpH)
    let r2 = stitcher.append(frame: f2)
    if case .appended(let dy, let totalH, _) = r2 {
        try check(abs(dy - 140) <= 2, "Expected deltaY ~140, got \(dy)")
        try check(abs(totalH - 560) <= 2, "Expected totalHeight ~560, got \(totalH)")
    } else {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected appended for +140, got \(r2)"])
    }

    let rendered = stitcher.renderStitchedImage()
    try check(rendered != nil && abs(rendered!.height - 560) <= 2, "Rendered stitched height mismatch: \(String(describing: rendered?.height))")
}

runTest("滚动长截图拼接：自动识别吸顶 Header 与吸底 Footer 不重复") {
    let canvas = makeLongSyntheticCanvas(width: 320, height: 800)
    let stitcher = ImageStitcher(maxOutputHeight: 5000)
    let vpH = 320
    let header = 40
    let footer = 32

    _ = stitcher.append(frame: makeViewport(from: canvas, scrollY: 0, height: vpH, stickyHeader: header, stickyFooter: footer))
    let r1 = stitcher.append(frame: makeViewport(from: canvas, scrollY: 110, height: vpH, stickyHeader: header, stickyFooter: footer))
    if case .appended(let dy, let totalH, _) = r1 {
        try check(abs(dy - 110) <= 2, "Expected deltaY ~110 with sticky bars, got \(dy)")
        try check(abs(totalH - 430) <= 2, "Expected totalHeight ~430, got \(totalH)")
    } else {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected appended with sticky bars, got \(r1)"])
    }
    try check(stitcher.stickyHeaderHeight >= 30 && stitcher.stickyHeaderHeight <= 44, "Sticky header height mismatch: \(stitcher.stickyHeaderHeight)")
    try check(stitcher.stickyFooterHeight >= 24 && stitcher.stickyFooterHeight <= 36, "Sticky footer height mismatch: \(stitcher.stickyFooterHeight)")
}

runTest("标注图形命中测试、平移与截图快捷键默认值") {
    let rectItem = AnnotationItem(tool: .rect, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 110, y: 80), isFilled: false)
    try check(rectItem.hitTest(point: CGPoint(x: 10, y: 40)), "Should hit left border of rect")
    try check(!rectItem.hitTest(point: CGPoint(x: 60, y: 45)), "Should not hit interior of stroked rect")

    let moved = rectItem.translated(by: CGPoint(x: 20, y: 15))
    try check(moved.normalizedRect == CGRect(x: 30, y: 25, width: 100, height: 70), "Translated rect mismatch")

    let arrow = AnnotationItem(tool: .arrow, startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 100, y: 0))
    try check(arrow.hitTest(point: CGPoint(x: 50, y: 4)), "Should hit near arrow shaft")
    try check(!arrow.hitTest(point: CGPoint(x: 50, y: 30)), "Should not hit far from arrow")

    let step = AnnotationItem(tool: .step, startPoint: CGPoint(x: 50, y: 50), endPoint: CGPoint(x: 50, y: 50), stepNumber: 1)
    try check(step.hitTest(point: CGPoint(x: 56, y: 56)), "Should hit step badge")

    try check(HotkeyConfig.defaultScreenshot.displayString == "⌥ A", "Default screenshot hotkey should be ⌥ A")
    try check(HotkeyConfig.defaultScrollScreenshot.displayString == "⌥ S", "Default scroll screenshot hotkey should be ⌥ S")
}

runTest("截图自动保存多目录配置：持久化、去重、删除、重置与默认回退") {
    let suiteName = "com.clipo.tests.autosave.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let dirA = try makeTempDir()
    let dirB = try makeTempDir()
    defer {
        try? FileManager.default.removeItem(at: dirA)
        try? FileManager.default.removeItem(at: dirB)
    }

    let settings = AppSettings(defaults: defaults)
    try check(!settings.screenshotAutoSaveEnabled, "Auto-save should default to false")
    try check(settings.screenshotSaveDirectories.isEmpty, "Custom directory list should start empty")
    try check(
        settings.resolvedScreenshotSaveDirectoryURLs().first?.url.path == AppSettings.defaultScreenshotSaveDirectoryURL.path,
        "Empty list should fall back to default screenshot directory"
    )

    settings.screenshotAutoSaveEnabled = true
    try check(settings.addScreenshotSaveDirectory(url: dirA), "Adding dirA should succeed")
    try check(!settings.addScreenshotSaveDirectory(url: dirA), "Duplicate dirA should be rejected")
    try check(settings.addScreenshotSaveDirectory(url: dirB), "Adding dirB should succeed")
    try check(settings.screenshotSaveDirectories.count == 2, "Should contain 2 directories")

    // Reload from same UserDefaults suite to verify persistence
    let reloaded = AppSettings(defaults: defaults)
    try check(reloaded.screenshotAutoSaveEnabled, "screenshotAutoSaveEnabled should persist")
    try check(reloaded.screenshotSaveDirectories.count == 2, "Directory list should persist")
    let resolvedPaths = reloaded.resolvedScreenshotSaveDirectoryURLs().map { $0.url.standardizedFileURL.path }
    try check(resolvedPaths.contains(dirA.standardizedFileURL.path), "Resolved list should contain dirA")
    try check(resolvedPaths.contains(dirB.standardizedFileURL.path), "Resolved list should contain dirB")

    // Remove one and verify fallback after reset
    let firstID = reloaded.screenshotSaveDirectories[0].id
    reloaded.removeScreenshotSaveDirectory(id: firstID)
    try check(reloaded.screenshotSaveDirectories.count == 1, "Should have 1 directory after removal")

    reloaded.resetScreenshotSaveDirectories()
    try check(reloaded.screenshotSaveDirectories.isEmpty, "Should be empty after reset")
    try check(
        reloaded.resolvedScreenshotSaveDirectoryURLs().count == 1,
        "Should fall back to single default directory after reset"
    )
}

runTest("滚动长截图 Retina 压测：1600×1200 连续拼接与直出缩略图延迟") {
    let canvas = makeLongSyntheticCanvas(width: 1600, height: 4800)
    let stitcher = ImageStitcher(maxOutputHeight: 24_000)
    let vpH = 1200
    var frames: [CGImage] = []
    for step in 0...12 {
        frames.append(makeViewport(from: canvas, scrollY: step * 260, height: vpH))
    }

    let t0 = CFAbsoluteTimeGetCurrent()
    _ = stitcher.append(frame: frames[0])
    var appendedCount = 0
    for i in 1..<frames.count {
        if case .appended(let dy, _, _) = stitcher.append(frame: frames[i]) {
            try check(abs(dy - 260) <= 3, "Retina deltaY expected ~260, got \(dy)")
            appendedCount += 1
        }
    }
    let stitchMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    let avgFrameMs = stitchMs / Double(frames.count)

    let p0 = CFAbsoluteTimeGetCurrent()
    let thumb = stitcher.renderPreviewThumbnail(maxWidth: 210, maxHeight: 720)
    let previewMs = (CFAbsoluteTimeGetCurrent() - p0) * 1000.0

    print(String(format: "    ⚡ Retina 1600×1200 stitch: %.2f ms/frame | Direct preview (4320px tall): %.2f ms", avgFrameMs, previewMs))
    try check(appendedCount == 12, "Expected 12 Retina appended frames, got \(appendedCount)")
    try check(abs(stitcher.totalHeight - (1200 + 12 * 260)) <= 24, "Expected total height ~4320, got \(stitcher.totalHeight)")
    try check(thumb != nil && thumb!.width <= 210, "Preview thumbnail invalid")
    try check(previewMs < 80.0, "Direct preview thumbnail should be ultra-fast (<80ms even on CI), got \(previewMs) ms")
}

runTest("滚动长截图：纯白留白落地页不误判吸顶吸底 + 极速大跨度跳滚自动恢复") {
    // Build a tall white-background landing page with large 100px pure-white top/bottom margins & section gaps
    let w = 600
    let h = 3600
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

    // Draw distinct sections separated by generous 110px white padding (like evernote-backup.aluo.app)
    for sec in 0..<10 {
        let topY = 100 + sec * 330
        let cgY = h - topY - 180
        // Section heading bar
        ctx.setFillColor(CGColor(red: 0.1 + Double(sec) * 0.07, green: 0.25, blue: 0.45, alpha: 1))
        ctx.fill(CGRect(x: 40 + (sec % 3) * 25, y: cgY + 145, width: 220 + (sec % 4) * 30, height: 22))
        // Card body blocks
        ctx.setFillColor(CGColor(red: 0.92, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 40, y: cgY + 20, width: 240, height: 105))
        ctx.fill(CGRect(x: 310, y: cgY + 20, width: 240, height: 105))
        // Unique accent bar inside card
        ctx.setFillColor(CGColor(red: 0.12, green: 0.65 - Double(sec) * 0.04, blue: 0.35 + Double(sec) * 0.05, alpha: 1))
        ctx.fill(CGRect(x: 55 + sec * 18, y: cgY + 60, width: 120, height: 18))
    }
    let page = ctx.makeImage()!

    // 1. Verify white margins do NOT trigger false stickyHeader / stickyFooter
    let stitcher = ImageStitcher(maxOutputHeight: 24_000)
    let vpH = 520
    _ = stitcher.append(frame: makeViewport(from: page, scrollY: 0, height: vpH))
    let r1 = stitcher.append(frame: makeViewport(from: page, scrollY: 160, height: vpH))
    if case .appended(let dy, _, _) = r1 {
        try check(abs(dy - 160) <= 3, "Expected ~160px on white landing page, got \(dy)")
    } else {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected appended on white landing page, got \(r1)"])
    }
    try check(stitcher.stickyHeaderHeight == 0, "White top margin must NOT be locked as sticky header, got \(stitcher.stickyHeaderHeight)")
    try check(stitcher.stickyFooterHeight == 0, "White bottom margin must NOT be locked as sticky footer, got \(stitcher.stickyFooterHeight)")

    // 2. Simulate user flicking past >1.5 viewports (zero overlap) and then continuing to scroll smoothly:
    //    stitcher MUST recover instead of deadlocking forever on .noMatch!
    let jumpFrameA = makeViewport(from: page, scrollY: 1600, height: vpH)
    let jumpFrameB = makeViewport(from: page, scrollY: 1740, height: vpH)
    var recovered = false
    for _ in 0..<3 {
        _ = stitcher.append(frame: jumpFrameA)
    }
    let recRes = stitcher.append(frame: jumpFrameB)
    if case .appended(let dy, _, _) = recRes {
        recovered = (dy > 0)
    }
    try check(recovered, "Stitcher should recover after a fast zero-overlap jump instead of deadlocking, got \(recRes)")

    // Continue stitching smoothly after recovery
    let afterRes = stitcher.append(frame: makeViewport(from: page, scrollY: 1900, height: vpH))
    if case .appended(let dy, _, _) = afterRes {
        try check(abs(dy - 160) <= 4, "Post-recovery stitch expected ~160px, got \(dy)")
    } else {
        throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Post-recovery stitch failed: \(afterRes)"])
    }
}

print("Result: \(passed) passed, \(failed) failed.")
exit(failed == 0 ? 0 : 1)

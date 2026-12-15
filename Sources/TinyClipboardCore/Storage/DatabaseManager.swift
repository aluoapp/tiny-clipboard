import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "无法打开数据库: \(msg)"
        case .executeFailed(let msg): return "数据库执行失败: \(msg)"
        case .prepareFailed(let msg): return "数据库预处理失败: \(msg)"
        }
    }
}

public struct UpsertResult: Sendable {
    public let item: ClipboardItem
    public let wasDeduplicated: Bool
}

public final class DatabaseManager: @unchecked Sendable {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.tinyclipboard.database", qos: .userInitiated)
    public let databaseURL: URL

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let err = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(err)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 3000)
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        try execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA temp_store = MEMORY;
            PRAGMA cache_size = -4000;
            PRAGMA mmap_size = 33554432;

            CREATE TABLE IF NOT EXISTS clipboard_items (
                id            TEXT PRIMARY KEY,
                content_hash  TEXT NOT NULL UNIQUE,
                item_type     TEXT NOT NULL,
                text_content  TEXT,
                image_path    TEXT,
                thumb_path    TEXT,
                file_urls     TEXT NOT NULL DEFAULT '[]',
                source_app    TEXT,
                source_bundle TEXT,
                byte_size     INTEGER NOT NULL DEFAULT 0,
                image_width   INTEGER,
                image_height  INTEGER,
                is_pinned     INTEGER NOT NULL DEFAULT 0,
                ocr_text      TEXT,
                created_at    REAL NOT NULL,
                last_used_at  REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_clipboard_sort
                ON clipboard_items(is_pinned DESC, last_used_at DESC);

            CREATE INDEX IF NOT EXISTS idx_clipboard_type_sort
                ON clipboard_items(item_type, is_pinned DESC, last_used_at DESC);

            CREATE INDEX IF NOT EXISTS idx_clipboard_last_used
                ON clipboard_items(last_used_at DESC);
        """)
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? currentError()
            sqlite3_free(errMsg)
            throw DatabaseError.executeFailed(message)
        }
    }

    private func currentError() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    public func exists(contentHash: String) throws -> Bool {
        try queue.sync {
            let sql = "SELECT 1 FROM clipboard_items WHERE content_hash = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, contentHash, -1, SQLITE_TRANSIENT)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    /// Inserts a new item or updates `lastUsedAt` & source info if the same `contentHash` already exists.
    @discardableResult
    public func upsert(_ item: ClipboardItem) throws -> UpsertResult {
        try queue.sync {
            if let existing = try findByHashLocked(item.contentHash) {
                let sql = """
                    UPDATE clipboard_items
                    SET last_used_at = ?, source_app = COALESCE(?, source_app), source_bundle = COALESCE(?, source_bundle)
                    WHERE id = ?;
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw DatabaseError.prepareFailed(currentError())
                }
                defer { sqlite3_finalize(stmt) }

                sqlite3_bind_double(stmt, 1, item.lastUsedAt.timeIntervalSince1970)
                bindOptionalText(stmt, index: 2, value: item.sourceApp)
                bindOptionalText(stmt, index: 3, value: item.sourceBundleID)
                sqlite3_bind_text(stmt, 4, existing.id.uuidString, -1, SQLITE_TRANSIENT)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.executeFailed(currentError())
                }

                var updated = existing
                updated.lastUsedAt = item.lastUsedAt
                return UpsertResult(item: updated, wasDeduplicated: true)
            } else {
                let sql = """
                    INSERT INTO clipboard_items (
                        id, content_hash, item_type, text_content, image_path, thumb_path,
                        file_urls, source_app, source_bundle, byte_size, image_width, image_height,
                        is_pinned, created_at, last_used_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw DatabaseError.prepareFailed(currentError())
                }
                defer { sqlite3_finalize(stmt) }

                let fileURLsJSON = encodeStringArray(item.fileURLs)
                sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, item.contentHash, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 3, item.type.rawValue, -1, SQLITE_TRANSIENT)
                bindOptionalText(stmt, index: 4, value: item.textContent)
                bindOptionalText(stmt, index: 5, value: item.imagePath)
                bindOptionalText(stmt, index: 6, value: item.thumbPath)
                sqlite3_bind_text(stmt, 7, fileURLsJSON, -1, SQLITE_TRANSIENT)
                bindOptionalText(stmt, index: 8, value: item.sourceApp)
                bindOptionalText(stmt, index: 9, value: item.sourceBundleID)
                sqlite3_bind_int64(stmt, 10, Int64(item.byteSize))
                bindOptionalInt(stmt, index: 11, value: item.imageWidth)
                bindOptionalInt(stmt, index: 12, value: item.imageHeight)
                sqlite3_bind_int(stmt, 13, item.isPinned ? 1 : 0)
                sqlite3_bind_double(stmt, 14, item.createdAt.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 15, item.lastUsedAt.timeIntervalSince1970)

                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.executeFailed(currentError())
                }
                return UpsertResult(item: item, wasDeduplicated: false)
            }
        }
    }

    public func fetchItems(
        query: String = "",
        filter: ClipboardFilter = .all,
        limit: Int = 500
    ) throws -> [ClipboardItem] {
        try queue.sync {
            var conditions: [String] = []
            var bindings: [String] = []

            if filter == .pinned {
                conditions.append("is_pinned = 1")
            } else if let type = filter.itemType {
                conditions.append("item_type = ?")
                bindings.append(type.rawValue)
            }

            let tokens = query
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }

            for token in tokens {
                let escaped = escapeLike(token.lowercased())
                let pattern = "%\(escaped)%"
                conditions.append("""
                    (LOWER(COALESCE(text_content, '')) LIKE ? ESCAPE '\\'
                     OR LOWER(COALESCE(source_app, '')) LIKE ? ESCAPE '\\'
                     OR LOWER(COALESCE(file_urls, '')) LIKE ? ESCAPE '\\'
                     OR LOWER(COALESCE(ocr_text, '')) LIKE ? ESCAPE '\\')
                """)
                bindings.append(contentsOf: [pattern, pattern, pattern, pattern])
            }

            let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
            let sql = """
                SELECT id, content_hash, item_type, text_content, image_path, thumb_path,
                       file_urls, source_app, source_bundle, byte_size, image_width, image_height,
                       is_pinned, created_at, last_used_at
                FROM clipboard_items
                \(whereClause)
                ORDER BY is_pinned DESC, last_used_at DESC
                LIMIT ?;
            """

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }

            for (idx, value) in bindings.enumerated() {
                sqlite3_bind_text(stmt, Int32(idx + 1), value, -1, SQLITE_TRANSIENT)
            }
            sqlite3_bind_int(stmt, Int32(bindings.count + 1), Int32(limit))

            var results: [ClipboardItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let item = decodeRow(stmt) {
                    results.append(item)
                }
            }
            return results
        }
    }

    @discardableResult
    public func togglePin(id: UUID) throws -> Bool {
        try queue.sync {
            let sql = "UPDATE clipboard_items SET is_pinned = CASE WHEN is_pinned = 1 THEN 0 ELSE 1 END WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentError())
            }

            let querySQL = "SELECT is_pinned FROM clipboard_items WHERE id = ?;"
            var qStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, querySQL, -1, &qStmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(qStmt) }
            sqlite3_bind_text(qStmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            if sqlite3_step(qStmt) == SQLITE_ROW {
                return sqlite3_column_int(qStmt, 0) == 1
            }
            return false
        }
    }

    public func touchItem(id: UUID, at date: Date = Date()) throws {
        try queue.sync {
            let sql = "UPDATE clipboard_items SET last_used_at = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, id.uuidString, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentError())
            }
        }
    }

    /// Deletes one item and returns any relative image/thumbnail paths that should be removed from disk.
    @discardableResult
    public func deleteItem(id: UUID) throws -> [String] {
        try queue.sync {
            let paths = try fetchMediaPathsLocked(whereSQL: "id = ?", textParam: id.uuidString)
            let sql = "DELETE FROM clipboard_items WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.executeFailed(currentError())
            }
            return paths
        }
    }

    /// Clears history items and returns orphaned media paths, compacting WAL immediately.
    @discardableResult
    public func clearAll(keepPinned: Bool) throws -> [String] {
        try queue.sync {
            let whereClause = keepPinned ? "is_pinned = 0" : "1 = 1"
            let paths = try fetchMediaPathsLocked(whereSQL: whereClause, textParam: nil)
            try execute("DELETE FROM clipboard_items WHERE \(whereClause); PRAGMA wal_checkpoint(TRUNCATE);")
            return paths
        }
    }

    /// Removes unpinned items exceeding `retentionDays` or `maxCount`. Pinned items are never pruned.
    @discardableResult
    public func pruneExpired(maxCount: Int, retentionDays: Int, now: Date = Date()) throws -> [String] {
        try queue.sync {
            var removedPaths: [String] = []

            if retentionDays > 0 {
                let cutoff = now.timeIntervalSince1970 - Double(retentionDays) * 86_400.0
                let selectSQL = "SELECT image_path, thumb_path FROM clipboard_items WHERE is_pinned = 0 AND last_used_at < ?;"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, cutoff)
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let p = columnText(stmt, 0) { removedPaths.append(p) }
                        if let t = columnText(stmt, 1) { removedPaths.append(t) }
                    }
                }
                sqlite3_finalize(stmt)

                let delSQL = "DELETE FROM clipboard_items WHERE is_pinned = 0 AND last_used_at < ?;"
                var delStmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, delSQL, -1, &delStmt, nil) == SQLITE_OK else {
                    throw DatabaseError.prepareFailed(currentError())
                }
                defer { sqlite3_finalize(delStmt) }
                sqlite3_bind_double(delStmt, 1, cutoff)
                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                    throw DatabaseError.executeFailed(currentError())
                }
            }

            if maxCount > 0 {
                let selectOverflow = """
                    SELECT id, image_path, thumb_path FROM clipboard_items
                    WHERE is_pinned = 0
                    ORDER BY last_used_at DESC
                    LIMIT -1 OFFSET ?;
                """
                var stmt: OpaquePointer?
                var overflowIDs: [String] = []
                if sqlite3_prepare_v2(db, selectOverflow, -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_int(stmt, 1, Int32(maxCount))
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        if let id = columnText(stmt, 0) { overflowIDs.append(id) }
                        if let p = columnText(stmt, 1) { removedPaths.append(p) }
                        if let t = columnText(stmt, 2) { removedPaths.append(t) }
                    }
                }
                sqlite3_finalize(stmt)

                if !overflowIDs.isEmpty {
                    let placeholders = overflowIDs.map { _ in "?" }.joined(separator: ",")
                    let delSQL = "DELETE FROM clipboard_items WHERE id IN (\(placeholders));"
                    var delStmt: OpaquePointer?
                    guard sqlite3_prepare_v2(db, delSQL, -1, &delStmt, nil) == SQLITE_OK else {
                        throw DatabaseError.prepareFailed(currentError())
                    }
                    defer { sqlite3_finalize(delStmt) }
                    for (idx, id) in overflowIDs.enumerated() {
                        sqlite3_bind_text(delStmt, Int32(idx + 1), id, -1, SQLITE_TRANSIENT)
                    }
                    guard sqlite3_step(delStmt) == SQLITE_DONE else {
                        throw DatabaseError.executeFailed(currentError())
                    }
                }
            }

            return removedPaths
        }
    }

    public func totalCount() throws -> Int {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM clipboard_items;", -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(currentError())
            }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            return 0
        }
    }

    // MARK: - Private Helpers

    private func findByHashLocked(_ hash: String) throws -> ClipboardItem? {
        let sql = """
            SELECT id, content_hash, item_type, text_content, image_path, thumb_path,
                   file_urls, source_app, source_bundle, byte_size, image_width, image_height,
                   is_pinned, created_at, last_used_at
            FROM clipboard_items
            WHERE content_hash = ?
            LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, hash, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return decodeRow(stmt)
        }
        return nil
    }

    private func fetchMediaPathsLocked(whereSQL: String, textParam: String?) throws -> [String] {
        let sql = "SELECT image_path, thumb_path FROM clipboard_items WHERE \(whereSQL);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        if let textParam {
            sqlite3_bind_text(stmt, 1, textParam, -1, SQLITE_TRANSIENT)
        }
        var paths: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let p = columnText(stmt, 0) { paths.append(p) }
            if let t = columnText(stmt, 1) { paths.append(t) }
        }
        return paths
    }

    private func decodeRow(_ stmt: OpaquePointer?) -> ClipboardItem? {
        guard let idStr = columnText(stmt, 0),
              let id = UUID(uuidString: idStr),
              let hash = columnText(stmt, 1),
              let typeRaw = columnText(stmt, 2),
              let type = ClipboardItemType(rawValue: typeRaw) else {
            return nil
        }
        let textContent = columnText(stmt, 3)
        let imagePath = columnText(stmt, 4)
        let thumbPath = columnText(stmt, 5)
        let fileURLs = decodeStringArray(columnText(stmt, 6) ?? "[]")
        let sourceApp = columnText(stmt, 7)
        let sourceBundle = columnText(stmt, 8)
        let byteSize = Int(sqlite3_column_int64(stmt, 9))
        let imageWidth = columnOptionalInt(stmt, 10)
        let imageHeight = columnOptionalInt(stmt, 11)
        let isPinned = sqlite3_column_int(stmt, 12) == 1
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let lastUsedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))

        return ClipboardItem(
            id: id,
            contentHash: hash,
            type: type,
            textContent: textContent,
            imagePath: imagePath,
            thumbPath: thumbPath,
            fileURLs: fileURLs,
            sourceApp: sourceApp,
            sourceBundleID: sourceBundle,
            byteSize: byteSize,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            isPinned: isPinned,
            createdAt: createdAt,
            lastUsedAt: lastUsedAt
        )
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func columnOptionalInt(_ stmt: OpaquePointer?, _ index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int(stmt, index))
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer?, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func encodeStringArray(_ array: [String]) -> String {
        guard let data = try? JSONEncoder().encode(array),
              let str = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return str
    }

    private func decodeStringArray(_ json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return arr
    }

    private func escapeLike(_ input: String) -> String {
        input
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

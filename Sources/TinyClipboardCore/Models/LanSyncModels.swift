import CryptoKit
import Foundation

public enum RemoteReceiveAction: String, CaseIterable, Codable, Identifiable, Sendable {
    case pasteDirectly
    case copyOnly
    case historyOnly

    public var id: String { rawValue }

    public func title(in language: ResolvedLanguage) -> String {
        switch self {
        case .pasteDirectly:
            return L10n.string("sync.action.paste_directly", language: language)
        case .copyOnly:
            return L10n.string("sync.action.copy_only", language: language)
        case .historyOnly:
            return L10n.string("sync.action.history_only", language: language)
        }
    }
}

public enum RemoteRequestedAction: String, Codable, Sendable {
    case `default` = "default"
    case copyOnly = "copy_only"
    case pasteNow = "paste_now"
    case pasteAndEnter = "paste_and_enter"
    case historyOnly = "history_only"
}

public struct LanSyncTextRequest: Codable, Sendable {
    public let clientMsgId: String?
    public let text: String
    public let deviceName: String?
    public let action: RemoteRequestedAction?

    public init(
        clientMsgId: String? = nil,
        text: String,
        deviceName: String? = nil,
        action: RemoteRequestedAction? = nil
    ) {
        self.clientMsgId = clientMsgId
        self.text = text
        self.deviceName = deviceName
        self.action = action
    }
}

public struct LanSyncPingResponse: Codable, Sendable {
    public let protocolVersion: Int
    public let deviceId: String
    public let deviceName: String
    public let appVersion: String
    public let supportsAutoPaste: Bool
    public let accessibilityTrusted: Bool
    public let allowAutoEnter: Bool
    public let defaultTextAction: String
    public let defaultImageAction: String
    public let saveDirectoryPath: String?
    public let allowPhoneBrowseHistory: Bool?

    public init(
        protocolVersion: Int = 1,
        deviceId: String,
        deviceName: String,
        appVersion: String,
        supportsAutoPaste: Bool,
        accessibilityTrusted: Bool,
        allowAutoEnter: Bool,
        defaultTextAction: String,
        defaultImageAction: String,
        saveDirectoryPath: String? = nil,
        allowPhoneBrowseHistory: Bool? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.supportsAutoPaste = supportsAutoPaste
        self.accessibilityTrusted = accessibilityTrusted
        self.allowAutoEnter = allowAutoEnter
        self.defaultTextAction = defaultTextAction
        self.defaultImageAction = defaultImageAction
        self.saveDirectoryPath = saveDirectoryPath
        self.allowPhoneBrowseHistory = allowPhoneBrowseHistory
    }
}

public enum LanSyncOutboundKind: String, Codable, Sendable {
    case text
    case link
    case image
    case file
}

public struct LanSyncOutboundItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: LanSyncOutboundKind
    public let text: String?
    public let preview: String
    public let filename: String?
    public let mimeType: String
    public let byteSize: Int
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let downloadPath: String?
    public let sourceApp: String?
    public let createdAtMs: Int64
    public let autoCopy: Bool

    public init(
        id: String,
        kind: LanSyncOutboundKind,
        text: String? = nil,
        preview: String,
        filename: String? = nil,
        mimeType: String,
        byteSize: Int,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        downloadPath: String? = nil,
        sourceApp: String? = nil,
        createdAtMs: Int64,
        autoCopy: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.preview = preview
        self.filename = filename
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.downloadPath = downloadPath
        self.sourceApp = sourceApp
        self.createdAtMs = createdAtMs
        self.autoCopy = autoCopy
    }
}

public struct LanSyncInboxResponse: Codable, Sendable {
    public let items: [LanSyncOutboundItem]

    public init(items: [LanSyncOutboundItem]) {
        self.items = items
    }
}

public struct LanSyncHistoryResponse: Codable, Sendable {
    public let enabled: Bool
    public let items: [LanSyncOutboundItem]

    public init(enabled: Bool, items: [LanSyncOutboundItem]) {
        self.enabled = enabled
        self.items = items
    }
}

public struct LanSyncWSPushEnvelope: Codable, Sendable {
    public let type: String
    public let item: LanSyncOutboundItem

    public init(type: String = "push_item", item: LanSyncOutboundItem) {
        self.type = type
        self.item = item
    }
}

public struct LanSyncResultResponse: Codable, Sendable {
    public let ok: Bool
    public let outcome: String
    public let itemId: String?
    public let savedPath: String?
    public let message: String?

    public init(
        ok: Bool,
        outcome: String,
        itemId: String? = nil,
        savedPath: String? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.outcome = outcome
        self.itemId = itemId
        self.savedPath = savedPath
        self.message = message
    }
}

public enum LanSyncFileSanitizer {
    /// Strips any path traversal components and unsafe characters, returning a clean single filename.
    public static func sanitizeFilename(_ raw: String?, defaultPrefix: String = "file", defaultExtension: String = "") -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let baseComponent = URL(fileURLWithPath: trimmed.replacingOccurrences(of: "\\", with: "/")).lastPathComponent

        let forbidden = CharacterSet(charactersIn: "/\\:\0")
            .union(.controlCharacters)
        var cleaned = baseComponent.components(separatedBy: forbidden).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd_HHmmss"
            let stamp = formatter.string(from: Date())
            if defaultExtension.isEmpty {
                return "\(defaultPrefix)_\(stamp)"
            }
            return "\(defaultPrefix)_\(stamp).\(defaultExtension)"
        }

        if cleaned.count > 180 {
            let ns = cleaned as NSString
            let ext = ns.pathExtension
            let stem = ns.deletingPathExtension
            let maxStem = max(16, 180 - (ext.isEmpty ? 0 : ext.count + 1))
            let truncatedStem = String(stem.prefix(maxStem))
            cleaned = ext.isEmpty ? truncatedStem : "\(truncatedStem).\(ext)"
        }

        if !defaultExtension.isEmpty && (cleaned as NSString).pathExtension.isEmpty {
            cleaned += ".\(defaultExtension)"
        }
        return cleaned
    }

    /// Returns a non-colliding file URL inside `directory` (e.g., `doc.pdf`, `doc (2).pdf`, `doc (3).pdf`).
    public static func uniqueDestinationURL(
        in directory: URL,
        filename: String,
        fileManager: FileManager = .default
    ) -> URL {
        let candidate = directory.appendingPathComponent(filename, isDirectory: false)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension

        for index in 2...9999 {
            let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let nextURL = directory.appendingPathComponent(numbered, isDirectory: false)
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
        }

        let fallback = ext.isEmpty
            ? "\(stem)_\(UUID().uuidString.prefix(8))"
            : "\(stem)_\(UUID().uuidString.prefix(8)).\(ext)"
        return directory.appendingPathComponent(fallback, isDirectory: false)
    }
}

public struct LanSyncPairingPayload: Equatable, Codable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let deviceId: String
    public let deviceName: String
    public let host: String
    public let port: Int
    public let token: String

    public init(
        version: Int = Self.currentVersion,
        deviceId: String,
        deviceName: String,
        host: String,
        port: Int,
        token: String
    ) {
        self.version = version
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.host = host
        self.port = port
        self.token = token
    }

    public var pairingURI: String {
        var components = URLComponents()
        components.scheme = "clipo"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "id", value: deviceId),
            URLQueryItem(name: "name", value: deviceName),
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "token", value: token)
        ]
        return components.string ?? ""
    }

    public static func parse(uri: String) -> LanSyncPairingPayload? {
        guard let components = URLComponents(string: uri),
              components.scheme == "clipo",
              components.host == "pair",
              let items = components.queryItems else {
            return nil
        }

        var dict: [String: String] = [:]
        for item in items {
            if let value = item.value {
                dict[item.name] = value
            }
        }

        guard let host = dict["host"], !host.isEmpty,
              let portStr = dict["port"], let port = Int(portStr), (1...65535).contains(port),
              let token = dict["token"], !token.isEmpty else {
            return nil
        }

        let version = Int(dict["v"] ?? "1") ?? 1
        let deviceId = dict["id"] ?? ""
        let deviceName = dict["name"] ?? "Mac"
        return LanSyncPairingPayload(
            version: version,
            deviceId: deviceId,
            deviceName: deviceName,
            host: host,
            port: port,
            token: token
        )
    }
}

// MARK: - Lightweight HTTP/1.1 & RFC 6455 WebSocket Wire Codec

public struct ParsedHTTPRequest: Sendable {
    public let method: String
    public let rawTarget: String
    public let path: String
    public let queryItems: [String: String]
    public let headers: [String: String] // lowercased keys
    public let body: Data

    public init(
        method: String,
        rawTarget: String,
        path: String,
        queryItems: [String: String],
        headers: [String: String],
        body: Data
    ) {
        self.method = method
        self.rawTarget = rawTarget
        self.path = path
        self.queryItems = queryItems
        self.headers = headers
        self.body = body
    }

    public var bearerToken: String? {
        if let auth = headers["authorization"] {
            let trimmed = auth.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("bearer ") {
                let token = String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if !token.isEmpty { return token }
            }
        }
        if let queryToken = queryItems["token"], !queryToken.isEmpty {
            return queryToken
        }
        return nil
    }

    public var isWebSocketUpgrade: Bool {
        let upgrade = headers["upgrade"]?.lowercased() ?? ""
        let connection = headers["connection"]?.lowercased() ?? ""
        return upgrade == "websocket" && connection.contains("upgrade") && headers["sec-websocket-key"] != nil
    }
}

public enum HTTPParseState: Sendable {
    case incomplete
    case complete(ParsedHTTPRequest)
    case payloadTooLarge
    case malformed
}

public enum HTTPWireCodec {
    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
    private static let webSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func parseRequest(from buffer: Data, maxBodyBytes: Int) -> HTTPParseState {
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > 64 * 1024 {
                return .malformed
            }
            return .incomplete
        }

        let headerData = buffer.subdata(in: buffer.startIndex..<delimiterRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .malformed
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .malformed
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .malformed
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colonIdx = line.firstIndex(of: ":") else { continue }
            let key = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        let contentLength: Int
        if let clStr = headers["content-length"] {
            guard let parsed = Int(clStr), parsed >= 0 else {
                return .malformed
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        if contentLength > maxBodyBytes {
            return .payloadTooLarge
        }

        let bodyStart = delimiterRange.upperBound
        let availableBody = buffer.count - buffer.distance(from: buffer.startIndex, to: bodyStart)
        if availableBody < contentLength {
            return .incomplete
        }

        let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
        let body = contentLength > 0 ? buffer.subdata(in: bodyStart..<bodyEnd) : Data()

        let urlComponents = URLComponents(string: "http://localhost" + rawTarget)
        let path = urlComponents?.path ?? rawTarget
        var queryDict: [String: String] = [:]
        if let qItems = urlComponents?.queryItems {
            for item in qItems {
                if let value = item.value {
                    queryDict[item.name] = value
                }
            }
        }

        return .complete(
            ParsedHTTPRequest(
                method: method,
                rawTarget: rawTarget,
                path: path,
                queryItems: queryDict,
                headers: headers,
                body: body
            )
        )
    }

    public static func buildJSONResponse(
        statusCode: Int,
        reasonPhrase: String,
        body: Data
    ) -> Data {
        var header = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    public static func buildBinaryHeaders(
        statusCode: Int,
        reasonPhrase: String,
        contentType: String,
        filename: String?,
        contentLength: Int64
    ) -> Data {
        var header = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(contentLength)\r\n"
        if let filename, !filename.isEmpty {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: ".-_")
            let encoded = filename.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file.bin"
            header += "Content-Disposition: attachment; filename*=UTF-8''\(encoded)\r\n"
        }
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "\r\n"
        return Data(header.utf8)
    }

    public static func buildBinaryResponse(
        statusCode: Int,
        reasonPhrase: String,
        contentType: String,
        filename: String?,
        body: Data
    ) -> Data {
        var data = buildBinaryHeaders(
            statusCode: statusCode,
            reasonPhrase: reasonPhrase,
            contentType: contentType,
            filename: filename,
            contentLength: Int64(body.count)
        )
        data.append(body)
        return data
    }

    public static func webSocketAcceptKey(for clientKey: String) -> String {
        let combined = clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + webSocketGUID
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    public static func buildWebSocketUpgradeResponse(for clientKey: String) -> Data {
        let accept = webSocketAcceptKey(for: clientKey)
        let response =
            "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(accept)\r\n" +
            "\r\n"
        return Data(response.utf8)
    }
}

public enum WebSocketOpcode: UInt8, Sendable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct WebSocketFrame: Sendable {
    public let fin: Bool
    public let opcode: WebSocketOpcode
    public let payload: Data

    public init(fin: Bool = true, opcode: WebSocketOpcode, payload: Data) {
        self.fin = fin
        self.opcode = opcode
        self.payload = payload
    }
}

public enum WebSocketFrameCodec {
    public static func encodeServerFrame(opcode: WebSocketOpcode, payload: Data) -> Data {
        var out = Data()
        out.append(0x80 | opcode.rawValue) // FIN = 1, RSV = 0

        let length = payload.count
        if length < 126 {
            out.append(UInt8(length))
        } else if length <= Int(UInt16.max) {
            out.append(126)
            out.append(UInt8((length >> 8) & 0xFF))
            out.append(UInt8(length & 0xFF))
        } else {
            out.append(127)
            let len64 = UInt64(length)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        out.append(payload)
        return out
    }

    public static func decodeNextFrame(from buffer: inout Data) -> WebSocketFrame? {
        guard buffer.count >= 2 else { return nil }
        let bytes = [UInt8](buffer)
        let b0 = bytes[0]
        let b1 = bytes[1]

        let fin = (b0 & 0x80) != 0
        guard let opcode = WebSocketOpcode(rawValue: b0 & 0x0F) else {
            buffer.removeAll()
            return nil
        }

        let isMasked = (b1 & 0x80) != 0
        var payloadLen = UInt64(b1 & 0x7F)
        var offset = 2

        if payloadLen == 126 {
            guard bytes.count >= offset + 2 else { return nil }
            payloadLen = (UInt64(bytes[offset]) << 8) | UInt64(bytes[offset + 1])
            offset += 2
        } else if payloadLen == 127 {
            guard bytes.count >= offset + 8 else { return nil }
            payloadLen = 0
            for i in 0..<8 {
                payloadLen = (payloadLen << 8) | UInt64(bytes[offset + i])
            }
            offset += 8
        }

        guard payloadLen <= 2 * 1024 * 1024 else {
            buffer.removeAll()
            return nil
        }

        var maskKey: [UInt8] = []
        if isMasked {
            guard bytes.count >= offset + 4 else { return nil }
            maskKey = Array(bytes[offset..<(offset + 4)])
            offset += 4
        }

        let totalNeeded = offset + Int(payloadLen)
        guard bytes.count >= totalNeeded else { return nil }

        var payload = Array(bytes[offset..<totalNeeded])
        if isMasked {
            for i in 0..<payload.count {
                payload[i] ^= maskKey[i % 4]
            }
        }

        buffer.removeFirst(totalNeeded)
        return WebSocketFrame(fin: fin, opcode: opcode, payload: Data(payload))
    }
}

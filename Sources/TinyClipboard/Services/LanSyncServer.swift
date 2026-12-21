import AppKit
import CoreImage
import Darwin
import Foundation
import Network
import TinyClipboardCore

public struct ConnectedRemoteDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let connectedAt: Date
}

public enum LanSyncBlobPayload: Sendable {
    case file(url: URL, contentType: String, filename: String, fileSize: Int64)
    case data(data: Data, contentType: String, filename: String)
}

@MainActor
public final class LanSyncServer: ObservableObject {
    public nonisolated static let maxFileUploadBytes = 100 * 1024 * 1024
    public nonisolated static let maxImageUploadBytes = 25 * 1024 * 1024
    public nonisolated static let maxTextUploadBytes = 2 * 1024 * 1024
    public nonisolated static let bonjourServiceType = "_clipo-sync._tcp"
    private nonisolated static let streamChunkBytes = 256 * 1024

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var activePort: Int = 52780
    @Published public private(set) var localIPv4: String?
    @Published public private(set) var connectedDevices: [ConnectedRemoteDevice] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var lastReceivedText: String?
    @Published public private(set) var lastReceivedAt: Date?

    public var onPingRequest: (() -> LanSyncPingResponse)?
    public var onTextReceived: ((LanSyncTextRequest) async -> LanSyncResultResponse)?
    public var onImageReceived: ((Data, String?, String, RemoteRequestedAction?) async -> LanSyncResultResponse)?
    public var onFileReceived: ((Data, String?, String, RemoteRequestedAction?) async -> LanSyncResultResponse)?
    public var onInboxRequest: (() -> LanSyncInboxResponse)?
    public var onHistoryRequest: ((Int) async -> LanSyncHistoryResponse)?
    public var onTransferBlobRequest: ((String) async -> LanSyncBlobPayload?)?
    public var onHistoryItemBlobRequest: ((String) async -> LanSyncBlobPayload?)?

    private let settings: AppSettings
    private let queue = DispatchQueue(label: "com.clipo.lansync.server", qos: .userInitiated)
    private var listener: NWListener?
    private var activeConnections: [String: ClientConnectionContext] = [:]
    private var webSocketConnections: [String: ClientConnectionContext] = [:]

    public init(settings: AppSettings) {
        self.settings = settings
        self.activePort = settings.lanSyncPort
        self.localIPv4 = Self.detectPrimaryLocalIPv4()
    }

    public var hostDisplayName: String {
        let name = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Mac" : name
    }

    public var pairingPayload: LanSyncPairingPayload? {
        guard let ip = localIPv4, !ip.isEmpty else { return nil }
        return LanSyncPairingPayload(
            deviceId: settings.lanSyncDeviceId,
            deviceName: hostDisplayName,
            host: ip,
            port: activePort,
            token: settings.lanSyncToken
        )
    }

    public func refreshLocalIP() {
        localIPv4 = Self.detectPrimaryLocalIPv4()
    }

    public func start() {
        stop()
        refreshLocalIP()
        lastError = nil

        let desiredPort = settings.lanSyncPort
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = false

        do {
            let nwListener: NWListener
            if let port = NWEndpoint.Port(rawValue: UInt16(clamping: desiredPort)), desiredPort >= 1024 {
                nwListener = try NWListener(using: params, on: port)
            } else {
                nwListener = try NWListener(using: params)
            }

            var txtRecord = NWTXTRecord()
            txtRecord["v"] = "1"
            txtRecord["id"] = settings.lanSyncDeviceId
            txtRecord["name"] = hostDisplayName
            nwListener.service = NWListener.Service(
                name: hostDisplayName,
                type: Self.bonjourServiceType,
                domain: nil,
                txtRecord: txtRecord
            )

            nwListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        if let boundPort = nwListener.port?.rawValue {
                            self.activePort = Int(boundPort)
                        }
                        self.localIPv4 = Self.detectPrimaryLocalIPv4()
                        self.lastError = nil
                    case .failed(let error):
                        self.isRunning = false
                        self.lastError = error.localizedDescription
                        NSLog("[Clipo LanSync] Listener failed: \(error.localizedDescription)")
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            self.listener = nwListener
            nwListener.start(queue: queue)
        } catch {
            self.isRunning = false
            self.lastError = error.localizedDescription
            NSLog("[Clipo LanSync] Failed to create listener: \(error.localizedDescription)")
        }
    }

    public func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        let contexts = activeConnections.values
        activeConnections.removeAll()
        webSocketConnections.removeAll()
        for ctx in contexts {
            ctx.connection.cancel()
        }
        connectedDevices.removeAll()
        isRunning = false
    }

    public func disconnectAllClients() {
        let contexts = activeConnections.values
        activeConnections.removeAll()
        webSocketConnections.removeAll()
        for ctx in contexts {
            ctx.connection.cancel()
        }
        connectedDevices.removeAll()
    }

    /// Broadcasts a JSON envelope to all currently connected WebSocket clients (Mac -> Phone real-time push).
    @discardableResult
    public func broadcastWebSocketJSON<T: Encodable>(_ payload: T) -> Int {
        guard let data = try? JSONEncoder().encode(payload) else { return 0 }
        let frame = WebSocketFrameCodec.encodeServerFrame(opcode: .text, payload: data)
        let targets = Array(webSocketConnections.values)
        for ctx in targets {
            ctx.connection.send(content: frame, completion: .contentProcessed { _ in })
        }
        return targets.count
    }

    public func recordDeliverySummary(_ summary: String) {
        lastReceivedText = summary
        lastReceivedAt = Date()
    }

    // MARK: - QR Code Generation

    public static func generateQRCodeImage(from string: String, size: CGFloat = 180) -> NSImage? {
        guard !string.isEmpty,
              let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }

        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = max(1.0, floor(size * 2.0 / max(extent.width, extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
        return nsImage
    }

    // MARK: - Local IPv4 Discovery

    public nonisolated static func detectPrimaryLocalIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var candidates: [(name: String, ip: String, priority: Int)] = []

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = current.pointee.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if result == 0 {
                    let ip = String(cString: hostBuffer)
                    let name = String(cString: current.pointee.ifa_name)
                    if !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                        let priority: Int
                        if name == "en0" {
                            priority = 0
                        } else if name == "en1" {
                            priority = 1
                        } else if name.hasPrefix("en") {
                            priority = 2
                        } else if name.hasPrefix("bridge") || name.hasPrefix("utun") || name.hasPrefix("awdl") {
                            priority = 10
                        } else {
                            priority = 5
                        }
                        candidates.append((name: name, ip: ip, priority: priority))
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }

        return candidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.name < rhs.name
        }.first?.ip
    }

    // MARK: - Connection Handling

    private nonisolated func handleNewConnection(_ connection: NWConnection) {
        let connId = UUID().uuidString
        let remoteAddr = Self.endpointAddress(connection.endpoint)
        let ctx = ClientConnectionContext(id: connId, connection: connection, remoteAddress: remoteAddr)

        Task { @MainActor [weak self] in
            self?.activeConnections[connId] = ctx
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.removeConnection(id: connId)
                }
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveHTTPData(for: ctx)
    }

    private func removeConnection(id: String) {
        activeConnections.removeValue(forKey: id)
        webSocketConnections.removeValue(forKey: id)
        connectedDevices.removeAll { $0.id == id }
    }

    private func registerWebSocketClient(ctx: ClientConnectionContext, name: String) {
        webSocketConnections[ctx.id] = ctx
        connectedDevices.removeAll { $0.id == ctx.id }
        connectedDevices.append(
            ConnectedRemoteDevice(id: ctx.id, name: name, address: ctx.remoteAddress, connectedAt: Date())
        )
    }

    private nonisolated func receiveHTTPData(for ctx: ClientConnectionContext) {
        ctx.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data, !data.isEmpty {
                ctx.buffer.append(data)
            }

            let parseState = HTTPWireCodec.parseRequest(
                from: ctx.buffer,
                maxBodyBytes: Self.maxFileUploadBytes
            )

            switch parseState {
            case .incomplete:
                if isComplete || error != nil {
                    ctx.connection.cancel()
                } else {
                    self.receiveHTTPData(for: ctx)
                }

            case .payloadTooLarge:
                self.sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 413,
                    reason: "Payload Too Large",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Payload exceeds limit")
                )

            case .malformed:
                self.sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 400,
                    reason: "Bad Request",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Malformed HTTP request")
                )

            case .complete(let request):
                Task { @MainActor [weak self] in
                    guard let self else {
                        ctx.connection.cancel()
                        return
                    }
                    await self.routeHTTPRequest(request, ctx: ctx)
                }
            }
        }
    }

    private func routeHTTPRequest(_ request: ParsedHTTPRequest, ctx: ClientConnectionContext) async {
        // Authenticate every endpoint with the active pairing token.
        let expectedToken = settings.lanSyncToken
        guard let providedToken = request.bearerToken,
              !expectedToken.isEmpty,
              Self.constantTimeEquals(providedToken, expectedToken) else {
            sendJSONAndClose(
                connection: ctx.connection,
                statusCode: 401,
                reason: "Unauthorized",
                payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Invalid or missing token")
            )
            return
        }

        // WebSocket upgrade for live presence heartbeat & future bidirectional sync
        if request.path == "/v1/ws" && request.isWebSocketUpgrade,
           let wsKey = request.headers["sec-websocket-key"] {
            let upgradeResponse = HTTPWireCodec.buildWebSocketUpgradeResponse(for: wsKey)
            let deviceName = request.queryItems["deviceName"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (deviceName?.isEmpty == false) ? deviceName! : (request.headers["x-device-name"] ?? "Phone")

            registerWebSocketClient(ctx: ctx, name: displayName)

            ctx.buffer.removeAll()
            ctx.connection.send(content: upgradeResponse, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    ctx.connection.cancel()
                    return
                }
                guard let self else { return }
                let welcomeJSON = "{\"type\":\"connected\",\"protocolVersion\":1}"
                let welcomeFrame = WebSocketFrameCodec.encodeServerFrame(
                    opcode: .text,
                    payload: Data(welcomeJSON.utf8)
                )
                ctx.connection.send(content: welcomeFrame, completion: .contentProcessed { _ in })
                self.receiveWebSocketData(for: ctx)
            })
            return
        }

        // REST endpoints
        switch (request.method, request.path) {
        case ("GET", "/v1/ping"):
            let ping = onPingRequest?() ?? LanSyncPingResponse(
                deviceId: settings.lanSyncDeviceId,
                deviceName: hostDisplayName,
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0",
                supportsAutoPaste: !BuildChannel.isAppStore,
                accessibilityTrusted: false,
                allowAutoEnter: settings.effectiveLanSyncAllowAutoEnter,
                defaultTextAction: settings.effectiveLanSyncTextAction.rawValue,
                defaultImageAction: settings.effectiveLanSyncImageAction.rawValue
            )
            sendJSONAndClose(connection: ctx.connection, statusCode: 200, reason: "OK", payload: ping)

        case ("POST", "/v1/text"):
            guard request.body.count <= Self.maxTextUploadBytes else {
                sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 413,
                    reason: "Payload Too Large",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Text too large")
                )
                return
            }
            guard let decoded = try? JSONDecoder().decode(LanSyncTextRequest.self, from: request.body) else {
                sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 400,
                    reason: "Bad Request",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Invalid JSON body")
                )
                return
            }
            let result = await (onTextReceived?(decoded) ?? LanSyncResultResponse(ok: false, outcome: "error", message: "Handler unavailable"))
            sendJSONAndClose(
                connection: ctx.connection,
                statusCode: result.ok ? 200 : 400,
                reason: result.ok ? "OK" : "Bad Request",
                payload: result
            )

        case ("POST", "/v1/image"):
            guard !request.body.isEmpty, request.body.count <= Self.maxImageUploadBytes else {
                sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 400,
                    reason: "Bad Request",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Empty or oversized image")
                )
                return
            }
            let rawDeviceName = request.headers["x-device-name"]?.removingPercentEncoding ?? request.headers["x-device-name"] ?? "Phone"
            let deviceName = rawDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Phone" : rawDeviceName
            let rawFilename = request.headers["x-filename"]?.removingPercentEncoding ?? request.headers["x-filename"]
            let requestedAction = request.headers["x-action"].flatMap { RemoteRequestedAction(rawValue: $0) }
            let result = await (onImageReceived?(request.body, rawFilename, deviceName, requestedAction)
                ?? LanSyncResultResponse(ok: false, outcome: "error", message: "Handler unavailable"))
            sendJSONAndClose(
                connection: ctx.connection,
                statusCode: result.ok ? 200 : 400,
                reason: result.ok ? "OK" : "Bad Request",
                payload: result
            )

        case ("POST", "/v1/file"):
            guard !request.body.isEmpty, request.body.count <= Self.maxFileUploadBytes else {
                sendJSONAndClose(
                    connection: ctx.connection,
                    statusCode: 400,
                    reason: "Bad Request",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Empty or oversized file")
                )
                return
            }
            let rawDeviceName = request.headers["x-device-name"]?.removingPercentEncoding ?? request.headers["x-device-name"] ?? "Phone"
            let deviceName = rawDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Phone" : rawDeviceName
            let rawFilename = request.headers["x-filename"]?.removingPercentEncoding ?? request.headers["x-filename"]
            let requestedAction = request.headers["x-action"].flatMap { RemoteRequestedAction(rawValue: $0) }
            let result = await (onFileReceived?(request.body, rawFilename, deviceName, requestedAction)
                ?? LanSyncResultResponse(ok: false, outcome: "error", message: "Handler unavailable"))
            sendJSONAndClose(
                connection: ctx.connection,
                statusCode: result.ok ? 200 : 400,
                reason: result.ok ? "OK" : "Bad Request",
                payload: result
            )

        case ("GET", "/v1/inbox"):
            let inbox = onInboxRequest?() ?? LanSyncInboxResponse(items: [])
            sendJSONAndClose(connection: ctx.connection, statusCode: 200, reason: "OK", payload: inbox)

        case ("GET", "/v1/history"):
            let requestedLimit = Int(request.queryItems["limit"] ?? "20") ?? 20
            let clamped = min(max(requestedLimit, 1), 30)
            let history = await (onHistoryRequest?(clamped) ?? LanSyncHistoryResponse(enabled: false, items: []))
            sendJSONAndClose(connection: ctx.connection, statusCode: 200, reason: "OK", payload: history)

        default:
            if request.method == "GET",
               request.path.hasPrefix("/v1/transfers/"),
               request.path.hasSuffix("/blob") {
                let startIdx = request.path.index(request.path.startIndex, offsetBy: "/v1/transfers/".count)
                let endIdx = request.path.index(request.path.endIndex, offsetBy: -"/blob".count)
                let transferId = String(request.path[startIdx..<endIdx])
                if let blob = await onTransferBlobRequest?(transferId) {
                    sendBlobAndClose(connection: ctx.connection, payload: blob)
                    return
                }
            } else if request.method == "GET",
                      request.path.hasPrefix("/v1/items/"),
                      request.path.hasSuffix("/blob") {
                let startIdx = request.path.index(request.path.startIndex, offsetBy: "/v1/items/".count)
                let endIdx = request.path.index(request.path.endIndex, offsetBy: -"/blob".count)
                let itemId = String(request.path[startIdx..<endIdx])
                if let blob = await onHistoryItemBlobRequest?(itemId) {
                    sendBlobAndClose(connection: ctx.connection, payload: blob)
                    return
                }
            }
            sendJSONAndClose(
                connection: ctx.connection,
                statusCode: 404,
                reason: "Not Found",
                payload: LanSyncResultResponse(ok: false, outcome: "error", message: "Not Found")
            )
        }
    }

    private nonisolated func receiveWebSocketData(for ctx: ClientConnectionContext) {
        ctx.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data, !data.isEmpty {
                ctx.buffer.append(data)
            }

            while let frame = WebSocketFrameCodec.decodeNextFrame(from: &ctx.buffer) {
                switch frame.opcode {
                case .ping:
                    let pong = WebSocketFrameCodec.encodeServerFrame(opcode: .pong, payload: frame.payload)
                    ctx.connection.send(content: pong, completion: .contentProcessed { _ in })

                case .close:
                    let closeFrame = WebSocketFrameCodec.encodeServerFrame(opcode: .close, payload: Data())
                    ctx.connection.send(content: closeFrame, completion: .contentProcessed { _ in
                        ctx.connection.cancel()
                    })
                    return

                case .text:
                    if let text = String(data: frame.payload, encoding: .utf8),
                       text.contains("\"ping\"") {
                        let pongJSON = "{\"type\":\"pong\",\"ts\":\(Int64(Date().timeIntervalSince1970 * 1000))}"
                        let reply = WebSocketFrameCodec.encodeServerFrame(opcode: .text, payload: Data(pongJSON.utf8))
                        ctx.connection.send(content: reply, completion: .contentProcessed { _ in })
                    }

                case .binary, .continuation, .pong:
                    break
                }
            }

            if isComplete || error != nil {
                ctx.connection.cancel()
            } else {
                self.receiveWebSocketData(for: ctx)
            }
        }
    }

    private nonisolated func sendJSONAndClose<T: Encodable>(
        connection: NWConnection,
        statusCode: Int,
        reason: String,
        payload: T
    ) {
        let body = (try? JSONEncoder().encode(payload)) ?? Data("{}".utf8)
        let rawResponse = HTTPWireCodec.buildJSONResponse(
            statusCode: statusCode,
            reasonPhrase: reason,
            body: body
        )
        connection.send(content: rawResponse, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private nonisolated func sendBlobAndClose(
        connection: NWConnection,
        payload: LanSyncBlobPayload
    ) {
        switch payload {
        case .data(let body, let contentType, let filename):
            let rawResponse = HTTPWireCodec.buildBinaryResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: contentType,
                filename: filename,
                body: body
            )
            connection.send(content: rawResponse, completion: .contentProcessed { _ in
                connection.cancel()
            })

        case .file(let url, let contentType, let filename, let fileSize):
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                sendJSONAndClose(
                    connection: connection,
                    statusCode: 404,
                    reason: "Not Found",
                    payload: LanSyncResultResponse(ok: false, outcome: "error", message: "File unreadable")
                )
                return
            }
            let headers = HTTPWireCodec.buildBinaryHeaders(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: contentType,
                filename: filename,
                contentLength: fileSize
            )
            connection.send(content: headers, completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                self.streamNextFileChunk(handle: handle, connection: connection)
            })
        }
    }

    private nonisolated func streamNextFileChunk(handle: FileHandle, connection: NWConnection) {
        queue.async { [weak self] in
            guard let self else {
                try? handle.close()
                connection.cancel()
                return
            }
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: Self.streamChunkBytes) ?? Data()
            } catch {
                try? handle.close()
                connection.cancel()
                return
            }
            if chunk.isEmpty {
                try? handle.close()
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
                return
            }
            connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                self.streamNextFileChunk(handle: handle, connection: connection)
            })
        }
    }

    private nonisolated static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private nonisolated static func endpointAddress(_ endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return "LAN"
        }
    }
}

private final class ClientConnectionContext: @unchecked Sendable {
    let id: String
    let connection: NWConnection
    let remoteAddress: String
    var buffer = Data()

    init(id: String, connection: NWConnection, remoteAddress: String) {
        self.id = id
        self.connection = connection
        self.remoteAddress = remoteAddress
    }
}

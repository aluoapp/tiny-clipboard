import AppKit
import Foundation
import ImageIO
import SwiftUI
import TinyClipboardCore
import UniformTypeIdentifiers

/// Bridges incoming LAN Sync text/image payloads into Clipo's SQLite history, ImageStore,
/// system pasteboard, optional auto-paste/enter, and subtle delivery HUD.
@MainActor
public final class RemoteIngestCoordinator {
    private nonisolated static let remoteSourceBundleID = "com.clipo.remote"

    private let settings: AppSettings
    private let database: DatabaseManager
    private let imageStore: ImageStore
    private let pasteService: PasteService
    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private let hotkeyManager: HotkeyManager
    private let server: LanSyncServer
    private let hudController = RemoteDeliveryHUDController()
    private let ioQueue = DispatchQueue(label: "com.clipo.remote.ingest", qos: .userInitiated)

    public init(
        settings: AppSettings,
        database: DatabaseManager,
        imageStore: ImageStore,
        pasteService: PasteService,
        store: ClipboardStore,
        monitor: ClipboardMonitor,
        hotkeyManager: HotkeyManager,
        server: LanSyncServer
    ) {
        self.settings = settings
        self.database = database
        self.imageStore = imageStore
        self.pasteService = pasteService
        self.store = store
        self.monitor = monitor
        self.hotkeyManager = hotkeyManager
        self.server = server

        bindServerHandlers()
    }

    private func bindServerHandlers() {
        server.onPingRequest = { [weak self] in
            guard let self else {
                return LanSyncPingResponse(
                    deviceId: "",
                    deviceName: "Mac",
                    appVersion: "1.3.0",
                    supportsAutoPaste: !BuildChannel.isAppStore,
                    accessibilityTrusted: false,
                    allowAutoEnter: false,
                    defaultTextAction: RemoteReceiveAction.copyOnly.rawValue,
                    defaultImageAction: RemoteReceiveAction.copyOnly.rawValue
                )
            }
            return LanSyncPingResponse(
                deviceId: self.settings.lanSyncDeviceId,
                deviceName: self.server.hostDisplayName,
                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0",
                supportsAutoPaste: !BuildChannel.isAppStore,
                accessibilityTrusted: self.pasteService.isAccessibilityTrusted,
                allowAutoEnter: self.settings.effectiveLanSyncAllowAutoEnter,
                defaultTextAction: self.settings.effectiveLanSyncTextAction.rawValue,
                defaultImageAction: self.settings.effectiveLanSyncImageAction.rawValue,
                saveDirectoryPath: self.settings.lanSyncSaveDirectoryDisplayPath
            )
        }

        server.onTextReceived = { [weak self] request in
            guard let self else {
                return LanSyncResultResponse(ok: false, outcome: "error", message: "Unavailable")
            }
            return await self.handleIncomingText(request)
        }

        server.onImageReceived = { [weak self] data, filename, deviceName, requestedAction in
            guard let self else {
                return LanSyncResultResponse(ok: false, outcome: "error", message: "Unavailable")
            }
            return await self.handleIncomingImage(
                data: data,
                filename: filename,
                deviceName: deviceName,
                requestedAction: requestedAction
            )
        }

        server.onFileReceived = { [weak self] data, filename, deviceName, requestedAction in
            guard let self else {
                return LanSyncResultResponse(ok: false, outcome: "error", message: "Unavailable")
            }
            return await self.handleIncomingFile(
                data: data,
                filename: filename,
                deviceName: deviceName,
                requestedAction: requestedAction
            )
        }
    }

    private func handleIncomingText(_ request: LanSyncTextRequest) async -> LanSyncResultResponse {
        let rawText = request.text
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return LanSyncResultResponse(ok: false, outcome: "error", message: "Empty text")
        }

        let sourceName = {
            let trimmed = request.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? "Phone" : trimmed
        }()

        let db = self.database
        let imgStore = self.imageStore
        let maxCount = self.settings.maxHistoryCount
        let retentionDays = self.settings.retentionDays

        let persisted: ClipboardItem? = await withCheckedContinuation { continuation in
            ioQueue.async {
                do {
                    let byteCount = rawText.utf8.count
                    let type: ClipboardItemType = ContentHasher.isWebURL(rawText) ? .link : .text
                    let hash = ContentHasher.sha256(string: rawText, prefix: "text")
                    let item = ClipboardItem(
                        contentHash: hash,
                        type: type,
                        textContent: rawText,
                        sourceApp: sourceName,
                        sourceBundleID: Self.remoteSourceBundleID,
                        byteSize: byteCount
                    )
                    let result = try db.upsert(item)
                    let pruned = try db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays)
                    if !pruned.isEmpty {
                        imgStore.deleteFiles(relativePaths: pruned)
                    }
                    continuation.resume(returning: result.item)
                } catch {
                    NSLog("[Clipo LanSync] Failed to persist remote text: \(error.localizedDescription)")
                    continuation.resume(returning: nil)
                }
            }
        }

        guard let item = persisted else {
            return LanSyncResultResponse(ok: false, outcome: "error", message: "Database write failed")
        }

        store.ingestLiveItem(item)

        let resolved = resolveAction(
            requested: request.action,
            defaultAction: settings.effectiveLanSyncTextAction
        )
        let outcome = executePasteAction(item: item, resolved: resolved)
        let preview = String(rawText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
        server.recordDeliverySummary("\(sourceName): \(preview)")
        showHUDIfEnabled(sourceName: sourceName, isImage: false, outcome: outcome)

        return LanSyncResultResponse(
            ok: true,
            outcome: outcome.wireValue,
            itemId: item.id.uuidString,
            message: outcome.hudMessage(language: settings.resolvedLanguage)
        )
    }

    private func handleIncomingImage(
        data: Data,
        filename: String?,
        deviceName: String,
        requestedAction: RemoteRequestedAction?
    ) async -> LanSyncResultResponse {
        let db = self.database
        let imgStore = self.imageStore
        let maxCount = self.settings.maxHistoryCount
        let retentionDays = self.settings.retentionDays
        let shouldSaveToFolder = self.settings.lanSyncSaveImagesToFolder
        let saveDirTarget = self.settings.resolvedLanSyncSaveDirectoryURL()

        let persisted: (item: ClipboardItem, savedURL: URL?)? = await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let pngData = Self.normalizeImageToUprightPNG(data) else {
                    continuation.resume(returning: nil)
                    return
                }

                var savedFileURL: URL?
                if shouldSaveToFolder {
                    let baseName = LanSyncFileSanitizer.sanitizeFilename(
                        filename,
                        defaultPrefix: "image",
                        defaultExtension: "png"
                    )
                    // Ensure normalized PNG bytes carry a .png extension
                    let nsBase = baseName as NSString
                    let pngFilename = nsBase.pathExtension.lowercased() == "png"
                        ? baseName
                        : "\(nsBase.deletingPathExtension).png"
                    savedFileURL = try? Self.writeDataToSaveDirectory(
                        pngData,
                        filename: pngFilename,
                        target: saveDirTarget
                    )
                }

                do {
                    let hash = ContentHasher.sha256(data: pngData, prefix: "image")
                    var newlySavedPaths: [String] = []
                    let item: ClipboardItem
                    if try db.exists(contentHash: hash) {
                        item = ClipboardItem(
                            contentHash: hash,
                            type: .image,
                            sourceApp: deviceName,
                            sourceBundleID: Self.remoteSourceBundleID,
                            byteSize: pngData.count
                        )
                    } else {
                        let id = UUID()
                        let stored = try imgStore.saveImage(pngData: pngData, id: id)
                        newlySavedPaths.append(stored.imageRelativePath)
                        if let thumb = stored.thumbRelativePath {
                            newlySavedPaths.append(thumb)
                        }
                        item = ClipboardItem(
                            id: id,
                            contentHash: hash,
                            type: .image,
                            imagePath: stored.imageRelativePath,
                            thumbPath: stored.thumbRelativePath,
                            sourceApp: deviceName,
                            sourceBundleID: Self.remoteSourceBundleID,
                            byteSize: stored.byteSize,
                            imageWidth: stored.width > 0 ? stored.width : nil,
                            imageHeight: stored.height > 0 ? stored.height : nil
                        )
                    }

                    let result = try db.upsert(item)
                    if result.wasDeduplicated && !newlySavedPaths.isEmpty {
                        imgStore.deleteFiles(relativePaths: newlySavedPaths)
                    }
                    let pruned = try db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays)
                    if !pruned.isEmpty {
                        imgStore.deleteFiles(relativePaths: pruned)
                    }
                    continuation.resume(returning: (result.item, savedFileURL))
                } catch {
                    NSLog("[Clipo LanSync] Failed to persist remote image: \(error.localizedDescription)")
                    continuation.resume(returning: nil)
                }
            }
        }

        guard let persisted else {
            return LanSyncResultResponse(ok: false, outcome: "error", message: "Unsupported image format")
        }

        let item = persisted.item
        let savedURL = persisted.savedURL
        store.ingestLiveItem(item)

        let resolved = resolveAction(
            requested: requestedAction,
            defaultAction: settings.effectiveLanSyncImageAction
        )
        let outcome = executePasteAction(item: item, resolved: resolved)
        let dimLabel = (item.imageWidth != nil && item.imageHeight != nil)
            ? "\(item.imageWidth!)×\(item.imageHeight!)"
            : "Image"
        server.recordDeliverySummary("\(deviceName): [\(dimLabel)]")

        let lang = settings.resolvedLanguage
        if let savedURL {
            if settings.lanSyncShowHUD {
                let prefix = L10n.string("sync.hud.image_prefix", language: lang)
                let msg = L10n.string("sync.outcome.saved_copied", language: lang)
                hudController.show(
                    message: "\(deviceName) · \(prefix)\(savedURL.lastPathComponent) (\(msg))",
                    symbolName: "folder.fill.badge.plus"
                )
            }
            return LanSyncResultResponse(
                ok: true,
                outcome: outcome == .historyOnly ? "saved_only" : "saved_and_copied",
                itemId: item.id.uuidString,
                savedPath: savedURL.path,
                message: "\(L10n.string("sync.outcome.saved_copied", language: lang)) (\(savedURL.lastPathComponent))"
            )
        } else {
            showHUDIfEnabled(sourceName: deviceName, isImage: true, outcome: outcome)
            return LanSyncResultResponse(
                ok: true,
                outcome: outcome.wireValue,
                itemId: item.id.uuidString,
                message: outcome.hudMessage(language: lang)
            )
        }
    }

    private func handleIncomingFile(
        data: Data,
        filename: String?,
        deviceName: String,
        requestedAction: RemoteRequestedAction?
    ) async -> LanSyncResultResponse {
        let db = self.database
        let imgStore = self.imageStore
        let maxCount = self.settings.maxHistoryCount
        let retentionDays = self.settings.retentionDays
        let saveDirTarget = self.settings.resolvedLanSyncSaveDirectoryURL()

        let persisted: (item: ClipboardItem, savedURL: URL)? = await withCheckedContinuation { continuation in
            ioQueue.async {
                do {
                    let safeName = LanSyncFileSanitizer.sanitizeFilename(filename, defaultPrefix: "file", defaultExtension: "")
                    let savedURL = try Self.writeDataToSaveDirectory(data, filename: safeName, target: saveDirTarget)
                    let hash = ContentHasher.sha256(string: savedURL.path, prefix: "file")
                    let item = ClipboardItem(
                        contentHash: hash,
                        type: .file,
                        textContent: savedURL.path,
                        fileURLs: [savedURL.path],
                        sourceApp: deviceName,
                        sourceBundleID: Self.remoteSourceBundleID,
                        byteSize: data.count
                    )
                    let result = try db.upsert(item)
                    let pruned = try db.pruneExpired(maxCount: maxCount, retentionDays: retentionDays)
                    if !pruned.isEmpty {
                        imgStore.deleteFiles(relativePaths: pruned)
                    }
                    continuation.resume(returning: (result.item, savedURL))
                } catch {
                    NSLog("[Clipo LanSync] Failed to save remote file: \(error.localizedDescription)")
                    continuation.resume(returning: nil)
                }
            }
        }

        guard let persisted else {
            return LanSyncResultResponse(ok: false, outcome: "error", message: "Failed to save file to destination folder")
        }

        let item = persisted.item
        let savedURL = persisted.savedURL
        store.ingestLiveItem(item)

        let effectiveAction: RemoteReceiveAction
        switch requestedAction ?? .default {
        case .historyOnly:
            effectiveAction = .historyOnly
        default:
            effectiveAction = .copyOnly
        }
        let outcome = executePasteAction(
            item: item,
            resolved: ResolvedRemoteAction(receiveAction: effectiveAction, autoEnter: false)
        )

        let lang = settings.resolvedLanguage
        server.recordDeliverySummary("\(deviceName): \(savedURL.lastPathComponent)")
        if settings.lanSyncShowHUD {
            let prefix = L10n.string("sync.hud.file_prefix", language: lang)
            let statusLabel = outcome == .historyOnly
                ? L10n.string("sync.outcome.saved_only", language: lang)
                : L10n.string("sync.outcome.saved_copied", language: lang)
            hudController.show(
                message: "\(deviceName) · \(prefix)\(savedURL.lastPathComponent) (\(statusLabel))",
                symbolName: "folder.fill.badge.plus"
            )
        }

        let responseOutcome = outcome == .historyOnly ? "saved_only" : "saved_and_copied"
        let responseMessage = "\(L10n.string(outcome == .historyOnly ? "sync.outcome.saved_only" : "sync.outcome.saved_copied", language: lang)) (\(savedURL.lastPathComponent))"
        return LanSyncResultResponse(
            ok: true,
            outcome: responseOutcome,
            itemId: item.id.uuidString,
            savedPath: savedURL.path,
            message: responseMessage
        )
    }

    private nonisolated static func writeDataToSaveDirectory(
        _ data: Data,
        filename: String,
        target: (url: URL, isSecurityScoped: Bool)
    ) throws -> URL {
        let accessed = target.isSecurityScoped ? target.url.startAccessingSecurityScopedResource() : false
        defer {
            if accessed {
                target.url.stopAccessingSecurityScopedResource()
            }
        }
        try FileManager.default.createDirectory(at: target.url, withIntermediateDirectories: true)
        let destination = LanSyncFileSanitizer.uniqueDestinationURL(in: target.url, filename: filename)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    private struct ResolvedRemoteAction {
        let receiveAction: RemoteReceiveAction
        let autoEnter: Bool
    }

    private func resolveAction(
        requested: RemoteRequestedAction?,
        defaultAction: RemoteReceiveAction
    ) -> ResolvedRemoteAction {
        let allowEnter = settings.effectiveLanSyncAllowAutoEnter
        switch requested ?? .default {
        case .default:
            return ResolvedRemoteAction(receiveAction: defaultAction, autoEnter: false)
        case .copyOnly:
            return ResolvedRemoteAction(receiveAction: .copyOnly, autoEnter: false)
        case .historyOnly:
            return ResolvedRemoteAction(receiveAction: .historyOnly, autoEnter: false)
        case .pasteNow:
            return ResolvedRemoteAction(receiveAction: .pasteDirectly, autoEnter: false)
        case .pasteAndEnter:
            return ResolvedRemoteAction(receiveAction: .pasteDirectly, autoEnter: allowEnter)
        }
    }

    private func executePasteAction(item: ClipboardItem, resolved: ResolvedRemoteAction) -> RemotePasteOutcome {
        if resolved.receiveAction == .pasteDirectly {
            hotkeyManager.suppressTriggers(for: 0.35)
        }
        return pasteService.performRemoteAction(
            item: item,
            receiveAction: resolved.receiveAction,
            autoEnter: resolved.autoEnter,
            onSelfWrite: { [weak self] changeCount in
                self?.monitor.markSelfWrite(changeCount: changeCount)
            }
        )
    }

    private func showHUDIfEnabled(sourceName: String, isImage: Bool, outcome: RemotePasteOutcome) {
        guard settings.lanSyncShowHUD else { return }
        let lang = settings.resolvedLanguage
        let prefix = isImage
            ? L10n.string("sync.hud.image_prefix", language: lang)
            : L10n.string("sync.hud.text_prefix", language: lang)
        let title = "\(sourceName) · \(prefix)\(outcome.hudMessage(language: lang))"
        hudController.show(message: title, symbolName: outcome.hudSymbol)
    }

    /// Transcodes JPEG / HEIC / WebP / PNG into upright PNG (respecting EXIF orientation).
    private nonisolated static func normalizeImageToUprightPNG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let uti = CGImageSourceGetType(source) as String?

        // Fast path: already an upright PNG
        if uti == UTType.png.identifier && orientation == 1 {
            return data
        }

        let maxDim = max(
            (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0,
            (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        )

        let cgImage: CGImage?
        if orientation != 1 && maxDim > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim
            ]
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }

        guard let finalImage = cgImage else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, finalImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}

// MARK: - Non-Activating Subtle Delivery HUD

@MainActor
private final class RemoteDeliveryHUDController {
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    func show(message: String, symbolName: String) {
        dismissWork?.cancel()

        let hudView = HStack(spacing: 8) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )

        let hosting = NSHostingView(rootView: hudView)
        let fitting = hosting.fittingSize
        let width = min(max(fitting.width + 6, 160), 420)
        let height = max(fitting.height + 4, 38)

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: visibleFrame.midX - width / 2,
            y: visibleFrame.maxY - height - 24
        )

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            let created = NSPanel(
                contentRect: NSRect(origin: origin, size: NSSize(width: width, height: height)),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.level = .statusBar
            created.ignoresMouseEvents = true
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            self.panel = created
            p = created
        }

        p.contentView = hosting
        p.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        p.alphaValue = 1.0
        p.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}

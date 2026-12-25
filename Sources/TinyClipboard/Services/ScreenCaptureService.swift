import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import TinyClipboardCore
import UniformTypeIdentifiers

public struct CapturedWindowInfo: Sendable {
    public let windowID: CGWindowID
    public let appKitFrame: CGRect
    public let ownerName: String
    public let title: String
}

public struct ScreenSnapshot {
    public let screen: NSScreen
    public let displayID: CGDirectDisplayID
    public let image: CGImage
    public let backingScale: CGFloat
    /// Screen frame in AppKit global coordinates (origin bottom-left of primary display).
    public let appKitFrame: CGRect
}

@MainActor
public final class ScreenCaptureService {
    public static let shared = ScreenCaptureService()

    private init() {}

    // MARK: - Permissions

    public var hasScreenRecordingPermission: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    public func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Coordinate Conversion

    /// Height of the primary display (the one containing AppKit origin `(0, 0)`).
    public static var primaryScreenHeight: CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? 900
    }

    /// Converts an AppKit global rect (bottom-left origin, +y up) to Quartz display rect (top-left origin, +y down).
    public static func quartzRect(fromAppKit rect: CGRect) -> CGRect {
        let primaryH = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: primaryH - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Converts a Quartz display rect (top-left origin, +y down) to AppKit global rect (bottom-left origin, +y up).
    public static func appKitRect(fromQuartz rect: CGRect) -> CGRect {
        let primaryH = primaryScreenHeight
        return CGRect(
            x: rect.origin.x,
            y: primaryH - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    // MARK: - Window Detection (for hover-to-highlight window capture)

    public static func onScreenWindows(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> [CapturedWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var result: [CapturedWindowInfo] = []
        result.reserveCapacity(list.count)

        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID else {
                continue
            }
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
            // Capture normal app windows, menus/popovers (layer 0 or Dock/status windows skipped)
            guard layer == 0 else { continue }
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { continue }

            guard let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let qRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  qRect.width >= 32, qRect.height >= 32 else {
                continue
            }

            let windowID = (entry[kCGWindowNumber as String] as? CGWindowID) ?? kCGNullWindowID
            let owner = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            let appKitFrame = appKitRect(fromQuartz: qRect)

            result.append(CapturedWindowInfo(
                windowID: windowID,
                appKitFrame: appKitFrame,
                ownerName: owner,
                title: title
            ))
        }
        return result
    }

    // MARK: - Full Multi-Display Snapshot

    public func captureAllScreens(excludingWindowIDs: [CGWindowID] = []) async -> [ScreenSnapshot] {
        let screens = NSScreen.screens
        var snapshots: [ScreenSnapshot] = []
        snapshots.reserveCapacity(screens.count)

        if #available(macOS 14.0, *) {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let ownPID = ProcessInfo.processInfo.processIdentifier
                let excludedWindows = content.windows.filter { win in
                    if let owner = win.owningApplication, owner.processID == ownPID {
                        return true
                    }
                    return excludingWindowIDs.contains(win.windowID)
                }

                for screen in screens {
                    let did = Self.displayID(for: screen)
                    guard let scDisplay = content.displays.first(where: { $0.displayID == did }) else {
                        continue
                    }
                    let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
                    let scale = max(1.0, screen.backingScaleFactor)
                    let config = SCStreamConfiguration()
                    config.width = Int((screen.frame.width * scale).rounded())
                    config.height = Int((screen.frame.height * scale).rounded())
                    config.showsCursor = false
                    config.capturesAudio = false
                    config.pixelFormat = kCVPixelFormatType_32BGRA

                    let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    snapshots.append(ScreenSnapshot(
                        screen: screen,
                        displayID: did,
                        image: cgImage,
                        backingScale: scale,
                        appKitFrame: screen.frame
                    ))
                }
                if !snapshots.isEmpty {
                    return snapshots
                }
            } catch {
                NSLog("[Clipo] ScreenCaptureKit full capture failed, falling back to CGWindowList: \(error.localizedDescription)")
            }
        }

        // Fallback for macOS 13 or transient SCK error
        for screen in screens {
            let did = Self.displayID(for: screen)
            let qRect = Self.quartzRect(fromAppKit: screen.frame)
            if let img = CGWindowListCreateImage(qRect, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution]) {
                snapshots.append(ScreenSnapshot(
                    screen: screen,
                    displayID: did,
                    image: img,
                    backingScale: max(1.0, screen.backingScaleFactor),
                    appKitFrame: screen.frame
                ))
            }
        }
        return snapshots
    }

    /// Captures a specific screen region (in AppKit global coordinates) excluding our own app windows.
    /// Ideal for high-frequency scrolling screenshot capture.
    public func captureRegion(appKitRect: CGRect, excludingWindowIDs: [CGWindowID] = []) async -> CGImage? {
        guard appKitRect.width >= 8, appKitRect.height >= 8 else { return nil }
        let qRect = Self.quartzRect(fromAppKit: appKitRect)

        // Find the screen holding the center of the rect
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens.first

        if #available(macOS 14.0, *), let screen = targetScreen {
            do {
                let did = Self.displayID(for: screen)
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                if let scDisplay = content.displays.first(where: { $0.displayID == did }) {
                    let ownPID = ProcessInfo.processInfo.processIdentifier
                    let ownApps = content.applications.filter { $0.processID == ownPID }
                    let excludedWindows = content.windows.filter { win in
                        if let owner = win.owningApplication, owner.processID == ownPID {
                            return true
                        }
                        return excludingWindowIDs.contains(win.windowID)
                    }
                    let screenQuartzFrame = Self.quartzRect(fromAppKit: screen.frame)
                    let localSourceRect = CGRect(
                        x: qRect.origin.x - screenQuartzFrame.origin.x,
                        y: qRect.origin.y - screenQuartzFrame.origin.y,
                        width: qRect.width,
                        height: qRect.height
                    ).intersection(CGRect(origin: .zero, size: screenQuartzFrame.size))

                    guard !localSourceRect.isEmpty else { return nil }

                    let scale = max(1.0, screen.backingScaleFactor)
                    let filter = ownApps.isEmpty
                        ? SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
                        : SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.sourceRect = localSourceRect
                    config.width = max(1, Int((localSourceRect.width * scale).rounded()))
                    config.height = max(1, Int((localSourceRect.height * scale).rounded()))
                    config.showsCursor = false
                    config.capturesAudio = false
                    config.pixelFormat = kCVPixelFormatType_32BGRA

                    return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                }
            } catch {
                // Fall back quietly to CGWindowListCreateImage
            }
        }

        return CGWindowListCreateImage(qRect, .optionOnScreenBelowWindow, excludingWindowIDs.first ?? kCGNullWindowID, [.bestResolution])
            ?? CGWindowListCreateImage(qRect, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
    }

    /// Faster cached SCContentFilter session for smooth 12–15 fps scrolling capture.
    @available(macOS 14.0, *)
    @MainActor
    public final class ScrollingCaptureSession {
        private let filter: SCContentFilter
        private let config: SCStreamConfiguration

        public init?(appKitRect: CGRect, screen: NSScreen, content: SCShareableContent, extraExcludedIDs: [CGWindowID]) {
            let did = ScreenCaptureService.displayID(for: screen)
            guard let scDisplay = content.displays.first(where: { $0.displayID == did }) else { return nil }

            let ownPID = ProcessInfo.processInfo.processIdentifier
            let ownApps = content.applications.filter { $0.processID == ownPID }
            let excludedWindows = content.windows.filter { win in
                if let owner = win.owningApplication, owner.processID == ownPID {
                    return true
                }
                return extraExcludedIDs.contains(win.windowID)
            }

            let qRect = ScreenCaptureService.quartzRect(fromAppKit: appKitRect)
            let screenQuartzFrame = ScreenCaptureService.quartzRect(fromAppKit: screen.frame)
            let localSourceRect = CGRect(
                x: qRect.origin.x - screenQuartzFrame.origin.x,
                y: qRect.origin.y - screenQuartzFrame.origin.y,
                width: qRect.width,
                height: qRect.height
            ).intersection(CGRect(origin: .zero, size: screenQuartzFrame.size))

            guard !localSourceRect.isEmpty else { return nil }

            let scale = max(1.0, screen.backingScaleFactor)
            // Exclude Clipo's entire application process so newly created dashed frame / HUD / overlay
            // windows can NEVER leak into captured frames even if WindowServer hasn't refreshed window lists.
            if !ownApps.isEmpty {
                self.filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
            } else {
                self.filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            }
            let cfg = SCStreamConfiguration()
            cfg.sourceRect = localSourceRect
            cfg.width = max(1, Int((localSourceRect.width * scale).rounded()))
            cfg.height = max(1, Int((localSourceRect.height * scale).rounded()))
            cfg.showsCursor = false
            cfg.capturesAudio = false
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            self.config = cfg
        }

        public func grabFrame() async -> CGImage? {
            try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
    }

    @available(macOS 14.0, *)
    public func makeScrollingSession(appKitRect: CGRect, excludingWindowIDs: [CGWindowID] = []) async -> ScrollingCaptureSession? {
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens.first else {
            return nil
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return nil
        }
        return ScrollingCaptureSession(appKitRect: appKitRect, screen: screen, content: content, extraExcludedIDs: excludingWindowIDs)
    }

    // MARK: - Encoding & Utilities

    public static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func jpegData(from image: CGImage, quality: Double = 0.92) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    public static func playShutterSound() {
        if let sound = NSSound(named: NSSound.Name("Pop")) ?? NSSound(named: NSSound.Name("Tink")) {
            sound.volume = 0.45
            sound.play()
        } else {
            NSSound.beep()
        }
    }

    public static func samplePixelColor(in image: CGImage, topLeftPoint: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8, hex: String)? {
        let x = max(0, min(image.width - 1, Int(topLeftPoint.x)))
        let y = max(0, min(image.height - 1, Int(topLeftPoint.y)))
        guard let cropped = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ok = pixel.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return nil }
        let r = pixel[0], g = pixel[1], b = pixel[2]
        return (r, g, b, String(format: "#%02X%02X%02X", r, g, b))
    }
}

import AppKit
import ApplicationServices
import Foundation

/// Inspects the macOS Accessibility element under a drag-and-drop coordinate to distinguish between:
/// 1. Apps that genuinely inserted dropped text (WeChat, Chrome `<input>`, Safari, Notes) -> text changes.
/// 2. Apps that returned `op=1` (`.copy`) on `dragover` via a file-upload DropZone yet silently swallowed
///    `text/plain` on `drop` (e.g. Electron / VS Code / Antigravity custom chat inputs) -> text unchanged.
@MainActor
public final class AXDropVerifier {
    public struct Snapshot: Equatable {
        public let pid: pid_t
        public let ownerName: String
        public let role: String
        public let isTextDropCandidate: Bool
        public let text: String
    }

    private var warmedElectronPIDs: Set<pid_t> = []

    public init() {}

    /// Politely enables Chromium/Electron's Accessibility tree (`AXManualAccessibility`) at drag start
    /// so that by the time the user drops 300–600ms later, `AXUIElementCopyElementAtPosition` is instant.
    public func warmUpAccessibility(for pid: pid_t) {
        #if !APP_STORE
        guard AXIsProcessTrusted(), pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        guard !warmedElectronPIDs.contains(pid) else { return }
        warmedElectronPIDs.insert(pid)
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        #endif
    }

    public func warmUpFrontmostApp() {
        if let front = NSWorkspace.shared.frontmostApplication {
            warmUpAccessibility(for: front.processIdentifier)
        }
    }

    /// Captures a lightweight (<1ms) text snapshot of the third-party app element directly under `mouseLocation`.
    public func captureSnapshot(atMouseLocation mouseLocation: NSPoint) -> Snapshot? {
        #if APP_STORE
        return nil
        #else
        guard AXIsProcessTrusted(),
              let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }

        let cgPoint = CGPoint(x: mouseLocation.x, y: primaryHeight - mouseLocation.y)
        guard let hit = Self.thirdPartyWindowInfo(atCGPoint: cgPoint) else {
            return nil
        }

        warmUpAccessibility(for: hit.pid)

        let appElem = AXUIElementCreateApplication(hit.pid)
        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(appElem, Float(cgPoint.x), Float(cgPoint.y), &elementRef)

        // Fallback to the app's focused UI element if hit-testing returned an error
        var targetElem = elementRef
        if err != .success || targetElem == nil {
            var focusedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
               let focusedRef,
               CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
                targetElem = (focusedRef as! AXUIElement)
            }
        }

        guard let elem = targetElem else { return nil }

        // Walk up at most 3 ancestors to anchor on an enclosing AXTextArea / AXTextField / AXComboBox
        // (e.g., when cursor lands on a child AXStaticText / AXGroup inside a Lexical or contenteditable box).
        let anchor = Self.enclosingEditableContainer(startingAt: elem) ?? elem
        let role = Self.stringAttribute(kAXRoleAttribute, of: anchor) ?? ""

        let textCandidateRoles: Set<String> = [
            "AXTextArea", "AXTextField", "AXComboBox", "AXWebArea", "AXGroup", "AXStaticText", "AXScrollArea"
        ]
        let isCandidate = textCandidateRoles.contains(role)
        let extracted = isCandidate ? Self.collectTextFingerprint(from: anchor, maxNodes: 48, maxChars: 8192) : ""

        return Snapshot(
            pid: hit.pid,
            ownerName: hit.ownerName,
            role: role,
            isTextDropCandidate: isCandidate,
            text: extracted
        )
        #endif
    }

    /// Resolves the topmost normal third-party app window (layer 0) containing `cgPoint`.
    /// Returns `nil` if the point lies over any Clipo window, Dock, Menu Bar, or empty Desktop.
    public static func thirdPartyWindowInfo(atCGPoint cgPoint: CGPoint) -> (pid: pid_t, ownerName: String)? {
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }

        let myPID = ProcessInfo.processInfo.processIdentifier
        let ignoredOwners: Set<String> = [
            "Dock", "Window Server", "WindowServer", "ControlCenter",
            "SystemUIServer", "NotificationCenter", "Wallpaper"
        ]

        for info in windowList {
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 0
            guard alpha > 0.01 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.contains(cgPoint) else {
                continue
            }

            let pid = info[kCGWindowOwnerPID as String] as? pid_t ?? 0
            let layer = info[kCGWindowLayer as String] as? Int ?? -1
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""

            // Dropping back onto any Clipo window (floating card at layer 3, main panel, settings) -> abort
            if pid == myPID {
                return nil
            }

            if layer != 0 {
                continue
            }

            if ignoredOwners.contains(owner) {
                continue
            }

            if owner == "Finder" {
                let isDesktopSize = NSScreen.screens.contains {
                    abs($0.frame.width - rect.width) < 2 && abs($0.frame.height - rect.height) < 2
                }
                if isDesktopSize { continue }
            }

            return pid > 0 ? (pid, owner) : nil
        }

        return nil
    }

    #if !APP_STORE
    private static func enclosingEditableContainer(startingAt element: AXUIElement) -> AXUIElement? {
        let editableRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox"]
        var current: AXUIElement? = element
        for _ in 0..<4 {
            guard let node = current else { break }
            if let role = stringAttribute(kAXRoleAttribute, of: node), editableRoles.contains(role) {
                return node
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            current = (parentRef as! AXUIElement)
        }
        return nil
    }

    private static func collectTextFingerprint(from root: AXUIElement, maxNodes: Int, maxChars: Int) -> String {
        var buffer = ""
        buffer.reserveCapacity(256)
        var queue: [AXUIElement] = [root]
        var visited = 0

        while !queue.isEmpty && visited < maxNodes && buffer.count < maxChars {
            let node = queue.removeFirst()
            visited += 1

            if let val = stringAttribute(kAXValueAttribute, of: node), !val.isEmpty {
                buffer.append(val)
                buffer.append("\u{1F}")
            }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children.prefix(16) {
                    if queue.count + visited < maxNodes {
                        queue.append(child)
                    }
                }
            }
        }

        if buffer.count > maxChars {
            return String(buffer.prefix(maxChars))
        }
        return buffer
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &valueRef) == .success,
              let str = valueRef as? String else {
            return nil
        }
        return str
    }
    #endif
}

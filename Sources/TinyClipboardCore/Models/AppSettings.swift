import Foundation

public enum BuildChannel {
    #if APP_STORE
    public static let isAppStore = true
    #else
    public static let isAppStore = false
    #endif

    public static var displayName: String {
        displayName(in: .zhHans)
    }

    public static func displayName(in language: ResolvedLanguage) -> String {
        L10n.string(isAppStore ? "build.appstore" : "build.direct", language: language)
    }
}

public enum PasteActionMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case pasteDirectly
    case copyOnly

    public var id: String { rawValue }

    public var title: String {
        title(in: .zhHans)
    }

    public func title(in language: ResolvedLanguage) -> String {
        L10n.string(self == .pasteDirectly ? "paste.direct" : "paste.copy_only", language: language)
    }

    public var shortActionLabel: String {
        shortActionLabel(in: .zhHans)
    }

    public func shortActionLabel(in language: ResolvedLanguage) -> String {
        L10n.string(self == .pasteDirectly ? "paste.short.direct" : "paste.short.copy", language: language)
    }
}

public struct HotkeyConfig: Codable, Equatable, Sendable {
    // Carbon modifier mask values (from <Carbon/HIToolbox/Events.h>)
    public static let cmdMask: UInt32 = 0x0100      // cmdKey
    public static let shiftMask: UInt32 = 0x0200    // shiftKey
    public static let optionMask: UInt32 = 0x0800   // optionKey
    public static let controlMask: UInt32 = 0x1000  // controlKey

    /// Default shortcut: Option + V (kVK_ANSI_V = 9)
    public static let `default` = HotkeyConfig(keyCode: 9, carbonModifiers: optionMask)

    public static let presets: [(label: String, config: HotkeyConfig)] = [
        ("⌥ V", HotkeyConfig(keyCode: 9, carbonModifiers: optionMask)),
        ("⌘ ⇧ V", HotkeyConfig(keyCode: 9, carbonModifiers: cmdMask | shiftMask)),
        ("⌃ ⌥ V", HotkeyConfig(keyCode: 9, carbonModifiers: controlMask | optionMask))
    ]

    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    public var isReservedSystemShortcut: Bool {
        // Reject bare Cmd + core macOS editing/system keys (Cmd+V would loop with auto-paste!)
        guard carbonModifiers == Self.cmdMask else { return false }
        let forbiddenKeyCodes: Set<UInt32> = [
            0,  // Cmd+A (Select All)
            1,  // Cmd+S (Save)
            3,  // Cmd+F (Find)
            4,  // Cmd+H (Hide)
            6,  // Cmd+Z (Undo)
            7,  // Cmd+X (Cut)
            8,  // Cmd+C (Copy)
            9,  // Cmd+V (Paste)
            12, // Cmd+Q (Quit)
            13, // Cmd+W (Close)
            46, // Cmd+M (Minimize)
            48  // Cmd+Tab (App Switcher)
        ]
        return forbiddenKeyCodes.contains(keyCode)
    }

    public var displayString: String {
        var parts: [String] = []
        if carbonModifiers & Self.controlMask != 0 { parts.append("⌃") }
        if carbonModifiers & Self.optionMask != 0 { parts.append("⌥") }
        if carbonModifiers & Self.shiftMask != 0 { parts.append("⇧") }
        if carbonModifiers & Self.cmdMask != 0 { parts.append("⌘") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    public static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 49: "Space", 50: "`"
        ]
        return map[keyCode] ?? "Key(\(keyCode))"
    }
}

public final class AppSettings: ObservableObject {
    public static let defaultIgnoredBundleIDs: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.dashlane.Dashlane"
    ]

    private enum Keys {
        static let language = "tc.language"
        static let pasteActionMode = "tc.pasteActionMode"
        static let maxHistoryCount = "tc.maxHistoryCount"
        static let retentionDays = "tc.retentionDays"
        static let ignoredBundleIDs = "tc.ignoredBundleIDs"
        static let hotkeyKeyCode = "tc.hotkeyKeyCode"
        static let hotkeyModifiers = "tc.hotkeyModifiers"
        static let plainTextByDefault = "tc.plainTextByDefault"
        static let singleClickToPaste = "tc.singleClickToPaste"
        static let isMonitoringPaused = "tc.isMonitoringPaused"
        static let launchAtLogin = "tc.launchAtLogin"
        static let floatingCardPalette = "tc.floatingCardPalette"
        static let floatingCardSizePreset = "tc.floatingCardSizePreset"
    }

    private let defaults: UserDefaults

    @Published public var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }

    @Published public var pasteActionMode: PasteActionMode {
        didSet {
            let effective = BuildChannel.isAppStore ? .copyOnly : pasteActionMode
            defaults.set(effective.rawValue, forKey: Keys.pasteActionMode)
        }
    }

    @Published public var maxHistoryCount: Int {
        didSet { defaults.set(maxHistoryCount, forKey: Keys.maxHistoryCount) }
    }

    /// 0 means keep forever (bounded only by maxHistoryCount).
    @Published public var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) }
    }

    @Published public var ignoredBundleIDs: [String] {
        didSet { defaults.set(ignoredBundleIDs, forKey: Keys.ignoredBundleIDs) }
    }

    @Published public var hotkey: HotkeyConfig {
        didSet {
            defaults.set(Int(hotkey.keyCode), forKey: Keys.hotkeyKeyCode)
            defaults.set(Int(hotkey.carbonModifiers), forKey: Keys.hotkeyModifiers)
        }
    }

    @Published public var plainTextByDefault: Bool {
        didSet { defaults.set(plainTextByDefault, forKey: Keys.plainTextByDefault) }
    }

    @Published public var singleClickToPaste: Bool {
        didSet { defaults.set(singleClickToPaste, forKey: Keys.singleClickToPaste) }
    }

    @Published public var isMonitoringPaused: Bool {
        didSet { defaults.set(isMonitoringPaused, forKey: Keys.isMonitoringPaused) }
    }

    @Published public var launchAtLogin: Bool {
        didSet { defaults.set(launchAtLogin, forKey: Keys.launchAtLogin) }
    }

    @Published public var floatingCardPalette: FloatingCardPalette {
        didSet { defaults.set(floatingCardPalette.rawValue, forKey: Keys.floatingCardPalette) }
    }

    @Published public var floatingCardSizePreset: FloatingCardSizePreset {
        didSet { defaults.set(floatingCardSizePreset.rawValue, forKey: Keys.floatingCardSizePreset) }
    }

    public var resolvedLanguage: ResolvedLanguage {
        language.resolved
    }

    public var effectivePasteMode: PasteActionMode {
        BuildChannel.isAppStore ? .copyOnly : pasteActionMode
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let rawLang = defaults.string(forKey: Keys.language),
           let parsed = AppLanguage(rawValue: rawLang) {
            self.language = parsed
        } else {
            self.language = .system
        }

        if BuildChannel.isAppStore {
            self.pasteActionMode = .copyOnly
        } else if let raw = defaults.string(forKey: Keys.pasteActionMode),
                  let mode = PasteActionMode(rawValue: raw) {
            self.pasteActionMode = mode
        } else {
            self.pasteActionMode = .pasteDirectly
        }

        let storedMax = defaults.integer(forKey: Keys.maxHistoryCount)
        self.maxHistoryCount = storedMax > 0 ? storedMax : 500

        if defaults.object(forKey: Keys.retentionDays) != nil {
            self.retentionDays = max(0, defaults.integer(forKey: Keys.retentionDays))
        } else {
            self.retentionDays = 30
        }

        if let storedIgnored = defaults.stringArray(forKey: Keys.ignoredBundleIDs) {
            self.ignoredBundleIDs = storedIgnored
        } else {
            self.ignoredBundleIDs = Self.defaultIgnoredBundleIDs
        }

        if defaults.object(forKey: Keys.hotkeyKeyCode) != nil,
           defaults.object(forKey: Keys.hotkeyModifiers) != nil {
            let code = UInt32(max(0, defaults.integer(forKey: Keys.hotkeyKeyCode)))
            let mods = UInt32(max(0, defaults.integer(forKey: Keys.hotkeyModifiers)))
            let candidate = HotkeyConfig(keyCode: code, carbonModifiers: mods)
            if mods == 0 || candidate.isReservedSystemShortcut {
                self.hotkey = .default
                defaults.set(Int(HotkeyConfig.default.keyCode), forKey: Keys.hotkeyKeyCode)
                defaults.set(Int(HotkeyConfig.default.carbonModifiers), forKey: Keys.hotkeyModifiers)
            } else {
                self.hotkey = candidate
            }
        } else {
            self.hotkey = .default
        }

        self.plainTextByDefault = defaults.bool(forKey: Keys.plainTextByDefault)
        self.singleClickToPaste = defaults.bool(forKey: Keys.singleClickToPaste)
        self.isMonitoringPaused = defaults.bool(forKey: Keys.isMonitoringPaused)
        self.launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)

        if let rawPalette = defaults.string(forKey: Keys.floatingCardPalette),
           let parsedPalette = FloatingCardPalette(rawValue: rawPalette) {
            self.floatingCardPalette = parsedPalette
        } else {
            self.floatingCardPalette = .morandi
        }

        if let rawSize = defaults.string(forKey: Keys.floatingCardSizePreset),
           let parsedSize = FloatingCardSizePreset(rawValue: rawSize) {
            self.floatingCardSizePreset = parsedSize
        } else {
            self.floatingCardSizePreset = .auto
        }
    }

    public func addIgnoredBundleID(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !ignoredBundleIDs.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            ignoredBundleIDs.append(trimmed)
        }
    }

    public func removeIgnoredBundleID(_ bundleID: String) {
        ignoredBundleIDs.removeAll { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    public func resetHotkey() {
        hotkey = .default
    }
}

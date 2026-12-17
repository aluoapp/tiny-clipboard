<div align="center">
  <img src="docs/assets/clipo-icon.png" width="112" height="112" alt="Clipo App Icon" />

  <h1>Clipo</h1>

  <p>
    <strong>An ultra-lightweight, native macOS clipboard history manager built purely in Swift.</strong><br />
    Zero bloat, zero third-party dependencies, microsecond search, and Raycast-grade keyboard ergonomics.
  </p>

  <p>
    <strong>English</strong> &nbsp;|&nbsp;
    <a href="README.zh-CN.md">简体中文</a> &nbsp;|&nbsp;
    <a href="README.zh-TW.md">繁體中文</a> &nbsp;|&nbsp;
    <a href="README.ja.md">日本語</a>
  </p>

  <p>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
    <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+" />
    <img src="https://img.shields.io/badge/App%20Size-~4%20MB-2ea44f?style=flat-square" alt="App Size ~4 MB" />
    <img src="https://img.shields.io/badge/Dependencies-0-007ACC?style=flat-square" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/Languages-EN%20%7C%20简%20%7C%20繁%20%7C%20日本語-6f42c1?style=flat-square" alt="4 Languages" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
  </p>
</div>

---

## Screenshots

<p align="center">
  <img src="docs/assets/screenshot-light.png" width="760" alt="Clipo Light Mode — Split Panel & Color Swatch Preview" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-dark-actions.png" width="760" alt="Clipo Dark Mode — ⌘K Quick Actions & JSON Formatting" />
</p>

<p align="center">
  <img src="docs/assets/screenshot-settings.png" width="560" alt="Clipo Preferences — Hotkey Presets, Paste Behavior & 4 Languages" />
</p>

---

## Why Clipo?

If you love Raycast's Clipboard History but don't want a massive multi-hundred-megabyte launcher running in the background just to remember what you copied, **Clipo** is built for you.

Clipo does **one thing** and does it at native Apple Silicon speed: silently capture your clipboard history, stay invisible in the menu bar (`0.0%` idle CPU), pop up without stealing focus from your active text field, and paste back in milliseconds.

---

## Performance Benchmarks

Measured on Apple Silicon (`Release` build, 1,000 clipboard entries):

| Metric | Result | Notes |
| :--- | :---: | :--- |
| **App Bundle Size** | **~4.0 MB** | Pure Swift + SwiftUI + AppKit + system SQLite, **0 external dependencies** |
| **1,000-Item Search Latency** | **0.005 ms** (5 µs) | Zero-copy ARM64 SIMD `memchr` + lightweight sort keys (**48× faster than SQLite**) |
| **Narrowed Typing Latency** | **44.7 µs** | Incremental query narrowing scans only prior matches per keystroke |
| **Live Copy Ingestion** | **0.003 ms** (3 µs) | Off-main hardware `ImageIO` transcoding + O(1) in-memory live upsert |
| **Idle CPU Usage** | **0.0%** | Adaptive pasteboard polling (`0.2s` active burst → `0.5s` low-power idle) |
| **Image Preview & Resize** | **~0 ms / 120Hz** | 960px `ImageIO` downsampling + frame-coalesced LRU + single-draw-call GPU checkerboard |

---

## Key Features

- **Non-Activating Raycast-Style Panel (`740 × 470`)**
  - Opens over any window — including full-screen apps and Spaces — **without stealing focus** from your active input box.
  - Luminous Light & Dark frosted glass themes, clean scrollbar-free split view, and `Equatable` row rendering.
- **Instant Multi-Modal Search**
  - Sub-millisecond fuzzy search with live keyword highlighting.
  - **`@app` source filtering**: type `@chrome`, `@wechat`, or `@xcode swift` to scope by source app.
  - **Built-in Chinese Pinyin & initials search**: search Chinese entries without switching input methods (e.g. type `lsjtb` or `jiantieban` to find `历史剪贴板`).
- **Multi-Type Clipboard Support**
  - **Text & Code**: smart monospace code cards, character & line counters.
  - **Hex Colors**: automatic color swatch preview (`#38BDF8`, `#RRGGBBAA`) with one-click **RGB / HSL** copy.
  - **Web Links**: domain preview, open in browser (`⌘O`), and **Strip Tracking Params** (`utm_*`, `fbclid`, `spm`, `vd_source`, etc.).
  - **Images**: PNG/TIFF capture with deduplication, transparent checkerboard preview, full compatibility across WeChat / Chrome / Electron / Slack / Notion (`public.png` + `public.file-url` + lazy `public.tiff`), and Save As PNG (`⌘S`).
  - **Files**: multi-file copy support, reveal in Finder (`⌘O`), or copy raw paths.
- **Always-On-Top Floating Desktop Cards, Color Palettes & Floating Orb (`⌘T`)**
  - Pop out **one or multiple** clipboard entries (text, links, hex colors, screenshots, or files) as free-floating sticky cards that stay **above all apps & full-screen Spaces**.
  - **5 Curated Titlebar Color Palettes**: choose between *Muted Morandi*, *Executive Business*, *Campus Vivid*, *Campus Soft Pastel*, and *Minimal Native* in **Preferences → Floating Cards** — each new card auto-cycles distinct colors, or click the palette icon on any card to switch individually.
  - **Free Resize & Glued Vertical Snap-Stack**: drag the bottom-right corner grip to resize freely, cycle `S / M / L` presets in 1 click, or hit the **Uniform & Snap-Stack** icon to unify all open cards to the same size and magnet-snap them tightly into one aligned vertical column.
  - **Collapsible Floating Orb (`−`)**: collapse all open floating cards into a single draggable **glass swallow orb** with a live card-count badge; click the orb anytime to smoothly restore every card back to its exact position.
  - **Universal Cross-App Drag-and-Drop**: drag the card body directly into WeChat, Chrome, Safari, Electron/VS Code/Antigravity, Slack, Notion, Figma, Terminal, or Finder without stealing focus (includes `AXDropVerifier` Drop-to-Paste recovery for custom Electron chat boxes that swallow `text/plain` drops) — or double-click any card to paste immediately.
- **`⌘K` Quick Actions & `⌘Z` Undo Delete**
  - Press `⌘K` on any item for instant actions: **Pretty-Print JSON**, **Trim to Single Line**, **UPPERCASE / lowercase**, **Clean URL**, **Copy Without Closing (`⇧⌘C`)**, **Save Image (`⌘S`)**.
  - Accidentally deleted an entry or screenshot? Press **`⌘Z`** to immediately restore it (including image files).
- **Privacy First — 100% Local**
  - Automatically ignores `Concealed`, `Transient`, and `AutoGenerated` clipboard markers (1Password, Bitwarden, Keychain, KeePassXC, etc.).
  - Customizable ignored-apps blacklist in Preferences.
  - Zero telemetry, zero network calls; everything stays locally in `~/Library/Application Support/Clipo`.
- **4 Languages with Instant Hot-Switch**
  - **English**, **简体中文**, **繁體中文**, and **日本語** — follows macOS system language by default or switches live in Preferences without restarting.
- **Dual Distribution Modes**
  - **Direct Enhanced** (default): supports direct auto-paste on Enter via macOS Accessibility API, plus runtime toggle between *Direct Paste* and *Copy Only* (and optional *Single-Click to Paste*).
  - **App Store Sandbox (`-DAPP_STORE`)**: compiles cleanly with `com.apple.security.app-sandbox = true` and excludes Accessibility automation code.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌥ V` | Toggle Clipo floating panel *(customizable + presets in Preferences)* |
| `↑` / `↓` or `⌃P` / `⌃N` | Move selection up / down |
| `⌘↑` / `⌘↓` | Jump to top / bottom |
| `PageUp` / `PageDown` | Page through history |
| `Enter` | Paste selected item *(or copy only depending on setting)* |
| `⇧ Enter` | Paste as plain text / copy file paths |
| `⌘ 1` – `⌘ 9` | Instant paste top 9 items |
| `⌘ K` | Open Quick Actions menu *(JSON format, Clean URL, transforms, etc.)* |
| `⌘ C` | Copy to clipboard and close |
| `⇧ ⌘ C` | Copy to clipboard *(keep panel open)* |
| `⌘ T` | Float selected item on desktop *(always-on-top, multi-card, cross-app drag-and-drop)* |
| `⌘ P` | Pin / Unpin item *(pinned items are never auto-pruned)* |
| `⌘ ⌫` | Delete selected item |
| `⌘ Z` | Undo last deletion *(restores text & images)* |
| `⌘ O` | Open link in browser / image in Preview / reveal file in Finder |
| `⌘ S` | Save selected image as PNG |
| `Tab` / `⇧ Tab` | Cycle category filters *(All / Text / Links / Images / Files / Pinned)* |
| `⌘ F` / `⌘ L` | Refocus search bar |
| `⌘ ,` | Open Preferences |
| `Esc` | Clear search query, or close panel |

---

## Download & Install

### Prebuilt Binary (Recommended)

Download the latest **`Clipo-v*-arm64.dmg`** (or `.zip`) from [**GitHub Releases**](https://github.com/aluoapp/tiny-clipboard/releases/latest), open the DMG, and drag **Clipo.app** into **Applications**.

> **First launch note**: Because open-source releases use ad-hoc signing (not notarized with a paid Apple Developer ID), if macOS Gatekeeper blocks the first launch, right-click `Clipo.app → Open`, or run once:
> ```bash
> xattr -cr /Applications/Clipo.app
> ```

### Build from Source

Requires **macOS 13+** and Xcode Command Line Tools (`swift` 5.9+; full Xcode is not required).

```bash
git clone https://github.com/aluoapp/tiny-clipboard.git
cd tiny-clipboard

# Run all 15 unit tests & performance benchmarks
make test

# Build Direct Enhanced Release bundle and install to /Applications/Clipo.app
make install

# Or build & run locally without installing to /Applications
make run

# Build Mac App Store sandboxed bundle (dist/appstore/Clipo.app)
make build-appstore
```

---

## Permissions

- **Clipboard Monitoring & Global Hotkey**: Works out of the box with **no special permissions**.
- **Auto-Paste on Enter (Direct build only)**: Grant permission once in **System Settings → Privacy & Security → Accessibility → Clipo**. Without it, Clipo gracefully copies items to your clipboard so you can press `⌘V` manually.
  - *Note for local builds*: Rebuilding locally changes the ad-hoc signature hash. If auto-paste stops after reinstalling, remove the old `Clipo` entry with `−` in Accessibility settings (or run `tccutil reset Accessibility com.clipo.app`) and re-enable it.

---

## Project Structure

```text
├── Config/                      # Info.plist, Direct & AppStore entitlements
├── Resources/                   # Swallow mascot source icon
├── Sources/
│   ├── TinyClipboardCore/       # Platform-clean core library (unit tested)
│   │   ├── Localization/        # 4-language hot-reload L10n engine
│   │   ├── Models/              # ClipboardItem, AppSettings, HotkeyConfig
│   │   ├── Services/            # FastSearchEngine (SIMD + Pinyin), PrivacyFilter, TextTransformer
│   │   └── Storage/             # SQLite WAL DatabaseManager, ImageStore
│   └── TinyClipboard/           # Native macOS AppKit + SwiftUI app
│       ├── App/                 # AppDelegate (single-instance, menu bar, migration)
│       ├── Services/            # ClipboardMonitor, PasteService, HotkeyManager, AppIconCache
│       └── UI/                  # FloatingPanel, ClipboardView, HistoryList, PreviewPane, Settings
├── Tests/TinyClipboardCoreTests/# 15 white-box unit & benchmark tests
└── scripts/                     # Retina iconset generator, menu bar template generator, bundler
```

---

## License

This project is licensed under the [MIT License](LICENSE).

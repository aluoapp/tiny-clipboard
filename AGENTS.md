# AGENTS.md

## Local Build & Install Workflow

- **Always install after finishing code changes**: Whenever a feature, bug fix, or UI/logic modification to the app is completed, run `make install` to build the release bundle (`direct` channel), replace the existing `/Applications/Clipo.app`, refresh LaunchServices, and relaunch the app for local testing.
- **Run unit tests first when touching core logic**: Run `make test` (`swift run TinyClipboardCoreTests`) before or alongside `make install` when modifying `Sources/TinyClipboardCore` or related tests.
- **Do not skip replacing `/Applications/Clipo.app`**: Running `swift build` alone or leaving the bundle in `dist/` is not sufficient—always finish by running `make install` unless the user explicitly asks not to install or restart the app.

## Project Notes

- **Development Pitfalls & Checklist (read before making relevant changes)**: Whenever adding features, modifying windows/panels, screenshots, scrolling capture, drag-and-drop, hotkeys, permissions, sandboxing, clipboard handling, image caching, or debugging crashes/build issues, **read [docs/pitfalls-and-notes.md](docs/pitfalls-and-notes.md) first** to avoid repeating known issues (e.g., macOS 15+ `isMovableByWindowBackground` crash on borderless `NSHostingView` panels, `isReleasedWhenClosed = false`, CLT no-`@State`-macro rule, `SCContentFilter(excludingApplications:)` frame isolation, `ImageStitcher` white-margin sticky-bar & `.noMatch` recovery rules, modifier masking for Chinese IME/CapsLock, WeChat image copy & Electron DnD `AXDropVerifier`, hotkey recording suppression, App Store security-scoped bookmarks, and `DemoScreenshotRenderer` sync).
- Main executable: `Clipo` (`Config/Info.plist`, bundle ID `com.clipo.app`)
- Build channels: `direct` (`./scripts/bundle.sh direct release`) and `appstore` (`./scripts/bundle.sh appstore release`)
- Localization: Keep `en`, `zh-Hans`, `zh-Hant`, and `ja` in sync inside `Sources/TinyClipboardCore/Localization/Localization.swift`

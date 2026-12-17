import AppKit
import SwiftUI
import TinyClipboardCore

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var isRecordingHotkey = false
    @Published var hotkeyError: String?
    @Published var hotkeyAppliedBanner: String?
    @Published var newBundleID = ""
    @Published var showClearAllConfirm = false
    @Published var copiedPairURIBanner = false
    private var recorderMonitor: Any?
    private var onRecordingChanged: ((Bool) -> Void)?
    private var bannerClearWork: DispatchWorkItem?

    func showApplied(_ text: String) {
        bannerClearWork?.cancel()
        hotkeyAppliedBanner = text
        let work = DispatchWorkItem { [weak self] in
            self?.hotkeyAppliedBanner = nil
        }
        bannerClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    func startRecording(
        onRecordingChanged: @escaping (Bool) -> Void,
        onRecorded: @escaping (HotkeyConfig) -> Void
    ) {
        stopRecording()
        self.onRecordingChanged = onRecordingChanged
        onRecordingChanged(true)
        isRecordingHotkey = true
        recorderMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                self.stopRecording()
                return nil
            }
            let carbonMods = HotkeyManager.carbonModifiers(from: event.modifierFlags)
            guard carbonMods != 0 else {
                return nil
            }
            let config = HotkeyConfig(keyCode: UInt32(event.keyCode), carbonModifiers: carbonMods)
            self.stopRecording(restorePrevious: false)
            onRecorded(config)
            return nil
        }
    }

    func stopRecording(restorePrevious: Bool = true) {
        if let recorderMonitor {
            NSEvent.removeMonitor(recorderMonitor)
            self.recorderMonitor = nil
        }
        let wasRecording = isRecordingHotkey
        isRecordingHotkey = false
        if wasRecording && restorePrevious {
            onRecordingChanged?(false)
        }
    }

    deinit {
        if let recorderMonitor {
            NSEvent.removeMonitor(recorderMonitor)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var lanSyncServer: LanSyncServer
    @ObservedObject var viewModel: SettingsViewModel
    let onHotkeyChanged: (HotkeyConfig) -> Bool
    let onHotkeyRecordingChanged: (Bool) -> Void
    let onLaunchAtLoginChanged: (Bool) -> Void
    let onUniformAllFloats: () -> Void
    let onArrangeAllFloats: () -> Void

    private var lang: ResolvedLanguage { settings.resolvedLanguage }
    private func t(_ key: String) -> String { L10n.string(key, language: lang) }

    var body: some View {
        VStack(spacing: 0) {
            mascotHeader
            Divider().opacity(0.4)
            TabView {
                generalTab
                    .tabItem { Label(t("settings.tab.general"), systemImage: "gearshape") }

                floatingTab
                    .tabItem { Label(t("settings.tab.floating"), systemImage: "pip.enter") }

                phoneSyncTab
                    .tabItem { Label(t("settings.tab.sync"), systemImage: "iphone.and.arrow.forward") }

                storageTab
                    .tabItem { Label(t("settings.tab.storage"), systemImage: "internaldrive") }

                privacyTab
                    .tabItem { Label(t("settings.tab.privacy"), systemImage: "hand.raised") }
            }
            .padding(14)
        }
        .frame(width: 580, height: 540)
        .onAppear {
            store.refreshStatus()
            lanSyncServer.refreshLocalIP()
        }
        .onDisappear {
            viewModel.stopRecording()
        }
    }

    private var mascotHeader: some View {
        HStack(spacing: 12) {
            if let mascot = AppIconCache.shared.mascotLogo {
                Image(nsImage: mascot)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .shadow(color: Color.black.opacity(0.14), radius: 4, y: 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Clipo")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("v1.4")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                Text(BuildChannel.displayName(in: lang))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(L10n.format("list.count", language: lang, store.totalItemCount))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.025))
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section(t("settings.section.hotkey")) {
                HStack {
                    Text(t("settings.hotkey.label"))
                    Spacer()

                    Button {
                        if viewModel.isRecordingHotkey {
                            viewModel.stopRecording()
                        } else {
                            viewModel.startRecording(onRecordingChanged: onHotkeyRecordingChanged) { newConfig in
                                applyHotkey(newConfig)
                            }
                        }
                    } label: {
                        Text(viewModel.isRecordingHotkey ? t("settings.hotkey.recording") : settings.hotkey.displayString)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(viewModel.isRecordingHotkey ? Color.accentColor : .primary)
                            .frame(minWidth: 110)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(viewModel.isRecordingHotkey ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.08))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(viewModel.isRecordingHotkey ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)

                    Button(t("settings.hotkey.reset")) {
                        viewModel.stopRecording(restorePrevious: false)
                        applyHotkey(.default)
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text(t("settings.hotkey.presets"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    ForEach(HotkeyConfig.presets, id: \.label) { preset in
                        let isCurrent = settings.hotkey == preset.config
                        Button(preset.label) {
                            viewModel.stopRecording(restorePrevious: false)
                            applyHotkey(preset.config)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                        .tint(isCurrent ? .accentColor : .secondary)
                    }
                }

                if let hotkeyError = viewModel.hotkeyError {
                    Text(hotkeyError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                } else if let applied = viewModel.hotkeyAppliedBanner {
                    Label(applied, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                }
            }

            Section(L10n.format("settings.section.paste", language: lang, BuildChannel.displayName(in: lang))) {
                if BuildChannel.isAppStore {
                    HStack {
                        Text(t("settings.paste.enter_action"))
                        Spacer()
                        Text(t("settings.paste.sandbox_value"))
                            .foregroundStyle(.secondary)
                    }
                    Text(t("settings.paste.sandbox_note"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Picker(t("settings.paste.enter_action"), selection: $settings.pasteActionMode) {
                        ForEach(PasteActionMode.allCases) { mode in
                            Text(mode.title(in: lang)).tag(mode)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    if settings.pasteActionMode == .pasteDirectly {
                        HStack {
                            Label(
                                store.accessibilityTrusted ? t("settings.ax.granted") : t("settings.ax.needed"),
                                systemImage: store.accessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(store.accessibilityTrusted ? .green : .orange)

                            Spacer()

                            if !store.accessibilityTrusted {
                                Button(t("settings.ax.grant")) {
                                    store.pasteService.requestAccessibilityPermission()
                                    store.pasteService.openAccessibilitySettings()
                                }
                                .controlSize(.small)
                            }
                            Button(t("settings.ax.refresh")) {
                                store.refreshStatus()
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Toggle(t("settings.paste.plain_default"), isOn: $settings.plainTextByDefault)
                Toggle(t("settings.paste.single_click"), isOn: $settings.singleClickToPaste)
            }

            Section(t("settings.section.system")) {
                Picker(t("settings.language.label"), selection: $settings.language) {
                    Text(L10n.string("language.system", language: lang)).tag(AppLanguage.system)
                    Text("English").tag(AppLanguage.en)
                    Text("简体中文").tag(AppLanguage.zhHans)
                    Text("繁體中文").tag(AppLanguage.zhHant)
                    Text("日本語").tag(AppLanguage.ja)
                }

                Toggle(t("settings.launch_at_login"), isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { newVal in
                        settings.launchAtLogin = newVal
                        onLaunchAtLoginChanged(newVal)
                    }
                ))
            }
        }
        .formStyle(.grouped)
        .onDisappear {
            viewModel.stopRecording()
        }
    }

    private func applyHotkey(_ newConfig: HotkeyConfig) {
        if newConfig.isReservedSystemShortcut {
            onHotkeyRecordingChanged(false)
            viewModel.hotkeyAppliedBanner = nil
            viewModel.hotkeyError = L10n.format("settings.hotkey.reserved", language: lang, newConfig.displayString)
            return
        }
        if onHotkeyChanged(newConfig) {
            settings.hotkey = newConfig
            viewModel.hotkeyError = nil
            viewModel.showApplied(L10n.format("settings.hotkey.applied", language: lang, newConfig.displayString))
        } else {
            onHotkeyRecordingChanged(false)
            viewModel.hotkeyAppliedBanner = nil
            viewModel.hotkeyError = L10n.format("settings.hotkey.conflict", language: lang, newConfig.displayString)
        }
    }

    // MARK: - Floating Cards

    private var floatingTab: some View {
        Form {
            Section(t("settings.section.float_palette")) {
                VStack(spacing: 6) {
                    ForEach(FloatingCardPalette.allCases) { palette in
                        paletteOptionRow(palette)
                    }
                }
                .padding(.vertical, 2)

                Text(t("settings.float.tip"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Section(t("settings.section.float_size")) {
                Picker(t("settings.float.default_size"), selection: $settings.floatingCardSizePreset) {
                    ForEach(FloatingCardSizePreset.allCases) { preset in
                        Text(preset.title(in: lang)).tag(preset)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Button(t("settings.float.uniform_now")) {
                        onUniformAllFloats()
                    }
                    .controlSize(.small)

                    Button(t("settings.float.arrange_now")) {
                        onArrangeAllFloats()
                    }
                    .controlSize(.small)

                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func paletteOptionRow(_ palette: FloatingCardPalette) -> some View {
        let isSelected = settings.floatingCardPalette == palette
        return Button {
            settings.floatingCardPalette = palette
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13.5))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))

                VStack(alignment: .leading, spacing: 2) {
                    Text(palette.title(in: lang))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(palette.subtitle(in: lang))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    if palette.swatches.isEmpty {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                            .frame(width: 44, height: 14)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.8)
                            )
                    } else {
                        ForEach(Array(palette.swatches.prefix(6).enumerated()), id: \.offset) { _, swatch in
                            let rgb = swatch.backgroundRGB
                            Circle()
                                .fill(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
                                .frame(width: 13, height: 13)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.6)
                                )
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Storage

    private var storageTab: some View {
        Form {
            Section(t("settings.section.retention")) {
                Picker(t("settings.retention.max_count"), selection: $settings.maxHistoryCount) {
                    Text(L10n.format("settings.retention.count_option", language: lang, 100)).tag(100)
                    Text(L10n.format("settings.retention.count_option", language: lang, 250)).tag(250)
                    Text(L10n.format("settings.retention.count_recommended", language: lang, 500)).tag(500)
                    Text(L10n.format("settings.retention.count_option", language: lang, 1000)).tag(1000)
                    Text(L10n.format("settings.retention.count_option", language: lang, 2000)).tag(2000)
                }
                .onChange(of: settings.maxHistoryCount) { _ in
                    store.applyRetentionPolicyNow()
                }

                Picker(t("settings.retention.days"), selection: $settings.retentionDays) {
                    Text(L10n.format("settings.retention.days_option", language: lang, 7)).tag(7)
                    Text(L10n.format("settings.retention.days_option", language: lang, 14)).tag(14)
                    Text(L10n.format("settings.retention.days_recommended", language: lang, 30)).tag(30)
                    Text(L10n.format("settings.retention.days_option", language: lang, 90)).tag(90)
                    Text(t("settings.retention.forever")).tag(0)
                }
                .onChange(of: settings.retentionDays) { _ in
                    store.applyRetentionPolicyNow()
                }
            }

            Section(t("settings.section.usage")) {
                HStack {
                    Text(t("settings.usage.total"))
                    Spacer()
                    Text(L10n.format("list.count", language: lang, store.totalItemCount))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text(t("settings.usage.images"))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: store.diskUsageBytes, countStyle: .file))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Section(t("settings.section.cleanup")) {
                HStack {
                    Button(t("settings.cleanup.unpinned")) {
                        store.clearHistory(keepPinned: true)
                    }
                    Spacer()
                    Button(t("settings.cleanup.all"), role: .destructive) {
                        viewModel.showClearAllConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(t("settings.cleanup.confirm_title"), isPresented: $viewModel.showClearAllConfirm) {
            Button(t("settings.cleanup.confirm_action"), role: .destructive) {
                store.clearHistory(keepPinned: false)
            }
            Button(t("settings.cleanup.cancel"), role: .cancel) {}
        }
    }

    // MARK: - Phone Sync (LAN)

    private var phoneSyncTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Master enable toggle + live status
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t("settings.sync.enable_title"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(t("settings.sync.enable_desc"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Toggle("", isOn: $settings.lanSyncEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                    }

                    HStack(spacing: 8) {
                        Circle()
                            .fill(lanSyncServer.isRunning ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 8, height: 8)
                        Text(lanSyncServer.isRunning ? t("settings.sync.status_running") : t("settings.sync.status_stopped"))
                            .font(.system(size: 11.5, weight: .medium))
                        Text("·")
                            .foregroundStyle(.secondary)
                        if lanSyncServer.connectedDevices.isEmpty {
                            Text(t("settings.sync.devices_none"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.format("settings.sync.devices_online", language: lang, lanSyncServer.connectedDevices.count))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.green)
                        }
                        Spacer()
                    }

                    if let err = lanSyncServer.lastError, !err.isEmpty {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )

                // Pairing QR Code Card
                if settings.lanSyncEnabled {
                    HStack(alignment: .top, spacing: 14) {
                        Group {
                            if let payload = lanSyncServer.pairingPayload,
                               let qrImage = LanSyncServer.generateQRCodeImage(from: payload.pairingURI, size: 124) {
                                Image(nsImage: qrImage)
                                    .interpolation(.none)
                                    .resizable()
                                    .frame(width: 124, height: 124)
                                    .padding(6)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .shadow(color: Color.black.opacity(0.08), radius: 4, y: 1)
                            } else {
                                VStack(spacing: 6) {
                                    Image(systemName: "wifi.slash")
                                        .font(.system(size: 24))
                                        .foregroundStyle(.secondary)
                                    Text(t("settings.sync.no_wifi"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(width: 136, height: 136)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                )
                            }
                        }

                        VStack(alignment: .leading, spacing: 7) {
                            Text(t("settings.sync.qr_title"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(t("settings.sync.qr_desc"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(t("settings.sync.address_label") + ":")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Text("\(lanSyncServer.localIPv4 ?? "—"):\(lanSyncServer.activePort)")
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                                HStack(spacing: 6) {
                                    Text(t("settings.sync.token_label") + ":")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                    Text(String(settings.lanSyncToken.prefix(12)) + "…")
                                        .font(.system(size: 11.5, design: .monospaced))
                                }
                            }

                            HStack(spacing: 8) {
                                Button(viewModel.copiedPairURIBanner ? t("settings.sync.copied_uri") : t("settings.sync.copy_uri")) {
                                    if let uri = lanSyncServer.pairingPayload?.pairingURI {
                                        store.pasteService.copyAuxiliaryString(uri, onSelfWrite: store.onSelfPasteboardWrite)
                                        viewModel.copiedPairURIBanner = true
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                            viewModel.copiedPairURIBanner = false
                                        }
                                    }
                                }
                                .controlSize(.small)
                                .disabled(lanSyncServer.pairingPayload == nil)

                                Button(t("settings.sync.refresh_ip")) {
                                    lanSyncServer.refreshLocalIP()
                                }
                                .controlSize(.small)

                                Button(t("settings.sync.reset_token")) {
                                    settings.regenerateLanSyncToken()
                                    lanSyncServer.disconnectAllClients()
                                }
                                .controlSize(.small)
                            }
                            .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }

                // Incoming behavior settings
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("settings.sync.section_behavior"))
                        .font(.system(size: 12.5, weight: .semibold))

                    if BuildChannel.isAppStore {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(.blue)
                            Text(t("settings.sync.appstore_note"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.blue.opacity(0.08))
                        )
                    } else if !store.accessibilityTrusted {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(t("settings.sync.ax_needed"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(t("settings.sync.ax_grant")) {
                                store.pasteService.requestAccessibilityPermission()
                                store.pasteService.openAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(0.10))
                        )
                    }

                    let availableActions: [RemoteReceiveAction] = BuildChannel.isAppStore
                        ? [.copyOnly, .historyOnly]
                        : RemoteReceiveAction.allCases

                    HStack {
                        Text(t("settings.sync.text_action"))
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: $settings.lanSyncTextAction) {
                            ForEach(availableActions) { action in
                                Text(action.title(in: lang)).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    HStack {
                        Text(t("settings.sync.image_action"))
                            .font(.system(size: 12.5))
                        Spacer()
                        Picker("", selection: $settings.lanSyncImageAction) {
                            ForEach(availableActions) { action in
                                Text(action.title(in: lang)).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    if !BuildChannel.isAppStore {
                        Toggle(t("settings.sync.allow_auto_enter"), isOn: $settings.lanSyncAllowAutoEnter)
                            .font(.system(size: 12.5))
                    }

                    Toggle(t("settings.sync.show_hud"), isOn: $settings.lanSyncShowHUD)
                        .font(.system(size: 12.5))
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )

                // File & Image Save Directory Card
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("settings.sync.section_save_dir"))
                        .font(.system(size: 12.5, weight: .semibold))

                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(settings.lanSyncSaveDirectoryDisplayPath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )

                    HStack(spacing: 8) {
                        Button(t("settings.sync.choose_folder")) {
                            pickSaveDirectory()
                        }
                        .controlSize(.small)

                        Button(t("settings.sync.open_folder")) {
                            openSaveDirectoryInFinder()
                        }
                        .controlSize(.small)

                        if !settings.lanSyncSaveDirectoryPath.isEmpty {
                            Button(t("settings.sync.reset_folder")) {
                                settings.resetLanSyncSaveDirectory()
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                    }

                    Toggle(t("settings.sync.save_images_toggle"), isOn: $settings.lanSyncSaveImagesToFolder)
                        .font(.system(size: 12.5))
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )

                // Mac -> Phone Reverse Transfer Card
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("settings.sync.section_mac_to_phone"))
                        .font(.system(size: 12.5, weight: .semibold))

                    Toggle(t("settings.sync.allow_browse_history"), isOn: $settings.lanSyncAllowPhoneBrowseHistory)
                        .font(.system(size: 12.5))

                    Toggle(t("settings.sync.auto_push_copies"), isOn: $settings.lanSyncAutoPushMacCopies)
                        .font(.system(size: 12.5))

                    Text(t("settings.sync.mac_to_phone_tip"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
            }
            .padding(.top, 4)
            .padding(.bottom, 8)
        }
    }

    private func pickSaveDirectory() {
        let panel = NSOpenPanel()
        panel.title = t("settings.sync.choose_folder_title")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let current = settings.resolvedLanSyncSaveDirectoryURL().url
        panel.directoryURL = FileManager.default.fileExists(atPath: current.path)
            ? current
            : current.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            settings.setLanSyncSaveDirectory(url: url)
        }
    }

    private func openSaveDirectoryInFinder() {
        let target = settings.resolvedLanSyncSaveDirectoryURL()
        let accessed = target.isSecurityScoped ? target.url.startAccessingSecurityScopedResource() : false
        defer {
            if accessed {
                target.url.stopAccessingSecurityScopedResource()
            }
        }
        try? FileManager.default.createDirectory(at: target.url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(target.url)
    }

    // MARK: - Privacy

    private var privacyTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.green)
                    .font(.system(size: 16))
                Text(t("settings.privacy.banner"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.green.opacity(0.08))
            )

            Text(t("settings.privacy.list_title"))
                .font(.system(size: 12, weight: .semibold))

            List {
                ForEach(settings.ignoredBundleIDs, id: \.self) { bundleID in
                    HStack {
                        if let icon = AppIconCache.shared.icon(forBundleID: bundleID) {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "app")
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                        }
                        Text(bundleID)
                            .font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button {
                            settings.removeIgnoredBundleID(bundleID)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minHeight: 165)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack {
                TextField(t("settings.privacy.placeholder"), text: $viewModel.newBundleID)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addManualBundleID()
                    }
                Button(t("settings.privacy.add")) {
                    addManualBundleID()
                }
                .disabled(viewModel.newBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button(t("settings.privacy.choose_app")) {
                    pickApplication()
                }
            }
        }
        .padding(.top, 4)
    }

    private func addManualBundleID() {
        settings.addIgnoredBundleID(viewModel.newBundleID)
        viewModel.newBundleID = ""
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.title = t("settings.privacy.choose_panel_title")
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK,
           let url = panel.url,
           let bundle = Bundle(url: url),
           let bundleID = bundle.bundleIdentifier {
            settings.addIgnoredBundleID(bundleID)
        }
    }
}

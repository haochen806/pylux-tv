// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Settings for tvOS. Edits the same StreamPreferences the iOS app uses (defined in
// ios/Pylux/Views/SettingsView.swift), with controls that exist on tvOS: no Slider/Stepper,
// so the bitrate is a list of presets.

import SwiftUI

@MainActor
struct TVSettingsView: View {
    @ObservedObject var hostStore: HostStore

    @State private var prefs = StreamPreferences.load()
    @State private var accountId = SecureStore.shared.accountId
    @State private var showStats = TVDefaults.statsOverlayEnabled
    @State private var hostToForget: RegisteredHost?
    @State private var showForgetAlert = false

    private static let bitratePresetsKbps = [6_000, 8_000, 10_000, 15_000, 20_000, 25_000, 30_000, 40_000, 50_000]

    var body: some View {
        Form {
            Section {
                Picker("Resolution", selection: bind(\.resolutionIndex)) {
                    ForEach(kResolutions.indices, id: \.self) { index in
                        Text(kResolutions[index].label).tag(index)
                    }
                }
                Picker("Frame rate", selection: bind(\.fps)) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Picker("Codec", selection: bind(\.codec)) {
                    Text("H.264").tag(0)
                    Text("H.265 (HEVC)").tag(1)
                }
                Picker("Bitrate", selection: bind(\.bitrate)) {
                    Text("Auto (\(prefs.autoBitrate / 1000) Mbps)").tag(0)
                    ForEach(bitrateOptions, id: \.self) { kbps in
                        Text("\(kbps / 1000) Mbps").tag(kbps)
                    }
                }
            } header: {
                Text("Video")
            } footer: {
                Text("The console streams at most 1080p. Higher bitrates look better but need a solid connection — wired Ethernet on both the console and the Apple TV is best. Changes apply to the next connection.")
            }

            Section {
                Toggle("Rumble", isOn: bind(\.rumbleEnabled))
                Toggle("Adaptive triggers (DualSense)", isOn: bind(\.adaptiveTriggersEnabled))
                Toggle("Motion sensors (gyro)", isOn: motionBinding)
                Toggle("Swap ✕ and ○", isOn: bind(\.swapCrossMoon))
            } header: {
                Text("Controller")
            } footer: {
                Text("Pair the controller in tvOS Settings → Remotes and Devices → Bluetooth.")
            }

            Section {
                Toggle("Show stream statistics", isOn: $showStats)
                    .onChange(of: showStats) { _, on in
                        TVDefaults.statsOverlayEnabled = on
                    }
            } header: {
                Text("Overlay")
            }

            Section {
                if hostStore.registeredHosts.isEmpty {
                    Text("No registered consoles.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(hostStore.registeredHosts) { registered in
                        Button(role: .destructive) {
                            hostToForget = registered
                            showForgetAlert = true
                        } label: {
                            Text("Forget \(registered.serverNickname ?? registered.serverMacString)")
                        }
                    }
                }
            } header: {
                Text("Registered consoles")
            }

            Section {
                Text(accountId.isEmpty ? "No PSN account ID saved." : "Saved account ID: \(accountId)")
                    .foregroundColor(.secondary)
                if !accountId.isEmpty {
                    Button("Clear saved account ID", role: .destructive) {
                        SecureStore.shared.accountId = ""
                        accountId = ""
                    }
                }
            } header: {
                Text("PSN account")
            }

            Section {
                Text("Pylux \(String(cString: pylux_version_string())) — tvOS port, local Remote Play only")
                    .foregroundColor(.secondary)
            } header: {
                Text("About")
            }
        }
        .navigationTitle("Settings")
        .alert("Forget Console?", isPresented: $showForgetAlert) {
            Button("Forget", role: .destructive) {
                if let host = hostToForget {
                    hostStore.deleteRegisteredHost(host)
                }
                hostToForget = nil
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("This deletes the saved registration keys. You will need to register again to connect.")
        }
    }

    // MARK: - Bindings

    /// Binding into `prefs` that persists on every change (StreamPreferences.save() also
    /// notifies a live StreamSession).
    private func bind<Value>(_ keyPath: WritableKeyPath<StreamPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { prefs[keyPath: keyPath] },
            set: { newValue in
                prefs[keyPath: keyPath] = newValue
                prefs.save()
            }
        )
    }

    /// tvOS has no device sensors, so MotionSource collapses to controller (.auto) or off.
    private var motionBinding: Binding<Bool> {
        Binding(
            get: { prefs.motionSource != .off },
            set: { on in
                prefs.motionSource = on ? .auto : .off
                prefs.save()
            }
        )
    }

    /// Presets, plus the stored value if it is a custom one (so the picker can show it).
    private var bitrateOptions: [Int] {
        var options = Self.bitratePresetsKbps
        if prefs.bitrate != 0, !options.contains(prefs.bitrate) {
            options.append(prefs.bitrate)
            options.sort()
        }
        return options
    }
}

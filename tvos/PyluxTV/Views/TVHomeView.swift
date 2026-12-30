// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Home screen for tvOS: consoles on the local network (discovered or added by IP), with
// register / wake / connect. Counterpart of ios/Pylux/Views/RemotePlayView.swift, rebuilt for
// the focus engine (no FAB, no sheets-with-detents, no PSN/cloud tabs yet).

import SwiftUI
import os.log

private let tvHomeLog = OSLog(subsystem: "com.pylux.stream", category: "TVHome")

/// What the registration screen should be opened for.
struct TVRegistrationTarget: Hashable, Identifiable {
    let id = UUID()
    var hostAddress: String
    var isPS5: Bool
    /// Set when registering a manually added console, so the new registration is linked to it.
    var manualHostId: UUID?
}

@MainActor
struct TVHomeView: View {
    @EnvironmentObject var hostStore: HostStore

    @State private var registrationTarget: TVRegistrationTarget?
    @State private var showAddManual = false
    @State private var showSettings = false

    @State private var selectedHost: DisplayHost?
    @State private var showStandbyAlert = false
    @State private var showRemoveAlert = false
    @State private var showWakeSentAlert = false

    private let columns = [GridItem(.adaptive(minimum: 520, maximum: 620), spacing: 48, alignment: .top)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 48) {
                    header

                    if localHosts.isEmpty {
                        emptyState
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                            ForEach(localHosts) { host in
                                hostButton(host)
                            }
                        }
                    }

                    actionRow
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationDestination(item: $registrationTarget) { target in
                TVRegistrationView(hostStore: hostStore, target: target)
            }
            .navigationDestination(isPresented: $showAddManual) {
                TVManualHostView(hostStore: hostStore)
            }
            .navigationDestination(isPresented: $showSettings) {
                TVSettingsView(hostStore: hostStore)
            }
        }
        .alert("Console in Standby", isPresented: $showStandbyAlert) {
            Button("Wake Up") {
                if let host = selectedHost { hostStore.wakeupHost(host) }
            }
            Button("Connect Anyway") { connect(to: selectedHost) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The console is in rest mode. Send a wake-up packet first, wait until it shows as Ready, then connect.")
        }
        .alert("Remove Console?", isPresented: $showRemoveAlert) {
            Button("Remove", role: .destructive) { removeSelectedHost() }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(removeMessage)
        }
        .alert("Wake-up Sent", isPresented: $showWakeSentAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Give the console about 20 seconds to start, then connect.")
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pylux")
                .font(.largeTitle.bold())
            Text("PS5 / PS4 Remote Play on your local network")
                .font(.headline)
                .foregroundColor(.secondary)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(hostStore.discoveryActive ? "Looking for consoles…" : "Discovery is off",
                  systemImage: hostStore.discoveryActive ? "wifi" : "wifi.slash")
                .font(.title3)
            Text("Make sure the console is on (or in rest mode with network features enabled) and on the same network as this Apple TV. If it does not show up, add it by IP address.")
                .font(.body)
                .foregroundColor(.secondary)
                .frame(maxWidth: 1100, alignment: .leading)
        }
        .padding(.vertical, 20)
    }

    private var actionRow: some View {
        HStack(spacing: 32) {
            Button {
                showAddManual = true
            } label: {
                Label("Add Console by IP", systemImage: "plus")
            }
            Button {
                hostStore.setDiscoveryActive(!hostStore.discoveryActive)
            } label: {
                Label(hostStore.discoveryActive ? "Discovery: On" : "Discovery: Off",
                      systemImage: hostStore.discoveryActive ? "wifi" : "wifi.slash")
            }
            Button {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    private func hostButton(_ host: DisplayHost) -> some View {
        Button {
            hostTriggered(host)
        } label: {
            TVHostCard(host: host)
        }
        .buttonStyle(.card)
        .contextMenu {
            if host.isRegistered {
                Button {
                    hostStore.wakeupHost(host)
                    showWakeSentAlert = true
                } label: {
                    Label("Wake Up", systemImage: "power")
                }
                Button {
                    connect(to: host)
                } label: {
                    Label("Connect", systemImage: "play.fill")
                }
            }
            Button {
                openRegistration(for: host)
            } label: {
                Label(host.isRegistered ? "Register Again" : "Register", systemImage: "key.fill")
            }
            if canRemove(host) {
                Button(role: .destructive) {
                    selectedHost = host
                    showRemoveAlert = true
                } label: {
                    Label(removeTitle(host), systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Hosts

    /// PSN (internet) hosts are not supported on tvOS yet; show local ones only.
    private var localHosts: [DisplayHost] {
        hostStore.displayHosts.filter { host in
            if case .psn = host { return false }
            return true
        }
    }

    // MARK: - Actions

    private func hostTriggered(_ host: DisplayHost) {
        os_log(.default, log: tvHomeLog, "hostTriggered: type=%{public}s name=%{public}s registered=%d",
               host.typeName, host.name ?? "nil", host.isRegistered ? 1 : 0)
        selectedHost = host
        guard host.isRegistered else {
            openRegistration(for: host)
            return
        }
        if case .discovered(let discovered) = host, discovered.discoveredHost.state == .standby {
            showStandbyAlert = true
        } else {
            connect(to: host)
        }
    }

    private func openRegistration(for host: DisplayHost) {
        var manualId: UUID?
        if case .manual(let manual) = host {
            manualId = manual.manualHost.id
        }
        // A discovered console reports its type; for a bare IP assume PS5 (changeable on the form).
        var isPS5 = true
        if case .discovered = host { isPS5 = host.isPS5 }
        if let registered = host.registeredHost { isPS5 = registered.isPS5 }
        registrationTarget = TVRegistrationTarget(hostAddress: host.hostAddress, isPS5: isPS5, manualHostId: manualId)
    }

    /// Local connection, same ConnectInfo as iOS RemotePlayView.connectToHost.
    private func connect(to host: DisplayHost?) {
        guard let host, let registered = host.registeredHost else { return }
        guard !host.hostAddress.isEmpty else { return }
        let prefs = StreamPreferences.load()
        let resolution = prefs.resolution
        os_log(.default, log: tvHomeLog, "[CONNECT] Local: host=%{public}s ps5=%d nick=%{public}s %dx%d@%d %dkbps codec=%d",
               host.hostAddress, registered.isPS5 ? 1 : 0, registered.serverNickname ?? "nil",
               resolution.width, resolution.height, prefs.fps, prefs.effectiveBitrate, prefs.codec)
        let info = StreamConnectInfo(
            host: host.hostAddress,
            ps5: registered.isPS5,
            registKey: registered.rpRegistKey,
            morning: registered.rpKey,
            videoWidth: UInt32(resolution.width),
            videoHeight: UInt32(resolution.height),
            videoMaxFps: UInt32(prefs.fps),
            videoBitrate: UInt32(prefs.effectiveBitrate),
            videoCodec: prefs.codec
        )
        TVStreamPresenter.present(info)
    }

    // MARK: - Remove

    private func canRemove(_ host: DisplayHost) -> Bool {
        if case .manual = host { return true }
        return host.isRegistered
    }

    private func removeTitle(_ host: DisplayHost) -> String {
        if case .manual = host { return "Remove" }
        return "Forget Registration"
    }

    private var removeMessage: String {
        guard let host = selectedHost else { return "" }
        let name = host.name ?? host.hostAddress
        if case .manual(let manual) = host {
            if manual.registeredHost != nil {
                return "This removes \(manual.manualHost.host) and deletes its saved registration keys. You will need to register again to connect."
            }
            return "Remove the console entry for \(manual.manualHost.host)?"
        }
        return "This deletes the saved registration keys for \(name). You will need to register again to connect."
    }

    private func removeSelectedHost() {
        guard let host = selectedHost else { return }
        switch host {
        case .manual(let manual):
            if let registered = manual.registeredHost {
                hostStore.deleteRegisteredHost(registered)
            }
            hostStore.deleteManualHost(manual.manualHost)
        case .discovered(let discovered):
            if let registered = discovered.registeredHost {
                hostStore.deleteRegisteredHost(registered)
            }
        case .psn:
            break
        }
        selectedHost = nil
    }
}

// MARK: - Host card

@MainActor
struct TVHostCard: View {
    let host: DisplayHost

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(host.name ?? "Console")
                    .font(.title3.bold())
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                Text(platformBadge)
                    .font(.headline.weight(.black))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.2)))
            }
            .padding(.horizontal, 28)
            .frame(height: 96)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.05, green: 0.15, blue: 0.35), Color(red: 0.1, green: 0.25, blue: 0.55)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            VStack(alignment: .leading, spacing: 10) {
                Text(host.hostAddress.isEmpty ? "–" : host.hostAddress)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 16, height: 16)
                    Text(statusText)
                        .font(.callout)
                        .foregroundColor(.secondary)
                }
                Text(host.isRegistered ? "Registered — select to connect" : "Not registered — select to register")
                    .font(.callout)
                    .foregroundColor(host.isRegistered ? .green : .orange)
                    .lineLimit(1)
                if let app = runningApp {
                    Text(app)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
            .background(Color(white: 0.14))
        }
        .frame(width: 520)
    }

    private var platformBadge: String {
        if case .manual(let manual) = host, manual.registeredHost == nil { return "PS" } // type unknown until registered
        return host.isPS5 ? "PS5" : "PS4"
    }

    private var statusText: String {
        switch host {
        case .discovered(let discovered):
            switch discovered.discoveredHost.state {
            case .ready: return "Ready"
            case .standby: return "Rest mode"
            default: return "Found on network"
            }
        case .manual:
            return "Added by IP"
        case .psn:
            return "Internet"
        }
    }

    private var statusColor: Color {
        if case .discovered(let discovered) = host {
            switch discovered.discoveredHost.state {
            case .ready: return .green
            case .standby: return .orange
            default: return .gray
            }
        }
        return .gray
    }

    private var runningApp: String? {
        guard case .discovered(let discovered) = host,
              let name = discovered.discoveredHost.runningAppName, !name.isEmpty else { return nil }
        return "Running: \(name)"
    }
}

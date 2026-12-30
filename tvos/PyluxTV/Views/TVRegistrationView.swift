// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Console registration (PIN pairing) for tvOS. Counterpart of
// ios/Pylux/Views/RegistrationView.swift; same PyluxRegistService underneath.
//
// Differences from iOS, all because Apple TV has no web view to sign in to PSN with:
//  - the PSN Account ID is typed in (numeric or base64, see PsnAccountID) and remembered;
//  - registration targets the console's address directly instead of broadcasting.

import SwiftUI
import os.log

private let tvRegistLog = OSLog(subsystem: "com.pylux.stream", category: "TVRegistration")

enum TVConsoleVersion: String, CaseIterable, Identifiable {
    case ps5 = "PS5"
    case ps4GE8 = "PS4 (firmware 8.0 or newer)"
    case ps4GE7 = "PS4 (firmware 7.x)"
    case ps4LT7 = "PS4 (older than 7.0)"

    var id: String { rawValue }

    var registTarget: PyluxRegistTarget {
        switch self {
        case .ps5: return .PS5
        case .ps4GE8: return .PS4_GE8
        case .ps4GE7: return .PS4_GE7
        case .ps4LT7: return .PS4_LT7
        }
    }

    /// Firmware < 7.0 registers with the online ID (user name) instead of the account ID.
    var usesOnlineId: Bool { self == .ps4LT7 }
}

@MainActor
struct TVRegistrationView: View {
    @ObservedObject var hostStore: HostStore
    let target: TVRegistrationTarget
    @Environment(\.dismiss) private var dismiss

    @State private var host: String
    @State private var consoleVersion: TVConsoleVersion
    @State private var psnId: String
    @State private var pin = ""
    @State private var isExecuting = false
    @State private var resultMessage: String?
    @State private var registSuccess = false
    @State private var logTail = ""
    @State private var registService: PyluxRegistService?

    init(hostStore: HostStore, target: TVRegistrationTarget) {
        self.hostStore = hostStore
        self.target = target
        _host = State(initialValue: target.hostAddress)
        _consoleVersion = State(initialValue: target.isPS5 ? .ps5 : .ps4GE8)
        _psnId = State(initialValue: SecureStore.shared.accountId)
    }

    var body: some View {
        Form {
            Section {
                TextField("IP address", text: $host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Console", selection: $consoleVersion) {
                    ForEach(TVConsoleVersion.allCases) { version in
                        Text(version.rawValue).tag(version)
                    }
                }
            } header: {
                Text("Console")
            }

            Section {
                TextField(consoleVersion.usesOnlineId ? "Online ID (user name)" : "Account ID", text: $psnId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text(consoleVersion.usesOnlineId ? "PSN Online ID" : "PSN Account ID")
            } footer: {
                Text(accountHelp)
            }

            Section {
                TextField("8-digit code", text: $pin)
                    .keyboardType(.numberPad)
                    .onChange(of: pin) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(8))
                        if digits != newValue { pin = digits }
                    }
            } header: {
                Text("Link code")
            } footer: {
                Text(consoleVersion == .ps5
                     ? "On the PS5 open Settings → System → Remote Play → Link Device and enter the 8-digit code shown there. The code expires after a few minutes."
                     : "On the PS4 open Settings → Remote Play Connection Settings → Add Device and enter the 8-digit code shown there.")
            }

            Section {
                if isExecuting {
                    HStack(spacing: 20) {
                        ProgressView()
                        Text("Registering…")
                    }
                } else if !registSuccess {
                    Button("Register") { startRegistration() }
                        .disabled(!isFormValid)
                }
                if let resultMessage {
                    Text(resultMessage)
                        .foregroundColor(registSuccess ? .green : .red)
                }
                if registSuccess {
                    Button("Done") { dismiss() }
                }
            } footer: {
                if !registSuccess, !logTail.isEmpty {
                    Text(logTail)
                        .font(.system(size: 18, design: .monospaced))
                }
            }
        }
        .navigationTitle("Register Console")
        .onDisappear {
            registService?.stop()
            registService = nil
        }
    }

    // MARK: - Validation

    private var accountHelp: String {
        if consoleVersion.usesOnlineId {
            return "Your PSN user name, exactly as written (case-sensitive)."
        }
        return "Your numeric PSN account ID, or its base64 form (12 characters ending in “=”). Get it once on a computer with scripts/psn-account-id.py from this project, or copy it from another chiaki / Pylux install. Tip: with an iPhone nearby you can type or paste using the phone’s keyboard. It is saved for next time."
    }

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedAccountId: Data? {
        PsnAccountID.parse(psnId)
    }

    private var isFormValid: Bool {
        guard !trimmedHost.isEmpty, pin.count == 8 else { return false }
        if consoleVersion.usesOnlineId {
            return !psnId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return parsedAccountId != nil
    }

    // MARK: - Registration

    private func startRegistration() {
        guard isFormValid, !isExecuting else { return }
        isExecuting = true
        resultMessage = nil
        logTail = ""

        let info = PyluxRegistInfo()
        info.target = consoleVersion.registTarget
        info.host = trimmedHost
        info.broadcast = false // a specific address; avoids needing broadcast permission
        info.pin = UInt32(pin) ?? 0

        if consoleVersion.usesOnlineId {
            info.psnOnlineId = psnId.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let accountId = parsedAccountId {
            info.psnAccountId = accountId
            // Remember it in the canonical base64 form the iOS app also uses.
            SecureStore.shared.accountId = PsnAccountID.base64String(accountId)
        }

        os_log(.default, log: tvRegistLog, "Starting registration: host=%{public}s target=%d",
               trimmedHost, Int(consoleVersion.registTarget.rawValue))

        let manualHostId = target.manualHostId
        registService = PyluxRegistService(info: info) { [self] result, hostData, log in
            isExecuting = false
            logTail = Self.tail(of: log ?? "", lines: 4)

            switch result {
            case .success:
                guard let hostData else {
                    resultMessage = "Registration reported success but returned no console data."
                    return
                }
                let registered = RegisteredHost(
                    target: Int(hostData.target),
                    apSsid: hostData.apSsid,
                    apBssid: hostData.apBssid,
                    apKey: hostData.apKey,
                    apName: hostData.apName,
                    serverMac: hostData.serverMac,
                    serverNickname: hostData.serverNickname,
                    rpRegistKey: hostData.rpRegistKey,
                    rpKeyType: Int(hostData.rpKeyType),
                    rpKey: hostData.rpKey
                )
                hostStore.addRegisteredHost(registered)
                if let manualHostId {
                    hostStore.assignRegisteredHostToManual(manualId: manualHostId, registeredId: registered.id)
                }
                registSuccess = true
                resultMessage = "Registered \(hostData.serverNickname ?? "console"). You can connect now."
            case .failed:
                resultMessage = "Registration failed. Check the address, the account ID and that the code is still valid."
            case .canceled:
                resultMessage = "Registration canceled."
            @unknown default:
                resultMessage = "Registration ended unexpectedly."
            }
        }
    }

    private static func tail(of text: String, lines count: Int) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(count).joined(separator: "\n")
    }
}

// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Add a console by IP address (tvOS). Counterpart of ios/Pylux/Views/ManualHostView.swift.
// This is the fallback when broadcast discovery does not find the console.

import SwiftUI

@MainActor
struct TVManualHostView: View {
    @ObservedObject var hostStore: HostStore
    @Environment(\.dismiss) private var dismiss

    @State private var host = ""

    var body: some View {
        Form {
            Section {
                TextField("IP address, e.g. 192.168.1.50", text: $host)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Console address")
            } footer: {
                Text("On the PS5: Settings → Network → Connection Status → View Connection Status shows the IP address. Giving the console a fixed IP in your router keeps this entry working.")
            }

            Section {
                Button("Add") { add() }
                    .disabled(trimmedHost.isEmpty)
            } footer: {
                if isDuplicate {
                    Text("This address is already in the list.")
                }
            }
        }
        .navigationTitle("Add Console by IP")
    }

    private var trimmedHost: String {
        host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDuplicate: Bool {
        !trimmedHost.isEmpty && hostStore.manualHosts.contains { $0.host == trimmedHost }
    }

    private func add() {
        let address = trimmedHost
        guard !address.isEmpty else { return }
        if !hostStore.manualHosts.contains(where: { $0.host == address }) {
            hostStore.addManualHost(ManualHost(host: address))
        }
        dismiss()
    }
}

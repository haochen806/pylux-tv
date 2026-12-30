// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// SwiftUI layer drawn over the video by TVStreamViewController: connecting spinner, stats row,
// in-stream menu, console login-PIN entry and the "stream ended" message.

import SwiftUI

@MainActor
final class TVStreamOverlayModel: ObservableObject {
    enum Panel: Equatable {
        case hidden
        case menu
        case pin(incorrect: Bool)
        case ended(title: String, message: String)
    }

    @Published var panel: Panel = .hidden
    @Published var connecting = true
    @Published var connectionPhase = ""
    @Published var showStats: Bool
    @Published var statsText = ""
    @Published var displayMode: DisplayMode = .fit
    @Published var pinEntry = ""

    // Set by TVStreamViewController.
    var onResume: () -> Void = {}
    var onDisconnect: () -> Void = {}
    var onSendPS: () -> Void = {}
    var onSubmitPin: (String) -> Void = { _ in }
    var onDismissEnded: () -> Void = {}
    /// Menu/Back pressed while focus is inside this overlay.
    var onExit: () -> Void = {}

    init(showStats: Bool) {
        self.showStats = showStats
    }

    func cycleDisplayMode() {
        let all = DisplayMode.allCases
        guard let index = all.firstIndex(of: displayMode) else { return }
        displayMode = all[(index + 1) % all.count]
    }
}

@MainActor
struct TVStreamOverlayView: View {
    @ObservedObject var model: TVStreamOverlayModel

    var body: some View {
        ZStack {
            if model.showStats, !model.connecting, model.panel == .hidden, !model.statsText.isEmpty {
                statsRow
            }

            switch model.panel {
            case .hidden:
                if model.connecting {
                    connectingPanel
                }
            case .menu:
                menuPanel
            case .pin(let incorrect):
                pinPanel(incorrect: incorrect)
            case .ended(let title, let message):
                endedPanel(title: title, message: message)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onExitCommand { model.onExit() }
    }

    // MARK: - Stats

    private var statsRow: some View {
        VStack {
            Text(model.statsText)
                .font(.system(size: 22, weight: .regular, design: .monospaced))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.45))
                .cornerRadius(10)
                .padding(.top, 24)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Connecting

    private var connectingPanel: some View {
        ZStack {
            Color.black.opacity(0.62)
            VStack(spacing: 28) {
                ProgressView()
                    .scaleEffect(1.6)
                Text(model.connectionPhase.isEmpty ? "Connecting…" : model.connectionPhase)
                    .font(.title3)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                Text("Press Back to cancel.")
                    .font(.callout)
                    .foregroundColor(.white.opacity(0.7))
                // A focusable control keeps the focus engine (and the Back press) inside this
                // overlay while connecting.
                Button("Cancel") { model.onDisconnect() }
            }
            .padding(60)
        }
    }

    // MARK: - In-stream menu

    private var menuPanel: some View {
        ZStack {
            Color.black.opacity(0.72)
            VStack(spacing: 18) {
                Text("Stream Menu")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                    .padding(.bottom, 12)

                Button { model.onResume() } label: {
                    menuLabel("Resume", systemImage: "play.fill")
                }
                Button { model.onSendPS() } label: {
                    menuLabel("PS Button", systemImage: "house.fill")
                }
                Button { model.showStats.toggle() } label: {
                    menuLabel("Stats: \(model.showStats ? "On" : "Off")", systemImage: "chart.bar.fill")
                }
                Button { model.cycleDisplayMode() } label: {
                    menuLabel("Picture: \(model.displayMode.rawValue)", systemImage: "rectangle.arrowtriangle.2.inward")
                }
                Button(role: .destructive) { model.onDisconnect() } label: {
                    menuLabel("Disconnect", systemImage: "xmark.circle.fill")
                }

                Text("Open this menu: hold OPTIONS + SHARE for 2 seconds, or press Back on the Apple TV remote.")
                    .font(.footnote)
                    .foregroundColor(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
                    .padding(.top, 20)
            }
            .padding(60)
        }
    }

    private func menuLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 18) {
            Image(systemName: systemImage)
                .frame(width: 44)
            Text(title)
            Spacer(minLength: 0)
        }
        .frame(width: 520, alignment: .leading)
    }

    // MARK: - Console login PIN

    private func pinPanel(incorrect: Bool) -> some View {
        ZStack {
            Color.black.opacity(0.9)
            VStack(spacing: 26) {
                Text(incorrect ? "Incorrect PIN" : "Login PIN required")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text(incorrect
                     ? "The PIN was incorrect. Enter the login PIN of the console user."
                     : "This console user is protected by a login PIN. Enter it to continue.")
                    .font(.body)
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
                TextField("PIN", text: $model.pinEntry)
                    .keyboardType(.numberPad)
                    .frame(maxWidth: 420)
                    .onChange(of: model.pinEntry) { _, newValue in
                        let digits = String(newValue.filter(\.isNumber).prefix(4))
                        if digits != newValue {
                            model.pinEntry = digits
                        }
                    }
                HStack(spacing: 40) {
                    Button("Cancel", role: .cancel) { model.onDisconnect() }
                    Button("Submit") { model.onSubmitPin(model.pinEntry) }
                        .disabled(model.pinEntry.count != 4)
                }
            }
            .padding(60)
        }
    }

    // MARK: - Ended / error

    private func endedPanel(title: String, message: String) -> some View {
        ZStack {
            Color.black.opacity(0.85)
            VStack(spacing: 28) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text(message)
                    .font(.body)
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 1000)
                Button("OK") { model.onDismissEnded() }
            }
            .padding(60)
        }
    }
}

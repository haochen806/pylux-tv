// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Full-screen stream screen for tvOS.
//
// Why this is a UIKit GCEventViewController and not a SwiftUI view (as on iOS):
// on tvOS a game controller also drives the focus UI — B/Circle and Menu/Options are the
// system "back" press. Left alone, pressing Circle in a game would pop this screen (or drop
// to the Home screen). `GCEventViewController.controllerUserInteractionEnabled = false`
// stops controller input from reaching UIKit while a game is being played; it is switched
// back on whenever a local panel (menu, PIN entry, error) needs the focus engine.
//
// The same controller that plays the game also navigates the in-stream menu, so while a
// panel is open the pad is withheld from the console via `StreamInput.physicalInputSuspended`.

import Combine
import GameController
import SwiftUI
import UIKit
import os.log

private let tvStreamLog = OSLog(subsystem: "com.pylux.stream", category: "TVStream")

private func tvQuitReasonDescription(_ reason: Int32) -> String {
    // Mirrors chiakiQuitReasonDescription in ios/Pylux/Views/StreamView.swift.
    switch reason {
    case 0: return "Stream stopped normally."
    case 1: return "Stopped."
    case 0x01000001: return "Session request failed (unknown reason)."
    case 0x01000002: return "Connection refused by console. It may be in use or not ready."
    case 0x01000003: return "Streaming is already in use on the console."
    case 0x01000004: return "The console ended streaming unexpectedly. Please wait and try again."
    case 0x02000001: return "Control connection failed (unknown)."
    case 0x02000002: return "Control connection refused. Check network settings."
    case 0x04000001: return "Stream connection timed out."
    default:
        return String(format: "Stream ended (code: 0x%08x).", UInt32(bitPattern: reason))
    }
}

// MARK: - Presenter

@MainActor
enum TVStreamPresenter {
    /// Presents the stream full screen over whatever is currently on top.
    static func present(_ connectInfo: StreamConnectInfo, onFinish: @escaping () -> Void = {}) {
        present(connectInfo, onFinish: onFinish, attempt: 0)
    }

    private static func present(_ connectInfo: StreamConnectInfo, onFinish: @escaping () -> Void, attempt: Int) {
        guard let top = topViewController() else {
            os_log(.error, log: tvStreamLog, "present: no view controller to present from")
            return
        }
        guard !(top is TVStreamViewController) else { return } // already streaming
        // Often called from an alert button ("Connect anyway"): the alert is still on top and
        // on its way out. Presenting from it would be dropped, so wait for it to leave.
        if top is UIAlertController || top.isBeingDismissed || top.isBeingPresented {
            guard attempt < 8 else {
                os_log(.error, log: tvStreamLog, "present: presenter never settled; giving up")
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                present(connectInfo, onFinish: onFinish, attempt: attempt + 1)
            }
            return
        }
        let controller = TVStreamViewController(connectInfo: connectInfo)
        controller.onFinish = onFinish
        top.present(controller, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

// MARK: - Stream view controller

final class TVStreamViewController: GCEventViewController {
    var onFinish: (() -> Void)?

    private let connectInfo: StreamConnectInfo
    private let session: StreamSession
    private let model: TVStreamOverlayModel
    private let videoView: StreamVideoUIView
    private var overlayHost: UIHostingController<TVStreamOverlayView>?

    private var cancellables = Set<AnyCancellable>()
    private var observers: [NSObjectProtocol] = []
    private var statsTimer: Timer?
    private var lastDroppedFrames: Int64 = -1
    private var lastMenuToggle = Date.distantPast
    private var hasConnected = false
    private var finished = false
    private var started = false

    init(connectInfo: StreamConnectInfo) {
        self.connectInfo = connectInfo
        self.session = StreamSession(connectInfo: connectInfo, input: StreamInput())
        self.model = TVStreamOverlayModel(showStats: TVDefaults.statsOverlayEnabled)
        self.videoView = StreamVideoUIView(frame: .zero)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        videoView.frame = view.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoView.setupDisplayLayer()
        videoView.updateVideoGravity(model.displayMode)
        view.addSubview(videoView)

        let host = UIHostingController(rootView: TVStreamOverlayView(model: model))
        host.view.backgroundColor = .clear
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        overlayHost = host

        wireModel()
        bindSession()
        session.attachToView(videoView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        // Controller input alone does not reset tvOS's idle timer once it stops flowing
        // through UIKit, so the screensaver would start mid-game.
        UIApplication.shared.isIdleTimerDisabled = true
        installRemoteMenuHandlers()
        startStatsTimer()
        updateInteraction()
        session.resume()
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if let overlayHost { return [overlayHost] }
        return super.preferredFocusEnvironments
    }

    /// `controllerUserInteractionEnabled` only takes effect while this controller is in the
    /// responder chain. During play nothing in the overlay is focusable, so claim first
    /// responder explicitly instead of leaving it to whatever was focused before.
    override var canBecomeFirstResponder: Bool { true }

    // MARK: Wiring

    private func wireModel() {
        model.onResume = { [weak self] in self?.resumeFromMenu() }
        model.onDisconnect = { [weak self] in self?.finish() }
        model.onSendPS = { [weak self] in self?.sendPSButton() }
        model.onSubmitPin = { [weak self] pin in self?.submitPin(pin) }
        model.onDismissEnded = { [weak self] in self?.finish() }
        model.onExit = { [weak self] in self?.handleMenuPress() }

        model.$displayMode
            .sink { [weak self] mode in self?.videoView.updateVideoGravity(mode) }
            .store(in: &cancellables)

        model.$showStats
            .dropFirst()
            .sink { [weak self] on in
                if on { self?.lastDroppedFrames = -1 } // first tick reads 0, not the lifetime total
                TVDefaults.statsOverlayEnabled = on
            }
            .store(in: &cancellables)
    }

    private func bindSession() {
        session.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in self?.handleState(state) }
            .store(in: &cancellables)

        session.$connectionPhase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.model.connectionPhase = phase }
            .store(in: &cancellables)

        // OPTIONS+SHARE chord (held ~2 s) fired in the lib -> open the in-stream menu.
        session.$menuRequestToken
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showMenu() }
            .store(in: &cancellables)

        // tvOS suspends background apps almost immediately; end the session cleanly instead
        // of leaving the console streaming to a frozen client.
        let background = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.finish(animated: false) }
        }
        let connected = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.installRemoteMenuHandlers() }
        }
        observers = [background, connected]
    }

    // MARK: Session state

    private func handleState(_ state: StreamState) {
        guard !finished else { return }
        switch state {
        case .connecting:
            model.connecting = true
        case .connected:
            hasConnected = true
            model.connecting = false
            lastDroppedFrames = -1
            if case .pin = model.panel { model.panel = .hidden }
            session.attachToView(videoView)
            releasePhysicalInputSoon()
        case .loginPinRequest(let incorrect):
            model.connecting = false
            model.pinEntry = ""
            session.input.physicalInputSuspended = true
            model.panel = .pin(incorrect: incorrect)
        case .quit(let reason, let reasonString):
            model.connecting = false
            session.input.physicalInputSuspended = true
            model.panel = .ended(title: "Stream Ended",
                                 message: reasonString ?? tvQuitReasonDescription(reason))
        case .createError(let code, let message):
            model.connecting = false
            session.input.physicalInputSuspended = true
            let text: String
            if let message, !message.isEmpty {
                text = "\(message) (code \(code))"
            } else {
                text = "Connection failed (code \(code)). Check that the console is on and reachable."
            }
            model.panel = .ended(title: "Connection Error", message: text)
        case .idle:
            // The session thread ended without a quit event after we were streaming.
            if hasConnected, started {
                model.connecting = false
                session.input.physicalInputSuspended = true
                if case .ended = model.panel {} else {
                    model.panel = .ended(title: "Stream Ended", message: "The stream has ended.")
                }
            }
        }
        updateInteraction()
    }

    /// True while a game is actually being played (nothing local needs the controller).
    private var isPlaying: Bool {
        if case .connected = session.state, model.panel == .hidden { return true }
        return false
    }

    /// Route controller input: to the game only while playing, to the focus UI otherwise.
    private func updateInteraction() {
        let playing = isPlaying
        if controllerUserInteractionEnabled == playing {
            controllerUserInteractionEnabled = !playing
            os_log(.default, log: tvStreamLog, "controllerUserInteractionEnabled=%d", playing ? 0 : 1)
        }
        if playing {
            becomeFirstResponder()
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    // MARK: Menu

    private func showMenu() {
        guard !finished, model.panel == .hidden, !model.connecting else { return }
        session.input.physicalInputSuspended = true
        model.panel = .menu
        updateInteraction()
    }

    private func resumeFromMenu() {
        guard case .menu = model.panel else { return }
        model.panel = .hidden
        updateInteraction()
        releasePhysicalInputSoon()
    }

    /// Give the button that closed the panel (X on "Resume", Circle for "back") time to be
    /// released before the pad is handed back to the console, so it is not replayed in-game.
    private func releasePhysicalInputSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !self.finished, self.model.panel == .hidden else { return }
            self.session.input.physicalInputSuspended = false
        }
    }

    /// Menu/Back from the focus UI (Siri Remote Back, controller Circle/Options while a panel
    /// is open). Reached via UIKit presses and via SwiftUI's onExitCommand; both can fire for
    /// one physical press, hence the debounce.
    private func handleMenuPress() {
        let now = Date()
        guard now.timeIntervalSince(lastMenuToggle) > 0.3 else { return }
        lastMenuToggle = now

        switch model.panel {
        case .menu:
            resumeFromMenu()
        case .pin, .ended:
            finish()
        case .hidden:
            if model.connecting {
                finish() // cancel the connection attempt
            } else {
                showMenu()
            }
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // Swallow Menu so UIKit never treats it as "leave the app"; acted on in pressesEnded.
        if presses.contains(where: { $0.type == .menu }) { return }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) {
            handleMenuPress()
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) { return }
        super.pressesCancelled(presses, with: event)
    }

    /// While playing, controller input bypasses UIKit, so the Siri Remote's Back/Menu button
    /// produces no press event. Watch it through GameController instead: it is the way to open
    /// the menu without a chord. (Micro-gamepad-only controllers = the remote; a DualSense's
    /// Options button is `buttonMenu` on its extended profile and must keep going to the game.)
    private func installRemoteMenuHandlers() {
        for controller in GCController.controllers() where controller.extendedGamepad == nil {
            controller.microGamepad?.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
                guard pressed else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isPlaying else { return } // UIKit path handles the rest
                    self.handleMenuPress()
                }
            }
        }
    }

    private func removeRemoteMenuHandlers() {
        for controller in GCController.controllers() where controller.extendedGamepad == nil {
            controller.microGamepad?.buttonMenu.pressedChangedHandler = nil
        }
    }

    // MARK: Actions

    /// Tap the PS button on the console (the pad's own PS/Home button belongs to tvOS).
    private func sendPSButton() {
        var state = ChiakiControllerState()
        chiaki_controller_state_set_idle(&state)
        state.buttons = UInt32(1 << 15) // CHIAKI_CONTROLLER_BUTTON_PS
        session.input.syncTouchOverlayState(state)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            self?.session.input.clearTouchOverlayState()
        }
        resumeFromMenu() // the console UI that opens is driven with the pad
    }

    private func submitPin(_ pin: String) {
        guard case .pin = model.panel else { return }
        model.pinEntry = ""
        model.panel = .hidden
        model.connecting = true
        session.sendLoginPin(pin)
        updateInteraction()
    }

    private func finish(animated: Bool = true) {
        guard !finished else { return }
        finished = true
        os_log(.default, log: tvStreamLog, "finish: ending stream screen")

        statsTimer?.invalidate()
        statsTimer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        cancellables.removeAll()
        removeRemoteMenuHandlers()

        session.input.clearTouchOverlayState()
        session.pause()
        UIApplication.shared.isIdleTimerDisabled = false
        controllerUserInteractionEnabled = true

        let done = onFinish
        dismiss(animated: animated) { done?() }
    }

    // MARK: Stats

    private func startStatsTimer() {
        statsTimer?.invalidate()
        // Once per second, matching libchiaki's connection-quality cadence.
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateStats() }
        }
    }

    private func updateStats() {
        guard model.showStats, case .connected = session.state, let m = session.metrics() else { return }
        let drops: Int64 = lastDroppedFrames < 0 ? 0 : max(0, Int64(m.droppedFrames) - lastDroppedFrames)
        lastDroppedFrames = Int64(m.droppedFrames)
        var parts: [String] = []
        parts.append(String(format: "%.1f Mbps", m.bitrateMbps))
        parts.append(String(format: "PL %.1f%%", m.packetLoss * 100.0))
        parts.append("DF/s \(drops)")
        parts.append(String(format: "%.0f FPS", m.fps))
        if m.rttMs > 0 { parts.append(String(format: "%.0f ms", m.rttMs)) }
        parts.append("\(m.width)×\(m.height)")
        model.statsText = parts.joined(separator: "   •   ")
    }
}

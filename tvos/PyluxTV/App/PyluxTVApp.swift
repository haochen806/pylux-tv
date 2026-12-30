// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// tvOS (Apple TV) entry point. Local-network Remote Play only for now — see tvos/HANDOFF.md.

import SwiftUI

@main
struct PyluxTVApp: App {
    @StateObject private var hostStore = HostStore()

    init() {
        TVDefaults.applyFirstLaunchDefaults()
    }

    var body: some Scene {
        WindowGroup {
            TVHomeView()
                .environmentObject(hostStore)
                .preferredColorScheme(.dark)
        }
    }
}

/// Stream defaults that make sense on a TV. The shared `StreamPreferences` defaults are tuned for
/// phones (720p, auto bitrate); a living-room screen on a home network wants 1080p and more bits.
enum TVDefaults {
    /// 1080p index in `kResolutions`.
    static let resolutionIndex1080p = 3
    static let defaultBitrateKbps = 30_000

    /// Stats overlay on/off. Kept in UserDefaults on tvOS because the shared
    /// `StreamPreferences.streamStatsOverlayEnabled` is not part of that struct's CodingKeys,
    /// so it does not survive a save/load round trip (see tvos/HANDOFF.md, "Upstream notes").
    private static let statsOverlayKey = "tv.streamStatsOverlayEnabled"
    static var statsOverlayEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: statsOverlayKey) }
        set { UserDefaults.standard.set(newValue, forKey: statsOverlayKey) }
    }

    static func applyFirstLaunchDefaults() {
        guard SecureStore.shared.streamPreferencesData == nil else { return }
        var prefs = StreamPreferences()
        prefs.resolutionIndex = resolutionIndex1080p
        prefs.fps = 60
        prefs.codec = 1 // H.265
        prefs.bitrate = defaultBitrateKbps
        prefs.save()
    }
}

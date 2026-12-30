// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Stand-ins for iOS-only types that shared code (StreamSession, StreamVideoView) refers to.
// The real definitions live in ios/Pylux files that are not part of the tvOS target.

import AVFoundation
import Combine
import Foundation

/// iOS defines this in Views/StreamView.swift (not built for tvOS). Keep the cases in sync.
enum DisplayMode: String, CaseIterable {
    case fit = "Fit"
    case zoom = "Zoom"
    case stretch = "Stretch"
}

/// Picture in Picture is not offered on tvOS; `StreamSession` only needs the type to exist.
/// Same surface as ios/Pylux/Services/PictureInPictureManager.swift, all no-ops.
@MainActor
final class PictureInPictureManager: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false

    var restoreUserInterface: (() -> Void)?
    var pipClosedByUser: (() -> Void)?

    func configure(with layer: AVSampleBufferDisplayLayer) {}
    func startIfPossible() {}
    func stop() {}
    func tearDown() {}
}

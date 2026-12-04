//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import SwiftUI

extension AppEnvironment {

    /// Controls whether livestream joins opt in to HLS playback.
    enum HLSPlaybackIntegration: Hashable, Debuggable {
        case enabled, disabled

        /// Label consumed by the shared debug menu renderer.
        var title: String {
            switch self {
            case .enabled:
                return "Enabled"
            case .disabled:
                return "Disabled"
            }
        }
    }

    nonisolated(unsafe) static var hlsPlaybackIntegration:
        HLSPlaybackIntegration = .enabled
}

extension DebugMenu {

    struct HLSPlaybackToggleView: View {

        @State private var value = AppEnvironment.hlsPlaybackIntegration {
            didSet { AppEnvironment.hlsPlaybackIntegration = value }
        }

        var body: some View {
            ItemMenuView(
                items: [.enabled, .disabled],
                currentValue: value,
                label: "HLS Playback",
                availableAfterLogin: true,
                updater: { value = $0 }
            )
        }
    }
}

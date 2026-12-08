//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamVideoSwiftUI
import SwiftUI

extension AppEnvironment {

    /// Controls how the demo joins a livestream.
    enum LivestreamJoinPolicyIntegration: Hashable, Debuggable {
        /// `CallViewModel` joins, and the player does not.
        case none
        /// A full-screen `LivestreamPlayer` loads, waits and joins.
        /// It skips the demo's encryption setup.
        case live

        /// Label consumed by the shared debug menu renderer.
        var title: String {
            switch self {
            case .none:
                return "None"
            case .live:
                return "Live"
            }
        }
    }

    nonisolated(unsafe) static var livestreamJoinPolicy:
        LivestreamJoinPolicyIntegration = .none
}

extension DebugMenu {

    struct LivestreamJoinPolicyToggleView: View {

        @State private var value = AppEnvironment.livestreamJoinPolicy {
            didSet { AppEnvironment.livestreamJoinPolicy = value }
        }

        var body: some View {
            ItemMenuView(
                items: [.none, .live],
                currentValue: value,
                label: "Livestream Join Policy",
                availableAfterLogin: true,
                updater: { value = $0 }
            )
        }
    }
}

/// The livestream that the full-screen player shows.
struct LivestreamPlayerTarget: Identifiable {
    let callType: String
    let callId: String
    var id: String { "\(callType):\(callId)" }
}

/// Full-screen `.live` player. The close button covers the states with no
/// leave button, such as the waiting view.
struct DemoLivestreamPlayerCover: View {

    let target: LivestreamPlayerTarget
    let onDismiss: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            LivestreamPlayer(
                type: target.callType,
                id: target.callId,
                joinPolicy: .live,
                showsLeaveCallButton: true,
                enableHLSPlayback: AppEnvironment.hlsPlaybackIntegration == .enabled,
                onDismiss: onDismiss
            )
            .enablePictureInPicture(AppEnvironment.pictureInPictureIntegration == .enabled)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .padding()
            }
        }
    }
}

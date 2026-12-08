//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamVideo
import StreamVideoSwiftUI
import SwiftUI

extension LivestreamPlayer.JoinPolicy: Debuggable {

    /// Label consumed by the shared debug menu renderer.
    var title: String {
        switch self {
        case .none:
            return "None"
        case .auto:
            return "Auto"
        case .live:
            return "Live"
        }
    }
}

extension AppEnvironment {

    /// The join policy of the demo's livestream player.
    nonisolated(unsafe) static var livestreamJoinPolicy:
        LivestreamPlayer<DefaultViewFactory>.JoinPolicy = .none

    /// Whether the livestream player joins the call, not `CallViewModel`.
    /// The player skips the demo's encryption setup.
    static func livestreamPlayerJoins(callType: String) -> Bool {
        isCallTypeLivestream(callType) && livestreamJoinPolicy != .none
    }

    /// Whether a `.live` player shows this call. It stays through Stop Live
    /// and closes through `onDismiss`.
    static func isLivePlayerCall(_ call: Call?) -> Bool {
        guard let call else { return false }
        return isCallTypeLivestream(call.callType) && livestreamJoinPolicy == .live
    }
}

extension CallViewModel {

    /// Shows the livestream player without a join when the player joins.
    /// - Returns: Whether the player owns the join.
    func showLivestreamIfPlayerJoins(callType: String, callId: String) -> Bool {
        guard AppEnvironment.livestreamPlayerJoins(callType: callType) else {
            return false
        }
        let streamVideo = InjectedValues[\.streamVideo]
        setActiveCall(streamVideo.call(callType: callType, callId: callId))
        return true
    }
}

extension DebugMenu {

    struct LivestreamJoinPolicyToggleView: View {

        @State private var value = AppEnvironment.livestreamJoinPolicy {
            didSet { AppEnvironment.livestreamJoinPolicy = value }
        }

        var body: some View {
            ItemMenuView(
                items: [.none, .auto, .live],
                currentValue: value,
                label: "Livestream Join Policy",
                availableAfterLogin: true,
                updater: { value = $0 }
            )
        }
    }
}

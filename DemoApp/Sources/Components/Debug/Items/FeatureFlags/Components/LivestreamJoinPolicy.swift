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
}

extension AppState {

    /// The join policy of the player that shows `call`. Only a livestream
    /// opened by `showLivestreamIfPlayerJoins` uses the setting.
    func livestreamJoinPolicy(for call: Call?) -> LivestreamPlayer<DefaultViewFactory>.JoinPolicy {
        guard let call, let player = livestreamPlayerCall, player.cId == call.cId else {
            return .none
        }
        return player.policy
    }
}

extension CallViewModel {

    /// Shows the livestream player without a join when the player joins.
    /// The player skips the demo's encryption setup.
    /// - Returns: Whether the player owns the join.
    func showLivestreamIfPlayerJoins(callType: String, callId: String) -> Bool {
        let policy = AppEnvironment.livestreamJoinPolicy
        guard AppEnvironment.isCallTypeLivestream(callType), policy != .none else {
            return false
        }
        let call = InjectedValues[\.streamVideo].call(callType: callType, callId: callId)
        AppState.shared.livestreamPlayerCall = (call.cId, policy)
        setActiveCall(call)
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

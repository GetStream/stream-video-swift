//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension HLSPlayer {

    /// The store of the player: it keeps what the player remembers, and its
    /// middleware and effects drive the `AVPlayer`.
    enum Namespace: StoreNamespace {

        typealias State = StoreState

        typealias Action = StoreAction

        static let identifier: String = "hls.player.store"

        static func reducers() -> [Reducer<Namespace>] {
            [DefaultReducer()]
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension CallKitService {

    /// The store of the service: its middleware handle the CallKit actions
    /// and the call events in order, on one serial queue.
    enum Namespace: StoreNamespace {

        typealias State = StoreState

        typealias Action = StoreAction

        static let identifier: String = "io.getstream.callkit.store"
    }
}

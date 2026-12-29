//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Where a call is, from ringing to leaving.
public enum CallLifecycleState: Equatable, Sendable {
    /// The direction of a ringing call.
    public enum Direction: Equatable, Sendable {
        /// Another user is calling the current user.
        case incoming
        /// The current user is calling other users.
        case outgoing
    }

    /// Nothing happened yet.
    case idle
    /// The call is ringing.
    case ringing(Direction)
    /// A join is in progress.
    case joining
    /// The call is joined.
    case joined
    /// The connection is being restored after the call was joined.
    case reconnecting
    /// The call was left or rejected.
    /// To rejoin, get a new call from `StreamVideo`.
    case left
}

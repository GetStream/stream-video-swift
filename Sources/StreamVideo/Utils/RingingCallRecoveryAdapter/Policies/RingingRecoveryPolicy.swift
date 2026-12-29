//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation

/// An asynchronous ringing-call action.
typealias RingingRecoveryAction = @Sendable () async throws -> Void

/// Decides when and how to act on a ringing call.
protocol RingingRecoveryPolicy {
    /// Actions requested by this policy.
    var actionPublisher: AnyPublisher<RingingRecoveryAction, Never> { get }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation

/// Requests CallKit transactions without exposing ``CallKitService``.
///
/// The requester forwards to ``CallKitService/requestTransaction(_:)``, so an
/// override of the hook sees every request. It holds the service weakly. The
/// service stays alive until the request returns. A request that finds the
/// service gone does nothing and doesn't build its action.
///
/// ``whileServiceIsAlive(isolation:_:)`` gives the callers of the requester
/// the same lifetime for the work around a request.
final class CallKitTransactionRequester: Sendable {

    private let handler: @Sendable (() -> CXAction) async throws -> Void
    private let serviceIfAlive: @Sendable () -> AnyObject?

    /// Creates a requester bound to a service.
    ///
    /// - Parameter service: The service whose hook receives the requests.
    init(service: CallKitService) {
        handler = { [weak service] makeAction in
            try await service?.requestTransaction(makeAction())
        }
        serviceIfAlive = { [weak service] in service }
    }

    /// Requests a transaction for the action.
    ///
    /// The requester promotes the service first and builds the action only
    /// then.
    func request(_ makeAction: @autoclosure () -> CXAction) async throws {
        try await handler(makeAction)
    }

    /// Runs the operation while the service is alive.
    ///
    /// The operation doesn't run when the service is gone. The service stays
    /// alive until the operation returns. The operation runs on the actor of
    /// the caller.
    func whileServiceIsAlive(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async -> Void
    ) async {
        guard let service = serviceIfAlive() else {
            return
        }
        defer { withExtendedLifetime(service) {} }
        await operation()
    }
}

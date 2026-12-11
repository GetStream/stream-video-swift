//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// The boundary between ``CallKitService`` and the system call UI.
///
/// The service decides what happens to a call. An adapter reports that
/// decision to the system.
protocol CallBackendSystemAdapting: Sendable {

    /// Reports an incoming call to the system.
    ///
    /// - Parameters:
    ///   - uuid: The identifier the system uses for the call.
    ///   - callerName: The name the system call UI shows.
    ///   - callerId: The handle of the caller.
    ///   - hasVideo: Whether the call has video.
    ///   - completion: Called with the error the system reports, if any.
    func reportIncomingCall(
        uuid: UUID,
        callerName: String,
        callerId: String,
        hasVideo: Bool,
        completion: @Sendable @escaping (Error?) -> Void
    )

    /// Reports that the same user answered the call on another device.
    func reportAnsweredElsewhere(callUUID: UUID)

    /// Reports that the call was declined elsewhere.
    func reportDeclinedElsewhere(callUUID: UUID)

    /// Reports that the call failed after the system accepted it.
    ///
    /// The call UUID is an autoclosure so that an adapter resolves its provider
    /// before it evaluates the argument.
    func reportFailed(callUUID: @autoclosure () -> UUID)
}

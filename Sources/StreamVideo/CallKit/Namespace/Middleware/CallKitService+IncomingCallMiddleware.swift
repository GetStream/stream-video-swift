//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension CallKitService.Namespace {

    /// Prepares a reported incoming call: it connects the client, fetches the
    /// call, and then rings it or ends it when it was handled elsewhere.
    final class IncomingCallMiddleware: Middleware<CallKitService.Namespace>, @unchecked Sendable {

        private weak var service: CallKitService?

        init(service: CallKitService) {
            self.service = service
            super.init()
        }

        override func apply(
            state: State,
            action: Action,
            file: StaticString,
            function: StaticString,
            line: UInt
        ) {
            switch action {
            case let .didReportIncomingCall(
                callUUID,
                cid,
                localizedCallerName,
                callerId,
                hasVideo
            ):
                prepareIncomingCall(
                    callUUID: callUUID,
                    cid: cid,
                    localizedCallerName: localizedCallerName,
                    callerId: callerId,
                    hasVideo: hasVideo
                )
            default:
                break
            }
        }

        // MARK: - Private Helpers

        private func prepareIncomingCall(
            callUUID: UUID,
            cid: String,
            localizedCallerName: String,
            callerId: String,
            hasVideo: Bool
        ) {
            guard
                let service,
                let streamVideo = service.streamVideo,
                let callEntry = service.callEntry(for: callUUID)
            else {
                // The client can go away before the store runs this.
                log.warning(
                    """
                    CallKit operation:reportIncomingCall cannot be fulfilled because 
                    StreamVideo is nil.
                    """,
                    subsystems: .callKit
                )
                service?.callEnded(
                    cid,
                    ringingTimedOut: false,
                    leaveReason: StreamRejectionReasonProvider
                        .HandledCallReason
                        .notConfigured
                        .rawValue
                )
                return
            }

            Task(disposableBag: service.disposableBag) { @MainActor [weak service] in
                guard let service else {
                    return
                }
                do {

                    if streamVideo.state.connection != .connected {
                        let result = await Task(disposableBag: service.disposableBag) { [weak service] in
                            try await service?.streamVideo?.connect()
                        }.result

                        switch result {
                        case .success:
                            break
                        case let .failure(failure):
                            throw failure
                        }
                    }

                    guard
                        service.callEntry(for: callUUID) === callEntry,
                        !callEntry.hasBeenAnswered
                    else { return }

                    if streamVideo.state.ringingCall?.cId != callEntry.call.cId {
                        streamVideo.state.ringingCall = callEntry.call
                    }

                    try service.missingPermissionPolicy
                        .policy
                        .reportCall()

                    let callState = try await callEntry.call.get()
                    // A delayed GET can include this device's own acceptance.
                    guard
                        service.callEntry(for: callUUID) === callEntry,
                        !callEntry.hasBeenAnswered
                    else { return }

                    if let leaveReason = service.checkIfCallWasHandled(callState: callState) {
                        log.debug(
                            "Ending call with reason:\(leaveReason) { uuid:\(callUUID), cid:\(cid), callerId:\(callerId), callerName:\(localizedCallerName) }",
                            subsystems: .callKit
                        )
                        service.callEnded(
                            cid,
                            ringingTimedOut: false,
                            leaveReason: leaveReason
                        )
                    } else {
                        callEntry.createdBy = callState.call.createdBy.toUser
                        service.setUpRingingTimer(for: callState)
                    }
                } catch {
                    guard
                        service.callEntry(for: callUUID) === callEntry,
                        !callEntry.hasBeenAnswered
                    else { return }

                    log.error(
                        """
                        Failed to report incoming call with 
                        cid: \(cid)
                        localizedCallerName: \(localizedCallerName)
                        hasVideo: \(hasVideo)
                        """,
                        subsystems: .callKit,
                        error: error
                    )
                    service.callEnded(
                        cid,
                        ringingTimedOut: false,
                        leaveReason: StreamRejectionReasonProvider
                            .HandledCallReason
                            .reportCallFailed
                            .rawValue
                    )
                }
            }
        }
    }
}

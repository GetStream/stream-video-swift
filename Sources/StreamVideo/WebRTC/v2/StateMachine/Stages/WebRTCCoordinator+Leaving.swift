//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension WebRTCCoordinator.StateMachine.Stage {

    /// Creates and returns a leaving stage for the WebRTC coordinator state
    /// machine.
    /// - Parameter context: The context for the leaving stage.
    /// - Returns: A `LeavingStage` instance representing the leaving state of
    ///   the WebRTC coordinator.
    static func leaving(
        _ context: Context,
        reason: String?,
        initiator: Call.LeaveInitiator = .sdkError
    ) -> WebRTCCoordinator.StateMachine.Stage {
        LeavingStage(
            context,
            reason: reason,
            initiator: initiator
        )
    }
}

extension WebRTCCoordinator.StateMachine.Stage {

    /// Represents the leaving stage in the WebRTC coordinator state machine.
    final class LeavingStage:
        WebRTCCoordinator.StateMachine.Stage,
        @unchecked Sendable {
        private let reason: String?
        private let initiator: Call.LeaveInitiator
        private let disposableBag = DisposableBag()
        private var coordinator: WebRTCCoordinator?

        /// Initializes a new instance of `LeavingStage`.
        /// - Parameter context: The context for the leaving stage.
        init(
            _ context: Context,
            reason: String?,
            initiator: Call.LeaveInitiator
        ) {
            self.reason = reason
            self.initiator = initiator
            coordinator = context.coordinator
            super.init(id: .leaving, context: context)
        }

        /// Performs the transition from a previous stage to this leaving stage.
        /// - Parameter previousStage: The stage from which the transition is
        ///   occurring.
        /// - Returns: This `LeavingStage` instance if the transition is valid,
        ///   otherwise `nil`.
        /// - Note: Valid transition from: `.joined`, `.disconnected`,
        ///   `.connecting`, `.connected`, `.joining`,
        ///   `.peerConnectionPreparing`, `.hlsPlayback`, `.fastReconnecting`,
        ///   `.fastReconnected`, `.rejoining`, `.migrating`, `.migrated`
        override func transition(
            from previousStage: WebRTCCoordinator.StateMachine.Stage
        ) -> Self? {
            switch previousStage.id {
            case .joined, .disconnected, .connecting, .connected, .joining, .peerConnectionPreparing, .hlsPlayback,
                 .fastReconnecting, .fastReconnected, .rejoining, .migrating, .migrated:
                execute()
                return self
            default:
                return nil
            }
        }

        /// Executes the leaving process.
        private func execute() {
            let coordinator = coordinator ?? context.coordinator
            self.coordinator = nil
            Task(disposableBag: disposableBag) { [weak self, coordinator] in
                guard let self else { return }
                do {
                    guard
                        let coordinator
                    else {
                        throw ClientError("WebRCTAdapter instance not available.")
                    }

                    context.peerConnectionConnectReporters.forEach { $0.stop() }
                    await coordinator
                        .clientEventReporter
                        .abortPendingStages(failure: .init(
                            code: .clientAborted,
                            leaveInitiator: initiator,
                            leaveReason: reason
                        ))

                    try Task.checkCancellation()

                    if let sfuAdapter = await coordinator.stateAdapter.sfuAdapter {
                        if case .connected = sfuAdapter.connectionState {
                            await sfuAdapter.sendLeaveRequest(
                                reason: reason ?? "",
                                for: coordinator.stateAdapter.sessionID
                            )
                        }
                        await sfuAdapter.disconnect()
                    }

                    try transition?(.cleanUp(context))
                } catch {
                    transitionErrorOrLog(error)
                }
            }
        }
    }
}

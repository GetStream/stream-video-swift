//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation

/// Leaves an incoming ring that is over: answered, rejected or cancelled
/// elsewhere, ended or missed.
///
/// Mutable state is main-actor confined (`@unchecked Sendable`).
final class HandledRingingRecoveryPolicy: RingingRecoveryPolicy, @unchecked Sendable {

    var actionPublisher: AnyPublisher<RingingRecoveryAction, Never> {
        actionSubject.eraseToAnyPublisher()
    }

    private weak var streamVideo: StreamVideo?
    private let rejectionReasonProvider: StreamRejectionReasonProvider
    private let actionSubject = PassthroughSubject<RingingRecoveryAction, Never>()
    private var ringingCallCancellable: AnyCancellable?
    private var callStateCancellable: AnyCancellable?

    init(_ streamVideo: StreamVideo) {
        self.streamVideo = streamVideo
        rejectionReasonProvider = .init(streamVideo)

        ringingCallCancellable = streamVideo
            .state
            .$ringingCall
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ringingCall in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.didUpdateRingingCall(ringingCall)
                }
            }
    }

    // MARK: - Private Helpers

    @MainActor
    private func didUpdateRingingCall(_ ringingCall: Call?) {
        callStateCancellable = nil

        guard let call = ringingCall else {
            return
        }

        callStateCancellable = Publishers
            .CombineLatest(call.state.$session, call.state.$endedAt)
            .sink { [weak self, weak call] _ in self?.didUpdateState(of: call) }
    }

    private func didUpdateState(of call: Call?) {
        // The action reads the state later, after `@Published` stored it.
        actionSubject.send { @MainActor [weak self, weak call] in
            guard let call else { return }
            self?.leaveIfOver(call)
        }
    }

    @MainActor
    private func leaveIfOver(_ call: Call) {
        guard
            let streamVideo,
            streamVideo.state.ringingCall === call,
            let creatorId = call.state.createdBy?.id,
            let reason = leaveReason(for: call, creatorId: creatorId)
        else {
            return
        }

        log.debug("Leaving ringing call cid:\(call.cId) reason:\(reason).")
        call.leave(initiator: .remoteEvent, reason: reason)
    }

    @MainActor
    private func leaveReason(for call: Call, creatorId: String) -> String? {
        switch call.stageID {
        case .idle where call.state.callingState == .ringing(.incoming):
            return rejectionReasonProvider.reason(
                session: call.state.session,
                endedAt: call.state.endedAt,
                creatorId: creatorId
            )
        // This device is answering, so only the caller can still end the ring.
        case .accepting, .accepted, .joining:
            // The caller joins here too, and cannot cancel their own ring.
            guard creatorId != streamVideo?.user.id else { return nil }
            return rejectionReasonProvider.creatorHungUpAndNoOneElseAccepted(
                call.state.session,
                creatorId: creatorId
            ) ? StreamRejectionReasonProvider.HandledCallReason.creatorRejected.rawValue : nil
        default:
            return nil
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

/// Follows an incoming call after its report was submitted to the system.
///
/// The flow connects the client when needed, loads the call and either ends
/// it, when it was handled elsewhere, or starts the ringing timer. It stops
/// quietly, without ending the call, once the registration was removed,
/// replaced or answered. Three guards check this: after the connect, after
/// the GET and in the `catch`.
///
/// `@unchecked Sendable` has limits. The compiler can't check them:
/// - `service` is a weak reference that no code reassigns after `init`.
/// - The registry and the bag lock their own state.
///
/// The flow has no other mutable state.
final class IncomingCallFlow: @unchecked Sendable {

    /// What the flow knows about one reported call.
    private struct Report {
        var cid: String
        var callUUID: UUID
        var registration: CallKitCallRegistry.Registration
        var streamVideo: StreamVideo
        var callerName: String
        var callerId: String
        var hasVideo: Bool
    }

    private weak var service: CallKitService?
    private let registry: CallKitCallRegistry
    private let disposableBag: DisposableBag

    init(
        service: CallKitService,
        registry: CallKitCallRegistry,
        disposableBag: DisposableBag
    ) {
        self.service = service
        self.registry = registry
        self.disposableBag = disposableBag
    }

    /// Starts following the incoming call.
    ///
    /// The task is created first thing, so call this as the last statement of
    /// the caller. The task keeps the service alive only while it runs.
    ///
    /// - Parameters:
    ///   - cid: The call CID received with the push.
    ///   - callUUID: The UUID CallKit knows the call by.
    ///   - registration: The registration created for the report.
    ///   - streamVideo: The client that was current when the call was reported.
    func start(
        pushCid cid: String,
        callUUID: UUID,
        registration: CallKitCallRegistry.Registration,
        streamVideo: StreamVideo,
        callerName: String,
        callerId: String,
        hasVideo: Bool
    ) {
        let report = Report(
            cid: cid,
            callUUID: callUUID,
            registration: registration,
            streamVideo: streamVideo,
            callerName: callerName,
            callerId: callerId,
            hasVideo: hasVideo
        )
        Task(disposableBag: disposableBag) { @MainActor [weak self, weak service] in
            guard let self, let service else {
                return
            }
            await follow(report, service: service)
        }
    }

    /// Runs the steps in order. A step that finds the registration removed,
    /// replaced or answered stops the flow quietly. The check runs after the
    /// connect, after the GET and in the `catch`, and nowhere else. The check
    /// after the GET matters because a delayed GET can include this device's
    /// own acceptance.
    @MainActor
    private func follow(_ report: Report, service: CallKitService) async {
        do {
            try await connectIfNeeded(report.streamVideo, service: service)

            guard isCurrent(report) else { return }

            presentRinging(report)
            let callState = try await loadCall(report, service: service)

            guard isCurrent(report) else { return }

            didLoad(callState, report: report, service: service)
        } catch {
            didFail(error, report: report, service: service)
        }
    }

    /// Whether the registration is still the one of the call and nobody
    /// answered it.
    private func isCurrent(_ report: Report) -> Bool {
        registry.registration(for: report.callUUID) === report.registration
            && !registry.isAnswered(report.registration)
    }

    /// Connects the client unless it is connected.
    @MainActor
    private func connectIfNeeded(
        _ streamVideo: StreamVideo,
        service: CallKitService
    ) async throws {
        guard streamVideo.state.connection != .connected else {
            return
        }
        let result = await Task(disposableBag: disposableBag) { [weak service] in
            try await service?.streamVideo?.connect()
        }.result

        switch result {
        case .success:
            break
        case let .failure(failure):
            throw failure
        }
    }

    /// Makes the call the ringing call of the client.
    private func presentRinging(_ report: Report) {
        let state = report.streamVideo.state
        if state.ringingCall?.cId != report.registration.call.cId {
            state.ringingCall = report.registration.call
        }
    }

    /// Applies the missing permission policy and loads the call.
    @MainActor
    private func loadCall(
        _ report: Report,
        service: CallKitService
    ) async throws -> GetCallResponse {
        try service
            .missingPermissionPolicy
            .policy
            .reportCall()

        return try await report.registration.call.get()
    }

    /// Ends the call when it was handled elsewhere. Otherwise it starts the
    /// ringing timer.
    ///
    /// No guard runs after the handled check.
    private func didLoad(
        _ callState: GetCallResponse,
        report: Report,
        service: CallKitService
    ) {
        if let leaveReason = service.checkIfCallWasHandled(callState: callState) {
            endHandledCall(report, leaveReason: leaveReason, service: service)
        } else {
            registry.setCreatedBy(
                callState.call.createdBy.toUser,
                for: report.registration
            )
            service.setUpRingingTimer(for: callState)
        }
    }

    private func endHandledCall(
        _ report: Report,
        leaveReason: String,
        service: CallKitService
    ) {
        log.debug(
            "Ending call with reason:\(leaveReason) { uuid:\(report.callUUID), cid:\(report.cid), callerId:\(report.callerId), callerName:\(report.callerName) }",
            subsystems: .callKit
        )
        service.callEnded(
            report.cid,
            ringingTimedOut: false,
            leaveReason: leaveReason
        )
    }

    /// Ends the call as failed, unless the registration was removed, replaced
    /// or answered.
    private func didFail(
        _ error: Error,
        report: Report,
        service: CallKitService
    ) {
        guard isCurrent(report) else { return }

        log.error(
            """
            Failed to report incoming call with 
            cid: \(report.cid)
            localizedCallerName: \(report.callerName)
            hasVideo: \(report.hasVideo)
            """,
            subsystems: .callKit,
            error: error
        )
        service.callEnded(
            report.cid,
            ringingTimedOut: false,
            leaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .reportCallFailed
                .rawValue
        )
    }
}

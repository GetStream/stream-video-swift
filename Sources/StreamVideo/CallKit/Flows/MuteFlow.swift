//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Combine
import Foundation
import StreamCore

/// Applies mute changes between the system call UI and the active call.
///
/// System mute requests pass a pipeline that drops duplicates, ignores
/// requests while the app is in the foreground and debounces the rest. Call
/// settings changes become system requests. One serial queue runs every
/// command.
///
/// The flow doesn't hold the service. The ``CallKitTransactionRequester``
/// requests transactions and keeps the service alive while a queued command
/// runs. The owner passes itself to ``didActivate(lifetime:)`` for the
/// observation task.
///
/// `@unchecked Sendable` has limits. The compiler can't check them:
/// - `isMuted` is read and written only inside operations of the serial queue.
/// - The flow reads ``CallKitCallRegistry/activeCallUUID``, which is
///   unsynchronized on purpose.
/// - ``observeMuteRequests()`` sets `muteActionCancellable` once. The owner
///   calls it before it uses the flow.
final class MuteFlow: @unchecked Sendable {

    private struct MuteRequest: Equatable {
        var callUUID: UUID
        var isMuted: Bool
    }

    @Injected(\.permissions) private var permissions
    @Injected(\.applicationStateAdapter) private var applicationStateAdapter

    private let registry: CallKitCallRegistry
    private let requester: CallKitTransactionRequester
    private let disposableBag: DisposableBag

    private let muteActionSubject = PassthroughSubject<MuteRequest, Never>()
    private var muteActionCancellable: AnyCancellable?
    private let muteProcessingQueue = OperationQueue(maxConcurrentOperationCount: 1)

    /// The last mute state a command applied. Read and written only inside
    /// operations of ``muteProcessingQueue``.
    private var isMuted: Bool?

    init(
        registry: CallKitCallRegistry,
        requester: CallKitTransactionRequester,
        disposableBag: DisposableBag
    ) {
        self.registry = registry
        self.requester = requester
        self.disposableBag = disposableBag
    }

    /// Starts the pipeline that settles the system's mute requests.
    ///
    /// The system sends rapid mute attempts while a call joins or the app
    /// changes state. The pipeline drops duplicates and settles them before
    /// applying. Call this once, before the flow is used.
    func observeMuteRequests() {
        muteActionCancellable = muteActionSubject
            .removeDuplicates()
            .filter { [weak self] _ in self?.applicationStateAdapter.state != .foreground }
            .debounce(for: 0.5, scheduler: DispatchQueue.global(qos: .userInteractive))
            .sink { [weak self] in self?.performMuteRequest($0) }
    }

    /// Performs the system's mute action.
    ///
    /// Without microphone permission only muting succeeds. Otherwise the
    /// request enters the pipeline and the action is fulfilled right away.
    func perform(_ action: CXSetMutedCallAction) {
        guard
            let stackEntry = registry.registration(for: action.callUUID)
        else {
            action.fail()
            return
        }

        guard permissions.hasMicrophonePermission else {
            if action.isMuted {
                action.fulfill()
            } else {
                action.fail()
            }
            return
        }

        muteActionSubject.send(
            .init(
                callUUID: stackEntry.callUUID,
                isMuted: action.isMuted
            )
        )
        action.fulfill()
    }

    /// Starts mirroring the call settings of the active call to the system
    /// once the system activated the audio session.
    ///
    /// Without an active registration the earlier observation is removed.
    ///
    /// - Parameter lifetime: The owner of the flow. The observation task keeps
    ///   it alive until the subscription is stored.
    func didActivate(lifetime: AnyObject & Sendable) {
        observeCallSettings(lifetime: lifetime)
    }

    private func observeCallSettings(lifetime: AnyObject & Sendable) {
        let key = "call-settings-observation"
        guard
            let callUUID = registry.activeCallUUID,
            let callEntry = registry.registration(for: callUUID)
        else {
            disposableBag.remove(key)
            return
        }

        Task { @MainActor [self, lifetime, disposableBag] in
            callEntry
                .call
                .state
                .$callSettings
                .map { $0.audioOn == false }
                .removeDuplicates()
                .log(.debug, subsystems: .callKit) { "Will perform SetMutedCallAction with muted:\($0). " }
                .sink { [weak self] in
                    self?.performCallSettingMuteRequest($0, callUUID: callUUID)
                }
                .store(in: disposableBag, key: key)
            withExtendedLifetime(lifetime) {}
        }
    }

    private func performCallSettingMuteRequest(
        _ muted: Bool,
        callUUID: UUID
    ) {
        muteProcessingQueue.addTaskOperation { [weak self] in
            guard let self else {
                return
            }
            await requester.whileServiceIsAlive {
                guard
                    callUUID == self.registry.activeCallUUID,
                    self.isMuted != muted
                else {
                    return
                }
                do {
                    try await self.requester.request(
                        CXSetMutedCallAction(call: callUUID, muted: muted)
                    )
                    self.isMuted = muted
                } catch {
                    log.warning("Unable to apply CallSettings.audioOn:\(!muted).", subsystems: .callKit)
                }
            }
        }
    }

    private func performMuteRequest(_ request: MuteRequest) {
        muteProcessingQueue.addTaskOperation { [weak self] in
            guard let self else {
                return
            }
            await requester.whileServiceIsAlive {
                await self.setMicrophone(for: request)
            }
        }
    }

    /// Applies the request to the microphone of the active call.
    private func setMicrophone(for request: MuteRequest) async {
        guard
            request.callUUID == registry.activeCallUUID,
            isMuted != request.isMuted,
            let registration = registry.registration(for: request.callUUID)
        else {
            return
        }

        do {
            registration.call.didPerform(.performSetMutedCall)
            if request.isMuted {
                try await registration.call.microphone.disable()
            } else {
                try await registration.call.microphone.enable()
            }
            isMuted = request.isMuted
        } catch {
            log.error(
                "Unable to set call uuid:\(request.callUUID) muted:\(request.isMuted) state.",
                error: error
            )
        }
    }
}

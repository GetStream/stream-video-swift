//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Combine
import Foundation

extension CallKitService.Namespace {

    /// Mirrors the mute state between the system call UI and the active call.
    final class MuteMiddleware: Middleware<CallKitService.Namespace>, @unchecked Sendable {

        private struct MuteRequest: Equatable {
            var callUUID: UUID
            var isMuted: Bool
        }

        @Injected(\.permissions) private var permissions
        @Injected(\.applicationStateAdapter) private var applicationStateAdapter

        private weak var service: CallKitService?
        private let muteActionSubject = PassthroughSubject<MuteRequest, Never>()
        private var muteActionCancellable: AnyCancellable?
        private let muteProcessingQueue = OperationQueue(maxConcurrentOperationCount: 1)
        private var isMuted: Bool?

        init(service: CallKitService) {
            self.service = service
            super.init()

            // The system sends rapid mute and unmute requests while the call
            // joins or the app moves to the foreground. Drop duplicates and
            // foreground requests, and debounce the rest, to avoid quick mic
            // and speaker toggles.
            muteActionCancellable = muteActionSubject
                .removeDuplicates()
                .filter { [weak self] _ in self?.applicationStateAdapter.state != .foreground }
                .debounce(for: 0.5, scheduler: DispatchQueue.global(qos: .userInteractive))
                .sink { [weak self] in self?.performMuteRequest($0) }
        }

        override func apply(
            state: State,
            action: Action,
            file: StaticString,
            function: StaticString,
            line: UInt
        ) {
            switch action {
            case let .performSetMutedCall(action):
                performSetMutedCall(action)
            case .didActivateAudioSession:
                observeCallSettings(service?.active)
            default:
                break
            }
        }

        // MARK: - Private Helpers

        private func performSetMutedCall(_ action: CXSetMutedCallAction) {
            guard
                let stackEntry = service?.callEntry(for: action.callUUID)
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

        private func observeCallSettings(
            _ callUUID: UUID?
        ) {
            guard let service else {
                return
            }
            let key = "call-settings-observation"
            let serviceDisposableBag = service.disposableBag
            guard
                let callUUID,
                let callEntry = service.callEntry(for: callUUID)
            else {
                serviceDisposableBag.remove(key)
                return
            }

            Task(disposableBag: serviceDisposableBag) { @MainActor in
                callEntry
                    .call
                    .state
                    .$callSettings
                    .map { $0.audioOn == false }
                    .removeDuplicates()
                    .log(.debug, subsystems: .callKit) { "Will perform SetMutedCallAction with muted:\($0). " }
                    .sink { [weak self] in self?.performCallSettingMuteRequest($0, callUUID: callUUID) }
                    .store(in: serviceDisposableBag, key: key)
            }
        }

        private func performCallSettingMuteRequest(
            _ muted: Bool,
            callUUID: UUID
        ) {
            muteProcessingQueue.addTaskOperation { [weak self] in
                guard
                    let self,
                    let service = self.service,
                    callUUID == service.active,
                    self.isMuted != muted
                else {
                    return
                }
                do {
                    try await service.requestTransaction(CXSetMutedCallAction(call: callUUID, muted: muted))
                    self.isMuted = muted
                } catch {
                    log.warning("Unable to apply CallSettings.audioOn:\(!muted).", subsystems: .callKit)
                }
            }
        }

        private func performMuteRequest(_ request: MuteRequest) {
            muteProcessingQueue.addTaskOperation { [weak self] in
                guard
                    let self,
                    let service = self.service,
                    request.callUUID == service.active,
                    self.isMuted != request.isMuted,
                    let stackEntry = service.callEntry(for: request.callUUID)
                else {
                    return
                }

                do {
                    if request.isMuted {
                        stackEntry.call.didPerform(.performSetMutedCall)
                        try await stackEntry.call.microphone.disable()
                    } else {
                        stackEntry.call.didPerform(.performSetMutedCall)
                        try await stackEntry.call.microphone.enable()
                    }
                    self.isMuted = request.isMuted
                } catch {
                    log.error(
                        "Unable to set call uuid:\(request.callUUID) muted:\(request.isMuted) state.",
                        error: error
                    )
                }
            }
        }
    }
}

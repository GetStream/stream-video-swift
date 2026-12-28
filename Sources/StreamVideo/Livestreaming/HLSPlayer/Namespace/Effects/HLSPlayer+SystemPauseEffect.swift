//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

extension HLSPlayer.Namespace {

    /// iOS can pause a player without a user action, for example when the app
    /// goes to the background. Nothing resumes it afterwards, so the effect
    /// resumes it when the app becomes active, or an audio interruption ends
    /// with `.shouldResume`. It never resumes a player that the user paused.
    final class SystemPauseEffect: StoreEffect<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend
        private let applicationStateAdapter: AppStateProviding
        private let disposableBag = DisposableBag()

        init(
            backend: HLSPlayerBackend,
            applicationStateAdapter: AppStateProviding
        ) {
            self.backend = backend
            self.applicationStateAdapter = applicationStateAdapter
            super.init()
        }

        override func set(
            statePublisher: AnyPublisher<HLSPlayer.Namespace.State, Never>?
        ) {
            disposableBag.removeAll()
            guard statePublisher != nil else { return }
            observeSystemPauses()
        }

        // MARK: - Private Helpers

        private func observeSystemPauses() {
            let appBecameActive = applicationStateAdapter
                .statePublisher
                .removeDuplicates()
                // Skip the value already in state.
                .dropFirst()
                .filter { $0 == .foreground }
                .map { _ in () }
            let interruptionEnded = NotificationCenter.default
                .publisher(for: AVAudioSession.interruptionNotification)
                .filter { [weak self] in self?.isResumingInterruption($0) == true }
                .map { _ in () }
            appBecameActive
                .merge(with: interruptionEnded)
                .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in
                    self?.didRequestResume()
                }
                .store(in: disposableBag)
        }

        private func isResumingInterruption(_ notification: Notification) -> Bool {
            let userInfo = notification.userInfo
            let type = (userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            let options = (userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init)
            return type == .ended && options?.contains(.shouldResume) == true
        }

        @MainActor
        private func didRequestResume() {
            // The store decides whether the user paused the player, so a
            // pause that arrives in between is not undone. A player that
            // plays was not paused by the system, but time passed.
            dispatcher?.dispatch(backend.rate == 0 ? .resume : .seekToLiveEdgeIfBehind)
        }
    }
}

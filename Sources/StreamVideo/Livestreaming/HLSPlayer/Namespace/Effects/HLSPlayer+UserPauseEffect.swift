//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation

extension HLSPlayer.Namespace {

    /// Something other than the SDK can pause or play the player, for
    /// example the app or the Picture-in-Picture window. The effect treats
    /// it as the user's, so a later system resume does not undo it. The
    /// system's own pauses, such as an audio interruption, carry another
    /// reason.
    ///
    /// `play()` and `pause()` dispatch the state themselves, which covers
    /// iOS 14 and earlier. This covers the calls that bypass them.
    final class UserPauseEffect: StoreEffect<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend
        private let disposableBag = DisposableBag()

        init(backend: HLSPlayerBackend) {
            self.backend = backend
            super.init()
        }

        override func set(
            statePublisher: AnyPublisher<HLSPlayer.Namespace.State, Never>?
        ) {
            disposableBag.removeAll()
            guard statePublisher != nil else { return }
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                // The effect can detach before this task runs.
                guard !Task.isCancelled else { return }
                self?.observeUserPauses()
            }
        }

        // MARK: - Private Helpers

        @MainActor
        private func observeUserPauses() {
            backend
                .userPausePublisher
                // The notification does not name a thread.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.didChange(isPausedByUser: $0) }
                .store(in: disposableBag)
        }

        private func didChange(isPausedByUser: Bool) {
            dispatcher?.dispatch(.setPausedByUser(isPausedByUser))
        }
    }
}

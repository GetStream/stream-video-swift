//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

extension HLSPlayer.Namespace {

    /// Tells the state what the player does: its time control, and the end of
    /// the stream. The state keeps its value while the player has no item to
    /// play.
    final class StateEffect: StoreEffect<HLSPlayer.Namespace>, @unchecked Sendable {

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
            observePlaybackEnd()
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                // The effect can detach before this task runs.
                guard !Task.isCancelled else { return }
                self?.observeTimeControlStatus()
            }
        }

        // MARK: - Private Helpers

        @MainActor
        private func observeTimeControlStatus() {
            backend
                .timeControlStatusPublisher
                // The status changes on any thread.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.didChange(timeControlStatus: $0) }
                .store(in: disposableBag)
        }

        /// The stream played to its end. The player pauses there, and the
        /// state stays ended until the player plays again.
        private func observePlaybackEnd() {
            NotificationCenter.default
                .publisher(for: .AVPlayerItemDidPlayToEndTime)
                // The notification does not name a thread.
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.didPlayToEnd($0) }
                .store(in: disposableBag)
        }

        private func didChange(timeControlStatus status: AVPlayer.TimeControlStatus) {
            let timeControl = TimeControl(
                status: status,
                reason: backend.reasonForWaitingToPlay,
                hasItem: backend.currentItem != nil
            )
            dispatcher?.dispatch(.didChangeTimeControl(timeControl))
        }

        private func didPlayToEnd(_ notification: Notification) {
            guard (notification.object as? AVPlayerItem) === backend.currentItem else {
                return
            }
            dispatcher?.dispatch(.didEnd)
        }
    }
}

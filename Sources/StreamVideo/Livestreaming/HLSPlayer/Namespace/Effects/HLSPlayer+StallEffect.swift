//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

extension HLSPlayer.Namespace {

    /// A stalled stream resumes where it stalled, and the live edge moved on.
    /// The effect seeks to the live edge when playback recovers. The first
    /// play is not a recovery.
    final class StallEffect: StoreEffect<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend
        private let disposableBag = DisposableBag()

        /// Whether the player stalled and has not recovered.
        private var didStall = false
        private var lastTimeControlStatus: AVPlayer.TimeControlStatus?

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

        private func didChange(timeControlStatus status: AVPlayer.TimeControlStatus) {
            defer { lastTimeControlStatus = status }
            switch status {
            case .waitingToPlayAtSpecifiedRate:
                if lastTimeControlStatus == .playing { didStall = true }
            case .playing:
                guard didStall else { return }
                didStall = false
                dispatcher?.dispatch(.seekToLiveEdgeIfBehind)
            default:
                didStall = false
            }
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamVideo
import StreamWebRTC

/// Manages video track state for Picture-in-Picture functionality.
///
/// Ensures proper track enabling/disabling when Picture-in-Picture is active
/// and maintains track state consistency.
final class PictureInPictureTrackStateAdapter: @unchecked Sendable {

    @Injected(\.screenProperties) private var screenProperties

    private enum DisposableKey: String { case timePublisher }

    private let store: PictureInPictureStore
    private let disposableBag = DisposableBag()
    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)
    /// The remote track that this adapter enables while Picture-in-Picture is
    /// active. The local track belongs to the call publisher.
    private let managedTrack = CurrentValueSubject<RTCVideoTrack?, Never>(nil)

    private var activeTracksBeforePiP: [RTCVideoTrack] = []

    /// Creates a new track state adapter.
    ///
    /// - Parameter store: The store managing Picture-in-Picture state
    init(store: PictureInPictureStore) {
        self.store = store

        store
            .publisher(for: \.isActive)
            .removeDuplicates()
            .receive(on: processingQueue)
            .sinkTask(storeIn: disposableBag) { [weak self] in await self?.didUpdate($0) }
            .store(in: disposableBag)

        store
            .publisher(for: \.content)
            .removeDuplicates()
            .sink { [weak self] content in
                MainActor.assumeIsolated { self?.didUpdate(content) }
            }
            .store(in: disposableBag)
    }

    // MARK: - Private helpers

    /// Updates track state based on Picture-in-Picture activation.
    ///
    /// - Parameter isActive: Whether Picture-in-Picture is active
    private func didUpdate(_ isActive: Bool) async {
        disposableBag.remove(DisposableKey.timePublisher.rawValue)

        guard isActive else {
            activeTracksBeforePiP.forEach { $0.isEnabled = true }
            activeTracksBeforePiP = []
            log.debug("Track activeState observation is now inactive.", subsystems: .pictureInPicture)
            return
        }

        await Task { @MainActor in
            if let callState = store.state.call?.state {
                self.activeTracksBeforePiP = callState
                    .participants
                    .filter { $0.sessionId != callState.sessionId && $0.track?.isEnabled == true }
                    .compactMap(\.track)
            }
        }.value

        DefaultTimer
            .publish(every: screenProperties.refreshRate)
            .receive(on: DispatchQueue.global(qos: .userInteractive))
            .sink { [weak self] _ in self?.checkTracksState() }
            .store(in: disposableBag, key: DisposableKey.timePublisher.rawValue)

        log.debug("Track activeState observation is now active.", subsystems: .pictureInPicture)
    }

    /// Updates track state when Picture-in-Picture content changes.
    @MainActor
    private func didUpdate(_ content: PictureInPictureContent) {
        let previous = managedTrack.value
        let next = remoteTrack(for: content)
        managedTrack.send(next)

        guard
            store.state.isActive,
            previous?.trackId != next?.trackId
        else {
            return
        }

        next?.isEnabled = true
        if let previous {
            previous.isEnabled = false
            log.debug(
                "Track activeState observation has disabled the track:\(previous.trackId).",
                subsystems: .pictureInPicture
            )
        }
    }

    /// Returns the track of a remote participant, or `nil` for the local one.
    @MainActor
    private func remoteTrack(for content: PictureInPictureContent) -> RTCVideoTrack? {
        switch content {
        case let .participant(call, participant, track):
            guard participant.sessionId != call?.state.sessionId else { return nil }
            return track
        case let .screenSharing(_, _, track):
            return track
        default:
            return nil
        }
    }

    /// Ensures the active track remains enabled while Picture-in-Picture is active.
    private func checkTracksState() {
        guard
            store.state.isActive,
            let track = managedTrack.value,
            !track.isEnabled
        else {
            return
        }

        track.isEnabled = true
        log.debug(
            "Track activeState observation has enabled the track:\(track.trackId).",
            subsystems: .pictureInPicture
        )
    }
}

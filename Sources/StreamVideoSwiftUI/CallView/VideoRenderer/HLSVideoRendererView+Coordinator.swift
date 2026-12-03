//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
import StreamVideo
import SwiftUI
import UIKit

/// Extension for `HLSVideoRendererView` to define the `Coordinator` class.
extension HLSVideoRendererView {

    /// A class to coordinate the `HLSVideoRendererView` and show the player
    /// of the call.
    @MainActor
    public final class Coordinator {

        @Injected(\.pictureInPictureAdapter) private var pictureInPictureAdapter

        private var call: Call
        private weak var view: HLSPlayerView?
        private var playbackTypeObserver: AnyCancellable?
        private let disposableBag = DisposableBag()
        /// The latest request for the player. A result that comes after
        /// another change is dropped.
        private var playerRequest: Task<Void, Never>?
        /// The view registered with Picture in Picture. The view can be gone
        /// before the teardown runs, so the coordinator keeps it.
        private var registeredView: HLSPlayerView?

        init(call: Call) {
            self.call = call
        }

        func attach(to view: HLSPlayerView) {
            self.view = view
            observePlaybackType()
        }

        /// Follows `call` when the view is given another one.
        func update(call newCall: Call) {
            guard newCall !== call else { return }
            unregisterPlayerView()
            call = newCall
            clear()
            observePlaybackType()
        }

        func dismantle() {
            playbackTypeObserver = nil
            unregisterPlayerView()
            clear()
        }

        /// Follows the playback type of the same call. It is `.webRTC` until
        /// the join response grants HLS, and it returns to `.webRTC` when the
        /// call ends. The view can stay on screen through both changes, for
        /// example while it shows the view before the join completes.
        ///
        /// It follows the backstage flag too. The SDK stops the player when
        /// the call goes backstage, and the view asks again when the host
        /// returns, even with the same playlist URL. A new HLS broadcast has
        /// a new URL, which the playback type follows.
        private func observePlaybackType() {
            let state = call.state
            playbackTypeObserver = Publishers
                .CombineLatest(state.$playbackType, state.$backstage)
                .removeDuplicates { $0 == $1 }
                .sink { [weak self] playbackType, isBackstage in
                    self?.show(playbackType, isLive: !isBackstage)
                }
        }

        private func show(_ playbackType: PlaybackType, isLive: Bool) {
            playerRequest?.cancel()
            playerRequest = nil
            // A new playlist URL keeps the old player on the view until the
            // new one arrives, so an active Picture-in-Picture layer never
            // goes empty. Leaving HLS, or the live, clears it at once.
            guard case .hls = playbackType, isLive else {
                view?.player = nil
                unregisterPlayerView()
                return
            }
            // A call change during the request must not move the layer.
            let call = call
            playerRequest = Task(disposableBag: disposableBag) { @MainActor [weak self] in
                let player = await call.hlsPlayer()
                guard !Task.isCancelled else { return }
                self?.view?.player = player
                if player != nil {
                    self?.registerPlayerView(callId: call.cId)
                } else {
                    self?.unregisterPlayerView()
                }
            }
        }

        /// Lets Picture in Picture show the view for the call of this view.
        private func registerPlayerView(callId: String) {
            guard let view else { return }
            registeredView = view
            pictureInPictureAdapter.setPlayerView(view, callId: callId)
        }

        /// Clears the view, unless Picture in Picture shows another one now.
        private func unregisterPlayerView() {
            guard let view = registeredView else { return }
            registeredView = nil
            pictureInPictureAdapter.removePlayerView(view)
        }

        private func clear() {
            playerRequest?.cancel()
            playerRequest = nil
            view?.player = nil
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

extension HLSPlayer {

    /// The backend of a player that plays through its own `AVPlayer`.
    ///
    /// The player overrides `play()` and `pause()` to dispatch actions, so
    /// the backend calls the superclass implementations through the closures
    /// that the player gives it.
    final class NativeBackend: HLSPlayerBackend {

        private weak var player: AVPlayer?
        private var playNatively: () -> Void = {}
        private var pauseNatively: () -> Void = {}

        var currentItem: AVPlayerItem? { player?.currentItem }

        @MainActor
        var rate: Float { player?.rate ?? 0 }

        var timeControlStatus: AVPlayer.TimeControlStatus {
            player?.timeControlStatus ?? .paused
        }

        var reasonForWaitingToPlay: AVPlayer.WaitingReason? {
            player?.reasonForWaitingToPlay
        }

        @MainActor
        var itemStatusPublisher: AnyPublisher<AVPlayerItem.Status?, Never> {
            player?
                .publisher(for: \.currentItem?.status)
                .eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        }

        @MainActor
        var timeControlStatusPublisher: AnyPublisher<AVPlayer.TimeControlStatus, Never> {
            player?
                .publisher(for: \.timeControlStatus)
                .eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        }

        /// iOS 15 and earlier do not mirror the pause of Picture in Picture.
        @MainActor
        var userPausePublisher: AnyPublisher<Bool, Never> {
            guard #available(iOS 16.0, *), let player else {
                return Empty().eraseToAnyPublisher()
            }
            let reasonKey = AVPlayer.rateDidChangeReasonKey
            let setRateCalled = AVPlayer.RateDidChangeReason.setRateCalled.rawValue
            return NotificationCenter.default
                .publisher(for: AVPlayer.rateDidChangeNotification, object: player)
                // Read the rate now. A system pause that lands before the main
                // thread runs the sink must not count as the user's. `rate` is
                // main-actor isolated in the SDK, and the notification comes
                // from any thread, so read it through KVC.
                .compactMap { @Sendable [weak player] notification -> Bool? in
                    guard
                        let player,
                        (notification.userInfo?[reasonKey] as? String) == setRateCalled
                    else { return nil }
                    return (player.value(forKey: "rate") as? Float) == 0
                }
                .eraseToAnyPublisher()
        }

        /// Connects the backend to the player. The player calls it once,
        /// after its superclass initializer.
        func attach(
            to player: AVPlayer,
            play: @escaping () -> Void,
            pause: @escaping () -> Void
        ) {
            self.player = player
            playNatively = play
            pauseNatively = pause
        }

        func currentTime() -> CMTime { player?.currentTime() ?? .zero }

        func play() { playNatively() }

        func pause() { pauseNatively() }

        func seek(to time: CMTime, completion: @escaping @Sendable () -> Void) {
            guard let player else { return completion() }
            player.seek(to: time) { _ in completion() }
        }

        func replaceCurrentItem(with item: AVPlayerItem?) {
            player?.replaceCurrentItem(with: item)
        }
    }
}

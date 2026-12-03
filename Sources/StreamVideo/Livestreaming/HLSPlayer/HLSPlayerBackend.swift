//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// The part of `AVPlayer` that the logic of ``HLSPlayer`` reads and drives.
///
/// The player passes its own `AVPlayer` through ``HLSPlayer/NativeBackend``.
/// Tests pass a double, so they control the status of the item and the time
/// of the player.
protocol HLSPlayerBackend: AnyObject {

    /// The item that the player plays.
    var currentItem: AVPlayerItem? { get }

    /// The playback rate. It is `0` while the player is paused.
    @MainActor
    var rate: Float { get }

    /// Emits the status of the current item, and `nil` without an item.
    @MainActor
    var itemStatusPublisher: AnyPublisher<AVPlayerItem.Status?, Never> { get }

    /// Emits the time control status of the player.
    @MainActor
    var timeControlStatusPublisher: AnyPublisher<AVPlayer.TimeControlStatus, Never> { get }

    /// Emits `true` when the app pauses the player, and `false` when it
    /// plays the player, through the rate.
    @MainActor
    var userPausePublisher: AnyPublisher<Bool, Never> { get }

    /// The current playback time.
    func currentTime() -> CMTime

    /// Plays the stream.
    func play()

    /// Pauses the stream.
    func pause()

    /// Moves the playback to `time`.
    func seek(to time: CMTime)

    /// Replaces the item of the player.
    func replaceCurrentItem(with item: AVPlayerItem?)
}

extension HLSPlayerBackend {

    /// The URL of the current item.
    @MainActor
    var currentItemURL: URL? {
        (currentItem?.asset as? AVURLAsset)?.url
    }

    /// Seeks to the live edge. Does nothing when the item has no usable
    /// seekable range.
    func seekToLiveEdge() {
        guard let item = currentItem, let target = liveEdgeTarget(of: item) else {
            return
        }
        seek(to: target)
    }

    /// Seeks to the live edge when the current time is behind the live edge
    /// target by more than the recommended offset. Then the stream is more
    /// than twice the offset behind its edge, so the normal offset and small
    /// drift never count.
    ///
    /// The seek lands on the target, so the next check finds the player
    /// there and does not seek again.
    func seekToLiveEdgeIfBehind() {
        guard
            let item = currentItem,
            let target = liveEdgeTarget(of: item)
        else { return }
        // The recommended offset is the tolerance, or 6 s without one. A
        // tuned value needs the target duration of the playlist.
        let offset = item.recommendedTimeOffsetFromLive
        let tolerance = offset.isNumeric ? offset.seconds : 6
        guard target.seconds - currentTime().seconds > tolerance else { return }
        seek(to: target)
    }

    /// Where a resumed live stream starts: the recommended distance from the
    /// live edge, kept inside the seekable range.
    /// - Returns: `nil` when the item has no usable range.
    private func liveEdgeTarget(of item: AVPlayerItem) -> CMTime? {
        guard
            let range = item.seekableTimeRanges.last?.timeRangeValue,
            range.isValid,
            !range.isEmpty
        else { return nil }
        let offset = item.recommendedTimeOffsetFromLive
        guard offset.isNumeric else { return range.end }
        return CMTimeMaximum(CMTimeSubtract(range.end, offset), range.start)
    }
}

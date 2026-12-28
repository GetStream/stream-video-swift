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

    /// Whether the player plays, waits, or is paused.
    var timeControlStatus: AVPlayer.TimeControlStatus { get }

    /// Why the player waits to play.
    var reasonForWaitingToPlay: AVPlayer.WaitingReason? { get }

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
    /// - Parameter completion: Called when the seek ends, or when another
    ///   seek replaces it.
    func seek(to time: CMTime, completion: @escaping @Sendable () -> Void)

    /// Replaces the item of the player.
    func replaceCurrentItem(with item: AVPlayerItem?)
}

extension HLSPlayerBackend {

    /// The URL of the current item.
    @MainActor
    var currentItemURL: URL? {
        (currentItem?.asset as? AVURLAsset)?.url
    }

    /// The time that a seek to the live edge moves to: the live edge, or
    /// the recommended distance from it.
    /// - Returns: `nil` when the item has no usable seekable range.
    func liveEdgeTarget() -> CMTime? {
        currentItem.flatMap { liveEdgeTarget(of: $0) }
    }

    /// The time that a seek to the live edge moves to, when the current time
    /// is behind it by more than the recommended offset. Then the stream is
    /// more than twice the offset behind its edge, so the normal offset and
    /// small drift never count.
    ///
    /// The seek lands on the target, so the next check finds the player
    /// there and does not seek again.
    /// - Returns: `nil` when the player is near the live edge, or when the
    ///   item has no usable seekable range.
    func liveEdgeTargetIfBehind() -> CMTime? {
        guard
            let item = currentItem,
            let target = liveEdgeTarget(of: item)
        else { return nil }
        // The recommended offset is the tolerance, or 6 s without one. A
        // tuned value needs the target duration of the playlist.
        let offset = item.recommendedTimeOffsetFromLive
        let tolerance = offset.isNumeric ? offset.seconds : 6
        return target.seconds - currentTime().seconds > tolerance ? target : nil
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

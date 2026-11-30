//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// The `AVPlayer` of an HLS call. ``Call/hlsPlayer()`` returns it.
///
/// It behaves like `AVPlayer`, and it keeps a live stream at the live edge. A
/// paused live stream falls behind, and its window can slide past the paused
/// position. A stalled stream falls behind too. Call `play()` on the main
/// thread, like on `AVPlayer`.
///
/// While ``resumeFromLive`` is `true` and you did not pause the player, the
/// player seeks to the live edge when it is behind: when `play()` starts a
/// stopped player, when playback recovers from a stall, and when the app
/// returns to the foreground. A small drift does not cause a seek.
///
/// The SDK resumes the player after the system paused it, for example when
/// the app returns to the foreground. It never resumes a player that you
/// paused with `pause()`.
///
/// Only ``Call/hlsPlayer()`` returns a player that the SDK manages: it mutes
/// with the audio output of the call, resumes after a system pause, and stops
/// when the call leaves HLS. A player that you create with an inherited
/// initializer is not managed. The live-edge seek belongs to `play()` and
/// ``playFromLiveEdge()``, and to the cases above. Setting `rate` or calling
/// `playImmediately(atRate:)` does not seek.
///
/// - Important: This API is in beta, like ``PlaybackType``.
// Xcode 27 infers it from AVPlayer. An older SDK may not, and the call
// controller hands the player across actors.
// Not `final` and not `open`: the test doubles subclass it in the module.
public class HLSPlayer: AVPlayer, @unchecked Sendable {

    /// Whether the player stays at the live edge.
    ///
    /// When `true`, `play()` on a stopped player first seeks to the
    /// recommended offset from the live edge, inside the seekable range. The
    /// player also seeks there after a stall, and when the app returns to the
    /// foreground, if it is behind by more than that offset. A paused player
    /// never seeks on its own. When `false`, the player continues where the
    /// stream stopped, like `AVPlayer`. The default is `true`.
    public var resumeFromLive: Bool = true

    @Injected(\.applicationStateAdapter) private var applicationStateAdapter

    /// Whether the user paused the player. It changes on the main thread.
    private var isPausedByUser = false
    private var observers: [AnyCancellable] = []

    /// How long a stream can stay in the unknown state before the player
    /// loads it again.
    var loadTimeout: TimeInterval = 6

    /// The first wait before a failed stream is loaded again. Each failure
    /// doubles it, up to ``maxReloadDelay``.
    var initialReloadDelay: TimeInterval = 1 {
        didSet { reloadDelay = initialReloadDelay }
    }

    var maxReloadDelay: TimeInterval = 8

    /// Creates the item for a stream that loads again.
    var makeItem: (URL) -> AVPlayerItem = { AVPlayerItem(url: $0) }

    /// How many times the player loads the same stream again before it gives
    /// up. The count restarts when the stream is ready to play.
    private let maxReloads = 10

    /// Called once when the player gives up loading the stream.
    var onGiveUp: (() -> Void)?
    private var reloadCount = 0
    /// Whether the player stalled and has not recovered. See
    /// ``observeStalls()``.
    private var didStall = false
    private var lastTimeControlStatus: AVPlayer.TimeControlStatus?

    /// Loads a failed stream again. See ``observeFailures()``.
    private var reload: Task<Void, Never>?
    private var reloadDelay: TimeInterval = 1

    /// Plays the stream. Restarts near the live edge when ``resumeFromLive``
    /// is `true`, unless the player is already playing. A seek during
    /// playback would stall it.
    override public func play() {
        isPausedByUser = false
        if resumeFromLive, rate == 0 { seekToLiveEdge() }
        super.play()
    }

    /// Pauses the stream. The SDK keeps it paused when the system would
    /// resume it.
    override public func pause() {
        isPausedByUser = true
        super.pause()
    }

    /// Restarts near the live edge and plays, whatever ``resumeFromLive``
    /// says.
    public func playFromLiveEdge() {
        isPausedByUser = false
        seekToLiveEdge()
        super.play()
    }

    // MARK: - Internal

    /// Follows the pause state, the system, and the audio output.
    /// - Parameter audioOutputOn: Mutes the player while it is `false`. The
    ///   current value applies at once.
    func startObserving(audioOutputOn: AnyPublisher<Bool, Never>) {
        observers = [
            observeUserPauses(),
            observeSystemPauses(),
            observeFailures(),
            observeStalls(),
            audioOutputOn
                .removeDuplicates()
                .sink { [weak self] in self?.isMuted = !$0 }
        ]
    }

    /// Stops the observers and the stream. The player is not used again.
    func invalidate() {
        observers = []
        reload?.cancel()
        reload = nil
        onGiveUp = nil
        pause()
        replaceCurrentItem(with: nil)
    }

    // MARK: - Private Helpers

    /// A new broadcast is announced before its playlist has segments. The
    /// first load then fails, or hangs without an error. `AVPlayer` retries
    /// neither, so load the same URL again until it plays.
    private func observeFailures() -> AnyCancellable {
        publisher(for: \.currentItem?.status)
            // The status changes on any thread.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .failed:
                    scheduleReload(after: reloadDelay)
                    reloadDelay = min(reloadDelay * 2, maxReloadDelay)
                case .readyToPlay:
                    reload?.cancel()
                    reload = nil
                    reloadDelay = initialReloadDelay
                    reloadCount = 0
                case .unknown where currentItem != nil:
                    // ponytail: a fixed load timeout; a slow network can hit
                    // it too, and then loads the same URL again.
                    scheduleReload(after: loadTimeout)
                default:
                    break
                }
            }
    }

    /// Replaces the item with a new one for the same URL after `delay`. It
    /// does nothing when the item changed meanwhile, or the player stopped.
    private func scheduleReload(after delay: TimeInterval) {
        guard let url = (currentItem?.asset as? AVURLAsset)?.url else { return }
        reload?.cancel()
        guard reloadCount < maxReloads else {
            if reloadCount == maxReloads {
                reloadCount += 1
                log.warning("HLS stream did not load after \(maxReloads) attempts. Giving up.")
                onGiveUp?()
            }
            return
        }
        // ponytail: ten attempts per ready state, about a minute with the
        // backoff. A longer outage needs a new player, which the SDK creates
        // when the host comes back with a new playlist.
        reload = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard
                let self,
                !Task.isCancelled,
                (currentItem?.asset as? AVURLAsset)?.url == url
            else { return }
            reload = nil
            reloadCount += 1
            log.debug("HLS stream did not load after \(delay)s. Loading it again.")
            replaceCurrentItem(with: makeItem(url))
            // The user's pause stays: a reload does not play the stream.
            if !isPausedByUser { play() }
        }
    }

    /// A stalled stream resumes where it stalled, and the live edge moved on.
    /// Seek to the live edge when playback recovers. The first play is not a
    /// recovery.
    private func observeStalls() -> AnyCancellable {
        publisher(for: \.timeControlStatus)
            // The status changes on any thread.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                defer { lastTimeControlStatus = status }
                switch status {
                case .waitingToPlayAtSpecifiedRate:
                    if lastTimeControlStatus == .playing { didStall = true }
                case .playing:
                    guard didStall else { return }
                    didStall = false
                    seekToLiveEdgeIfBehind()
                default:
                    didStall = false
                }
            }
    }

    /// Something other than the SDK can pause or play the player, for
    /// example the app or the Picture-in-Picture window. Treat it as the
    /// user's, so a later system resume does not undo it. The system's own
    /// pauses, such as an audio interruption, carry another reason. The
    /// resume of the SDK is a `play()` call too, and it only plays a player
    /// that the user did not pause, so it keeps the state.
    ///
    /// `pause()` and `play()` record the state themselves, which covers
    /// iOS 14 and earlier. This covers the calls that bypass them.
    private func observeUserPauses() -> AnyCancellable {
        guard #available(iOS 15.0, *) else { return AnyCancellable {} }
        return NotificationCenter.default
            .publisher(for: AVPlayer.rateDidChangeNotification, object: self)
            // Read the rate now. A system pause that lands before the main
            // thread runs the sink must not count as the user's. `rate` is
            // main-actor isolated in the SDK, and the notification comes from
            // any thread, so read it through KVC.
            .compactMap { @Sendable [weak self] notification -> Bool? in
                guard
                    let self,
                    (notification.userInfo?[AVPlayer.rateDidChangeReasonKey] as? String)
                    == AVPlayer.RateDidChangeReason.setRateCalled.rawValue
                else { return nil }
                return (value(forKey: "rate") as? Float) == 0
            }
            // The notification does not name a thread.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.isPausedByUser = $0 }
    }

    /// iOS can pause a player without a user action, for example when the app
    /// goes to the background. Nothing resumes it afterwards, so resume it
    /// when the app becomes active, or an audio interruption ends with
    /// `.shouldResume`.
    private func observeSystemPauses() -> AnyCancellable {
        let appBecameActive = applicationStateAdapter
            .statePublisher
            .removeDuplicates()
            // Skip the value already in state.
            .dropFirst()
            .filter { $0 == .foreground }
            .map { _ in () }
        let interruptionEnded = NotificationCenter.default
            .publisher(for: AVAudioSession.interruptionNotification)
            .filter {
                let userInfo = $0.userInfo
                let type = (userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init)
                let options = (userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map(AVAudioSession.InterruptionOptions.init)
                return type == .ended && options?.contains(.shouldResume) == true
            }
            .map { _ in () }
        return appBecameActive
            .merge(with: interruptionEnded)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                // Read on the main thread, right before it acts, so a pause
                // that arrives in between is not undone.
                guard let self, !isPausedByUser else { return }
                if rate == 0 {
                    play()
                } else {
                    // The system did not pause it, but time passed.
                    seekToLiveEdgeIfBehind()
                }
            }
    }

    /// Seeks to the live edge when the player is behind it. Does nothing for
    /// a paused player, or when ``resumeFromLive`` is `false`.
    ///
    /// The seek lands on the target, so the next check finds the player
    /// there and does not seek again.
    private func seekToLiveEdgeIfBehind() {
        guard resumeFromLive, !isPausedByUser, isBehindLiveEdge else { return }
        seekToLiveEdge()
    }

    /// Whether the current time is behind the live edge target by more than
    /// the recommended offset. Then the stream is more than twice the offset
    /// behind its edge, so the normal offset and small drift never count.
    private var isBehindLiveEdge: Bool {
        guard
            let item = currentItem,
            let range = item.seekableTimeRanges.last?.timeRangeValue,
            let target = liveEdgeTarget(
                in: range,
                recommendedOffset: item.recommendedTimeOffsetFromLive
            ) else { return false }
        // ponytail: the recommended offset is the tolerance, or 6 s without
        // one. A tuned value needs the target duration of the playlist.
        let offset = item.recommendedTimeOffsetFromLive
        let tolerance = offset.isNumeric ? offset.seconds : 6
        return target.seconds - currentTime().seconds > tolerance
    }

    /// Seeks to the live edge. Does nothing when the item has no usable
    /// seekable range.
    private func seekToLiveEdge() {
        guard
            let item = currentItem,
            let range = item.seekableTimeRanges.last?.timeRangeValue,
            let target = liveEdgeTarget(
                in: range,
                recommendedOffset: item.recommendedTimeOffsetFromLive
            ) else { return }
        seek(to: target)
    }

    /// Where a resumed live stream starts: the recommended distance from the
    /// live edge, kept inside the seekable range.
    /// - Returns: `nil` when the range is not usable.
    private func liveEdgeTarget(
        in range: CMTimeRange,
        recommendedOffset: CMTime
    ) -> CMTime? {
        guard range.isValid, !range.isEmpty else { return nil }
        guard recommendedOffset.isNumeric else { return range.end }
        let target = CMTimeSubtract(range.end, recommendedOffset)
        return CMTimeMaximum(target, range.start)
    }
}

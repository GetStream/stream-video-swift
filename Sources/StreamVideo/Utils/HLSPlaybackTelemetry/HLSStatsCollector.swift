//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// Watches one `AVPlayer` and keeps the latest playback snapshot.
///
/// Player observers add their change to a serial queue. The queue applies the
/// changes one at a time, so a stall and the following play cannot be
/// recorded out of order. The collector is not isolated to the main actor.
/// ``snapshot(deliver:)`` and ``stop()`` hop to the main actor to read the
/// player, because that is where `AVPlayer` exposes the item, the access log,
/// and the presentation size. They hold the queue while they read, so the
/// stall counters cannot change in between.
///
/// `bitrate_kbps` of the stats is the measured average bitrate of the video
/// that played, weighted by the watched time of each access log event. The
/// access log belongs to an item, and a reload replaces the item, so the
/// totals of an item move to running totals when the item is replaced. The
/// watch time is the wall-clock time that the player spent playing.
///
/// A stall opens when playback that was running waits to play again, for
/// any reason except that there is no item to play. The initial load and a
/// pause are not stalls.
///
/// Mutable playback state is only touched on `playbackQueue`. That queue is
/// what makes the collector safe to pass into a sendable closure.
final class HLSStatsCollector: @unchecked Sendable {
    /// Tests suspend and drain it to control when changes apply.
    let playbackQueue = OperationQueue(maxConcurrentOperationCount: 1)

    private let player: AVPlayer
    private let currentDate: @Sendable () -> Date
    private var observations: [NSKeyValueObservation] = []
    private var failureCancellable: AnyCancellable?
    private var errorLogCancellable: AnyCancellable?
    private var didStop = false
    private var sawFirstPlay = false
    private var lastStatus: AVPlayer.TimeControlStatus?
    private var stallBegan: Date?
    private var stallCount = 0
    private var stallDurationMs: Int = 0
    private var maxStallMs: Int = 0
    private var watchedMs: Int = 0
    private var playingSince: Date?
    private var runningDropped = 0
    private var runningMeasuredTime = 0.0
    private var runningWeightedBits = 0.0
    private var events: [HLSPlayerEvent] = []
    /// The last error that no recovery cleared. Our own codes have no native
    /// code.
    private var lastFailure: (code: String, nativeCode: String?)?
    /// The quality of the last snapshot. The first snapshot stores it.
    private var lastQuality: (bitrate: Int, width: Int, height: Int)?

    init(
        player: AVPlayer,
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.player = player
        self.currentDate = currentDate
    }

    // MARK: - Lifecycle

    /// Starts watching `timeControlStatus`, and the status and error of the
    /// current item.
    ///
    /// A second call after ``stop()`` does nothing. The call returns once
    /// the observers are installed.
    func startObservingPlayer() async {
        try? await playbackQueue.addSynchronousTaskOperation { [weak self] in
            self?.installObservations()
        }
    }

    /// Reads the player and passes the snapshot with the pending events to
    /// `deliver`. Does nothing before the first play, and after ``stop()``.
    ///
    /// `deliver` runs on the serial queue, before ``stop()`` can start. A
    /// caller that handed the drained events over later could lose them
    /// when a stop ends the session in between.
    func snapshot(
        deliver: @escaping @Sendable (HLSPlaybackStats, [HLSPlayerEvent]) -> Void
    ) async {
        try? await playbackQueue.addSynchronousTaskOperation { [weak self] in
            guard let self, !didStop, sawFirstPlay else { return }
            let (stats, renditionKbps) = await readPlaybackStats(
                counters: counters(at: currentDate())
            )
            recordQualityChangeIfNeeded(stats, renditionKbps: renditionKbps)
            lastQuality = (renditionKbps, stats.width, stats.height)
            deliver(stats, drainEvents())
        }
    }

    /// Stops observation, closes an open stall, and returns the final
    /// snapshot with the pending events, the playback error code that no
    /// later recovery cleared, and whether the player ever played.
    ///
    /// The final read of the player is done when this returns, so the caller
    /// can clear the player after it. A second call returns nil.
    func stop() async -> Report? {
        try? await playbackQueue.addSynchronousTaskOperation { [weak self] in
            guard let self, !didStop else { return nil }
            didStop = true
            failureCancellable = nil
            errorLogCancellable = nil
            observations.removeAll()
            let now = currentDate()
            endStallIfOneIsOpen(at: now)
            let (stats, _) = await readPlaybackStats(counters: counters(at: now))
            return Report(
                stats: stats,
                events: drainEvents(),
                errorCode: lastFailure?.code,
                didPlay: sawFirstPlay
            )
        }
    }

    // MARK: - Observation

    private func installObservations() {
        guard observations.isEmpty, !didStop else { return }
        // The current value counts too. The player can already play before
        // the observer exists.
        observations.append(
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                let reason = player.reasonForWaitingToPlay
                self?.enqueue { $0.applyTimeControl(status: status, waitingReason: reason, at: $1) }
            }
        )
        // A reload replaces the item, and the access log goes with it.
        observations.append(
            player.observe(\.currentItem, options: [.old]) { [weak self] _, change in
                guard let self, let replaced = change.oldValue ?? nil else { return }
                let totals = logTotals(of: replaced)
                enqueue { collector, _ in collector.addToRunningTotals(totals) }
            }
        )
        // A stream that cannot load or play fails on the item, not on the
        // player.
        observations.append(
            player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] player, _ in
                let item = player.currentItem
                // A ready item means the stream recovered from an earlier
                // error, so a later stop must not report it.
                if item?.status == .readyToPlay {
                    self?.enqueue { collector, _ in collector.lastFailure = nil }
                } else {
                    self?.enqueueFailure(item?.error)
                }
            }
        )
        observations.append(
            player.observe(\.currentItem?.error, options: [.new]) { [weak self] player, _ in
                self?.enqueueFailure(player.currentItem?.error)
            }
        )
        // Playback can also fail after it started, for example when the
        // stream is cut.
        failureCancellable = NotificationCenter.default
            .publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .sink { [weak self] notification in
                guard
                    let self,
                    (notification.object as? AVPlayerItem) === player.currentItem
                else { return }
                enqueueFailure(
                    notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                )
            }
        // A load that hangs, for example on a playlist with an empty body,
        // keeps the item unknown. AVFoundation only logs the error. The log of
        // a ready item is not about the load.
        errorLogCancellable = NotificationCenter.default
            .publisher(for: .AVPlayerItemNewErrorLogEntry)
            .sink { [weak self] notification in
                guard
                    let self,
                    let item = notification.object as? AVPlayerItem,
                    item === player.currentItem,
                    item.status != .readyToPlay
                else { return }
                if let failure = HLSPlaybackError(latestLogOf: item) {
                    enqueueFailure(failure)
                }
            }
    }

    /// Adds a change to the serial queue. A change that arrives after
    /// ``stop()`` is dropped. The change gets the time it was observed,
    /// because the queue can run it later.
    private func enqueue(
        _ change: @escaping @Sendable (HLSStatsCollector, Date) -> Void
    ) {
        let observedAt = currentDate()
        playbackQueue.addOperation { [weak self] in
            guard let self, !didStop else { return }
            change(self, observedAt)
        }
    }

    /// Records a failure of the player. An own code has no native code. The
    /// same code pair as the last failure is not recorded again.
    func recordFailure(code: String, nativeCode: String? = nil) {
        enqueue { $0.applyFailure(code: code, nativeCode: nativeCode, at: $1) }
    }

    private func enqueueFailure(_ error: Error?) {
        guard let error else { return }
        enqueueFailure(HLSPlaybackError(error))
    }

    private func enqueueFailure(_ failure: HLSPlaybackError) {
        enqueue {
            $0.applyFailure(code: failure.code, nativeCode: failure.nativeCode, at: $1)
        }
    }

    // MARK: - Private Helpers

    private func applyTimeControl(
        status: AVPlayer.TimeControlStatus,
        waitingReason: AVPlayer.WaitingReason?,
        at date: Date
    ) {
        defer { lastStatus = status }
        switch status {
        case .playing:
            // Playing means the stream recovered from an earlier error.
            lastFailure = nil
            endStallIfOneIsOpen(at: date)
            playingSince = playingSince ?? date
            guard !sawFirstPlay else { return }
            sawFirstPlay = true
            appendEvent(type: "first_frame", at: date)
        case .waitingToPlayAtSpecifiedRate:
            stopWatching(at: date)
            // Only playback that was running can stall, as on Android. The
            // initial load waits to play too, and it is not a stall. No item
            // to play is not a stall either, whatever the player was doing.
            guard
                waitingReason != .noItemToPlay,
                lastStatus == .playing,
                stallBegan == nil
            else { return }
            stallBegan = date
            stallCount += 1
            appendEvent(type: "stall_start", at: date)
        case .paused:
            stopWatching(at: date)
            endStallIfOneIsOpen(at: date)
        @unknown default:
            break
        }
    }

    /// The same readable code with another native code is a new error.
    private func applyFailure(code: String, nativeCode: String?, at date: Date) {
        guard lastFailure?.code != code || lastFailure?.nativeCode != nativeCode else { return }
        lastFailure = (code, nativeCode)
        var data: [String: RawJSON] = ["code": .string(code)]
        if let nativeCode { data["native_code"] = .string(nativeCode) }
        appendEvent(type: "error", data: data, at: date)
    }

    /// Adds the playing time up to `date` to the watch time.
    private func stopWatching(at date: Date) {
        guard let playingSince else { return }
        watchedMs += milliseconds(date.timeIntervalSince(playingSince))
        self.playingSince = nil
    }

    private func endStallIfOneIsOpen(at date: Date) {
        guard let stallBegan else { return }
        let duration = max(0, date.timeIntervalSince(stallBegan))
        let durationMs = milliseconds(duration)
        stallDurationMs += durationMs
        maxStallMs = max(maxStallMs, durationMs)
        self.stallBegan = nil
        appendEvent(
            type: "stall_end",
            data: ["duration_ms": .number(Double(durationMs))],
            at: date
        )
    }

    /// Records `quality_change` when a later snapshot differs in rendition
    /// bitrate or size.
    ///
    /// It compares the bitrate that the playlist declares for the rendition,
    /// not the measured average in the stats. The average moves on every
    /// read, so it would fire the event on every interval.
    ///
    /// The first snapshot only stores the baseline. It does not emit an event.
    private func recordQualityChangeIfNeeded(
        _ sample: HLSPlaybackStats,
        renditionKbps: Int
    ) {
        guard let lastQuality else { return }
        let changed = renditionKbps != lastQuality.bitrate
            || sample.width != lastQuality.width
            || sample.height != lastQuality.height
        guard changed else { return }
        appendEvent(
            type: "quality_change",
            data: [
                "bitrate_kbps": .number(Double(renditionKbps)),
                "width": .number(Double(sample.width)),
                "height": .number(Double(sample.height))
            ],
            at: currentDate()
        )
    }

    private func appendEvent(
        type: String,
        data: [String: RawJSON]? = nil,
        at date: Date
    ) {
        events.append(
            HLSPlayerEvent(
                data: data,
                timestamp: Int(date.timeIntervalSince1970 * 1000),
                type: type
            )
        )
    }

    private func drainEvents() -> [HLSPlayerEvent] {
        defer { events.removeAll() }
        return events
    }

    /// The totals of the item that the player replaced.
    private func addToRunningTotals(_ totals: (dropped: Int, measuredTime: Double, weightedBits: Double)) {
        runningDropped += totals.dropped
        runningMeasuredTime += totals.measuredTime
        runningWeightedBits += totals.weightedBits
    }

    /// What an access log has counted. A measurement of -1, no watched time,
    /// and negative counts do not count.
    private func logTotals(
        of item: AVPlayerItem?
    ) -> (dropped: Int, measuredTime: Double, weightedBits: Double) {
        let events = item?.accessLog()?.events ?? []
        let measured = events.filter { $0.averageVideoBitrate >= 0 && $0.durationWatched > 0 }
        return (
            events.reduce(0) { $0 + max($1.numberOfDroppedVideoFrames, 0) },
            measured.reduce(0.0) { $0 + $1.durationWatched },
            measured.reduce(0.0) { $0 + $1.averageVideoBitrate * $1.durationWatched }
        )
    }

    /// The counters of the serial queue at `date`. The time of an open stall
    /// and of the current play counts, without closing them.
    private func counters(at date: Date) -> Counters {
        let openStallMs = stallBegan.map { milliseconds(date.timeIntervalSince($0)) } ?? 0
        let openWatchMs = playingSince.map { milliseconds(date.timeIntervalSince($0)) } ?? 0
        return Counters(
            stallCount: stallCount,
            stallDurationMs: stallDurationMs + openStallMs,
            maxStallMs: max(maxStallMs, openStallMs),
            watchedMs: watchedMs + openWatchMs,
            dropped: runningDropped,
            measuredTime: runningMeasuredTime,
            weightedBits: runningWeightedBits
        )
    }

    /// Reads the player item on the main actor.
    ///
    /// The stats carry the measured average bitrate of the played video,
    /// weighted by the watched time. The rendition bitrate that the playlist
    /// declares comes next to them, for `quality_change`.
    ///
    /// The counters are passed in. They belong to the serial queue, and this
    /// hop must not read them again from the main actor.
    @MainActor
    private func readPlaybackStats(
        counters: Counters
    ) -> (stats: HLSPlaybackStats, renditionKbps: Int) {
        let item = player.currentItem
        let renditionKbps = max(
            Int((item?.accessLog()?.events.last?.indicatedBitrate ?? 0) / 1000),
            0
        )
        let totals = logTotals(of: item)
        let measuredTime = counters.measuredTime + totals.measuredTime
        let weightedBits = counters.weightedBits + totals.weightedBits
        let averageKbps = measuredTime > 0
            ? Int((weightedBits / measuredTime / 1000).rounded())
            : 0
        let current = item?.currentTime().seconds ?? 0
        let loadedEnd = item?.loadedTimeRanges
            .map { $0.timeRangeValue.end.seconds }
            .filter(\.isFinite)
            .max()
        let liveEnd = item?.seekableTimeRanges
            .map { $0.timeRangeValue.end.seconds }
            .filter(\.isFinite)
            .max()
        let size = item?.presentationSize ?? .zero
        let safeCurrent = current.isFinite ? current : 0
        // `#EXT-X-PROGRAM-DATE-TIME` gives the date of the playhead. It
        // compares with the device clock, so a skewed clock gives a wrong
        // latency. Without the tag, the seekable end is the live edge.
        let latency = item?.currentDate().map { currentDate().timeIntervalSince($0) }
            ?? (liveEnd ?? safeCurrent) - safeCurrent
        let stats = HLSPlaybackStats(
            bitrateKbps: averageKbps,
            bufferLengthMs: milliseconds((loadedEnd ?? safeCurrent) - safeCurrent),
            droppedFrames: counters.dropped + totals.dropped,
            height: Int(size.height.rounded()),
            liveLatencyMs: milliseconds(latency),
            maxStallDurationMs: counters.maxStallMs,
            stallCount: counters.stallCount,
            stallDurationMs: counters.stallDurationMs,
            watchDurationMs: counters.watchedMs,
            width: Int(size.width.rounded())
        )
        return (stats, renditionKbps)
    }

    private func milliseconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int((seconds * 1000).rounded())
    }
}

extension HLSStatsCollector {

    /// What ``HLSStatsCollector/stop()`` returns.
    final class Report: Sendable {
        let stats: HLSPlaybackStats
        let events: [HLSPlayerEvent]
        /// The playback error code that no later recovery cleared.
        let errorCode: String?
        /// Whether the player ever played.
        let didPlay: Bool

        init(
            stats: HLSPlaybackStats,
            events: [HLSPlayerEvent],
            errorCode: String?,
            didPlay: Bool
        ) {
            self.stats = stats
            self.events = events
            self.errorCode = errorCode
            self.didPlay = didPlay
        }
    }

    /// The counters of the serial queue. The queue reads them, and the main
    /// actor gets this copy.
    final class Counters: Sendable {
        let stallCount: Int
        let stallDurationMs: Int
        let maxStallMs: Int
        let watchedMs: Int
        let dropped: Int
        let measuredTime: Double
        let weightedBits: Double

        init(
            stallCount: Int,
            stallDurationMs: Int,
            maxStallMs: Int,
            watchedMs: Int,
            dropped: Int,
            measuredTime: Double,
            weightedBits: Double
        ) {
            self.stallCount = stallCount
            self.stallDurationMs = stallDurationMs
            self.maxStallMs = maxStallMs
            self.watchedMs = watchedMs
            self.dropped = dropped
            self.measuredTime = measuredTime
            self.weightedBits = weightedBits
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// Reports HLS playback to the coordinator: `started` when the player is
/// attached, `stats` on an interval after the first play, and `ended` on
/// stop. A stop before ``startReporting()`` sends nothing.
///
/// The `first_frame` event marks the first real play. A viewer that never
/// plays still sends `started` and `ended`, without `stats` and without that
/// event. The events from before the first play go with the next report.
///
/// A stream fails for good when the player gives up loading it, or when the
/// player stops after it failed before it ever played. Then `ended` has
/// `end_reason` `error` and the `error_code`. Any other stop sends `ended`
/// with `end_reason` `left`, even after an error that the stream recovered
/// from. A stream that recovers after the player gave up has no stats,
/// because the adapter stopped.
///
/// `queue` guards the flags and the timer, which different threads reach.
/// It also keeps `ended` behind `started`.
final class HLSStatsAdapter: @unchecked Sendable {
    private let collector: HLSStatsCollector
    private let reporter: HLSStatsReporter
    private let interval: TimeInterval
    private let disposableBag = DisposableBag()
    private let queue = UnfairQueue()
    private var didStart = false
    private var didStop = false
    private var deliveryCancellable: AnyCancellable?

    init(
        player: AVPlayer,
        api: DefaultAPIEndpoints,
        callType: String,
        callId: String,
        callSessionId: String,
        unifiedSessionId: String,
        statsToken: String,
        interval: TimeInterval,
        retryPolicy: RetryPolicy = .hlsStatsReporting,
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.interval = interval
        collector = HLSStatsCollector(
            player: player,
            currentDate: currentDate
        )
        reporter = HLSStatsReporter(
            api: api,
            callType: callType,
            callId: callId,
            callSessionId: callSessionId,
            unifiedSessionId: unifiedSessionId,
            statsToken: statsToken,
            retryPolicy: retryPolicy,
            currentDate: currentDate
        )
    }

    // MARK: - Reporting

    /// Starts watching the player, then sends `started` and starts the
    /// interval. The call waits for the observers only, not for the network.
    ///
    /// A second call, or a call after ``stopReporting()``, sends nothing.
    func startReporting() async {
        await collector.startObservingPlayer()
        reportPlaybackStarted()
    }

    /// Sends the current snapshot when reporting is still active.
    ///
    /// The collector applies the player observations already queued and
    /// reads the player on the main actor.
    ///
    /// A snapshot is skipped before the first play, and while an earlier
    /// report is still on its way. A refused stats token stops the reporting,
    /// and the collector stops with it.
    func reportSnapshot() async {
        guard !isStopped else { return }
        guard !reporter.isRejected else {
            await stopReporting()
            return
        }
        guard !reporter.isBusy else { return }
        await collector.snapshot { [reporter] stats, events in
            reporter.reportPlaybackStats(stats: stats, events: events)
        }
    }

    /// Stops the interval, then sends `ended` with the final snapshot and the
    /// pending events, when `started` was sent.
    ///
    /// - Parameter failureCode: The readable code of the failure that ended
    ///   the playback, or `nil` for a normal end. The adapter records a code
    ///   that the player found itself as an error, without a native code. The
    ///   load timeout is the default code of the end, so it has no error
    ///   event.
    ///
    /// A second call does nothing. The call waits for the final read of the
    /// player, so the caller can clear the player after it. It does not wait
    /// for the network.
    func stopReporting(failureCode: String? = nil) async {
        guard let didStart = markStopped() else { return }

        // The collector stops after it records the code.
        if let failureCode, failureCode != HLSPlaybackErrorCodes.loadTimeout {
            collector.recordFailure(code: failureCode)
        }
        let sample = await collector.stop()
        guard didStart, let sample else { return }
        let failedForGood = failureCode != nil
            || (!sample.didPlay && sample.errorCode != nil)
        reporter.reportPlaybackEnded(
            stats: sample.stats,
            events: sample.events,
            errorCode: failedForGood
                ? (sample.errorCode ?? HLSPlaybackErrorCodes.loadTimeout)
                : nil
        )
    }

    // MARK: - Private Helpers

    /// Marks the adapter stopped and ends the interval. Returns whether
    /// `started` was sent, or nil when the adapter was already stopped.
    private func markStopped() -> Bool? {
        queue.sync {
            guard !didStop else { return nil }
            didStop = true
            deliveryCancellable?.cancel()
            deliveryCancellable = nil
            return didStart
        }
    }

    private var isStopped: Bool {
        queue.sync { didStop }
    }

    /// The report is queued before `queue` is released, so a stop cannot
    /// queue `ended` ahead of `started`.
    private func reportPlaybackStarted() {
        queue.sync {
            guard !didStop, !didStart else { return }
            didStart = true
            reporter.reportPlaybackStarted()
            deliveryCancellable = DefaultTimer
                .publish(every: interval)
                .sinkTask(storeIn: disposableBag) { [weak self] _ in
                    await self?.reportSnapshot()
                }
        }
    }
}

extension HLSStatsAdapter {

    /// What the reporting needs from the join response.
    final class Configuration: Sendable {
        let token: String
        let interval: TimeInterval

        init(token: String, interval: TimeInterval) {
            self.token = token
            self.interval = interval
        }
    }
}

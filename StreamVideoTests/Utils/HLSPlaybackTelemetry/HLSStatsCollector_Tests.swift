//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo
import XCTest

final class HLSStatsCollector_Tests: XCTestCase, @unchecked Sendable {

    private lazy var clock: HLSManualClock! = .init()
    private lazy var player: MockHLSPlayer! = .init()
    private var item: MockHLSPlayerItem!
    private var didSimulatePlay = false
    private lazy var subject: HLSStatsCollector! = {
        let clock = clock!
        return HLSStatsCollector(
            player: player,
            currentDate: { clock.date }
        )
    }()

    override func setUp() async throws {
        try await super.setUp()
        // The item initializer runs on the main actor.
        item = await MainActor.run {
            MockHLSPlayerItem(url: URL(string: "https://example.com/live.m3u8")!)
        }
    }

    override func tearDown() async throws {
        _ = await subject.stop()
        subject = nil
        player = nil
        item = nil
        clock = nil
        try await super.tearDown()
    }

    // MARK: - first play

    func test_playing_afterPausedAndPlayingAgain_recordsTheFirstFrameOnce() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.paused)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.events.filter { $0.type == "first_frame" }.count, 1)
    }

    func test_playing_alreadyPlayingWhenObservationStarts_recordsTheFirstFrame() async throws {
        await simulate(.playing)

        await subject.startObservingPlayer()
        await drainQueue()
        let sample = try await snapshot()

        XCTAssertEqual(sample.events.filter { $0.type == "first_frame" }.count, 1)
    }

    func test_waiting_beforeTheFirstPlay_isNotAPlay() async throws {
        await subject.startObservingPlayer()

        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        let result = try await stopped()

        XCTAssertFalse(result.didPlay)
    }

    func test_snapshot_beforeTheFirstPlay_deliversNothing() async {
        await subject.startObservingPlayer()
        let sample = Sample()

        await subject.snapshot { stats, events in sample.value = (stats, events) }

        XCTAssertNil(sample.value)
    }

    // MARK: - stalls

    func test_waitingBeforeTheFirstPlay_isNotAStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        clock.advance(by: 2)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 0)
        XCTAssertEqual(sample.events.map(\.type), ["first_frame"])
    }

    func test_playingThenBufferingThenPlaying_reportsTheStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        clock.advance(by: 1.5)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 1)
        XCTAssertEqual(sample.stats.stallDurationMs, 1500)
        XCTAssertEqual(sample.stats.maxStallDurationMs, 1500)
        XCTAssertEqual(
            sample.events.map(\.type),
            ["first_frame", "stall_start", "stall_end"]
        )
        XCTAssertEqual(sample.events.last?.data, ["duration_ms": .number(1500)])
    }

    func test_playingThenEvaluatingTheBufferingRate_isAStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .evaluatingBufferingRate)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 1)
    }

    func test_playingThenNoItemToPlay_isNotAStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .noItemToPlay)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 0)
    }

    func test_playingThenWaitingWithoutAReason_isAStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.waitingToPlayAtSpecifiedRate)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 1)
    }

    func test_userPauseThenResumeBuffering_isNotAStall() async throws {
        await subject.startObservingPlayer()

        await simulate(.playing)
        await simulate(.paused)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        await simulate(.playing)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallCount, 0)
    }

    /// The queue can run late when the main thread is busy.
    func test_stall_whenTheQueueRunsLate_usesTheTimeOfEachChange() async throws {
        await subject.startObservingPlayer()
        await simulate(.playing)
        let stallBeganAt = clock.date
        subject.playbackQueue.isSuspended = true

        player.simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        clock.advance(by: 2)
        player.simulate(.playing)
        clock.advance(by: 3)
        subject.playbackQueue.isSuspended = false
        await drainQueue()
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallDurationMs, 2000)
        XCTAssertEqual(
            sample.events.first { $0.type == "stall_start" }?.timestamp,
            Int(stallBeganAt.timeIntervalSince1970 * 1000)
        )
    }

    func test_pauseDuringAStall_closesTheStall() async throws {
        await subject.startObservingPlayer()
        await simulate(.playing)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        clock.advance(by: 1)

        await simulate(.paused)
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.stallDurationMs, 1000)
        XCTAssertEqual(sample.events.last?.type, "stall_end")
    }

    // MARK: - playback errors

    func test_itemFails_reportsTheErrorOnStop() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        item.fail(with: NSError(domain: "AVFoundationErrorDomain", code: -11800))
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "UNSPECIFIED")
        XCTAssertEqual(result.events.map(\.type), ["error"])
        XCTAssertEqual(
            result.events.first?.data,
            [
                "code": .string("UNSPECIFIED"),
                "native_code": .string("AVFoundationErrorDomain -11800")
            ]
        )
    }

    func test_itemFails_withAnUnderlyingError_reportsTheReadableAndTheInnermostNativeCode() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        item.fail(with: NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(
                domain: "NSOSStatusErrorDomain",
                code: -16190
            )]
        ))
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(
            result.events.first?.data,
            [
                "code": .string("PARSING_MANIFEST_MALFORMED"),
                "native_code": .string("NSOSStatusErrorDomain -16190")
            ]
        )
    }

    func test_itemFails_withALongInnermostDomain_capsTheNativeCode() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        item.fail(with: NSError(
            domain: "Outer",
            code: 1,
            userInfo: [NSUnderlyingErrorKey: NSError(
                domain: String(repeating: "d", count: 200),
                code: 2
            )]
        ))
        let result = try await stopped()

        guard case let .string(native)? = result.events.first?.data?["native_code"] else {
            return XCTFail("The error event has no native code.")
        }
        XCTAssertEqual(native.count, 128)
    }

    func test_itemFails_twiceWithTheSameReadableCode_reportsBothNativeCodes() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16847))
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16849))
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16849))
        let result = try await stopped()

        XCTAssertEqual(result.events.map(\.type), ["error", "error"])
        XCTAssertEqual(result.errorCode, "IO_BAD_HTTP_STATUS")
    }

    func test_errorLogEntry_whileLoading_reportsTheLoggedCode() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        item.log(domain: "CoreMediaErrorDomain", code: -12887)
        item.log(domain: "CoreMediaErrorDomain", code: -12887)
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(result.events.map(\.type), ["error"])
        XCTAssertEqual(
            result.events.first?.data,
            [
                "code": .string("PARSING_MANIFEST_MALFORMED"),
                "native_code": .string("CoreMediaErrorDomain -12887")
            ]
        )
    }

    func test_errorLogEntry_afterTheItemIsReady_isIgnored() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()
        item.simulate(status: .readyToPlay)

        item.log(domain: "CoreMediaErrorDomain", code: -12938)
        let result = try await stopped()

        XCTAssertNil(result.errorCode)
        XCTAssertTrue(result.events.isEmpty)
    }

    func test_errorLogEntry_ofAnotherItem_isIgnored() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        // The item initializer runs on the main actor.
        await MainActor.run {
            MockHLSPlayerItem(url: URL(string: "https://example.com/other.m3u8")!)
                .log(domain: "CoreMediaErrorDomain", code: -12887)
        }
        let result = try await stopped()

        XCTAssertNil(result.errorCode)
    }

    func test_recordFailure_reportsTheCodeOnStop() async throws {
        await subject.startObservingPlayer()

        subject.recordFailure(code: "PARSING_MANIFEST_MALFORMED")
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "PARSING_MANIFEST_MALFORMED")
        // Our own code has no native code.
        XCTAssertEqual(
            result.events.first?.data,
            ["code": .string("PARSING_MANIFEST_MALFORMED")]
        )
    }

    func test_itemFailsToPlayToEnd_reportsTheErrorOnStop() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            userInfo: [
                AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                    domain: "CoreMediaErrorDomain",
                    code: -12642
                )
            ]
        )
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "IO_UNSPECIFIED")
    }

    func test_failedToPlayToEnd_ofAnotherItem_isIgnored() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: AVPlayerItem(url: URL(string: "https://example.com/other.m3u8")!),
            userInfo: [
                AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: "Other", code: 1)
            ]
        )
        let result = try await stopped()

        XCTAssertNil(result.errorCode)
    }

    func test_itemBecomesReady_afterAnError_clearsTheError() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()
        item.fail(with: NSError(domain: "AVFoundationErrorDomain", code: -11800))

        item.simulate(status: .readyToPlay)
        let result = try await stopped()

        XCTAssertNil(result.errorCode)
        XCTAssertEqual(result.events.map(\.type), ["error"])
    }

    func test_playerPlays_afterAnError_clearsTheError() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()
        item.fail(with: NSError(domain: "AVFoundationErrorDomain", code: -11800))

        player.simulate(.playing)
        let result = try await stopped()

        XCTAssertNil(result.errorCode)
    }

    func test_sameErrorAgain_afterRecovering_isRecordedAgain() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800)
        item.fail(with: error)
        item.simulate(status: .readyToPlay)

        item.fail(with: error)
        let result = try await stopped()

        XCTAssertEqual(result.errorCode, "UNSPECIFIED")
        XCTAssertEqual(result.events.map(\.type), ["error", "error"])
    }

    func test_sameErrorTwice_isRecordedOnce() async throws {
        player.stubbedItem = item
        await subject.startObservingPlayer()
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800)

        item.fail(with: error)
        item.fail(with: error)
        let result = try await stopped()

        XCTAssertEqual(result.events.map(\.type), ["error"])
    }

    // MARK: - quality

    func test_secondSnapshotWithAnotherQuality_reportsTheValuesAsNumbers() async throws {
        player.stubbedItem = item
        item.size = CGSize(width: 1280, height: 720)
        await subject.startObservingPlayer()
        _ = try await snapshot()

        item.size = CGSize(width: 1920, height: 1080)
        let sample = try await snapshot()

        XCTAssertEqual(sample.events.map(\.type), ["quality_change"])
        XCTAssertEqual(
            sample.events.first?.data,
            [
                "bitrate_kbps": .number(0),
                "width": .number(1920),
                "height": .number(1080)
            ]
        )
    }

    func test_secondSnapshotWithOnlyAnotherBitrate_reportsTheQualityChange() async throws {
        player.stubbedItem = item
        item.size = CGSize(width: 1280, height: 720)
        item.bitrate = 900_000
        await subject.startObservingPlayer()
        _ = try await snapshot()

        item.bitrate = 2_000_000
        let sample = try await snapshot()

        XCTAssertEqual(sample.events.map(\.type), ["quality_change"])
        XCTAssertEqual(
            sample.events.first?.data,
            [
                "bitrate_kbps": .number(2000),
                "width": .number(1280),
                "height": .number(720)
            ]
        )
    }

    func test_secondSnapshotWithTheSameQuality_reportsNoEvent() async throws {
        player.stubbedItem = item
        item.size = CGSize(width: 1280, height: 720)
        item.bitrate = 900_000
        await subject.startObservingPlayer()
        _ = try await snapshot()

        let sample = try await snapshot()

        XCTAssertTrue(sample.events.isEmpty)
    }

    // MARK: - live latency

    func test_liveLatency_withAProgramDate_isTheClockMinusTheDate() async throws {
        player.stubbedItem = item
        item.programDate = clock.date.addingTimeInterval(-12.5)
        item.ranges = [CMTimeRange(start: .zero, duration: CMTime(seconds: 100, preferredTimescale: 600))]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.liveLatencyMs, 12500)
    }

    func test_liveLatency_withoutAProgramDate_isTheSeekableEndMinusTheCurrentTime() async throws {
        player.stubbedItem = item
        item.ranges = [CMTimeRange(start: .zero, duration: CMTime(seconds: 100, preferredTimescale: 600))]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.liveLatencyMs, 100_000)
    }

    func test_liveLatency_withAProgramDateInTheFuture_isZero() async throws {
        player.stubbedItem = item
        item.programDate = clock.date.addingTimeInterval(30)
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.liveLatencyMs, 0)
    }

    // MARK: - measured bitrate

    // MARK: - totals

    func test_totals_afterTheItemIsReplaced_includeTheItemBefore() async throws {
        player.stubbedItem = item
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 2_000_000, watched: 10, dropped: 5)
        ]
        await subject.startObservingPlayer()
        await simulate(.playing)
        clock.advance(by: 30)
        let reloaded = await MainActor.run {
            MockHLSPlayerItem(url: URL(string: "https://example.com/live.m3u8")!)
        }
        reloaded.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 1_000_000, watched: 10, dropped: 2)
        ]
        player.replaceCurrentItem(with: reloaded)
        await drainQueue()
        clock.advance(by: 10)

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.droppedFrames, 7)
        XCTAssertEqual(sample.stats.bitrateKbps, 1500)
        XCTAssertEqual(sample.stats.watchDurationMs, 40000)
    }

    func test_totals_withNegativeValues_countAsZero() async throws {
        player.stubbedItem = item
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 1_000_000, watched: 10, dropped: -3)
        ]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.droppedFrames, 0)
    }

    func test_snapshot_duringAStall_countsTheOpenStallWithoutClosingIt() async throws {
        await subject.startObservingPlayer()
        await simulate(.playing)
        clock.advance(by: 4)
        await simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)
        clock.advance(by: 5)

        let open = try await snapshot()
        clock.advance(by: 2)
        await simulate(.playing)
        let closed = try await snapshot()

        XCTAssertEqual(open.stats.stallCount, 1)
        XCTAssertEqual(open.stats.stallDurationMs, 5000)
        XCTAssertEqual(open.stats.maxStallDurationMs, 5000)
        XCTAssertFalse(open.events.contains { $0.type == "stall_end" })
        XCTAssertEqual(closed.stats.stallDurationMs, 7000)
        XCTAssertEqual(closed.events.last?.data, ["duration_ms": .number(7000)])
    }

    func test_bitrate_isTheAverageOfTheEventsWeightedByWatchedTime() async throws {
        player.stubbedItem = item
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 3_000_000, watched: 10),
            .make(bitrate: 3_441_000, averageVideoBitrate: 1_000_000, watched: 30)
        ]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.bitrateKbps, 1500)
    }

    func test_bitrate_skipsEventsWithoutAMeasurementOrWatchedTime() async throws {
        player.stubbedItem = item
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: -1, watched: 10),
            .make(bitrate: 3_441_000, averageVideoBitrate: 2_000_000, watched: 0),
            .make(bitrate: 3_441_000, averageVideoBitrate: 1_000_000, watched: 10)
        ]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.bitrateKbps, 1000)
    }

    func test_bitrate_withoutAnyQualifyingEvent_isZero() async throws {
        player.stubbedItem = item
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: -1, watched: 10)
        ]
        await subject.startObservingPlayer()

        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.bitrateKbps, 0)
    }

    func test_secondSnapshotWithOnlyAnotherMeasuredAverage_reportsNoQualityChange() async throws {
        player.stubbedItem = item
        item.size = CGSize(width: 1280, height: 720)
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 3_000_000, watched: 10)
        ]
        await subject.startObservingPlayer()
        _ = try await snapshot()

        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 3_200_000, watched: 20)
        ]
        let sample = try await snapshot()

        XCTAssertEqual(sample.stats.bitrateKbps, 3200)
        XCTAssertTrue(sample.events.isEmpty)
    }

    func test_secondSnapshotWithAnotherRendition_reportsTheDeclaredBitrate() async throws {
        player.stubbedItem = item
        item.size = CGSize(width: 1280, height: 720)
        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 3_000_000, watched: 10)
        ]
        await subject.startObservingPlayer()
        _ = try await snapshot()

        item.accessLogEvents = [
            .make(bitrate: 3_441_000, averageVideoBitrate: 3_000_000, watched: 10),
            .make(bitrate: 900_000, averageVideoBitrate: 800_000, watched: 10)
        ]
        let sample = try await snapshot()

        XCTAssertEqual(sample.events.map(\.type), ["quality_change"])
        XCTAssertEqual(
            sample.events.first?.data,
            [
                "bitrate_kbps": .number(900),
                "width": .number(1280),
                "height": .number(720)
            ]
        )
    }

    func test_stop_afterASnapshot_findsTheEventsAlreadyDelivered() async {
        await subject.startObservingPlayer()
        await simulate(.playing)
        let delivered = Sample()
        subject.playbackQueue.isSuspended = true

        let snapshotting = Task {
            await subject.snapshot { stats, events in
                // A slow hand-off must finish before the stop starts.
                Thread.sleep(forTimeInterval: 0.2)
                delivered.value = (stats, events)
            }
        }
        await fulfillment { self.subject.playbackQueue.operationCount == 1 }
        let stopping = Task { await subject.stop() }
        await fulfillment { self.subject.playbackQueue.operationCount == 2 }
        subject.playbackQueue.isSuspended = false
        let sample = await stopping.value
        await snapshotting.value

        XCTAssertEqual(delivered.value?.events.map(\.type), ["first_frame"])
        XCTAssertEqual(sample?.events.map(\.type), [])
    }

    // MARK: - Private Helpers

    /// Waits until the collector applied the changes queued so far, so the
    /// clock reads the time of this step.
    private func drainQueue() async {
        try? await subject.playbackQueue.addSynchronousTaskOperation {}
    }

    private func simulate(
        _ status: AVPlayer.TimeControlStatus,
        reason: AVPlayer.WaitingReason? = nil
    ) async {
        if status == .playing { didSimulatePlay = true }
        player.simulate(status, reason: reason)
        await drainQueue()
    }

    /// A snapshot needs a first play. The test plays first, unless it did.
    private func snapshot() async throws -> (stats: HLSPlaybackStats, events: [HLSPlayerEvent]) {
        if !didSimulatePlay { await simulate(.playing) }
        let sample = Sample()
        await subject.snapshot { stats, events in sample.value = (stats, events) }
        return try XCTUnwrap(sample.value)
    }

    private func stopped() async throws -> (
        stats: HLSPlaybackStats,
        events: [HLSPlayerEvent],
        errorCode: String?,
        didPlay: Bool
    ) {
        let result = await subject.stop()
        return try XCTUnwrap(result)
    }

    /// Keeps what a sendable `deliver` closure received.
    private final class Sample: @unchecked Sendable {
        var value: (stats: HLSPlaybackStats, events: [HLSPlayerEvent])?
    }
}

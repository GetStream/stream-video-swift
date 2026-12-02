//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class HLSPlayer_Tests: StreamVideoTestCase, @unchecked Sendable {

    private let url = URL(string: "https://example.com/live.m3u8")!
    private lazy var mockAppState: MockAppStateAdapter! = .init()
    private lazy var audioOutputOn: CurrentValueSubject<Bool, Never>! = .init(true)

    override func tearDown() async throws {
        StubHLSPlaylistProtocol.reset()
        mockAppState.dismante()
        mockAppState = nil
        audioOutputOn = nil
        try await super.tearDown()
    }

    // MARK: - play

    func test_play_resumeFromLiveEnabled_seeksBehindTheEndByTheRecommendedOffset() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )

        subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_play_whileAlreadyPlaying_doesNotSeek() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.play()
        let seeks = subject.seekTimes.count

        subject.play()

        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_play_resumeFromLiveDisabled_doesNotSeek() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.resumeFromLive = false

        subject.play()

        XCTAssertTrue(subject.seekTimes.isEmpty)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_play_offsetLargerThanTheRange_clampsToTheStart() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(20))],
            offset: seconds(100)
        )

        subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 10)
    }

    func test_play_invalidOffset_seeksToTheEnd() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(0), duration: seconds(50))],
            offset: .invalid
        )

        subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 50)
    }

    func test_play_withoutAUsableRange_doesNotSeekAndPlays() {
        let subject = makeSubject(ranges: [.invalid], offset: seconds(6))

        subject.play()

        XCTAssertTrue(subject.seekTimes.isEmpty)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_play_withoutAnItem_doesNotSeek() {
        let subject = SeekRecordingHLSPlayer()

        subject.play()

        XCTAssertTrue(subject.seekTimes.isEmpty)
    }

    // MARK: - playFromLiveEdge

    func test_playFromLiveEdge_resumeFromLiveDisabled_stillSeeks() {
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.resumeFromLive = false

        subject.playFromLiveEdge()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_playFromLiveEdge_withoutAUsableRange_doesNotSeekAndPlays() {
        let subject = makeSubject(ranges: [], offset: seconds(6))

        subject.playFromLiveEdge()

        XCTAssertTrue(subject.seekTimes.isEmpty)
        XCTAssertEqual(subject.rate, 1)
    }

    // MARK: - stay at the live edge

    func test_stallRecovery_behindTheLiveEdge_seeksToTheLiveEdge() async {
        let subject = makeLivePlayer()
        subject.simulate(.playing)
        await wait(for: 0.1)
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)

        await fulfillment("The player did not seek.") { subject.seekTimes.count == seeks + 1 }
        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
    }

    func test_stallRecovery_nearTheLiveEdge_doesNotSeek() async {
        let subject = makeLivePlayer()
        subject.simulate(.playing)
        await wait(for: 0.1)
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(90)
        subject.simulate(.playing)

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_firstPlay_behindTheLiveEdge_doesNotSeekAgain() async {
        let subject = makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(20)

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.simulate(.playing)

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_stallRecovery_afterTheSeek_doesNotSeekAgain() async {
        let subject = makeLivePlayer()
        subject.simulate(.playing)
        await wait(for: 0.1)
        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)
        await fulfillment("The player did not seek.") { subject.seekTimes.count == 2 }

        // The seek stalls the player, and it lands at the target.
        subject.stubbedCurrentTime = seconds(94)
        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.simulate(.playing)

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, 2)
    }

    func test_stallRecovery_playerPausedByUser_doesNotSeek() async {
        let subject = makeLivePlayer()
        subject.simulate(.playing)
        await wait(for: 0.1)
        subject.pause()
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_stallRecovery_resumeFromLiveDisabled_doesNotSeek() async {
        let subject = makeLivePlayer()
        subject.simulate(.playing)
        await wait(for: 0.1)
        subject.resumeFromLive = false
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_appBecomesActive_playingBehindTheLiveEdge_seeksToTheLiveEdge() async {
        let subject = makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(20)

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not seek.") { subject.seekTimes.count == seeks + 1 }
        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
    }

    func test_appBecomesActive_playingNearTheLiveEdge_doesNotSeek() async {
        let subject = makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(92)

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_appBecomesActive_resumeFromLiveDisabled_playingBehind_doesNotSeek() async {
        let subject = makeLivePlayer()
        subject.resumeFromLive = false
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(20)

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    // MARK: - resume after the system pauses the player

    func test_appBecomesActive_playerNotPausedByUser_resumes() async {
        let subject = makeObservedPlayer()

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_appBecomesActive_playerPlaying_doesNotResume() async {
        let subject = makeObservedPlayer()
        subject.stubbedRate = 1

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_playerPausedFromOutside_appBecomesActive_staysPaused() async {
        let subject = makeObservedPlayer()

        postRateChange(of: subject, rate: 0, reason: .setRateCalled)
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_userPlay_thenTheSystemPausesBeforeTheNotificationIsHandled_staysAUserPlay() async {
        let subject = makeObservedPlayer()

        // The user plays. The system pauses before the main thread handles
        // the notification, so a late read of the rate sees a pause.
        postRateChange(of: subject, rate: 1, reason: .setRateCalled)
        subject.stubbedRate = 0
        await wait(for: 0.1)
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_playerResumedFromOutsideAfterPausing_appBecomesActive_resumes() async {
        let subject = makeObservedPlayer()
        // The player reads its rate when it handles the notification on the
        // main thread, so let each one run.
        postRateChange(of: subject, rate: 0, reason: .setRateCalled)
        await wait(for: 0.1)
        postRateChange(of: subject, rate: 1, reason: .setRateCalled)
        await wait(for: 0.1)
        subject.stubbedRate = 0

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_playerPausedByInterruption_interruptionEnded_resumes() async {
        let subject = makeObservedPlayer()

        postRateChange(of: subject, rate: 0, reason: .audioSessionInterrupted)
        postInterruption(.ended, options: .shouldResume)

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_interruptionEnded_withoutShouldResume_doesNotResume() async {
        let subject = makeObservedPlayer()

        postInterruption(.ended, options: [])

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_interruptionBegan_doesNotResume() async {
        let subject = makeObservedPlayer()

        postInterruption(.began, options: .shouldResume)

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_pause_appBecomesActive_staysPaused() async {
        mockAppState.makeShared()
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        subject.play()
        subject.pause()
        let seeks = subject.seekTimes.count

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.seekTimes.count, seeks)
        XCTAssertEqual(subject.rate, 0)
    }

    func test_rateChangeFromABackgroundThread_isHandledOnTheMainThread() async {
        let subject = makeObservedPlayer()
        subject.stubbedRate = 0

        // The constants are main-actor isolated, and the closure below is not.
        let userInfo = [
            AVPlayer.rateDidChangeReasonKey:
                AVPlayer.RateDidChangeReason.setRateCalled.rawValue
        ]
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                NotificationCenter.default.post(
                    name: AVPlayer.rateDidChangeNotification,
                    object: subject,
                    userInfo: userInfo
                )
                continuation.resume()
            }
        }
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    // MARK: - audio output

    func test_audioOutputOff_mutesThePlayerAndOnAgainUnmutesIt() {
        let subject = makeObservedPlayer()

        audioOutputOn.send(false)
        XCTAssertTrue(subject.isMuted)

        audioOutputOn.send(true)
        XCTAssertFalse(subject.isMuted)
    }

    func test_startObserving_audioOutputOff_mutesThePlayerAtOnce() {
        audioOutputOn.send(false)

        let subject = makeObservedPlayer()

        XCTAssertTrue(subject.isMuted)
    }

    // MARK: - invalidate

    func test_invalidate_stopsAndEmptiesThePlayer() {
        let subject = makeObservedPlayer()

        subject.invalidate()

        XCTAssertEqual(subject.pauseCount, 1)
        XCTAssertEqual(subject.replacedItems.count, 1)
        XCTAssertNil(subject.replacedItems.first ?? nil)
    }

    func test_invalidate_thenAppBecomesActive_doesNotResume() async {
        let subject = makeObservedPlayer()
        subject.invalidate()

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await wait(for: 0.3)
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_invalidate_thenAudioOutputChanges_doesNotMute() {
        let subject = makeObservedPlayer()
        subject.invalidate()

        audioOutputOn.send(false)

        XCTAssertFalse(subject.isMuted)
    }

    // MARK: - load a stream that does not load

    func test_itemFailed_replacesItWithANewItemForTheSameURL() async {
        let (subject, item) = makeLoadingPlayer()

        item.simulate(status: .failed)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
        XCTAssertEqual(subject.playCount, 1)
    }

    func test_itemFailedWithARecoverableError_replacesItWithANewItem() async {
        let (subject, item) = makeFailablePlayer()

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1004))

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
    }

    func test_itemFailedWithATerminalError_isNotLoadedAgain() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await wait(for: 0.3)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
        XCTAssertEqual(gaveUp.value, 1)
    }

    func test_itemFailedWithATerminalError_afterAnUnknownHang_cancelsThePendingReload() async {
        let (subject, item) = makeFailablePlayer(loadTimeout: 0.2)

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await wait(for: 0.5)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_itemFailedWithoutAnError_replacesItWithANewItem() async {
        let (subject, item) = makeLoadingPlayer()

        item.simulate(status: .failed)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
    }

    func test_failedToPlayToEnd_withATerminalError_givesUpOnce() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(of: item, error: NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -16190)]
        ))
        postFailedToPlayToEnd(of: item, error: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await wait(for: 0.3)
        XCTAssertEqual(gaveUp.value, 1)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_failedToPlayToEnd_withARecoverableError_doesNotGiveUp() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(of: item, error: NSError(domain: NSURLErrorDomain, code: -1005))
        await wait(for: 0.3)

        XCTAssertEqual(gaveUp.value, 0)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_failedToPlayToEnd_ofAnotherItem_doesNotGiveUp() async {
        let (subject, _) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(
            of: AVPlayerItem(url: url),
            error: NSError(domain: "CoreMediaErrorDomain", code: -16190)
        )
        await wait(for: 0.3)

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_withATerminalError_whileLoading_givesUpOnce() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        item.log(domain: "CoreMediaErrorDomain", code: -12887)
        item.log(domain: "CoreMediaErrorDomain", code: -12887)

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await wait(for: 0.3)
        XCTAssertEqual(gaveUp.value, 1)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_errorLogEntry_withARecoverableError_doesNotGiveUp() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        item.log(domain: NSURLErrorDomain, code: -1005)
        await wait(for: 0.3)

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_afterTheItemIsReady_isIgnored() async {
        let (subject, item) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }
        item.simulate(status: .readyToPlay)

        item.log(domain: "CoreMediaErrorDomain", code: -12660)
        await wait(for: 0.3)

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_ofAnotherItem_isIgnored() async {
        let (subject, _) = makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        FailableHLSPlayerItem(url: url).log(domain: "CoreMediaErrorDomain", code: -12887)
        await wait(for: 0.3)

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_loadTimeout_withATerminalErrorInTheLog_givesUpInsteadOfLoadingAgain() async {
        let (subject, item) = makeFailablePlayer(loadTimeout: 0.2)
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }
        // The log has the error, and the notification did not reach the
        // player.
        item.errorLogEvents = [MockHLSErrorLogEvent.make(domain: "CoreMediaErrorDomain", code: -12887)]

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_loadTimeout_withARecoverableErrorInTheLog_loadsTheStreamAgain() async {
        let (subject, item) = makeFailablePlayer(loadTimeout: 0.1)
        item.errorLogEvents = [MockHLSErrorLogEvent.make(domain: NSURLErrorDomain, code: -1005)]

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
    }

    // MARK: - the watchdog fetches the playlist

    func test_loadTimeout_withAnEmptyPlaylist_givesUpWithItsCode() async {
        let (subject, _) = makeFailablePlayer(loadTimeout: 0.1)
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        let codes = Codes()
        subject.onFailure = { codes.append($0) }

        await fulfillment("The player did not give up.") { codes.values == ["PARSING_MANIFEST_MALFORMED"] }
        await wait(for: 0.3)
        XCTAssertEqual(codes.values, ["PARSING_MANIFEST_MALFORMED"])
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
        XCTAssertEqual(StubHLSPlaylistProtocol.requests, [url])
    }

    func test_loadTimeout_withAPlaylist_loadsTheStreamAgain() async {
        StubHLSPlaylistProtocol.body = Data("#EXTM3U\n".utf8)
        let (subject, _) = makeFailablePlayer(loadTimeout: 0.1)
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        let codes = Codes()
        subject.onFailure = { codes.append($0) }

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        XCTAssertTrue(codes.values.isEmpty)
    }

    func test_loadTimeout_withAnErrorStatus_loadsTheStreamAgain() async {
        StubHLSPlaylistProtocol.statusCode = 503
        let (subject, _) = makeFailablePlayer(loadTimeout: 0.1)
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
    }

    func test_itemFailed_withARecoverableError_doesNotFetchThePlaylist() async {
        let (subject, item) = makeFailablePlayer()
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1004))

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
        XCTAssertTrue(StubHLSPlaylistProtocol.requests.isEmpty)
    }

    func test_loadTimeout_whileThePlaylistLoads_thenTheItemIsReady_cancelsTheFetch() async {
        StubHLSPlaylistProtocol.hangs = true
        let (subject, item) = makeFailablePlayer(loadTimeout: 0.1)
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        let codes = Codes()
        subject.onFailure = { codes.append($0) }
        await fulfillment("The playlist was not fetched.") { !StubHLSPlaylistProtocol.requests.isEmpty }

        item.simulate(status: .readyToPlay)

        await fulfillment("The fetch was not cancelled.") { StubHLSPlaylistProtocol.stopCount == 1 }
        XCTAssertTrue(codes.values.isEmpty)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_invalidate_whileThePlaylistLoads_cancelsTheFetch() async {
        StubHLSPlaylistProtocol.hangs = true
        let (subject, _) = makeFailablePlayer(loadTimeout: 0.1)
        subject.playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        await fulfillment("The playlist was not fetched.") { !StubHLSPlaylistProtocol.requests.isEmpty }

        subject.invalidate()

        await fulfillment("The fetch was not cancelled.") { StubHLSPlaylistProtocol.stopCount == 1 }
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_itemUnknownAfterTheTimeout_replacesItWithANewItemForTheSameURL() async {
        let (subject, _) = makeLoadingPlayer(loadTimeout: 0.05)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        // The new item stays unknown too, so it is loaded again until the
        // player gives up. Every attempt uses the same URL.
        subject.invalidate()
        XCTAssertTrue(subject.reloadedURLs.dropLast().allSatisfy { $0 == self.url })
        XCTAssertGreaterThanOrEqual(subject.playCount, 1)
    }

    func test_itemReadyToPlayBeforeTheTimeout_isNotReplaced() async {
        let (subject, item) = makeLoadingPlayer(loadTimeout: 0.2)

        item.simulate(status: .readyToPlay)

        await wait(for: 0.5)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_invalidateBeforeTheTimeout_doesNotReplaceTheItem() async {
        let (subject, _) = makeLoadingPlayer(loadTimeout: 0.2)

        subject.invalidate()

        await wait(for: 0.5)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_playerPausedByUser_itemUnknownAfterTheTimeout_isReloadedButNotPlayed() async {
        let (subject, _) = makeLoadingPlayer(loadTimeout: 0.2)
        postRateChange(of: subject, rate: 0, reason: .setRateCalled)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        subject.invalidate()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_itemReplacedByAnotherURLBeforeTheTimeout_doesNotLoadTheOldURLAgain() async {
        let (subject, _) = makeLoadingPlayer(loadTimeout: 0.2)
        let other = MockHLSPlayerItem(url: URL(string: "https://example.com/other.m3u8")!)
        subject.replaceCurrentItem(with: other)
        other.simulate(status: .readyToPlay)

        await wait(for: 0.5)

        XCTAssertFalse(subject.reloadedURLs.contains(url))
        XCTAssertEqual(subject.reloadedURLs.count, 1)
    }

    func test_itemFailedRepeatedly_givesUpAfterTenReloads() async {
        let (subject, items) = makeFailingPlayer()

        await failLatestItem(of: subject, items: items, times: 12)

        XCTAssertEqual(subject.reloadedURLs.count, 10)
    }

    func test_itemFailedRepeatedly_tellsOnceThatItGaveUp() async {
        let (subject, items) = makeFailingPlayer()
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }

        await failLatestItem(of: subject, items: items, times: 9)
        XCTAssertEqual(gaveUp.value, 0)
        await failLatestItem(of: subject, items: items, times: 4)

        XCTAssertEqual(gaveUp.value, 1)
    }

    func test_lastItemRecoversBeforeItsReload_doesNotGiveUp() async {
        let (subject, items) = makeFailingPlayer()
        subject.initialReloadDelay = 0.2
        subject.maxReloadDelay = 0.2
        let gaveUp = Counter(0)
        subject.onFailure = { _ in gaveUp.increment() }
        for count in 1...10 {
            items.items.last?.simulate(status: .failed)
            await fulfilmentInMainActor("Reload \(count) did not happen.") {
                items.items.count == count + 1
            }
        }

        // The tenth reload is used. The next failure waits for its delay.
        items.items.last?.simulate(status: .failed)
        items.items.last?.simulate(status: .readyToPlay)
        await wait(for: 0.5)

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_itemReadyToPlay_resetsTheReloadCount() async {
        let (subject, items) = makeFailingPlayer()
        await failLatestItem(of: subject, items: items, times: 10)
        XCTAssertEqual(subject.reloadedURLs.count, 10)

        items.items.last?.simulate(status: .readyToPlay)
        await failLatestItem(of: subject, items: items, times: 1)

        XCTAssertEqual(subject.reloadedURLs.count, 11)
    }

    // MARK: - Private Helpers

    private func makeObservedPlayer() -> MockHLSPlayer {
        mockAppState.makeShared()
        let player = MockHLSPlayer()
        player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return player
    }

    /// A player that loads a stream that never plays. The timings are short.
    private func makeLoadingPlayer(
        loadTimeout: TimeInterval = 60
    ) -> (MockHLSPlayer, MockHLSPlayerItem) {
        mockAppState.makeShared()
        let item = MockHLSPlayerItem(url: url)
        let player = MockHLSPlayer()
        player.stubbedItem = item
        player.loadTimeout = loadTimeout
        player.initialReloadDelay = 0.05
        player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return (player, item)
    }

    /// A player that loads a stream that fails with an error the test gives.
    private func makeFailablePlayer(
        loadTimeout: TimeInterval = 60
    ) -> (MockHLSPlayer, FailableHLSPlayerItem) {
        mockAppState.makeShared()
        let item = FailableHLSPlayerItem(url: url)
        let player = MockHLSPlayer()
        player.stubbedItem = item
        player.loadTimeout = loadTimeout
        player.initialReloadDelay = 0.05
        player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return (player, item)
    }

    private func postFailedToPlayToEnd(of item: AVPlayerItem, error: Error) {
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error]
        )
    }

    /// A player whose reloads create items that the test can fail.
    private func makeFailingPlayer() -> (MockHLSPlayer, ItemBox) {
        mockAppState.makeShared()
        let items = ItemBox()
        let first = MockHLSPlayerItem(url: url)
        items.items.append(first)
        let player = MockHLSPlayer()
        player.stubbedItem = first
        player.initialReloadDelay = 0.01
        player.maxReloadDelay = 0.01
        player.makeItem = { [items] url in
            let item = MockHLSPlayerItem(url: url)
            items.items.append(item)
            return item
        }
        player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return (player, items)
    }

    /// Fails the latest item and gives the player time to replace it.
    private func failLatestItem(of _: MockHLSPlayer, items: ItemBox, times: Int) async {
        for _ in 0..<times {
            items.items.last?.simulate(status: .failed)
            await wait(for: 0.1)
        }
    }

    private func postRateChange(
        of player: MockHLSPlayer,
        rate: Float,
        reason: AVPlayer.RateDidChangeReason
    ) {
        player.stubbedRate = rate
        NotificationCenter.default.post(
            name: AVPlayer.rateDidChangeNotification,
            object: player,
            userInfo: [AVPlayer.rateDidChangeReasonKey: reason.rawValue]
        )
    }

    private func postInterruption(
        _ type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions
    ) {
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: type.rawValue,
                AVAudioSessionInterruptionOptionKey: options.rawValue
            ]
        )
    }

    private func seconds(_ value: Double) -> CMTime {
        CMTime(seconds: value, preferredTimescale: 600)
    }

    /// A player that plays a live stream, 94 s into a window of 10 to 100 s.
    /// The live edge target is 94 s, with the recommended offset of 6 s.
    private func makeLivePlayer() -> SeekRecordingHLSPlayer {
        mockAppState.makeShared()
        let subject = makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.play()
        subject.stubbedCurrentTime = seconds(94)
        subject.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return subject
    }

    private func makeSubject(
        ranges: [CMTimeRange],
        offset: CMTime
    ) -> SeekRecordingHLSPlayer {
        let item = MockHLSPlayerItem(url: url)
        item.ranges = ranges
        item.liveOffset = offset
        return SeekRecordingHLSPlayer(playerItem: item)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int
    init(_ count: Int) { self.count = count }
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class Codes: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String?] = []
    var values: [String?] { lock.withLock { codes } }
    func append(_ code: String?) { lock.withLock { codes.append(code) } }
}

private final class ItemBox: @unchecked Sendable {
    nonisolated(unsafe) var items: [MockHLSPlayerItem] = []
}

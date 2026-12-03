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

    func test_play_seeksBehindTheEndByTheRecommendedOffset() async {
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )

        await subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_play_whileAlreadyPlaying_doesNotSeek() async {
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        await subject.play()
        let seeks = subject.seekTimes.count

        await subject.play()

        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_play_offsetLargerThanTheRange_clampsToTheStart() async {
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(20))],
            offset: seconds(100)
        )

        await subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 10)
    }

    func test_play_invalidOffset_seeksToTheEnd() async {
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(0), duration: seconds(50))],
            offset: .invalid
        )

        await subject.play()

        XCTAssertEqual(subject.seekTimes.last?.seconds, 50)
    }

    func test_play_withoutAUsableRange_doesNotSeekAndPlays() async {
        let subject = await makeSubject(ranges: [.invalid], offset: seconds(6))

        await subject.play()

        XCTAssertTrue(subject.seekTimes.isEmpty)
        XCTAssertEqual(subject.rate, 1)
    }

    func test_play_withoutAnItem_doesNotSeek() async {
        let subject = HLSPlayerHarness()

        await subject.play()

        XCTAssertTrue(subject.seekTimes.isEmpty)
    }

    // MARK: - stay at the live edge

    func test_stallRecovery_behindTheLiveEdge_seeksToTheLiveEdge() async {
        let subject = await makeLivePlayer()
        subject.simulate(.playing)
        await subject.settle()
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)

        await fulfillment("The player did not seek.") { subject.seekTimes.count == seeks + 1 }
        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
    }

    func test_stallRecovery_nearTheLiveEdge_doesNotSeek() async {
        let subject = await makeLivePlayer()
        subject.simulate(.playing)
        await subject.settle()
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(90)
        subject.simulate(.playing)

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_firstPlay_behindTheLiveEdge_doesNotSeekAgain() async {
        let subject = await makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(20)

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.simulate(.playing)

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_stallRecovery_afterTheSeek_doesNotSeekAgain() async {
        let subject = await makeLivePlayer()
        subject.simulate(.playing)
        await subject.settle()
        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)
        await fulfillment("The player did not seek.") { subject.seekTimes.count == 2 }

        // The seek stalls the player, and it lands at the target.
        subject.stubbedCurrentTime = seconds(94)
        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.simulate(.playing)

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, 2)
    }

    func test_stallRecovery_playerPausedByUser_doesNotSeek() async {
        let subject = await makeLivePlayer()
        subject.simulate(.playing)
        await subject.settle()
        await subject.pause()
        let seeks = subject.seekTimes.count

        subject.simulate(.waitingToPlayAtSpecifiedRate)
        subject.stubbedCurrentTime = seconds(20)
        subject.simulate(.playing)

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    func test_appBecomesActive_playingBehindTheLiveEdge_seeksToTheLiveEdge() async {
        let subject = await makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(20)

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not seek.") { subject.seekTimes.count == seeks + 1 }
        XCTAssertEqual(subject.seekTimes.last?.seconds, 94)
    }

    func test_appBecomesActive_playingNearTheLiveEdge_doesNotSeek() async {
        let subject = await makeLivePlayer()
        let seeks = subject.seekTimes.count
        subject.stubbedCurrentTime = seconds(92)

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, seeks)
    }

    // MARK: - resume after the system pauses the player

    func test_appBecomesActive_playerNotPausedByUser_resumes() async {
        let subject = await makeObservedPlayer()

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_appBecomesActive_playerPlaying_doesNotResume() async {
        let subject = await makeObservedPlayer()
        subject.rate = 1

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_playerPausedFromOutside_appBecomesActive_staysPaused() async {
        let subject = await makeObservedPlayer()

        await postRateChange(of: subject, rate: 0, reason: .setRateCalled)
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_userPlay_thenTheSystemPausesBeforeTheNotificationIsHandled_staysAUserPlay() async {
        let subject = await makeObservedPlayer()

        // The user plays. The system pauses before the main thread handles
        // the notification, so a late read of the rate sees a pause.
        await postRateChange(of: subject, rate: 1, reason: .setRateCalled)
        subject.rate = 0
        await subject.settle()
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_playerResumedFromOutsideAfterPausing_appBecomesActive_resumes() async {
        let subject = await makeObservedPlayer()
        // The player reads its rate when it handles the notification on the
        // main thread, so let each one run.
        await postRateChange(of: subject, rate: 0, reason: .setRateCalled)
        await subject.settle()
        await postRateChange(of: subject, rate: 1, reason: .setRateCalled)
        await subject.settle()
        subject.rate = 0

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_playerPausedByInterruption_interruptionEnded_resumes() async {
        let subject = await makeObservedPlayer()

        await postRateChange(of: subject, rate: 0, reason: .audioSessionInterrupted)
        postInterruption(.ended, options: .shouldResume)

        await fulfillment("The player did not resume.") { subject.playCount == 1 }
    }

    func test_interruptionEnded_withoutShouldResume_doesNotResume() async {
        let subject = await makeObservedPlayer()

        postInterruption(.ended, options: [])

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_interruptionBegan_doesNotResume() async {
        let subject = await makeObservedPlayer()

        postInterruption(.began, options: .shouldResume)

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_pause_appBecomesActive_staysPaused() async {
        mockAppState.makeShared()
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        subject.player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        await subject.play()
        await subject.pause()
        let seeks = subject.seekTimes.count

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.seekTimes.count, seeks)
        XCTAssertEqual(subject.rate, 0)
    }

    func test_rateChangeFromABackgroundThread_isHandledOnTheMainThread() async {
        let subject = await makeObservedPlayer()
        subject.rate = 0

        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                subject.backend.userPauses.send(true)
                continuation.resume()
            }
        }
        await subject.settle()
        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    // MARK: - isPausedByUser

    func test_isPausedByUser_pausedAndResumedFromOutside_followsWithoutPausingAgain() async {
        let subject = await makeObservedPlayer()
        let paused = PauseRecorder(subject.player.isPausedByUser)
        await subject.settle()

        subject.backend.userPauses.send(true)
        await fulfillment { paused.last == true }
        subject.backend.userPauses.send(false)
        await fulfillment { paused.last == false }

        await subject.settle()
        XCTAssertEqual(subject.pauseCount, 0)
    }

    func test_isPausedByUser_streamPlaysToItsEnd_staysFalse() async {
        let subject = await makeObservedPlayer()
        let paused = PauseRecorder(subject.player.isPausedByUser)
        await subject.settle()

        // The rate falls to 0 while the item stays, like at the end of a stream.
        subject.rate = 1
        subject.rate = 0
        await subject.settle()

        XCTAssertFalse(paused.values.contains(true))
    }

    func test_isPausedByUser_invalidatedPlayer_staysFalse() async {
        let subject = await makeObservedPlayer()
        let paused = PauseRecorder(subject.player.isPausedByUser)
        await subject.settle()

        await subject.invalidate()

        XCTAssertFalse(paused.values.contains(true))
    }

    // MARK: - audio output

    func test_audioOutputOff_mutesThePlayerAndOnAgainUnmutesIt() async {
        let subject = await makeObservedPlayer()

        audioOutputOn.send(false)
        XCTAssertTrue(subject.player.isMuted)

        audioOutputOn.send(true)
        XCTAssertFalse(subject.player.isMuted)
    }

    func test_startObserving_audioOutputOff_mutesThePlayerAtOnce() async {
        audioOutputOn.send(false)

        let subject = await makeObservedPlayer()

        XCTAssertTrue(subject.player.isMuted)
    }

    // MARK: - invalidate

    func test_invalidate_stopsAndEmptiesThePlayer() async {
        let subject = await makeObservedPlayer()

        await subject.invalidate()

        XCTAssertEqual(subject.pauseCount, 1)
        XCTAssertEqual(subject.replacedItems.count, 1)
        XCTAssertNil(subject.replacedItems.first ?? nil)
    }

    func test_invalidate_thenAppBecomesActive_doesNotResume() async {
        let subject = await makeObservedPlayer()
        await subject.invalidate()

        mockAppState.stubbedState = .background
        mockAppState.stubbedState = .foreground

        await subject.settle()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_invalidate_thenAudioOutputChanges_doesNotMute() async {
        let subject = await makeObservedPlayer()
        await subject.invalidate()

        audioOutputOn.send(false)

        XCTAssertFalse(subject.player.isMuted)
    }

    // MARK: - load a stream that does not load

    func test_itemFailed_replacesItWithANewItemForTheSameURL() async {
        let (subject, item) = await makeLoadingPlayer()

        item.simulate(status: .failed)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
        XCTAssertEqual(subject.playCount, 1)
    }

    func test_itemFailedWithARecoverableError_replacesItWithANewItem() async {
        let (subject, item) = await makeFailablePlayer()

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1004))

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
    }

    func test_itemFailedWithATerminalError_isNotLoadedAgain() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await subject.settle()
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
        XCTAssertEqual(gaveUp.value, 1)
    }

    func test_itemFailedWithATerminalError_afterAnUnknownHang_cancelsThePendingReload() async {
        let (subject, item) = await makeFailablePlayer(loadTimeout: 0.2)

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await subject.settle()
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_itemFailedWithoutAnError_replacesItWithANewItem() async {
        let (subject, item) = await makeLoadingPlayer()

        item.simulate(status: .failed)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
    }

    func test_failedToPlayToEnd_withATerminalError_givesUpOnce() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(of: item, error: NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -16190)]
        ))
        postFailedToPlayToEnd(of: item, error: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await subject.settle()
        XCTAssertEqual(gaveUp.value, 1)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_failedToPlayToEnd_withARecoverableError_doesNotGiveUp() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(of: item, error: NSError(domain: NSURLErrorDomain, code: -1005))
        await subject.settle()

        XCTAssertEqual(gaveUp.value, 0)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_failedToPlayToEnd_ofAnotherItem_doesNotGiveUp() async {
        let (subject, _) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        postFailedToPlayToEnd(
            of: AVPlayerItem(url: url),
            error: NSError(domain: "CoreMediaErrorDomain", code: -16190)
        )
        await subject.settle()

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_withATerminalError_whileLoading_givesUpOnce() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        item.log(domain: "CoreMediaErrorDomain", code: -12887)
        item.log(domain: "CoreMediaErrorDomain", code: -12887)

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        await subject.settle()
        XCTAssertEqual(gaveUp.value, 1)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_errorLogEntry_withARecoverableError_doesNotGiveUp() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        item.log(domain: NSURLErrorDomain, code: -1005)
        await subject.settle()

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_afterTheItemIsReady_isIgnored() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }
        item.simulate(status: .readyToPlay)

        item.log(domain: "CoreMediaErrorDomain", code: -12660)
        await subject.settle()

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_errorLogEntry_ofAnotherItem_isIgnored() async {
        let (subject, _) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        FailableHLSPlayerItem(url: url).log(domain: "CoreMediaErrorDomain", code: -12887)
        await subject.settle()

        XCTAssertEqual(gaveUp.value, 0)
    }

    func test_loadTimeout_withATerminalErrorInTheLog_givesUpInsteadOfLoadingAgain() async {
        let (subject, item) = await makeFailablePlayer(loadTimeout: 0.2)
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }
        // The log has the error, and the notification did not reach the
        // player.
        item.errorLogEvents = [MockHLSErrorLogEvent.make(domain: "CoreMediaErrorDomain", code: -12887)]

        await fulfillment("The player did not give up.") { gaveUp.value == 1 }
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_loadTimeout_withARecoverableErrorInTheLog_loadsTheStreamAgain() async {
        let (subject, item) = await makeFailablePlayer(loadTimeout: 0.1)
        item.errorLogEvents = [MockHLSErrorLogEvent.make(domain: NSURLErrorDomain, code: -1005)]

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
    }

    // MARK: - playback state

    func test_state_whileWaitingBeforeTheFirstPlay_isLoading() async {
        let (subject, _) = await makeLoadingPlayer()

        subject.simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)

        await fulfillment("The state is not loading.") { subject.player.store.state.playbackState == .loading }
    }

    func test_state_pausedBeforeTheFirstPlay_isLoading() async {
        let (subject, _) = await makeLoadingPlayer()

        await fulfillment("The state is not loading.") { subject.player.store.state.playbackState == .loading }
    }

    func test_state_pausedByTheUserBeforeTheFirstPlay_isPaused() async {
        let subject = await makeLivePlayer()
        await subject.pause()

        subject.simulate(.paused)

        await fulfillment("The state is not paused.") { subject.player.store.state.playbackState == .paused }
    }

    func test_state_whilePlaying_isPlaying() async {
        let (subject, _) = await makeLoadingPlayer()

        subject.simulate(.playing)

        await fulfillment("The state is not playing.") { subject.player.store.state.playbackState == .playing }
    }

    func test_state_whileWaitingAfterThePlay_isBuffering() async {
        let (subject, _) = await makeLoadingPlayer()
        subject.simulate(.playing)

        subject.simulate(.waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls)

        await fulfillment("The state is not buffering.") { subject.player.store.state.playbackState == .buffering }
    }

    func test_state_withoutAnItemAfterThePlay_keepsItsValue() async {
        let (subject, _) = await makeLoadingPlayer()
        subject.simulate(.playing)
        await fulfillment("The state is not playing.") { subject.player.store.state.playbackState == .playing }

        subject.simulate(.waitingToPlayAtSpecifiedRate, reason: .noItemToPlay)
        await wait(for: 0.2)

        XCTAssertEqual(subject.player.store.state.playbackState, .playing)
    }

    func test_state_pausedAfterThePlay_isPaused() async {
        let (subject, _) = await makeLoadingPlayer()
        subject.simulate(.playing)

        subject.simulate(.paused)

        await fulfillment("The state is not paused.") { subject.player.store.state.playbackState == .paused }
    }

    func test_state_afterTheItemPlayedToItsEnd_isEnded_untilItPlaysAgain() async {
        let (subject, item) = await makeLoadingPlayer()
        subject.simulate(.playing)

        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
        await fulfillment("The state is not ended.") { subject.player.store.state.playbackState == .ended }
        // The player pauses at the end.
        subject.simulate(.paused)
        await wait(for: 0.2)
        XCTAssertEqual(subject.player.store.state.playbackState, .ended)
        subject.simulate(.playing)

        await fulfillment("The state is not playing.") { subject.player.store.state.playbackState == .playing }
    }

    func test_state_whenAnotherItemPlayedToItsEnd_isNotEnded() async {
        let (subject, _) = await makeLoadingPlayer()
        subject.simulate(.playing)

        NotificationCenter.default.post(
            name: .AVPlayerItemDidPlayToEndTime,
            object: AVPlayerItem(url: url)
        )
        await wait(for: 0.2)

        XCTAssertEqual(subject.player.store.state.playbackState, .playing)
    }

    func test_state_aroundTheLiveEdgeSeek_isSeeking() async {
        let subject = await makeLivePlayer()
        let states = StateRecorder(subject.player.playbackState)

        // A stopped player seeks when it plays.
        await subject.pause()
        await subject.play()

        await fulfillment("The state was not seeking.") { states.values.contains(.seeking) }
        await fulfillment("The state stayed seeking.") { subject.player.store.state.playbackState != .seeking }
    }

    func test_state_withTwoLiveEdgeSeeks_isSeekingUntilTheLastEnds() async {
        let subject = await makeLivePlayer()
        await fulfillment("The state stayed seeking.") { subject.player.store.state.playbackState != .seeking }
        subject.holdsSeeks = true
        // A stopped player seeks when it plays.
        await subject.pause()
        await subject.play()
        await subject.pause()
        await subject.play()
        await fulfillment("The state was not seeking.") { subject.player.store.state.playbackState == .seeking }

        subject.backend.finishOldestSeek()
        await subject.settle()
        XCTAssertEqual(subject.player.store.state.playbackState, .seeking)

        subject.backend.finishOldestSeek()
        await fulfillment("The state stayed seeking.") { subject.player.store.state.playbackState != .seeking }
    }

    func test_state_afterTheSeekOfAnEndedStream_isEnded() async {
        let subject = await makeLivePlayer()
        await fulfillment("The state stayed seeking.") { subject.player.store.state.playbackState != .seeking }
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: subject.currentItem)
        await fulfillment("The state was not ended.") { subject.player.store.state.playbackState == .ended }
        subject.holdsSeeks = true
        await subject.pause()
        await subject.play()
        await fulfillment("The state was not seeking.") { subject.player.store.state.playbackState == .seeking }

        subject.backend.finishOldestSeek()

        await fulfillment("The state was not ended.") { subject.player.store.state.playbackState == .ended }
    }

    func test_state_whenTheAppSeeks_isNotSeeking() async {
        let subject = await makeLivePlayer()
        // The state of the first play settles.
        await fulfillment("The state stayed seeking.") { subject.player.store.state.playbackState != .seeking }
        let states = StateRecorder(subject.player.playbackState)

        subject.player.seek(to: seconds(20)) { _ in }
        await wait(for: 0.2)

        XCTAssertFalse(states.values.contains(.seeking))
    }

    // MARK: - playback error

    func test_error_ofAFailedItem_thatReloadingCannotFix_hasTheReasonAndBothCodes() async {
        let (subject, item) = await makeFailablePlayer()
        let codes = Codes()
        subject.player.onFailure = { codes.append($0) }

        item.fail(with: NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -16190)]
        ))

        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }
        let error = subject.player.store.state.playbackError
        XCTAssertEqual(error?.code, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(error?.nativeCode, "CoreMediaErrorDomain -16190")
        XCTAssertEqual(error?.reason, .source)
        XCTAssertEqual(codes.all, [error])
    }

    func test_error_ofPlaybackThatFailedToPlayToTheEnd_hasTheCodes() async {
        let (subject, item) = await makeFailablePlayer()

        postFailedToPlayToEnd(of: item, error: NSError(domain: "CoreMediaErrorDomain", code: -12971))

        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }
        XCTAssertEqual(subject.player.store.state.playbackError?.code, "PARSING_CONTAINER_MALFORMED")
        XCTAssertEqual(subject.player.store.state.playbackError?.nativeCode, "CoreMediaErrorDomain -12971")
    }

    func test_error_ofALoggedFailure_hasTheCodes() async {
        let (subject, item) = await makeFailablePlayer()

        item.log(domain: "CoreMediaErrorDomain", code: -12887)

        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }
        XCTAssertEqual(subject.player.store.state.playbackError?.code, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(subject.player.store.state.playbackError?.nativeCode, "CoreMediaErrorDomain -12887")
    }

    func test_error_ofAnEmptyPlaylist_hasNoNativeCode() async {
        let (subject, _) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )

        await fulfillment("The error was not set.") {
            subject.player.store.state.playbackError == HLSPlaybackError(code: "PARSING_MANIFEST_MALFORMED")
        }
    }

    func test_error_afterTenFailedAttemptsWithoutAnError_isALoadTimeout() async {
        let (subject, items) = await makeFailingPlayer()

        await failLatestItem(of: subject, items: items, times: 12)

        XCTAssertEqual(subject.player.store.state.playbackError, HLSPlaybackError(code: "LOAD_TIMEOUT"))
        XCTAssertEqual(subject.player.store.state.playbackError?.reason, .network)
    }

    func test_error_afterTenFailedAttempts_isTheLastRecordedFailure() async {
        let (subject, items) = await makeFailingPlayer()

        await failLatestItem(
            of: subject,
            items: items,
            times: 12,
            error: NSError(domain: NSURLErrorDomain, code: -1005)
        )

        XCTAssertEqual(subject.player.store.state.playbackError?.code, "IO_NETWORK_CONNECTION_FAILED")
        XCTAssertEqual(subject.player.store.state.playbackError?.nativeCode, "NSURLErrorDomain -1005")
    }

    func test_error_isClearedWhenThePlayerPlays() async {
        let (subject, item) = await makeFailablePlayer()
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))
        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }

        subject.simulate(.playing)

        await fulfillment("The error was not cleared.") { subject.player.store.state.playbackError == nil }
    }

    func test_error_afterTheStreamRecovered_aNewFailurePublishesTheError() async {
        let (subject, item) = await makeFailablePlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))
        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }
        subject.simulate(.playing)
        await fulfillment("The error was not cleared.") { subject.player.store.state.playbackError == nil }

        postFailedToPlayToEnd(of: item, error: NSError(domain: "CoreMediaErrorDomain", code: -12971))

        await fulfillment("The error was not set again.") {
            subject.player.store.state.playbackError?.code == "PARSING_CONTAINER_MALFORMED"
        }
        // The callback stays once-only.
        XCTAssertEqual(gaveUp.value, 1)
    }

    func test_error_afterThePlay_clearsTheState() async {
        let (subject, item) = await makeFailablePlayer()
        subject.simulate(.playing)
        await fulfillment("The state is not playing.") { subject.player.store.state.playbackState == .playing }

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The state was not cleared.") { subject.player.store.state.playbackState == nil }
    }

    func test_error_pausedOrWaitingUpdates_doNotSetTheState() async {
        let (subject, item) = await makeFailablePlayer()
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))
        await fulfillment("The error was not set.") { subject.player.store.state.playbackError != nil }

        subject.simulate(.paused)
        subject.simulate(.waitingToPlayAtSpecifiedRate)
        await subject.settle()

        XCTAssertNil(subject.player.store.state.playbackState)
        XCTAssertNotNil(subject.player.store.state.playbackError)
    }

    func test_error_ofARecoverableFailure_isNotSet() async {
        let (subject, item) = await makeFailablePlayer()

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1005))
        await wait(for: 0.3)

        XCTAssertNil(subject.player.store.state.playbackError)
    }

    // MARK: - the watchdog fetches the playlist

    func test_loadTimeout_withAnEmptyPlaylist_givesUpWithItsCode() async {
        let (subject, _) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )
        let codes = Codes()
        subject.player.onFailure = { codes.append($0) }

        await fulfillment("The player did not give up.") { codes.values == ["PARSING_MANIFEST_MALFORMED"] }
        await subject.settle()
        XCTAssertEqual(codes.values, ["PARSING_MANIFEST_MALFORMED"])
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
        XCTAssertEqual(StubHLSPlaylistProtocol.requests, [url])
    }

    func test_loadTimeout_withAPlaylist_loadsTheStreamAgain() async {
        StubHLSPlaylistProtocol.body = Data("#EXTM3U\n".utf8)
        let (subject, _) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )
        let codes = Codes()
        subject.player.onFailure = { codes.append($0) }

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        XCTAssertTrue(codes.values.isEmpty)
    }

    func test_loadTimeout_withAnErrorStatus_loadsTheStreamAgain() async {
        StubHLSPlaylistProtocol.statusCode = 503
        let (subject, _) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
    }

    func test_itemFailed_withARecoverableError_doesNotFetchThePlaylist() async {
        let (
            subject,
            item
        ) =
            await makeFailablePlayer(playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession()))

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1004))

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs == [self.url] }
        XCTAssertTrue(StubHLSPlaylistProtocol.requests.isEmpty)
    }

    func test_loadTimeout_whileThePlaylistLoads_thenTheItemIsReady_cancelsTheFetch() async {
        StubHLSPlaylistProtocol.hangs = true
        let (subject, item) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )
        let codes = Codes()
        subject.player.onFailure = { codes.append($0) }
        await fulfillment("The playlist was not fetched.") { !StubHLSPlaylistProtocol.requests.isEmpty }

        item.simulate(status: .readyToPlay)

        await fulfillment("The fetch was not cancelled.") { StubHLSPlaylistProtocol.stopCount == 1 }
        XCTAssertTrue(codes.values.isEmpty)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_invalidate_whileThePlaylistLoads_cancelsTheFetch() async {
        StubHLSPlaylistProtocol.hangs = true
        let (subject, _) = await makeFailablePlayer(
            loadTimeout: 0.1,
            playlistInspector: HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        )
        await fulfillment("The playlist was not fetched.") { !StubHLSPlaylistProtocol.requests.isEmpty }

        await subject.invalidate()

        await fulfillment("The fetch was not cancelled.") { StubHLSPlaylistProtocol.stopCount == 1 }
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_itemUnknownAfterTheTimeout_replacesItWithANewItemForTheSameURL() async {
        let (subject, _) = await makeLoadingPlayer(loadTimeout: 0.05)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        // The new item stays unknown too, so it is loaded again until the
        // player gives up. Every attempt uses the same URL.
        await subject.invalidate()
        XCTAssertTrue(subject.reloadedURLs.dropLast().allSatisfy { $0 == self.url })
        XCTAssertGreaterThanOrEqual(subject.playCount, 1)
    }

    func test_itemReadyToPlayBeforeTheTimeout_isNotReplaced() async {
        let (subject, item) = await makeLoadingPlayer(loadTimeout: 0.2)

        item.simulate(status: .readyToPlay)

        await wait(for: 0.5)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_invalidateBeforeTheTimeout_doesNotReplaceTheItem() async {
        let (subject, _) = await makeLoadingPlayer(loadTimeout: 0.2)

        await subject.invalidate()

        await wait(for: 0.5)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    func test_playerPausedByUser_itemUnknownAfterTheTimeout_isReloadedButNotPlayed() async {
        let (subject, _) = await makeLoadingPlayer(loadTimeout: 0.2)
        await postRateChange(of: subject, rate: 0, reason: .setRateCalled)

        await fulfilmentInMainActor("The item was not loaded again.") { subject.reloadedURLs.first == self.url }
        await subject.invalidate()
        XCTAssertEqual(subject.playCount, 0)
    }

    func test_itemReplacedByAnotherURLBeforeTheTimeout_doesNotLoadTheOldURLAgain() async {
        let (subject, _) = await makeLoadingPlayer(loadTimeout: 0.2)
        let other = MockHLSPlayerItem(url: URL(string: "https://example.com/other.m3u8")!)
        subject.backend.replaceCurrentItem(with: other)
        other.simulate(status: .readyToPlay)

        await wait(for: 0.5)

        XCTAssertFalse(subject.reloadedURLs.contains(url))
        XCTAssertEqual(subject.reloadedURLs.count, 1)
    }

    func test_itemFailedRepeatedly_givesUpAfterTenReloads() async {
        let (subject, items) = await makeFailingPlayer()

        await failLatestItem(of: subject, items: items, times: 12)

        XCTAssertEqual(subject.reloadedURLs.count, 10)
    }

    func test_itemFailedRepeatedly_tellsOnceThatItGaveUp() async {
        let (subject, items) = await makeFailingPlayer()
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }

        await failLatestItem(of: subject, items: items, times: 9)
        XCTAssertEqual(gaveUp.value, 0)
        await failLatestItem(of: subject, items: items, times: 4)

        XCTAssertEqual(gaveUp.value, 1)
    }

    func test_lastItemRecoversBeforeItsReload_doesNotGiveUp() async {
        let (subject, items) = await makeFailingPlayer(
            initialReloadDelay: 0.2,
            maxReloadDelay: 0.2
        )
        let gaveUp = Counter(0)
        subject.player.onFailure = { _ in gaveUp.increment() }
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
        let (subject, items) = await makeFailingPlayer()
        await failLatestItem(of: subject, items: items, times: 10)
        XCTAssertEqual(subject.reloadedURLs.count, 10)

        items.items.last?.simulate(status: .readyToPlay)
        await failLatestItem(of: subject, items: items, times: 1)

        XCTAssertEqual(subject.reloadedURLs.count, 11)
    }

    // MARK: - failure

    func test_failure_afterTheStreamRecovered_aFailureWithTheSameCodeTellsAgain() async {
        let (subject, item) = await makeFailablePlayer()
        let failures = Counter(0)
        subject.player.onFailure = { _ in failures.increment() }
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))
        await fulfillment("The player did not fail.") { failures.value == 1 }

        item.simulate(status: .readyToPlay)
        await fulfillment("The failure did not clear.") { subject.player.store.state.failure == nil }
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment("The second failure was not told.") { failures.value == 2 }
    }

    func test_failure_thenTheItemIsUnknownAgain_doesNotLoadTheStreamAgain() async {
        let (subject, item) = await makeFailablePlayer(loadTimeout: 0.05)
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))
        await fulfillment("The player did not fail.") { subject.player.store.state.failure != nil }

        item.simulate(status: .unknown)

        // The reload would run after the load timeout.
        await wait(for: 0.3)
        XCTAssertTrue(subject.reloadedURLs.isEmpty)
    }

    // MARK: - Private Helpers

    private func makeObservedPlayer() async -> HLSPlayerHarness {
        mockAppState.makeShared()
        let player = HLSPlayerHarness()
        player.player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        await player.settle()
        return player
    }

    /// A player that loads a stream that never plays. The timings are short.
    private func makeLoadingPlayer(
        loadTimeout: TimeInterval = 60
    ) async -> (HLSPlayerHarness, MockHLSPlayerItem) {
        let item = MockHLSPlayerItem(url: url)
        let player = await makeHarness(item: item, loadTimeout: loadTimeout)
        return (player, item)
    }

    /// A player that loads a stream that fails with an error the test gives.
    private func makeFailablePlayer(
        loadTimeout: TimeInterval = 60,
        playlistInspector: HLSPlaylistInspector = .init()
    ) async -> (HLSPlayerHarness, FailableHLSPlayerItem) {
        let item = FailableHLSPlayerItem(url: url)
        let player = await makeHarness(
            item: item,
            loadTimeout: loadTimeout,
            playlistInspector: playlistInspector
        )
        return (player, item)
    }

    private func makeHarness(
        item: AVPlayerItem,
        loadTimeout: TimeInterval = 60,
        initialReloadDelay: TimeInterval = 0.05,
        playlistInspector: HLSPlaylistInspector = .init()
    ) async -> HLSPlayerHarness {
        mockAppState.makeShared()
        let configuration = HLSPlayer.Configuration(
            loadTimeout: loadTimeout,
            initialReloadDelay: initialReloadDelay
        )
        let player = HLSPlayerHarness(
            item: item,
            configuration: configuration,
            playlistInspector: playlistInspector
        )
        player.player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        await player.settle()
        return player
    }

    private func postFailedToPlayToEnd(of item: AVPlayerItem, error: Error) {
        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error]
        )
    }

    /// A player whose reloads create items that the test can fail.
    private func makeFailingPlayer(
        initialReloadDelay: TimeInterval = 0.01,
        maxReloadDelay: TimeInterval = 0.01
    ) async -> (HLSPlayerHarness, ItemBox) {
        mockAppState.makeShared()
        let items = ItemBox()
        let first = MockHLSPlayerItem(url: url)
        items.items.append(first)
        let configuration = HLSPlayer.Configuration(
            initialReloadDelay: initialReloadDelay,
            maxReloadDelay: maxReloadDelay,
            makeItem: { [items] url in
                let item = MockHLSPlayerItem(url: url)
                items.items.append(item)
                return item
            }
        )
        let player = HLSPlayerHarness(item: first, configuration: configuration)
        player.player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        await player.settle()
        return (player, items)
    }

    /// Fails the latest item and gives the player time to replace it.
    private func failLatestItem(
        of subject: HLSPlayerHarness,
        items: ItemBox,
        times: Int,
        error: Error? = nil
    ) async {
        for _ in 0..<times {
            let failed = items.items.last
            if let error {
                failed?.fail(with: error)
            } else {
                failed?.simulate(status: .failed)
            }
            // The player loads a new item, or it fails after the last attempt.
            await fulfillment {
                items.items.last !== failed || subject.player.store.state.failure != nil
            }
        }
    }

    private func postRateChange(
        of player: HLSPlayerHarness,
        rate: Float,
        reason: AVPlayer.RateDidChangeReason
    ) async {
        player.rate = rate
        // Only a call of the app changes the pause state of the user.
        if reason == .setRateCalled { player.backend.userPauses.send(rate == 0) }
        // The effect hops to the main queue, and the store applies the state.
        await player.settle()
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
    private func makeLivePlayer() async -> HLSPlayerHarness {
        mockAppState.makeShared()
        let subject = await makeSubject(
            ranges: [CMTimeRange(start: seconds(10), duration: seconds(90))],
            offset: seconds(6)
        )
        await subject.play()
        subject.stubbedCurrentTime = seconds(94)
        subject.player.startObserving(audioOutputOn: audioOutputOn.eraseToAnyPublisher())
        return subject
    }

    private func makeSubject(
        ranges: [CMTimeRange],
        offset: CMTime
    ) async -> HLSPlayerHarness {
        let item = MockHLSPlayerItem(url: url)
        item.ranges = ranges
        item.liveOffset = offset
        mockAppState.makeShared()
        let subject = HLSPlayerHarness(item: item)
        await subject.settle()
        return subject
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int
    init(_ count: Int) { self.count = count }
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [HLSPlaybackState?] = []
    private var cancellable: AnyCancellable?
    var values: [HLSPlaybackState?] { lock.withLock { states } }

    init(_ subject: AnyPublisher<HLSPlaybackState?, Never>) {
        cancellable = subject.sink { [weak self] state in
            guard let self else { return }
            lock.withLock { self.states.append(state) }
        }
    }
}

private final class Codes: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [HLSPlaybackError] = []
    var values: [String] { lock.withLock { errors.map(\.code) } }
    var all: [HLSPlaybackError?] { lock.withLock { errors } }
    func append(_ error: HLSPlaybackError) { lock.withLock { errors.append(error) } }
}

private final class ItemBox: @unchecked Sendable {
    nonisolated(unsafe) var items: [MockHLSPlayerItem] = []
}

private final class PauseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [Bool] = []
    private var cancellable: AnyCancellable?
    var values: [Bool] { lock.withLock { states } }
    var last: Bool? { values.last }

    init(_ publisher: AnyPublisher<Bool, Never>) {
        cancellable = publisher.sink { [weak self] value in
            guard let self else { return }
            lock.withLock { self.states.append(value) }
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class HLSStateAdapter_Tests: StreamVideoTestCase, @unchecked Sendable {

    private let url = URL(string: "https://example.com/live.m3u8")!
    private let otherURL = URL(string: "https://example.com/other.m3u8")!
    private let made = MadePlayers()
    private nonisolated(unsafe) var mockAPI: MockDefaultAPIEndpoints! = .init()
    private let madeStatsPlayers = MadeStatsPlayers()
    private lazy var call: MockCall! = {
        let callController = MockCallController(defaultAPI: mockAPI)
        callController.makeStatsPlayer = { [madeStatsPlayers] in
            let player = MockAVPlayer()
            madeStatsPlayers.players.append(player)
            return player
        }
        return MockCall(.dummy(callController: callController))
    }()

    private var playerConfiguration = HLSPlayer.Configuration()
    private var playlistInspector = HLSPlaylistInspector()
    private lazy var mockAppState: MockAppStateAdapter! = .init()
    private lazy var subject: HLSStateAdapter! = .init { [made, unowned self] url in
        let player = HLSPlayerHarness(
            configuration: playerConfiguration,
            playlistInspector: playlistInspector
        )
        made.urls.append(url)
        made.players.append(player)
        return player.player
    }

    override func setUp() async throws {
        try await super.setUp()
        mockAppState.makeShared()
    }

    override func tearDown() async throws {
        mockAppState.dismante()
        mockAppState = nil
        mockAPI = nil
        subject = nil
        call = nil
        made.players = []
        made.urls = []
        madeStatsPlayers.players = []
        try await super.tearDown()
    }

    /// Waits until the players processed the commands that they received.
    private func settlePlayers() async {
        for player in made.players { await player.settle() }
    }

    // MARK: - player(for:)

    func test_player_whenTheCallPlaysHLS_createsAndStartsOnePlayer() async {
        call.state.playbackType = .hls(url)

        let player = subject.player(for: call)

        XCTAssertNotNil(player)
        XCTAssertTrue(player === made.players.first?.player)
        XCTAssertEqual(made.urls, [url])
        await settlePlayers()
        XCTAssertEqual(made.players.first?.playCount, 1)
    }

    func test_player_whenTheCallDoesNotPlayHLS_returnsNilAndCreatesNothing() async {
        let player = subject.player(for: call)

        XCTAssertNil(player)
        XCTAssertTrue(made.players.isEmpty)
    }

    func test_player_twice_returnsTheSamePlayer() async {
        call.state.playbackType = .hls(url)

        let first = subject.player(for: call)
        let second = subject.player(for: call)

        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(made.players.count, 1)
    }

    func test_player_afterThePlaylistURLChanged_returnsAPlayerForTheNewURL() async {
        call.state.playbackType = .hls(url)
        let first = subject.player(for: call)
        call.state.playbackType = .hls(otherURL)

        let second = subject.player(for: call)

        XCTAssertNotNil(second)
        XCTAssertFalse(first === second)
        XCTAssertEqual(made.urls, [url, otherURL])
        await settlePlayers()
        XCTAssertEqual(made.players[0].pauseCount, 1)
    }

    func test_playlistURLChanged_withAPlayer_swapsItWithoutARequest() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        call.state.playbackType = .hls(otherURL)

        XCTAssertEqual(made.urls, [url, otherURL])
        await settlePlayers()
        XCTAssertEqual(made.players[0].pauseCount, 1)
    }

    func test_playlistURLChanged_withoutAPlayer_createsNothing() async {
        call.state.playbackType = .hls(url)
        call.state.playbackType = .hls(otherURL)

        XCTAssertTrue(made.players.isEmpty)
    }

    // MARK: - releasePlayer

    func test_playbackTypeBecomesWebRTC_stopsThePlayerAndReturnsNil() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        call.state.playbackType = .webRTC

        await settlePlayers()
        await fulfillment { [made] in made.players.first?.pauseCount == 1 }
        await fulfillment { [made] in made.players.first?.replacedItems.count == 1 }
        XCTAssertNil(subject.player(for: call))
    }

    func test_playbackTypeBecomesWebRTCRightAfterARequest_leavesNoPlayerPlaying() async {
        call.state.playbackType = .hls(url)

        _ = subject.player(for: call)
        call.state.playbackType = .webRTC

        await settlePlayers()
        XCTAssertTrue(made.players.allSatisfy { $0.pauseCount == 1 })
    }

    func test_playbackTypeReturnsToHLS_afterTheCallLeftHLS_createsANewPlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        call.state.playbackType = .webRTC

        call.state.playbackType = .hls(url)
        let player = subject.player(for: call)

        XCTAssertEqual(made.players.count, 2)
        XCTAssertTrue(player === made.players[1].player)
        await settlePlayers()
        XCTAssertEqual(made.players[1].pauseCount, 0)
    }

    func test_releasePlayer_stopsThePlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        subject.releasePlayer()

        await settlePlayers()
        await fulfillment { [made] in made.players.first?.pauseCount == 1 }
        await fulfillment { [made] in made.players.first?.replacedItems.count == 1 }
    }

    func test_releasePlayer_withoutAPlayer_doesNothing() async {
        subject.releasePlayer()

        XCTAssertTrue(made.players.isEmpty)
    }

    func test_player_afterFree_whileTheCallPlaysHLS_neverReturnsTheFreedPlayer() async {
        call.state.playbackType = .hls(url)
        let freed = subject.player(for: call)
        subject.releasePlayer()

        let player = subject.player(for: call)

        XCTAssertFalse(freed === player)
        XCTAssertEqual(made.players.count, 2)
        XCTAssertTrue(player === made.players[1].player)
        await settlePlayers()
        XCTAssertEqual(made.players[1].pauseCount, 0)
    }

    // MARK: - the host stops and starts the live

    func test_backstageBecomesTrue_stopsThePlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        call.state.backstage = true

        await settlePlayers()
        await fulfillment { [made] in made.players.first?.pauseCount == 1 }
        await fulfillment { [made] in made.players.first?.replacedItems.count == 1 }
    }

    func test_player_whileTheCallIsBackstage_returnsNilAndCreatesNothing() async {
        call.state.playbackType = .hls(url)
        call.state.backstage = true

        let player = subject.player(for: call)

        XCTAssertNil(player)
        XCTAssertTrue(made.players.isEmpty)
    }

    func test_backstageBecomesFalse_withTheSameURL_createsANewPlayerOnTheNextRequest() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        call.state.backstage = true

        call.state.backstage = false
        let player = subject.player(for: call)

        XCTAssertEqual(made.urls, [url, url])
        XCTAssertTrue(player === made.players[1].player)
        await settlePlayers()
        XCTAssertEqual(made.players[1].pauseCount, 0)
    }

    func test_hlsBroadcastingStopped_keepsThePlayerOfTheCall() async {
        call.state.playbackType = .hls(url)
        let player = subject.player(for: call)

        call.state.updateState(from: makeHLSStoppedEvent())

        await settlePlayers()
        XCTAssertEqual(made.players.first?.pauseCount, 0)
        XCTAssertTrue(subject.player(for: call) === player)
        XCTAssertEqual(made.players.count, 1)
    }

    func test_hlsBroadcastingStarted_afterAStop_withANewURL_swapsToANewPlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        call.state.updateState(from: makeHLSStoppedEvent())

        call.state.updateState(from: makeHLSStartedEvent(otherURL))
        let player = subject.player(for: call)

        XCTAssertEqual(made.urls, [url, otherURL])
        XCTAssertTrue(player === made.players[1].player)
    }

    func test_hlsBroadcastingStarted_withANewURL_swapsThePlayerOfTheCall() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        call.state.updateState(from: makeHLSStartedEvent(otherURL))

        XCTAssertEqual(made.urls, [url, otherURL])
        await settlePlayers()
        XCTAssertEqual(made.players[0].pauseCount, 1)
    }

    // MARK: - audio output

    func test_audioOutputOff_mutesThePlayerAndOnAgainUnmutesIt() async {
        let call = await makeCallWithAudioOutputOff()
        _ = subject.player(for: call)
        XCTAssertEqual(made.players.first?.player.isMuted, true)

        call.state.update(callSettings: .init(audioOutputOn: true))
        XCTAssertEqual(made.players.first?.player.isMuted, false)

        call.state.update(callSettings: .init(audioOutputOn: false))
        XCTAssertEqual(made.players.first?.player.isMuted, true)
    }

    func test_audioOutputChange_afterFree_doesNotTouchThePlayer() async {
        let call = await makeCallWithAudioOutputOff()
        _ = subject.player(for: call)
        subject.releasePlayer()

        call.state.update(callSettings: .init(audioOutputOn: true))

        XCTAssertEqual(made.players.first?.player.isMuted, true)
    }

    // MARK: - playback state

    func test_player_publishesThePlaybackStateOfThePlayerToTheCallState() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)

        await dispatch(.didChangeTimeControl(playing))
        await dispatch(.didChangeTimeControl(buffering))

        XCTAssertEqual(call.state.hlsPlaybackState, .buffering)
    }

    func test_player_publishesThePlaybackErrorOfThePlayerToTheCallState() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        let error = HLSPlaybackError(NSError(domain: "CoreMediaErrorDomain", code: -12938))

        await dispatch(.fail(with: error))

        XCTAssertEqual(call.state.hlsPlaybackError, error)
        XCTAssertEqual(call.state.hlsPlaybackError?.reason, .source)
    }

    func test_releasePlayer_clearsThePlaybackStateAndError() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        await dispatch(.didChangeTimeControl(playing))
        await dispatch(.fail(with: HLSPlaybackError(code: "UNSPECIFIED")))

        subject.releasePlayer()

        XCTAssertNil(call.state.hlsPlaybackState)
        XCTAssertNil(call.state.hlsPlaybackError)
    }

    func test_releasePlayer_stopsFollowingThePlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        let player = made.players[0]
        subject.releasePlayer()

        try? await player.player.store.dispatch(.didChangeTimeControl(playing)).result()
        await player.settle()

        XCTAssertNil(call.state.hlsPlaybackState)
    }

    func test_playbackTypeBecomesWebRTC_clearsThePlaybackStateAndError() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        await dispatch(.didChangeTimeControl(playing))
        await dispatch(.fail(with: HLSPlaybackError(code: "UNSPECIFIED")))

        call.state.playbackType = .webRTC

        XCTAssertNil(call.state.hlsPlaybackState)
        XCTAssertNil(call.state.hlsPlaybackError)
    }

    func test_backstageBecomesTrue_clearsThePlaybackStateAndError() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        await dispatch(.didChangeTimeControl(playing))
        await dispatch(.fail(with: HLSPlaybackError(code: "UNSPECIFIED")))

        call.state.backstage = true

        XCTAssertNil(call.state.hlsPlaybackState)
        XCTAssertNil(call.state.hlsPlaybackError)
    }

    func test_playlistURLChanged_clearsTheStateOfTheOldPlayer() async {
        call.state.playbackType = .hls(url)
        _ = subject.player(for: call)
        await dispatch(.didChangeTimeControl(playing))

        call.state.playbackType = .hls(otherURL)

        XCTAssertNil(call.state.hlsPlaybackState)
    }

    func test_playerFails_publishesTheErrorAndKeepsTheStats() async {
        makeStatsCall()
        _ = subject.player(for: call)
        await wait(for: 0.2)
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        item.fail(with: NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -16190)]
        ))

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(call.state.hlsPlaybackError?.code, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(call.state.hlsPlaybackError?.nativeCode, "CoreMediaErrorDomain -16190")
    }

    // MARK: - stats

    func test_player_withStats_sendsStartedWithoutAPlay() async throws {
        makeStatsCall()

        _ = subject.player(for: call)

        await fulfillment { self.sentReports().count == 1 }
        let report = try XCTUnwrap(sentReports().first)
        XCTAssertEqual(report.type, .started)
        XCTAssertEqual(report.statsToken, "token-1")
        XCTAssertFalse(report.unifiedSessionId.isEmpty)
    }

    func test_player_withoutAStatsToken_sendsNothing() async throws {
        call.state.playbackType = .hls(url)

        _ = subject.player(for: call)
        try XCTUnwrap(madeStatsPlayers.players.first).simulate(.playing)
        subject.releasePlayer()
        await wait(for: 0.2)

        XCTAssertTrue(sentReports().isEmpty)
    }

    func test_playlistURLChanged_reportsTheNewPlaybackWithItsOwnSession() async throws {
        makeStatsCall()
        _ = subject.player(for: call)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        call.state.playbackType = .hls(otherURL)
        _ = subject.player(for: call)
        madeStatsPlayers.players[1].simulate(.playing)

        await fulfillment {
            self.sentReports().filter { $0.type == .started }.count == 2
                && self.sentReports().filter { $0.type == .ended }.count == 1
        }
        let sessions = Set(sentReports().filter { $0.type == .started }.map(\.userSessionId))
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sentReports().filter { $0.type == .ended }.count, 1)
    }

    func test_playbackTypeBecomesWebRTC_sendsEnded() async {
        makeStatsCall()
        _ = subject.player(for: call)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        call.state.playbackType = .webRTC

        await fulfillment { self.sentReports().last?.type == .ended }
    }

    func test_releasePlayer_sendsTheFinalStatsOfThePlayerItemWithEnded() async throws {
        let item = MockHLSPlayerItem(url: url)
        item.size = CGSize(width: 1280, height: 720)
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats player holds the item until the HLS player clears its
        // item. A final read after `invalidate()` finds no item.
        let statsPlayer = madeStatsPlayers.players[0]
        statsPlayer.replaceCurrentItem(with: item)
        made.players[0].backend.onReplaceCurrentItem = { [statsPlayer] in
            statsPlayer.replaceCurrentItem(with: $0)
        }
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        subject.releasePlayer()

        await fulfillment { self.sentReports().last?.type == .ended }
        let final = try XCTUnwrap(sentReports().last)
        XCTAssertEqual(final.stats?.width, 1280)
        XCTAssertEqual(final.stats?.height, 720)
    }

    func test_releasePlayer_whileTheStatsDeliveryHangs_stillStopsThePlayer() async {
        // The report never finishes in this test. A free that waits for it
        // leaves the player running, and the wait below times out.
        mockAPI.reportHLSStatsHandler = { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        makeStatsCall()
        _ = subject.player(for: call)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        subject.releasePlayer()

        await fulfillment { [made] in made.players[0].pauseCount == 1 }
    }

    func test_backstageBecomesTrue_sendsEnded() async {
        makeStatsCall()
        _ = subject.player(for: call)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        call.state.backstage = true

        await fulfillment { self.sentReports().last?.type == .ended }
    }

    func test_playerFailsBeforePlaying_thenGivesUp_sendsStartedThenEndedWithTheError() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -12642))

        made.players[0].player.onFailure?(
            HLSPlaybackError(NSError(domain: "CoreMediaErrorDomain", code: -12642))
        )

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "IO_UNSPECIFIED")
    }

    func test_playerFailsWithATerminalError_sendsStartedThenEndedWithTheErrorCode() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)

        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -16190))

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(sentReports().last?.events?.map(\.type), ["error"])
    }

    func test_playerFailsToPlayToEnd_withATerminalError_afterPlaying_sendsEndedWithTheInnermostCode() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                domain: "AVFoundationErrorDomain",
                code: -11800,
                userInfo: [NSUnderlyingErrorKey: NSError(
                    domain: "CoreMediaErrorDomain",
                    code: -16190
                )]
            )]
        )

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(sentReports().last?.events?.map(\.type), ["first_frame", "error"])
    }

    func test_playerFailsToPlayToEnd_withARecoverableError_afterPlaying_sendsNothingMore() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(
                domain: NSURLErrorDomain,
                code: -1005
            )]
        )
        await wait(for: 0.4)

        XCTAssertEqual(sentReports().map(\.type), [.started])
    }

    func test_playerLoadsAnEmptyPlaylist_withATerminalLoggedError_sendsEndedWithTheLoggedCode() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)

        // The item stays unknown, and AVFoundation only logs the error.
        item.log(domain: "CoreMediaErrorDomain", code: -12887)

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(sentReports().last?.events?.map(\.type), ["error"])
        // Only the item of the test, no reload.
        XCTAssertEqual(made.players[0].reloadedURLs.count, 1)
    }

    func test_playerLoadsForever_withARecoverableLoggedError_givesUpAfterTheAttempts_sendsEndedWithTheLoggedCode() async {
        makeStatsCall()
        playerConfiguration = .init(
            loadTimeout: 0.05,
            initialReloadDelay: 0.01,
            maxReloadDelay: 0.05
        )
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let player = made.players[0]
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        item.log(domain: NSURLErrorDomain, code: -1005)

        await fulfillment { self.sentReports().count == 2 }
        // The item of the test, and ten reloads.
        XCTAssertEqual(player.reloadedURLs.count, 11)
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "IO_NETWORK_CONNECTION_FAILED")
    }

    func test_playerLoadsAnEmptyMasterPlaylist_sendsEndedWithTheEmptyPlaylistCode() async {
        StubHLSPlaylistProtocol.reset()
        makeStatsCall()
        playerConfiguration = .init(loadTimeout: 0.05)
        playlistInspector = HLSPlaylistInspector(session: StubHLSPlaylistProtocol.makeSession())
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let player = made.players[0]

        // The item stays unknown. AVFoundation reports nothing.
        setItem(MockHLSPlayerItem(url: url))

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
        XCTAssertEqual(sentReports().last?.errorCode, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(sentReports().last?.events?.map(\.type), ["error"])
        XCTAssertEqual(sentReports().last?.events?.first?.data, ["code": .string("PARSING_MANIFEST_MALFORMED")])
        // Only the item of the test, no reload.
        XCTAssertEqual(player.reloadedURLs.count, 1)
    }

    func test_playerFailsWithARecoverableError_sendsNothingYet() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)

        item.fail(with: NSError(domain: NSURLErrorDomain, code: -1005))
        await wait(for: 0.4)

        XCTAssertEqual(sentReports().map(\.type), [.started])
    }

    func test_playerFailsBeforePlaying_thenTheCallLeavesTheLive_sendsStartedThenEndedWithTheError() async {
        makeStatsCall()
        _ = subject.player(for: call)
        // The stats observe the player once they sent `started`.
        await fulfillment { self.sentReports().count == 1 }
        let item = MockHLSPlayerItem(url: url)
        setItem(item)
        item.fail(with: NSError(domain: "CoreMediaErrorDomain", code: -12642))

        call.state.backstage = true

        await fulfillment { self.sentReports().count == 2 }
        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
        XCTAssertEqual(sentReports().last?.endReason, .error)
    }

    func test_playerGivesUp_thenTheCallLeavesTheLive_sendsOneEnded() async {
        makeStatsCall()
        _ = subject.player(for: call)
        madeStatsPlayers.players[0].simulate(.playing)
        await fulfillment { self.sentReports().count == 1 }

        made.players[0].player.onFailure?(HLSPlaybackError(code: "UNSPECIFIED"))
        call.state.backstage = true
        await wait(for: 0.3)

        XCTAssertEqual(sentReports().map(\.type), [.started, .ended])
    }

    func test_releasePlayer_withStats_mutesThePlayerAtOnce() {
        makeStatsCall()
        _ = subject.player(for: call)

        subject.releasePlayer()

        // The final stats are read before the player stops. The old player
        // must not play audio over a new one meanwhile.
        XCTAssertEqual(made.players.first?.player.isMuted, true)
    }

    // MARK: - Private Helpers

    private func makeHLSStoppedEvent() -> VideoEvent {
        .typeCallHLSBroadcastingStoppedEvent(
            .init(callCid: "livestream:1", createdAt: Date())
        )
    }

    private func makeHLSStartedEvent(_ url: URL) -> VideoEvent {
        .typeCallHLSBroadcastingStartedEvent(
            .init(
                call: .dummy(),
                callCid: "livestream:1",
                createdAt: Date(),
                hlsPlaylistUrl: url.absoluteString
            )
        )
    }

    /// A call that plays HLS, once its controller pushed the call settings.
    /// The controller pushes its own settings to the state when it is set up.
    /// Waiting for them keeps them from overwriting a value of the test.
    private func makeCallWithAudioOutputOff() async -> MockCall {
        let call = MockCall(
            .dummy(
                callController: MockCallController(
                    initialCallSettings: .init(audioOutputOn: false)
                )
            )
        )
        await fulfilmentInMainActor { !call.state.callSettings.audioOutputOn }
        call.state.playbackType = .hls(url)
        return call
    }

    /// Gives the call a join response and a session, so it reports playback.
    private var playing: HLSPlayer.Namespace.TimeControl {
        .init(status: .playing, reason: nil, hasItem: true)
    }

    private var buffering: HLSPlayer.Namespace.TimeControl {
        .init(status: .waitingToPlayAtSpecifiedRate, reason: .toMinimizeStalls, hasItem: true)
    }

    /// Sends the action to the first player, and waits until its state, and
    /// the state of the call, applied it.
    private func dispatch(_ action: HLSPlayer.Namespace.Action) async {
        try? await made.players[0].player.store.dispatch(action).result()
        await made.players[0].settle()
        // The state reaches the call state through the main queue.
        await wait(for: 0.05)
    }

    /// Gives the item to the HLS player, and to the player that the stats
    /// watch.
    private func setItem(_ item: AVPlayerItem?) {
        made.players[0].backend.replaceCurrentItem(with: item)
        madeStatsPlayers.players[0].replaceCurrentItem(with: item)
    }

    private func makeStatsCall() {
        mockAPI.stub(for: .reportHLSStats, with: ReportHLSStatsResponse(duration: "1ms"))
        call.state.update(
            from: JoinCallResponse.dummyHLSGrant(
                playback: .dummy(statsToken: "token-1")
            )
        )
        call.state.playbackType = .hls(url)
        call.state.session = CallSessionResponse(
            acceptedBy: [:],
            anonymousParticipantCount: 0,
            id: "session-1",
            missedBy: [:],
            participants: [],
            participantsCountByRole: [:],
            rejectedBy: [:]
        )
    }

    private nonisolated func sentReports() -> [ReportHLSStatsRequest] {
        mockAPI
            .recordedInputPayload(
                (String, String, ReportHLSStatsRequest).self,
                for: .reportHLSStats
            )?
            .map(\.2) ?? []
    }
}

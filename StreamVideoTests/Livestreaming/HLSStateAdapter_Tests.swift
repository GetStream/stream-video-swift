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
    private lazy var call: MockCall! = .init()
    private lazy var mockAppState: MockAppStateAdapter! = .init()
    private lazy var subject: HLSStateAdapter! = .init { [made] url in
        let player = HLSPlayerHarness()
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
        subject = nil
        call = nil
        made.players = []
        made.urls = []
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
}

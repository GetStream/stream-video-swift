//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import SnapshotTesting
@preconcurrency import StreamSwiftTestHelpers
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import SwiftUI
import XCTest

final class LivestreamPlayer_Tests: StreamVideoTestCase, @unchecked Sendable {
    
    private let callId = "test"
    private let callType = "livestream"
    private var mockStreamVideo: MockStreamVideo! = .init()

    override func tearDown() async throws {
        mockStreamVideo = nil
        try await super.tearDown()
    }

    @MainActor
    func test_livestreamPlayer_disappears_reportsAppInitiator() async {
        let call = MockCall()
        call.stub(for: .join, with: JoinCallResponse.dummy())
        let subject = UIHostingController(rootView: LivestreamPlayer(call: call))
        let window = UIWindow(frame: UIScreen.main.bounds)
        let container = UIViewController()
        container.addChild(subject)
        // Match snapshot traits before the spinner is first rendered.
        container.setOverrideTraitCollection(
            SnapshotVariant.defaultLight.traits,
            forChild: subject
        )
        subject.view.frame = window.bounds
        container.view.addSubview(subject.view)
        subject.didMove(toParent: container)
        window.rootViewController = container
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await fulfillment { call.timesCalled(.join) == 1 }

        window.rootViewController = nil

        await fulfillment { call.timesCalled(.leave) == 1 }
        XCTAssertEqual(call.leaveInitiators, [.app])
    }

    @MainActor
    func test_livestreamPlayer_join_enableHLSPlayback_passesTheOptInToTheCall() async {
        let call = MockCall()
        call.stub(for: .join, with: JoinCallResponse.dummy())
        let subject = LivestreamPlayer(call: call, enableHLSPlayback: true)

        subject.joinLivestream()

        await fulfillment { call.recordedEnableHLSPlayback == [true] }
    }

    @MainActor
    func test_livestreamPlayer_leave_reportsUserInitiator() {
        let call = MockCall()
        let subject = LivestreamPlayer(call: call)

        subject.leaveLivestream()

        XCTAssertEqual(call.leaveInitiators, [.user])
    }

    // MARK: - HLS playback

    @MainActor
    func test_livestreamPlayer_toggleAudioOutput_hls_usesTheSpeaker() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))

        fixture.subject.toggleAudioOutput()

        await fulfillment { fixture.callController.timesCalled(.changeSoundState) == 1 }
    }

    @MainActor
    func test_livestreamPlayer_toggleAudioOutput_webRTC_usesTheSpeaker() async throws {
        let fixture = await makeHLSFixture(playbackType: .webRTC)

        fixture.subject.toggleAudioOutput()

        await fulfillment { fixture.callController.timesCalled(.changeSoundState) == 1 }
    }

    @MainActor
    func test_livestreamPlayer_startHLSPlayback_mutedOnStart_turnsTheAudioOutputOff() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL), muted: true)

        await fixture.subject.startHLSPlayback()

        await fulfillment { fixture.callController.timesCalled(.changeSoundState) == 1 }
    }

    @MainActor
    func test_livestreamPlayer_startHLSPlayback_notMutedOnStart_keepsTheAudioOutput() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))

        await fixture.subject.startHLSPlayback()

        XCTAssertEqual(fixture.callController.timesCalled(.changeSoundState), 0)
    }

    @MainActor
    func test_livestreamPlayer_setStreamPaused_hls_pausesAndResumesThePlayer() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))
        await fixture.subject.startHLSPlayback()
        await fixture.player.settle()
        let playCount = fixture.player.playCount

        await fixture.subject.setStreamPaused(true)
        await fixture.player.settle()
        XCTAssertEqual(fixture.player.pauseCount, 1)

        await fixture.subject.setStreamPaused(false)
        await fixture.player.settle()
        XCTAssertEqual(fixture.player.playCount, playCount + 1)
    }

    @MainActor
    func test_livestreamPlayer_setStreamPaused_webRTC_doesNotTouchThePlayer() async throws {
        let fixture = await makeHLSFixture(playbackType: .webRTC)
        await fixture.subject.startHLSPlayback()

        await fixture.subject.setStreamPaused(true)

        await fixture.player.settle()
        XCTAssertEqual(fixture.player.pauseCount, 0)
        await fixture.player.settle()
        XCTAssertEqual(fixture.player.playCount, 0)
    }

    @MainActor
    func test_livestreamPlayer_startHLSPlayback_streamPaused_pausesThePlayerAgain() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL), streamPaused: true)

        await fixture.subject.startHLSPlayback()

        await fixture.player.settle()
        XCTAssertEqual(fixture.player.pauseCount, 1)
    }

    @MainActor
    func test_livestreamPlayer_startHLSPlayback_streamNotPaused_doesNotPauseThePlayer() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))

        await fixture.subject.startHLSPlayback()

        await fixture.player.settle()
        XCTAssertEqual(fixture.player.pauseCount, 0)
    }

    @MainActor
    func test_livestreamPlayer_followRate_playerPausedAndResumedFromOutside_updatesStreamPaused() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))
        fixture.player.player.replaceCurrentItem(with: AVPlayerItem(url: hlsURL))
        fixture.player.player.rate = 1
        let streamPaused = Atomic<Bool>(wrappedValue: true)
        let binding = Binding(
            get: { streamPaused.wrappedValue },
            set: { streamPaused.wrappedValue = $0 }
        )
        let observer = fixture.subject.followRate(of: fixture.player.player, into: binding)

        // The item never loads, so the player can reset the rate.
        await fulfillment { [player = fixture.player.player] in
            player.rate = 1
            return !streamPaused.wrappedValue
        }
        fixture.player.player.rate = 0
        await fulfillment { streamPaused.wrappedValue }
        await fulfillment { [player = fixture.player.player] in
            player.rate = 1
            return !streamPaused.wrappedValue
        }

        await fixture.player.settle()
        XCTAssertEqual(fixture.player.pauseCount, 0)
        observer.cancel()
    }

    @MainActor
    func test_livestreamPlayer_followRate_invalidatedPlayer_doesNotPauseTheButton() async throws {
        let fixture = await makeHLSFixture(playbackType: .hls(hlsURL))
        fixture.player.player.replaceCurrentItem(with: AVPlayerItem(url: hlsURL))
        fixture.player.player.rate = 1
        let streamPaused = Atomic<Bool>(wrappedValue: false)
        let binding = Binding(
            get: { streamPaused.wrappedValue },
            set: { streamPaused.wrappedValue = $0 }
        )
        let observer = fixture.subject.followRate(of: fixture.player.player, into: binding)

        fixture.player.player.replaceCurrentItem(with: nil)
        fixture.player.player.rate = 0

        await wait(for: 0.3)
        XCTAssertFalse(streamPaused.wrappedValue)
        observer.cancel()
    }

    @MainActor
    func test_livestreamPlayer_playbackTypeBecomesWebRTC_stopsFollowingThePlayerRate() async throws {
        let made = MadePlayers()
        let callController = MockCallController(
            hlsStateAdapter: HLSStateAdapter { _ in
                let player = HLSPlayerHarness()
                player.player.replaceCurrentItem(with: AVPlayerItem(url: self.hlsURL))
                made.players.append(player)
                return player.player
            }
        )
        let call = MockCall(.dummy(callController: callController))
        call.state.playbackType = .hls(hlsURL)
        let window = host(LivestreamPlayer(call: call, joinPolicy: .none))
        defer { window.isHidden = true }
        await fulfilmentInMainActor { made.players.count == 1 }
        let player = try XCTUnwrap(made.players.first).player
        await fulfillment { player.observationInfo != nil }

        call.state.playbackType = .webRTC

        // Nothing observes the rate of the player anymore.
        await fulfillment { player.observationInfo == nil }
    }

    @MainActor
    func test_livestreamPlayer_startHLSPlayback_afterAURLSwap_doesNotPauseTheNewPlayer() async throws {
        let players = [HLSPlayerHarness(), HLSPlayerHarness()]
        let made = MadePlayers()
        let callController = MockCallController(
            hlsStateAdapter: HLSStateAdapter { _ in
                let player = players[made.players.count]
                made.players.append(player)
                return player.player
            }
        )
        let call = MockCall(.dummy(callController: callController))
        call.state.playbackType = .hls(hlsURL)
        let subject = LivestreamPlayer(call: call, joinPolicy: .none)
        await subject.startHLSPlayback()

        call.state.playbackType = .hls(URL(string: "https://example.com/other.m3u8")!)
        await fulfillment { players[0].pauseCount == 1 }
        await subject.startHLSPlayback()

        XCTAssertEqual(players[1].pauseCount, 0)
    }

    @MainActor
    func test_livestreamPlayer_snapshot() async throws {
        // Given
        let call = streamVideo.call(callType: callType, callId: callId)
        call.state.backstage = false
        let player = LivestreamPlayer(call: call, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_snapshotHideParticipantCount() async throws {
        // Given
        let call = streamVideo.call(callType: callType, callId: callId)
        call.state.backstage = false
        let player = LivestreamPlayer(call: call, showParticipantCount: false, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_backstageStartsAt() async throws {
        // Given
        let countdown: TimeInterval = 120
        let call = streamVideo.call(callType: callType, callId: callId)
        call.state.backstage = true
        call.state.startsAt = Date(timeIntervalSinceNow: countdown)
        let player = LivestreamPlayer(call: call, countdown: countdown, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_backstageStartsAtWithParticipants() async throws {
        // Given
        let countdown: TimeInterval = 120
        let call = streamVideo.call(callType: callType, callId: callId)
        call.state.backstage = true
        call.state.startsAt = Date(timeIntervalSinceNow: countdown)
        call.state.session = CallSessionResponse.dummy(participants: [.dummy(), .dummy()])
        let player = LivestreamPlayer(call: call, countdown: countdown, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_errorState() async throws {
        // Given
        let call = streamVideo.call(callType: callType, callId: callId)
        let player = LivestreamPlayer(call: call, livestreamState: .error, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_joiningState() async throws {
        // Given
        let call = streamVideo.call(callType: callType, callId: callId)
        let player = LivestreamPlayer(call: call, livestreamState: .joining, joinPolicy: .none)
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }
    
    @MainActor
    func test_livestreamPlayer_endedState() async throws {
        // Given
        let call = MockCall()
        let recording = CallRecording(
            endTime: .now,
            filename: "test",
            recordingType: "composite",
            sessionId: "test",
            startTime: .distantFuture,
            url: "https://test.com"
        )
        call.state.endedAt = .now
        
        // When
        let player = LivestreamPlayer(call: call, joinPolicy: .none, recordings: [recording])
            .frame(width: defaultScreenSize.width, height: defaultScreenSize.height)
        
        // Then
        AssertSnapshot(player, variants: [.defaultLight, .defaultDark])
    }

    // MARK: - Private Helpers

    @MainActor
    private func host(_ view: some View) -> UIWindow {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return window
    }

    private var hlsURL: URL { URL(string: "https://example.com/live.m3u8")! }

    /// Builds a player whose call reports `playbackType` and whose HLS player
    /// is a mock.
    @MainActor
    private func makeHLSFixture(
        playbackType: PlaybackType,
        muted: Bool = false,
        streamPaused: Bool = false
    ) async -> HLSFixture {
        let player = HLSPlayerHarness()
        let callController = MockCallController(
            hlsStateAdapter: HLSStateAdapter { _ in player.player }
        )
        let call = MockCall(.dummy(callController: callController))
        call.state.playbackType = playbackType
        let subject = LivestreamPlayer(
            call: call,
            muted: muted,
            joinPolicy: .none,
            streamPaused: streamPaused
        )
        return .init(
            subject: subject,
            player: player,
            callController: callController
        )
    }
}

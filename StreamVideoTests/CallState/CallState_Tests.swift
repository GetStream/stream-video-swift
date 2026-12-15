//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class CallState_Tests: XCTestCase, @unchecked Sendable {

    /// Test the `didUpdate(_:)` function by combining existing and newly added participants.
    func test_didUpdate_combinesExistingAndNewParticipants() {
        assertParticipantsUpdate(
            initial: [
                CallParticipant.dummy(id: "1")
            ],
            update: { $0 + [CallParticipant.dummy(id: "2")] },
            expectedTransformer: { [$0[0], $0[1]] }
        )
    }

    /// Test the `didUpdate(_:)` function with sorting participants using defaultComparators.
    func test_didUpdate_sortsParticipantsUsingDefaultComparators() {
        assertParticipantsUpdate(
            initial: [
                CallParticipant.dummy(id: "1", name: "Zane")
            ],
            update: { $0 + [CallParticipant.dummy(id: "2", name: "Aaron")] },
            expectedTransformer: { [$0[0], $0[1]] }
        )
    }

    /// Test the `didUpdate(_:)` function by ensuring that duplicated participants are not added.
    func test_didUpdate_avoidsDuplicateParticipants() {
        assertParticipantsUpdate(
            initial: [
                CallParticipant.dummy(id: "1")
            ],
            update: { $0 },
            expectedTransformer: { [$0[0]] }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants using the `isSpeaking` property.
    func test_didUpdate_sortsParticipantsBySpeaking() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", isSpeaking: false),
                .dummy(id: "3", isSpeaking: false)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", isSpeaking: true),
                    .dummy(id: "4", isSpeaking: true)
                ]
            },
            expectedTransformer: { updated in
                [updated[2], updated[3], updated[0], updated[1]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants using the `hasVideo` property.
    func test_didUpdate_sortsParticipantsByVideo() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", hasVideo: false),
                .dummy(id: "3", hasVideo: false)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", hasVideo: true),
                    .dummy(id: "4", hasVideo: true)
                ]
            },
            expectedTransformer: { updated in
                [updated[2], updated[3], updated[0], updated[1]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants using the `hasAudio` property.
    func test_didUpdate_sortsParticipantsByAudio() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", hasAudio: false),
                .dummy(id: "3", hasAudio: false)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", hasAudio: true),
                    .dummy(id: "4", hasAudio: true)
                ]
            },
            expectedTransformer: { updated in
                [updated[2], updated[3], updated[0], updated[1]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants using the `userId` property.
    func test_didUpdate_sortsParticipantsByUserId() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", userId: "B"),
                .dummy(id: "3", userId: "D")
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", userId: "A"),
                    .dummy(id: "4", userId: "C")
                ]
            },
            expectedTransformer: { updated in
                [updated[2], updated[0], updated[3], updated[1]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants based on speaking and video properties.
    func test_didUpdate_sortsParticipantsBySpeakingAndVideo() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", hasVideo: false, isSpeaking: true),
                .dummy(id: "3", hasVideo: true, isSpeaking: false)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", hasVideo: true, isSpeaking: true),
                    .dummy(id: "4", hasVideo: false, isSpeaking: false)
                ]
            },
            expectedTransformer: { updated in
                [updated[2], updated[0], updated[1], updated[3]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants based on joined time and audio properties.
    func test_didUpdate_sortsParticipantsByUserIdAndAudio() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", hasAudio: true),
                .dummy(id: "3", hasAudio: false)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", hasAudio: true),
                    .dummy(id: "4", hasAudio: false)
                ]
            },
            expectedTransformer: { updated in
                [updated[0], updated[2], updated[1], updated[3]]
            }
        )
    }

    /// Test the `didUpdate(_:)` function by sorting participants based on userId and speaking properties.
    func test_didUpdate_sortsParticipantsByUserIdAndSpeaking() {
        assertParticipantsUpdate(
            initial: [
                .dummy(id: "1", userId: "A", showTrack: false, isSpeaking: false),
                .dummy(id: "3", userId: "D", showTrack: true, isSpeaking: true)
            ],
            update: { initial in
                initial + [
                    .dummy(id: "2", userId: "B", showTrack: true, isSpeaking: true),
                    .dummy(id: "4", userId: "C", showTrack: false, isSpeaking: false)
                ]
            },
            expectedTransformer: { updated in
                [updated[1], updated[2], updated[0], updated[3]]
            }
        )
    }

    /// Test the execution time of `didUpdate` with many merge/add/remove operations.
    func test_didUpdate_performanceWithManyParticipants_timeExecutionIsLessThanMaxDuration() {
        let subject = CallState(.dummy())
        let cycleCount = 250

        assertDuration(maxDuration: 5) {
            /// Add 2500 users
            (0..<10).forEach {
                add(count: cycleCount, namePrefix: $0, in: subject)
                XCTAssertEqual(subject.participants.count, cycleCount * ($0 + 1))
            }
            XCTAssertEqual(subject.participants.count, 2500)

            /// Remove half of them
            dropFirst(count: 1250, from: subject)
            XCTAssertEqual(subject.participants.count, 1250)

            /// Add 1250 users
            (0..<5).forEach { add(count: cycleCount, namePrefix: $0, in: subject) }
            XCTAssertEqual(subject.participants.count, 2500)
        }
    }

    func test_update_fromJoinCallResponse_doesNotOverwriteCallSettings() {
        let mockStreamVideo = MockStreamVideo()
        let subject = CallState(mockStreamVideo.callSession)
        let initialCallSettings = CallSettings(
            audioOn: true,
            videoOn: false,
            speakerOn: false,
            audioOutputOn: false,
            cameraPosition: .back
        )
        subject.update(callSettings: initialCallSettings)

        let remoteCallResponse = CallResponse.dummy(
            settings: .dummy(
                audio: .dummy(micDefaultOn: false),
                video: .dummy(cameraFacing: .front)
            )
        )
        subject.update(from: JoinCallResponse.dummy(call: remoteCallResponse))

        XCTAssertEqual(subject.callSettings, initialCallSettings)
    }

    // MARK: - update(transcriptionLanguage:)

    func test_update_transcriptionLanguage_keepsExtraOpts() {
        let subject = CallState(MockStreamVideo().callSession)
        let extraOpts: [String: RawJSON] = ["feature": .string("value")]
        subject.update(
            from: CallResponse.dummy(settings: .dummy(extraOpts: extraOpts))
        )

        subject.update(transcriptionLanguage: .en)

        XCTAssertEqual(subject.settings?.extraOpts, extraOpts)
    }

    func test_update_transcriptionLanguage_setsTheLanguage() {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: CallResponse.dummy())

        subject.update(transcriptionLanguage: .en)

        XCTAssertEqual(subject.settings?.transcription.language, .en)
    }

    // MARK: - playbackType

    func test_init_playbackType_isWebRTC() {
        let subject = CallState(MockStreamVideo().callSession)

        XCTAssertEqual(subject.playbackType, .webRTC)
    }

    func test_update_fromHLSGrant_setsPlaybackTypeToHLSWithThePlaylistURL() throws {
        let subject = CallState(MockStreamVideo().callSession)

        subject.update(from: JoinCallResponse.dummyHLSGrant())

        let url = try XCTUnwrap(URL(string: "https://example.com/live.m3u8"))
        XCTAssertEqual(subject.playbackType, .hls(url))
    }

    func test_update_fromJoinCallResponseWithoutPlayback_setsPlaybackTypeToWebRTC() {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())

        subject.update(from: JoinCallResponse.dummy())

        XCTAssertEqual(subject.playbackType, .webRTC)
    }

    // MARK: - hlsPlaybackState and hlsPlaybackError

    func test_init_hlsPlaybackStateAndError_areNil() {
        let subject = CallState(MockStreamVideo().callSession)

        XCTAssertNil(subject.hlsPlaybackState)
        XCTAssertNil(subject.hlsPlaybackError)
    }

    // MARK: - hlsStats

    func test_update_fromJoinCallResponseWithStatsToken_storesTheTokenAndTheDefaultInterval() {
        let subject = CallState(MockStreamVideo().callSession)

        subject.update(
            from: JoinCallResponse.dummyHLSGrant(
                playback: .dummy(statsToken: "token-1")
            )
        )

        XCTAssertEqual(subject.hlsStats?.token, "token-1")
        XCTAssertEqual(subject.hlsStats?.interval, 10)
    }

    func test_update_withHLSInterval_usesItOverTheWebRTCInterval() {
        XCTAssertEqual(hlsStatsInterval(hlsMs: 2500, webRTCMs: 7000), 2.5)
    }

    func test_update_withoutHLSInterval_usesTheWebRTCInterval() {
        XCTAssertEqual(hlsStatsInterval(hlsMs: nil, webRTCMs: 7000), 7)
    }

    func test_update_withNonPositiveIntervals_fallsBackToTenSeconds() {
        XCTAssertEqual(hlsStatsInterval(hlsMs: -1, webRTCMs: -5000), 10)
    }

    func test_update_withLessThanASecond_usesOneSecond() {
        XCTAssertEqual(hlsStatsInterval(hlsMs: 500, webRTCMs: 0), 1)
    }

    func test_update_withMoreThanAMinute_usesAMinute() {
        XCTAssertEqual(hlsStatsInterval(hlsMs: 3_600_000, webRTCMs: 0), 60)
    }

    func test_update_withHLSStatsDisabled_hasNoHLSStats() {
        let subject = CallState(MockStreamVideo().callSession)

        subject.update(
            from: JoinCallResponse.dummy(
                playback: .dummy(statsToken: "token-1"),
                statsOptions: .init(
                    enableHlsStats: false,
                    enableRtcStats: false,
                    reportingIntervalMs: 0
                )
            )
        )

        XCTAssertNil(subject.hlsStats)
    }

    func test_update_withBlankStatsToken_hasNoHLSStats() {
        let subject = CallState(MockStreamVideo().callSession)

        subject.update(
            from: JoinCallResponse.dummyHLSGrant(
                playback: .dummy(statsToken: "  ")
            )
        )

        XCTAssertNil(subject.hlsStats)
    }

    func test_update_fromJoinCallResponseWithoutPlayback_clearsTheHLSStats() {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(
            from: JoinCallResponse.dummyHLSGrant(
                playback: .dummy(statsToken: "token-1")
            )
        )

        subject.update(from: JoinCallResponse.dummy())

        XCTAssertNil(subject.hlsStats)
    }

    func test_update_fromGetOrCreateCallResponse_keepsPlaybackType() throws {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())

        subject.update(from: GetOrCreateCallResponse(
            call: .dummy(),
            created: false,
            duration: "",
            members: [],
            ownCapabilities: []
        ))

        let url = try XCTUnwrap(URL(string: "https://example.com/live.m3u8"))
        XCTAssertEqual(subject.playbackType, .hls(url))
    }

    // MARK: - HLS playlist

    @MainActor
    func test_updateState_hlsBroadcastingStarted_whilePlayingHLS_followsTheNewPlaylistURL() throws {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())

        subject.updateState(from: makeHLSStartedEvent("https://example.com/new/live.m3u8"))

        XCTAssertEqual(
            subject.playbackType,
            .hls(try XCTUnwrap(URL(string: "https://example.com/new/live.m3u8")))
        )
    }

    @MainActor
    func test_updateState_hlsBroadcastingStarted_whilePlayingWebRTC_keepsWebRTC() {
        let subject = CallState(MockStreamVideo().callSession)

        subject.updateState(from: makeHLSStartedEvent("https://example.com/new/live.m3u8"))

        XCTAssertEqual(subject.playbackType, .webRTC)
    }

    @MainActor
    func test_updateState_hlsBroadcastingStarted_withAnInvalidURL_keepsThePlaybackType() throws {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())
        let before = subject.playbackType

        subject.updateState(from: makeHLSStartedEvent("http://example.com/live.m3u8"))
        subject.updateState(from: makeHLSStartedEvent(""))

        XCTAssertEqual(subject.playbackType, before)
    }

    @MainActor
    func test_update_fromCallResponse_withANewHLSPlaylistURL_whilePlayingHLS_followsIt() throws {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())

        subject.update(from: CallResponse.dummy(
            egress: .init(
                broadcasting: true,
                hls: .init(playlistUrl: "https://example.com/new/live.m3u8", status: "running"),
                rtmps: []
            )
        ))

        XCTAssertEqual(
            subject.playbackType,
            .hls(try XCTUnwrap(URL(string: "https://example.com/new/live.m3u8")))
        )
    }

    @MainActor
    func test_update_fromCallResponse_withAHLSPlaylistURLThatIsNotRunning_ignoresIt() {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())
        let before = subject.playbackType

        for status in ["starting", "stopped", ""] {
            subject.update(from: CallResponse.dummy(
                egress: .init(
                    broadcasting: false,
                    hls: .init(playlistUrl: "https://example.com/new/live.m3u8", status: status),
                    rtmps: []
                )
            ))
        }

        XCTAssertEqual(subject.playbackType, before)
    }

    @MainActor
    func test_update_fromCallResponse_withoutHLS_keepsThePlaybackType() {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(from: JoinCallResponse.dummyHLSGrant())
        let before = subject.playbackType

        subject.update(from: CallResponse.dummy(egress: .init(broadcasting: false, rtmps: [])))

        XCTAssertEqual(subject.playbackType, before)
    }

    func test_update_sfuCallEndedLiveEnded_setsBackstageAndLiveEndedAt() {
        let subject = CallState(.dummy())
        subject.settings = .dummy(backstage: .dummy(enabled: true))
        let started = Date(timeIntervalSince1970: 1_700_000_000)
        subject.session = .dummy(
            id: "session",
            liveStartedAt: started,
            startedAt: started
        )
        subject.startedAt = started
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded

        subject.update(from: .callEnded(event))

        XCTAssertTrue(subject.backstage)
        XCTAssertNil(subject.endedAt)
        XCTAssertNotNil(subject.session?.liveEndedAt)
        XCTAssertNil(subject.startedAt)
    }

    func test_update_sfuCallEndedLiveEndedWithJoinBackstage_setsLiveEndedAt() {
        let subject = CallState(.dummy())
        subject.ownCapabilities = [.joinBackstage]
        subject.settings = .dummy(backstage: .dummy(enabled: true))
        subject.session = .dummy(id: "session")
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded

        subject.update(from: .callEnded(event))

        XCTAssertTrue(subject.backstage)
        XCTAssertNil(subject.endedAt)
        XCTAssertNotNil(subject.session?.liveEndedAt)
    }

    func test_update_sfuCallEndedOtherReason_keepsBackstage() {
        let subject = CallState(.dummy())
        subject.backstage = true
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .ended

        subject.update(from: .callEnded(event))

        XCTAssertTrue(subject.backstage)
        XCTAssertNotNil(subject.endedAt)
        XCTAssertNil(subject.session?.liveEndedAt)
    }

    func test_update_sfuCallEndedLiveEndedWhenBackstageDisabled_keepsBackstageFalse() {
        let subject = CallState(.dummy())
        subject.settings = .dummy(backstage: .dummy(enabled: false))
        subject.session = .dummy(id: "session")
        var event = Stream_Video_Sfu_Event_CallEnded()
        event.reason = .liveEnded

        subject.update(from: .callEnded(event))

        XCTAssertFalse(subject.backstage)
        XCTAssertNil(subject.endedAt)
        XCTAssertNotNil(subject.session?.liveEndedAt)
    }

    func test_update_sfuErrorLiveEnded_setsBackstageAndLiveEndedAt() {
        let subject = CallState(.dummy())
        subject.ownCapabilities = [.joinBackstage]
        subject.settings = .dummy(backstage: .dummy(enabled: true))
        subject.session = .dummy(id: "session")
        var event = Stream_Video_Sfu_Event_Error()
        event.error.code = .liveEnded

        subject.update(from: .error(event))

        XCTAssertTrue(subject.backstage)
        XCTAssertNil(subject.endedAt)
        XCTAssertNotNil(subject.session?.liveEndedAt)
    }

    func test_update_sfuErrorOtherCode_leavesBackstageFalse() {
        let subject = CallState(.dummy())
        var event = Stream_Video_Sfu_Event_Error()
        event.error.code = .unspecified

        subject.update(from: .error(event))

        XCTAssertFalse(subject.backstage)
    }

    func test_createResponse_delayedCreationEvent_keepsHydratedSession() {
        let subject = CallState(.dummy())
        let session = CallSessionResponse.dummy(id: "ring-session")
        let response = CallResponse.dummy(
            currentSessionId: session.id,
            session: session
        )
        subject.update(from: GetOrCreateCallResponse(
            call: response,
            created: true,
            duration: "",
            members: [],
            ownCapabilities: []
        ))

        subject.updateState(from: .typeCallCreatedEvent(.init(
            call: .dummy(createdAt: response.createdAt),
            callCid: response.cid,
            createdAt: response.createdAt,
            members: []
        )))

        XCTAssertEqual(subject.session, session)
    }

    func test_callCreatedEvent_withoutHydratedSession_updatesCall() {
        let subject = CallState(.dummy())
        let createdAt = Date(timeIntervalSince1970: 100)

        subject.updateState(from: .typeCallCreatedEvent(.init(
            call: .dummy(createdAt: createdAt),
            callCid: "",
            createdAt: createdAt,
            members: []
        )))

        XCTAssertEqual(subject.createdAt, createdAt)
        XCTAssertNil(subject.session)
    }

    func test_callCreatedEvent_newCallCreation_replacesPreviousSession() {
        let subject = CallState(.dummy())
        let createdAt = Date(timeIntervalSince1970: 100)
        subject.update(from: CallResponse.dummy(
            createdAt: createdAt,
            session: .dummy(id: "previous-session")
        ))
        let newCreatedAt = createdAt.addingTimeInterval(1)

        subject.updateState(from: .typeCallCreatedEvent(.init(
            call: .dummy(createdAt: newCreatedAt),
            callCid: "",
            createdAt: newCreatedAt,
            members: []
        )))

        XCTAssertEqual(subject.createdAt, newCreatedAt)
        XCTAssertNil(subject.session)
    }

    func test_update_fromCallResponse_withoutStartedSession_keepsDurationReset() {
        let subject = CallState(.dummy())

        subject.update(
            from: CallResponse.dummy(
                session: .dummy()
            )
        )

        XCTAssertNil(subject.startedAt)
        XCTAssertEqual(subject.duration, 0)
    }

    func test_update_fromCallResponse_withStartedAt_usesActualCallStart() {
        let subject = CallState(.dummy())
        let startedAt = Date(timeIntervalSinceNow: -95)

        subject.update(
            from: CallResponse.dummy(
                session: .dummy(
                    liveStartedAt: Date(timeIntervalSinceNow: -120),
                    startedAt: startedAt
                )
            )
        )

        XCTAssertEqual(subject.startedAt, startedAt)
        XCTAssertEqual(
            subject.duration,
            Date().timeIntervalSince(startedAt),
            accuracy: 1
        )
    }

    func test_update_fromCallResponse_withOnlyLiveStartedAt_usesLiveStartedAt() {
        let subject = CallState(.dummy())
        let liveStartedAt = Date(timeIntervalSinceNow: -42)

        subject.update(
            from: CallResponse.dummy(
                session: .dummy(
                    liveStartedAt: liveStartedAt
                )
            )
        )

        XCTAssertEqual(subject.startedAt, liveStartedAt)
        XCTAssertEqual(
            subject.duration,
            Date().timeIntervalSince(liveStartedAt),
            accuracy: 1
        )
    }

    func test_update_fromCallResponse_withEndedSession_resetsDuration() {
        let subject = CallState(.dummy())
        let startedAt = Date(timeIntervalSinceNow: -30)

        subject.update(
            from: CallResponse.dummy(
                session: .dummy(
                    startedAt: startedAt
                )
            )
        )

        subject.update(
            from: CallResponse.dummy(
                session: .dummy(
                    endedAt: Date(),
                    startedAt: startedAt
                )
            )
        )

        XCTAssertNil(subject.startedAt)
        XCTAssertEqual(subject.duration, 0)
    }

    // MARK: - Frame recording

    func test_update_fromCallResponse_withRunningFrameRecording_setsFrameRecordingStatus() {
        let subject = CallState(.dummy())

        subject.update(
            from: CallResponse.dummy(
                egress: .dummy(frameRecording: .init(status: "running"))
            )
        )

        XCTAssertEqual(subject.frameRecordingStatus, true)
    }

    func test_update_fromCallResponse_withoutFrameRecording_resetsFrameRecordingStatus() {
        let subject = CallState(.dummy())
        subject.update(
            from: CallResponse.dummy(
                egress: .dummy(frameRecording: .init(status: "running"))
            )
        )

        subject.update(from: CallResponse.dummy(egress: .dummy()))

        XCTAssertEqual(subject.frameRecordingStatus, false)
    }

    // MARK: - Ring state

    func test_update_fromRingState_addsOutcomesAndKeepsExistingOnes() {
        let subject = CallState(.dummy())
        let date = Date(timeIntervalSince1970: 1)
        subject.session = .dummy(id: "session", rejectedBy: ["bob": date])

        subject.update(
            from: GetCallRingStateResponse.dummy(
                acceptedBy: ["alice": date],
                sessionEndedAt: date,
                sessionId: "session"
            )
        )

        XCTAssertEqual(subject.session?.acceptedBy, ["alice": date])
        XCTAssertEqual(subject.session?.rejectedBy, ["bob": date])
        XCTAssertEqual(subject.session?.endedAt, date)
    }

    func test_update_fromRingStateOfAnotherSession_ignoresIt() {
        let subject = CallState(.dummy())
        subject.session = .dummy(id: "session")

        subject.update(
            from: GetCallRingStateResponse.dummy(
                acceptedBy: ["alice": Date()],
                sessionId: "other-session"
            )
        )

        XCTAssertEqual(subject.session?.acceptedBy, [:])
    }

    func test_update_fromRingStateWithFirstAccept_recordsPolledSession() {
        let subject = CallState(.dummy())
        subject.session = .dummy(id: "session")

        subject.update(
            from: GetCallRingStateResponse.dummy(
                acceptedBy: ["alice": Date()],
                sessionId: "session"
            )
        )

        XCTAssertEqual(subject.sessionIdWithPolledAccept, "session")
    }

    func test_update_fromRingStateWithKnownAccept_doesNotRecordPolledSession() {
        let subject = CallState(.dummy())
        subject.session = .dummy(acceptedBy: ["alice": Date()], id: "session")

        subject.update(
            from: GetCallRingStateResponse.dummy(
                acceptedBy: ["alice": Date(), "bob": Date()],
                sessionId: "session"
            )
        )

        XCTAssertNil(subject.sessionIdWithPolledAccept)
    }

    func test_update_fromRingStateWithoutChanges_publishesSession() {
        let subject = CallState(.dummy())
        subject.session = .dummy(id: "session")
        var publishedCount = 0
        let cancellable = subject.$session.dropFirst().sink { _ in
            publishedCount += 1
        }

        subject.update(from: GetCallRingStateResponse.dummy(sessionId: "session"))

        XCTAssertEqual(publishedCount, 1)
        cancellable.cancel()
    }

    // MARK: - ringId

    func test_init_ringId_isNil() {
        let subject = CallState(.dummy())

        XCTAssertNil(subject.ringId)
    }

    func test_update_fromCallRingEvent_storesTheRingId() {
        let subject = CallState(.dummy())

        subject.update(from: makeRingEvent(ringId: "ring-1"))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_updateState_callRingEvent_storesTheRingId() {
        let subject = CallState(.dummy())

        subject.updateState(from: .typeCallRingEvent(makeRingEvent(ringId: "ring-1")))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromNewerCallRingEvent_replacesTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.update(from: makeRingEvent(ringId: "ring-2"))

        XCTAssertEqual(subject.ringId, "ring-2")
    }

    func test_update_fromCallRingEventWithoutRingId_clearsTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.update(from: makeRingEvent(ringId: nil))

        XCTAssertNil(subject.ringId)
    }

    func test_update_fromGetOrCreateCallResponseWithoutRingId_keepsTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.update(from: GetOrCreateCallResponse(
            call: .dummy(),
            created: false,
            duration: "",
            members: [],
            ownCapabilities: []
        ))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromRingCallResponseWithoutRingId_keepsTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.update(from: RingCallResponse(duration: "", membersIds: []))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromGetOrCreateCallResponse_storesTheRingId() {
        let subject = CallState(.dummy())

        subject.update(from: GetOrCreateCallResponse(
            call: .dummy(),
            created: true,
            duration: "",
            members: [],
            ownCapabilities: [],
            ringId: "ring-1"
        ))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromJoinCallResponse_storesTheRingId() {
        let subject = CallState(.dummy())

        subject.update(from: JoinCallResponse.dummy(ringId: "ring-1"))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromJoinCallResponseWithoutRingId_keepsTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.update(from: JoinCallResponse.dummy())

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_update_fromRingCallResponse_storesTheRingId() {
        let subject = CallState(.dummy())

        subject.update(from: RingCallResponse(duration: "", membersIds: [], ringId: "ring-1"))

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_updateState_callEndedEvent_clearsTheRingId() {
        let subject = CallState(.dummy())
        subject.update(from: makeRingEvent(ringId: "ring-1"))

        subject.updateState(from: .typeCallEndedEvent(.init(
            call: .dummy(),
            callCid: "default:1",
            createdAt: Date()
        )))

        XCTAssertNil(subject.ringId)
    }

    // MARK: - Private helpers

    private func makeRingEvent(ringId: String?) -> CallRingEvent {
        .init(
            call: .dummy(),
            callCid: "default:1",
            createdAt: Date(),
            members: [],
            ringId: ringId,
            sessionId: "session",
            user: .dummy(),
            video: false
        )
    }

    private func assertParticipantsUpdate(
        initial: [CallParticipant],
        update: @escaping (_ initial: [CallParticipant]) -> [CallParticipant],
        expectedTransformer: @escaping ([CallParticipant]) -> [CallParticipant],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let subject = CallState(.dummy())
        subject.participantsMap = initial.reduce([String: CallParticipant]()) {
            var mutated = $0
            mutated[$1.id] = $1
            return mutated
        }

        let updated = update(initial)
        let expected = expectedTransformer(updated)
        subject.participantsMap = updated.reduce([String: CallParticipant]()) {
            var mutated = $0
            mutated[$1.id] = $1
            return mutated
        }
        let actualIndexes = subject.participants.map { updated.firstIndex(of: $0) ?? -1 }

        XCTAssertTrue(
            subject.participants == expected,
            "Sorting order error. Expected order [\(actualIndexes.map(\.description).joined(separator: ","))]",
            file: file,
            line: line
        )
    }

    private func makeCallParticipants(count: Int, nameSuffix: Int = 0) -> [CallParticipant] {
        (0..<count).map { _ in
            CallParticipant.dummy(name: "CallParticipant_\(nameSuffix + count)")
        }
    }

    private func add(count: Int, namePrefix: Int = 0, in subject: CallState) {
        let existingParticipants = subject.participants
        let newParticipants = makeCallParticipants(count: count, nameSuffix: namePrefix)

        subject.participantsMap = (existingParticipants + newParticipants)
            .reduce(into: [String: CallParticipant]()) { $0[$1.id] = $1 }
    }

    private func dropFirst(count: Int, from subject: CallState) {
        subject.participantsMap = subject
            .participants
            .dropFirst(count)
            .reduce(into: [String: CallParticipant]()) { $0[$1.id] = $1 }
    }

    private func assertDuration(
        maxDuration: TimeInterval,
        block: () -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let startDate = Date()
        block()
        let duration = Date().timeIntervalSince(startDate)
        XCTAssertTrue(
            duration <= maxDuration,
            "Execution time was \(duration) with maximumDuration: \(maxDuration)",
            file: file,
            line: line
        )
    }

    private func makeHLSStartedEvent(_ url: String) -> VideoEvent {
        .typeCallHLSBroadcastingStartedEvent(
            .init(
                call: .dummy(),
                callCid: "livestream:1",
                createdAt: Date(),
                hlsPlaylistUrl: url
            )
        )
    }

    private func hlsStatsInterval(hlsMs: Int?, webRTCMs: Int) -> TimeInterval? {
        let subject = CallState(MockStreamVideo().callSession)
        subject.update(
            from: JoinCallResponse.dummy(
                playback: .dummy(statsToken: "token-1"),
                statsOptions: .init(
                    enableRtcStats: false,
                    reportingHlsIntervalMs: hlsMs,
                    reportingIntervalMs: webRTCMs
                )
            )
        )
        return subject.hlsStats?.interval
    }
}

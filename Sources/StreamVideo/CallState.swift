//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamCore

@MainActor
public class CallState: ObservableObject {

    /// Captured `StreamVideo` session details used for call-state operations.
    /// The call user is captured for stability, while token changes are kept in
    /// sync via the session token publisher.
    private let streamVideoSession: StreamVideo.CallSession

    /// The id of the current session.
    /// When a call is started, a unique session identifier is assigned to the user in the call.
    @Published public internal(set) var sessionId: String = ""
    @Published public internal(set) var participants = [CallParticipant]()
    @Published public internal(set) var participantsMap = [String: CallParticipant]() {
        didSet { didUpdate(Array(participantsMap.values)) }
    }

    @Published public internal(set) var localParticipant: CallParticipant?
    @Published public internal(set) var dominantSpeaker: CallParticipant?
    @Published public internal(set) var remoteParticipants: [CallParticipant] = []
    @Published public internal(set) var activeSpeakers: [CallParticipant] = []
    @Published public internal(set) var members: [Member] = []
    @Published public internal(set) var screenSharingSession: ScreenSharingSession? = nil {
        didSet {
            let isCurrentUserSharing = screenSharingSession?.participant.id == sessionId
            /// When screensharingSession is non-nil we need to ensure that the track is also enabled.
            /// Otherwise, we can get in a situation where a track which was shared previously,
            /// was disabled (due to PiP) and that will cause the track not showing on UI.
            /// Forcing it here to be enabled, should mitigate this issue and ensure that the track is always
            /// visible whenever screensharingSession is non-nil.
            screenSharingSession?.track?.isEnabled = true
            if isCurrentUserSharing != isCurrentUserScreensharing {
                isCurrentUserScreensharing = isCurrentUserSharing
            }
        }
    }

    @Published public internal(set) var recordingState: RecordingState = .noRecording
    @Published public internal(set) var compositeRecordingStatus: Bool?
    @Published public internal(set) var individualRecordingStatus: Bool?
    @Published public internal(set) var rawRecordingStatus: Bool?
    @Published public internal(set) var frameRecordingStatus: Bool?
    @Published public internal(set) var blockedUserIds: Set<String> = []
    @Published public internal(set) var settings: CallSettingsResponse?
    @Published public internal(set) var ownCapabilities: [OwnCapability] = [] {
        didSet {
            let oldValue = Set(oldValue)
            let newValue = Set(ownCapabilities)
            guard newValue != oldValue else {
                return
            }
            log.debug(
                """
                Updating ownCapabilities:
                From:
                \(oldValue.map(\.rawValue))
                
                To:
                \(ownCapabilities.map(\.rawValue))
                """,
                subsystems: .webRTC
            )
        }
    }

    @Published public internal(set) var capabilitiesByRole: [String: [String]] = [:]
    @Published public internal(set) var backstage: Bool = false
    @Published public internal(set) var broadcasting: Bool = false
    @Published public internal(set) var createdAt: Date = .distantPast {
        didSet { if !isInitialized { isInitialized = true }}
    }

    @Published public internal(set) var updatedAt: Date = .distantPast
    @Published public internal(set) var startsAt: Date?
    /// The time when the active call session started.
    ///
    /// This value is populated from the backend session payload once the call
    /// has actually started. It excludes any ringing or pre-join time.
    @Published public internal(set) var startedAt: Date?
    @Published public internal(set) var endedAt: Date?
    @Published public internal(set) var endedBy: User?
    @Published public internal(set) var custom: [String: RawJSON] = [:]
    @Published public internal(set) var team: String?
    @Published public internal(set) var createdBy: User?
    @Published public internal(set) var ingress: Ingress?
    @Published public internal(set) var permissionRequests: [PermissionRequest] = []
    @Published public internal(set) var transcribing: Bool = false
    @Published public internal(set) var captioning: Bool = false
    @Published public internal(set) var egress: EgressResponse? { didSet { didUpdate(egress) } }
    @Published public internal(set) var session: CallSessionResponse?
    @Published public internal(set) var reconnectionStatus = ReconnectionStatus.connected
    @Published public internal(set) var anonymousParticipantCount: UInt32 = 0
    @Published public internal(set) var participantCount: UInt32 = 0
    @Published public internal(set) var isInitialized: Bool = false
    @Published public internal(set) var callSettings: CallSettings = .default

    /// How the backend routed this call to the client.
    ///
    /// It is ``PlaybackType/webRTC`` until the join response grants HLS. It
    /// returns to ``PlaybackType/webRTC`` when the call ends.
    ///
    /// Observe it to pick a renderer: HLS viewers have no participants or
    /// tracks. Like the other published properties, it changes on the main
    /// actor.
    @Published public internal(set) var playbackType: PlaybackType = .webRTC

    /// What the HLS player of the call is doing. It is `nil` unless
    /// ``playbackType`` is ``PlaybackType/hls(_:)``, until the player reports
    /// its first state, and while ``hlsPlaybackError`` is set.
    ///
    /// The SDK does not leave the call on a failure.
    @Published public internal(set) var hlsPlaybackState: HLSPlaybackState?

    /// The error that stopped HLS playback. It is `nil` unless
    /// ``playbackType`` is ``PlaybackType/hls(_:)``. It clears when playback
    /// resumes.
    @Published public internal(set) var hlsPlaybackError: HLSPlaybackError?

    /// Indicates whether the current user is speaking while their microphone is muted.
    ///
    /// This is a local signal derived from the active WebRTC audio device.
    /// It remains `false` when muted speech detection is unsupported, disabled,
    /// or the microphone is unmuted.
    @Published public internal(set) var isSpeakingWhileMuted: Bool = false

    @Published public internal(set) var isCurrentUserScreensharing: Bool = false
    /// The elapsed duration of the active call session in seconds.
    ///
    /// The timer begins only after the backend reports a started session and is
    /// reset when that session ends. Ringing time is not included.
    @Published public internal(set) var duration: TimeInterval = 0
    @Published public internal(set) var statsReport: CallStatsReport?

    @Published public internal(set) var closedCaptions: [CallClosedCaption] = []

    @Published public internal(set) var statsCollectionInterval: Int = 0

    /// What HLS playback reporting needs from the latest join response.
    ///
    /// Nil when the backend disabled HLS stats, or the join sent no usable
    /// `playback.stats_token`. The interval is the HLS interval, else the
    /// WebRTC one, else 10 s, kept in the 1-60 s range the backend accepts.
    internal private(set) var hlsStats: HLSStatsAdapter.Configuration?

    /// A public enum representing the settings for incoming video streams in a WebRTC
    /// session. This enum supports different policies like none, manual, or
    /// disabled, each potentially applying to specific session IDs.
    @Published public internal(set) var incomingVideoQualitySettings: IncomingVideoQualitySettings = .none
    
    /// This property holds the error that indicates the user has been disconnected
    /// due to a network-related issue. When the user’s connection is disrupted for longer than the specified
    /// timeout, this error will be set with a relevant error type, such as
    /// `ClientError.NetworkNotAvailable`.
    ///
    /// - SeeAlso: ``ClientError.NetworkNotAvailable`` for the type of error set when a
    ///            disconnection due to network issues occurs.
    @Published public internal(set) var disconnectionError: Error?
    
    var sortComparators = defaultSortPreset {
        didSet {
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                guard let self else {
                    return
                }
                didUpdate(participants)
            }
        }
    }

    /// Describes the source from which the join action was triggered for this call.
    ///
    /// Use this property to determine whether the current call was joined from
    /// the app's UI or via a system-level integration such as CallKit. This can
    /// help customize logic, analytics, and UI based on how the call was started.
    var joinSource: JoinSource?

    /// Identifies a polled acceptance for the caller's join telemetry.
    /// Compared with the current session ID, so it need not be reset.
    private(set) var sessionIdWithPolledAccept: String?

    /// The newest ring of this call, from a ring event, a VoIP push or a
    /// response that rang. Accept, reject and join send it back, so the
    /// backend can match them to the ring. A ring without an id clears it,
    /// because the backend falls back safely without one but not with an
    /// older ring's id. Leaving or ending clears it too.
    var ringId: String?

    private var durationCancellable: AnyCancellable?
    private nonisolated let disposableBag = DisposableBag()

    /// We mark this one as `nonisolated` to allow us to initialise a state
    /// instance without isolation. That's a safe operation because `MainActor`
    /// is only required to ensure that all `@Published` properties publish on
    /// the main thread.
    /// - Parameter callSession: Cached session context containing user and token values
    ///   used by permission and stream-key updates.
    nonisolated init(
        _ callSession: StreamVideo.CallSession
    ) {
        self.streamVideoSession = callSession
    }

    internal func updateState(from event: VideoEvent) {
        switch event {
        case let .typeBlockedUserEvent(event):
            blockUser(id: event.user.id)
        case let .typeCallAcceptedEvent(event):
            update(from: event.call)
        case let .typeCallHLSBroadcastingStartedEvent(event):
            updateEgress(broadcasting: true)
            followHLSPlaylist(event.hlsPlaylistUrl)
        case .typeCallHLSBroadcastingStoppedEvent:
            updateEgress(broadcasting: false)
        case let .typeCallCreatedEvent(event):
            // A delayed creation snapshot must not clear the hydrated session.
            if session != nil,
               event.call.session == nil,
               event.call.createdAt == createdAt {
                mergeMembers(event.members)
                return
            }
            update(from: event.call)
            mergeMembers(event.members)
        case let .typeCallDeletedEvent(event):
            update(from: event.call)
        case let .typeCallEndedEvent(event):
            update(from: event.call)
            ringId = nil
        case let .typeCallLiveStartedEvent(event):
            update(from: event.call)
        case let .typeCallMemberAddedEvent(event):
            mergeMembers(event.members)
        case let .typeCallMemberRemovedEvent(event):
            let updated = members.filter { !event.members.contains($0.id) }
            members = updated
        case let .typeCallMemberUpdatedEvent(event):
            mergeMembers(event.members)
        case let .typeCallMemberUpdatedPermissionEvent(event):
            capabilitiesByRole = event.capabilitiesByRole
            mergeMembers(event.members)
            update(from: event.call)
        case let .typeCallNotificationEvent(event):
            mergeMembers(event.members)
            update(from: event.call)
        case .typeCallReactionEvent:
            break
        case let .typeCallRecordingStartedEvent(event):
            if recordingState != .recording {
                recordingState = .recording
            }
            if event.recordingType == .composite {
                compositeRecordingStatus = true
            } else if event.recordingType == .individual {
                individualRecordingStatus = true
            } else if event.recordingType == .raw {
                rawRecordingStatus = true
            }
        case let .typeCallRecordingStoppedEvent(event):
            if recordingState != .noRecording {
                recordingState = .noRecording
            }
            if event.recordingType == .composite {
                compositeRecordingStatus = false
            } else if event.recordingType == .individual {
                individualRecordingStatus = false
            } else if event.recordingType == .raw {
                rawRecordingStatus = false
            }
        case let .typeCallRejectedEvent(event):
            update(from: event.call)
        case let .typeCallRingEvent(event):
            update(from: event)
        case let .typeCallSessionEndedEvent(event):
            update(from: event.call)
        case let .typeCallSessionParticipantJoinedEvent(event):
            guard var participants = session?.participants else { break }
            if let index = participants.firstIndex(where: {
                $0.userSessionId == event.participant.userSessionId
            }) {
                participants[index] = event.participant
            } else {
                participants.append(event.participant)
            }
            updateSession(participants: participants)
        case let .typeCallSessionParticipantLeftEvent(event):
            guard var participants = session?.participants else { break }
            participants.removeAll(where: { participant in
                participant.userSessionId == event.participant.userSessionId
            })
            updateSession(participants: participants)
        case let .typeCallSessionStartedEvent(event):
            update(from: event.call)
        case let .typeCallUpdatedEvent(event):
            update(from: event.call)
        case let .typePermissionRequestEvent(event):
            addPermissionRequest(user: event.user.toUser, permissions: event.permissions, requestedAt: event.createdAt)
        case let .typeUnblockedUserEvent(event):
            unblockUser(id: event.user.id)
        case let .typeUpdatedCallPermissionsEvent(event):
            updateOwnCapabilities(event)
        case .typeConnectedEvent:
            // note: connection events are not relevant for call state sync'ing
            break
        case .typeConnectionErrorEvent:
            // note: connection events are not relevant for call state sync'ing
            break
        case .typeCustomVideoEvent:
            // note: custom events are exposed via event subscriptions
            break
        case .typeHealthCheckEvent:
            // note: health checks are not relevant for call state sync'ing
            break
        case .typeCallUserMutedEvent:
            break
        case .typeCallHLSBroadcastingFailedEvent:
            break
        case .typeCallRecordingFailedEvent:
            recordingState = .noRecording
        case .typeCallRecordingReadyEvent:
            break
        case .typeClosedCaptionEvent:
            break
        case .typeCallTranscriptionReadyEvent:
            break
        case .typeCallTranscriptionFailedEvent:
            transcribing = false
        case .typeCallTranscriptionStartedEvent:
            transcribing = true
        case .typeCallTranscriptionStoppedEvent:
            transcribing = false
        case .typeCallMissedEvent:
            break
        case .typeCallRtmpBroadcastStartedEvent:
            broadcasting = true
        case .typeCallRtmpBroadcastStoppedEvent:
            broadcasting = false
        case .typeCallRtmpBroadcastFailedEvent:
            broadcasting = false
        case .typeCallSessionParticipantCountsUpdatedEvent:
            break
        case .typeUserUpdatedEvent:
            break
        case .typeCallClosedCaptionsFailedEvent:
            captioning = false
        case .typeCallClosedCaptionsStartedEvent:
            captioning = true
        case .typeCallClosedCaptionsStoppedEvent:
            captioning = false
        case .typeAppUpdatedEvent:
            break
        case .typeCallFrameRecordingFailedEvent:
            frameRecordingStatus = false
        case .typeCallFrameRecordingFrameReadyEvent:
            // note: captured frames are exposed via event subscriptions
            break
        case .typeCallFrameRecordingStartedEvent:
            frameRecordingStatus = true
        case .typeCallFrameRecordingStoppedEvent:
            frameRecordingStatus = false
        case .typeKickedUserEvent:
            break
        case .typeCallStatsReportReadyEvent:
            break
        case .typeCallUserFeedbackSubmittedEvent:
            break
        case .typeCallModerationBlurEvent:
            break
        case .typeCallModerationWarningEvent:
            break
        }
    }
    
    internal func addPermissionRequest(user: User, permissions: [String], requestedAt: Date) {
        let requests = permissions.map {
            PermissionRequest(
                permission: $0,
                user: user,
                requestedAt: requestedAt,
                onReject: { [weak self] request in
                    Task { @MainActor [weak self, request] in
                        self?.removePermissionRequest(request: request)
                    }
                }
            )
        }
        permissionRequests.append(contentsOf: requests)
    }
    
    internal func removePermissionRequest(request: PermissionRequest) {
        let newPermissionRequests = permissionRequests.filter {
            $0.id != request.id
        }
        self.permissionRequests = newPermissionRequests
    }
    
    internal func blockUser(id: String) {
        if !blockedUserIds.contains(id) {
            blockedUserIds.insert(id)
        }
    }
    
    internal func unblockUser(id: String) {
        blockedUserIds.remove(id)
    }
    
    internal func mergeMembers(_ response: [MemberResponse]) {
        var current = members
        var changed = false
        let membersDict = Dictionary(uniqueKeysWithValues: members.lazy.map { ($0.id, $0) })
        response.forEach {
            guard let m = membersDict[$0.userId] else {
                current.insert($0.toMember, at: 0)
                changed = true
                return
            }
            if m.updatedAt != $0.updatedAt {
                if let index = members.firstIndex(where: { $0.id == m.id }) {
                    current[index] = $0.toMember
                }
                changed = true
            }
        }
        if changed {
            members = current
        }
    }
    
    internal func update(
        from response: GetOrCreateCallResponse,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: response.call, file: file, function: function, line: line)
        mergeMembers(response.members)
        ownCapabilities = response.ownCapabilities
        ringId = response.ringId ?? ringId
    }
    
    internal func update(
        from response: JoinCallResponse,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: response.call, file: file, function: function, line: line)
        mergeMembers(response.members)
        ownCapabilities = response.ownCapabilities
        ringId = response.ringId ?? ringId
        statsCollectionInterval = response.statsOptions.reportingIntervalMs / 1000
        hlsStats = makeHLSStats(from: response)
        // The authenticator rejects invalid grants before this point.
        playbackType = (try? response.playback?.hlsPlaylistURL())
            .map(PlaybackType.hls) ?? .webRTC
    }

    private func makeHLSStats(
        from response: JoinCallResponse
    ) -> HLSStatsAdapter.Configuration? {
        let options = response.statsOptions
        guard
            options.enableHlsStats != false,
            let token = response.playback?.statsToken,
            !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        let seconds = [options.reportingHlsIntervalMs ?? 0, options.reportingIntervalMs]
            .first { $0 > 0 }
            .map { TimeInterval($0) / 1000 } ?? 10
        return HLSStatsAdapter.Configuration(token: token, interval: min(max(seconds, 1), 60))
    }
    
    internal func update(
        from response: GetCallResponse,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: response.call, file: file, function: function, line: line)
        mergeMembers(response.members)
        ownCapabilities = response.ownCapabilities
    }
    
    internal func update(
        from response: CallStateResponseFields,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: response.call, file: file, function: function, line: line)
        mergeMembers(response.members)
        ownCapabilities = response.ownCapabilities
    }
    
    internal func update(
        from response: UpdateCallResponse,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: response.call, file: file, function: function, line: line)
        mergeMembers(response.members)
        ownCapabilities = response.ownCapabilities
    }
    
    internal func update(
        from event: CallCreatedEvent,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: event.call, file: file, function: function, line: line)
        mergeMembers(event.members)
    }
    
    internal func update(
        from event: CallRingEvent,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        update(from: event.call, file: file, function: function, line: line)
        mergeMembers(event.members)
        ringId = event.ringId
    }
    
    internal func update(from response: RingCallResponse) {
        ringId = response.ringId ?? ringId
    }

    internal func update(
        from response: CallResponse,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        custom = response.custom
        createdAt = response.createdAt
        updatedAt = response.updatedAt
        startsAt = response.startsAt
        endedAt = response.endedAt
        createdBy = response.createdBy.toUser
        backstage = response.backstage
        recordingState = response.recording ? .recording : .noRecording
        transcribing = response.transcribing
        captioning = response.captioning
        blockedUserIds = Set(response.blockedUserIds.map { $0 })
        team = response.team
        configureDuration(for: response.session, file: file, function: function, line: line)
        session = response.session
        settings = response.settings
        egress = response.egress
        
        let rtmp = RTMP(
            address: response.ingress.rtmp.address,
            streamKey: streamVideoSession.token.rawValue
        )
        ingress = Ingress(rtmp: rtmp)
    }

    /// Applies an SFU event to the local call state.
    /// `liveEnded` records `liveEndedAt`.
    /// It marks the call backstage only when that setting is enabled.
    /// Any other `callEnded` reason records `endedAt`.
    internal func update(
        from event: Stream_Video_Sfu_Event_SfuEvent.OneOf_EventPayload
    ) {
        switch event {
        case .callEnded(let callEnded):
            if callEnded.reason == .liveEnded {
                markLiveEnded()
            } else {
                endedAt = Date()
            }
        case .error(let error) where error.error.code == .liveEnded:
            markLiveEnded()
        default:
            break
        }
    }

    /// Records the end of the live segment for every participant.
    /// The backstage flag follows `settings.backstage.enabled`.
    private func markLiveEnded() {
        if settings?.backstage.enabled == true {
            backstage = true
        }
        guard let session else { return }
        let updated = CallSessionResponse(
            acceptedBy: session.acceptedBy,
            anonymousParticipantCount: session.anonymousParticipantCount,
            endedAt: session.endedAt,
            id: session.id,
            liveEndedAt: Date(),
            liveStartedAt: session.liveStartedAt,
            missedBy: session.missedBy,
            participants: session.participants,
            participantsCountByRole: session.participantsCountByRole,
            rejectedBy: session.rejectedBy,
            startedAt: session.startedAt,
            timerEndsAt: session.timerEndsAt
        )
        self.session = updated
        configureDuration(for: updated)
    }

    /// Adds ring outcomes without removing updates received over WebSocket.
    internal func update(from ringState: GetCallRingStateResponse) {
        guard let session, session.id == ringState.sessionId else {
            return
        }

        // Keeps the WebSocket's timestamp when both sides know the user.
        let keepCurrent: (Date, Date) -> Date = { current, _ in current }
        let updated = CallSessionResponse(
            acceptedBy: session.acceptedBy.merging(
                ringState.acceptedBy,
                uniquingKeysWith: keepCurrent
            ),
            anonymousParticipantCount: session.anonymousParticipantCount,
            endedAt: session.endedAt
                ?? ringState.sessionEndedAt
                ?? ringState.callEndedAt,
            id: session.id,
            liveEndedAt: session.liveEndedAt,
            liveStartedAt: session.liveStartedAt,
            missedBy: session.missedBy.merging(
                ringState.missedBy,
                uniquingKeysWith: keepCurrent
            ),
            participants: session.participants,
            participantsCountByRole: session.participantsCountByRole,
            rejectedBy: session.rejectedBy.merging(
                ringState.rejectedBy,
                uniquingKeysWith: keepCurrent
            ),
            startedAt: session.startedAt,
            timerEndsAt: session.timerEndsAt
        )

        if session.acceptedBy.isEmpty, !updated.acceptedBy.isEmpty {
            sessionIdWithPolledAccept = session.id
        }
        // Republish unchanged outcomes so a failed join can retry.
        self.session = updated
    }
    
    /// Updates the current `CallSettings` if they differ from the stored value.
    /// - Parameter callSettings: The new `CallSettings` value to apply.
    internal func update(callSettings: CallSettings) {
        guard callSettings != self.callSettings else {
            return
        }
        self.callSettings = callSettings
    }
    
    internal func update(statsReport: CallStatsReport?) {
        self.statsReport = statsReport
    }

    internal func update(closedCaptions: [CallClosedCaption]) {
        self.closedCaptions = closedCaptions
    }

    private func updateOwnCapabilities(_ event: UpdatedCallPermissionsEvent) {
        guard
            event.user.id == streamVideoSession.user.id
        else {
            return
        }
        ownCapabilities = event.ownCapabilities
    }
    
    private func didUpdate(_ newParticipants: [CallParticipant]) {
        // Combine existing and newly added participants.
        let currentParticipantIds = Set(participants.map(\.id))
        let newlyAddedParticipants = Set(newParticipants.map(\.id))
            .subtracting(currentParticipantIds)
            .compactMap { participantsMap[$0] }
        
        // Sort the updated participants.
        let updatedCurrentParticipants: [CallParticipant] = (
            participants
                .compactMap { participantsMap[$0.id] } + newlyAddedParticipants
        )
        .sorted(by: sortComparators)
        
        // Variables to hold segregated participants.
        var remoteParticipants: [CallParticipant] = []
        var activeSpeakers: [CallParticipant] = []
        var screenSharingSession: ScreenSharingSession?
        
        // Segregate participants based on conditions.
        for participant in updatedCurrentParticipants {
            // Check if participant is local or remote.
            if participant.sessionId == sessionId {
                localParticipant = participant
            } else {
                remoteParticipants.append(participant)
            }
            
            // Check if participant is speaking.
            if participant.isSpeaking {
                activeSpeakers.append(participant)
            }
            
            // Check if participant is a dominant speaker.
            if participant.isDominantSpeaker {
                dominantSpeaker = participant
            }
            
            // Check if participant is sharing their screen.
            if let screenshareTrack = participant.screenshareTrack, participant.isScreensharing {
                screenSharingSession = .init(track: screenshareTrack, participant: participant)
            }
        }
        
        // Update the respective class properties.
        participants = updatedCurrentParticipants
        self.screenSharingSession = screenSharingSession
        self.remoteParticipants = remoteParticipants
        self.activeSpeakers = activeSpeakers
    }
    
    func update(transcriptionLanguage: TranscriptionSettings.Language) {
        guard let settings else { return }
        let transcription = settings.transcription
        self.settings = CallSettingsResponse(
            audio: settings.audio,
            backstage: settings.backstage,
            broadcasting: settings.broadcasting,
            encryption: settings.encryption,
            extraOpts: settings.extraOpts,
            frameRecording: settings.frameRecording,
            geofencing: settings.geofencing,
            individualRecording: settings.individualRecording,
            ingress: settings.ingress,
            lifecycle: settings.lifecycle,
            limits: settings.limits,
            rawRecording: settings.rawRecording,
            recording: settings.recording,
            ring: settings.ring,
            screensharing: settings.screensharing,
            session: settings.session,
            thumbnails: settings.thumbnails,
            transcription: TranscriptionSettings(
                closedCaptionMode: transcription.closedCaptionMode,
                language: transcriptionLanguage,
                mode: transcription.mode,
                speechSegmentConfig: transcription.speechSegmentConfig,
                translation: transcription.translation
            ),
            video: settings.video
        )
    }

    private func updateEgress(broadcasting: Bool) {
        guard let egress else { return }
        self.egress = EgressResponse(
            broadcasting: broadcasting,
            compositeRecording: egress.compositeRecording,
            frameRecording: egress.frameRecording,
            hls: egress.hls,
            individualRecording: egress.individualRecording,
            rawRecording: egress.rawRecording,
            rtmps: egress.rtmps
        )
    }

    private func updateSession(participants: [CallParticipantResponse]) {
        guard let session else { return }
        self.session = CallSessionResponse(
            acceptedBy: session.acceptedBy,
            anonymousParticipantCount: session.anonymousParticipantCount,
            endedAt: session.endedAt,
            id: session.id,
            liveEndedAt: session.liveEndedAt,
            liveStartedAt: session.liveStartedAt,
            missedBy: session.missedBy,
            participants: participants,
            participantsCountByRole: session.participantsCountByRole,
            rejectedBy: session.rejectedBy,
            startedAt: session.startedAt,
            timerEndsAt: session.timerEndsAt
        )
    }

    /// A new HLS broadcast has a new playlist URL. While the call plays HLS,
    /// follow it, so the viewer plays the new stream.
    private func followHLSPlaylist(_ playlistUrl: String?) {
        guard
            case let .hls(current) = playbackType,
            let url = playlistUrl?.hlsPlaylistURL,
            url != current
        else { return }
        playbackType = .hls(url)
    }

    private func didUpdate(_ egress: EgressResponse?) {
        broadcasting = egress?.broadcasting ?? false
        let runningStatus = "running"
        // A starting broadcast has empty playlists until its first segment,
        // and an empty variant playlist fails the stream at once. Like web,
        // follow the egress URL only while the egress is running.
        if egress?.hls?.status == runningStatus {
            followHLSPlaylist(egress?.hls?.playlistUrl)
        }
        rawRecordingStatus = egress?.rawRecording?.status == runningStatus
        individualRecordingStatus = egress?.individualRecording?.status == runningStatus
        compositeRecordingStatus = egress?.compositeRecording?.status == runningStatus
        frameRecordingStatus = egress?.frameRecording?.status == runningStatus
    }

    private func configureDuration(
        for session: CallSessionResponse?,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        func reset() {
            durationCancellable?.cancel()
            durationCancellable = nil

            duration = 0
            startedAt = nil
        }

        guard let session else {
            if startedAt == nil {
                reset()
            }
            return
        }

        if session.endedAt != nil {
            reset()
        } else if session.liveEndedAt != nil {
            reset()
        } else if let newStartedAt = session.startedAt ?? session.liveStartedAt {
            guard newStartedAt != startedAt else {
                return
            }

            let now = Date()
            let newDuration = now.timeIntervalSince(newStartedAt).rounded()

            durationCancellable?.cancel()
            durationCancellable = nil
            durationCancellable = DefaultTimer
                .publish(every: 1.0)
                .receive(on: DispatchQueue.main)
                .map { _ in Date().timeIntervalSince(newStartedAt) }
                .assign(to: \.duration, onWeak: self)

            self.duration = newDuration
            self.startedAt = newStartedAt
        } else if startedAt == nil {
            reset()
        }
    }
}

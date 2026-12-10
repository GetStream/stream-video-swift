//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamVideo
import StreamWebRTC
import SwiftUI

// View model that provides methods for views that present a call.
@MainActor
open class CallViewModel: ObservableObject {

    /// Fixed leave reasons emitted by this view model.
    private enum LeaveReason {
        static let joinFailed = "joinFailed"
    }

    @Injected(\.streamVideo) var streamVideo
    @Injected(\.pictureInPictureAdapter) var pictureInPictureAdapter
    @Injected(\.callAudioRecorder) var audioRecorder
    @Injected(\.applicationStateAdapter) var applicationStateAdapter

    /// Provides access to the current call.
    @Published public private(set) var call: Call? {
        didSet {
            guard call?.cId != oldValue?.cId else { return }
            pictureInPictureAdapter.call = call
            lastLayoutChange = Date()
            participantUpdates = call?.state.$participantsMap
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] participants in
                    self?.callParticipants = participants
                })

            blockedUserUpdates = call?.state.$blockedUserIds
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] blockedUserIds in
                    self?.blockedUsers = blockedUserIds.map { User(id: $0) }
                })
            recordingUpdates = call?.state.$recordingState
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] newState in
                    self?.recordingState = newState
                })
            reconnectionUpdates = call?.state.$reconnectionStatus
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] reconnectionStatus in
                    guard let self else { return }
                    // Preserve transitional UI states while the call is still
                    // negotiating or migrating. This avoids collapsing back to
                    // .inCall before the user has actually finished joining.
                    switch reconnectionStatus {
                    case .reconnecting:
                        if callingState != .reconnecting {
                            setCallingState(.reconnecting)
                        }
                    case .disconnected:
                        setCallingState(.inCall)
                    case .migrating:
                        setCallingState(.reconnecting)
                    case .connected:
                        switch callingState {
                        case .joining:
                            break
                        case .outgoing:
                            break
                        default:
                            setCallingState(.inCall)
                        }
                    @unknown default:
                        break
                    }
                })
            screenSharingUpdates = call?.state.$screenSharingSession
                .receive(on: RunLoop.main)
                .sink(receiveValue: { [weak self] screenSharingSession in
                    if screenSharingSession?.participant.id != self?.lastScreenSharingParticipant?.id {
                        self?.lastLayoutChange = Date()
                    }
                    self?.lastScreenSharingParticipant = screenSharingSession?.participant
                })
            callSettingsUpdates = call?
                .state
                .$callSettings
                .receive(on: DispatchQueue.main)
                .assign(to: \.callSettings, onWeak: self)

            // We only update the outgoingCallMembers if they are empty (which
            // means that the call was created externally)
            outgoingCallMembersUpdates = call?
                .state
                .$members
                .filter { [weak self] _ in
                    self?.outgoingCallMembers.isEmpty == true
                        && self?.callingState == .outgoing
                }
                .receive(on: RunLoop.main)
                .assign(to: \.outgoingCallMembers, onWeak: self)
        }
    }

    /// Tracks the current state of a call. It should be used to show different UI in your views.
    @Published public var callingState: CallingState = .idle {
        didSet {
            // When we join a call and then ring, we need to disable the speaker.
            // If the dashboard settings have the speaker on, we need to enable it
            // again when we transition into a call.
            if let temporaryCallSettings, oldValue == .outgoing && callingState == .inCall {
                if temporaryCallSettings.speakerOn {
                    Task {
                        do {
                            try await call?.speaker.enableSpeakerPhone()
                        } catch {
                            log.error("Error enabling the speaker: \(error.localizedDescription)")
                        }
                    }
                }
                self.temporaryCallSettings = nil
            }
            handleRingingEvents()
        }
    }

    /// Optional, has a value if there was an error. You can use it to display more detailed error messages to the users.
    public var error: Error? {
        didSet {
            errorAlertShown = error != nil
            if let error {
                let message = ClientError(with: error).apiError?.message
                    ?? error.localizedDescription
                toast = Toast(style: .error, message: message)
            } else {
                toast = nil
            }
        }
    }

    /// Controls the display of toast messages.
    @Published public var toast: Toast?

    /// If the `error` property has a value, it's true. You can use it to control the visibility of an alert presented to the user.
    @Published public var errorAlertShown = false

    /// Whether the list of participants is shown during the call.
    @Published public var participantsShown = false

    /// Whether the list of participants is shown during the call.
    @Published public var moreControlsShown = false

    /// List of the outgoing call members.
    @Published public var outgoingCallMembers = [Member]()

    /// Dictionary of the call participants.
    @Published public private(set) var callParticipants = [String: CallParticipant]()

    /// Contains info about a participant event. It's reset to nil after 2 seconds.
    @Published public var participantEvent: ParticipantEvent?

    /// Provides information about the current call settings, such as the camera position and whether there's an audio and video turned on.
    @Published public internal(set) var callSettings: CallSettings {
        didSet {
            localCallSettingsChange = true
        }
    }

    /// Whether the call is in minimized mode.
    @Published public var isMinimized = false

    /// `false` by default. It becomes `true` when the current user's local video is shown as a primary view.
    @Published public var localVideoPrimary = false

    /// Whether the UI elements, such as the call controls should be hidden (for example while screensharing).
    @Published public var hideUIElements = false

    /// A list of the blocked users in the call.
    @Published public var blockedUsers = [User]()

    /// The current recording state of the call.
    @Published public var recordingState: RecordingState = .noRecording

    /// The participants layout.
    @Published public private(set) var participantsLayout: ParticipantsLayout {
        didSet {
            if participantsLayout != oldValue {
                lastLayoutChange = Date()
            }
        }
    }

    /// A flag controlling whether picture-in-picture should be enabled for the call. Default value is `true`.
    @Published public var isPictureInPictureEnabled = true

    /// Returns the local participant of the call.
    public var localParticipant: CallParticipant? {
        call?.state.localParticipant
    }

    /// Returns the noiseCancellationFilter if available.
    public var noiseCancellationAudioFilter: AudioFilter? { streamVideo.videoConfig.noiseCancellationFilter }

    /// Optional interceptor invoked after the call join response has been
    /// applied locally but before the SDK treats the call as fully entered.
    ///
    /// Assign this when your app needs to perform readiness work during the
    /// join flow, such as waiting for another participant or validating an
    /// external precondition. Throw from the interceptor to fail the join.
    public var callJoinInterceptor: CallJoinIntercepting?

    private var participantUpdates: AnyCancellable?
    private var blockedUserUpdates: AnyCancellable?
    private var reconnectionUpdates: AnyCancellable?
    private var recordingUpdates: AnyCancellable?
    private var screenSharingUpdates: AnyCancellable?
    private var callSettingsUpdates: AnyCancellable?
    private var outgoingCallMembersUpdates: AnyCancellable?
    private var applicationLifecycleUpdates: AnyCancellable?

    private var ringingCancellable: AnyCancellable?
    /// Preserves the original ring deadline when a failed join retries.
    private var ringingTimeoutDate: Date?
    /// Prevents repeated polls from sending overlapping rejections.
    private var outgoingRejectionTask: Task<Void, Never>?
    private var lastScreenSharingParticipant: CallParticipant?

    private var lastLayoutChange = Date()
    private var acceptCallTask: Task<Void, Never>?
    private var enteringCallTask: Task<Void, Never>?
    private var pendingCall: Call?
    private var participantsSortComparators = defaultSortPreset
    private let callEventsHandler = CallEventsHandler()
    private let disposableBag = DisposableBag()
    /// Bridges CallKit events into the main-actor view model so a CallKit
    /// accept that launches the app can keep the UI in sync until the regular
    /// call state catches up.
    private let callKitServiceObserver = CallKitServiceObserver()

    private lazy var participantEventResetAdapter = ParticipantEventResetAdapter(self)

    /// The variable is `true` if CallSettings have been set on the CallViewModel instance (directly or indirectly).
    /// The variable will be reset to `false` when `leaveCall` will be invoked.
    private(set) var localCallSettingsChange = false

    private var hasAcceptedCall = false
    private var skipCallStateUpdates = false
    private var temporaryCallSettings: CallSettings?

    public var participants: [CallParticipant] {
        let updateParticipants = call?.state.participants ?? []
        return updateParticipants.filter {
            // In Grid layout with less than 3 participants the local user
            // will be presented on the floating video track view. For this
            // reason we filter out the participant to avoid showing them twice.
            if
                participantsLayout == .grid,
                updateParticipants.count <= 3,
                (call?.state.screenSharingSession == nil || call?.state.isCurrentUserScreensharing == true) {
                return $0.id != call?.state.sessionId
            } else {
                return true
            }
        }
    }

    private var automaticLayoutHandling = true

    /// The policy that decides whether the local user should
    /// automatically leave based on participant state changes.
    /// Defaults to ``DefaultParticipantAutoLeavePolicy`` (no-op).
    ///
    /// - Important: Assign a **dedicated** policy instance.
    ///   Do not share the same instance with ``CallKitService``
    ///   because each consumer overwrites `onPolicyTriggered`.
    public var participantAutoLeavePolicy: ParticipantAutoLeavePolicy = DefaultParticipantAutoLeavePolicy() {
        didSet {
            var oldValue = oldValue
            oldValue.onPolicyTriggered = nil
            participantAutoLeavePolicy.onPolicyTriggered = { [weak self] in self?.participantAutoLeavePolicyTriggered() }
        }
    }

    /// Arbitrates the create/hang-up race for the current outgoing ring.
    /// Non-nil only between starting a ringing call and the point where its
    /// outcome (created or rejected) has been resolved; `nil` otherwise so a
    /// stale coordinator never leaks into the next call. See
    /// ``OutgoingRingCreationCoordinator``.
    private var ringCreationCoordinator: OutgoingRingCreationCoordinator?

    /// Replays accept/reject/end from `Call.state.session` after a
    /// reconnect `GET`. Those coordinator events are not resent on the
    /// socket, and `CallViewModel` still joins only from them.
    private lazy var ringingFlowRecoveryAdapter: RingingFlowRecoveryAdapter = .init(
        streamVideo,
        onAccepted: { [weak self] in self?.handleAcceptedEvent($0) },
        onRejected: { [weak self] in self?.handleRejectedEvent($0, callResponse: nil) },
        onEnded: { [weak self] in self?.handleEndedEvent($0) }
    )

    public init(
        participantsLayout: ParticipantsLayout = .grid,
        callSettings: CallSettings? = nil
    ) {
        self.participantsLayout = participantsLayout
        self.callSettings = callSettings ?? .default
        localCallSettingsChange = callSettings != nil

        subscribeToCallEvents()
        subscribeToApplicationLifecycleEvents()

        // As we are setting the value on init, the `didSet` won't trigger, thus
        // we are firing it manually.
        // For any subsequent changes, `didSet` will trigger as expected.
        participantAutoLeavePolicy.onPolicyTriggered = { [weak self] in self?.participantAutoLeavePolicyTriggered() }

        _ = participantEventResetAdapter
        _ = ringingFlowRecoveryAdapter

        // Hop to the main queue before running operators defined inside this
        // @MainActor type. This keeps the pipeline actor-safe and allows the
        // joining screen to appear as soon as CallKit hands us the call.
        var isJoiningFromCallKit = false
        callKitServiceObserver
            .publisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self else { return }

                switch event {
                case let .joining(call):
                    isJoiningFromCallKit = true
                    setCallingState(.joining)
                    self.call = call
                case .joined:
                    isJoiningFromCallKit = false
                    guard let call else { return }
                    // CallKit can report the active call while it still marks
                    // the bridge as `.joining`. Once `.joined` arrives we need
                    // an explicit handoff to let the regular in-call UI take over.
                    setActiveCall(call)
                case .idle where isJoiningFromCallKit:
                    isJoiningFromCallKit = false
                    guard callingState == .joining else { return }
                    setActiveCall(streamVideo.state.activeCall)
                default:
                    break
                }
            }
            .store(in: disposableBag)
    }

    deinit {
        enteringCallTask?.cancel()
        disposableBag.removeAll()
    }

    /// Toggles the state of the camera (visible vs non-visible).
    public func toggleCameraEnabled() {
        guard let call = call else {
            callSettings = callSettings.withUpdatedVideoState(!callSettings.videoOn)
            return
        }
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call.camera.toggle()
                localCallSettingsChange = true
            } catch {
                log.error("Error toggling camera", error: error)
            }
        }
    }

    /// Toggles the state of the microphone (muted vs unmuted).
    public func toggleMicrophoneEnabled() {
        guard let call = call else {
            callSettings = callSettings.withUpdatedAudioState(!callSettings.audioOn)
            return
        }
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call.microphone.toggle()
                localCallSettingsChange = true
            } catch {
                log.error("Error toggling microphone", error: error)
            }
        }
    }

    /// Toggles the camera position (front vs back).
    public func toggleCameraPosition() {
        guard let call = call, callSettings.videoOn else {
            self.callSettings = callSettings.withUpdatedCameraPosition(callSettings.cameraPosition.next())
            return
        }
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call.camera.flip()
                localCallSettingsChange = true
            } catch {
                log.error("Error toggling camera position", error: error)
            }
        }
    }

    /// Enables or disables the audio output.
    public func toggleAudioOutput() {
        guard let call = call else {
            callSettings = callSettings.withUpdatedAudioOutputState(!callSettings.audioOutputOn)
            return
        }
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                if callSettings.audioOutputOn {
                    try await call.speaker.disableAudioOutput()
                } else {
                    try await call.speaker.enableAudioOutput()
                }
                localCallSettingsChange = true
            } catch {
                log.error("Error toggling audio output", error: error)
            }
        }
    }

    /// Enables or disables the speaker.
    public func toggleSpeaker() {
        guard let call = call else {
            callSettings = callSettings.withUpdatedSpeakerState(!callSettings.speakerOn)
            return
        }
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call.speaker.toggleSpeakerPhone()
                localCallSettingsChange = true
            } catch {
                log.error("Error toggling speaker", error: error)
            }
        }
    }

    /// Starts a call with the provided info.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the call.
    ///  - members: list of members that are part of the call.
    ///  - ring: whether the call should ring.
    ///  - maxDuration: An optional integer representing the maximum duration of the call in seconds.
    ///  - maxParticipants: An optional integer representing the maximum number of participants allowed in the call.
    ///  - startsAt: An optional date when the call starts.
    ///  - backstage: An optional request for setting up backstage.
    ///  - highScaleLivestreamPublisherHint: Marks this join as a
    ///   high-scale livestream publisher when backend routing needs it.
    ///  - video: A boolean indicating if the call will be video or only audio. Still requires appropriate
    ///   setting of ``CallSettings`.`
    ///  - encryption: Optional encryption settings applied on get-or-create
    ///   (`auto-on` to require framed AES-GCM E2EE).
    public func startCall(
        callType: String,
        callId: String,
        members: [Member],
        team: String? = nil,
        ring: Bool = false,
        maxDuration: Int? = nil,
        maxParticipants: Int? = nil,
        startsAt: Date? = nil,
        backstage: BackstageSettingsRequest? = nil,
        highScaleLivestreamPublisherHint: Bool? = nil,
        customData: [String: RawJSON]? = nil,
        video: Bool? = nil,
        encryption: EncryptionSettingsRequest? = nil
    ) {
        // Drop any coordinator left over from a previous call so this start
        // begins from a clean `.creating` state.
        ringCreationCoordinator = nil
        outgoingCallMembers = members
        setCallingState(ring ? .outgoing : .joining)
        let membersRequest: [MemberRequest]? = members.isEmpty
            ? nil
            : members.map(\.toMemberRequest)
        if !ring {
            enterCall(
                callType: callType,
                callId: callId,
                members: membersRequest ?? [],
                team: team,
                ring: ring,
                maxDuration: maxDuration,
                maxParticipants: maxParticipants,
                startsAt: startsAt,
                backstage: backstage,
                highScaleLivestreamPublisherHint: highScaleLivestreamPublisherHint,
                customData: customData,
                encryption: encryption
            )
        } else {
            /// If no CallSettings have been provided, we skip passing the default ones, in order to
            /// respect any dashboard changes.
            let callSettings = localCallSettingsChange ? callSettings : nil
            let call = streamVideo.call(
                callType: callType,
                callId: callId,
                callSettings: callSettings
            )
            // Start arbitrating this ring before `create` is kicked off, so a
            // hang-up that arrives during create has a coordinator to talk to.
            ringCreationCoordinator = .init()
            self.call = call
            Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let callData = try await call.create(
                        members: membersRequest,
                        custom: customData,
                        team: team,
                        ring: ring,
                        maxDuration: maxDuration,
                        maxParticipants: maxParticipants,
                        video: video,
                        encryption: encryption
                    )

                    // Create succeeded. Announce it to the coordinator: this
                    // throws `CallAlreadyRejected` if the user hung up while we
                    // were creating, so the ring timer below is only armed for
                    // a call that is genuinely still ringing.
                    try ringCreationCoordinator?.updateStateCreated()
                    ringCreationCoordinator = nil

                    let timeoutSeconds = TimeInterval(
                        callData.settings.ring.autoCancelTimeoutMs / 1000
                    )
                    startTimer(timeout: timeoutSeconds)
                } catch is OutgoingRingCreationCoordinator.CallAlreadyRejected {
                    // Hang-up raced create and could not reject a call that did
                    // not exist yet. The call exists now, so cancel it here to
                    // stop the callee ringing. Best-effort: leave already tore
                    // down local state.
                    ringCreationCoordinator = nil
                    _ = try? await call.reject(reason: RejectCallRequest.Reason.cancel)
                } catch {
                    // Genuine create failure: surface the error and reset UI.
                    ringCreationCoordinator = nil
                    self.error = error
                    setCallingState(.idle)
                    self.call = nil
                }
            }
        }
    }

    /// Joins an existing call with the provided info.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the call.
    ///  - customData: Optional custom payload to associate with the call on creation.
    ///  - encryption: Optional encryption settings applied on get-or-create
    ///   (`auto-on` to require framed AES-GCM E2EE).
    ///  - enableHLSPlayback: Whether the viewer opts in to HLS playback. The
    ///   backend may then send the viewer to HLS instead of WebRTC. The
    ///   default is `false`.
    public func joinCall(
        callType: String,
        callId: String,
        customData: [String: RawJSON]? = nil,
        encryption: EncryptionSettingsRequest? = nil,
        enableHLSPlayback: Bool = false
    ) {
        setCallingState(.joining)
        enterCall(
            callType: callType,
            callId: callId,
            members: [],
            customData: customData,
            encryption: encryption,
            enableHLSPlayback: enableHLSPlayback
        )
    }
    
    /// Joins a call and then rings the specified members.
    /// - Parameters:
    ///   - callType: The type of the call to join (for example, "default").
    ///   - callId: The unique identifier of the call.
    ///   - members: The members who should be rung for this call.
    ///   - team: An optional team identifier to associate with the call.
    ///   - maxDuration: The maximum duration of the call in seconds.
    ///   - maxParticipants: The maximum number of participants allowed in the call.
    ///   - startsAt: An optional scheduled start time for the call.
    ///   - customData: Optional custom payload to associate with the call on creation.
    ///   - video: Optional flag indicating whether the ring should suggest a video call.
    ///   - encryption: Optional encryption settings applied on get-or-create
    ///    (`auto-on` to require framed AES-GCM E2EE).
    public func joinAndRingCall(
        callType: String,
        callId: String,
        members: [Member],
        team: String? = nil,
        maxDuration: Int? = nil,
        maxParticipants: Int? = nil,
        startsAt: Date? = nil,
        customData: [String: RawJSON]? = nil,
        video: Bool? = nil,
        encryption: EncryptionSettingsRequest? = nil
    ) {
        outgoingCallMembers = members
        skipCallStateUpdates = true
        setCallingState(.outgoing)
        let membersRequest: [MemberRequest]? = members.isEmpty
            ? nil
            : members.map(\.toMemberRequest)
        
        if enteringCallTask != nil || callingState == .inCall {
            return
        }
        let call = self.call ?? streamVideo.call(
            callType: callType,
            callId: callId,
            callSettings: callSettings
        )
        pendingCall = call
        enteringCallTask = Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                log.debug("Starting call")
                var settingsRequest: CallSettingsRequest?
                var limits: LimitsSettingsRequest?
                if maxDuration != nil || maxParticipants != nil {
                    limits = .init(maxDurationSeconds: maxDuration, maxParticipants: maxParticipants)
                }
                settingsRequest = .init(encryption: encryption, limits: limits)
                let options = CreateCallOptions(
                    members: membersRequest,
                    custom: customData,
                    settings: settingsRequest,
                    startsAt: startsAt,
                    team: team
                )
                let settings = localCallSettingsChange ? callSettings : nil

                call.updateParticipantsSorting(with: participantsSortComparators)

                let joinResponse = try await call.join(
                    create: true,
                    options: options,
                    ring: false,
                    callSettings: settings,
                    joinInterceptor: callJoinInterceptor
                )
                try Task.checkCancellation()
                
                temporaryCallSettings = call.state.callSettings
                try? await call.speaker.disableSpeakerPhone()
                try Task.checkCancellation()

                try await call.ring(
                    request: .init(membersIds: members.map(\.id).filter { $0 != self.streamVideo.user.id }, video: video)
                )
                try Task.checkCancellation()
                
                let autoCancelTimeoutMs = call.state.settings?.ring.autoCancelTimeoutMs
                    ?? joinResponse.call.settings.ring.autoCancelTimeoutMs
                let timeoutSeconds = TimeInterval(autoCancelTimeoutMs) / 1000
                startTimer(timeout: timeoutSeconds)
                save(call: call)
            } catch {
                guard pendingCall === call, !Task.isCancelled else { return }
                hasAcceptedCall = false
                log.error("Error starting a call", error: error)
                self.error = error
                setCallingState(.idle)
                audioRecorder.stopRecording()
                enteringCallTask = nil
                pendingCall = nil
            }
        }
    }
    
    /// Enters into a lobby before joining a call.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the call.
    ///  - members: list of members that are part of the call.
    public func enterLobby(
        callType: String,
        callId: String,
        members: [Member]
    ) {
        let lobbyInfo = LobbyInfo(callId: callId, callType: callType, participants: members)
        setCallingState(.lobby(lobbyInfo))
        if !localCallSettingsChange {
            Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let call = streamVideo.call(callType: callType, callId: callId)
                    let info = try await call.get()
                    self.callSettings = .init(info.call.settings)
                } catch {
                    log.error(error)
                }
            }
        }
    }

    /// Accepts the call with the provided call id and type.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the call.
    public func acceptCall(
        callType: String,
        callId: String,
        customData: [String: RawJSON]? = nil
    ) {
        acceptCallTask?.cancel()
        let call = streamVideo.call(callType: callType, callId: callId)
        hasAcceptedCall = true
        pendingCall = call
        acceptCallTask = Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call.accept()
                try Task.checkCancellation()

                // Mirror `joinCall` so the incoming UI is dismissed before
                // `enterCall` finishes the async join flow.
                await MainActor.run { self.setCallingState(.joining) }

                enterCall(
                    call: call,
                    callType: callType,
                    callId: callId,
                    members: [],
                    customData: customData,
                    policy: .peerConnectionReadinessAware
                )
            } catch {
                guard !Task.isCancelled, pendingCall === call else { return }
                hasAcceptedCall = false
                pendingCall = nil
                self.error = error
                setCallingState(.idle)
                self.call = nil
            }
        }
    }

    /// Rejects the call with the provided call id and type.
    /// - Parameters:
    ///  - callType: the type of the call.
    ///  - callId: the id of the call.
    public func rejectCall(
        callType: String,
        callId: String
    ) {
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let call = streamVideo.call(callType: callType, callId: callId)
            let rejectionReason = await streamVideo
                .rejectionReasonProvider
                .reason(for: call.cId, ringTimeout: false)
            log.debug(
                """
                Rejecting with reason: \(rejectionReason ?? "nil")
                call:\(call.callId)
                callType: \(call.callType)
                ringTimeout: \(false)
                """
            )
            _ = try? await call.reject(reason: rejectionReason)
            setCallingState(.idle)
        }
    }

    /// Changes the track visibility for a participant (not visible if they go off-screen).
    /// - Parameters:
    ///  - participant: the participant whose track visibility would be changed.
    ///  - isVisible: whether the track should be visible.
    public func changeTrackVisibility(for participant: CallParticipant, isVisible: Bool) {
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await call?.changeTrackVisibility(for: participant, isVisible: isVisible)
        }
    }

    /// Updates the track size for the provided participant.
    /// - Parameters:
    ///  - trackSize: the size of the track in points. The SDK converts it
    ///    to pixels before it requests the video from the SFU.
    ///  - participant: the call participant.
    public func updateTrackSize(_ trackSize: CGSize, for participant: CallParticipant) {
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            log.debug("Updating track size for participant \(participant.name) to \(trackSize)")
            await call?.updateTrackSize(trackSize, for: participant)
        }
    }

    /// Starts screensharing for the current call.
    /// - Parameters:
    ///   - type: The screensharing type (in-app or broadcasting).
    ///   - includeAudio: Whether to capture app audio during screensharing.
    ///     Only valid for `.inApp`; ignored otherwise.
    public func startScreensharing(type: ScreensharingType, includeAudio: Bool = true) {
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                await disablePictureInPictureIfRequired(type)
                try await call?.startScreensharing(type: type, includeAudio: includeAudio)
            } catch {
                log.error(error)
            }
        }
    }

    public func stopScreensharing() {
        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await call?.stopScreensharing()
            } catch {
                log.error(error)
            }
        }
    }

    /// Hangs up from the active call.
    ///
    /// - Parameter reason: Optional reason forwarded to ``Call/leave(reason:)``
    ///   so the SFU receives context about why the call ended.
    public func hangUp(reason: String? = nil) {
        handleCallHangUp(ringTimeout: false, reason: reason)
    }

    /// Sets a video filter for the current call.
    /// - Parameter videoFilter: the video filter to be set.
    public func setVideoFilter(_ videoFilter: VideoFilter?) {
        call?.setVideoFilter(videoFilter)
    }

    /// Updates the participants layout.
    /// - Parameter participantsLayout: the new participants layout.
    public func update(participantsLayout: ParticipantsLayout) {
        automaticLayoutHandling = false
        self.participantsLayout = participantsLayout
    }

    public func setActiveCall(
        _ call: Call?,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        log.debug(
            "Will setActiveCall to cID:\(call?.cId ?? "-")",
            functionName: function,
            fileName: file,
            lineNumber: line
        )

        if let call, (callingState != .inCall || self.call?.cId != call.cId) {
            // Preserve the explicit joining state while the CallKit-triggered
            // join flow is still restoring. Without this, restoring activeCall
            // can jump straight to .inCall and skip the joining screen.
            switch callKitServiceObserver.value {
            case .joining:
                setCallingState(.joining)
            default:
                if !skipCallStateUpdates {
                    setCallingState(.inCall)
                }
            }
            self.call = call
        } else if call == nil, callingState != .idle {
            guard case .joining = callKitServiceObserver.value else {
                setCallingState(.idle)
                Task { @MainActor in
                    self.call = nil
                }
                return
            }

            // During a CallKit cold start the UI can ask for the active call
            // before `StreamVideo.state.activeCall` has caught up. Preserve the
            // CallKit-driven `.joining` state until the regular WS/state
            // pipeline catches up and drives the terminal transition.
        }
    }

    /// Updates the participants sorting.
    /// - Parameter participantsSortComparators: the new sort comparators.
    public func update(participantsSortComparators: [StreamSortComparator<CallParticipant>]) {
        self.participantsSortComparators = participantsSortComparators
    }

    // MARK: - private

    func setCallingState(
        _ newValue: CallingState,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        guard callingState != newValue else {
            return
        }
        log.debug(
            "CallingState will be updated \(callingState) → \(newValue)",
            functionName: function,
            fileName: file,
            lineNumber: line
        )
        guard !Thread.isMainThread else {
            callingState = newValue
            return
        }
        Task { @MainActor in
            setCallingState(
                newValue,
                file: file,
                function: function,
                line: line
            )
        }
    }

    /// Leaves the current call.
    private func leaveCall(
        reason: String?,
        initiator: Call.LeaveInitiator = .user
    ) {
        log.debug("Leaving call")
        let callToLeave = pendingCall ?? call
        acceptCallTask?.cancel()
        acceptCallTask = nil
        enteringCallTask?.cancel()
        enteringCallTask = nil
        participantUpdates?.cancel()
        participantUpdates = nil
        blockedUserUpdates?.cancel()
        blockedUserUpdates = nil
        automaticLayoutHandling = true
        reconnectionUpdates?.cancel()
        reconnectionUpdates = nil
        screenSharingUpdates?.cancel()
        screenSharingUpdates = nil
        recordingUpdates?.cancel()
        recordingUpdates = nil
        skipCallStateUpdates = false
        temporaryCallSettings = nil
        lastScreenSharingParticipant = nil
        callToLeave?.leave(initiator: initiator, reason: reason)
        pendingCall = nil

        pictureInPictureAdapter.call = nil
        pictureInPictureAdapter.sourceView = nil

        call = nil
        callParticipants = [:]
        outgoingCallMembers = []
        setCallingState(.idle)
        isMinimized = false
        localVideoPrimary = false
        hasAcceptedCall = false
        audioRecorder.stopRecording()

        // Reset the CallSettings so that the next Call will be joined
        // with either new overrides or the values provided from the API.
        callSettings = .default
        localCallSettingsChange = false
    }

    private func enterCall(
        call: Call? = nil,
        callType: String,
        callId: String,
        members: [MemberRequest],
        team: String? = nil,
        ring: Bool = false,
        maxDuration: Int? = nil,
        maxParticipants: Int? = nil,
        startsAt: Date? = nil,
        backstage: BackstageSettingsRequest? = nil,
        highScaleLivestreamPublisherHint: Bool? = nil,
        customData: [String: RawJSON]? = nil,
        policy: WebRTCJoinPolicy = .default,
        encryption: EncryptionSettingsRequest? = nil,
        enableHLSPlayback: Bool = false,
        resumesRingingOnFailure: Bool = false
    ) {
        if enteringCallTask != nil || callingState == .inCall {
            return
        }
        let resolvedCall = call ?? streamVideo.call(
            callType: callType,
            callId: callId,
            callSettings: callSettings
        )
        pendingCall = resolvedCall
        enteringCallTask = Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                log.debug("Starting call")
                var settingsRequest: CallSettingsRequest?
                var limits: LimitsSettingsRequest?
                if maxDuration != nil || maxParticipants != nil {
                    limits = .init(maxDurationSeconds: maxDuration, maxParticipants: maxParticipants)
                }
                settingsRequest = .init(
                    backstage: backstage,
                    encryption: encryption,
                    limits: limits
                )
                let options = CreateCallOptions(
                    members: members,
                    custom: customData,
                    settings: settingsRequest,
                    startsAt: startsAt,
                    team: team,
                    highScaleLivestreamPublisherHint: highScaleLivestreamPublisherHint
                )
                let settings = localCallSettingsChange ? callSettings : nil

                resolvedCall.updateParticipantsSorting(with: participantsSortComparators)

                try await resolvedCall.join(
                    create: true,
                    options: options,
                    ring: ring,
                    callSettings: settings,
                    policy: policy,
                    enableHLSPlayback: enableHLSPlayback,
                    joinInterceptor: callJoinInterceptor
                )
                try Task.checkCancellation()
                save(call: resolvedCall)
            } catch {
                guard pendingCall === resolvedCall, !Task.isCancelled else { return }
                hasAcceptedCall = false
                if error is CancellationError {
                    enteringCallTask = nil
                    pendingCall = nil
                    return
                }
                if resumesRingingOnFailure, resumeRinging(resolvedCall) {
                    log.error("Failed to join an accepted call", error: error)
                    enteringCallTask = nil
                    pendingCall = nil
                    return
                }
                log.error("Error starting a call", error: error)
                self.error = error
                if resumesRingingOnFailure {
                    // Stop ring observers when accepted-call recovery is over.
                    leaveCall(reason: LeaveReason.joinFailed, initiator: .sdkError)
                }
                setCallingState(.idle)
                audioRecorder.stopRecording()
                enteringCallTask = nil
                pendingCall = nil
            }
        }
    }

    private func save(call: Call) {
        guard pendingCall === call else { return }
        pendingCall = nil
        enteringCallTask = nil
        hasAcceptedCall = false
        setActiveCall(call)
        log.debug("Started call")
    }

    private func handleRingingEvents() {
        if callingState != .outgoing {
            ringingCancellable?.cancel()
            ringingCancellable = nil
        }
    }

    private func startTimer(timeout: TimeInterval) {
        ringingTimeoutDate = Date().addingTimeInterval(timeout)
        ringingCancellable = Foundation
            .Timer
            .publish(every: timeout, on: .main, in: .default)
            .autoconnect()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                log.debug("Detected ringing timeout, hanging up...")
                handleCallHangUp(ringTimeout: true)
            }
    }

    /// Resumes ringing after a failed join, keeping the original deadline.
    private func resumeRinging(_ call: Call) -> Bool {
        // An expired deadline can cause a timeout and failed-join loop.
        guard
            streamVideo.state.ringingCall === call,
            let ringingTimeoutDate,
            ringingTimeoutDate > Date()
        else {
            return false
        }
        setCallingState(.outgoing)
        // Resume with remaining time; the timer requires a positive interval.
        startTimer(timeout: max(ringingTimeoutDate.timeIntervalSinceNow, 0.1))
        return true
    }

    private func handleCallHangUp(
        ringTimeout: Bool = false,
        reason: String? = nil
    ) {
        let initiator: Call.LeaveInitiator = ringTimeout ? .sdkError : .user
        let leaveReason = reason ?? (ringTimeout ? "ringTimeout" : nil)
        if skipCallStateUpdates {
            skipCallStateUpdates = false
        }
        guard
            let call,
            callingState == .outgoing
        else {
            leaveCall(reason: leaveReason, initiator: initiator)
            return
        }
        // The first session may arrive after hang-up starts.
        let sessionId = call.state.session?.id

        Task(disposableBag: disposableBag, priority: .userInitiated) { [weak self] in
            guard let self else { return }

            do {
                if ringTimeout, joinAcceptedOutgoingCall(call) { return }
                // Tell the coordinator the user hung up. If create is still in
                // flight this throws `CallNotCreatedYet`, and we defer the
                // cancel to the create path instead of rejecting a call the
                // backend does not know about yet.
                try ringCreationCoordinator?.updateStateRejected()
                let rejectionReason = await streamVideo
                    .rejectionReasonProvider
                    .reason(for: call.cId, ringTimeout: ringTimeout)
                // A delayed cancellation must not leave a replacement session.
                guard self.call === call,
                      sessionId == nil || call.state.session?.id == sessionId else { return }
                guard callingState == .outgoing else {
                    // Honor the user's hang-up even if acceptance started a join.
                    if !ringTimeout { leaveCall(reason: leaveReason, initiator: initiator) }
                    return
                }
                if ringTimeout, joinAcceptedOutgoingCall(call) { return }
                log.debug(
                    """
                    Rejecting with reason: \(rejectionReason ?? "nil")
                    call:\(call.callId)
                    callType: \(call.callType)
                    ringTimeout: \(ringTimeout)
                    """
                )
                try await call.reject(reason: rejectionReason)
            } catch is OutgoingRingCreationCoordinator.CallNotCreatedYet {
                // Expected during the race: the create path owns the cancel and
                // will issue it as soon as create completes, so we only log.
                log.warning(
                    """
                    Call was hung up before create completed. It will be \
                    rejected immediately once create finishes.
                    """
                )
            } catch {
                log.error(error)
            }

            guard self.call === call,
                  sessionId == nil || call.state.session?.id == sessionId,
                  !ringTimeout || callingState == .outgoing else { return }
            if ringTimeout, joinAcceptedOutgoingCall(call) { return }
            leaveCall(reason: leaveReason, initiator: initiator)
        }
    }

    /// Handles timeout acceptance through the existing join recovery path.
    private func joinAcceptedOutgoingCall(_ call: Call) -> Bool {
        guard
            self.call === call,
            callingState == .outgoing,
            call.state.session?.acceptedBy.keys.contains(where: { $0 != streamVideo.user.id }) == true
        else { return false }
        handleAcceptedEvent(.accepted(.init(callCid: call.cId, user: nil, action: .accept)))
        return true
    }

    private func subscribeToCallEvents() {
        streamVideo
            .eventPublisher()
            .receive(on: DispatchQueue.main) // Required because CallViewModel is isolated on MainActor
            .sink { [weak self] event in
                guard let self else { return }
                if let callEvent = callEventsHandler.checkForCallEvents(from: event) {
                    switch callEvent {
                    case let .incoming(incomingCall):
                        let currentUserId = streamVideo.user.id
                        Task { @MainActor [weak self] in
                            if incomingCall.caller.id != currentUserId {
                                let isAppActive = UIApplication.shared.applicationState == .active
                                // TODO: implement holding a call.
                                if self?.callingState == .idle && isAppActive {
                                    self?.setCallingState(.incoming(incomingCall))
                                    /// We start the ringing timer, so we can cancel when the timeout
                                    /// is over.
                                    self?.startTimer(timeout: incomingCall.timeout)
                                }
                            }
                        }
                    case .accepted:
                        handleAcceptedEvent(callEvent)
                    case .rejected:
                        if case let .typeCallRejectedEvent(rejectedEvent) = event {
                            handleRejectedEvent(callEvent, callResponse: rejectedEvent.call)
                        }
                    case .ended:
                        handleEndedEvent(callEvent)
                    case let .userBlocked(callEventInfo):
                        if
                            callEventInfo.user?.id == streamVideo.user.id,
                            callEventInfo.callCid == call?.cId {
                            leaveCall(reason: "call.blocked_user", initiator: .remoteEvent)
                        }
                    case .userUnblocked:
                        break
                    case .sessionStarted:
                        break
                    }
                } else if
                    let participantEvent = callEventsHandler.checkForParticipantEvents(from: event),
                    participantEvent.callCid == call?.cId {
                    guard participants.count < 25 else {
                        log.debug("Skipping participant events for big calls")
                        return
                    }

                    Task(disposableBag: disposableBag, priority: .userInitiated) { @MainActor [weak self] in
                        self?.participantEvent = participantEvent
                    }
                }
            }
            .store(in: disposableBag)
    }

    private func handleAcceptedEvent(_ callEvent: CallEvent) {
        guard case let .accepted(event) = callEvent else {
            return
        }

        switch callingState {
        case let .incoming(incomingCall):
            guard
                event.callCid == callCid(from: incomingCall.id, callType: incomingCall.type),
                event.user?.id == streamVideo.user.id,
                hasAcceptedCall == false
            else {
                break
            }
            setActiveCall(call)
        case .outgoing where call?.cId == event.callCid:
            // Mirror `joinCall` so the incoming UI is dismissed before
            // `enterCall` finishes the async join flow, which may now be
            // delayed by a `callJoinInterceptor`.
            setCallingState(.joining)

            skipCallStateUpdates = false
            enterCall(
                call: call,
                callType: event.type,
                callId: event.callId,
                members: [],
                policy: .peerConnectionReadinessAware,
                resumesRingingOnFailure: true
            )
        default:
            break
        }
    }

    private func handleRejectedEvent(
        _ callEvent: CallEvent,
        callResponse: CallResponse?
    ) {
        guard case let .rejected(event) = callEvent else {
            return
        }

        switch callingState {
        case let .incoming(incomingCall) where event.callCid == callCid(from: incomingCall.id, callType: incomingCall.type):
            let isCurrentUserRejection = event.user?.id == streamVideo.user.id
            let isCallCreatorRejection = event.user?.id == incomingCall.caller.id

            guard
                (isCurrentUserRejection || isCallCreatorRejection)
            else {
                return
            }

            if hasAcceptedCall, isCallCreatorRejection {
                let session = callResponse?.session ?? pendingCall?.state.session
                guard session?.shouldAbortOnCreatorRejection(
                    creatorId: incomingCall.caller.id,
                    currentUserId: streamVideo.user.id
                ) ?? true else {
                    return
                }
                leaveCall(reason: "call.rejected", initiator: .remoteEvent)
                return
            }

            setActiveCall(call)
        case .joining:
            // Only tear down an in-app accept; CallKit owns its own answer.
            guard
                hasAcceptedCall,
                let joiningCall = pendingCall,
                joiningCall.cId == event.callCid,
                let creatorId = callResponse?.createdBy.id ?? joiningCall.state.createdBy?.id,
                event.user?.id == creatorId
            else {
                return
            }

            let session = callResponse?.session ?? joiningCall.state.session
            guard session?.shouldAbortOnCreatorRejection(
                creatorId: creatorId,
                currentUserId: streamVideo.user.id
            ) ?? true else {
                return
            }

            leaveCall(reason: "call.rejected", initiator: .remoteEvent)
        case .outgoing where call?.cId == event.callCid:
            guard let outgoingCall = call else {
                return
            }
            let outgoingMembersCount = outgoingCallMembers.filter { $0.id != streamVideo.user.id }.count
            let rejections = {
                if outgoingMembersCount == 1, event.user?.id != streamVideo.user.id {
                    return 1
                } else {
                    return outgoingCall.state.session?.rejectedBy.count ?? 0
                }
            }()
            let accepted = outgoingCall.state.session?.acceptedBy.count ?? 0
            if accepted == 0, rejections >= outgoingMembersCount {
                guard outgoingRejectionTask == nil else {
                    return
                }
                if skipCallStateUpdates {
                    skipCallStateUpdates = false
                    setCallingState(.idle)
                }
                outgoingRejectionTask = Task(
                    disposableBag: disposableBag,
                    priority: .userInitiated
                ) { [weak self] in
                    _ = try? await outgoingCall.reject(
                        reason: "Call rejected by all \(outgoingMembersCount) outgoing call members."
                    )
                    self?.leaveCall(reason: "call.rejected", initiator: .remoteEvent)
                    // Clear after leaving so another poll cannot reject again.
                    self?.outgoingRejectionTask = nil
                }
            }
        default:
            break
        }
    }

    /// Handles a call end event and updates the VM state.
    ///
    /// Incoming events for the currently presented incoming call call `setActiveCall`,
    /// while any event whose `callCid` matches the active call id triggers `leaveCall()`.
    ///
    /// - Parameter callEvent: The received call event payload.
    private func handleEndedEvent(_ callEvent: CallEvent) {
        guard
            case let .ended(event) = callEvent
        else {
            return
        }

        switch callingState {
        case .incoming(let incomingCall):
            let incomingCallCID = callCid(
                from: incomingCall.id,
                callType: incomingCall.type
            )

            if incomingCallCID == event.callCid {
                setActiveCall(call)
            }

        default:
            if call?.cId == event.callCid {
                leaveCall(reason: "call.ended", initiator: .remoteEvent)
            }
        }
    }

    private func participantAutoLeavePolicyTriggered() {
        leaveCall(reason: "auto-leave", initiator: .app)
    }

    private func subscribeToApplicationLifecycleEvents() {
        applicationLifecycleUpdates = applicationStateAdapter
            .statePublisher
            .filter { $0 == .foreground }
            .sink { [weak self] _ in self?.applicationDidBecomeActive() }
    }

    private func applicationDidBecomeActive() {
        guard let call else { return }

        let tracksToBeActivated = call
            .state
            .participants
            .filter { $0.hasVideo && $0.track?.isEnabled == false }

        guard !tracksToBeActivated.isEmpty else {
            log.debug("\(type(of: self)) application lifecycle observer found no tracks to activate.")
            return
        }

        log.debug(
            """
            \(tracksToBeActivated.count) tracks have been deactivate while in background 
            and now the app is active need to be activated again.
            """
        )

        tracksToBeActivated.forEach { $0.track?.isEnabled = true }
    }

    /// Disables Picture-in-Picture mode when in-app screen sharing is initiated.
    ///
    /// This method ensures compatibility between screen sharing and Picture-in-Picture features
    /// by automatically disabling PiP when in-app screen sharing is started.
    ///
    /// - Parameter type: The type of screen sharing being initiated (in-app or broadcast).
    ///
    /// - Important: In-app screen sharing and Picture-in-Picture are mutually exclusive features.
    /// When using in-app screen sharing, PiP will be automatically disabled to prevent conflicts.
    /// Consider using broadcast screen sharing if you need to maintain PiP functionality.
    ///
    /// - Note: This method only takes action when:
    ///   - The screen sharing type is `.inApp`
    ///   - Picture-in-Picture is currently enabled
    ///
    /// For more information, see [Screen Sharing Documentation](https://getstream.io/video/docs/ios/advanced/screensharing/#broadcasting)
    private func disablePictureInPictureIfRequired(_ type: ScreensharingType) async {
        guard type == .inApp, isPictureInPictureEnabled else {
            return
        }

        _ = await Task { @MainActor in
            pictureInPictureAdapter.call = nil
            pictureInPictureAdapter.sourceView = nil
            isPictureInPictureEnabled = false
        }.result

        log.warning(
            "InApp screenSharing and Picture-in-Picture are mutually exclusive features. In order to allow the inApp screenSharing operation to go through, we automatically disabled the Picture-in-Picture feature. We recommend transition to a different method to share your screen in your app (e.g. broadcast). You can find more information here: https://getstream.io/video/docs/ios/advanced/screensharing/#broadcasting"
        )
    }
}

/// The state of the call.
public enum CallingState: Equatable, CustomStringConvertible, Sendable {
    /// Call is not started (idle state).
    case idle
    /// The user is in a waiting room.
    case lobby(LobbyInfo)
    /// There's an incoming call.
    case incoming(IncomingCall)
    /// There's an outgoing call.
    case outgoing
    /// The user is joining a call.
    case joining
    /// The user is in a call.
    case inCall
    /// The user is trying to reconnect to a call.
    case reconnecting

    public var description: String {
        switch self {
        case .idle:
            return ".idle"
        case let .lobby(lobbyInfo):
            return ".lobby(type:\(lobbyInfo.callType), id:\(lobbyInfo.callId))"
        case let .incoming(incomingCall):
            return ".incoming(type:\(incomingCall.type), id:\(incomingCall.id))"
        case .outgoing:
            return ".outgoing"
        case .joining:
            return ".joining"
        case .inCall:
            return ".inCall"
        case .reconnecting:
            return ".reconnecting"
        }
    }
}

public struct LobbyInfo: Equatable, Sendable {
    public let callId: String
    public let callType: String
    public let participants: [Member]
}

public enum ParticipantsLayout {
    case grid
    case spotlight
    case fullScreen
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import CallKit
import Combine
import Foundation
import StreamCore
import StreamWebRTC

/// Manages CallKit integration for VoIP calls.
open class CallKitService: NSObject, CXProviderDelegate, @unchecked Sendable {

    struct MuteRequest: Equatable {
        var callUUID: UUID
        var isMuted: Bool
    }

    @Injected(\.callCache) private var callCache
    @Injected(\.uuidFactory) private var uuidFactory
    @Injected(\.currentDevice) private var currentDevice
    @Injected(\.audioStore) private var audioStore
    @Injected(\.permissions) private var permissions
    @Injected(\.applicationStateAdapter) private var applicationStateAdapter
    private let disposableBag = DisposableBag()

    /// Represents a call that is being managed by the service.
    final class CallEntry: Equatable, @unchecked Sendable {
        var call: Call
        var callUUID: UUID
        var createdBy: User?
        var hasBeenAnswered: Bool = false
        var ringingTimedOut: Bool = false
        var isEndedElsewhere: Bool = false
        var leaveReason: String?
        /// The answer action that owns the join of this call.
        var answerAction: CXAnswerCallAction?
        @Atomic var leaveInitiator: Call.LeaveInitiator = .callkit

        init(
            call: Call,
            callUUID: UUID = .init()
        ) {
            self.call = call
            self.callUUID = callUUID
        }

        static func == (
            lhs: CallKitService.CallEntry,
            rhs: CallKitService.CallEntry
        ) -> Bool {
            lhs.call.cId == rhs.call.cId
                && lhs.callUUID == rhs.callUUID
        }
    }

    /// A pushed call that waits for `streamVideo` to be set.
    private final class PendingCall {
        let cid: String
        var answerAction: CXAnswerCallAction?
        var timeout: TimerControl?
        /// Whether CallKit accepted the report of the call.
        var isReported = false

        init(cid: String) { self.cid = cid }
    }

    /// How a pushed call continues once it has been reserved.
    private enum IncomingCallRoute {
        /// The call has an entry and a client. Fetch it now.
        case handle(CallEntry, StreamVideo)
        /// A pending call or an earlier push owns the next step.
        case wait
        /// The cid can't identify a call.
        case invalid
    }

    /// The outcome of one locked reservation step.
    private enum Reservation {
        case reserved(UUID, IncomingCallRoute)
        /// A pending call was added. It needs its timeout.
        case pending(UUID)
        /// A client exists, so the call must be built outside the lock.
        case needsCall(StreamVideo)
    }

    /// What an answer action finds for its call UUID.
    private enum AnswerTarget {
        case entry(CallEntry)
        case held
        case rejected
    }

    /// Current `StreamVideo` client. Update when user logs in.
    ///
    /// Setting it promotes the reported pending calls. Setting it to `nil`
    /// fails the pending and the still ringing calls.
    public var streamVideo: StreamVideo? {
        get { storageAccessQueue.sync { _streamVideo } }
        set {
            let failed = storageAccessQueue.sync { () -> [(UUID, PendingCall?)] in
                _streamVideo = newValue
                return newValue == nil ? takeUnansweredCalls() : []
            }
            let promotion = promoteReadyPendingCalls()
            didUpdate(newValue)
            start(promotion)
            if newValue == nil {
                // No call rings without a client. A stale timer must not end
                // a later call with the same cid.
                ringingTimerCancellable = nil
            }
            failed.forEach { fail($0.0, pendingCall: $0.1) }
        }
    }

    /// Describes the CallKit-driven lifecycle that the UI mirrors while the
    /// app is restoring after a system action.
    public enum Event {
        /// No CallKit transition currently needs to drive the UI.
        case idle

        /// CallKit accepted the call and the SDK is about to start joining it.
        case accept

        /// The SDK is joining a call that was accepted from CallKit.
        ///
        /// The associated `Call` lets the UI bind to the accepted call
        /// immediately during a cold start, before the regular SDK state has
        /// fully restored the active call.
        case joining(Call)

        /// The CallKit-triggered join flow completed successfully.
        case joined

        /// The CallKit-managed call was declined or ended before joining.
        case reject
    }

    /// Stores the latest CallKit lifecycle event so late subscribers can align
    /// their UI with an in-flight system action.
    let eventPipelineSubject: CurrentValueSubject<Event, Never>

    /// Publishes CallKit lifecycle events that temporarily drive UI state while
    /// the SDK restores its regular call state.
    public let eventPipeline: AnyPublisher<Event, Never>

    /// The unique identifier for the call.
    open var callId: String {
        if let active, let callEntry = callEntry(for: active) {
            return callEntry.call.callId
        } else {
            return ""
        }
    }

    /// The type of call.
    open var callType: String {
        if let active, let callEntry = callEntry(for: active) {
            return callEntry.call.callType
        } else {
            return ""
        }
    }

    /// The icon data for the call template.
    open var iconTemplateImageData: Data?
    /// The ringtone sound to use for CallKit ringing calls.
    open var ringtoneSound: String?
    /// Whether the call can be held on its own or swapped with another call.
    /// - Important: Holding a call isn't supported yet!
    open var supportsHolding: Bool = false
    /// Whether video is supported. If true, CallKit push titles add "Video";
    /// otherwise "Audio". Default is `false`.
    open var supportsVideo: Bool = false
    /// Whether calls received will be showing in Recents app.
    open var includesCallsInRecents: Bool = true

    /// Policy for handling calls when mic permission is missing while the app
    /// runs in the background. See `CallKitMissingPermissionPolicy`.
    open var missingPermissionPolicy: CallKitMissingPermissionPolicy = .none

    /// The policy that decides whether CallKit-managed calls
    /// should leave automatically when participant state changes.
    ///
    /// - Important: Assign a **dedicated** policy instance.
    ///   Do not share the same instance with ``CallViewModel``
    ///   because each consumer overwrites `onPolicyTriggered`.
    open var participantAutoLeavePolicy: ParticipantAutoLeavePolicy = LastParticipantAutoLeavePolicy() {
        didSet {
            var oldValue = oldValue
            oldValue.onPolicyTriggered = nil
            participantAutoLeavePolicy.onPolicyTriggered = { [weak self] in
                self?.participantAutoLeavePolicyTriggered()
            }
        }
    }

    /// Optional interceptor invoked after the call join response has been
    /// applied locally but before the SDK treats the call as fully entered.
    ///
    /// Assign this when your app needs to perform readiness work during the
    /// join flow, such as waiting for another participant or validating an
    /// external precondition. Throw from the interceptor to fail the join.
    public var callJoinInterceptor: CallJoinIntercepting?

    var callSettings: CallSettings?

    /// Seconds a pushed call waits for `streamVideo` before it is failed.
    var pendingIncomingCallTimeout: TimeInterval = 30

    /// The call controller used for managing calls.
    open internal(set) lazy var callController = CXCallController()
    /// The call provider responsible for handling call-related actions.
    open internal(set) lazy var callProvider = buildProvider()

    /// `storageAccessQueue` guards the client, the call entries and the
    /// pending calls, so each decision about them is one locked step. Side
    /// effects run after the lock is released.
    private var _streamVideo: StreamVideo?
    private var _storage: [UUID: CallEntry] = [:]
    private var _pendingStorage: [UUID: PendingCall] = [:]
    private let storageAccessQueue: UnfairQueue = .init()
    private var active: UUID?

    var callCount: Int { storageAccessQueue.sync { _storage.count } }

    private var callEndedNotificationCancellable: AnyCancellable?
    private var ringingTimerCancellable: AnyCancellable?

    private let muteActionSubject = PassthroughSubject<MuteRequest, Never>()
    private var muteActionCancellable: AnyCancellable?
    private let muteProcessingQueue = OperationQueue(maxConcurrentOperationCount: 1)
    private var isMuted: Bool?

    /// Initialize.
    override public init() {
        // Start from an explicit idle state so observers can safely read the
        // latest CallKit bridge state before any system action arrives.
        let eventPipelineSubject = CurrentValueSubject<Event, Never>(.idle)
        self.eventPipelineSubject = eventPipelineSubject
        self.eventPipeline = eventPipelineSubject.eraseToAnyPublisher()

        super.init()

        // Subscribe to the call ended notification.
        callEndedNotificationCancellable = NotificationCenter
            .default
            .publisher(for: Notification.Name(CallNotification.callEnded))
            .compactMap { $0.object as? Call }
            .sink {
                [weak self] in self?.callEnded(
                    $0.cId,
                    ringingTimedOut: false,
                    leaveReason: StreamRejectionReasonProvider
                        .HandledCallReason
                        .callEndedLocally
                        .rawValue
                )
            }

        /// - Important:
        /// It used to debounce System's attempts to mute/unmute the call. It seems that the system
        /// performs rapid mute/unmute attempts when the call is being joined or moving to foreground.
        /// The observation below is in place to guard and normalise those attempts to avoid
        /// - rapid speaker and mic toggles
        /// - unnecessary attempts to mute/unmute the mic
        muteActionCancellable = muteActionSubject
            .removeDuplicates()
            .filter { [weak self] _ in self?.applicationStateAdapter.state != .foreground }
            .debounce(for: 0.5, scheduler: DispatchQueue.global(qos: .userInteractive))
            .sink { [weak self] in self?.performMuteRequest($0) }

        participantAutoLeavePolicy.onPolicyTriggered = { [weak self] in
            self?.participantAutoLeavePolicyTriggered()
        }
    }

    /// Report an incoming call to CallKit.
    open func reportIncomingCall(
        _ cid: String,
        localizedCallerName: String,
        callerId: String,
        hasVideo: Bool = false,
        completion: @Sendable @escaping (Error?) -> Void
    ) {
        let (callUUID, callUpdate, route) = buildCallUpdate(
            cid: cid,
            localizedCallerName: localizedCallerName,
            callerId: callerId,
            hasVideo: hasVideo
        )

        callProvider.reportNewIncomingCall(
            with: callUUID,
            update: callUpdate
        ) { [weak self] error in
            self?.didReport(callUUID, error: error)
            completion(error)
        }

        log.debug(
            """
            Reporting VoIP incoming call with
            callUUID:\(callUUID) 
            cid:\(cid)
            callerId:\(callerId)
            callerName:\(localizedCallerName)
            hasVideo: \(hasVideo)
            """,
            subsystems: .callKit
        )

        switch route {
        case let .handle(callEntry, streamVideo):
            handleIncomingCall(callEntry, streamVideo: streamVideo)
        case .wait:
            // StreamVideo isn't set yet (cold start). The pending call is
            // promoted or failed when it is set or the timeout elapses.
            break
        case .invalid:
            log.warning(
                "CallKit operation:reportIncomingCall received an invalid cid:\(cid).",
                subsystems: .callKit
            )
            callProvider.reportCall(
                with: callUUID,
                endedAt: nil,
                reason: .failed
            )
        }
    }

    /// Connects `streamVideo`, fetches the call and starts its ringing timer.
    private func handleIncomingCall(
        _ callEntry: CallEntry,
        streamVideo: StreamVideo
    ) {
        let callUUID = callEntry.callUUID
        let cid = callEntry.call.cId

        Task(disposableBag: disposableBag) { @MainActor [weak self] in
            guard let self else {
                return
            }
            do {
                if streamVideo.state.connection != .connected {
                    let result = await Task(disposableBag: disposableBag) { [weak self] in
                        try await self?.streamVideo?.connect()
                    }.result

                    switch result {
                    case .success:
                        break
                    case let .failure(failure):
                        throw failure
                    }
                }

                guard
                    self.callEntry(for: callUUID) === callEntry,
                    !callEntry.hasBeenAnswered
                else { return }

                if streamVideo.state.ringingCall?.cId != callEntry.call.cId {
                    streamVideo.state.ringingCall = callEntry.call
                }

                try missingPermissionPolicy
                    .policy
                    .reportCall()

                let callState = try await callEntry.call.get()
                // A delayed GET can include this device's own acceptance.
                guard
                    self.callEntry(for: callUUID) === callEntry,
                    !callEntry.hasBeenAnswered
                else { return }

                if let leaveReason = checkIfCallWasHandled(callState: callState) {
                    log.debug(
                        "Ending call with reason:\(leaveReason) { uuid:\(callUUID), cid:\(cid) }",
                        subsystems: .callKit
                    )
                    callEnded(
                        cid,
                        ringingTimedOut: false,
                        leaveReason: leaveReason
                    )
                } else {
                    callEntry.createdBy = callState.call.createdBy.toUser
                    setUpRingingTimer(for: callState)
                }
            } catch {
                guard
                    self.callEntry(for: callUUID) === callEntry,
                    !callEntry.hasBeenAnswered
                else { return }

                log.error(
                    """
                    Failed to report incoming call with
                    uuid: \(callUUID)
                    cid: \(cid)
                    """,
                    subsystems: .callKit,
                    error: error
                )
                callEnded(
                    cid,
                    ringingTimedOut: false,
                    leaveReason: StreamRejectionReasonProvider
                        .HandledCallReason
                        .reportCallFailed
                        .rawValue
                )
            }
        }
    }

    /// Handle acceptance by the same user on another device.
    open func callAccepted(_ response: CallAcceptedEvent) {
        // Accepted elsewhere.
        /// device). No action is required.
        guard
            let newCallEntry = callEntry(for: response.callCid),
            newCallEntry.callUUID != active, // Ensure that the new call isn't the currently active one.
            response.user.id == streamVideo?.user.id
        else {
            return
        }
        log.debug(
            """
            Call accepted
            callId:\(newCallEntry.call.callId)
            callType:\(newCallEntry.call.callType)
            callerId:\(newCallEntry.createdBy?.id)
            ringingTimedOut:\(newCallEntry.ringingTimedOut)
            isEndedElsewhere:\(newCallEntry.isEndedElsewhere)
            """,
            subsystems: .callKit
        )

        callProvider.reportCall(
            with: newCallEntry.callUUID,
            endedAt: nil,
            reason: .answeredElsewhere
        )
        ringingTimerCancellable?.cancel()
        ringingTimerCancellable = nil
        set(nil, for: newCallEntry.callUUID)
        callCache.remove(for: newCallEntry.call.cId)
    }

    /// Handle a rejection from the same user or the call creator elsewhere.
    open func callRejected(_ response: CallRejectedEvent) {
        guard
            let newCallEntry = callEntry(for: response.callCid),
            newCallEntry.callUUID != active // Ensure that the new call isn't the currently active one.
        else {
            return
        }

        let isCurrentUserRejection = response.user.id == streamVideo?.user.id
        let isCallCreatorRejection = response.user.id == newCallEntry.createdBy?.id

        guard
            (isCurrentUserRejection || isCallCreatorRejection)
        else {
            return
        }
        log.debug(
            """
            Call rejected
            callId:\(newCallEntry.call.callId)
            callType:\(newCallEntry.call.callType)
            callerId:\(newCallEntry.createdBy?.id)
            ringingTimedOut:\(newCallEntry.ringingTimedOut)
            isEndedElsewhere:\(newCallEntry.isEndedElsewhere)
            isCurrentUserRejection:\(isCurrentUserRejection)
            isCallCreatorRejection:\(isCallCreatorRejection)
            """,
            subsystems: .callKit
        )

        callProvider.reportCall(
            with: newCallEntry.callUUID,
            endedAt: nil,
            reason: .declinedElsewhere
        )
        ringingTimerCancellable?.cancel()
        ringingTimerCancellable = nil
        set(nil, for: newCallEntry.callUUID)
        callCache.remove(for: newCallEntry.call.cId)
    }

    /// Handles a ringing or active CallKit call ending.
    ///
    /// Calling this method requests the matching `CXEndCallAction`. If the call
    /// is still ringing, the eventual reject request uses `leaveReason` when
    /// provided; otherwise the SDK derives a rejection reason from the current
    /// ringing state.
    ///
    /// - Parameters:
    ///   - cId: The call CID managed by CallKit.
    ///   - ringingTimedOut: Whether the ringing timer elapsed before the user
    ///     answered.
    ///   - leaveReason: An explicit backend rejection reason to use for ringing
    ///     calls that were already handled elsewhere.
    open func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        endCall(
            cId,
            ringingTimedOut: ringingTimedOut,
            leaveReason: leaveReason
        )
    }

    /// Called when a participant leaves the call.
    ///
    /// The default implementation is a **no-op**. Auto-leave
    /// decisions are handled independently by the configured
    /// ``participantAutoLeavePolicy``, which observes participant
    /// state on its own. Override this method in a subclass if
    /// you need custom handling for participant-left events.
    open func callParticipantLeft(
        _ response: CallSessionParticipantLeftEvent
    ) {
        _ = response
    }

    // MARK: - CXProviderDelegate

    /// Provider reset: end and clean up calls.
    open func providerDidReset(_ provider: CXProvider) {
        log.debug("CXProvider didReset.", subsystems: .callKit)
        let (entries, pendingCalls) = storageAccessQueue.sync {
            defer {
                _storage = [:]
                _pendingStorage = [:]
            }
            return (Array(_storage.values), Array(_pendingStorage.values))
        }
        pendingCalls.forEach { $0.timeout?.cancel() }
        for entry in entries {
            entry.call.didPerform(.didReset)
            entry.call.leave(
                initiator: .callkit,
                reason: Call.LeaveReason.callkitProviderReset.rawValue
            )
        }
    }

    open func provider(
        _ provider: CXProvider,
        didActivate audioSession: AVAudioSession
    ) {
        log.debug(
            """
            CallKit audioSession was activated:
                category: \(audioSession.category)
                mode: \(audioSession.mode)
                options: \(audioSession.categoryOptions)
                route: \(audioSession.currentRoute)
            
            CallSettings: \(callSettings)
            """,
            subsystems: .callKit
        )

        /// Ask the audio store to activate the CallKit session.
        ///
        ///
        /// of the audio session during a call.
        audioStore.dispatch(.callKit(.activate(audioSession)))

        observeCallSettings(active)
    }

    public func provider(
        _ provider: CXProvider,
        didDeactivate audioSession: AVAudioSession
    ) {
        log.debug(
            """
            CallKit audioSession was deactivated:
                category: \(audioSession.category)
                mode: \(audioSession.mode)
                options: \(audioSession.categoryOptions)
                route: \(audioSession.currentRoute)
            
            CallSettings: \(callSettings)
            """,
            subsystems: .callKit
        )

        /// Ask the audio store to deactivate the CallKit session.
        ///
        ///
        audioStore.dispatch(.callKit(.deactivate(audioSession)))
    }

    /// Handles the user answering an incoming CallKit call.
    ///
    /// The answer action stays pending while the SDK accepts the call and
    /// runs the full join flow (including any `CallJoinIntercepting` delay),
    /// so the system call UI keeps showing the call as connecting until the
    /// user is actually connected:
    /// - On success, the Call state machine's joining stage invokes the
    ///   `JoinSource.ActionCompletion` hook stored in `call.state.joinSource`
    ///   and the action is fulfilled. CallKit then activates the audio
    ///   session and the system UI starts counting the call duration.
    /// - On failure, the action is failed (exactly once). If the action had
    ///   already been fulfilled — the join failed after the hook fired — the
    ///   call is reported to CallKit as `.failed` instead, tearing down the
    ///   live system call.
    /// - If the join outlasts CallKit's allowed answer window, the system
    ///   times the action out and `provider(_:timedOutPerforming:)` aborts
    ///   the join.
    open func provider(
        _ provider: CXProvider,
        perform action: CXAnswerCallAction
    ) {
        guard action.callUUID != active else {
            return action.fail()
        }

        // The first answer action owns the call, also before StreamVideo is
        // set (cold start). A pending call holds it until the call is promoted.
        let target = storageAccessQueue.sync { () -> AnswerTarget in
            if let entry = _storage[action.callUUID] {
                guard entry.answerAction == nil || entry.answerAction === action else {
                    return .rejected
                }
                entry.answerAction = action
                return .entry(entry)
            }
            guard
                let pendingCall = _pendingStorage[action.callUUID],
                pendingCall.answerAction == nil
            else {
                return .rejected
            }
            pendingCall.answerAction = action
            return .held
        }
        guard case let .entry(callToJoinEntry) = target else {
            if case .held = target { return }
            return action.fail()
        }

        ringingTimerCancellable?.cancel()
        ringingTimerCancellable = nil
        active = action.callUUID
        callToJoinEntry.hasBeenAnswered = true
        callToJoinEntry.call.didPerform(.performAnswerCall)

        // Guards the answer action so it is completed exactly once across the
        // success path (the joinSource hook fulfilling it once the call has
        // joined) and the failure paths (accept/join errors failing it).
        // Returns `true` when the provided completion was executed and `false`
        // when the action had already been completed by another path.
        let hasCompletedAction = Atomic(wrappedValue: false)
        @discardableResult @Sendable func completeActionOnce(
            _ completion: @escaping () -> Void
        ) -> Bool {
            var shouldComplete = false
            hasCompletedAction.mutate { hasCompleted in
                shouldComplete = !hasCompleted
                return true
            }
            guard shouldComplete else {
                return false
            }
            completion()
            return true
        }

        Task(disposableBag: disposableBag) { @MainActor [weak self] in
            guard let self else {
                return
            }
            log
                .debug(
                    "Answering VoIP incoming call with callId:\(callToJoinEntry.call.callId) callType:\(callToJoinEntry.call.callType) callerId:\(callToJoinEntry.createdBy?.id)."
                )

            var isJoining = false
            do {
                // Mark the CallKit accept before the async join work starts so
                // the UI can keep the call in a transitional state while the
                // app is waking up.
                eventPipelineSubject.send(.accept)
                try await callToJoinEntry.call.accept()

                // The end action removes the entry and leaves the call. Do
                // not join a call that ended while accept was running.
                guard callEntry(for: action.callUUID) != nil else {
                    completeActionOnce { action.fail() }
                    return
                }

                // Publish the concrete call as soon as the join flow starts so
                // CallViewModel can present the joining screen even when the
                // app was launched from CallKit in the background.
                eventPipelineSubject.send(.joining(callToJoinEntry.call))
                // Pass a CallKit completion hook through the join flow. The
                // Call state machine's joining stage invokes it once the call
                // has joined successfully (after any join interceptor).
                callToJoinEntry.call.state.joinSource = .callKit(.init {
                    // Fulfil the answer action so CallKit hands audio session
                    // activation to the app and the system UI starts counting
                    // the call duration only once the user is connected.
                    completeActionOnce { action.fulfill() }
                })

                // The answer action stays pending while the join is running:
                // the joinSource hook above fulfils it on success, while the
                // catch below fails it when the join aborts. Until then the
                // system UI keeps showing the call as connecting.
                isJoining = true
                try await callToJoinEntry.call.join(
                    callSettings: callSettings,
                    policy: .peerConnectionReadinessAware,
                    joinInterceptor: callJoinInterceptor
                )
                // Once the call is joined, the regular call state can take
                // over and the temporary CallKit bridge can stand down.
                eventPipelineSubject.send(.joined)
            } catch {
                // On the common path the join fails before the joinSource
                // hook fulfilled the action, so failing the action is enough
                // to tear down the system UI and reporting the call ended
                // would be redundant.
                let didFail = completeActionOnce { action.fail() }
                if !didFail {
                    // The action was already fulfilled: the joining stage
                    // invoked the hook before `Call.join`'s delivery timeout
                    // threw, so the system call is live. Reporting the
                    // failure is the only thing that tears the CallKit UI
                    // down in that race.
                    callProvider.reportCall(
                        with: action.callUUID,
                        endedAt: nil,
                        reason: .failed
                    )
                }
                // Interceptor vetoes and join timeouts already leave the call
                // (with their specific reasons) inside the join flow. Issuing
                // another leave here would race that one and could drop the
                // original leave reason, so only leave for failures the join
                // flow has not already handled. Accept errors, including
                // timeouts, always leave.
                if !isJoining || !(error is CallJoinInterceptionError || error is TimeOutError) {
                    callToJoinEntry.call.leave(
                        initiator: .callkit,
                        reason: Call.LeaveReason.callkitAnswerFailed.rawValue
                    )
                }
                set(nil, for: action.callUUID)
                log.error(error, subsystems: .callKit)
                // Reset the bridge if the CallKit-driven join flow aborts
                // before the call becomes active.
                eventPipelineSubject.send(.idle)
            }
        }
    }

    /// Called when the system gave up waiting for `action` to be completed
    /// before its timeout elapsed.
    ///
    /// With the answer action being fulfilled only once the call has joined
    /// successfully (see `provider(_:perform: CXAnswerCallAction)` for the
    /// full answer lifecycle), a slow join (network, SFU negotiation or a
    /// join interceptor delaying entry) can exceed CallKit's allowed window.
    /// By the time this is invoked the action is already dead system-side
    /// and CallKit has torn down the pending system call UI on its own, so
    /// the SDK neither fulfils, fails nor reports the call here.
    ///
    /// For the pending answer action of a tracked call the SDK aborts the
    /// in-flight join by leaving with reason `callkit.join.timeout`, removes
    /// the call entry and resets the CallKit bridge to idle. The join flow's
    /// failure handling that runs afterwards is idempotent: its reason-less
    /// `leave()` is a state-machine no-op, completing the dead action has no
    /// effect, and the call is not reported as failed again. Timeouts for
    /// any other action type are only logged.
    open func provider(
        _ provider: CXProvider,
        timedOutPerforming action: CXAction
    ) {
        // Only the action that owns the call can abort its join.
        let (pendingCall, callToJoinEntry) = storageAccessQueue.sync { () -> (PendingCall?, CallEntry?) in
            guard let callAction = action as? CXAnswerCallAction else {
                return (nil, nil)
            }
            if _pendingStorage[callAction.callUUID]?.answerAction === action {
                return (_pendingStorage.removeValue(forKey: callAction.callUUID), nil)
            }
            if _storage[callAction.callUUID]?.answerAction === action {
                return (nil, _storage[callAction.callUUID])
            }
            return (nil, nil)
        }

        if let pendingCall {
            // CallKit already dropped the action. Do not join it later.
            pendingCall.timeout?.cancel()
            log.warning(
                "CallKit timed out performing action:\(action) before StreamVideo was set.",
                subsystems: .callKit
            )
            return
        }

        guard let callToJoinEntry else {
            log.warning(
                "CallKit timed out performing action:\(action).",
                subsystems: .callKit
            )
            return
        }

        log.warning(
            """
            CallKit timed out performing the answer action while joining
            callId:\(callToJoinEntry.call.callId)
            callType:\(callToJoinEntry.call.callType)
            callerId:\(callToJoinEntry.createdBy?.id)
            """,
            subsystems: .callKit
        )

        callToJoinEntry.call.leave(
            initiator: .callkit,
            reason: Call.LeaveReason.callkitJoinTimeout.rawValue
        )
        set(nil, for: callToJoinEntry.callUUID)
        eventPipelineSubject.send(.idle)
    }

    open func provider(
        _ provider: CXProvider,
        perform action: CXEndCallAction
    ) {
        ringingTimerCancellable?.cancel()
        ringingTimerCancellable = nil
        let currentCallWasEnded = action.callUUID == active

        // The call is dropped here, so a held answer action that is replayed
        // later finds nothing to accept.
        let (pendingCall, endedEntry) = storageAccessQueue.sync { () -> (PendingCall?, CallEntry?) in
            (_pendingStorage.removeValue(forKey: action.callUUID), _storage.removeValue(forKey: action.callUUID))
        }
        if let pendingCall {
            pendingCall.timeout?.cancel()
            pendingCall.answerAction?.fail()
            action.fulfill()
            return
        }

        guard let stackEntry = endedEntry else {
            action.fail()
            return
        }
        let actionCallUUID = action.callUUID

        Task(disposableBag: disposableBag) { [weak self] in
            guard let self else {
                return
            }
            log.debug(
                """
                Ending VoIP call with
                callId:\(stackEntry.call.callId)
                callType:\(stackEntry.call.callType)
                callerId:\(stackEntry.createdBy?.id)
                """,
                subsystems: .callKit
            )
            if currentCallWasEnded {
                // Clear any transitional UI state when the current CallKit call
                // is ended before or during the join flow.
                eventPipelineSubject.send(.reject)
                stackEntry.call.didPerform(.performEndCall)
                stackEntry.call.leave(
                    initiator: stackEntry.leaveInitiator,
                    reason: stackEntry.leaveReason ?? "CXEndCallAction"
                )
            } else {
                do {
                    let rejectionReason = if let leaveReason = stackEntry.leaveReason {
                        leaveReason
                    } else {
                        await streamVideo?
                            .rejectionReasonProvider
                            .reason(
                                for: stackEntry.call.cId,
                                ringTimeout: stackEntry.ringingTimedOut
                            )
                    }
                    log.debug(
                        """
                        Rejecting with reason: \(rejectionReason ?? "nil")
                        call:\(stackEntry.call.callId)
                        callType: \(stackEntry.call.callType)
                        """,
                        subsystems: .callKit
                    )
                    // Keep CallViewModel in sync when an incoming CallKit call
                    // is rejected before it becomes the active call.
                    eventPipelineSubject.send(.reject)
                    stackEntry.call.didPerform(.performRejectCall)
                    try await stackEntry.call.reject(reason: rejectionReason)
                } catch {
                    log.error(error, subsystems: .callKit)
                }
            }
            set(nil, for: actionCallUUID)
        }

        // Always return to idle once CallKit has finished processing the
        // action so future system actions start from a clean state.
        eventPipelineSubject.send(.idle)
        action.fulfill()
    }

    open func provider(
        _ provider: CXProvider,
        perform action: CXSetMutedCallAction
    ) {
        guard
            let stackEntry = callEntry(for: action.callUUID)
        else {
            action.fail()
            return
        }

        guard permissions.hasMicrophonePermission else {
            if action.isMuted {
                action.fulfill()
            } else {
                action.fail()
            }
            return
        }

        muteActionSubject.send(
            .init(
                callUUID: stackEntry.callUUID,
                isMuted: action.isMuted
            )
        )
        action.fulfill()
    }

    // MARK: - Helpers

    /// Request a CallKit transaction.
    open func requestTransaction(
        _ action: CXAction
    ) async throws {
        try await callController.requestTransaction(with: action)
    }

    /// Checks whether the incoming ringing call was already handled before
    /// this device finished presenting CallKit.
    ///
    /// CallKit uses this gate right after fetching the latest backend state,
    /// before starting the local ringing timer. If a leave reason is returned,
    /// the service immediately ends the CallKit flow instead of continuing to
    /// ring locally.
    ///
    /// - Parameter callState: The latest backend state for the ringing call.
    /// - Returns: A backend leave reason when CallKit should stop ringing
    ///   immediately, or `nil` when the local device should keep ringing.
    open func checkIfCallWasHandled(callState: GetCallResponse) -> String? {
        guard let streamVideo else {
            log.warning(
                "CallKit operation:\(#function) cannot be fulfilled because StreamVideo is nil.",
                subsystems: .callKit
            )
            return StreamRejectionReasonProvider
                .HandledCallReason
                .notConfigured
                .rawValue
        }

        return streamVideo
            .rejectionReasonProvider
            .reason(callState: callState)
    }

    /// Start the ringing timeout timer for the call.
    open func setUpRingingTimer(for callState: GetCallResponse) {
        let timeout = TimeInterval(callState.call.settings.ring.autoCancelTimeoutMs / 1000)
        let callUUID = callEntry(for: callState.call.cid)?.callUUID
        ringingTimerCancellable = DefaultTimer
            .publish(every: timeout)
            .sink { [weak self] _ in
                // The call can end and ring again with a new UUID.
                guard
                    let callUUID,
                    self?.callEntry(for: callUUID)?.call.cId == callState.call.cid
                else {
                    self?.ringingTimerCancellable = nil
                    return
                }
                log.debug(
                    "Detected ringing timeout, hanging up...",
                    subsystems: .callKit
                )
                self?.callEnded(callState.call.cid, ringingTimedOut: true)
                self?.ringingTimerCancellable = nil
            }
    }

    /// Called when `StreamVideo` changes. Adds/removes the audio reducer and
    /// subscribes to events on real devices.
    open func didUpdate(_ streamVideo: StreamVideo?) {
        guard currentDevice.deviceType != .simulator else {
            return
        }

        subscribeToCallEvents()
    }

    // MARK: - Private helpers

    /// Do not auto-accept or join in subscriptions. Mirror remote accept/
    /// reject/end to keep state in sync.
    private func subscribeToCallEvents() {
        disposableBag.removeAll()

        guard let streamVideo else {
            log.warning(
                """
                CallKit operation:\(#function) cannot be fulfilled because
                StreamVideo is nil.
                """,
                subsystems: .callKit
            )
            return
        }

        streamVideo
            .eventPublisher()
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case let .typeCallEndedEvent(response):
                    callEnded(
                        response.callCid,
                        ringingTimedOut: false,
                        leaveReason: StreamRejectionReasonProvider
                            .HandledCallReason
                            .callEventReceived
                            .rawValue
                    )
                case let .typeCallAcceptedEvent(response):
                    callAccepted(response)
                case let .typeCallRejectedEvent(response):
                    callRejected(response)
                case let .typeCallSessionParticipantLeftEvent(response):
                    callParticipantLeft(response)
                default:
                    break
                }
            }
            .store(in: disposableBag)

        log.debug(
            "\(type(of: self)) is now subscribed to CallEvent updates.",
            subsystems: .callKit
        )
    }

    // MARK: - Pending calls

    /// Reserves the call of a push and decides how the push continues.
    /// Duplicate pushes reuse the existing entry or pending call, so they
    /// keep its UUID and its timeout. The locked steps only read and write
    /// the stores. The call is built outside them.
    private func reserveIncomingCall(_ cid: String) -> (UUID, IncomingCallRoute) {
        let uuid = uuidFactory.get()
        guard let ids = ids(of: cid) else {
            return (uuid, .invalid)
        }

        var builtCall: (StreamVideo, Call)?
        while true {
            let reservation = storageAccessQueue.sync { () -> Reservation in
                if let existing = _storage.values.first(where: { $0.call.cId == cid }) {
                    guard let _streamVideo else { return .reserved(existing.callUUID, .wait) }
                    return .reserved(existing.callUUID, .handle(existing, _streamVideo))
                }
                if let existing = _pendingStorage.first(where: { $0.value.cid == cid }) {
                    return .reserved(existing.key, .wait)
                }
                guard let _streamVideo else {
                    _pendingStorage[uuid] = PendingCall(cid: cid)
                    return .pending(uuid)
                }
                // A call built for another client is dropped.
                guard let builtCall, builtCall.0 === _streamVideo else {
                    return .needsCall(_streamVideo)
                }
                let entry = CallEntry(call: builtCall.1, callUUID: uuid)
                _storage[uuid] = entry
                return .reserved(uuid, .handle(entry, _streamVideo))
            }

            switch reservation {
            case let .reserved(callUUID, route):
                return (callUUID, route)
            case let .pending(callUUID):
                startPendingCallTimeout(callUUID)
                return (callUUID, .wait)
            case let .needsCall(streamVideo):
                builtCall = (streamVideo, streamVideo.call(callType: ids.0, callId: ids.1))
            }
        }
    }

    private func startPendingCallTimeout(_ uuid: UUID) {
        let timeout = DefaultTimer.schedule(
            timeInterval: pendingIncomingCallTimeout,
            queue: .global()
        ) { [weak self] in self?.pendingCallTimedOut(uuid) }
        let isPending = storageAccessQueue.sync { () -> Bool in
            guard let pendingCall = _pendingStorage[uuid] else { return false }
            pendingCall.timeout = timeout
            return true
        }
        if !isPending { timeout.cancel() }
    }

    /// The call type and the call id of a valid cid.
    private func ids(of cid: String) -> (String, String)? {
        let idComponents = cid.components(separatedBy: ":")
        guard
            idComponents.count >= 2,
            !idComponents[0].isEmpty,
            !idComponents[1].isEmpty
        else {
            return nil
        }
        return (idComponents[0], idComponents[1])
    }

    /// Handles the CallKit answer to the report of a call. A pending call
    /// becomes promotable once CallKit knows the call. A refused one is
    /// dropped. An already reported UUID counts as known.
    private func didReport(_ uuid: UUID, error: Error?) {
        let isRefused = error != nil
            && (error as? CXErrorCodeIncomingCallError)?.code != .callUUIDAlreadyExists
        let refused = storageAccessQueue.sync { () -> PendingCall? in
            guard !isRefused else { return _pendingStorage.removeValue(forKey: uuid) }
            _pendingStorage[uuid]?.isReported = true
            return nil
        }

        if let refused {
            log.warning(
                "CallKit refused pending call:\(refused.cid) error:\(error).",
                subsystems: .callKit
            )
            refused.timeout?.cancel()
            refused.answerAction?.fail()
        }
        start(promoteReadyPendingCalls())
    }

    /// Publishes the reported pending calls as call entries when a client
    /// exists. The calls are built outside the lock. A call built for a client
    /// that was replaced meanwhile is dropped, and the newer client promotes
    /// the pending call.
    private func promoteReadyPendingCalls() -> (StreamVideo, [(CallEntry, PendingCall)])? {
        let (streamVideo, readyCalls) = storageAccessQueue.sync {
            (_streamVideo, _pendingStorage.filter { $0.value.isReported }.map { ($0.key, $0.value.cid) })
        }
        guard let streamVideo, !readyCalls.isEmpty else { return nil }

        let calls = readyCalls.compactMap { uuid, cid in
            ids(of: cid).map { (uuid, streamVideo.call(callType: $0.0, callId: $0.1)) }
        }
        let promoted = storageAccessQueue.sync { () -> [(CallEntry, PendingCall)] in
            guard _streamVideo === streamVideo else { return [] }
            return calls.compactMap { uuid, call in
                guard let pendingCall = _pendingStorage.removeValue(forKey: uuid) else {
                    return nil
                }
                let entry = CallEntry(call: call, callUUID: uuid)
                entry.answerAction = pendingCall.answerAction
                _storage[uuid] = entry
                return (entry, pendingCall)
            }
        }
        return (streamVideo, promoted)
    }

    /// Removes the pending calls and the calls that nobody answered, because
    /// the client is gone. Call it while holding `storageAccessQueue`.
    private func takeUnansweredCalls() -> [(UUID, PendingCall?)] {
        let pendingCalls = _pendingStorage.map { ($0.key, Optional($0.value)) }
        _pendingStorage = [:]
        let ringingCalls = _storage.values
            .filter { $0.answerAction == nil && $0.callUUID != active }
            .map { ($0.callUUID, PendingCall?.none) }
        ringingCalls.forEach { _storage[$0.0] = nil }
        return pendingCalls + ringingCalls
    }

    /// Fetches the promoted calls and replays the answer action that was held
    /// before the promotion.
    private func start(_ promotion: (StreamVideo, [(CallEntry, PendingCall)])?) {
        guard let (streamVideo, promoted) = promotion else { return }
        for (entry, pendingCall) in promoted {
            pendingCall.timeout?.cancel()
            handleIncomingCall(entry, streamVideo: streamVideo)
            if let heldAnswerAction = pendingCall.answerAction {
                provider(callProvider, perform: heldAnswerAction)
            }
        }
    }

    private func pendingCallTimedOut(_ uuid: UUID) {
        guard let pendingCall = removePendingCall(uuid) else { return }
        log.warning(
            "StreamVideo wasn't set in time for pending call:\(pendingCall.cid).",
            subsystems: .callKit
        )
        fail(uuid, pendingCall: pendingCall)
    }

    private func fail(_ uuid: UUID, pendingCall: PendingCall?) {
        pendingCall?.timeout?.cancel()
        pendingCall?.answerAction?.fail()
        callProvider.reportCall(with: uuid, endedAt: nil, reason: .failed)
    }

    private func endCall(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        // Inspect and mark the entry as ended while holding the storage lock so
        // competing end requests cannot overwrite the original end cause.
        let result: (CallEntry, Bool)? = storageAccessQueue.sync {
            guard
                let callEndedEntry = _storage.first(where: { $0.value.call.cId == cId })?.value
            else {
                return nil
            }

            let wasAlreadyMarkedEnded = callEndedEntry.leaveReason != nil
                || callEndedEntry.isEndedElsewhere
                || callEndedEntry.ringingTimedOut

            guard wasAlreadyMarkedEnded == false else {
                // A previous caller already decided why this call ended.
                return (callEndedEntry, false)
            }

            if ringingTimedOut {
                callEndedEntry.ringingTimedOut = true
            } else {
                callEndedEntry.isEndedElsewhere = true
            }

            if let leaveReason {
                callEndedEntry.leaveReason = leaveReason
            }
            switch leaveReason {
            case StreamRejectionReasonProvider.HandledCallReason.callEventReceived.rawValue:
                callEndedEntry.leaveInitiator = .remoteEvent
            case StreamRejectionReasonProvider.HandledCallReason.autoLeave.rawValue:
                callEndedEntry.leaveInitiator = .app
            default:
                break
            }

            _storage[callEndedEntry.callUUID] = callEndedEntry

            return (callEndedEntry, true)
        }

        guard let result else {
            return
        }

        let (callEndedEntry, shouldRequestTransaction) = result

        log.debug(
            """
            CallEnded
            callId:\(callEndedEntry.call.callId)
            callType:\(callEndedEntry.call.callType)
            callerId:\(callEndedEntry.createdBy?.id)
            ringingTimedOut:\(callEndedEntry.ringingTimedOut)
            isEndedElsewhere:\(callEndedEntry.isEndedElsewhere)
            leaveReason:\(callEndedEntry.leaveReason ?? "nil")
            """,
            subsystems: .callKit
        )
        guard shouldRequestTransaction else {
            return
        }

        // Only the first transition to ended should enqueue a CallKit end
        // action. Later callers reuse the stored end state and exit above.
        Task(disposableBag: disposableBag) { [weak self] in
            do {
                // End the call.
                try await self?.requestTransaction(
                    CXEndCallAction(
                        call: callEndedEntry.callUUID
                    )
                )
            } catch {
                log.error(error, subsystems: .callKit)
            }
        }
    }

    private func participantAutoLeavePolicyTriggered() {
        guard
            let active,
            let activeCallEntry = callEntry(for: active)
        else {
            return
        }

        callEnded(
            activeCallEntry.call.cId,
            ringingTimedOut: false,
            leaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .autoLeave
                .rawValue
        )
    }

    private func buildProvider(
        supportedHandleTypes: Set<CXHandle.HandleType> = [.generic]
    ) -> CXProvider {
        let configuration = {
            if #available(iOS 14.0, *) {
                return CXProviderConfiguration()
            } else {
                return CXProviderConfiguration(localizedName: "video.provider.configuration")
            }
        }()
        configuration.supportsVideo = supportsVideo
        configuration.supportedHandleTypes = supportedHandleTypes
        configuration.iconTemplateImageData = iconTemplateImageData
        configuration.ringtoneSound = ringtoneSound
        configuration.includesCallsInRecents = includesCallsInRecents

        if supportsHolding {
            // Holding a call isn't supported yet.
        } else {
            configuration.maximumCallGroups = 1
            configuration.maximumCallsPerCallGroup = 1
        }

        let provider = CXProvider(configuration: configuration)
        provider.setDelegate(self, queue: nil)
        return provider
    }

    private func buildCallUpdate(
        cid: String,
        localizedCallerName: String,
        callerId: String,
        hasVideo: Bool
    ) -> (UUID, CXCallUpdate, IncomingCallRoute) {
        let update = CXCallUpdate()
        let (uuid, route) = reserveIncomingCall(cid)

        update.localizedCallerName = localizedCallerName
        update.remoteHandle = CXHandle(type: .generic, value: callerId)
        update.hasVideo = hasVideo
        update.supportsDTMF = false

        if supportsHolding {
            log.warning(
                "CallKit hold isn't supported.",
                subsystems: .callKit
            )
        } else {
            update.supportsGrouping = false
            update.supportsHolding = false
            update.supportsUngrouping = false
        }

        return (uuid, update, route)
    }

    // MARK: - Storage Access

    private func set(_ value: CallEntry?, for key: UUID) {
        storageAccessQueue.sync {
            _storage[key] = value
        }
    }

    private func removePendingCall(_ uuid: UUID) -> PendingCall? {
        storageAccessQueue.sync { _pendingStorage.removeValue(forKey: uuid) }
    }

    private func callEntry(for cId: String) -> CallEntry? {
        storageAccessQueue.sync {
            _storage
                .first { $0.value.call.cId == cId }?
                .value
        }
    }

    private func callEntry(for uuid: UUID) -> CallEntry? {
        storageAccessQueue.sync { _storage[uuid] }
    }

    private func observeCallSettings(
        _ callUUID: UUID?
    ) {
        let key = "call-settings-observation"
        guard
            let callUUID,
            let callEntry = callEntry(for: callUUID)
        else {
            disposableBag.remove(key)
            return
        }

        Task { @MainActor in
            callEntry
                .call
                .state
                .$callSettings
                .map { $0.audioOn == false }
                .removeDuplicates()
                .log(.debug, subsystems: .callKit) { "Will perform SetMutedCallAction with muted:\($0). " }
                .sink { [weak self] in self?.performCallSettingMuteRequest($0, callUUID: callUUID) }
                .store(in: disposableBag, key: key)
        }
    }

    private func performCallSettingMuteRequest(
        _ muted: Bool,
        callUUID: UUID
    ) {
        muteProcessingQueue.addTaskOperation { [weak self] in
            guard
                let self,
                callUUID == active,
                isMuted != muted
            else {
                return
            }
            do {
                try await requestTransaction(CXSetMutedCallAction(call: callUUID, muted: muted))
                isMuted = muted
            } catch {
                log.warning("Unable to apply CallSettings.audioOn:\(!muted).", subsystems: .callKit)
            }
        }
    }

    private func performMuteRequest(_ request: MuteRequest) {
        muteProcessingQueue.addTaskOperation { [weak self] in
            guard
                let self,
                request.callUUID == active,
                isMuted != request.isMuted,
                let stackEntry = callEntry(for: request.callUUID)
            else {
                return
            }

            do {
                if request.isMuted {
                    stackEntry.call.didPerform(.performSetMutedCall)
                    try await stackEntry.call.microphone.disable()
                } else {
                    stackEntry.call.didPerform(.performSetMutedCall)
                    try await stackEntry.call.microphone.enable()
                }
                isMuted = request.isMuted
            } catch {
                log.error(
                    "Unable to set call uuid:\(request.callUUID) muted:\(request.isMuted) state.",
                    error: error
                )
            }
        }
    }
}

extension CallKitService: InjectionKey {
    /// Current `CallKitService` instance.
    public nonisolated(unsafe) static var currentValue: CallKitService = .init()
}

extension InjectedValues {
    /// Accessor for `CallKitService`.
    public var callKitService: CallKitService {
        get { Self[CallKitService.self] }
        set { Self[CallKitService.self] = newValue }
    }
}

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

    @Injected(\.uuidFactory) private var uuidFactory
    @Injected(\.currentDevice) private var currentDevice
    @Injected(\.audioStore) private var audioStore
    private let disposableBag = DisposableBag()

    /// Current `StreamVideo` client. Update when user logs in.
    public var streamVideo: StreamVideo? {
        didSet { didUpdate(streamVideo) }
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
        if let active = registry.activeCallUUID, let callEntry = registry.registration(for: active) {
            return callEntry.call.callId
        } else {
            return ""
        }
    }

    /// The type of call.
    open var callType: String {
        if let active = registry.activeCallUUID, let callEntry = registry.registration(for: active) {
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

    /// The call controller used for managing calls.
    open internal(set) lazy var callController = CXCallController()
    /// The call provider responsible for handling call-related actions.
    open internal(set) lazy var callProvider = buildProvider()

    /// Talks to CallKit for the service. Built in `init`, not at first use, so
    /// threads can't race to build it.
    private lazy var systemAdapter: CallBackendSystemAdapting = CallKitSystemAdapter(
        provider: { [weak self] in self?.callProvider },
        supportsHolding: { [weak self] in self?.supportsHolding ?? false }
    )

    private lazy var transactionRequester: CallKitTransactionRequester = .init(
        service: self
    )

    private let registry = CallKitCallRegistry()

    /// The flows share the registry and the bag, and are built in `init`
    /// like the adapter.
    private lazy var timerFlow: RingingTimerFlow = .init(service: self)
    private lazy var incomingCallFlow: IncomingCallFlow = .init(
        service: self,
        registry: registry,
        disposableBag: disposableBag
    )
    private lazy var answerFlow: AnswerFlow = .init(
        service: self,
        registry: registry,
        adapter: systemAdapter,
        eventPipelineSubject: eventPipelineSubject,
        disposableBag: disposableBag,
        timerFlow: timerFlow
    )
    private lazy var endFlow: EndFlow = .init(
        registry: registry,
        adapter: systemAdapter,
        requester: transactionRequester,
        eventPipelineSubject: eventPipelineSubject,
        streamVideo: { [weak self] in self?.streamVideo },
        disposableBag: disposableBag,
        timerFlow: timerFlow
    )
    private lazy var muteFlow: MuteFlow = .init(
        registry: registry,
        requester: transactionRequester,
        disposableBag: disposableBag
    )

    var callCount: Int { registry.count }

    private var callEndedNotificationCancellable: AnyCancellable?

    /// Initialize.
    override public init() {
        // Start from an explicit idle state so observers can safely read the
        // latest CallKit bridge state before any system action arrives.
        let eventPipelineSubject = CurrentValueSubject<Event, Never>(.idle)
        self.eventPipelineSubject = eventPipelineSubject
        self.eventPipeline = eventPipelineSubject.eraseToAnyPublisher()

        super.init()
        _ = systemAdapter
        _ = transactionRequester
        _ = timerFlow
        _ = incomingCallFlow
        _ = answerFlow
        _ = endFlow
        _ = muteFlow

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

        muteFlow.observeMuteRequests()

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
        let callUUID = registerCall(cid: cid)

        systemAdapter.reportIncomingCall(
            uuid: callUUID,
            callerName: localizedCallerName,
            callerId: callerId,
            hasVideo: hasVideo,
            completion: completion
        )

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

        guard let streamVideo, let callEntry = registry.registration(for: callUUID) else {
            endNotConfiguredCall(cid)
            return
        }

        incomingCallFlow.start(
            pushCid: cid,
            callUUID: callUUID,
            registration: callEntry,
            streamVideo: streamVideo,
            callerName: localizedCallerName,
            callerId: callerId,
            hasVideo: hasVideo
        )
    }

    /// Handle acceptance by the same user on another device.
    open func callAccepted(_ response: CallAcceptedEvent) {
        endFlow.acceptedElsewhere(response)
    }

    /// Handle a rejection from the same user or the call creator elsewhere.
    open func callRejected(_ response: CallRejectedEvent) {
        endFlow.rejectedElsewhere(response)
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
        endFlow.callEnded(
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
        endFlow.reset()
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

        muteFlow.didActivate(lifetime: self)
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
        answerFlow.perform(action)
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
        answerFlow.timedOut(performing: action)
    }

    open func provider(
        _ provider: CXProvider,
        perform action: CXEndCallAction
    ) {
        endFlow.perform(action)
    }

    open func provider(
        _ provider: CXProvider,
        perform action: CXSetMutedCallAction
    ) {
        muteFlow.perform(action)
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
        timerFlow.start(for: callState)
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
            .sink { [weak self] in self?.didReceive($0) }
            .store(in: disposableBag)

        log.debug(
            "\(type(of: self)) is now subscribed to CallEvent updates.",
            subsystems: .callKit
        )
    }

    /// Mirrors the call events that keep the system in sync.
    private func didReceive(_ event: VideoEvent) {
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

    /// Ends a call that can't be followed because the client is missing.
    private func endNotConfiguredCall(_ cid: String) {
        log.warning(
            """
            CallKit operation:reportIncomingCall cannot be fulfilled because 
            StreamVideo is nil.
            """,
            subsystems: .callKit
        )
        callEnded(
            cid,
            ringingTimedOut: false,
            leaveReason: StreamRejectionReasonProvider
                .HandledCallReason
                .notConfigured
                .rawValue
        )
    }

    private func participantAutoLeavePolicyTriggered() {
        guard
            let active = registry.activeCallUUID,
            let activeCallEntry = registry.registration(for: active)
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

    private func registerCall(cid: String) -> UUID {
        let idComponents = cid.components(separatedBy: ":")
        let uuid = uuidFactory.get()
        guard
            idComponents.count >= 2,
            let call = streamVideo?.call(
                callType: idComponents[0],
                callId: idComponents[1]
            )
        else {
            return uuid
        }
        // Duplicate pushes must retain the original call entry.
        return registry.register(cid: cid, callUUID: uuid, call: call)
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

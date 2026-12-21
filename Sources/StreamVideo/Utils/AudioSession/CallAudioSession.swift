//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// `CallAudioSession` manages the audio session for calls, handling configuration,
/// activation, and deactivation.
final class CallAudioSession: @unchecked Sendable {

    @Injected(\.audioStore) private var audioStore

    private enum DisposableKey: String {
        case deferredActivation
        case speechActivity
    }

    /// Bundles the reactive inputs we need to evaluate whenever call
    /// capabilities or settings change, keeping log context attached.
    private struct Input {
        var callSettings: CallSettings
        var ownCapabilities: Set<OwnCapability>
        var currentRoute: RTCAudioStore.StoreState.AudioRoute?
        var file: StaticString
        var function: StaticString
        var line: UInt

        init(
            callSettings: CallSettings,
            ownCapabilities: Set<OwnCapability>,
            currentRoute: RTCAudioStore.StoreState.AudioRoute? = nil,
            file: StaticString = #file,
            function: StaticString = #function,
            line: UInt = #line
        ) {
            self.callSettings = callSettings
            self.ownCapabilities = ownCapabilities
            self.currentRoute = currentRoute
            self.file = file
            self.function = function
            self.line = line
        }
    }

    /// Stable identifier used to claim ownership of shared audio state.
    let identifier = String(
        UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
    )
    var currentRouteIsExternal: Bool { audioStore.state.currentRoute.isExternal }

    private(set) weak var delegate: StreamAudioSessionAdapterDelegate?
    private(set) var statsAdapter: WebRTCStatsAdapting?

    /// The current audio session policy used to configure the session.
    /// Determines audio behaviour for the call session.
    /// Set this property to change how the session is configured.
    @Atomic private(set) var policy: AudioSessionPolicy

    private let disposableBag = DisposableBag()
    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)

    /// Serialises policy evaluations so the AVAudioSession only receives one
    /// configuration at a time even when upstream publishers fire in bursts.
    private let processingPipeline = PassthroughSubject<Input, Never>()

    private var lastAppliedConfiguration: AudioSessionConfiguration?
    private var lastCallSettings: CallSettings?
    private var lastOwnCapabilities: Set<OwnCapability>?
    private var isSpeakingWhileMuted = false
    /// Play-and-record uses `.default` instead of VoiceChat while this is a
    /// music profile, so Apple Voice Processing can actually be disabled.
    private var audioBitrateProfile: AudioBitrateProfile = .voiceStandard
    /// True after this session has applied its configuration once.
    private(set) var didPerformActivation = false

    init(policy: AudioSessionPolicy = DefaultAudioSessionPolicy()) {
        self.policy = policy

        /// - Important: This runs whenever a `CallAudioSession` is created and
        ///   ensures the audio session is valid for calling. This matters for
        ///   CallKit because it will not activate the audio session unless the
        ///   category and mode are already aligned with call audio.
        /// - Important: We only apply this bootstrap configuration when the
        ///   shared audio store is unowned and has no audio device module.
        ///   A call sets both together, so the module check is a safeguard:
        ///   a running call's configuration must never be overridden.
        ///   A call object that exists while an HLS session plays, for
        ///   example a ringing call, must not change the HLS audio. See
        ///   ``prepareToTakeOver()``.
        audioStore.dispatch(bootstrap(owner: .activeSessionIdentifier("")))
    }

    /// Applies the call configuration when an HLS session owns the store.
    ///
    /// Call it right before this session takes the store, while the call
    /// joins. CallKit activates the audio session with the category it finds,
    /// and the HLS playback leaves the category on `playback`. The HLS
    /// session cannot restore the call configuration, because the call takes
    /// the store before the HLS session leaves. A session that has an audio
    /// device module is a running call and keeps its configuration.
    func prepareToTakeOver() async {
        do {
            try await audioStore
                .dispatch(bootstrap(owner: .activeSessionIsHLS))
                .result()
        } catch {
            log.error(
                "Failed to prepare the audio session for the call: \(error).",
                subsystems: .audioSession
            )
        }
    }

    func activate(
        callSettingsPublisher: AnyPublisher<CallSettings, Never>,
        ownCapabilitiesPublisher: AnyPublisher<Set<OwnCapability>, Never>,
        delegate: StreamAudioSessionAdapterDelegate,
        statsAdapter: WebRTCStatsAdapting?,
        shouldSetActive: Bool
    ) {
        // Rejoin configures this session again without a new CallKit
        // activation. Apply now. A session that has not activated yet waits.
        let resumeActiveSession = didPerformActivation
            && audioStore.state.isActive
            && audioStore.state.activeSessionIdentifier == identifier

        disposableBag.removeAll()

        processingPipeline
            .debounce(for: .milliseconds(250), scheduler: processingQueue)
            .receive(on: processingQueue)
            .sink { [weak self] in self?.process($0) }
            .store(in: disposableBag)

        self.delegate = delegate
        self.statsAdapter = statsAdapter

        guard shouldSetActive || resumeActiveSession else {
            scheduleDeferredActivation(
                callSettingsPublisher: callSettingsPublisher,
                ownCapabilitiesPublisher: ownCapabilitiesPublisher
            )
            return
        }

        performActivation(
            callSettingsPublisher: callSettingsPublisher,
            ownCapabilitiesPublisher: ownCapabilitiesPublisher
        )

        if shouldSetActive {
            configureForeignDeactivationObservation()
        }
    }

    func deactivate() async {
        didPerformActivation = false
        let statsAdapter = statsAdapter
        self.statsAdapter = nil
        guard delegate != nil else {
            return
        }

        setSpeakingWhileMuted(false)
        disposableBag.removeAll()
        delegate = nil

        do {
            try await audioStore.dispatch([
                .conditioned(.activeSessionIdentifier(identifier), action: .setAudioDeviceModule(nil)),
                .conditioned(.activeSessionIdentifier(identifier), action: .webRTCAudioSession(.setAudioEnabled(false))),
                .conditioned(.activeSessionIdentifier(identifier), action: .setActive(false)),
                .conditioned(.activeSessionIdentifier(identifier), action: .setActiveSessionIdentifier(""))
            ]).result()
        } catch {
            log.error(
                "Failed to deactivate audio session: \(error).",
                subsystems: .audioSession
            )
        }

        statsAdapter?.trace(.init(audioSession: traceRepresentation))
    }

    func didUpdatePolicy(
        _ policy: AudioSessionPolicy,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) {
        self.policy = policy

        guard didPerformActivation else {
            return
        }

        processingPipeline.send(
            .init(
                callSettings: callSettings,
                ownCapabilities: ownCapabilities,
                currentRoute: audioStore.state.currentRoute
            )
        )
    }

    /// Applies the in-call audio bitrate profile to the session.
    ///
    /// Music leaves VoiceChat immediately (not through the 250ms debounce)
    /// so Apple will allow `setVoiceProcessingEnabled(false)` afterward.
    /// Bypass-only does not rebuild I/O after VoiceChat. Route and
    /// settings updates re-enter ``resolvedConfiguration`` with the stored
    /// profile so `.default` sticks while music is on.
    ///
    /// On configuration failure the stored profile is restored so later
    /// `didUpdate` calls do not keep applying a mode we never reached.
    func setAudioBitrateProfile(
        _ profile: AudioBitrateProfile,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) async throws {
        try await applyAudioBitrateProfile(
            profile,
            callSettings: callSettings,
            ownCapabilities: ownCapabilities,
            restorePreviousOnFailure: true
        )
    }

    /// Teardown / ADM-failure rollback. Keeps `profile` even if session
    /// apply fails so music cannot restick in `resolvedConfiguration`.
    func commitAudioBitrateProfile(
        _ profile: AudioBitrateProfile,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) async throws {
        try await applyAudioBitrateProfile(
            profile,
            callSettings: callSettings,
            ownCapabilities: ownCapabilities,
            restorePreviousOnFailure: false
        )
    }

    /// Voice Processing I/O rebuild needs an active session. Inactive
    /// policies skip it: `setVoiceProcessingEnabled` can block CoreAudio.
    func shouldApplyVoiceProcessing(
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) -> Bool {
        policy.configuration(
            for: callSettings,
            ownCapabilities: ownCapabilities
        ).isActive
    }

    // MARK: - Private Helpers

    /// The call configuration, applied while the store has no audio device
    /// module and `owner` holds it.
    private func bootstrap(
        owner: RTCAudioStore.Namespace.Action.Condition
    ) -> RTCAudioStore.StoreAction {
        .conditioned(
            .audioDeviceModuleIsNil,
            action: .conditioned(
                owner,
                action: .avAudioSession(
                    .setCategoryAndModeAndCategoryOptions(
                        .playAndRecord,
                        mode: .voiceChat,
                        categoryOptions: [.allowBluetoothHFP, .allowBluetoothA2DP]
                    )
                )
            )
        )
    }

    private func applyAudioBitrateProfile(
        _ profile: AudioBitrateProfile,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>,
        restorePreviousOnFailure: Bool
    ) async throws {
        try await processingQueue.addSynchronousTaskOperation { [weak self] in
            guard let self else { return }
            let previous = audioBitrateProfile
            audioBitrateProfile = profile
            guard delegate != nil else {
                return
            }

            let configuration = resolvedConfiguration(
                for: callSettings,
                ownCapabilities: ownCapabilities
            )
            lastCallSettings = callSettings
            lastOwnCapabilities = ownCapabilities
            // Inactive session: store the profile for the next activation.
            // Applying category/mode or stopping playout here can hang
            // CoreAudio and poison later tests on the same process.
            guard configuration.isActive else {
                return
            }

            do {
                try await applyConfiguration(
                    configuration,
                    callSettings: callSettings,
                    ownCapabilities: ownCapabilities
                ).result()
            } catch {
                if restorePreviousOnFailure {
                    audioBitrateProfile = previous
                }
                throw error
            }
        }
    }

    private func scheduleDeferredActivation(
        callSettingsPublisher: AnyPublisher<CallSettings, Never>,
        ownCapabilitiesPublisher: AnyPublisher<Set<OwnCapability>, Never>
    ) {
        disposableBag.remove(DisposableKey.deferredActivation.rawValue)
        let ready: AnyPublisher<Void, Never>
        if audioStore.state.isActive {
            let activationCount = audioStore.state.callKitActivationCount
            ready = audioStore
                .publisher(\.callKitActivationCount)
                .first(where: { $0 != activationCount })
                .map { _ in () }
                .eraseToAnyPublisher()
        } else {
            ready = audioStore
                .publisher(\.isActive)
                .first(where: { $0 })
                .map { _ in () }
                .eraseToAnyPublisher()
        }
        ready
            .receive(on: processingQueue)
            .sink { [weak self] _ in
                self?.performActivation(
                    callSettingsPublisher: callSettingsPublisher,
                    ownCapabilitiesPublisher: ownCapabilitiesPublisher
                )
            }
            .store(in: disposableBag, key: DisposableKey.deferredActivation.rawValue)
    }

    private func performActivation(
        callSettingsPublisher: AnyPublisher<CallSettings, Never>,
        ownCapabilitiesPublisher: AnyPublisher<Set<OwnCapability>, Never>
    ) {
        didPerformActivation = true
        disposableBag.remove(DisposableKey.deferredActivation.rawValue)

        // Expose the policy's stereo preference so the audio device module can
        // reconfigure itself before WebRTC starts playout.
        audioStore.dispatch(
            .conditioned(
                .activeSessionIdentifier(identifier),
                action: .stereo(.setPlayoutPreferred(policy is LivestreamAudioSessionPolicy))
            )
        )

        configureCallSettingsAndCapabilitiesObservation(
            callSettingsPublisher: callSettingsPublisher,
            ownCapabilitiesPublisher: ownCapabilitiesPublisher
        )
        configureCurrentRouteObservation()
        configureCallOptionsObservation()
        configureMutedSpeechDetectionObservation()
        observeCallKitActivation()

        statsAdapter?.trace(.init(audioSession: traceRepresentation))
    }

    private func process(
        _ input: Input
    ) {
        log.debug(
            "⚙️ Processing input:\(input).",
            functionName: input.function,
            fileName: input.file,
            lineNumber: input.line
        )
        didUpdate(
            callSettings: input.callSettings,
            ownCapabilities: input.ownCapabilities,
            currentRoute: input.currentRoute ?? audioStore.state.currentRoute,
            file: input.file,
            function: input.function,
            line: input.line
        )
    }

    /// Wires call setting and capability updates into the processing queue so
    /// downstream work always executes serially.
    private func configureCallSettingsAndCapabilitiesObservation(
        callSettingsPublisher: AnyPublisher<CallSettings, Never>,
        ownCapabilitiesPublisher: AnyPublisher<Set<OwnCapability>, Never>
    ) {
        Publishers
            .CombineLatest(callSettingsPublisher, ownCapabilitiesPublisher)
            .receive(on: processingQueue)
            .sink { [weak self] in
                guard let self else {
                    return
                }

                processingPipeline.send(
                    .init(
                        callSettings: $0,
                        ownCapabilities: $1
                    )
                )
            }
            .store(in: disposableBag)
    }

    /// Wires ADM speech activity and inputs that affect muted speech detection.
    private func configureMutedSpeechDetectionObservation() {
        audioStore
            .publisher(\.audioDeviceModule)
            .removeDuplicates()
            .receive(on: processingQueue)
            .sink { [weak self] in self?.configureSpeechActivityObservation($0) }
            .store(in: disposableBag)

        audioStore
            .publisher(\.hasRecordingPermission)
            .removeDuplicates()
            .receive(on: processingQueue)
            .sink { [weak self] _ in self?.reevaluateMutedSpeechDetection() }
            .store(in: disposableBag)

        audioStore
            .publisher(\.stereoConfiguration)
            .removeDuplicates()
            .receive(on: processingQueue)
            .sink { [weak self] _ in self?.reevaluateMutedSpeechDetection() }
            .store(in: disposableBag)
    }

    /// Observes speech activity from the currently installed audio device module.
    private func configureSpeechActivityObservation(_ audioDeviceModule: AudioDeviceModule?) {
        disposableBag.remove(DisposableKey.speechActivity.rawValue)
        setSpeakingWhileMuted(false)

        guard let audioDeviceModule else {
            return
        }

        if audioStore.state.activeSessionIdentifier == identifier,
           let otherAudioDucking = lastAppliedConfiguration?.otherAudioDucking {
            audioDeviceModule.setOtherAudioDucking(otherAudioDucking)
        }

        audioDeviceModule
            .publisher
            .receive(on: processingQueue)
            .sink { [weak self] in self?.didReceiveAudioDeviceModuleEvent($0) }
            .store(in: disposableBag, key: DisposableKey.speechActivity.rawValue)
    }

    private func didReceiveAudioDeviceModuleEvent(_ event: AudioDeviceModule.Event) {
        switch event {
        case .speechActivityStarted:
            guard audioStore.state.isMutedSpeechDetectionEnabled else {
                return
            }
            setSpeakingWhileMuted(true)

        case .speechActivityEnded:
            setSpeakingWhileMuted(false)

        default:
            break
        }
    }

    /// Applies the last speaker override again after a later CallKit
    /// activation, because CallKit can change the route. Only
    /// play-and-record uses a route-only override.
    private func observeCallKitActivation() {
        audioStore
            .publisher(\.callKitActivationCount)
            .removeDuplicates()
            .dropFirst()
            .receive(on: processingQueue)
            .sink { [weak self] _ in self?.didActivateCallKitAudioSession() }
            .store(in: disposableBag)
    }

    private func didActivateCallKitAudioSession() {
        guard
            let lastAppliedConfiguration,
            lastAppliedConfiguration.category == .playAndRecord
        else {
            return
        }

        audioStore.dispatch(
            .conditioned(
                .activeSessionIdentifier(identifier),
                action: .avAudioSession(
                    .setOverrideOutputAudioPort(
                        lastAppliedConfiguration.overrideOutputAudioPort ?? .none
                    )
                )
            )
        )
    }

    private func reevaluateMutedSpeechDetection() {
        guard let lastCallSettings, let lastOwnCapabilities else {
            setSpeakingWhileMuted(false)
            return
        }

        processingPipeline.send(
            .init(
                callSettings: lastCallSettings,
                ownCapabilities: lastOwnCapabilities,
                currentRoute: audioStore.state.currentRoute
            )
        )
    }

    /// Restores the activation this session made when the system deactivates
    /// the audio session later.
    ///
    /// A session that activates the audio session itself can take the store
    /// while an earlier CallKit call is still active. When that call ends,
    /// CallKit deactivates the session and no CallKit activation follows.
    /// CallKit-managed sessions are not observed. CallKit activates them again.
    private func configureForeignDeactivationObservation() {
        audioStore
            .publisher(\.isActive)
            .removeDuplicates()
            .dropFirst()
            .filter { !$0 }
            .sinkTask(queue: processingQueue) { [weak self] _ in
                await self?.restoreActivation()
            }
            .store(in: disposableBag)
    }

    private func restoreActivation() async {
        guard
            audioStore.state.activeSessionIdentifier == identifier,
            let lastAppliedConfiguration,
            lastAppliedConfiguration.isActive,
            let lastCallSettings,
            let lastOwnCapabilities
        else {
            return
        }

        do {
            try await applyConfiguration(
                lastAppliedConfiguration,
                callSettings: lastCallSettings,
                ownCapabilities: lastOwnCapabilities
            ).result()
            // Another session can take the store while the restore runs.
            guard audioStore.state.activeSessionIdentifier == identifier else {
                return
            }
            // CallKit made the engine unavailable. Open it after activation.
            try audioStore.state.audioDeviceModule?.setEngineAvailability(true)
        } catch {
            log.error(
                "Failed to restore the audio session: \(error).",
                subsystems: .audioSession
            )
        }
    }

    /// Reapplies the last known category options when the system clears them,
    /// which happens after some CallKit activations.
    private func configureCallOptionsObservation() {
        audioStore
            .publisher(\.audioSessionConfiguration.options)
            .removeDuplicates()
            .filter { $0.isEmpty }
            .receive(on: processingQueue)
            .compactMap { [weak self] _ in self?.lastAppliedConfiguration?.options }
            .sink { [weak self, identifier] in
                self?.audioStore.dispatch(
                    .conditioned(
                        .activeSessionIdentifier(identifier),
                        action: .avAudioSession(.setCategoryOptions($0))
                    )
                )
            }
            .store(in: disposableBag)
    }

    /// Keeps the delegate informed of hardware flips while also re-evaluating
    /// the policy when we detect a reconfiguration-worthy route change.
    private func configureCurrentRouteObservation() {
        audioStore
            .publisher(\.currentRoute)
            .removeDuplicates()
            .filter { $0.reason.requiresReconfiguration }
            .receive(on: processingQueue)
            .sink { [weak self] in
                guard let self, let lastCallSettings, let lastOwnCapabilities else { return }
                if lastCallSettings.speakerOn != $0.isSpeaker {
                    self.delegate?.audioSessionAdapterDidUpdateSpeakerOn(
                        $0.isSpeaker,
                        file: #file,
                        function: #function,
                        line: #line
                    )
                } else {
                    processingPipeline.send(
                        .init(
                            callSettings: lastCallSettings,
                            ownCapabilities: lastOwnCapabilities,
                            currentRoute: $0
                        )
                    )
                }
            }
            .store(in: disposableBag)
    }

    private func didUpdate(
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>,
        currentRoute: RTCAudioStore.StoreState.AudioRoute,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) {
        defer { statsAdapter?.trace(.init(audioSession: traceRepresentation)) }

        applyConfiguration(
            resolvedConfiguration(
                for: callSettings,
                ownCapabilities: ownCapabilities
            ),
            callSettings: callSettings,
            ownCapabilities: ownCapabilities,
            file: file,
            function: function,
            line: line
        )
    }

    /// Music leaves VoiceChat (`playAndRecord` + `.default`) so Apple will
    /// allow VP to be **disabled**, not only bypassed. Playback-only
    /// configs are left alone; they are not VoiceChat.
    private func resolvedConfiguration(
        for callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) -> AudioSessionConfiguration {
        var configuration = policy.configuration(
            for: callSettings,
            ownCapabilities: ownCapabilities
        )
        guard audioBitrateProfile.isMusic,
              configuration.category == .playAndRecord else {
            return configuration
        }
        configuration.mode = .default
        return configuration
    }

    /// Breaks the configuration into store actions so reducers update the
    /// audio session and our own bookkeeping in a single dispatch.
    @discardableResult
    private func applyConfiguration(
        _ configuration: AudioSessionConfiguration,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) -> StoreTask<RTCAudioStore.Namespace> {
        log.debug(
            "CallAudioSession will apply configuration:\(configuration)",
            subsystems: .audioSession,
            functionName: function,
            fileName: file,
            lineNumber: line
        )

        var actions: [StoreActionBox<RTCAudioStore.Namespace.Action>] = []
        let mutedSpeechDetectionEnabled = shouldEnableMutedSpeechDetection(
            configuration,
            callSettings: callSettings,
            ownCapabilities: ownCapabilities
        )

        let categoryAction: StoreActionBox<RTCAudioStore.Namespace.Action> = .normal(
            .conditioned(
                .activeSessionIdentifier(identifier),
                action: .avAudioSession(
                    .setCategoryAndModeAndCategoryOptions(
                        configuration.category,
                        mode: configuration.mode,
                        categoryOptions: configuration.options
                    )
                )
            )
        )
        if configuration.isActive {
            // Unmuting or enabling WebRTC audio can start native capture.
            // Apply the category and activation first so voice processing
            // initializes with the configured, active session.
            actions.append(categoryAction)
            actions.append(
                .normal(.conditioned(
                    .activeSessionIdentifier(identifier),
                    action: .setActive(true)
                ))
            )
        }

        actions.append(
            .normal(
                .conditioned(
                    .activeSessionIdentifier(identifier),
                    action: .setMicrophoneMuted(!callSettings.audioOn || !ownCapabilities.contains(.sendAudio))
                )
            )
        )

        actions.append(
            .normal(
                .conditioned(
                    .activeSessionIdentifier(identifier),
                    action: .setMutedSpeechDetectionEnabled(mutedSpeechDetectionEnabled)
                )
            )
        )

        if !configuration.isActive {
            actions.append(categoryAction)
        }
        actions.append(contentsOf: [
            // Setting only the audioEnabled doesn't stop the audio playout
            // as if a new track gets added later on WebRTC will try to restart
            // the playout. However, the combination of audioEnabled:false
            // and AVAudioSession.active:false seems to work.
            .normal(.conditioned(
                .activeSessionIdentifier(identifier),
                action: .webRTCAudioSession(.setAudioEnabled(configuration.isActive))
            ))
        ])
        if !configuration.isActive {
            // Disable WebRTC audio before deactivation so new tracks cannot
            // restart playout while the session is shutting down.
            actions.append(
                .normal(.conditioned(
                    .activeSessionIdentifier(identifier),
                    action: .setActive(false)
                ))
            )
        }
        actions.append(contentsOf: [
            .normal(.conditioned(
                .activeSessionIdentifier(identifier),
                action: .avAudioSession(.setOverrideOutputAudioPort(configuration.overrideOutputAudioPort ?? .none))
            ))
        ])

        let task = audioStore.dispatch(
            actions,
            file: file,
            function: function,
            line: line
        )

        lastAppliedConfiguration = configuration
        lastCallSettings = callSettings
        lastOwnCapabilities = ownCapabilities
        applyOtherAudioDucking(configuration.otherAudioDucking)

        if !mutedSpeechDetectionEnabled {
            setSpeakingWhileMuted(false)
        }

        return task
    }

    /// Pushes the policy's ducking onto the current audio device module.
    ///
    /// Another session can own the shared module. This session applies
    /// ducking only while it owns the store.
    private func applyOtherAudioDucking(
        _ configuration: OtherAudioDuckingConfiguration
    ) {
        guard audioStore.state.activeSessionIdentifier == identifier else {
            return
        }
        audioStore.state.audioDeviceModule?.setOtherAudioDucking(configuration)
    }

    private func shouldEnableMutedSpeechDetection(
        _ configuration: AudioSessionConfiguration,
        callSettings: CallSettings,
        ownCapabilities: Set<OwnCapability>
    ) -> Bool {
        configuration.isActive
            && configuration.category == .playAndRecord
            && (configuration.mode == .voiceChat || configuration.mode == .videoChat)
            && callSettings.audioOn == false
            && ownCapabilities.contains(.sendAudio)
            && audioStore.state.hasRecordingPermission
            && audioStore.state.stereoConfiguration.playout.preferred == false
            && audioStore.state.stereoConfiguration.playout.enabled == false
    }

    private func setSpeakingWhileMuted(_ value: Bool) {
        guard value != isSpeakingWhileMuted else {
            return
        }

        isSpeakingWhileMuted = value
        delegate?.audioSessionAdapterDidUpdateSpeakingWhileMuted(value)
    }
}

extension CallAudioSession {
    struct TraceRepresentation: Encodable {
        var state: [String: String]
        var hasDelegate: Bool
        var policy: String

        init(_ source: CallAudioSession) {
            state = (try? source.audioStore.state.asDictionary()) ?? ["error": "-"]
            hasDelegate = source.delegate != nil
            policy = String(describing: source.policy)
        }
    }

    var traceRepresentation: TraceRepresentation {
        .init(self)
    }
}

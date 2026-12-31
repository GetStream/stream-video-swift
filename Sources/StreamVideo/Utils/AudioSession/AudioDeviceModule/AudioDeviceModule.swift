//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AudioToolbox
import AVFAudio
import AVFoundation
import Combine
import Foundation
import StreamWebRTC

/// Bridges `RTCAudioDeviceModule` callbacks to Combine-based state so the
/// audio pipeline can stay in sync with application logic.
final class AudioDeviceModule: NSObject, RTCAudioDeviceModuleDelegate, Encodable, @unchecked Sendable {

    /// Helper constants used across the module.
    enum Constant {
        /// WebRTC interfaces return integer result codes. We use this typed/named
        /// constant to define the success of an operation.
        static let successResult = 0

        /// Audio pipeline floor in dB that we interpret as silence.
        static let silenceDB: Float = -160
    }

    /// Events emitted as the underlying audio engine changes state.
    enum Event: Equatable, CustomStringConvertible {
        /// Outbound audio surpassed the silence threshold.
        case speechActivityStarted
        /// Outbound audio dropped back to silence.
        case speechActivityEnded
        /// A new `AVAudioEngine` instance has been created.
        case didCreateAudioEngine(AVAudioEngine)
        /// The engine is about to enable playout/recording paths.
        case willEnableAudioEngine(AVAudioEngine, isPlayoutEnabled: Bool, isRecordingEnabled: Bool)
        /// The engine is about to start rendering.
        case willStartAudioEngine(AVAudioEngine, isPlayoutEnabled: Bool, isRecordingEnabled: Bool)
        /// The engine has fully stopped.
        case didStopAudioEngine(AVAudioEngine, isPlayoutEnabled: Bool, isRecordingEnabled: Bool)
        /// The engine was disabled after stopping.
        case didDisableAudioEngine(AVAudioEngine, isPlayoutEnabled: Bool, isRecordingEnabled: Bool)
        /// The engine will be torn down.
        case willReleaseAudioEngine(AVAudioEngine)
        /// The input graph is configured with a new source node.
        case configureInputFromSource(AVAudioEngine, source: AVAudioNode?, destination: AVAudioNode, format: AVAudioFormat)
        /// The output graph is configured with a destination node.
        case configureOutputFromSource(AVAudioEngine, source: AVAudioNode, destination: AVAudioNode?, format: AVAudioFormat)
        /// Voice processing knobs changed.
        case didUpdateAudioProcessingState(
            voiceProcessingEnabled: Bool,
            voiceProcessingBypassed: Bool,
            voiceProcessingAGCEnabled: Bool,
            stereoPlayoutEnabled: Bool
        )

        var description: String {
            switch self {
            case .speechActivityStarted:
                return ".speechActivityStarted"

            case .speechActivityEnded:
                return ".speechActivityEnded"

            case .didCreateAudioEngine(let engine):
                return ".didCreateAudioEngine(\(engine))"

            case .willEnableAudioEngine(let engine, let isPlayoutEnabled, let isRecordingEnabled):
                return ".willEnableAudioEngine(\(engine), isPlayoutEnabled:\(isPlayoutEnabled), isRecordingEnabled:\(isRecordingEnabled))"

            case .willStartAudioEngine(let engine, let isPlayoutEnabled, let isRecordingEnabled):
                return ".willStartAudioEngine(\(engine), isPlayoutEnabled:\(isPlayoutEnabled), isRecordingEnabled:\(isRecordingEnabled))"

            case .didStopAudioEngine(let engine, let isPlayoutEnabled, let isRecordingEnabled):
                return ".didStopAudioEngine(\(engine), isPlayoutEnabled:\(isPlayoutEnabled), isRecordingEnabled:\(isRecordingEnabled))"

            case .didDisableAudioEngine(let engine, let isPlayoutEnabled, let isRecordingEnabled):
                return ".didDisableAudioEngine(\(engine), isPlayoutEnabled:\(isPlayoutEnabled), isRecordingEnabled:\(isRecordingEnabled))"

            case .willReleaseAudioEngine(let engine):
                return ".willReleaseAudioEngine(\(engine))"

            case .configureInputFromSource(let engine, let source, let destination, let format):
                return ".configureInputFromSource(\(engine), source:\(source), destination:\(destination), format:\(format))"

            case .configureOutputFromSource(let engine, let source, let destination, let format):
                return ".configureOutputFromSource(\(engine), source:\(source), destination:\(destination), format:\(format))"

            case let .didUpdateAudioProcessingState(
                voiceProcessingEnabled,
                voiceProcessingBypassed,
                voiceProcessingAGCEnabled,
                stereoPlayoutEnabled
            ):
                return ".didUpdateAudioProcessingState(voiceProcessingEnabled:\(voiceProcessingEnabled), voiceProcessingBypassed:\(voiceProcessingBypassed), voiceProcessingAGCEnabled:\(voiceProcessingAGCEnabled), stereoPlayoutEnabled:\(stereoPlayoutEnabled))"
            }
        }
    }

    private struct AudioBufferInjectionPreState {
        var isAdvancedDuckingEnabled: Bool
        var duckingLevel: Int
        var isVoiceProcessingBypassed: Bool
        var isVoiceProcessingEnabled: Bool
        var isVoiceProcessingAGCEnabled: Bool
    }

    /// Tracks whether WebRTC is currently playing back audio.
    private let isPlayingSubject: CurrentValueSubject<Bool, Never>
    /// `true` while audio playout is active.
    var isPlaying: Bool { isPlayingSubject.value }
    /// Publisher that reflects playout activity changes.
    var isPlayingPublisher: AnyPublisher<Bool, Never> { isPlayingSubject.eraseToAnyPublisher() }

    /// Tracks whether WebRTC is capturing microphone samples.
    private let isRecordingSubject: CurrentValueSubject<Bool, Never>
    /// `true` while audio capture is active.
    var isRecording: Bool { isRecordingSubject.value }
    /// Publisher that reflects recording activity changes.
    var isRecordingPublisher: AnyPublisher<Bool, Never> { isRecordingSubject.eraseToAnyPublisher() }

    /// Tracks whether the microphone is muted at the ADM layer.
    private let isMicrophoneMutedSubject: CurrentValueSubject<Bool, Never>
    /// `true` if the microphone is muted.
    var isMicrophoneMuted: Bool { isMicrophoneMutedSubject.value }
    /// Publisher that reflects microphone mute changes.
    var isMicrophoneMutedPublisher: AnyPublisher<Bool, Never> { isMicrophoneMutedSubject.eraseToAnyPublisher() }

    /// Tracks whether stereo playout is configured.
    private let isStereoPlayoutEnabledSubject: CurrentValueSubject<Bool, Never>
    /// `true` if stereo playout is available and active.
    var isStereoPlayoutEnabled: Bool { isStereoPlayoutEnabledSubject.value }
    /// Publisher emitting stereo playout state.
    var isStereoPlayoutEnabledPublisher: AnyPublisher<Bool, Never> { isStereoPlayoutEnabledSubject.eraseToAnyPublisher() }

    /// Tracks whether VP processing is currently bypassed.
    private let isVoiceProcessingBypassedSubject: CurrentValueSubject<Bool, Never>
    /// `true` if the voice processing unit is bypassed.
    var isVoiceProcessingBypassed: Bool { isVoiceProcessingBypassedSubject.value }
    /// Publisher emitting VP bypass changes.
    var isVoiceProcessingBypassedPublisher: AnyPublisher<Bool, Never> { isVoiceProcessingBypassedSubject.eraseToAnyPublisher() }

    /// Tracks whether voice processing is enabled.
    private let isVoiceProcessingEnabledSubject: CurrentValueSubject<Bool, Never>
    /// `true` when Apple VP is active.
    var isVoiceProcessingEnabled: Bool { isVoiceProcessingEnabledSubject.value }
    /// Publisher emitting VP enablement changes.
    var isVoiceProcessingEnabledPublisher: AnyPublisher<Bool, Never> { isVoiceProcessingEnabledSubject.eraseToAnyPublisher() }

    /// Tracks whether automatic gain control is enabled inside VP.
    private let isVoiceProcessingAGCEnabledSubject: CurrentValueSubject<Bool, Never>
    /// `true` while AGC is active.
    var isVoiceProcessingAGCEnabled: Bool { isVoiceProcessingAGCEnabledSubject.value }
    /// Publisher emitting AGC changes.
    var isVoiceProcessingAGCEnabledPublisher: AnyPublisher<Bool, Never> { isVoiceProcessingAGCEnabledSubject.eraseToAnyPublisher() }

    /// `true` while muted speech detection is enabled in WebRTC.
    var isMutedSpeechDetectionEnabled: Bool { source.isRecordingAlwaysPreparedMode }

    /// Observes RMS audio levels (in dB) derived from the input tap.
    private let audioLevelSubject = CurrentValueSubject<Float, Never>(Constant.silenceDB) // default to silence
    /// Latest measured audio level.
    var audioLevel: Float { audioLevelSubject.value }
    /// Publisher emitting audio level updates.
    var audioLevelPublisher: AnyPublisher<Float, Never> { audioLevelSubject.eraseToAnyPublisher() }

    /// Wrapper around WebRTC `RTCAudioDeviceModule`.
    private let source: any RTCAudioDeviceModuleControlling
    /// Keeps the factory, which owns the threads that `source` calls, alive
    /// while the audio store still holds this module. Declared after `source`
    /// so that `source` is released first.
    private let factory: RTCPeerConnectionFactory?
    /// Manages Combine subscriptions generated by this module.
    private let disposableBag: DisposableBag = .init()

    /// Serializes every mutation of the underlying `AVAudioEngine` graph.
    ///
    /// The ADM is driven from independent queues (store middleware, the stereo
    /// playout effect, stats collection). `AVAudioEngine` is not thread-safe, so
    /// overlapping graph edits make WebRTC's `setVoiceProcessingEnabled` connect
    /// throw and crash the app. This lock keeps those operations mutually
    /// exclusive. It is recursive because `setMuted` calls `setRecording`.
    private let engineQueue = RecursiveQueue()
    /// Desired music vs last successful VP apply, including muted defer.
    @Atomic private var musicCapturePolicy = MusicCapturePolicy()
    /// True after `stopPlayout` succeeded and start has not. Kept off
    /// ``MusicCapturePolicy`` because rolling back that policy would
    /// clear restart debt together with a deferred capture apply.
    private var playoutRestartOwed = false

    /// Serial queue used to deliver events to observers.
    private let dispatchQueue: DispatchQueue
    /// Internal relay that feeds `publisher`.
    private let subject: PassthroughSubject<Event, Never>
    /// Object that taps engine nodes and publishes audio level data.
    private var audioLevelsAdapter: AudioEngineNodeAdapting
    /// Public stream of `Event` values describing engine transitions.
    let publisher: AnyPublisher<Event, Never>

    /// Retains engines by identity until WebRTC explicitly releases them.
    ///
    /// WebRTC can create a replacement engine before the previous engine has
    /// fully torn down. Releasing the previous engine during that overlap can
    /// race `AURemoteIO` deallocation.
    @Atomic private var retainedEngines: [ObjectIdentifier: AVAudioEngine] = [:]
    @Atomic private var engineInputContext: AVAudioEngine.InputContext? {
        didSet { audioBufferRenderer.configure(with: engineInputContext) }
    }

    private let audioBufferRenderer: AudioBufferRenderer = .init()

    private var preAudioBufferInjectionSnapshot: AudioBufferInjectionPreState?

    /// Textual diagnostics for logging and debugging.
    override var description: String {
        "{ " +
            "isPlaying:\(isPlaying)" +
            ", isRecording:\(isRecording)" +
            ", isMicrophoneMuted:\(isMicrophoneMuted)" +
            ", isStereoPlayoutEnabled:\(isStereoPlayoutEnabled)" +
            ", isVoiceProcessingBypassed:\(isVoiceProcessingBypassed)" +
            ", isVoiceProcessingEnabled:\(isVoiceProcessingEnabled)" +
            ", isVoiceProcessingAGCEnabled:\(isVoiceProcessingAGCEnabled)" +
            ", audioLevel:\(audioLevel)" +
            ", source:\(source)" +
            " }"
    }

    /// Creates a module that mirrors the provided WebRTC audio device module.
    /// - Parameter source: The audio device module implementation to observe.
    init(
        _ source: any RTCAudioDeviceModuleControlling,
        audioLevelsNodeAdapter: AudioEngineNodeAdapting = AudioEngineLevelNodeAdapter(),
        factory: RTCPeerConnectionFactory? = nil
    ) {
        self.source = source
        self.factory = factory
        self.isPlayingSubject = .init(source.isPlaying)
        self.isRecordingSubject = .init(source.isRecording)
        self.isMicrophoneMutedSubject = .init(source.isMicrophoneMuted)
        self.isStereoPlayoutEnabledSubject = .init(source.isStereoPlayoutEnabled)
        self.isVoiceProcessingBypassedSubject = .init(source.isVoiceProcessingBypassed)
        self.isVoiceProcessingEnabledSubject = .init(source.isVoiceProcessingEnabled)
        self.isVoiceProcessingAGCEnabledSubject = .init(source.isVoiceProcessingAGCEnabled)
        self.audioLevelsAdapter = audioLevelsNodeAdapter

        let dispatchQueue = DispatchQueue(label: "io.getstream.audiodevicemodule", qos: .userInteractive)
        let subject = PassthroughSubject<Event, Never>()
        self.subject = subject
        self.dispatchQueue = dispatchQueue
        self.publisher = subject
            .receive(on: dispatchQueue)
            .eraseToAnyPublisher()
        super.init()

        subject
            .log(.debug, subsystems: .audioSession) { "\($0)" }
            .sink { _ in }
            .store(in: disposableBag)

        audioLevelsAdapter.subject = audioLevelSubject
        source.observer = self
    }

    // MARK: - Recording

    /// Reinitializes the ADM, clearing its internal audio graph state.
    /// - Note: Serialized on ``engineQueue`` with other engine mutations.
    func reset() {
        engineQueue.sync { _ = source.reset() }
    }

    /// Switches between stereo and mono playout while keeping the recording
    /// state consistent across reinitializations.
    ///
    /// Pass `restoringVoiceProcessing: false` when installing an ADM on the
    /// audio store queue. ``setVoiceProcessingEnabled`` can block that
    /// queue and stall join. Live stereo toggles keep the default.
    ///
    /// - Parameter isPreferred: `true` when stereo output should be used.
    /// - Parameter restoringVoiceProcessing: When `false`, only mute mode,
    ///   preference, and bypass are applied.
    /// - Note: Serialized on ``engineQueue`` with other engine mutations.
    func setStereoPlayoutPreference(
        _ isPreferred: Bool,
        restoringVoiceProcessing: Bool = true
    ) {
        engineQueue.sync {
            applyStereoPlayoutPreferenceLocked(isPreferred)
            if restoringVoiceProcessing {
                restoreVoiceProcessingAfterStereoLocked()
            }
        }
    }

    /// Stores other-audio ducking on the audio engine.
    ///
    /// The engine applies it when voice processing and capture are on.
    /// A matching value is left unchanged.
    func setOtherAudioDucking(_ configuration: OtherAudioDuckingConfiguration) {
        engineQueue.sync {
            let level = configuration.level.rawValue
            if source.duckingLevel != level {
                source.duckingLevel = level
            }
            if source.isAdvancedDuckingEnabled != configuration.isAdvancedDuckingEnabled {
                source.isAdvancedDuckingEnabled = configuration.isAdvancedDuckingEnabled
            }
        }
    }

    /// Mute mode, stereo preference, and VP bypass. Does not rebuild I/O.
    private func applyStereoPlayoutPreferenceLocked(_ isPreferred: Bool) {
        _ = source.setMuteMode(
            isPreferred ? .inputMixer : .voiceProcessing
        )
        if isPreferred {
            _ = source.setRecordingAlwaysPreparedMode(false)
        }
        source.prefersStereoPlayout = isPreferred
        source.isVoiceProcessingBypassed = isPreferred
    }

    /// Applies the in-call music capture policy to Voice Processing.
    ///
    /// Music disables VP (not just bypass) so I/O recreates on Remote I/O
    /// after the session leaves VoiceChat. Bypass is a live-graph flag and
    /// does not rebuild I/O. Echo on speaker is the cost until software
    /// AEC exists.
    ///
    /// - Throws: `ClientError` when WebRTC returns a non-zero code from
    ///   `setVoiceProcessingEnabled`. The applicator rolls the session
    ///   back so the call is not left VoiceChat-off / VP-on.
    /// - Note: While muted, pending is stored and applied on unmute.
    func setMusicCaptureEnabled(_ isEnabled: Bool) throws {
        try engineQueue.sync {
            guard musicCapturePolicy.needsCaptureApply(
                desiredMusic: isEnabled
            ) else { return }
            let shouldRestorePlayout = shouldRestorePlayoutLocked()
            let previousPolicy = musicCapturePolicy
            musicCapturePolicy.setDesiredMusic(
                isEnabled,
                restorePlayout: shouldRestorePlayout,
                isMuted: isMicrophoneMuted
            )
            guard !isMicrophoneMuted else { return }
            do {
                try applyDesiredCapturePolicyLocked(
                    restorePlayout: shouldRestorePlayout
                )
            } catch {
                musicCapturePolicy = previousPolicy
                throw error
            }
        }
    }

    /// Re-applies mute mode after stereo changes, or rebuilds VP when
    /// leaving ``MusicCapturePolicy.Applied/voiceWhileStereo``.
    ///
    /// Never-music stereo only bypasses. Music-exit with stereo left VP
    /// disabled; stereo-off must `setVoiceProcessingEnabled(true)`.
    private func restoreVoiceProcessingAfterStereoLocked() {
        let stereo = source.prefersStereoPlayout
        let restorePlayout = shouldRestorePlayoutLocked()
        guard musicCapturePolicy.needsVoiceProcessingRestore(
            stereoPreferred: stereo
        ) else {
            applyVoiceProcessingPolicyLocked()
            return
        }
        if isMicrophoneMuted {
            musicCapturePolicy.setDesiredMusic(
                false,
                restorePlayout: restorePlayout,
                isMuted: true
            )
            applyVoiceProcessingPolicyLocked()
            return
        }
        do {
            try applyDesiredCapturePolicyLocked(
                restorePlayout: restorePlayout
            )
        } catch {
            applyVoiceProcessingPolicyLocked()
        }
    }

    /// Stereo only *bypasses* VP; music *disables* it on capture apply.
    /// Must not call `setVoiceProcessingEnabled` (never-music stereo).
    private func applyVoiceProcessingPolicyLocked() {
        let stereo = source.prefersStereoPlayout
        let bypass = musicCapturePolicy.bypassVoiceProcessing(
            stereoPreferred: stereo
        )
        source.isVoiceProcessingBypassed = bypass
        _ = source.setMuteMode(
            bypass ? .inputMixer : .voiceProcessing
        )
    }

    /// Marks applied on success; rolls back to last success on throw.
    private func applyDesiredCapturePolicyLocked(
        restorePlayout: Bool
    ) throws {
        do {
            try applyCapturePolicyLocked(
                musicCapturePolicy.configuration(
                    stereoPreferred: source.prefersStereoPlayout
                ),
                restorePlayout: restorePlayout
            )
            musicCapturePolicy.markApplied(
                stereoPreferred: source.prefersStereoPlayout
            )
        } catch {
            try? applyCapturePolicyLocked(
                musicCapturePolicy.appliedConfiguration,
                restorePlayout: false
            )
            if playoutRestartOwed {
                try? completePlayoutRestartLocked()
            }
            throw error
        }
    }

    private func applyCapturePolicyLocked(
        _ configuration: MusicCapturePolicy.Configuration,
        restorePlayout: Bool
    ) throws {
        try throwingExecution("Unable to setVoiceProcessingEnabled") {
            source.setVoiceProcessingEnabled(
                configuration.voiceProcessingEnabled
            )
        }
        source.isVoiceProcessingAGCEnabled = configuration.agcEnabled
        source.isVoiceProcessingBypassed =
            configuration.bypassVoiceProcessing
        _ = source.setMuteMode(configuration.muteMode)
        if restorePlayout {
            try resetPlayoutLocked()
        }
    }

    /// Enables or disables WebRTC muted speech detection.
    /// - Parameter isEnabled: `true` to receive muted speech activity events.
    /// - Throws: `ClientError` when the underlying module reports a failure.
    /// - Note: Serialized on ``engineQueue`` with other engine mutations.
    func setMutedSpeechDetectionEnabled(_ isEnabled: Bool) throws {
        try engineQueue.sync {
            guard isEnabled != source.isRecordingAlwaysPreparedMode else {
                return
            }

            try throwingExecution("Unable to setMutedSpeechDetectionEnabled:\(isEnabled)") {
                source.setRecordingAlwaysPreparedMode(isEnabled)
            }
        }
    }

    /// Allows the audio engine to run only when its owner is ready.
    func setEngineAvailability(_ isAvailable: Bool) throws {
        try engineQueue.sync {
            try throwingExecution("Unable to setEngineAvailability:\(isAvailable)") {
                source.setEngineAvailability(
                    .init(
                        isInputAvailable: isAvailable,
                        isOutputAvailable: isAvailable
                    )
                )
            }
        }
    }

    /// Starts or stops speaker playout on the ADM, retrying transient failures.
    /// - Parameter isActive: `true` to start playout, `false` to stop.
    /// - Throws: `ClientError` when WebRTC returns a non-zero status.
    /// - Note: Serialized on ``engineQueue`` with other engine mutations.
    func setPlayout(_ isActive: Bool) throws {
        try engineQueue.sync {
            // After a failed start `isPlaying` is false, but WebRTC keeps
            // the request and retries it. Always send a stop to clear it.
            if isActive, isPlaying {
                return
            }
            if isActive {
                if source.isPlayoutInitialized {
                    try throwingExecution("Unable to start playout") {
                        source.startPlayout()
                    }
                } else {
                    try throwingExecution("Unable to initAndStart playout") {
                        source.initAndStartPlayout()
                    }
                }
            } else {
                try throwingExecution("Unable to stop playout") {
                    source.stopPlayout()
                }
            }
        }
    }

    /// Restarts playout. Caller must already be on ``engineQueue``.
    private func resetPlayoutLocked() throws {
        try throwingExecution("Unable to stop playout") {
            source.stopPlayout()
        }
        playoutRestartOwed = true
        try completePlayoutRestartLocked()
    }

    /// Completes a playout restart after a successful stop. Clears debt
    /// only after start succeeds.
    private func completePlayoutRestartLocked() throws {
        if source.isPlayoutInitialized {
            try throwingExecution("Unable to start playout") {
                source.startPlayout()
            }
        } else {
            try throwingExecution("Unable to initAndStart playout") {
                source.initAndStartPlayout()
            }
        }
        playoutRestartOwed = false
    }

    private func shouldRestorePlayoutLocked() -> Bool {
        isPlaying
            || source.isPlaying
            || musicCapturePolicy.pendingRestorePlayout
            || playoutRestartOwed
    }

    /// Starts or stops capture while keeping published state synchronized with
    /// the wrapped audio device module.
    ///
    /// Enabling snapshots the requested mute state before native recording
    /// starts because WebRTC may reset that state while rebuilding its input
    /// path. The mute state is restored before recording is published so
    /// observers never receive an active state while restoration is pending.
    ///
    /// If mute restoration fails, the native start is rolled back before the
    /// restoration error is returned. If rollback also fails, the cached
    /// recording and mute values are refreshed from the native module before
    /// the rollback error is returned.
    ///
    /// - Parameter isEnabled: When `true` recording starts, otherwise stops.
    /// - Throws: `ClientError` when start, stop, mute restoration, or rollback
    ///   fails in the underlying module.
    /// - Important: Native mutations and publisher updates are serialized on
    ///   ``engineQueue`` with the other audio-engine operations.
    func setRecording(_ isEnabled: Bool) throws {
        try setRecording(isEnabled, isUnmuting: false)
    }

    /// - Parameter isUnmuting: `true` when an unmute request starts capture.
    ///   A failed start then stays unmuted, so the user is heard on the retry.
    private func setRecording(_ isEnabled: Bool, isUnmuting: Bool) throws {
        try engineQueue.sync {
            // After a failed start `isRecording` is false, but WebRTC keeps
            // the request and retries it. Always send a stop to clear it.
            if isEnabled, isRecording {
                return
            }
            let isMicrophoneMuted = self.isMicrophoneMuted
            if isEnabled {
                do {
                    if source.isRecordingInitialized {
                        try throwingExecution("Unable to start recording") {
                            source.startRecording()
                        }
                    } else {
                        try throwingExecution("Unable to initAndStart recording") {
                            source.initAndStartRecording()
                        }
                    }
                } catch {
                    // The native start unmutes and WebRTC retries a failed
                    // start later with the mute state that we leave here.
                    if isUnmuting {
                        isMicrophoneMutedSubject.send(source.isMicrophoneMuted)
                    } else if source.isMicrophoneMuted != isMicrophoneMuted {
                        log.throwing(
                            "Unable to restore mute.",
                            subsystems: .audioSession
                        ) {
                            try throwingExecution("Unable to restore mute") {
                                source.setMicrophoneMuted(isMicrophoneMuted)
                            }
                        }
                    }
                    throw error
                }
            } else {
                try throwingExecution("Unable to stop recording") {
                    source.stopRecording()
                }
            }

            if isEnabled {
                do {
                    try setMuted(
                        isMicrophoneMuted,
                        startRecordingIfNeeded: false
                    )
                } catch let restorationError {
                    do {
                        try throwingExecution(
                            "Unable to stop recording after mute restoration failed"
                        ) {
                            source.stopRecording()
                        }
                    } catch {
                        isRecordingSubject.send(source.isRecording)
                        if source.isMicrophoneMuted != self.isMicrophoneMuted {
                            isMicrophoneMutedSubject.send(source.isMicrophoneMuted)
                        }
                        throw error
                    }
                    throw restorationError
                }
            }
            isRecordingSubject.send(isEnabled)
        }
    }

    /// Updates both native and published microphone mute state.
    ///
    /// Unmuting starts recording first when capture is stopped. When the native
    /// state already matches the request, the cached publisher is still
    /// reconciled because native recording transitions may have changed state
    /// without updating the wrapper.
    ///
    /// - Parameter isMuted: `true` to mute the microphone, `false` to unmute.
    /// - Throws: `ClientError` when the underlying module reports a failure.
    /// - Important: The operation is serialized on ``engineQueue`` and may
    ///   re-enter it to start recording before an unmute request is applied.
    func setMuted(_ isMuted: Bool) throws {
        try engineQueue.sync {
            try setMuted(isMuted, startRecordingIfNeeded: true)
        }
    }

    /// Forces the ADM to recompute whether stereo output is supported.
    /// - Note: Serialized on ``engineQueue`` with other engine mutations.
    func refreshStereoPlayoutState() {
        engineQueue.sync { source.refreshStereoPlayoutState() }
    }

    /// Applies mute state with explicit control over recording activation.
    ///
    /// Normal mute requests may start recording before unmuting. Recording
    /// recovery disables that behavior because native recording has already
    /// started while the published recording state is intentionally pending.
    ///
    /// - Parameters:
    ///   - isMuted: The mute state to apply and publish.
    ///   - startRecordingIfNeeded: Whether an unmute request may start capture.
    /// - Throws: `ClientError` when recording activation or the native mute
    ///   operation fails.
    private func setMuted(
        _ isMuted: Bool,
        startRecordingIfNeeded: Bool
    ) throws {
        guard isMuted != source.isMicrophoneMuted else {
            if isMuted != isMicrophoneMuted {
                isMicrophoneMutedSubject.send(isMuted)
            }
            if !isMuted {
                try applyDeferredCapturePolicyLocked()
            }
            return
        }

        if !isMuted, startRecordingIfNeeded, !isRecording {
            try setRecording(true, isUnmuting: true)
        }

        try throwingExecution("Unable to setMicrophoneMuted:\(isMuted)") {
            source.setMicrophoneMuted(isMuted)
        }

        isMicrophoneMutedSubject.send(isMuted)
        if !isMuted {
            try applyDeferredCapturePolicyLocked()
        }
    }

    /// Apply muted music toggles after unmute. Pending stays until success.
    private func applyDeferredCapturePolicyLocked() throws {
        guard musicCapturePolicy.hasPendingApply else { return }
        do {
            try applyDesiredCapturePolicyLocked(
                restorePlayout: shouldRestorePlayoutLocked()
            )
        } catch {
            let capturePolicyError = error
            try throwingExecution(
                "Unable to restore microphone mute after capture policy failure"
            ) {
                source.setMicrophoneMuted(true)
            }
            isMicrophoneMutedSubject.send(true)
            throw capturePolicyError
        }
    }

    // MARK: - Audio Buffer injection

    /// Enqueues a screen share audio sample buffer for playback.
    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        audioBufferRenderer.enqueue(sampleBuffer)
    }

    // MARK: - RTCAudioDeviceModuleDelegate

    /// Receives speech activity notifications emitted by WebRTC VAD.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        didReceiveSpeechActivityEvent speechActivityEvent: RTCSpeechActivityEvent
    ) {
        switch speechActivityEvent {
        case .started:
            subject.send(.speechActivityStarted)
        case .ended:
            subject.send(.speechActivityEnded)
        @unknown default:
            break
        }
    }

    /// Stores the created engine reference and emits an event so observers can
    /// hook into the audio graph configuration.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        didCreateEngine engine: AVAudioEngine
    ) -> Int {
        let identifier = ObjectIdentifier(engine)
        _retainedEngines.mutate {
            var retainedEngines = $0
            retainedEngines[identifier] = engine
            return retainedEngines
        }
        subject.send(.didCreateAudioEngine(engine))
        return Constant.successResult
    }

    /// Keeps local playback/recording state in sync as WebRTC enables the
    /// corresponding engine paths.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        willEnableEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        subject.send(
            .willEnableAudioEngine(
                engine,
                isPlayoutEnabled: isPlayoutEnabled,
                isRecordingEnabled: isRecordingEnabled
            )
        )
        isPlayingSubject.send(isPlayoutEnabled)
        isRecordingSubject.send(isRecordingEnabled)
        return Constant.successResult
    }

    /// Mirrors state when the engine is about to start running and delivering
    /// audio samples.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        willStartEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        subject.send(
            .willStartAudioEngine(
                engine,
                isPlayoutEnabled: isPlayoutEnabled,
                isRecordingEnabled: isRecordingEnabled
            )
        )
        isPlayingSubject.send(isPlayoutEnabled)
        isRecordingSubject.send(isRecordingEnabled)

        return Constant.successResult
    }

    /// Updates state and notifies observers once the engine has completely
    /// stopped.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        didStopEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        if let liveEngine = engineInputContext?.engine,
           liveEngine !== engine {
            return Constant.successResult
        }
        subject.send(
            .didStopAudioEngine(
                engine,
                isPlayoutEnabled: isPlayoutEnabled,
                isRecordingEnabled: isRecordingEnabled
            )
        )
        isPlayingSubject.send(isPlayoutEnabled)
        isRecordingSubject.send(isRecordingEnabled)
        handleEngineStoppedOrDisabled(
            isRecordingEnabled: isRecordingEnabled,
            clearInputContext: false
        )
        return Constant.successResult
    }

    /// Tracks when the engine has been disabled after stopping so clients can
    /// react (e.g., rebuilding audio graphs).
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        didDisableEngine engine: AVAudioEngine,
        isPlayoutEnabled: Bool,
        isRecordingEnabled: Bool
    ) -> Int {
        if let liveEngine = engineInputContext?.engine,
           liveEngine !== engine {
            return Constant.successResult
        }
        subject.send(
            .didDisableAudioEngine(
                engine,
                isPlayoutEnabled: isPlayoutEnabled,
                isRecordingEnabled: isRecordingEnabled
            )
        )
        isPlayingSubject.send(isPlayoutEnabled)
        isRecordingSubject.send(isRecordingEnabled)
        handleEngineStoppedOrDisabled(
            isRecordingEnabled: isRecordingEnabled,
            clearInputContext: true
        )
        return Constant.successResult
    }

    /// Clears internal references before WebRTC disposes the engine.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        willReleaseEngine engine: AVAudioEngine
    ) -> Int {
        let identifier = ObjectIdentifier(engine)
        _retainedEngines.mutate {
            var retainedEngines = $0
            retainedEngines[identifier] = nil
            return retainedEngines
        }
        subject.send(.willReleaseAudioEngine(engine))
        // Uninstall unless a different live engine still owns the tap
        // (music keep-graph). Voice disable nils the context, so that
        // release still uninstalls.
        let liveEngine = engineInputContext?.engine
        if liveEngine == nil || liveEngine === engine {
            audioLevelsAdapter.uninstall(on: 0)
            audioBufferRenderer.reset()
            engineInputContext = nil
        }
        return Constant.successResult
    }

    /// VP disable unlinks I/O. WebRTC reports didStop/didDisable while
    /// input is still live; resetting the injector then disconnects the
    /// mic. Keep the graph only for music, and only while recording is
    /// still live. Never-music stop still resets the renderer; disable
    /// still nils `engineInputContext`. Stereo only bypasses VP.
    private func handleEngineStoppedOrDisabled(
        isRecordingEnabled: Bool,
        clearInputContext: Bool
    ) {
        if isRecordingEnabled, musicCapturePolicy.desiredMusicEnabled {
            audioBufferRenderer.stop()
            return
        }
        audioBufferRenderer.reset()
        if clearInputContext {
            engineInputContext = nil
        }
    }

    /// Keeps observers informed when WebRTC sets up the input graph and installs
    /// an audio level tap to monitor microphone activity.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        engine: AVAudioEngine,
        configureInputFromSource source: AVAudioNode?,
        toDestination destination: AVAudioNode,
        format: AVAudioFormat,
        context: [AnyHashable: Any]
    ) -> Int {
        engineInputContext = .init(
            engine: engine,
            source: source,
            destination: destination,
            format: format
        )

        subject.send(
            .configureInputFromSource(
                engine,
                source: source,
                destination: destination,
                format: format
            )
        )

        audioLevelsAdapter.installInputTap(
            on: destination,
            format: format,
            bus: 0,
            bufferSize: 1024
        )

        return Constant.successResult
    }

    /// Emits an event whenever WebRTC reconfigures the output graph.
    func audioDeviceModule(
        _ audioDeviceModule: RTCAudioDeviceModule,
        engine: AVAudioEngine,
        configureOutputFromSource source: AVAudioNode,
        toDestination destination: AVAudioNode?,
        format: AVAudioFormat,
        context: [AnyHashable: Any]
    ) -> Int {
        subject.send(
            .configureOutputFromSource(
                engine,
                source: source,
                destination: destination,
                format: format
            )
        )
        return Constant.successResult
    }

    /// Currently unused: CallKit/RoutePicker own the device selection UX.
    func audioDeviceModuleDidUpdateDevices(
        _ audioDeviceModule: RTCAudioDeviceModule
    ) {
        // No-op
    }

    /// Mirrors state changes coming from CallKit/WebRTC voice-processing
    /// controls so UI can reflect the correct toggles.
    func audioDeviceModule(
        _ module: RTCAudioDeviceModule,
        didUpdateAudioProcessingState state: RTCAudioProcessingState
    ) {
        subject.send(
            .didUpdateAudioProcessingState(
                voiceProcessingEnabled: state.voiceProcessingEnabled,
                voiceProcessingBypassed: state.voiceProcessingBypassed,
                voiceProcessingAGCEnabled: state.voiceProcessingAGCEnabled,
                stereoPlayoutEnabled: state.stereoPlayoutEnabled
            )
        )
        isVoiceProcessingEnabledSubject.send(state.voiceProcessingEnabled)
        isVoiceProcessingBypassedSubject.send(state.voiceProcessingBypassed)
        isVoiceProcessingAGCEnabledSubject.send(state.voiceProcessingAGCEnabled)
        isStereoPlayoutEnabledSubject.send(state.stereoPlayoutEnabled)
    }

    /// Mirrors the subset of properties that can be encoded for debugging.
    private enum CodingKeys: String, CodingKey {
        case isPlaying
        case isRecording
        case isMicrophoneMuted
        case isStereoPlayoutEnabled
        case isVoiceProcessingBypassed
        case isVoiceProcessingEnabled
        case isVoiceProcessingAGCEnabled

        case audioLevel
    }

    /// Serializes the module state, primarily for diagnostic payloads.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isPlaying, forKey: .isPlaying)
        try container.encode(isRecording, forKey: .isRecording)
        try container.encode(isMicrophoneMuted, forKey: .isMicrophoneMuted)
        try container.encode(isStereoPlayoutEnabled, forKey: .isStereoPlayoutEnabled)
        try container.encode(isVoiceProcessingBypassed, forKey: .isVoiceProcessingBypassed)
        try container.encode(isVoiceProcessingEnabled, forKey: .isVoiceProcessingEnabled)
        try container.encode(isVoiceProcessingAGCEnabled, forKey: .isVoiceProcessingAGCEnabled)
        try container.encode(audioLevel, forKey: .audioLevel)
    }

    // MARK: - Private helpers

    /// Runs a WebRTC ADM call and translates its integer result into a
    /// `ClientError` enriched with call-site metadata.
    private func throwingExecution(
        _ message: @autoclosure () -> String,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line,
        _ operation: () -> Int
    ) throws {
        let result = operation()

        guard result != Constant.successResult else {
            return
        }

        throw ClientError(
            "\(message()) (Error code:\(result))",
            file,
            line
        )
    }
}

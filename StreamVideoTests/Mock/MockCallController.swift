//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
@testable import StreamVideo

final class MockCallController: CallController, Mockable, @unchecked Sendable {
    typealias FunctionKey = MockFunctionKey

    enum MockFunctionKey: Hashable, CaseIterable {
        case join
        case leave
        case setDisconnectionTimeout
        case setVideoCaptureSession
        case setMaxConsecutiveNegotiationFailures
        case observeWebRTCStateUpdated
        case trace
        case changeAudioState
        case changeVideoState
        case changeSoundState
        case changeCameraMode
        case updateOwnCapabilities
        case enableClientCapabilities
        case disableClientCapabilities
        case setAudioBitrateProfile
    }

    enum MockFunctionInputKey: Payloadable {
        case setDisconnectionTimeout(timeout: TimeInterval)
        case setVideoCaptureSession(videoCaptureSession: AVCaptureSession)
        case setMaxConsecutiveNegotiationFailures(count: Int)

        case join(
            create: Bool = true,
            callSettings: CallSettings?,
            options: CreateCallOptions?,
            ring: Bool = false,
            notify: Bool = false,
            source: JoinSource,
            policy: WebRTCJoinPolicy,
            coordinatorJoinAttemptCount: Int
        )

        case leave(reason: String?)

        case observeWebRTCStateUpdated

        case trace(WebRTCTrace)

        case changeAudioState(Bool)

        case changeVideoState(Bool)

        case changeSoundState(Bool)

        case changeCameraMode(CameraPosition)

        case updateOwnCapabilities([OwnCapability])

        case enableClientCapabilities(Set<ClientCapability>)

        case disableClientCapabilities(Set<ClientCapability>)

        case setAudioBitrateProfile(AudioBitrateProfile)

        var payload: Any {
            switch self {
            case let .setDisconnectionTimeout(timeout):
                return timeout
            case let .setVideoCaptureSession(videoCaptureSession):
                return videoCaptureSession
            case let .setMaxConsecutiveNegotiationFailures(count):
                return count
            case let .join(
                create,
                callSettings,
                options,
                ring,
                notify,
                source,
                policy,
                coordinatorJoinAttemptCount
            ):
                return (create, callSettings, options, ring, notify, source, policy, coordinatorJoinAttemptCount)
            case let .leave(reason):
                return reason ?? ""
            case .observeWebRTCStateUpdated:
                return ()
            case let .trace(trace):
                return trace
            case let .changeAudioState(value):
                return value
            case let .changeVideoState(value):
                return value
            case let .changeSoundState(value):
                return value
            case let .changeCameraMode(value):
                return value
            case let .updateOwnCapabilities(value):
                return value
            case let .enableClientCapabilities(value):
                return value
            case let .disableClientCapabilities(value):
                return value
            case let .setAudioBitrateProfile(value):
                return value
            }
        }
    }

    /// The `enableHLSPlayback` value of each join.
    @Atomic var recordedEnableHLSPlayback: [Bool] = []
    var stubbedProperty: [String: Any] = [:]
    var stubbedFunction: [FunctionKey: Any] = [:]
    @Atomic var stubbedFunctionInput: [FunctionKey: [MockFunctionInputKey]] = FunctionKey
        .allCases
        .reduce(into: [FunctionKey: [MockFunctionInputKey]]()) { $0[$1] = [] }
    var setAudioBitrateProfileHandler: (@Sendable (AudioBitrateProfile) async throws -> Void)?
    var sessionIDHandler: (@Sendable () async -> Void)?
    /// Runs when `joinCall` starts, before it records or answers.
    var joinCallHandler: (@Sendable () -> Void)?
    /// Runs when `joinCall` returns or throws.
    var joinCallEndedHandler: (@Sendable () -> Void)?

    /// Makes the player that the stats of an HLS player watch, instead of the
    /// HLS player. An HLS player cannot report a time control status that a
    /// test controls.
    nonisolated(unsafe) var makeStatsPlayer: (@MainActor () -> AVPlayer)?

    convenience init(
        defaultAPI: DefaultAPIEndpoints = MockDefaultAPIEndpoints(),
        initialCallSettings: CallSettings = .default,
        hlsStateAdapter: HLSStateAdapter = .init()
    ) {
        self.init(
            defaultAPI: defaultAPI,
            user: .dummy(),
            callId: .unique,
            callType: .unique,
            apiKey: .unique,
            videoConfig: .dummy(),
            initialCallSettings: initialCallSettings,
            cachedLocation: nil,
            hlsStateAdapter: hlsStateAdapter
        )
    }

    func stub<T>(for keyPath: KeyPath<MockCallController, T>, with value: T) {
        stubbedProperty[propertyKey(for: keyPath)] = value
    }

    func stub<T>(for function: FunctionKey, with value: T) {
        stubbedFunction[function] = value
    }

    override func joinCall(
        create: Bool = true,
        callSettings: CallSettings?,
        options: CreateCallOptions? = nil,
        ring: Bool = false,
        notify: Bool = false,
        source: JoinSource,
        policy: WebRTCJoinPolicy = .default,
        enableHLSPlayback: Bool = false,
        coordinatorJoinAttemptCount: Int = 0
    ) async throws -> JoinCallResponse {
        joinCallHandler?()
        defer { joinCallEndedHandler?() }
        recordedEnableHLSPlayback.append(enableHLSPlayback)
        stubbedFunctionInput[.join]?.append(
            .join(
                create: create,
                callSettings: callSettings,
                options: options,
                ring: ring,
                notify: notify,
                source: source,
                policy: policy,
                coordinatorJoinAttemptCount: coordinatorJoinAttemptCount
            )
        )

        if let callSettings {
            await call?.state.update(callSettings: callSettings)
        }

        if let stub = stubbedFunction[.join] as? JoinCallResponse {
            // The authenticator applies the capabilities before it returns.
            // Without it, the controller's mirror resets the call state later.
            await super.updateOwnCapabilities(ownCapabilities: stub.ownCapabilities)
            return stub
        } else if let joinError = stubbedFunction[.join] as? Error {
            throw joinError
        } else {
            return try await super.joinCall(
                create: create,
                callSettings: callSettings,
                options: options,
                ring: ring,
                notify: notify,
                source: source,
                policy: policy,
                enableHLSPlayback: enableHLSPlayback,
                coordinatorJoinAttemptCount: coordinatorJoinAttemptCount
            )
        }
    }

    @MainActor
    override func makeHLSStatsAdapter(player: AVPlayer, call: Call) -> HLSStatsAdapter? {
        super.makeHLSStatsAdapter(player: makeStatsPlayer?() ?? player, call: call)
    }

    override func sessionID() async -> String {
        await sessionIDHandler?()
        return await super.sessionID()
    }

    override func setDisconnectionTimeout(_ timeout: TimeInterval) {
        stubbedFunctionInput[.setDisconnectionTimeout]?
            .append(.setDisconnectionTimeout(timeout: timeout))
    }

    override func setVideoCaptureSession(_ videoCaptureSession: AVCaptureSession) {
        stubbedFunctionInput[.setVideoCaptureSession]?
            .append(.setVideoCaptureSession(videoCaptureSession: videoCaptureSession))
    }

    override func setMaxConsecutiveNegotiationFailures(_ count: Int) {
        stubbedFunctionInput[.setMaxConsecutiveNegotiationFailures]?
            .append(.setMaxConsecutiveNegotiationFailures(count: count))
    }

    @Atomic var leaveInitiators: [Call.LeaveInitiator] = []

    override func leave(
        reason: String?,
        initiator: Call.LeaveInitiator = .unknown
    ) {
        leaveInitiators.append(initiator)
        stubbedFunctionInput[.leave]?
            .append(.leave(reason: reason))
    }

    override func observeWebRTCStateUpdated() {
        stubbedFunctionInput[.observeWebRTCStateUpdated]?
            .append(.observeWebRTCStateUpdated)
    }

    override func trace(_ trace: WebRTCTrace) async {
        stubbedFunctionInput[.trace]?
            .append(.trace(trace))
    }

    override func changeVideoState(isEnabled: Bool) async throws {
        stubbedFunctionInput[.changeVideoState]?
            .append(.changeVideoState(isEnabled))
    }

    override func changeSoundState(isEnabled: Bool) async throws {
        stubbedFunctionInput[.changeSoundState]?
            .append(.changeSoundState(isEnabled))
    }

    override func changeAudioState(
        isEnabled: Bool,
        file: StaticString,
        function: StaticString,
        line: UInt
    ) async throws {
        stubbedFunctionInput[.changeAudioState]?
            .append(.changeAudioState(isEnabled))
    }

    override func changeCameraMode(position: CameraPosition) async throws {
        stubbedFunctionInput[.changeCameraMode]?
            .append(.changeCameraMode(position))
    }

    override func updateOwnCapabilities(ownCapabilities: [OwnCapability]) async {
        stubbedFunctionInput[.updateOwnCapabilities]?
            .append(.updateOwnCapabilities(ownCapabilities))
    }

    override func enableClientCapabilities(
        _ capabilities: Set<ClientCapability>
    ) async {
        stubbedFunctionInput[.enableClientCapabilities]?
            .append(.enableClientCapabilities(capabilities))
    }

    override func disableClientCapabilities(
        _ capabilities: Set<ClientCapability>
    ) async {
        stubbedFunctionInput[.disableClientCapabilities]?
            .append(.disableClientCapabilities(capabilities))
    }

    override func setAudioBitrateProfile(_ profile: AudioBitrateProfile) async throws {
        stubbedFunctionInput[.setAudioBitrateProfile]?
            .append(.setAudioBitrateProfile(profile))
        try await setAudioBitrateProfileHandler?(profile)
        if let error = stubbedFunction[.setAudioBitrateProfile] as? Error {
            throw error
        }
    }
}

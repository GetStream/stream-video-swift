//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
@testable import StreamVideo

final class MockCall: Call, Mockable, @unchecked Sendable {

    typealias FunctionKey = MockCallFunctionKey
    typealias FunctionInputKey = MockCallFunctionInputKey

    enum MockCallFunctionKey: Hashable, CaseIterable {
        case create
        case get
        case accept
        case reject
        case join
        case leave
        case updateTrackSize
        case callKitActivated
        case ring
        case setVideoFilter
        case updateRingState
        case getRingState
    }

    enum MockCallFunctionInputKey: Payloadable {
        case join(
            create: Bool,
            options: CreateCallOptions?,
            ring: Bool,
            notify: Bool,
            callSettings: CallSettings?,
            policy: WebRTCJoinPolicy
        )

        case updateTrackSize(trackSize: CGSize, participant: CallParticipant)

        case callKitActivated(audioSession: AVAudioSessionProtocol)

        case reject(reason: String?)

        case leave(reason: String?)

        case ring(request: RingCallRequest)

        case setVideoFilter(videoFilter: VideoFilter?)

        case get

        case accept

        case updateRingState(callSessionId: String)

        var payload: Any {
            switch self {
            case let .join(create, options, ring, notify, callSettings, policy):
                return (create, options, ring, notify, callSettings, policy)

            case let .updateTrackSize(trackSize, participant):
                return (trackSize, participant)

            case let .callKitActivated(audioSession):
                return audioSession

            case let .reject(reason):
                return reason ?? ""

            case let .leave(reason):
                return reason ?? ""

            case let .ring(request):
                return request

            case let .setVideoFilter(videoFilter):
                return videoFilter ?? NSNull()

            case .get:
                return NSNull()

            case .accept:
                return NSNull()

            case let .updateRingState(callSessionId):
                return callSessionId
            }
        }
    }

    var stubbedProperty: [String: Any]
    var stubbedFunction: [FunctionKey: Any] = [:]
    @Atomic var stubbedFunctionInput: [FunctionKey: [FunctionInputKey]] = FunctionKey.allCases
        .reduce(into: [FunctionKey: [FunctionInputKey]]()) { $0[$1] = [] }
    @Atomic var recordedJoinInterceptors: [CallJoinIntercepting?] = []
    /// The `enableHLSPlayback` value of each join.
    @Atomic var recordedEnableHLSPlayback: [Bool] = []
    /// When set, `join` throws this error instead of returning the stubbed
    /// response, allowing tests to drive join-failure paths.
    var stubbedJoinError: Error?
    var waitForJoinToResume = false
    var onJoinStarted: (@Sendable () -> Void)?
    var onJoinFinished: (@Sendable () -> Void)?
    var onJoinResumed: (@Sendable (MockCall) async -> Void)?
    /// Lets a test suspend a poll while another ring starts.
    var onUpdateRingState: (@Sendable () async throws -> Void)?
    var onGet: (@Sendable () async throws -> Void)?
    /// Lets a test fail or suspend `accept`.
    var onAccept: (@Sendable () async throws -> Void)?
    var onGetRingState: (@Sendable () async throws -> Void)?
    private(set) var ringStateRequests: [String?] = []
    /// When true, `reject` suspends until ``resumeReject()`` is called.
    var waitForRejectToResume = false
    private var rejectContinuation: CheckedContinuation<Void, Never>?
    /// When true, `create` suspends until ``resumeCreate()`` is called.
    var waitForCreateToResume = false
    var onCreateStarted: (@Sendable () -> Void)?
    /// Successful `reject` invocations (failed pre-create rejects are excluded).
    private(set) var successfulRejectCount = 0

    private var joinContinuation: CheckedContinuation<Void, Never>?
    private var joinWasCancelled = false
    private var createContinuation: CheckedContinuation<Void, Never>?
    private var isCreateInFlight = false
    /// Buffers a `resumeCreate()` that arrives before `create` has stored its
    /// continuation, so an early/synchronous resume is consumed instead of lost.
    private var pendingCreateResume = false
    private let createGate = UnfairQueue()

    override var state: CallState {
        get { self[dynamicMember: \.state] }
        set { stub(for: \.state, with: newValue) }
    }

    override var eventPublisher: AnyPublisher<VideoEvent, Never> {
        if containsStub(for: \.eventPublisher) {
            return self[dynamicMember: \.eventPublisher]
        } else {
            return super.eventPublisher
        }
    }

    @MainActor
    init(
        _ source: Call = .dummy()
    ) {
        stubbedProperty = [
            MockCall.propertyKey(for: \.state): CallState(.dummy())
        ]

        super.init(
            callType: source.callType,
            callId: source.callId,
            coordinatorClient: source.coordinatorClient,
            callController: source.callController
        )
    }

    func stub<T>(for keyPath: KeyPath<MockCall, T>, with value: T) {
        stubbedProperty[propertyKey(for: keyPath)] = value
    }

    func stub<T>(for function: FunctionKey, with value: T) {
        stubbedFunction[function] = value
    }

    override func create(
        members: [MemberRequest]? = nil,
        memberIds: [String]? = nil,
        custom: [String: RawJSON]? = nil,
        startsAt: Date? = nil,
        team: String? = nil,
        ring: Bool = false,
        notify: Bool = false,
        maxDuration: Int? = nil,
        maxParticipants: Int? = nil,
        backstage: BackstageSettingsRequest? = nil,
        video: Bool? = nil,
        transcription: TranscriptionSettingsRequest? = nil,
        encryption: EncryptionSettingsRequest? = nil
    ) async throws -> CallResponse {
        createGate.sync { isCreateInFlight = true }
        onCreateStarted?()

        if waitForCreateToResume {
            await withCheckedContinuation { continuation in
                let resumeImmediately: Bool = createGate.sync {
                    // A resume already arrived before we suspended: consume it
                    // and continue without storing the continuation.
                    guard !pendingCreateResume else {
                        pendingCreateResume = false
                        return true
                    }
                    createContinuation = continuation
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
        }

        defer { createGate.sync { isCreateInFlight = false } }

        if let response = stubbedFunction[.create] as? CallResponse {
            return response
        } else if let error = stubbedFunction[.create] as? Error {
            throw error
        } else {
            return try await super.create(
                members: members,
                memberIds: memberIds,
                custom: custom,
                startsAt: startsAt,
                team: team,
                ring: ring,
                notify: notify,
                maxDuration: maxDuration,
                maxParticipants: maxParticipants,
                backstage: backstage,
                video: video,
                transcription: transcription,
                encryption: encryption
            )
        }
    }

    func resumeCreate() {
        let continuation: CheckedContinuation<Void, Never>? = createGate.sync {
            guard let value = createContinuation else {
                // create() has not suspended yet: buffer the resume so it is
                // consumed once the continuation is set up.
                pendingCreateResume = true
                return nil
            }
            createContinuation = nil
            return value
        }
        continuation?.resume()
    }

    override func get(
        membersLimit: Int? = nil,
        ring: Bool = false,
        notify: Bool = false
    ) async throws -> GetCallResponse {
        stubbedFunctionInput[.get]?.append(.get)
        try await onGet?()
        return stubbedFunction[.get] as! GetCallResponse
    }

    override func updateRingState(callSessionId: String) async throws {
        stubbedFunctionInput[.updateRingState]?.append(
            .updateRingState(callSessionId: callSessionId)
        )
        try await onUpdateRingState?()
        if let error = stubbedFunction[.updateRingState] as? Error {
            throw error
        }
    }

    override func getRingState(callSessionId: String? = nil) async throws -> GetCallRingStateResponse {
        ringStateRequests.append(callSessionId)
        try await onGetRingState?()
        if let response = stubbedFunction[.getRingState] as? GetCallRingStateResponse {
            return response
        }
        throw stubbedFunction[.getRingState] as? Error ?? ClientError("No ring state stub.")
    }

    override func accept() async throws -> AcceptCallResponse {
        stubbedFunctionInput[.accept]?.append(.accept)
        try await onAccept?()
        return stubbedFunction[.accept] as! AcceptCallResponse
    }

    @discardableResult
    override func reject(reason: String? = nil) async throws -> RejectCallResponse {
        // Model the coordinator API: reject before create finishes fails, so a
        // hang-up that races create cannot cancel the eventual ring.
        let createStillInFlight = createGate.sync { isCreateInFlight }
        if createStillInFlight {
            throw ClientError("Call has not been created yet.")
        }
        stubbedFunctionInput[.reject]?.append(.reject(reason: reason))
        if waitForRejectToResume {
            await withCheckedContinuation { rejectContinuation = $0 }
        }
        let response: RejectCallResponse
        if let stubbedResponse = stubbedFunction[.reject] as? RejectCallResponse {
            response = stubbedResponse
        } else {
            response = try await super.reject(reason: reason)
        }
        successfulRejectCount += 1
        return response
    }

    override func join(
        create: Bool = false,
        options: CreateCallOptions? = nil,
        ring: Bool = false,
        notify: Bool = false,
        callSettings: CallSettings? = nil,
        policy: WebRTCJoinPolicy = .default,
        enableHLSPlayback: Bool = false,
        joinInterceptor: CallJoinIntercepting? = nil
    ) async throws -> JoinCallResponse {
        defer { onJoinFinished?() }
        recordedEnableHLSPlayback.append(enableHLSPlayback)
        stubbedFunctionInput[.join]?.append(
            .join(
                create: create,
                options: options,
                ring: ring,
                notify: notify,
                callSettings: callSettings,
                policy: policy
            )
        )
        recordedJoinInterceptors.append(joinInterceptor)
        onJoinStarted?()

        if waitForJoinToResume {
            await withCheckedContinuation { continuation in
                joinContinuation = continuation
            }
        }

        if joinWasCancelled {
            throw CancellationError()
        }

        if let onJoinResumed {
            await onJoinResumed(self)
        }

        if let stubbedJoinError {
            throw stubbedJoinError
        }

        if let stub = stubbedFunction[.join] as? JoinCallResponse {
            return stub
        } else {
            return try await super.join(
                create: create,
                options: options,
                ring: ring,
                notify: notify,
                callSettings: callSettings,
                policy: policy,
                enableHLSPlayback: enableHLSPlayback,
                joinInterceptor: joinInterceptor
            )
        }
    }

    func resumeJoin() {
        joinContinuation?.resume()
        joinContinuation = nil
    }

    func resumeReject() {
        rejectContinuation?.resume()
        rejectContinuation = nil
    }

    override func leave(reason: String? = nil) {
        leave(initiator: .unknown, reason: reason)
    }

    @Atomic var leaveInitiators: [Call.LeaveInitiator] = []

    override func leave(
        initiator: Call.LeaveInitiator,
        reason: String? = nil
    ) {
        leaveInitiators.append(initiator)
        stubbedFunctionInput[.leave]?.append(.leave(reason: reason))
        joinWasCancelled = true
        super.leave(initiator: initiator, reason: reason)
    }

    override func updateTrackSize(
        _ trackSize: CGSize,
        for participant: CallParticipant
    ) async {
        stubbedFunctionInput[.updateTrackSize]?.append(
            .updateTrackSize(trackSize: trackSize, participant: participant)
        )
    }

    override func ring(request: RingCallRequest) async throws -> RingCallResponse {
        stubbedFunctionInput[.ring]?.append(.ring(request: request))
        if let response = stubbedFunction[.ring] as? RingCallResponse {
            return response
        } else if let error = stubbedFunction[.ring] as? Error {
            throw error
        } else {
            // Default to a benign response if not stubbed to simplify tests
            return RingCallResponse(duration: "0", membersIds: request.membersIds ?? [])
        }
    }

    override func setVideoFilter(_ videoFilter: VideoFilter?) {
        stubbedFunctionInput[.setVideoFilter]?.append(
            .setVideoFilter(
                videoFilter: videoFilter
            )
        )
    }
}

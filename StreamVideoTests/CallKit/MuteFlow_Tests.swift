//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore
@testable import StreamVideo
@preconcurrency import XCTest

@MainActor
final class MuteFlow_Tests: XCTestCase, @unchecked Sendable {

    private lazy var user: User! = .init(id: "test")
    private lazy var callId: String! = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10))
    private lazy var callUUID: UUID! = .init()
    private lazy var registry: CallKitCallRegistry! = .init()
    private lazy var disposableBag: DisposableBag! = .init()
    private lazy var adapter: MockCallBackendSystemAdapter! = .init()
    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var mockApplicationStateAdapter: MockAppStateAdapter! = .init()
    private var callController: MockCallController!
    private var callState: CallState!

    private lazy var mockedStreamVideo: MockStreamVideo! = MockStreamVideo(
        stubbedProperty: [
            MockStreamVideo.propertyKey(for: \.state): MockStreamVideo.State(user: user)
        ],
        user: user
    )
    private lazy var service: RecordingMuteService! = {
        let service = RecordingMuteService()
        let adapter: MockCallBackendSystemAdapter = adapter
        service.onRequestTransaction = { try await adapter.request($0) }
        service.streamVideo = mockedStreamVideo
        return service
    }()

    private lazy var subject: MuteFlow! = {
        let subject = MuteFlow(
            registry: registry,
            requester: .init(service: service),
            disposableBag: disposableBag
        )
        subject.observeMuteRequests()
        return subject
    }()

    private var previousStreamVideo: StreamVideo?
    private var previousCallCache: CallCache?

    override func setUp() async throws {
        try await super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = CallCache()
        _ = mockPermissions
        mockApplicationStateAdapter.makeShared()
        mockApplicationStateAdapter.stubbedState = .background
        _ = mockedStreamVideo
    }

    override func tearDown() async throws {
        disposableBag?.removeAll()
        subject = nil
        service = nil
        adapter = nil
        registry = nil
        disposableBag = nil
        callController = nil
        callState = nil
        mockApplicationStateAdapter.dismante()
        mockApplicationStateAdapter = nil
        mockPermissions.dismantle()
        mockPermissions = nil
        mockedStreamVideo = nil
        user = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        try await super.tearDown()
    }

    // MARK: - perform

    func test_perform_callIsNotRegistered_failsTheAction() async throws {
        let action = RecordingMuteAction(call: UUID(), muted: true)

        subject.perform(action)

        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
    }

    func test_perform_noMicrophonePermissionAndMuting_fulfilsTheActionWithoutTouchingTheMicrophone() async throws {
        let call = register(makeCall())
        await denyMicrophonePermission()
        let action = RecordingMuteAction(call: callUUID, muted: true)

        subject.perform(action)

        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(action.failCount, 0)
        await pause(for: 1)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
        _ = call
    }

    func test_perform_noMicrophonePermissionAndUnmuting_failsTheAction() async throws {
        register(makeCall())
        await denyMicrophonePermission()
        let action = RecordingMuteAction(call: callUUID, muted: false)

        subject.perform(action)

        XCTAssertEqual(action.failCount, 1)
        XCTAssertEqual(action.fulfillCount, 0)
        await pause(for: 1)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
    }

    func test_perform_appIsInBackground_fulfilsTheActionAndDisablesTheMicrophoneOnce() async throws {
        register(makeCall())
        let action = RecordingMuteAction(call: callUUID, muted: true)

        subject.perform(action)

        XCTAssertEqual(action.fulfillCount, 1)
        XCTAssertEqual(action.failCount, 0)
        await waitForAudioStateChanges(1)
        XCTAssertEqual(callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [], [false])
    }

    func test_perform_unmutingAMutedCall_enablesTheMicrophone() async throws {
        let call = register(makeCall(audioOn: false))
        call.microphone.status = .disabled

        subject.perform(RecordingMuteAction(call: callUUID, muted: false))

        await waitForAudioStateChanges(1)
        XCTAssertEqual(callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [], [true])
    }

    func test_perform_appIsInForeground_fulfilsTheActionButIgnoresTheRequest() async throws {
        register(makeCall())
        mockApplicationStateAdapter.stubbedState = .foreground
        let action = RecordingMuteAction(call: callUUID, muted: true)

        subject.perform(action)

        XCTAssertEqual(action.fulfillCount, 1)
        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
    }

    func test_perform_callIsNotTheActiveCall_ignoresTheRequest() async throws {
        register(makeCall(), active: false)

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
    }

    func test_perform_rapidOppositeRequests_onlyTheLastOneIsApplied() async throws {
        register(makeCall())

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        subject.perform(RecordingMuteAction(call: callUUID, muted: false))
        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await waitForAudioStateChanges(1)
        await pause(for: 1)
        XCTAssertEqual(callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [], [false])
    }

    func test_perform_sameRequestRepeated_isAppliedOnce() async throws {
        register(makeCall())

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        await waitForAudioStateChanges(1)
        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 1)
    }

    func test_perform_serviceIsReleasedBeforeTheDebounceElapses_ignoresTheRequest() async throws {
        register(makeCall())
        _ = subject

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        service = nil

        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
    }

    // MARK: - didActivate

    func test_didActivate_activeCall_requestsTheSystemMuteStateAndFollowsCallSettingChanges() async throws {
        register(makeCall())
        await pause(for: 0.3)
        let firstRequest = expectation(description: "Unmuted request.")
        let secondRequest = expectation(description: "Muted request.")
        firstRequest.assertForOverFulfill = false
        secondRequest.assertForOverFulfill = false
        adapter.onRequestSetMuted = { isMuted in
            (isMuted ? secondRequest : firstRequest).fulfill()
        }

        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [firstRequest])
        callState.callSettings = .init(audioOn: false)
        await safeFulfillment(of: [secondRequest])
        callState.callSettings = .init(audioOn: false, videoOn: true)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(
            invocations.map(\.description),
            ["requestSetMuted(false)", "requestSetMuted(true)"]
        )
    }

    func test_didActivate_twice_replacesTheEarlierObservation() async throws {
        register(makeCall())
        await pause(for: 0.3)
        adapter.requestSetMutedError = ClientError("request failed")

        await activateAndWaitForTheRequest()
        await activateAndWaitForTheRequest()
        let muted = expectation(description: "Muted request.")
        let unmuted = expectation(description: "Follow-up unmuted request.")
        muted.assertForOverFulfill = false
        unmuted.assertForOverFulfill = false
        adapter.onRequestSetMuted = { ($0 ? muted : unmuted).fulfill() }

        callState.callSettings = .init(audioOn: false)
        await safeFulfillment(of: [muted])
        callState.callSettings = .init(audioOn: true)

        /// The queue is serial, so a duplicate from an earlier observation
        /// is recorded before the follow-up request.
        await safeFulfillment(of: [unmuted])
        let invocations = await drainInvocations()
        XCTAssertEqual(
            invocations.map(\.description),
            [
                "requestSetMuted(false)",
                "requestSetMuted(false)",
                "requestSetMuted(true)",
                "requestSetMuted(false)"
            ]
        )
    }

    func test_didActivate_noActiveCall_removesTheEarlierObservation() async throws {
        register(makeCall())
        await pause(for: 0.3)
        adapter.requestSetMutedError = ClientError("request failed")
        await activateAndWaitForTheRequest()
        registry.activeCallUUID = nil

        subject.didActivate(lifetime: service)
        callState.callSettings = .init(audioOn: false)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
    }

    func test_didActivate_callIsNotTheActiveCall_doesNotRequestAnything() async throws {
        register(makeCall(), active: false)

        subject.didActivate(lifetime: service)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
    }

    func test_didActivate_requestFails_keepsTheMuteStateSoALaterSystemRequestStillApplies() async throws {
        let call = register(makeCall(audioOn: false))
        adapter.requestSetMutedError = ClientError("request failed")
        let requested = expectation(description: "Muted request.")
        requested.assertForOverFulfill = false
        adapter.onRequestSetMuted = { _ in requested.fulfill() }
        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [requested])
        call.microphone.status = .enabled

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await waitForAudioStateChanges(1)
        XCTAssertEqual(callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [], [false])
    }

    func test_didActivate_requestSucceeds_laterSystemRequestForTheSameStateIsSkipped() async throws {
        let call = register(makeCall(audioOn: false))
        let requested = expectation(description: "Muted request.")
        requested.assertForOverFulfill = false
        adapter.onRequestSetMuted = { _ in requested.fulfill() }
        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [requested])
        await pause(for: 0.3)
        call.microphone.status = .enabled

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
    }

    func test_didActivate_systemRequestAlreadyAppliedTheState_settingsRequestIsSkipped() async throws {
        register(makeCall())
        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        await waitForAudioStateChanges(1)
        callState.callSettings = .init(audioOn: false)

        subject.didActivate(lifetime: service)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertTrue(invocations.isEmpty)
    }

    func test_didActivate_callIsNoLongerActive_settingsChangeIsIgnored() async throws {
        register(makeCall())
        await pause(for: 0.3)
        await activateAndWaitForTheRequest()
        registry.activeCallUUID = UUID()

        callState.callSettings = .init(audioOn: false)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.map(\.description), ["requestSetMuted(false)"])
    }

    func test_didActivate_observationWasRemovedAndTheCallBecomesActiveAgain_settingsChangeIsIgnored() async throws {
        register(makeCall())
        await pause(for: 0.3)
        await activateAndWaitForTheRequest()
        registry.activeCallUUID = nil
        subject.didActivate(lifetime: service)
        registry.activeCallUUID = callUUID

        callState.callSettings = .init(audioOn: false)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.map(\.description), ["requestSetMuted(false)"])
    }

    func test_didActivate_settingChangeKeepsTheMuteState_isNotRequestedAgain() async throws {
        register(makeCall())
        await pause(for: 0.3)
        adapter.requestSetMutedError = ClientError("request failed")
        await activateAndWaitForTheRequest()

        callState.callSettings = .init(audioOn: true, videoOn: true)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.count, 1)
    }

    func test_didActivate_lastExternalReferenceIsDroppedRightAfter_stillStoresTheObservation() async throws {
        register(makeCall())
        await pause(for: 0.3)
        let bag: DisposableBag = disposableBag
        let serviceIfAlive = { [weak service = service] in service }

        subject.didActivate(lifetime: service)
        service = nil

        XCTAssertNotNil(serviceIfAlive())
        await fulfillment { !bag.isEmpty }
    }

    func test_didActivate_serviceIsReleased_settingsChangeIsIgnored() async throws {
        register(makeCall())
        await pause(for: 0.3)
        await activateAndWaitForTheRequest()
        service = nil

        callState.callSettings = .init(audioOn: false)

        await pause(for: 0.5)
        let invocations = await drainInvocations()
        XCTAssertEqual(invocations.map(\.description), ["requestSetMuted(false)"])
    }

    func test_perform_repeatedRequestAfterTheStateChangedElsewhere_isDropped() async throws {
        let call = register(makeCall())
        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        await waitForAudioStateChanges(1)
        let unmuted = expectation(description: "Unmuted request.")
        unmuted.assertForOverFulfill = false
        adapter.onRequestSetMuted = { _ in unmuted.fulfill() }
        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [unmuted])
        await pause(for: 0.3)
        call.microphone.status = .enabled

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))

        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 1)
    }

    // MARK: - Command queue

    func test_commands_aSettingsCommandIsRunning_aSystemCommandWaitsForIt() async throws {
        register(makeCall())
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        let settingsCommandStarted = expectation(description: "Settings command started.")
        adapter.onRequestSetMuted = { _ in
            settingsCommandStarted.fulfill()
            for await _ in gate {}
        }
        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [settingsCommandStarted])

        subject.perform(RecordingMuteAction(call: callUUID, muted: true))
        await pause(for: 1.2)
        XCTAssertEqual(callController.timesCalled(.changeAudioState), 0)
        gateContinuation.finish()

        await waitForAudioStateChanges(1)
        XCTAssertEqual(callController.recordedInputPayload(Bool.self, for: .changeAudioState) ?? [], [false])
    }

    // MARK: - Private helpers

    @discardableResult
    private func register(_ call: MockCall, active: Bool = true) -> MockCall {
        _ = registry.register(cid: call.cId, callUUID: callUUID, call: call)
        if active {
            registry.activeCallUUID = callUUID
        }
        return call
    }

    /// The call controller mirrors its initial settings to the call state
    /// once its observation starts, so both start with the same settings.
    private func makeCall(audioOn: Bool = true) -> MockCall {
        let settings = CallSettings(audioOn: audioOn)
        callController = MockCallController(initialCallSettings: settings)
        callState = CallState(.dummy())
        callState.callSettings = settings
        let call = MockCall(.dummy(callId: callId, callController: callController))
        call.stub(for: \.state, with: callState)
        return call
    }

    /// Activates the flow and waits until the system gets the request for
    /// the current mute state.
    private func activateAndWaitForTheRequest() async {
        let requested = expectation(description: "Mute request.")
        requested.assertForOverFulfill = false
        adapter.onRequestSetMuted = { _ in requested.fulfill() }
        subject.didActivate(lifetime: service)
        await safeFulfillment(of: [requested])
        adapter.onRequestSetMuted = nil
    }

    private func denyMicrophonePermission() async {
        mockPermissions.stubMicrophonePermission(.denied)
        let permissions = InjectedValues[\.permissions]
        await fulfillment { !permissions.hasMicrophonePermission }
    }

    private func waitForAudioStateChanges(_ count: Int) async {
        let callController: MockCallController = callController
        await fulfillment { callController.timesCalled(.changeAudioState) == count }
    }

    /// Ends the recording and reads the requests recorded so far.
    private func drainInvocations() async -> [MockCallBackendSystemAdapter.Invocation] {
        adapter.finish()
        var invocations: [MockCallBackendSystemAdapter.Invocation] = []
        for await invocation in adapter.invocations {
            invocations.append(invocation)
        }
        return invocations
    }

    private func pause(for interval: TimeInterval) async {
        let elapsed = expectation(description: "Waited \(interval)s.")
        elapsed.isInverted = true
        await safeFulfillment(of: [elapsed], timeout: interval)
    }
}

private extension MockCallBackendSystemAdapter.Invocation {
    var description: String {
        switch self {
        case let .requestSetMuted(isMuted, _):
            return "requestSetMuted(\(isMuted))"
        default:
            return "other"
        }
    }
}

/// Counts `fulfill` and `fail` because `CXAction.isComplete` doesn't update
/// for actions that aren't part of a system-delivered transaction.
private final class RecordingMuteAction: CXSetMutedCallAction, @unchecked Sendable {
    private(set) var fulfillCount = 0
    private(set) var failCount = 0

    override func fulfill() {
        fulfillCount += 1
        super.fulfill()
    }

    override func fail() {
        failCount += 1
        super.fail()
    }
}

/// Forwards the transactions that reach the hook.
private final class RecordingMuteService: CallKitService, @unchecked Sendable {
    var onRequestTransaction: (@Sendable (CXAction) async throws -> Void)?

    override func requestTransaction(_ action: CXAction) async throws {
        try await onRequestTransaction?(action)
    }
}

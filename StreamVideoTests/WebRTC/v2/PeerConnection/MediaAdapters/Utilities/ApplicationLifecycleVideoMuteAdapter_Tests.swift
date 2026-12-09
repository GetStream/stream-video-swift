//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@testable import StreamVideo
import XCTest

final class ApplicationLifecycleVideoMuteAdapterTests: XCTestCase, @unchecked Sendable {

    private lazy var applicationStateAdapter: MockAppStateAdapter! = .init()
    private lazy var sessionId: String! = .unique
    private lazy var mockSFUStack: MockSFUStack! = .init()
    private lazy var mockCapturer: MockStreamVideoCapturer! = .init()
    private var subject: ApplicationLifecycleVideoMuteAdapter!
    private var previousSimulatorStreamFile: URL?

    override func setUp() {
        super.setUp()
        previousSimulatorStreamFile = InjectedValues[\.simulatorStreamFile]
        applicationStateAdapter.makeShared()
        // We set this one to allow us to control the value of ``CallSettings.videoOn``.
        InjectedValues[\.simulatorStreamFile] = URL(string: "getstream.io")!
        subject = .init(
            sessionID: sessionId,
            sfuAdapter: mockSFUStack.adapter
        )
    }

    override func tearDown() {
        subject = nil
        applicationStateAdapter.dismante()
        applicationStateAdapter = nil
        sessionId = nil
        mockSFUStack = nil
        mockCapturer = nil
        InjectedValues[\.simulatorStreamFile] = previousSimulatorStreamFile
        previousSimulatorStreamFile = nil
        super.tearDown()
    }

    // MARK: - didUpdateCallSettings(_:)

    func test_didUpdateCallSettings_callSettingsVideoOnFalseObserversAlreadyRegistered_removesObservers() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)
        await subject.didStartCapturing(with: mockCapturer)
        // Reset after receiving the foreground initial state
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        subject.didUpdateCallSettings(.init(videoOn: false))
        mockMoveToBackground()

        await wait(for: 0.5)
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
    }

    func test_didUpdateCallSettings_callSettingsVideoOnTrueObserversAlreadyRegistered_observersRemained() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)
        await subject.didStartCapturing(with: mockCapturer)
        // Reset after receiving the foreground initial state
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        subject.didUpdateCallSettings(.init(videoOn: true))
        mockMoveToBackground()

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
    }

    // MARK: - didStartCapturing(with:)

    func test_didStartCapturing_supportsBackgroundingIsTrue_noObserversRegistered() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)

        await subject.didStartCapturing(with: mockCapturer)

        await wait(for: 0.5)
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
    }

    func test_didStartCapturing_supportsBackgroundingIsTrueAndStartsInBackground_sfuWasCalledWithMuteTrue() async throws {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)
        mockMoveToBackground()

        await subject.didStartCapturing(with: mockCapturer)

        XCTAssertTrue(subject.isMuted)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates.first?.muted, true)
        XCTAssertEqual(request.sessionID, sessionId)
    }

    func test_didStartCapturing_supportsBackgroundingIsTrueAndStartsInBackgroundThenForeground_sfuWasCalledWithMuteFalse(
    ) async throws {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)
        mockMoveToBackground()
        await subject.didStartCapturing(with: mockCapturer)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        mockMoveToForeground()

        XCTAssertFalse(subject.isMuted)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.muteStates.first?.muted, false)
        XCTAssertEqual(request.sessionID, sessionId)
    }

    func test_didStartCapturing_supportsBackgroundingIsTrueAndStartsInBackgroundThenForegroundAndBackground_sfuWasNotCalledAgain(
    ) async {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)
        mockMoveToBackground()
        await subject.didStartCapturing(with: mockCapturer)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil
        mockMoveToForeground()
        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted == false
        }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        mockMoveToBackground()

        await wait(for: 0.5)
        XCTAssertNil(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertFalse(subject.isMuted)
    }

    func test_didStartCapturing_supportsBackgroundingIsTrueAndStartsInBackgroundThenUnknownAndForeground_sfuWasCalledWithMuteFalse(
    ) async throws {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)
        mockMoveToBackground()
        await subject.didStartCapturing(with: mockCapturer)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        applicationStateAdapter.stubbedState = .unknown
        mockMoveToForeground()

        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted == false
        }
        XCTAssertFalse(subject.isMuted)
    }

    func test_didUpdateCallSettings_supportsBackgroundingIsTrueAndStartedInBackgroundVideoOff_isMutedIsFalse() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: true)
        mockMoveToBackground()
        await subject.didStartCapturing(with: mockCapturer)
        XCTAssertTrue(subject.isMuted)

        subject.didUpdateCallSettings(.init(videoOn: false))

        XCTAssertFalse(subject.isMuted)
    }

    func test_didStartCapturing_supportsBackgroundingIsFalseAndMuteIsSlow_unmuteIsSentAfterMute() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)
        await subject.didStartCapturing(with: mockCapturer)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesCompletedRequests.count == 1 }
        mockSFUStack.service.updateMuteStatesDelays = [0.5]

        mockMoveToBackground()
        mockMoveToForeground()

        await fulfillment { self.mockSFUStack.service.updateMuteStatesCompletedRequests.count == 3 }
        XCTAssertEqual(
            mockSFUStack.service.updateMuteStatesCompletedRequests
                .compactMap { $0.muteStates.first?.muted },
            [false, true, false]
        )
    }

    func test_deinit_unmuteIsQueuedBehindSlowMute_unmuteIsNotSent() async {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)
        await subject.didStartCapturing(with: mockCapturer)
        await fulfillment { self.mockSFUStack.service.updateMuteStatesCompletedRequests.count == 1 }
        mockSFUStack.service.updateMuteStatesDelays = [0.5]
        mockMoveToBackground()
        await fulfillment {
            self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest?
                .muteStates.first?.muted == true
        }
        mockMoveToForeground()

        subject = nil

        await wait(for: 1)
        // Only the unmute sent at capture start. The queued one is dropped.
        let unmuteCount = mockSFUStack.service.updateMuteStatesCompletedRequests
            .filter { $0.muteStates.first?.muted == false }
            .count
        XCTAssertEqual(unmuteCount, 1)
    }

    func test_didStartCapturing_supportsBackgroundingIsFalseAndMovesToBackground_sfuWasCalledWithMuteTrue() async throws {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)

        await subject.didStartCapturing(with: mockCapturer)
        // Reset after receiving the foreground initial state
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil
        // Move to background
        mockMoveToBackground()

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates.first?.muted, true)
        XCTAssertEqual(request.sessionID, sessionId)
    }

    func test_didStartCapturing_supportsBackgroundingIsFalseAndMovesToForeground_sfuWasCalledWithMuteFalse() async throws {
        mockCapturer.stub(for: .supportsBackgrounding, with: false)
        mockSFUStack.service.resetRecords(for: .updateTrackMuteState)
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        await subject.didStartCapturing(with: mockCapturer)
        // Reset after receiving the foreground initial state
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        // Move to background first so the subsequent foreground event causes an
        // explicit unmute update.
        mockMoveToBackground()
        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        mockSFUStack.service.updateMuteStatesWasCalledWithRequest = nil

        // Move to foreground
        mockMoveToForeground()

        await fulfillment { self.mockSFUStack.service.updateMuteStatesWasCalledWithRequest != nil }
        let request = try XCTUnwrap(mockSFUStack.service.updateMuteStatesWasCalledWithRequest)
        XCTAssertEqual(request.muteStates.count, 1)
        XCTAssertEqual(request.muteStates.first?.muted, false)
        XCTAssertEqual(request.sessionID, sessionId)
    }

    // MARK: - Private Helpers

    private func mockMoveToForeground() {
        applicationStateAdapter.stubbedState = .foreground
    }

    private func mockMoveToBackground() {
        applicationStateAdapter.stubbedState = .background
    }
}

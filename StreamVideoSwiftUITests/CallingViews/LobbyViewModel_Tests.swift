//
// Copyright © 2027 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import XCTest

@MainActor
final class LobbyViewModelTests: XCTestCase, @unchecked Sendable {
    private lazy var subject: LobbyViewModel! = .init(callType: .default, callId: .unique)

    override func tearDown() async throws {
        subject = nil
        try await super.tearDown()
    }

    // MARK: - Camera Tests

    func test_stopCamera_afterHandOverWithVideoOff_stopsTheSessionOfTheCall() async {
        let session = sessionOfTheCall()
        let didStop = expectation(description: "Session stopped.")
        session.onStopRunning = { didStop.fulfill() }

        subject.handOverCamera(videoOn: false)
        subject.stopCamera()

        await safeFulfillment(of: [didStop])
    }

    func test_stopCamera_afterHandOverWithVideoOn_keepsTheSessionRunning() async {
        let session = sessionOfTheCall()
        let didStop = expectation(description: "Session stopped.")
        didStop.isInverted = true
        session.onStopRunning = { didStop.fulfill() }

        subject.handOverCamera(videoOn: true)
        subject.stopCamera()

        await safeFulfillment(of: [didStop], timeout: 1)
    }

    // MARK: - Join Events Tests

    func test_subscribeForCallJoinUpdates_addsNewParticipant() async throws {
        let mockStreamVideo: MockStreamVideo! = .init()
        let mockCall = MockCall()
        mockCall.stub(
            for: .get,
            with: GetCallResponse(
                call: .dummy(),
                duration: "0",
                members: [],
                ownCapabilities: []
            )
        )
        mockStreamVideo.stub(for: .call, with: mockCall)
        _ = subject
        // we wait for loadCurrentMembers to complete
        try await Task.sleep(nanoseconds: 500_000_000)

        await mockCall.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantJoinedEvent(
                    .init(
                        callCid: mockCall.cId,
                        createdAt: .init(),
                        participant: .dummy(user: .dummy(id: "test")),
                        sessionId: mockCall.state.sessionId
                    )
                )
            )
        )

        await fulfilmentInMainActor { self.subject.participants.count == 1 }
    }

    // MARK: - Leave Events Tests

    func test_subscribeForCallLeaveUpdates_removesParticipant() async throws {
        let mockStreamVideo: MockStreamVideo! = .init()
        let mockCall = MockCall()
        mockCall.stub(
            for: .get,
            with: GetCallResponse(
                call: .dummy(session: .dummy(participants: [.dummy(user: .dummy(id: "test"))])),
                duration: "0",
                members: [],
                ownCapabilities: []
            )
        )
        mockStreamVideo.stub(for: .call, with: mockCall)
        _ = subject
        await fulfilmentInMainActor { self.subject.participants.count == 1 }

        await mockCall.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantLeftEvent(
                    .init(
                        callCid: mockCall.cId,
                        createdAt: .init(),
                        durationSeconds: 0,
                        participant: .dummy(user: .dummy(id: "test")),
                        sessionId: mockCall.state.sessionId
                    )
                )
            )
        )

        await fulfilmentInMainActor { self.subject.participants.isEmpty }
    }

    func test_subscribeForCallLeaveUpdates_doesNotRemoveWrongParticipant() async throws {
        let mockStreamVideo: MockStreamVideo! = .init()
        let mockCall = MockCall()
        mockCall.stub(
            for: .get,
            with: GetCallResponse(
                call: .dummy(
                    session: .dummy(
                        participants: [
                            .dummy(user: .dummy(id: "test1")),
                            .dummy(user: .dummy(id: "test2"))
                        ]
                    )
                ),
                duration: "0",
                members: [],
                ownCapabilities: []
            )
        )
        mockStreamVideo.stub(for: .call, with: mockCall)
        _ = subject
        await fulfilmentInMainActor { self.subject.participants.count == 2 }

        await mockCall.onEvent(
            .coordinatorEvent(
                .typeCallSessionParticipantLeftEvent(
                    .init(
                        callCid: mockCall.cId,
                        createdAt: .init(),
                        durationSeconds: 0,
                        participant: .dummy(user: .dummy(id: "test1")),
                        sessionId: mockCall.state.sessionId
                    )
                )
            )
        )

        await fulfilmentInMainActor { self.subject.participants.count == 1 }
        XCTAssertEqual(subject.participants.map(\.id), ["test2"])
    }

    // MARK: - Private Helpers

    /// Gives the call a running session before the lobby reads it.
    private func sessionOfTheCall() -> RunningCaptureSession {
        let mockStreamVideo: MockStreamVideo! = .init()
        let mockCall = MockCall()
        mockCall.stub(
            for: .get,
            with: GetCallResponse(
                call: .dummy(),
                duration: "0",
                members: [],
                ownCapabilities: []
            )
        )
        mockStreamVideo.stub(for: .call, with: mockCall)
        let session = RunningCaptureSession()
        mockCall.state.videoCaptureSession = session
        _ = subject
        return session
    }
}

/// The simulator has no camera, so an `AVCaptureSession` cannot run there.
private final class RunningCaptureSession: AVCaptureSession, @unchecked Sendable {
    nonisolated(unsafe) var onStopRunning: (() -> Void)?
    override nonisolated var isRunning: Bool { true }
    override nonisolated func stopRunning() { onStopRunning?() }
}

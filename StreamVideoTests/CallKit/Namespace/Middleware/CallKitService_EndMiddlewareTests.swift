//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
@testable import StreamVideo
import XCTest

final class CallKitService_EndMiddlewareTests: XCTestCase, @unchecked Sendable {

    private lazy var mockStreamVideo: MockStreamVideo! = .init()
    private lazy var callController: MockCXCallController! = .init()
    private lazy var callProvider: MockCXProvider! = .init()
    private lazy var service: CallKitService! = .init()
    private lazy var call: Call! = .dummy()
    private lazy var callUUID: UUID! = .init()
    private lazy var subject: CallKitService.Namespace.EndMiddleware! = .init(
        service: service
    )

    override func setUp() {
        super.setUp()
        _ = mockStreamVideo
        service.callController = callController
        service.callProvider = callProvider
        service.streamVideo = mockStreamVideo
    }

    override func tearDown() {
        subject = nil
        service = nil
        callController = nil
        callProvider = nil
        call = nil
        callUUID = nil
        mockStreamVideo = nil
        super.tearDown()
    }

    // MARK: - callEnded

    func test_apply_callEnded_autoLeaveReason_leaveInitiatorIsApp() {
        let entry = registerCall()

        apply(
            .callEnded(
                cId: call.cId,
                ringingTimedOut: false,
                leaveReason: StreamRejectionReasonProvider
                    .HandledCallReason
                    .autoLeave
                    .rawValue
            )
        )

        XCTAssertEqual(entry.leaveInitiator, .app)
    }

    // MARK: - performEndCall

    func test_apply_performEndCall_unknownCall_actionFails() {
        let action = RecordingEndCallAction(call: callUUID)

        apply(.performEndCall(action))

        XCTAssertTrue(action.failWasCalled)
        XCTAssertFalse(action.fulfillWasCalled)
    }

    // MARK: - callAccepted

    func test_apply_callAccepted_activeCall_isIgnored() {
        registerCall()
        service.active = callUUID

        apply(
            .callAccepted(
                .dummy(callCid: call.cId, user: .dummy(id: mockStreamVideo.user.id))
            )
        )

        XCTAssertTrue(callProvider.invocations.isEmpty)
        XCTAssertNotNil(service.callEntry(for: callUUID))
    }

    // MARK: - callRejected

    func test_apply_callRejected_byCreator_callIsReportedDeclinedElsewhere() {
        let entry = registerCall()
        entry.createdBy = .init(id: "creator")

        apply(.callRejected(.dummy(callCid: call.cId, user: .dummy(id: "creator"))))

        guard case let .reportCall(uuid, _, reason) = callProvider.invocations.last else {
            return XCTFail("Expected reportCall.")
        }
        XCTAssertEqual(uuid, callUUID)
        XCTAssertEqual(reason, .declinedElsewhere)
        XCTAssertNil(service.callEntry(for: callUUID))
    }

    // MARK: - Private Helpers

    @discardableResult
    private func registerCall() -> CallKitService.CallEntry {
        let entry = CallKitService.CallEntry(call: call, callUUID: callUUID)
        service.set(entry, for: callUUID)
        return entry
    }

    private func apply(_ action: CallKitService.Namespace.Action) {
        subject.apply(
            state: .init(),
            action: action,
            file: #file,
            function: #function,
            line: #line
        )
    }
}

/// Records `fulfill`/`fail` because `CXAction.isComplete` does not update
/// for actions outside a system transaction.
private final class RecordingEndCallAction: CXEndCallAction, @unchecked Sendable {
    private(set) var fulfillWasCalled = false
    private(set) var failWasCalled = false

    override func fulfill() {
        fulfillWasCalled = true
        super.fulfill()
    }

    override func fail() {
        failWasCalled = true
        super.fail()
    }
}

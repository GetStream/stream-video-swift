//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
@testable import StreamVideo
import XCTest

final class CallKitService_AnswerMiddlewareTests: XCTestCase, @unchecked Sendable {

    private lazy var mockStreamVideo: MockStreamVideo! = .init()
    private lazy var service: CallKitService! = .init()
    private lazy var callUUID: UUID! = .init()
    private lazy var subject: CallKitService.Namespace.AnswerMiddleware! = .init(
        service: service
    )

    override func setUp() {
        super.setUp()
        _ = mockStreamVideo
    }

    override func tearDown() {
        subject = nil
        service = nil
        callUUID = nil
        mockStreamVideo = nil
        super.tearDown()
    }

    // MARK: - performAnswerCall

    func test_apply_performAnswerCall_unknownCall_actionFails() {
        let action = RecordingAnswerCallAction(call: callUUID)

        apply(.performAnswerCall(action))

        XCTAssertTrue(action.failWasCalled)
        XCTAssertFalse(action.fulfillWasCalled)
    }

    func test_apply_performAnswerCall_activeCall_actionFails() {
        service.set(.init(call: .dummy(), callUUID: callUUID), for: callUUID)
        service.active = callUUID
        let action = RecordingAnswerCallAction(call: callUUID)

        apply(.performAnswerCall(action))

        XCTAssertTrue(action.failWasCalled)
        XCTAssertFalse(action.fulfillWasCalled)
    }

    // MARK: - Private Helpers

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
private final class RecordingAnswerCallAction: CXAnswerCallAction, @unchecked Sendable {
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

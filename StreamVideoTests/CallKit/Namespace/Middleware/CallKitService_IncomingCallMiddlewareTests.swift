//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
@testable import StreamVideo
import XCTest

final class CallKitService_IncomingCallMiddlewareTests: XCTestCase, @unchecked Sendable {

    private lazy var mockStreamVideo: MockStreamVideo! = .init()
    private lazy var service: RecordingCallKitService! = .init()
    private var call: MockCall!
    private lazy var callUUID: UUID! = .init()
    private lazy var subject: CallKitService.Namespace.IncomingCallMiddleware! = .init(
        service: service
    )

    override func setUp() {
        super.setUp()
        _ = mockStreamVideo
    }

    override func tearDown() {
        subject = nil
        service = nil
        call = nil
        callUUID = nil
        mockStreamVideo = nil
        super.tearDown()
    }

    // MARK: - didReportIncomingCall

    @MainActor
    func test_apply_didReportIncomingCall_noStreamVideo_callEndsNotConfigured() {
        call = .init(.dummy())

        apply(.didReportIncomingCall(
            callUUID: callUUID,
            cid: call.cId,
            localizedCallerName: "caller",
            callerId: "caller-id",
            hasVideo: false
        ))

        XCTAssertEqual(service.endedCalls.count, 1)
        XCTAssertEqual(service.endedCalls.first?.cId, call.cId)
        XCTAssertEqual(
            service.endedCalls.first?.leaveReason,
            StreamRejectionReasonProvider.HandledCallReason.notConfigured.rawValue
        )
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

private final class RecordingCallKitService: CallKitService, @unchecked Sendable {
    private(set) var endedCalls: [(cId: String, leaveReason: String?)] = []
    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        endedCalls.append((cId, leaveReason))
    }
}

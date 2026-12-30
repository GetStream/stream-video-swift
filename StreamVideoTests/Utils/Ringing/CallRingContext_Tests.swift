//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class CallRingContext_Tests: XCTestCase, @unchecked Sendable {

    private lazy var subject: CallRingContext! = .init()

    override func tearDown() async throws {
        subject = nil
        try await super.tearDown()
    }

    func test_didReceiveRing_withRingId_storesTheRingId() {
        subject.didReceiveRing(ringId: "ring-1")

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_didReceiveRing_newerRing_replacesTheRingId() {
        subject.didReceiveRing(ringId: "ring-1")

        subject.didReceiveRing(ringId: "ring-2")

        XCTAssertEqual(subject.ringId, "ring-2")
    }

    func test_didReceiveRing_withoutRingId_clearsTheRingId() {
        subject.didReceiveRing(ringId: "ring-1")

        subject.didReceiveRing(ringId: nil)

        XCTAssertNil(subject.ringId)
    }

    func test_didReceiveResponse_withRingId_storesTheRingId() {
        subject.didReceiveResponse(ringId: "ring-1")

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_didReceiveResponse_withoutRingId_keepsTheRingId() {
        subject.didReceiveRing(ringId: "ring-1")

        subject.didReceiveResponse(ringId: nil)

        XCTAssertEqual(subject.ringId, "ring-1")
    }

    func test_reset_clearsTheRingId() {
        subject.didReceiveRing(ringId: "ring-1")

        subject.reset()

        XCTAssertNil(subject.ringId)
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore
@testable import StreamVideo
import XCTest

final class RingingTimerFlow_Tests: XCTestCase, @unchecked Sendable {

    private lazy var service: RecordingTimedOutService! = .init()
    private lazy var subject: RingingTimerFlow! = .init(service: service)
    private var previousStreamVideo: StreamVideo?
    private var previousCallCache: CallCache?

    override func setUp() {
        super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = CallCache()
        _ = MockStreamVideo()
    }

    override func tearDown() {
        subject = nil
        service = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        super.tearDown()
    }

    // MARK: - start

    func test_start_timeoutElapses_endsTheCallAsTimedOutOnce() async {
        let cid = "default:\(String.unique)"
        let fired = expectation(description: "Timer fired.")
        fired.assertForOverFulfill = true
        service.onCallEnded = { @Sendable cId, ringingTimedOut, leaveReason in
            XCTAssertEqual(cId, cid)
            XCTAssertTrue(ringingTimedOut)
            XCTAssertNil(leaveReason)
            fired.fulfill()
        }

        subject.start(for: makeResponse(cid: cid, autoCancelTimeoutMs: 1000))

        await safeFulfillment(of: [fired], timeout: 3)
        await pause(for: 1.5)
    }

    func test_start_timeoutIsBelowOneSecond_timeoutIsRoundedDownToZeroAndFiresBeforeStartReturns() {
        let fired = expectation(description: "Timer fired.")
        service.onCallEnded = { @Sendable _, _, _ in fired.fulfill() }

        subject.start(for: makeResponse(cid: "default:\(String.unique)", autoCancelTimeoutMs: 999))

        wait(for: [fired], timeout: 0)
    }

    func test_start_doesNotRetainTheService() {
        weak var weakService: RecordingTimedOutService?
        weakService = service
        subject.start(for: makeResponse(cid: "default:\(String.unique)", autoCancelTimeoutMs: 1000))

        service = nil

        XCTAssertNil(weakService)
    }

    // MARK: - cancel

    func test_cancel_timerIsRunning_timerNeverFires() async {
        let fired = expectation(description: "Timer fired.")
        fired.isInverted = true
        service.onCallEnded = { @Sendable _, _, _ in fired.fulfill() }
        subject.start(for: makeResponse(cid: "default:\(String.unique)", autoCancelTimeoutMs: 1000))

        subject.cancel()

        await safeFulfillment(of: [fired], timeout: 2)
    }

    // MARK: - Private helpers

    private func pause(for interval: TimeInterval) async {
        let elapsed = expectation(description: "Waited \(interval)s.")
        elapsed.isInverted = true
        await safeFulfillment(of: [elapsed], timeout: interval)
    }

    private func makeResponse(
        cid: String,
        autoCancelTimeoutMs: Int
    ) -> GetCallResponse {
        .dummy(
            call: .dummy(
                cid: cid,
                id: cid.components(separatedBy: ":")[1],
                settings: .dummy(ring: .dummy(autoCancelTimeoutMs: autoCancelTimeoutMs)),
                type: .default
            )
        )
    }
}

private final class RecordingTimedOutService: CallKitService, @unchecked Sendable {
    var onCallEnded: (@Sendable (String, Bool, String?) -> Void)?

    override func callEnded(
        _ cId: String,
        ringingTimedOut: Bool,
        leaveReason: String? = nil
    ) {
        onCallEnded?(cId, ringingTimedOut, leaveReason)
    }
}

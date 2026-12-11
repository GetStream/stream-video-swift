//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore
@testable import StreamVideo
import XCTest

final class CallKitCallRegistry_Tests: XCTestCase, @unchecked Sendable {

    private typealias HandledReason = StreamRejectionReasonProvider.HandledCallReason

    private lazy var subject: CallKitCallRegistry! = .init()
    private lazy var call: Call! = .dummy()
    private lazy var callUUID: UUID! = .init()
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
        call = nil
        callUUID = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        super.tearDown()
    }

    // MARK: - register

    func test_register_newCid_storesRegistrationAtTheUUID() throws {
        let uuid = subject.register(cid: call.cId, callUUID: callUUID, call: call)

        XCTAssertEqual(uuid, callUUID)
        XCTAssertEqual(subject.count, 1)
        let registration = try XCTUnwrap(subject.registration(for: callUUID))
        XCTAssertTrue(registration.call === call)
        XCTAssertEqual(registration.callUUID, callUUID)
    }

    func test_register_cidIsAlreadyRegistered_returnsTheExistingUUIDAndKeepsTheRegistration() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        let original = try XCTUnwrap(subject.registration(for: callUUID))

        let uuid = subject.register(cid: call.cId, callUUID: UUID(), call: .dummy())

        XCTAssertEqual(uuid, callUUID)
        XCTAssertEqual(subject.count, 1)
        XCTAssertTrue(subject.registration(for: callUUID) === original)
    }

    func test_register_differentCidAtOccupiedUUID_replacesTheRegistration() throws {
        let otherCall = Call.dummy()
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)

        _ = subject.register(cid: otherCall.cId, callUUID: callUUID, call: otherCall)

        XCTAssertEqual(subject.count, 1)
        XCTAssertTrue(try XCTUnwrap(subject.registration(for: callUUID)).call === otherCall)
        XCTAssertNil(subject.registration(forCid: call.cId))
    }

    // MARK: - registration

    func test_registration_forCid_returnsTheMatchingRegistration() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)

        let registration = try XCTUnwrap(subject.registration(forCid: call.cId))

        XCTAssertEqual(registration.callUUID, callUUID)
        XCTAssertNil(subject.registration(forCid: "default:unknown"))
        XCTAssertNil(subject.registration(for: UUID()))
    }

    // MARK: - markAnswered

    func test_markAnswered_marksOnlyThatRegistration() throws {
        let otherCall = Call.dummy()
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        _ = subject.register(cid: otherCall.cId, callUUID: UUID(), call: otherCall)
        let registration = try XCTUnwrap(subject.registration(for: callUUID))
        let other = try XCTUnwrap(subject.registration(forCid: otherCall.cId))

        subject.markAnswered(registration)

        XCTAssertTrue(subject.isAnswered(registration))
        XCTAssertFalse(subject.isAnswered(other))
    }

    func test_markAnswered_registrationWasRemoved_stillMarksTheRetainedRegistration() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        let registration = try XCTUnwrap(subject.registration(for: callUUID))
        subject.remove(callUUID)

        subject.markAnswered(registration)

        XCTAssertTrue(subject.isAnswered(registration))
        XCTAssertEqual(subject.count, 0)
    }

    // MARK: - createdBy

    func test_setCreatedBy_isReturnedByCreatedBy() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        let registration = try XCTUnwrap(subject.registration(for: callUUID))
        XCTAssertNil(subject.createdBy(of: registration))

        subject.setCreatedBy(.init(id: "creator"), for: registration)

        XCTAssertEqual(subject.createdBy(of: registration)?.id, "creator")
    }

    // MARK: - markEnded

    func test_markEnded_unknownCid_returnsNil() {
        XCTAssertNil(subject.markEnded(cid: "default:unknown", ringingTimedOut: false, leaveReason: nil))
    }

    func test_markEnded_ringingTimedOut_storesTheTimeoutOnly() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)

        let result = try XCTUnwrap(
            subject.markEnded(cid: call.cId, ringingTimedOut: true, leaveReason: nil)
        )

        XCTAssertTrue(result.isFirst)
        XCTAssertTrue(subject.ringingTimedOut(of: result.registration))
        XCTAssertFalse(subject.isEndedElsewhere(of: result.registration))
        XCTAssertNil(subject.leaveReason(of: result.registration))
        XCTAssertEqual(subject.leaveInitiator(of: result.registration), .callkit)
    }

    func test_markEnded_notTimedOut_storesEndedElsewhereAndTheReason() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)

        let result = try XCTUnwrap(
            subject.markEnded(cid: call.cId, ringingTimedOut: false, leaveReason: "reason")
        )

        XCTAssertTrue(result.isFirst)
        XCTAssertTrue(subject.isEndedElsewhere(of: result.registration))
        XCTAssertFalse(subject.ringingTimedOut(of: result.registration))
        XCTAssertEqual(subject.leaveReason(of: result.registration), "reason")
    }

    func test_markEnded_secondCall_keepsTheFirstCause() throws {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        _ = subject.markEnded(cid: call.cId, ringingTimedOut: true, leaveReason: nil)

        let result = try XCTUnwrap(
            subject.markEnded(
                cid: call.cId,
                ringingTimedOut: false,
                leaveReason: HandledReason.callEventReceived.rawValue
            )
        )

        XCTAssertFalse(result.isFirst)
        XCTAssertTrue(subject.ringingTimedOut(of: result.registration))
        XCTAssertFalse(subject.isEndedElsewhere(of: result.registration))
        XCTAssertNil(subject.leaveReason(of: result.registration))
        XCTAssertEqual(subject.leaveInitiator(of: result.registration), .callkit)
    }

    func test_markEnded_callEventReceived_setsRemoteEventInitiator() throws {
        let result = try markEnded(reason: HandledReason.callEventReceived.rawValue)

        XCTAssertEqual(subject.leaveInitiator(of: result.registration), .remoteEvent)
    }

    func test_markEnded_autoLeave_setsAppInitiator() throws {
        let result = try markEnded(reason: HandledReason.autoLeave.rawValue)

        XCTAssertEqual(subject.leaveInitiator(of: result.registration), .app)
    }

    func test_markEnded_otherReason_keepsTheCallKitInitiator() throws {
        let result = try markEnded(reason: HandledReason.callHasEnded.rawValue)

        XCTAssertEqual(subject.leaveInitiator(of: result.registration), .callkit)
    }

    // MARK: - remove

    func test_remove_deletesTheRegistrationAndKeepsTheActiveCallUUID() {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        subject.activeCallUUID = callUUID

        subject.remove(callUUID)

        XCTAssertNil(subject.registration(for: callUUID))
        XCTAssertEqual(subject.count, 0)
        XCTAssertEqual(subject.activeCallUUID, callUUID)
    }

    // MARK: - forEachWhileLocked

    func test_forEachWhileLocked_visitsEveryRegistrationOnce() {
        let otherCall = Call.dummy()
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        _ = subject.register(cid: otherCall.cId, callUUID: UUID(), call: otherCall)
        var visited: [String] = []

        subject.forEachWhileLocked { visited.append($0.call.cId) }

        XCTAssertEqual(Set(visited), [call.cId, otherCall.cId])
        XCTAssertEqual(visited.count, 2)
    }

    // MARK: - Private Helpers

    private func markEnded(
        reason: String
    ) throws -> (registration: CallKitCallRegistry.Registration, isFirst: Bool) {
        _ = subject.register(cid: call.cId, callUUID: callUUID, call: call)
        return try XCTUnwrap(
            subject.markEnded(cid: call.cId, ringingTimedOut: false, leaveReason: reason)
        )
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore
@testable import StreamVideo
import XCTest

final class CallKitSystemAdapter_Tests: XCTestCase, @unchecked Sendable {

    private lazy var callProvider: MockCXProvider! = .init()
    private lazy var service: RecordingSystemService! = .init()
    private lazy var subject: CallKitSystemAdapter! = .init(
        provider: { [weak self] in self?.service.callProvider },
        supportsHolding: { [weak self] in self?.service.supportsHolding ?? false }
    )
    private lazy var callUUID: UUID! = .init()
    private var completionError: Error?
    private var previousStreamVideo: StreamVideo?
    private var previousCallCache: CallCache?

    override func setUp() {
        super.setUp()
        previousStreamVideo = StreamVideoProviderKey.currentValue
        previousCallCache = InjectedValues[\.callCache]
        InjectedValues[\.callCache] = CallCache()
        _ = MockStreamVideo()
        service.callProvider = callProvider
    }

    override func tearDown() {
        subject = nil
        service = nil
        callProvider = nil
        callUUID = nil
        completionError = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        super.tearDown()
    }

    // MARK: - reportIncomingCall

    func test_reportIncomingCall_providerReceivesUpdateBuiltFromArguments() throws {
        subject.reportIncomingCall(
            uuid: callUUID,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: true
        ) { _ in }

        guard case let .reportNewIncomingCall(uuid, update, _) = try XCTUnwrap(callProvider.invocations.first) else {
            return XCTFail("Expected reportNewIncomingCall.")
        }
        XCTAssertEqual(callProvider.invocations.count, 1)
        XCTAssertEqual(uuid, callUUID)
        XCTAssertEqual(update.localizedCallerName, "Test Caller")
        XCTAssertEqual(update.remoteHandle, CXHandle(type: .generic, value: "caller-id"))
        XCTAssertTrue(update.hasVideo)
        XCTAssertFalse(update.supportsDTMF)
        XCTAssertFalse(update.supportsHolding)
        XCTAssertFalse(update.supportsGrouping)
        XCTAssertFalse(update.supportsUngrouping)
    }

    func test_reportIncomingCall_providerFails_completionReceivesError() {
        struct ReportError: Error, Equatable {}
        callProvider.reportNewIncomingCallError = ReportError()

        subject.reportIncomingCall(
            uuid: callUUID,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: false
        ) { self.completionError = $0 }

        XCTAssertEqual(completionError as? ReportError, ReportError())
    }

    func test_reportIncomingCall_readsHoldingConfigurationBeforeTheLazyProvider() {
        subject.reportIncomingCall(
            uuid: callUUID,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: false
        ) { _ in }

        XCTAssertEqual(service.reads, ["supportsHolding", "callProvider"])
    }

    // MARK: - report

    func test_reportAnsweredElsewhere_providerReportsAnsweredElsewhere() throws {
        subject.reportAnsweredElsewhere(callUUID: callUUID)

        try assertReportCall(reason: .answeredElsewhere)
    }

    func test_reportDeclinedElsewhere_providerReportsDeclinedElsewhere() throws {
        subject.reportDeclinedElsewhere(callUUID: callUUID)

        try assertReportCall(reason: .declinedElsewhere)
    }

    func test_reportFailed_providerReportsFailed() throws {
        subject.reportFailed(callUUID: callUUID)

        try assertReportCall(reason: .failed)
    }

    func test_reportFailed_readsTheProviderBeforeEvaluatingTheCallUUID() {
        subject.reportFailed(callUUID: evaluateCallUUID())

        XCTAssertEqual(service.reads, ["callProvider", "callUUID"])
    }

    // MARK: - missing provider

    func test_report_providerIsGone_reportsNothingAndNeverCompletes() {
        subject = .init(provider: { nil }, supportsHolding: { false })

        subject.reportIncomingCall(
            uuid: callUUID,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: false
        ) { _ in XCTFail("The completion must not run.") }
        subject.reportAnsweredElsewhere(callUUID: callUUID)
        subject.reportDeclinedElsewhere(callUUID: callUUID)
        subject.reportFailed(callUUID: evaluateCallUUID())

        XCTAssertEqual(callProvider.invocations.count, 0)
        XCTAssertEqual(service.reads, [])
    }

    func test_reportIncomingCall_supportsHolding_updateKeepsTheDefaults() throws {
        service.supportsHolding = true

        subject.reportIncomingCall(
            uuid: callUUID,
            callerName: "Test Caller",
            callerId: "caller-id",
            hasVideo: false
        ) { _ in }

        guard case let .reportNewIncomingCall(_, update, _) = try XCTUnwrap(callProvider.invocations.first) else {
            return XCTFail("Expected reportNewIncomingCall.")
        }
        let defaults = CXCallUpdate()
        XCTAssertEqual(update.supportsHolding, defaults.supportsHolding)
        XCTAssertEqual(update.supportsGrouping, defaults.supportsGrouping)
        XCTAssertEqual(update.supportsUngrouping, defaults.supportsUngrouping)
    }

    // MARK: - Private Helpers

    private func evaluateCallUUID() -> UUID {
        service.reads.append("callUUID")
        return callUUID
    }

    private func assertReportCall(
        reason expectedReason: CXCallEndedReason,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        guard case let .reportCall(uuid, endedAt, reason) = try XCTUnwrap(
            callProvider.invocations.first,
            file: file,
            line: line
        ) else {
            return XCTFail("Expected reportCall.", file: file, line: line)
        }
        XCTAssertEqual(callProvider.invocations.count, 1, file: file, line: line)
        XCTAssertEqual(uuid, callUUID, file: file, line: line)
        XCTAssertNil(endedAt, file: file, line: line)
        XCTAssertEqual(reason, expectedReason, file: file, line: line)
    }
}

/// Records what the adapter reads from the service.
private final class RecordingSystemService: CallKitService, @unchecked Sendable {
    var reads: [String] = []

    override var supportsHolding: Bool {
        get {
            reads.append("supportsHolding")
            return super.supportsHolding
        }
        set { super.supportsHolding = newValue }
    }

    override var callProvider: CXProvider {
        get {
            reads.append("callProvider")
            return super.callProvider
        }
        set { super.callProvider = newValue }
    }
}

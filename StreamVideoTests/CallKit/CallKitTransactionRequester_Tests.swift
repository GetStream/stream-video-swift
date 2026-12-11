//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore
@testable import StreamVideo
import XCTest

final class CallKitTransactionRequester_Tests: XCTestCase, @unchecked Sendable {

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
        callUUID = nil
        InjectedValues[\.callCache] = previousCallCache ?? CallCache()
        previousCallCache = nil
        StreamVideoProviderKey.currentValue = previousStreamVideo
        previousStreamVideo = nil
        super.tearDown()
    }

    // MARK: - request

    func test_request_serviceHookReceivesTheAction() async throws {
        let service = RecordingTransactionService()
        let subject = CallKitTransactionRequester(service: service)
        let action = CXEndCallAction(call: callUUID)

        try await subject.request(action)

        XCTAssertEqual(service.requestedActions.count, 1)
        XCTAssertTrue(service.requestedActions.first === action)
        XCTAssertFalse(service.reads.contains("callController"))
    }

    func test_request_hookThrows_errorIsRethrown() async {
        struct RequestError: Error, Equatable {}
        let service = RecordingTransactionService()
        service.requestError = RequestError()
        let subject = CallKitTransactionRequester(service: service)

        do {
            try await subject.request(CXEndCallAction(call: callUUID))
            XCTFail("Expected the hook error.")
        } catch {
            XCTAssertEqual(error as? RequestError, RequestError())
        }
    }

    func test_request_serviceIsReleased_doesNothing() async throws {
        let subject = CallKitTransactionRequester(
            service: RecordingTransactionService()
        )

        try await subject.request(CXEndCallAction(call: callUUID))
    }

    func test_request_serviceIsReleasedWhileTheRequestRuns_livesUntilItReturns() async throws {
        let entered = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        weak var weakService: RecordingTransactionService?
        let request: Task<Void, Error>
        do {
            let service = RecordingTransactionService()
            weakService = service
            service.onRequest = {
                entered.continuation.yield()
                _ = await gate.stream.first { _ in true }
            }
            let subject = CallKitTransactionRequester(service: service)
            let uuid: UUID = callUUID
            request = Task {
                try await subject.request(CXEndCallAction(call: uuid))
            }
            _ = await entered.stream.first { _ in true }
        }

        XCTAssertNotNil(weakService)
        gate.continuation.yield()
        try await request.value
        XCTAssertNil(weakService)
    }

    func test_request_serviceIsReleased_doesNotBuildTheAction() async throws {
        let subject = CallKitTransactionRequester(
            service: RecordingTransactionService()
        )
        var didBuild = false

        try await subject.request({
            didBuild = true
            return CXEndCallAction(call: UUID())
        }())

        XCTAssertFalse(didBuild)
    }

    func test_request_actionDropsTheLastServiceReference_hookStillReceivesIt() async throws {
        let received = AsyncStream<Void>.makeStream()
        var service: RecordingTransactionService? = RecordingTransactionService()
        service?.onRequest = { received.continuation.yield() }
        let subject = CallKitTransactionRequester(service: try XCTUnwrap(service))

        try await subject.request({
            service = nil
            return CXEndCallAction(call: UUID())
        }())

        received.continuation.finish()
        var receivedCount = 0
        for await _ in received.stream { receivedCount += 1 }
        XCTAssertEqual(receivedCount, 1)
    }

    // MARK: - whileServiceIsAlive

    func test_whileServiceIsAlive_serviceIsAlive_runsTheOperation() async {
        let service = RecordingTransactionService()
        let subject = CallKitTransactionRequester(service: service)
        var didRun = false

        await subject.whileServiceIsAlive { didRun = true }

        XCTAssertTrue(didRun)
    }

    func test_whileServiceIsAlive_serviceIsReleased_skipsTheOperation() async {
        let subject = CallKitTransactionRequester(
            service: RecordingTransactionService()
        )
        var didRun = false

        await subject.whileServiceIsAlive { didRun = true }

        XCTAssertFalse(didRun)
    }

    func test_whileServiceIsAlive_serviceIsReleasedWhileItRuns_livesUntilItReturns() async {
        let entered = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        weak var weakService: RecordingTransactionService?
        let operation: Task<Void, Never>
        do {
            let service = RecordingTransactionService()
            weakService = service
            let subject = CallKitTransactionRequester(service: service)
            operation = Task {
                await subject.whileServiceIsAlive {
                    entered.continuation.yield()
                    _ = await gate.stream.first { _ in true }
                }
            }
            _ = await entered.stream.first { _ in true }
        }

        XCTAssertNotNil(weakService)
        gate.continuation.yield()
        await operation.value
        XCTAssertNil(weakService)
    }
}

/// Records the transactions that reach the hook.
private final class RecordingTransactionService: CallKitService, @unchecked Sendable {
    var reads: [String] = []
    var requestedActions: [CXAction] = []
    var requestError: Error?
    var onRequest: (@Sendable () async -> Void)?

    override var callController: CXCallController {
        get {
            reads.append("callController")
            return super.callController
        }
        set { super.callController = newValue }
    }

    override func requestTransaction(_ action: CXAction) async throws {
        requestedActions.append(action)
        await onRequest?()
        if let requestError { throw requestError }
    }
}

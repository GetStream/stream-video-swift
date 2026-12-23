//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import PushKit
@testable import StreamVideo
import XCTest

final class CallKitPushNotificationAdapterTests: XCTestCase, @unchecked Sendable {

    private lazy var streamVideo: MockStreamVideo! = .init()
    private lazy var callKitService: MockCallKitService! = .init()
    private lazy var subject: CallKitPushNotificationAdapter! = .init()

    // MARK: - Lifecycle

    override func setUp() {
        super.setUp()
        _ = streamVideo
        InjectedValues[\.callKitService] = callKitService
    }

    override func tearDown() {
        streamVideo = nil
        callKitService = nil
        subject = nil
        super.tearDown()
    }

    // MARK: - register

    func test_register_registryWasConfiguredCorrectly() {
        subject.register()

        XCTAssertTrue(subject.registry.delegate === subject)
        XCTAssertEqual(subject.registry.desiredPushTypes, [.voIP])
    }

    // MARK: - unregister

    func test_unregister_registryWasConfiguredCorrectly() {
        subject.register()

        subject.unregister()

        XCTAssertNil(subject.registry.delegate)
        XCTAssertTrue(subject.registry.desiredPushTypes?.isEmpty ?? false)
    }

    func test_unregister_deviceTokenWasConfiguredCorrectly() async {
        let expectedDecodedToken = "test-device-token"
        subject.register()
        subject.pushRegistry(
            subject.registry,
            didUpdate: .dummy(expectedDecodedToken),
            for: .voIP
        )

        await fulfilmentInMainActor { self.subject.deviceToken.decodedHex == expectedDecodedToken }

        subject.unregister()
        await fulfilmentInMainActor { self.subject.deviceToken.decodedHex.isEmpty }
    }

    // MARK: - pushRegistry(_:didUpdate:for:)

    @MainActor
    func test_pushRegistryDidUpdatePushCredentials_deviceTokenWasConfiguredCorrectly() async {
        let expected = "mock-device-token"
        subject.pushRegistry(
            subject.registry,
            didUpdate: .dummy(expected),
            for: .voIP
        )

        await fulfilmentInMainActor { self.subject.deviceToken.decodedHex == expected }
    }

    // MARK: - pushRegistry(_:didInvalidatePushTokenFor:)

    func test_pushRegistryDidInvalidatePushCredentials_deviceTokenWasConfiguredCorrectly() {
        let expected = "mock-device-token"
        subject.pushRegistry(
            subject.registry,
            didUpdate: .dummy(expected),
            for: .voIP
        )

        subject.pushRegistry(
            subject.registry,
            didInvalidatePushTokenFor: .voIP
        )

        XCTAssertTrue(subject.deviceToken.isEmpty)
    }

    // MARK: - pushRegistry(_:didReceiveIncomingPushWith:for:completion:)

    @MainActor
    func test_pushRegistryDidReceiveIncomingPush_typeIsVoIP_reportIncomingCallWasCalledAsExpected() async {
        await assertDidReceivePushNotification(
            .init(
                cid: "123",
                localizedCallerName: "TestUser",
                callerId: "test_user",
                hasVideo: false
            )
        )
    }

    @MainActor
    func test_pushRegistryDidReceiveIncomingPush_typeIsVoIPWithDisplayNameAndCallerName_reportIncomingCallWasCalledAsExpected(
    ) async {
        await assertDidReceivePushNotification(
            .init(
                cid: "123",
                localizedCallerName: "TestUser",
                callerId: "test_user",
                hasVideo: false
            ),
            displayName: "Stream Group Call"
        )
    }

    @MainActor
    func test_pushRegistryDidReceiveIncomingPush_withRingId_storesTheRingId() async throws {
        await assertDidReceivePushNotification(
            .init(
                cid: "default:123",
                localizedCallerName: "TestUser",
                callerId: "test_user",
                hasVideo: false,
                ringId: "ring-1"
            )
        )

        let stored = try XCTUnwrap(callKitService.storeRingIdWasCalled)
        XCTAssertEqual(stored.ringId, "ring-1")
        XCTAssertEqual(stored.cid, "default:123")
    }

    @MainActor
    func test_pushRegistryDidReceiveIncomingPush_withoutRingId_storesNilRingId() async throws {
        await assertDidReceivePushNotification(
            .init(
                cid: "default:123",
                localizedCallerName: "TestUser",
                callerId: "test_user",
                hasVideo: false
            )
        )

        let stored = try XCTUnwrap(callKitService.storeRingIdWasCalled)
        XCTAssertNil(stored.ringId)
        XCTAssertEqual(stored.cid, "default:123")
    }

    func test_decodePayload_withRingId_returnsTheRingId() {
        let payload = MockPKPushPayload()
        payload.stubDictionaryPayload = [
            "stream": ["call_cid": "default:123", "ring_id": "ring-1"]
        ]

        XCTAssertEqual(subject.decodePayload(payload).ringId, "ring-1")
    }

    func test_decodePayload_withoutRingId_returnsNilRingId() {
        let payload = MockPKPushPayload()
        payload.stubDictionaryPayload = ["stream": ["call_cid": "default:123"]]

        XCTAssertNil(subject.decodePayload(payload).ringId)
    }

    @MainActor
    func test_pushRegistryDidReceiveIncomingPush_typeIsNotVoIP_reportIncomingCallWasNotCalled() async {
        await assertDidReceivePushNotification(contentType: .fileProvider)
    }

    // MARK: - Private helpers

    @MainActor
    private func assertDidReceivePushNotification(
        _ content: CallKitPushNotificationAdapter.Content? = nil,
        contentType: PKPushType = .voIP,
        displayName: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let pushPayload = MockPKPushPayload()
        pushPayload.stubType = contentType
        var payload: [String: Any] = content.map { [
            "stream": [
                "call_cid": $0.cid,
                "call_display_name": displayName,
                "created_by_display_name": $0.localizedCallerName,
                "created_by_id": $0.callerId
            ]
        ] } ?? [:]

        if let hasVideo = content?.hasVideo, var streamPayload = payload["stream"] as? [String: Any] {
            streamPayload["video"] = hasVideo
            payload["stream"] = streamPayload
        }

        if let ringId = content?.ringId, var streamPayload = payload["stream"] as? [String: Any] {
            streamPayload["ring_id"] = ringId
            payload["stream"] = streamPayload
        }

        pushPayload.stubDictionaryPayload = payload

        let completionWasCalledExpectation = expectation(description: "Completion was called.")
        var completionCallCount = 0
        subject.pushRegistry(
            subject.registry,
            didReceiveIncomingPushWith: pushPayload,
            for: pushPayload.type,
            completion: {
                completionCallCount += 1
                completionWasCalledExpectation.fulfill()
            }
        )

        guard contentType == .voIP else {
            await fulfillment(of: [completionWasCalledExpectation])
            XCTAssertEqual(completionCallCount, 1, file: file, line: line)
            return
        }

        await fulfillment { self.callKitService.reportIncomingCallWasCalled != nil }
        XCTAssertEqual(completionCallCount, 0, file: file, line: line)

        if let content {
            XCTAssertEqual(
                callKitService.reportIncomingCallWasCalled?.cid,
                content.cid,
                file: file,
                line: line
            )
            XCTAssertEqual(
                callKitService.reportIncomingCallWasCalled?.callerName,
                displayName.isEmpty ? content.localizedCallerName : displayName,
                file: file,
                line: line
            )
            XCTAssertEqual(
                callKitService.reportIncomingCallWasCalled?.callerId,
                content.callerId,
                file: file,
                line: line
            )
            XCTAssertEqual(
                callKitService.reportIncomingCallWasCalled?.hasVideo,
                content.hasVideo,
                file: file,
                line: line
            )
        } else {
            XCTAssertNil(
                callKitService.reportIncomingCallWasCalled,
                file: file,
                line: line
            )
        }

        callKitService.reportIncomingCallWasCalled?.completion(nil)
        await fulfillment(of: [completionWasCalledExpectation])
        XCTAssertEqual(completionCallCount, 1, file: file, line: line)
    }
}

// MARK: - Mocks

private final class MockPKPushPayload: PKPushPayload {

    var stubType: PKPushType = .voIP
    var stubDictionaryPayload: [AnyHashable: Any] = [:]

    override var type: PKPushType { stubType }
    override var dictionaryPayload: [AnyHashable: Any] { stubDictionaryPayload }
}

private extension PKPushCredentials {
    private final class MockPKPushCredentials: PKPushCredentials {
        private let inputToken: Data
        override var token: Data { inputToken }
        init(_ input: String) {
            inputToken = Data(input.utf8)
            super.init()
        }
    }

    static func dummy(_ token: String) -> PKPushCredentials {
        MockPKPushCredentials(token)
    }
}

private extension String {
    var decodedHex: String {
        var data = Data()
        var currentIndex = startIndex

        // Ensure the string has an even number of characters
        guard count % 2 == 0 else { return "self" }

        while currentIndex < endIndex {
            let nextIndex = index(currentIndex, offsetBy: 2)
            let byteString = self[currentIndex..<nextIndex]
            if let byte = UInt8(byteString, radix: 16) {
                data.append(byte)
            } else {
                return self
            }
            currentIndex = nextIndex
        }

        return String(data: data, encoding: .utf8) ?? self
    }
}

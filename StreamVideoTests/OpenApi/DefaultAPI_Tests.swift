//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@testable import StreamVideo
@preconcurrency import XCTest

final class DefaultAPI_Tests: XCTestCase, @unchecked Sendable {

    private lazy var transport: HTTPClient_Mock! = .init()
    private lazy var subject: DefaultAPI! = DefaultAPI(
        basePath: "https://example.com",
        transport: transport,
        middlewares: []
    )

    override func tearDown() {
        subject = nil
        transport = nil
        super.tearDown()
    }

    // MARK: - acceptCall

    func test_acceptCall_withRingId_sendsTheRingIdInTheBody() async throws {
        let body = try await acceptCallBody(ringId: "ring-1")

        XCTAssertEqual(body, ["ring_id": "ring-1"])
    }

    func test_acceptCall_withoutRingId_sendsAnEmptyJSONObject() async throws {
        let body = try await acceptCallBody(ringId: nil)

        XCTAssertEqual(body, [:])
    }

    // MARK: - reportClientCallEvent

    func test_reportClientCallEvent_requestsV2Path() async {
        _ = try? await subject.reportClientCallEvent(reportClientEventRequest: .init(events: []))

        XCTAssertEqual(transport.requests.last?.url.path, "/api/v2/video/call_client_event")
    }

    // MARK: - getCallRingState

    func test_getCallRingState_requestsV2Path() async {
        _ = try? await subject.getCallRingState(type: "default", id: "123", callSessionId: "session")

        XCTAssertEqual(transport.requests.last?.url.path, "/api/v2/video/call/default/123/ring_state")
    }

    // MARK: - Coding directions

    func test_models_conformOnlyToTheCodingDirectionTheAPIUses() {
        XCTAssertFalse((GetCallResponse.self as Any.Type) is Encodable.Type)
        XCTAssertFalse((CallCreatedEvent.self as Any.Type) is Encodable.Type)
        XCTAssertFalse((GetOrCreateCallRequest.self as Any.Type) is Decodable.Type)
    }

    // MARK: - Enums

    func test_enum_decodesUnknownValueLosslessly() throws {
        let capability = try JSONDecoder().decode(
            OwnCapability.self,
            from: Data(#""future-capability""#.utf8)
        )

        XCTAssertEqual(capability.rawValue, "future-capability")
    }

    func test_enum_descriptionIsRawValue() {
        XCTAssertEqual("\(OwnCapability.blockUsers)", "block-users")
    }

    // MARK: - Private Helpers

    private func acceptCallBody(ringId: String?) async throws -> [String: String] {
        _ = try? await subject.acceptCall(
            type: "default",
            id: "123",
            acceptCallRequest: .init(ringId: ringId)
        )
        let body = try XCTUnwrap(transport.requests.last?.body)
        return try JSONDecoder().decode([String: String].self, from: body)
    }
}

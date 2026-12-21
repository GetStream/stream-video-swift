//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
@testable import StreamVideo
import XCTest

final class CallKitService_MuteMiddlewareTests: XCTestCase, @unchecked Sendable {

    private lazy var mockPermissions: MockPermissionsStore! = .init()
    private lazy var mockStreamVideo: MockStreamVideo! = .init()
    private lazy var service: CallKitService! = .init()
    private lazy var callUUID: UUID! = .init()
    private lazy var subject: CallKitService.Namespace.MuteMiddleware! = .init(
        service: service
    )

    override func setUp() {
        super.setUp()
        _ = mockPermissions
        _ = mockStreamVideo
    }

    override func tearDown() {
        subject = nil
        service = nil
        callUUID = nil
        mockPermissions.dismantle()
        mockPermissions = nil
        mockStreamVideo = nil
        super.tearDown()
    }

    // MARK: - performSetMutedCall

    func test_apply_performSetMutedCall_unknownCall_actionFails() {
        let action = RecordingSetMutedCallAction(call: callUUID, muted: true)

        apply(.performSetMutedCall(action))

        XCTAssertTrue(action.failWasCalled)
        XCTAssertFalse(action.fulfillWasCalled)
    }

    func test_apply_performSetMutedCall_noPermissionAndMute_actionIsFulfilled() async {
        registerCall()
        await stubMicrophonePermission(.denied)
        let action = RecordingSetMutedCallAction(call: callUUID, muted: true)

        apply(.performSetMutedCall(action))

        XCTAssertTrue(action.fulfillWasCalled)
        XCTAssertFalse(action.failWasCalled)
    }

    func test_apply_performSetMutedCall_hasPermission_actionIsFulfilled() async {
        registerCall()
        await stubMicrophonePermission(.granted)
        let action = RecordingSetMutedCallAction(call: callUUID, muted: false)

        apply(.performSetMutedCall(action))

        XCTAssertTrue(action.fulfillWasCalled)
        XCTAssertFalse(action.failWasCalled)
    }

    // MARK: - Private Helpers

    private func registerCall() {
        service.set(.init(call: .dummy(), callUUID: callUUID), for: callUUID)
    }

    private func stubMicrophonePermission(
        _ permission: PermissionStore.Permission
    ) async {
        mockPermissions.stubMicrophonePermission(permission)
        await fulfillment {
            self.mockPermissions.permissionsStore.hasMicrophonePermission
                == (permission == .granted)
        }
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
private final class RecordingSetMutedCallAction: CXSetMutedCallAction, @unchecked Sendable {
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

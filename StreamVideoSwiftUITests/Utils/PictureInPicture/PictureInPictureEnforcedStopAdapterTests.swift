//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVKit
import Combine
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import StreamWebRTC
import XCTest

final class PictureInPictureEnforcedStopAdapterTests: XCTestCase, @unchecked Sendable {

    private lazy var mockPictureInPictureController: MockAVPictureInPictureController! = .init()
    private lazy var mockAppStateAdapter: MockAppStateAdapter! = .init()
    private lazy var isPictureInPictureActiveSubject: CurrentValueSubject<Bool, Never>! = .init(false)
    private lazy var subject: PictureInPictureEnforcedStopAdapter! = .init(mockPictureInPictureController)
    private var originalStateAdapter: AppStateProviding! = AppStateProviderKey.currentValue

    override func setUp() async throws {
        try await super.setUp()
        _ = AppStateProviderKey.currentValue
        await wait(for: 0.1)
        AppStateProviderKey.currentValue = mockAppStateAdapter
    }

    override func tearDown() {
        AppStateProviderKey.currentValue = originalStateAdapter
        mockPictureInPictureController = nil
        mockAppStateAdapter = nil
        isPictureInPictureActiveSubject = nil
        subject = nil
        originalStateAdapter = nil
        super.tearDown()
    }

    // MARK: - didUpdate

    func test_didUpdate_appStateForeground_isPictureInPictureActiveTrue_stopWasNotCalledonPictureInPictureController() async {
        await assertStopPictureInPicture(
            applicationState: .foreground,
            isPictureInPictureActive: true,
            expectedCall: false
        )
    }

    func test_didUpdate_appStateForeground_isPictureInPictureActiveFalse_stopWasNotCalledonPictureInPictureController() async {
        await assertStopPictureInPicture(
            applicationState: .foreground,
            isPictureInPictureActive: false,
            expectedCall: false
        )
    }

    func test_didUpdate_appStateBackground_isPictureInPictureActiveTrue_stopWasNotCalledonPictureInPictureController() async {
        await assertStopPictureInPicture(
            applicationState: .background,
            isPictureInPictureActive: true,
            expectedCall: false
        )
    }

    func test_didUpdate_appStateBackground_isPictureInPictureActiveFalse_stopWasNotCalledonPictureInPictureController() async {
        await assertStopPictureInPicture(
            applicationState: .background,
            isPictureInPictureActive: false,
            expectedCall: false
        )
    }

    func test_didUpdate_pictureInPictureStartsBeforeBackground_stopWasNotCalledonPictureInPictureController() async {
        createSubject(applicationState: .foreground, isPictureInPictureActive: false)

        // iOS can start PiP while the app is still inactive.
        isPictureInPictureActiveSubject.send(true)
        await wait(for: 0.5)

        XCTAssertEqual(mockPictureInPictureController.timesCalled(.stopPictureInPicture), 0)
    }

    func test_didUpdate_pictureInPictureActiveInBackgroundThenForeground_stopWasCalledonPictureInPictureController() async {
        createSubject(applicationState: .foreground, isPictureInPictureActive: false)
        isPictureInPictureActiveSubject.send(true)
        mockAppStateAdapter.stubbedState = .background
        await wait(for: 0.5)
        XCTAssertEqual(mockPictureInPictureController.timesCalled(.stopPictureInPicture), 0)

        mockAppStateAdapter.stubbedState = .foreground

        await waitForStopCall()
    }

    func test_didUpdate_pictureInPictureRestartsInForeground_stopWasNotCalledonPictureInPictureController() async {
        createSubject(applicationState: .background, isPictureInPictureActive: true)
        mockAppStateAdapter.stubbedState = .foreground
        await waitForStopCall()

        isPictureInPictureActiveSubject.send(false)
        await wait(for: 0.5)
        let stopCallsAfterInactive = mockPictureInPictureController.timesCalled(.stopPictureInPicture)

        isPictureInPictureActiveSubject.send(true)
        await wait(for: 0.5)

        XCTAssertEqual(
            mockPictureInPictureController.timesCalled(.stopPictureInPicture),
            stopCallsAfterInactive
        )
    }

    // MARK: - Private Helpers

    /// Creates the adapter after the mocks hold the initial values.
    private func createSubject(
        applicationState: ApplicationState,
        isPictureInPictureActive: Bool
    ) {
        mockAppStateAdapter.stubbedState = applicationState
        isPictureInPictureActiveSubject.send(isPictureInPictureActive)
        mockPictureInPictureController.stub(
            for: \.isPictureInPictureActivePublisher,
            with: isPictureInPictureActiveSubject.eraseToAnyPublisher()
        )
        _ = subject
    }

    /// Waits until the controller receives a stop call.
    private func waitForStopCall(
        file: StaticString = #file,
        line: UInt = #line
    ) async {
        let controller = mockPictureInPictureController!
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in controller.timesCalled(.stopPictureInPicture) > 0 },
            object: nil
        )
        let result = await XCTWaiter().fulfillment(of: [expectation], timeout: 2)
        XCTAssertEqual(result, .completed, file: file, line: line)
    }

    private func assertStopPictureInPicture(
        applicationState: ApplicationState,
        isPictureInPictureActive: Bool,
        expectedCall: Bool,
        file: StaticString = #file,
        function: StaticString = #function,
        line: UInt = #line
    ) async {
        createSubject(
            applicationState: applicationState,
            isPictureInPictureActive: isPictureInPictureActive
        )

        await wait(for: 0.5)
        XCTAssertEqual(
            mockPictureInPictureController.timesCalled(.stopPictureInPicture) > 0,
            expectedCall,
            file: file,
            line: line
        )
    }
}

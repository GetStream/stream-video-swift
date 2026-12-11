//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import SwiftUI
import XCTest

final class CallEndedViewModifier_Tests: StreamVideoUITestCase, @unchecked Sendable {

    private final class Recorder: @unchecked Sendable {
        @Atomic var validatedCallIds: [String] = []
        @Atomic var presentedCallIds: [String] = []

        func validate(_ call: Call?) -> Bool {
            validatedCallIds.append(call?.cId ?? "nil")
            return true
        }

        func recordPresentation(of call: Call?) {
            presentedCallIds.append(call?.cId ?? "nil")
        }
    }

    private struct Host: View {
        let recorder: Recorder

        var body: some View {
            Color.clear.onCallEnded(
                presentationValidator: { recorder.validate($0) }
            ) { call, _ in
                let _ = recorder.recordPresentation(of: call)
                Color.clear
            }
        }
    }

    private var recorder: Recorder! = .init()
    private var window: UIWindow!

    override func setUp() async throws {
        try await super.setUp()
        recorder = .init()
    }

    override func tearDown() async throws {
        await MainActor.run {
            window?.isHidden = true
            window = nil
        }
        recorder = nil
        try await super.tearDown()
    }

    // MARK: - Normal end

    @MainActor
    func test_normalCall_leave_presentsEndedViewOnce() async throws {
        showHost()
        let call = try makeCall(participantsCount: 2)
        let streamVideo = try XCTUnwrap(streamVideoUI?.streamVideo)
        streamVideo.state.activeCall = call
        await settle()

        call.leave()

        await fulfilmentInMainActor { self.recorder.presentedCallIds.contains(call.cId) }
        await settle()
        XCTAssertEqual(recorder.validatedCallIds, [call.cId])
        XCTAssertEqual(recorder.presentedCallIds, [call.cId])
    }

    // MARK: - Replaced call

    @MainActor
    func test_replacedCall_leave_doesNotPresentEndedView() async throws {
        showHost()
        let streamVideo = try XCTUnwrap(streamVideoUI?.streamVideo)
        let previousCall = try makeCall(participantsCount: 2)
        streamVideo.state.activeCall = previousCall
        await settle()

        previousCall.leave(
            initiator: .unknown,
            reason: CallNotification.activeCallReplacedReason
        )
        await fulfilmentInMainActor { streamVideo.state.activeCall == nil }
        await settle()
        let nextCall = try makeCall(participantsCount: 2)
        streamVideo.state.activeCall = nextCall
        await settle()
        nextCall.leave()

        await fulfilmentInMainActor { self.recorder.presentedCallIds.contains(nextCall.cId) }
        await settle()
        XCTAssertEqual(recorder.validatedCallIds, [nextCall.cId])
        XCTAssertEqual(recorder.presentedCallIds, [nextCall.cId])
    }

    @MainActor
    func test_replacedCall_withoutReplacementBecomingActive_doesNotPresentEndedView() async throws {
        showHost()
        let streamVideo = try XCTUnwrap(streamVideoUI?.streamVideo)
        let previousCall = try makeCall(participantsCount: 2)
        streamVideo.state.activeCall = previousCall
        await settle()
        let callEnded = XCTNSNotificationExpectation(
            name: NSNotification.Name(CallNotification.callEnded),
            object: previousCall
        )

        previousCall.leave(
            initiator: .unknown,
            reason: CallNotification.activeCallReplacedReason
        )

        await fulfillment(of: [callEnded], timeout: defaultTimeout)
        await settle()
        XCTAssertEqual(recorder.validatedCallIds, [])
        XCTAssertEqual(recorder.presentedCallIds, [])
    }

    // MARK: - Private helpers

    @MainActor
    private func showHost() {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: Host(recorder: recorder))
        window.makeKeyAndVisible()
        self.window = window
    }

    @MainActor
    private func makeCall(participantsCount: Int) throws -> Call {
        let streamVideo = try XCTUnwrap(streamVideoUI?.streamVideo)
        let call = streamVideo.call(callType: callType, callId: .unique)
        call.state.participants = (0..<participantsCount).map { .dummy(id: "participant-\($0)") }
        return call
    }

    /// Lets SwiftUI create the view model, then drains the main queue. The
    /// view model follows `activeCall` on the main queue, so one drain is
    /// enough.
    @MainActor
    private func settle() async {
        window.rootViewController?.view.layoutIfNeeded()
        await drainMainQueue()
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

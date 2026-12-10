//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVKit
@testable import StreamVideo
@testable import StreamVideoSwiftUI
import UIKit
import XCTest

@available(iOS 15.0, *)
final class PictureInPictureControllerTests: XCTestCase, @unchecked Sendable {

    private var mockStreamVideo: MockStreamVideo! = .init()

    override func tearDown() async throws {
        mockStreamVideo = nil
        try await super.tearDown()
    }

    @MainActor
    func test_sourceViewUpdatedBeforeCall_callUpdated_controllerWasConfigured() async {
        let configured = await makeConfiguredSubject(callFirst: false)

        XCTAssertNotNil(configured.subject)
    }

    @MainActor
    func test_callUpdatedBeforeSourceView_sourceViewUpdated_controllerWasConfigured() async {
        let configured = await makeConfiguredSubject(callFirst: true)

        XCTAssertNotNil(configured.subject)
    }

    @MainActor
    func test_callCleared_callRestored_controllerWasReconfigured() async {
        let configured = await makeConfiguredSubject(callFirst: true)

        configured.store.dispatch(.setCall(nil))
        await fulfilmentInMainActor { configured.store.state.call == nil }
        configured.store.dispatch(.setCall(MockCall()))
        await fulfilmentInMainActor { configured.store.state.call != nil }

        await assertControllerWasConfigured(configured.factory, count: 2)
        XCTAssertNotNil(configured.subject)
    }

    @MainActor
    func test_sourceViewCleared_sourceViewRestored_controllerWasReconfigured() async {
        let configured = await makeConfiguredSubject(callFirst: true)

        configured.store.dispatch(.setSourceView(nil))
        await fulfilmentInMainActor { configured.store.state.sourceView == nil }
        configured.store.dispatch(.setSourceView(UIView()))
        await fulfilmentInMainActor { configured.store.state.sourceView != nil }

        await assertControllerWasConfigured(configured.factory, count: 2)
        XCTAssertNotNil(configured.subject)
    }

    // MARK: - Content source

    @MainActor
    func test_hlsCall_playerLayerOfTheCall_controllerShowsThePlayerLayer() async {
        let call = makeHLSCall()
        let configured = await makeConfiguredSubject(callFirst: true, call: call)
        let view = HLSPlayerView()

        configured.store.dispatch(.setPlayerView(view, callId: call.cId))

        await fulfilmentInMainActor {
            configured.factory.latestContentSource?.playerLayer === view.playerLayer
        }
        withExtendedLifetime(configured.subject) {}
    }

    /// AVKit keeps the controls of the content a controller was created
    /// with, so the player layer needs a controller of its own. A swap of
    /// the content source on the old controller is not enough. A simulator
    /// has no system controller and rebuilds it on every update, so only a
    /// device shows the difference to a swap.
    @MainActor
    func test_hlsCall_playerLayerAfterTheVideoCall_newControllerIsCreatedForThePlayerLayer() async {
        let call = makeHLSCall()
        let configured = await makeConfiguredSubject(callFirst: true, call: call)
        let view = HLSPlayerView()

        configured.store.dispatch(.setPlayerView(view, callId: call.cId))

        await fulfilmentInMainActor { configured.factory.controllers.count == 2 }
        XCTAssertTrue(configured.factory.contentSources.last?.playerLayer === view.playerLayer)
        withExtendedLifetime(configured.subject) {}
    }

    @MainActor
    func test_hlsCall_playerLayerRemoved_newControllerIsCreatedForTheVideoCall() async {
        let call = makeHLSCall()
        let configured = await makeConfiguredSubject(callFirst: true, call: call)
        let view = HLSPlayerView()
        configured.store.dispatch(.setPlayerView(view, callId: call.cId))
        await fulfilmentInMainActor { configured.factory.controllers.count == 2 }

        configured.store.dispatch(.removePlayerView(view))

        await fulfilmentInMainActor { configured.factory.controllers.count == 3 }
        XCTAssertNotNil(configured.factory.contentSources.last?.activeVideoCallSourceView)
        withExtendedLifetime(configured.subject) {}
    }

    @MainActor
    func test_windowActiveChanged_controllerIsUpdated() async {
        let configured = await makeConfiguredSubject(callFirst: true, call: makeHLSCall())
        let count = configured.factory.controllers.count

        // A closed window can need a controller for the content it shows now.
        configured.store.dispatch(.setActive(true))

        await fulfilmentInMainActor { configured.factory.controllers.count > count }
        withExtendedLifetime(configured.subject) {}
    }

    @MainActor
    func test_hlsCall_withoutPlayerLayer_controllerShowsTheVideoCall() async {
        let configured = await makeConfiguredSubject(callFirst: true, call: makeHLSCall())

        let source = configured.factory.latestContentSource
        XCTAssertNotNil(source?.activeVideoCallSourceView)
        XCTAssertNil(source?.playerLayer)
        withExtendedLifetime(configured.subject) {}
    }

    @MainActor
    func test_hlsCall_playerLayerOfAnotherCall_controllerShowsTheVideoCall() async {
        let configured = await makeConfiguredSubject(callFirst: true, call: makeHLSCall())

        await assertShowsVideoCall(configured, afterRegistering: "other:call")
    }

    @MainActor
    func test_pictureInPictureUnsupported_initializationReturnsNil() {
        let subject = PictureInPictureController(
            store: .init(),
            isPictureInPictureSupported: false
        )

        XCTAssertNil(subject)
    }

    // MARK: - isSame

    @MainActor
    func test_isSame_noLiveSource_returnsFalse() {
        XCTAssertFalse(PictureInPictureController.isSame(live: nil, new: makeVideoCallSource()))
    }

    @MainActor
    func test_isSame_sameSourceViewAndContentViewController_returnsTrue() {
        let view = UIView()
        let viewController = makeContentViewController()

        XCTAssertTrue(
            PictureInPictureController.isSame(
                live: makeVideoCallSource(view: view, viewController: viewController),
                new: makeVideoCallSource(view: view, viewController: viewController)
            )
        )
    }

    @MainActor
    func test_isSame_differentSourceView_returnsFalse() {
        let viewController = makeContentViewController()
        // The source holds its view weakly, so the test keeps both views.
        let liveView = UIView()
        let newView = UIView()

        XCTAssertFalse(
            PictureInPictureController.isSame(
                live: makeVideoCallSource(view: liveView, viewController: viewController),
                new: makeVideoCallSource(view: newView, viewController: viewController)
            )
        )
        withExtendedLifetime((liveView, newView)) {}
    }

    @MainActor
    func test_isSame_differentContentViewController_returnsFalse() {
        let view = UIView()

        XCTAssertFalse(
            PictureInPictureController.isSame(
                live: makeVideoCallSource(view: view, viewController: makeContentViewController()),
                new: makeVideoCallSource(view: view, viewController: makeContentViewController())
            )
        )
    }

    @MainActor
    func test_isSame_samePlayerLayer_returnsTrue() {
        let layer = AVPlayerLayer()

        XCTAssertTrue(
            PictureInPictureController.isSame(
                live: .init(playerLayer: layer),
                new: .init(playerLayer: layer)
            )
        )
    }

    @MainActor
    func test_isSame_differentPlayerLayer_returnsFalse() {
        XCTAssertFalse(
            PictureInPictureController.isSame(
                live: .init(playerLayer: AVPlayerLayer()),
                new: .init(playerLayer: AVPlayerLayer())
            )
        )
    }

    @MainActor
    func test_isSame_liveHLSSourceAndNewVideoCallSource_returnsFalse() {
        XCTAssertFalse(
            PictureInPictureController.isSame(
                live: .init(playerLayer: AVPlayerLayer()),
                new: makeVideoCallSource()
            )
        )
    }

    @MainActor
    func test_isSame_liveVideoCallSourceAndNewHLSSource_returnsFalse() {
        XCTAssertFalse(
            PictureInPictureController.isSame(
                live: makeVideoCallSource(),
                new: .init(playerLayer: AVPlayerLayer())
            )
        )
    }

    // MARK: - Private

    /// Registers a layer, then sends a newer source view. The store applies
    /// the actions in order, and the controller reads the latest state. A
    /// source that shows the new view comes from a state with the layer.
    @MainActor
    private func assertShowsVideoCall(
        _ configured: (
            subject: PictureInPictureController?,
            store: PictureInPictureStore,
            factory: Factory
        ),
        afterRegistering callId: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let marker = UIView()
        configured.store.dispatch(.setPlayerView(HLSPlayerView(), callId: callId))
        configured.store.dispatch(.setSourceView(marker))

        await fulfilmentInMainActor(filePath: file, line: line) {
            configured.factory.latestContentSource?.activeVideoCallSourceView === marker
        }

        XCTAssertNil(configured.factory.latestContentSource?.playerLayer, file: file, line: line)
        withExtendedLifetime(configured.subject) {}
    }

    @MainActor
    private func makeContentViewController() -> PictureInPictureVideoCallViewController {
        .init(store: .init())
    }

    @MainActor
    private func makeVideoCallSource(
        view: UIView = UIView(),
        viewController: PictureInPictureVideoCallViewController? = nil
    ) -> AVPictureInPictureController.ContentSource {
        .init(
            activeVideoCallSourceView: view,
            contentViewController: viewController ?? makeContentViewController()
        )
    }

    @MainActor
    private func makeHLSCall() -> MockCall {
        let call = MockCall()
        call.state.playbackType = .hls(URL(string: "https://example.com/live.m3u8")!)
        return call
    }

    @MainActor
    private func makeConfiguredSubject(
        callFirst: Bool,
        call: Call = MockCall()
    ) async -> (
        subject: PictureInPictureController?,
        store: PictureInPictureStore,
        factory: Factory
    ) {
        let store = PictureInPictureStore()
        let factory = Factory()
        let subject = PictureInPictureController(
            store: store,
            isPictureInPictureSupported: true,
            makePictureInPictureController: factory.make
        )
        if callFirst {
            store.dispatch(.setCall(call))
            await fulfilmentInMainActor { store.state.call != nil }
            store.dispatch(.setSourceView(UIView()))
            await fulfilmentInMainActor { store.state.sourceView != nil }
        } else {
            store.dispatch(.setSourceView(UIView()))
            await fulfilmentInMainActor { store.state.sourceView != nil }
            store.dispatch(.setCall(call))
            await fulfilmentInMainActor { store.state.call != nil }
        }
        await assertControllerWasConfigured(factory)
        return (subject, store, factory)
    }

    @MainActor
    private func assertControllerWasConfigured(
        _ factory: Factory,
        count: Int = 1,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        await fulfilmentInMainActor(filePath: file, line: line) {
            factory.controllers.count == count
        }
        XCTAssertEqual(factory.controllers.count, count, file: file, line: line)
        XCTAssertEqual(factory.contentSources.count, count, file: file, line: line)
    }
}

@available(iOS 15.0, *)
@MainActor
private final class Factory {

    private(set) var contentSources: [AVPictureInPictureController.ContentSource] = []
    private(set) var controllers: [AVPictureInPictureController] = []

    /// The latest source. A system controller holds it. A simulator creates
    /// none, so the controller is built again on every update and the last
    /// source the factory received is the latest.
    var latestContentSource: AVPictureInPictureController.ContentSource? {
        controllers.last?.contentSource ?? contentSources.last
    }

    func make(
        contentSource: AVPictureInPictureController.ContentSource
    ) -> AVPictureInPictureController {
        contentSources.append(contentSource)
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controllers.append(controller)
        return controller
    }
}

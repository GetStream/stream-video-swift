//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
import XCTest

final class HLSPlaylistInspector_Tests: XCTestCase, @unchecked Sendable {

    private let url = URL(string: "https://example.com/master.m3u8")!
    private lazy var subject: HLSPlaylistInspector! = .init(
        session: StubHLSPlaylistProtocol.makeSession()
    )

    override func setUp() {
        super.setUp()
        StubHLSPlaylistProtocol.reset()
    }

    override func tearDown() {
        subject = nil
        super.tearDown()
    }

    func test_inspectPlaylist_withAnEmptyBody_isEmptyPlaylist() async {
        let failure = await subject.inspectPlaylist(at: url, timeout: 5)

        XCTAssertEqual(failure?.code, "PARSING_MANIFEST_MALFORMED")
    }

    func test_inspectPlaylist_withABodyThatIsNotAPlaylist_isPlaylistParse() async {
        StubHLSPlaylistProtocol.body = Data("hello".utf8)

        let failure = await subject.inspectPlaylist(at: url, timeout: 5)

        XCTAssertEqual(failure?.code, "PARSING_MANIFEST_MALFORMED")
    }

    func test_inspectPlaylist_withAPlaylist_isNil() async {
        StubHLSPlaylistProtocol.body = Data("#EXTM3U\n#EXT-X-VERSION:4\n".utf8)

        let failure = await subject.inspectPlaylist(at: url, timeout: 5)

        XCTAssertNil(failure)
    }

    func test_inspectPlaylist_withAnErrorStatus_isNil() async {
        for status in [404, 500, 503] {
            StubHLSPlaylistProtocol.statusCode = status

            let failure = await subject.inspectPlaylist(at: url, timeout: 5)

            XCTAssertNil(failure, "HTTP \(status)")
        }
    }

    func test_inspectPlaylist_requestsThePlaylistOnce() async {
        _ = await subject.inspectPlaylist(at: url, timeout: 5)

        XCTAssertEqual(StubHLSPlaylistProtocol.requests, [url])
    }

    func test_inspectPlaylist_whenTheTaskIsCancelled_cancelsTheRequest() async {
        StubHLSPlaylistProtocol.hangs = true
        let task = Task { await subject.inspectPlaylist(at: url, timeout: 5) }
        await fulfillment { !StubHLSPlaylistProtocol.requests.isEmpty }

        task.cancel()
        let failure = await task.value

        XCTAssertNil(failure)
        // URLSession stops the protocol after the cancelled call returns.
        await fulfillment("The request was not cancelled.") {
            StubHLSPlaylistProtocol.stopCount == 1
        }
    }
}

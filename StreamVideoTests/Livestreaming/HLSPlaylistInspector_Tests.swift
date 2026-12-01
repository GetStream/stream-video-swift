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

    func test_code_withAnEmptyBody_isEmptyPlaylist() async {
        let code = await subject.code(for: url)

        XCTAssertEqual(code, "PARSING_MANIFEST_MALFORMED")
    }

    func test_code_withABodyThatIsNotAPlaylist_isPlaylistParse() async {
        StubHLSPlaylistProtocol.body = Data("hello".utf8)

        let code = await subject.code(for: url)

        XCTAssertEqual(code, "PARSING_MANIFEST_MALFORMED")
    }

    func test_code_withAPlaylist_isNil() async {
        StubHLSPlaylistProtocol.body = Data("#EXTM3U\n#EXT-X-VERSION:4\n".utf8)

        let code = await subject.code(for: url)

        XCTAssertNil(code)
    }

    func test_code_withAnErrorStatus_isNil() async {
        for status in [404, 500, 503] {
            StubHLSPlaylistProtocol.statusCode = status

            let code = await subject.code(for: url)

            XCTAssertNil(code, "HTTP \(status)")
        }
    }

    func test_code_requestsThePlaylistOnce() async {
        _ = await subject.code(for: url)

        XCTAssertEqual(StubHLSPlaylistProtocol.requests, [url])
    }

    func test_code_whenTheTaskIsCancelled_cancelsTheRequest() async {
        StubHLSPlaylistProtocol.hangs = true
        let task = Task { await subject.code(for: url) }
        await fulfillment { !StubHLSPlaylistProtocol.requests.isEmpty }

        task.cancel()
        let code = await task.value

        XCTAssertNil(code)
        XCTAssertEqual(StubHLSPlaylistProtocol.stopCount, 1)
    }
}

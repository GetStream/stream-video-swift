//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo
import XCTest

final class HLSPlaybackErrorClassifier_Tests: XCTestCase, @unchecked Sendable {

    private let subject = HLSPlaybackErrorClassifier()
    private let url = URL(string: "https://example.com/live.m3u8")!

    // MARK: - recoverable

    func test_noError_isRecoverable() {
        XCTAssertTrue(subject.isRecoverable(nil))
    }

    func test_networkErrors_areRecoverable() {
        for code in [-1001, -1003, -1004, -1005, -1009] {
            XCTAssertTrue(
                subject.isRecoverable(NSError(domain: NSURLErrorDomain, code: code)),
                "NSURLErrorDomain \(code)"
            )
        }
    }

    func test_playlistNotFound_withTheCoreMediaCauseUnderneath_isRecoverable() {
        // Observed on iOS 27: a 404 on the playlist.
        let error = makeError(
            NSURLErrorDomain, -1100,
            underlying: makeError("CoreMediaErrorDomain", -12938)
        )

        XCTAssertTrue(subject.isRecoverable(error))
    }

    func test_playlistWithoutSegments_isRecoverable() {
        // Observed on iOS 27: a live playlist that has a target duration and
        // no segments yet fails after 1.5 target durations.
        let error = makeError(
            "AVFoundationErrorDomain", -11866,
            underlying: makeError("CoreMediaErrorDomain", -12888)
        )

        XCTAssertTrue(subject.isRecoverable(error))
    }

    func test_serverAndTimeoutErrors_areRecoverable() {
        for code in [-16846, -16847, -16848, -16849, -16850, -12661, -12645, -12889, -12875, -16839] {
            XCTAssertTrue(
                subject.isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: code)),
                "CoreMediaErrorDomain \(code)"
            )
        }
    }

    func test_unknownError_isRecoverable() {
        XCTAssertTrue(subject.isRecoverable(NSError(domain: "AVFoundationErrorDomain", code: -11800)))
        XCTAssertTrue(subject.isRecoverable(NSError(domain: "SomethingElse", code: 1)))
    }

    // MARK: - not recoverable

    func test_malformedPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a playlist that has `#EXTM3U` and no tags.
        XCTAssertFalse(subject.isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -16190)))
    }

    func test_playlistThatIsNotAPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a response body without `#EXTM3U`.
        let error = makeError(
            NSURLErrorDomain, -1002,
            underlying: makeError("CoreMediaErrorDomain", -1002)
        )

        XCTAssertFalse(subject.isRecoverable(error))
    }

    func test_invalidURLs_areNotRecoverable() {
        XCTAssertFalse(subject.isRecoverable(NSError(domain: NSURLErrorDomain, code: -1000)))
        XCTAssertFalse(subject.isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12641)))
    }

    func test_authorizationErrors_areNotRecoverable() {
        for (domain, code) in [
            (NSURLErrorDomain, -1013), (NSURLErrorDomain, -1102),
            ("CoreMediaErrorDomain", -16840), ("CoreMediaErrorDomain", -12937),
            ("CoreMediaErrorDomain", -12660)
        ] {
            XCTAssertFalse(subject.isRecoverable(NSError(domain: domain, code: code)), "\(domain) \(code)")
        }
    }

    func test_untrustedCertificate_isNotRecoverable() {
        XCTAssertFalse(subject.isRecoverable(NSError(domain: NSURLErrorDomain, code: -1202)))
    }

    func test_unsupportedOrCorruptMedia_isNotRecoverable() {
        for (domain, code) in [
            ("CoreMediaErrorDomain", -12847), ("CoreMediaErrorDomain", -12848),
            ("CoreMediaErrorDomain", -12971), ("AVFoundationErrorDomain", -11864),
            ("AVFoundationErrorDomain", -11828), ("AVFoundationErrorDomain", -11829),
            ("AVFoundationErrorDomain", -11833), ("AVFoundationErrorDomain", -11848),
            ("AVFoundationErrorDomain", -11855), ("AVFoundationErrorDomain", -11821)
        ] {
            XCTAssertFalse(subject.isRecoverable(NSError(domain: domain, code: code)), "\(domain) \(code)")
        }
    }

    func test_emptyPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a variant playlist with an empty body.
        XCTAssertFalse(subject.isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12887)))
    }

    func test_playlistParseError_isNotRecoverable() {
        // Observed on iOS 27: a variant playlist that is not a playlist.
        XCTAssertFalse(subject.isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12646)))
    }

    // MARK: - the underlying chain

    func test_unknownErrorWithATerminalCauseUnderneath_isNotRecoverable() {
        let error = makeError(
            "AVFoundationErrorDomain", -11800,
            underlying: makeError("NSOSStatusErrorDomain", -16190)
        )

        XCTAssertFalse(subject.isRecoverable(error))
    }

    func test_terminalCauseTwoLevelsDown_isNotRecoverable() {
        let error = makeError(
            "AVFoundationErrorDomain", -11800,
            underlying: makeError(
                NSURLErrorDomain, -1100,
                underlying: makeError("CoreMediaErrorDomain", -12847)
            )
        )

        XCTAssertFalse(subject.isRecoverable(error))
    }

    // MARK: - innermost

    func test_innermost_withoutAnError_isNil() {
        XCTAssertNil(subject.innermost(of: nil))
    }

    func test_innermost_withoutAnUnderlyingError_isTheError() {
        let error = makeError(NSURLErrorDomain, -1100)

        XCTAssertEqual(subject.innermost(of: error), error)
    }

    func test_innermost_withAChain_isTheDeepestError() {
        let deepest = makeError("CoreMediaErrorDomain", -16190)
        let error = makeError(
            "AVFoundationErrorDomain", -11800,
            underlying: makeError(NSURLErrorDomain, -1100, underlying: deepest)
        )

        XCTAssertEqual(subject.innermost(of: error), deepest)
    }

    // MARK: - loggedError

    func test_loggedError_withoutAnItem_isNil() {
        XCTAssertNil(subject.loggedError(of: nil))
    }

    func test_loggedError_withoutALog_isNil() {
        XCTAssertNil(subject.loggedError(of: FailableHLSPlayerItem(url: url)))
    }

    func test_loggedError_isTheLatestEventOfTheLog() {
        let item = FailableHLSPlayerItem(url: url)
        item.errorLogEvents = [
            MockHLSErrorLogEvent.make(domain: NSURLErrorDomain, code: -1005),
            MockHLSErrorLogEvent.make(domain: "CoreMediaErrorDomain", code: -12887)
        ]

        let error = subject.loggedError(of: item)

        XCTAssertEqual(error?.domain, "CoreMediaErrorDomain")
        XCTAssertEqual(error?.code, -12887)
    }

    // MARK: - Private Helpers

    private func makeError(_ domain: String, _ code: Int, underlying: Error? = nil) -> NSError {
        NSError(
            domain: domain,
            code: code,
            userInfo: underlying.map { [NSUnderlyingErrorKey: $0] }
        )
    }
}

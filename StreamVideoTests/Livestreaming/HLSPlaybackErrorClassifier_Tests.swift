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

    // MARK: - failure

    func test_failure_withoutAnError_isNil() {
        XCTAssertNil(subject.failure(of: nil))
    }

    func test_failure_mapsEachKnownCodeToItsReadableName() {
        let table: [(String, Int, String)] = [
            (NSURLErrorDomain, -1000, "IO_UNSPECIFIED"),
            (NSURLErrorDomain, -1001, "IO_NETWORK_CONNECTION_TIMEOUT"),
            (NSURLErrorDomain, -1002, "PARSING_MANIFEST_MALFORMED"),
            (NSURLErrorDomain, -1003, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1004, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1005, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1006, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1008, "IO_BAD_HTTP_STATUS"),
            (NSURLErrorDomain, -1009, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1013, "IO_BAD_HTTP_STATUS"),
            (NSURLErrorDomain, -1100, "IO_FILE_NOT_FOUND"),
            (NSURLErrorDomain, -1102, "IO_BAD_HTTP_STATUS"),
            (NSURLErrorDomain, -1200, "IO_NETWORK_CONNECTION_FAILED"),
            (NSURLErrorDomain, -1202, "IO_NETWORK_CONNECTION_FAILED"),
            ("CoreMediaErrorDomain", -16190, "PARSING_MANIFEST_MALFORMED"),
            ("CoreMediaErrorDomain", -12887, "PARSING_MANIFEST_MALFORMED"),
            ("CoreMediaErrorDomain", -12646, "PARSING_MANIFEST_MALFORMED"),
            ("CoreMediaErrorDomain", -12641, "PARSING_MANIFEST_MALFORMED"),
            ("CoreMediaErrorDomain", -12888, "IO_UNSPECIFIED"),
            ("CoreMediaErrorDomain", -12642, "IO_UNSPECIFIED"),
            ("CoreMediaErrorDomain", -16840, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16845, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16846, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16847, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16848, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16849, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16850, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -12661, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -12660, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -12937, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -12938, "IO_BAD_HTTP_STATUS"),
            ("CoreMediaErrorDomain", -16839, "IO_NETWORK_CONNECTION_TIMEOUT"),
            ("CoreMediaErrorDomain", -12645, "IO_NETWORK_CONNECTION_TIMEOUT"),
            ("CoreMediaErrorDomain", -12889, "IO_NETWORK_CONNECTION_TIMEOUT"),
            ("CoreMediaErrorDomain", -12875, "IO_NETWORK_CONNECTION_TIMEOUT"),
            ("CoreMediaErrorDomain", -12971, "PARSING_CONTAINER_MALFORMED"),
            ("CoreMediaErrorDomain", -12848, "PARSING_CONTAINER_MALFORMED"),
            ("CoreMediaErrorDomain", -12847, "DECODING_FORMAT_UNSUPPORTED"),
            ("AVFoundationErrorDomain", -11864, "DECODING_FORMAT_UNSUPPORTED"),
            ("AVFoundationErrorDomain", -11855, "DECODING_FAILED"),
            ("AVFoundationErrorDomain", -11848, "DECODING_FORMAT_EXCEEDS_CAPABILITIES"),
            ("AVFoundationErrorDomain", -11833, "DECODING_FORMAT_UNSUPPORTED"),
            ("AVFoundationErrorDomain", -11829, "PARSING_CONTAINER_MALFORMED"),
            ("AVFoundationErrorDomain", -11828, "DECODING_FORMAT_UNSUPPORTED"),
            ("AVFoundationErrorDomain", -11821, "DECODING_FAILED"),
            ("AVFoundationErrorDomain", -11866, "IO_UNSPECIFIED")
        ]
        for (domain, code, name) in table {
            let failure = subject.failure(of: NSError(domain: domain, code: code))

            XCTAssertEqual(failure?.code, name, "\(domain) \(code)")
            XCTAssertEqual(failure?.nativeCode, "\(domain) \(code)")
        }
    }

    func test_failure_withAnUnknownCode_isUnspecifiedWithTheNativeCode() {
        let failure = subject.failure(of: NSError(domain: "SomethingElse", code: 7))

        XCTAssertEqual(failure?.code, "UNSPECIFIED")
        XCTAssertEqual(failure?.nativeCode, "SomethingElse 7")
    }

    func test_failure_withAChain_hasTheInnermostNativeCodeAndItsName() {
        // Observed on iOS 27: a 404 on the playlist.
        let error = makeError(
            NSURLErrorDomain, -1100,
            underlying: makeError("CoreMediaErrorDomain", -12938)
        )

        let failure = subject.failure(of: error)

        XCTAssertEqual(failure?.code, "IO_BAD_HTTP_STATUS")
        XCTAssertEqual(failure?.nativeCode, "CoreMediaErrorDomain -12938")
    }

    func test_failure_withAnUnknownCause_usesTheNearestKnownName() {
        let error = makeError(
            NSURLErrorDomain, -1005,
            underlying: makeError("CoreMediaErrorDomain", 4242)
        )

        let failure = subject.failure(of: error)

        XCTAssertEqual(failure?.code, "IO_NETWORK_CONNECTION_FAILED")
        XCTAssertEqual(failure?.nativeCode, "CoreMediaErrorDomain 4242")
    }

    func test_failure_ofAnOSStatusError_isNamedLikeCoreMedia() {
        let failure = subject.failure(of: NSError(domain: "NSOSStatusErrorDomain", code: -16190))

        XCTAssertEqual(failure?.code, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(failure?.nativeCode, "NSOSStatusErrorDomain -16190")
    }

    func test_failure_capsTheNativeCode() {
        let failure = subject.failure(of: NSError(domain: String(repeating: "d", count: 200), code: 2))

        XCTAssertEqual(failure?.nativeCode.count, 128)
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

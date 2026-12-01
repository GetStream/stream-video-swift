//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo
import XCTest

final class HLSPlaybackError_Tests: XCTestCase, @unchecked Sendable {

    private let url = URL(string: "https://example.com/live.m3u8")!

    // MARK: - recoverable

    func test_networkErrors_areRecoverable() {
        for code in [-1001, -1003, -1004, -1005, -1009] {
            XCTAssertTrue(
                isRecoverable(NSError(domain: NSURLErrorDomain, code: code)),
                "NSURLErrorDomain \(code)"
            )
        }
    }

    func test_playlistNotFound_withTheCoreMediaCauseUnderneath_isNotRecoverable() {
        // Observed on iOS 27: a 404 on the playlist. Web and Android fail at
        // once on it, like on a 403.
        let error = makeError(
            NSURLErrorDomain, -1100,
            underlying: makeError("CoreMediaErrorDomain", -12938)
        )

        XCTAssertFalse(isRecoverable(error))
    }

    func test_notFoundCodes_areNotRecoverable() {
        XCTAssertFalse(isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12938)))
        XCTAssertFalse(isRecoverable(NSError(domain: NSURLErrorDomain, code: -1100)))
    }

    func test_playlistWithoutSegments_isRecoverable() {
        // Observed on iOS 27: a live playlist that has a target duration and
        // no segments yet fails after 1.5 target durations.
        let error = makeError(
            "AVFoundationErrorDomain", -11866,
            underlying: makeError("CoreMediaErrorDomain", -12888)
        )

        XCTAssertTrue(isRecoverable(error))
    }

    func test_serverAndTimeoutErrors_areRecoverable() {
        for code in [-16846, -16847, -16848, -16849, -16850, -12661, -12645, -12889, -12875, -16839] {
            XCTAssertTrue(
                isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: code)),
                "CoreMediaErrorDomain \(code)"
            )
        }
    }

    func test_unknownError_isRecoverable() {
        XCTAssertTrue(isRecoverable(NSError(domain: "AVFoundationErrorDomain", code: -11800)))
        XCTAssertTrue(isRecoverable(NSError(domain: "SomethingElse", code: 1)))
    }

    // MARK: - not recoverable

    func test_malformedPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a playlist that has `#EXTM3U` and no tags.
        XCTAssertFalse(isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -16190)))
    }

    func test_playlistThatIsNotAPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a response body without `#EXTM3U`.
        let error = makeError(
            NSURLErrorDomain, -1002,
            underlying: makeError("CoreMediaErrorDomain", -1002)
        )

        XCTAssertFalse(isRecoverable(error))
    }

    func test_invalidURLs_areNotRecoverable() {
        XCTAssertFalse(isRecoverable(NSError(domain: NSURLErrorDomain, code: -1000)))
        XCTAssertFalse(isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12641)))
    }

    func test_authorizationErrors_areNotRecoverable() {
        for (domain, code) in [
            (NSURLErrorDomain, -1013), (NSURLErrorDomain, -1102),
            ("CoreMediaErrorDomain", -16840), ("CoreMediaErrorDomain", -12937),
            ("CoreMediaErrorDomain", -12660)
        ] {
            XCTAssertFalse(isRecoverable(NSError(domain: domain, code: code)), "\(domain) \(code)")
        }
    }

    func test_untrustedCertificate_isNotRecoverable() {
        XCTAssertFalse(isRecoverable(NSError(domain: NSURLErrorDomain, code: -1202)))
    }

    func test_unsupportedOrCorruptMedia_isNotRecoverable() {
        for (domain, code) in [
            ("CoreMediaErrorDomain", -12847), ("CoreMediaErrorDomain", -12848),
            ("CoreMediaErrorDomain", -12971), ("AVFoundationErrorDomain", -11864),
            ("AVFoundationErrorDomain", -11828), ("AVFoundationErrorDomain", -11829),
            ("AVFoundationErrorDomain", -11833), ("AVFoundationErrorDomain", -11848),
            ("AVFoundationErrorDomain", -11855), ("AVFoundationErrorDomain", -11821)
        ] {
            XCTAssertFalse(isRecoverable(NSError(domain: domain, code: code)), "\(domain) \(code)")
        }
    }

    func test_emptyPlaylist_isNotRecoverable() {
        // Observed on iOS 27: a variant playlist with an empty body.
        XCTAssertFalse(isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12887)))
    }

    func test_playlistParseError_isNotRecoverable() {
        // Observed on iOS 27: a variant playlist that is not a playlist.
        XCTAssertFalse(isRecoverable(NSError(domain: "CoreMediaErrorDomain", code: -12646)))
    }

    // MARK: - the underlying chain

    func test_unknownErrorWithATerminalCauseUnderneath_isNotRecoverable() {
        let error = makeError(
            "AVFoundationErrorDomain", -11800,
            underlying: makeError("NSOSStatusErrorDomain", -16190)
        )

        XCTAssertFalse(isRecoverable(error))
    }

    func test_terminalCauseTwoLevelsDown_isNotRecoverable() {
        let error = makeError(
            "AVFoundationErrorDomain", -11800,
            underlying: makeError(
                NSURLErrorDomain, -1100,
                underlying: makeError("CoreMediaErrorDomain", -12847)
            )
        )

        XCTAssertFalse(isRecoverable(error))
    }

    // MARK: - code and native code

    func test_error_mapsEachKnownCodeToItsReadableName() {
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
            let failure = HLSPlaybackError(NSError(domain: domain, code: code))

            XCTAssertEqual(failure.code, name, "\(domain) \(code)")
            XCTAssertEqual(failure.nativeCode, "\(domain) \(code)")
        }
    }

    func test_error_withAnUnknownCode_isUnspecifiedWithTheNativeCode() {
        let failure = HLSPlaybackError(NSError(domain: "SomethingElse", code: 7))

        XCTAssertEqual(failure.code, "UNSPECIFIED")
        XCTAssertEqual(failure.nativeCode, "SomethingElse 7")
    }

    func test_error_withAChain_hasTheInnermostNativeCodeAndItsName() {
        // Observed on iOS 27: a 404 on the playlist.
        let error = makeError(
            NSURLErrorDomain, -1100,
            underlying: makeError("CoreMediaErrorDomain", -12938)
        )

        let failure = HLSPlaybackError(error)

        XCTAssertEqual(failure.code, "IO_BAD_HTTP_STATUS")
        XCTAssertEqual(failure.nativeCode, "CoreMediaErrorDomain -12938")
    }

    func test_error_withAnUnknownCause_usesTheNearestKnownName() {
        let error = makeError(
            NSURLErrorDomain, -1005,
            underlying: makeError("CoreMediaErrorDomain", 4242)
        )

        let failure = HLSPlaybackError(error)

        XCTAssertEqual(failure.code, "IO_NETWORK_CONNECTION_FAILED")
        XCTAssertEqual(failure.nativeCode, "CoreMediaErrorDomain 4242")
    }

    func test_error_ofAnOSStatusError_isNamedLikeCoreMedia() {
        let failure = HLSPlaybackError(NSError(domain: "NSOSStatusErrorDomain", code: -16190))

        XCTAssertEqual(failure.code, "PARSING_MANIFEST_MALFORMED")
        XCTAssertEqual(failure.nativeCode, "NSOSStatusErrorDomain -16190")
    }

    func test_error_capsTheNativeCode() {
        let failure = HLSPlaybackError(NSError(domain: String(repeating: "d", count: 200), code: 2))

        XCTAssertEqual(failure.nativeCode?.count, 128)
    }

    func test_equality_comparesTheValues() {
        let error = HLSPlaybackError(makeError(NSURLErrorDomain, -1100, underlying: makeError("CoreMediaErrorDomain", -12938)))

        XCTAssertEqual(
            error,
            HLSPlaybackError(makeError(NSURLErrorDomain, -1100, underlying: makeError("CoreMediaErrorDomain", -12938)))
        )
        XCTAssertNotEqual(
            error,
            HLSPlaybackError(makeError(NSURLErrorDomain, -1100, underlying: makeError("CoreMediaErrorDomain", -16849)))
        )
        XCTAssertNotEqual(error, HLSPlaybackError(makeError(NSURLErrorDomain, -1100)))
        XCTAssertNotEqual(error, HLSPlaybackError(code: "IO_BAD_HTTP_STATUS"))
    }

    // MARK: - our own failures

    func test_ownFailure_hasItsCodeAndNoNativeCode() {
        let error = HLSPlaybackError(code: "LOAD_TIMEOUT")

        XCTAssertEqual(error.code, "LOAD_TIMEOUT")
        XCTAssertNil(error.nativeCode)
        XCTAssertEqual(error.reason, .network)
        XCTAssertFalse(error.isFatal)
    }

    // MARK: - reason

    func test_reason_ofNetworkCodes_isNetwork() {
        for code in [
            "TIMEOUT", "IO_UNSPECIFIED", "IO_NETWORK_CONNECTION_FAILED",
            "IO_NETWORK_CONNECTION_TIMEOUT", "LOAD_TIMEOUT"
        ] {
            XCTAssertEqual(HLSPlaybackError(code: code).reason, .network, code)
        }
    }

    func test_reason_ofSourceCodes_isSource() {
        for code in [
            "IO_INVALID_HTTP_CONTENT_TYPE", "IO_BAD_HTTP_STATUS", "IO_FILE_NOT_FOUND",
            "IO_NO_PERMISSION", "IO_CLEARTEXT_NOT_PERMITTED", "IO_READ_POSITION_OUT_OF_RANGE",
            "PARSING_CONTAINER_MALFORMED", "PARSING_MANIFEST_MALFORMED",
            "PARSING_CONTAINER_UNSUPPORTED", "PARSING_MANIFEST_UNSUPPORTED"
        ] {
            XCTAssertEqual(HLSPlaybackError(code: code).reason, .source, code)
        }
    }

    func test_reason_ofDecoderCodes_isDecoder() {
        for code in [
            "DECODER_INIT_FAILED", "DECODER_QUERY_FAILED", "DECODING_FAILED",
            "DECODING_FORMAT_EXCEEDS_CAPABILITIES", "DECODING_FORMAT_UNSUPPORTED",
            "AUDIO_TRACK_INIT_FAILED", "AUDIO_TRACK_WRITE_FAILED"
        ] {
            XCTAssertEqual(HLSPlaybackError(code: code).reason, .decoder, code)
        }
    }

    func test_reason_ofAnyOtherCode_isOther() {
        for code in ["UNSPECIFIED", "BEHIND_LIVE_WINDOW", "AUDIO_TRACK_OFFLOAD_INIT_FAILED", "x"] {
            XCTAssertEqual(HLSPlaybackError(code: code).reason, .other, code)
        }
    }

    // MARK: - the latest error log entry

    func test_latestLog_withoutAnItem_isNil() {
        XCTAssertNil(HLSPlaybackError(latestLogOf: nil))
    }

    func test_latestLog_withoutALog_isNil() {
        XCTAssertNil(HLSPlaybackError(latestLogOf: FailableHLSPlayerItem(url: url)))
    }

    func test_latestLog_isTheLatestEventOfTheLog() {
        let item = FailableHLSPlayerItem(url: url)
        item.errorLogEvents = [
            MockHLSErrorLogEvent.make(domain: NSURLErrorDomain, code: -1005),
            MockHLSErrorLogEvent.make(domain: "CoreMediaErrorDomain", code: -12887)
        ]

        let error = HLSPlaybackError(latestLogOf: item)

        XCTAssertEqual(error?.nativeCode, "CoreMediaErrorDomain -12887")
    }

    // MARK: - Private Helpers

    private func isRecoverable(_ error: Error) -> Bool {
        !HLSPlaybackError(error).isFatal
    }

    private func makeError(_ domain: String, _ code: Int, underlying: Error? = nil) -> NSError {
        NSError(
            domain: domain,
            code: code,
            userInfo: underlying.map { [NSUnderlyingErrorKey: $0] }
        )
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

/// Classifies the playback errors of an HLS stream.
///
/// It tells whether loading the stream again can fix an error, and it names
/// the error like Android's ExoPlayer does, so the stats of both platforms
/// share their codes.
///
/// `AVPlayerItem.error` is often a generic `AVFoundationErrorDomain` error.
/// The cause sits in `NSUnderlyingErrorKey`, so the classifier checks the
/// whole chain. An error is not recoverable when one error in the chain is a
/// known terminal one. Any other error is recoverable, and the attempt cap of
/// the player bounds it.
///
/// The readable code is the name of `PlaybackException.errorCodeName`
/// without the `ERROR_CODE_` prefix. The classifier names the innermost
/// error that it knows, and `UNSPECIFIED` when it knows none.
///
/// The codes come from observed iOS 27 errors, and from the Bitmovin iOS
/// error code table. Apple documents no table for the HLS codes.
final class HLSPlaybackErrorClassifier {

    /// The known codes by domain. `NSOSStatusErrorDomain` carries the
    /// CoreMedia codes too, so both share one entry. A terminal error can
    /// never succeed on a new load.
    private let known: [String: [Int: (name: String, isTerminal: Bool)]] = [
        NSURLErrorDomain: [
            -1000: ("IO_UNSPECIFIED", true), // Malformed URL.
            -1001: ("IO_NETWORK_CONNECTION_TIMEOUT", false), // Timed out.
            // The body is not a playlist. Observed on iOS 27.
            -1002: ("PARSING_MANIFEST_MALFORMED", true),
            -1003: ("IO_NETWORK_CONNECTION_FAILED", false), // Host not found.
            -1004: ("IO_NETWORK_CONNECTION_FAILED", false), // Cannot connect.
            -1005: ("IO_NETWORK_CONNECTION_FAILED", false), // Connection lost.
            -1006: ("IO_NETWORK_CONNECTION_FAILED", false), // DNS failed.
            // Resource unavailable. The wrapper of a 5xx.
            -1008: ("IO_BAD_HTTP_STATUS", false),
            -1009: ("IO_NETWORK_CONNECTION_FAILED", false), // Offline.
            -1013: ("IO_BAD_HTTP_STATUS", true), // HTTP 401.
            -1100: ("IO_FILE_NOT_FOUND", false), // The wrapper of a 404.
            -1102: ("IO_BAD_HTTP_STATUS", true), // HTTP 403.
            -1200: ("IO_NETWORK_CONNECTION_FAILED", false), // TLS failed.
            -1202: ("IO_NETWORK_CONNECTION_FAILED", true) // Untrusted certificate.
        ],
        "CoreMediaErrorDomain": [
            -16190: ("PARSING_MANIFEST_MALFORMED", true), // No required tags.
            -12887: ("PARSING_MANIFEST_MALFORMED", true), // Empty body.
            -12646: ("PARSING_MANIFEST_MALFORMED", true), // Parse error.
            -12641: ("PARSING_MANIFEST_MALFORMED", true), // Invalid URL.
            // The live playlist has no segments yet, or does not change.
            // ExoPlayer throws a `PlaylistStuckException`, an
            // `IOException`, and reports `IO_UNSPECIFIED` for it.
            -12888: ("IO_UNSPECIFIED", false),
            -12642: ("IO_UNSPECIFIED", false), // Unchanged for 2 reads.
            -16840: ("IO_BAD_HTTP_STATUS", true), // HTTP 401.
            -16845: ("IO_BAD_HTTP_STATUS", false), // HTTP 4xx.
            -16846: ("IO_BAD_HTTP_STATUS", false), // HTTP 5xx.
            -16847: ("IO_BAD_HTTP_STATUS", false), // HTTP 500.
            -16848: ("IO_BAD_HTTP_STATUS", false), // HTTP 502.
            -16849: ("IO_BAD_HTTP_STATUS", false), // HTTP 503.
            -16850: ("IO_BAD_HTTP_STATUS", false), // HTTP 504.
            -12661: ("IO_BAD_HTTP_STATUS", false), // HTTP 503.
            -12660: ("IO_BAD_HTTP_STATUS", true), // HTTP 403.
            -12937: ("IO_BAD_HTTP_STATUS", true), // Authentication error.
            -12938: ("IO_BAD_HTTP_STATUS", false), // HTTP 404.
            -16839: ("IO_NETWORK_CONNECTION_TIMEOUT", false), // Manifest.
            -12645: ("IO_NETWORK_CONNECTION_TIMEOUT", false), // Media.
            -12889: ("IO_NETWORK_CONNECTION_TIMEOUT", false), // Segment.
            -12875: ("IO_NETWORK_CONNECTION_TIMEOUT", false), // Request.
            -12971: ("PARSING_CONTAINER_MALFORMED", true), // Not MPEG-2 TS.
            -12848: ("PARSING_CONTAINER_MALFORMED", true), // No `moov` atom.
            -12847: ("DECODING_FORMAT_UNSUPPORTED", true) // Unsupported media.
        ],
        "AVFoundationErrorDomain": [
            -11864: ("DECODING_FORMAT_UNSUPPORTED", true), // Asset format.
            -11855: ("DECODING_FAILED", true), // Cannot decode the media.
            -11848: ("DECODING_FORMAT_EXCEEDS_CAPABILITIES", true), // Device.
            -11833: ("DECODING_FORMAT_UNSUPPORTED", true), // No decoder.
            -11829: ("PARSING_CONTAINER_MALFORMED", true), // Corrupt file.
            -11828: ("DECODING_FORMAT_UNSUPPORTED", true), // Not recognized.
            -11821: ("DECODING_FAILED", true), // The media fails to decode.
            // The stream stopped, for the reason `-12888` gives.
            -11866: ("IO_UNSPECIFIED", false)
        ]
    ]

    /// Whether a new load of the same stream can succeed. A missing error
    /// is recoverable.
    func isRecoverable(_ error: Error?) -> Bool {
        !chain(of: error).contains { entry(of: $0)?.isTerminal == true }
    }

    /// The readable code of a failure, and the native code of its innermost
    /// error, as `"<domain> <code>"`. Nil for a missing error.
    func failure(of error: Error?) -> (code: String, nativeCode: String)? {
        let chain = chain(of: error)
        guard let innermost = chain.last else { return nil }
        let name = chain.reversed().lazy.compactMap { self.entry(of: $0)?.name }.first
        return (
            name ?? "UNSPECIFIED",
            String("\(innermost.domain) \(innermost.code)".prefix(128))
        )
    }

    /// The error of the latest error log event of the item, if any.
    ///
    /// A load that hangs, for example on a playlist with an empty body, never
    /// fails the item: its status stays unknown. AVFoundation only logs the
    /// error, and the log is the only signal.
    func loggedError(of item: AVPlayerItem?) -> NSError? {
        guard let event = item?.errorLog()?.events.last else { return nil }
        return NSError(domain: event.errorDomain, code: event.errorStatusCode)
    }

    // MARK: - Private Helpers

    /// The error, then each `NSUnderlyingErrorKey` error below it.
    private func chain(of error: Error?) -> [NSError] {
        var chain: [NSError] = []
        var current = error as NSError?
        while let nsError = current {
            chain.append(nsError)
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return chain
    }

    private func entry(of error: NSError) -> (name: String, isTerminal: Bool)? {
        let domain = error.domain == "NSOSStatusErrorDomain"
            ? "CoreMediaErrorDomain"
            : error.domain
        return known[domain]?[error.code]
    }
}

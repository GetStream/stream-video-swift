//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// The known codes of the AVFoundation errors of an HLS stream, with the
/// readable name of each one and whether loading again cannot fix it.
///
/// The codes come from observed iOS 27 errors, and from the Bitmovin iOS
/// error code table. Apple documents no table for the HLS codes. The names
/// are the names of Android's ExoPlayer `PlaybackException`, without the
/// `ERROR_CODE_` prefix.
final class HLSPlaybackErrorCodes {

    /// Our own code for a stream that did not load.
    static let loadTimeout = "LOAD_TIMEOUT"

    /// The known codes by domain. A terminal error can never succeed on a new
    /// load.
    private static let known: [String: [Int: (name: String, isTerminal: Bool)]] = [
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
            -1100: ("IO_FILE_NOT_FOUND", true), // The wrapper of a 404.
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
            -12938: ("IO_BAD_HTTP_STATUS", true), // HTTP 404.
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

    /// The name and the choice of a code. `NSOSStatusErrorDomain` carries the
    /// CoreMedia codes too, so both domains share the entries.
    func entry(forDomain domain: String, code: Int) -> (name: String, isTerminal: Bool)? {
        let domain = domain == "NSOSStatusErrorDomain" ? "CoreMediaErrorDomain" : domain
        return Self.known[domain]?[code]
    }

    /// The kind of failure of a readable code. It mirrors the mapping of the
    /// Android SDK. `LOAD_TIMEOUT` is our own code for a stream that did not
    /// load.
    func reason(for code: String) -> HLSPlaybackError.Reason {
        switch code {
        case "TIMEOUT", "IO_UNSPECIFIED", "IO_NETWORK_CONNECTION_FAILED",
             "IO_NETWORK_CONNECTION_TIMEOUT", "LOAD_TIMEOUT":
            return .network
        case "IO_INVALID_HTTP_CONTENT_TYPE", "IO_BAD_HTTP_STATUS", "IO_FILE_NOT_FOUND",
             "IO_NO_PERMISSION", "IO_CLEARTEXT_NOT_PERMITTED",
             "IO_READ_POSITION_OUT_OF_RANGE", "PARSING_CONTAINER_MALFORMED",
             "PARSING_MANIFEST_MALFORMED", "PARSING_CONTAINER_UNSUPPORTED",
             "PARSING_MANIFEST_UNSUPPORTED":
            return .source
        case "DECODER_INIT_FAILED", "DECODER_QUERY_FAILED", "DECODING_FAILED",
             "DECODING_FORMAT_EXCEEDS_CAPABILITIES", "DECODING_FORMAT_UNSUPPORTED",
             "AUDIO_TRACK_INIT_FAILED", "AUDIO_TRACK_WRITE_FAILED":
            return .decoder
        default:
            return .other
        }
    }
}

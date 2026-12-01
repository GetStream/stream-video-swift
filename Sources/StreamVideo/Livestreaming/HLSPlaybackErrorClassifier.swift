//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Tells whether loading an HLS stream again can fix a playback error.
///
/// `AVPlayerItem.error` is often a generic `AVFoundationErrorDomain` error.
/// The cause sits in `NSUnderlyingErrorKey`, so the classifier checks the
/// whole chain. An error is not recoverable when one error in the chain is a
/// known terminal one. Any other error is recoverable, and the attempt cap of
/// the player bounds it.
///
/// The codes come from observed iOS 27 errors, and from the Bitmovin iOS
/// error code table. Apple documents no table for the HLS codes.
final class HLSPlaybackErrorClassifier {

    /// Terminal codes by domain. `NSOSStatusErrorDomain` carries the
    /// CoreMedia codes too, so both share one entry.
    private let terminal: [String: Set<Int>] = [
        NSURLErrorDomain: [
            -1000, // Malformed URL.
            -1002, // Unsupported URL: the body is not a playlist.
            -1013, // HTTP 401.
            -1102, // HTTP 403.
            -1202 // The certificate is not trusted.
        ],
        "CoreMediaErrorDomain": [
            -16190, // The playlist has no required tags.
            -16840, // HTTP 401.
            -12971, // The segment is not valid MPEG-2 TS.
            -12937, // Authentication error.
            -12848, // The `moov` atom cannot be parsed.
            -12847, // Unsupported media format.
            -12660, // HTTP 403.
            -12641 // Invalid URL in the playlist.
        ],
        "AVFoundationErrorDomain": [
            -11864, // The asset format is not supported.
            -11855, // The media data cannot be decoded.
            -11848, // The device cannot play the content.
            -11833, // No suitable decoder.
            -11829, // The file is corrupt.
            -11828, // The file format is not recognized.
            -11821 // The media fails to decode.
        ]
    ]

    /// Whether a new load of the same stream can succeed. A missing error
    /// is recoverable.
    func isRecoverable(_ error: Error?) -> Bool {
        !chain(of: error).contains(where: isTerminal)
    }

    /// The deepest error of the chain, which names the cause. Nil for a
    /// missing error.
    func innermost(of error: Error?) -> NSError? {
        chain(of: error).last
    }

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

    private func isTerminal(_ error: NSError) -> Bool {
        let domain = error.domain == "NSOSStatusErrorDomain"
            ? "CoreMediaErrorDomain"
            : error.domain
        return terminal[domain]?.contains(error.code) == true
    }
}

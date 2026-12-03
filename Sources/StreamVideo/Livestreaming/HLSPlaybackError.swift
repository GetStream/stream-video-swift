//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation

/// An error that stopped the HLS playback of a call.
/// ``CallState/hlsPlaybackError`` publishes it.
///
/// Branch on ``reason``. The ``code`` is for logs and support, and its values
/// can change between SDK versions.
///
/// The values follow the innermost error that the SDK knows.
/// `AVPlayerItem.error` is often a generic `AVFoundationErrorDomain` error,
/// and the cause sits in `NSUnderlyingErrorKey`. The error is immutable: the
/// inits set the values once.
public final class HLSPlaybackError: Equatable, Sendable {

    /// The kind of failure.
    public struct Reason: Equatable, Sendable {
        /// The playlist or a segment could not be loaded over the network.
        public static let network: Self = .init(rawValue: "network")
        /// The playlist or the segments are unavailable or invalid, for
        /// example an HTTP error status or a malformed playlist.
        public static let source: Self = .init(rawValue: "source")
        /// The device could not decode or play the media.
        public static let decoder: Self = .init(rawValue: "decoder")
        /// Any other failure.
        public static let other: Self = .init(rawValue: "other")

        /// The name of the reason.
        public let rawValue: String

        init(rawValue: String) {
            self.rawValue = rawValue
        }
    }

    /// What kind of failure stopped playback. It follows the code, like the
    /// Android SDK maps the codes of ExoPlayer. `LOAD_TIMEOUT` is our own
    /// code for a stream that did not load.
    public let reason: Reason

    /// The readable name of the error. It is the name that Android's
    /// ExoPlayer gives to the same failure, without the `ERROR_CODE_`
    /// prefix, for example `PARSING_MANIFEST_MALFORMED`. `UNSPECIFIED` is the
    /// name of an error that the SDK does not know.
    public let code: String

    /// The code of the innermost AVFoundation error, as
    /// `"<domain> <code>"`, up to 128 characters. It is `nil` for a failure
    /// that the SDK found itself.
    public let nativeCode: String?

    /// Whether loading the stream again cannot fix the error. One known
    /// terminal error in the chain makes it fatal. Any other error can
    /// recover, and the attempt cap of the player bounds it.
    let isFatal: Bool

    /// The error and the chain of its `NSUnderlyingErrorKey` errors.
    init(_ error: Error) {
        let codes = HLSPlaybackErrorCodes()
        var chain: [NSError] = []
        var current = error as NSError?
        while let nsError = current {
            chain.append(nsError)
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let entries = chain.map { codes.entry(forDomain: $0.domain, code: $0.code) }
        let code = entries.reversed().lazy.compactMap { $0?.name }.first ?? "UNSPECIFIED"
        self.code = code
        reason = codes.reason(for: code)
        nativeCode = chain.last.map { String("\($0.domain) \($0.code)".prefix(128)) }
        isFatal = entries.contains { $0?.isTerminal == true }
    }

    /// A failure that the SDK found itself, such as an empty playlist. It
    /// has no AVFoundation error, so it has no native code, and loading
    /// again is not ruled out.
    init(code: String) {
        self.code = code
        reason = HLSPlaybackErrorCodes().reason(for: code)
        nativeCode = nil
        isFatal = false
    }

    /// The error of the latest error log entry of the item. AVFoundation
    /// only logs the error of a load that hangs, for example on a playlist
    /// with an empty body, and the status of the item stays unknown.
    convenience init?(latestLogOf item: AVPlayerItem?) {
        guard let event = item?.errorLog()?.events.last else { return nil }
        self.init(NSError(domain: event.errorDomain, code: event.errorStatusCode))
    }

    public static func == (lhs: HLSPlaybackError, rhs: HLSPlaybackError) -> Bool {
        lhs.code == rhs.code
            && lhs.nativeCode == rhs.nativeCode
            && lhs.isFatal == rhs.isFatal
    }
}

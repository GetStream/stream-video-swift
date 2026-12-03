//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Tells why a master playlist can never play.
final class HLSPlaylistInspector: Sendable {

    private let session: URLSession

    /// - Parameter session: Fetches the playlist.
    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches the playlist.
    /// - Parameters:
    ///   - url: The URL of the playlist.
    ///   - timeout: How long the fetch can take.
    /// - Returns: A failure with the code `PARSING_MANIFEST_MALFORMED` when
    ///   the playlist is empty or is not a playlist. Nil for any other
    ///   result, so the caller loads the stream again.
    func inspectPlaylist(at url: URL, timeout: TimeInterval) async -> HLSPlaybackError? {
        // A cancelled fetch throws too.
        guard
            let (data, response) = try? await session.data(
                for: URLRequest(url: url, timeoutInterval: timeout)
            ),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        guard !data.isEmpty, data.starts(with: Data("#EXTM3U".utf8)) else {
            return HLSPlaybackError(code: "PARSING_MANIFEST_MALFORMED")
        }
        return nil
    }
}

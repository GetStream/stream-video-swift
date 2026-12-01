//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Tells why a master playlist can never play.
final class HLSPlaylistInspector: @unchecked Sendable {

    private let session: URLSession

    /// - Parameter session: Fetches the playlist.
    init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches the playlist.
    /// - Returns: A failure with the code `PARSING_MANIFEST_MALFORMED` when
    ///   the playlist is empty or is not a playlist. Nil for any other
    ///   result, so the caller loads the stream again.
    func failure(for url: URL) async -> HLSPlaybackError? {
        // A cancelled fetch throws too.
        guard
            let (data, response) = try? await session.data(
                for: URLRequest(url: url, timeoutInterval: 5)
            ),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        guard !data.isEmpty, data.starts(with: Data("#EXTM3U".utf8)) else {
            return HLSPlaybackError(code: "PARSING_MANIFEST_MALFORMED")
        }
        return nil
    }
}

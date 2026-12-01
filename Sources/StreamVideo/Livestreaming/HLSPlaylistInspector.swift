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
    /// - Returns: A code when the playlist is empty or is not a playlist.
    ///   Nil for any other result, so the caller loads the stream again.
    func code(for url: URL) async -> String? {
        // A cancelled fetch throws too.
        guard
            let (data, response) = try? await session.data(
                for: URLRequest(url: url, timeoutInterval: 5)
            ),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        if data.isEmpty { return "empty_playlist" }
        return data.starts(with: Data("#EXTM3U".utf8)) ? nil : "playlist_parse"
    }
}

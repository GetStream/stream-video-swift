//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// What the HLS player of a call is doing. ``CallState/hlsPlaybackState``
/// publishes it.
///
/// - Important: This API is in beta, like ``PlaybackType``.
public enum HLSPlaybackState: Equatable, Sendable {
    /// The player loads the stream, before the first play.
    case loading
    /// The stream plays.
    case playing
    /// The player waits for data, after it played.
    case buffering
    /// The player seeks to the live edge.
    case seeking
    /// The player is paused.
    case paused
    /// The stream played to its end.
    case ended
}

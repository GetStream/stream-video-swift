//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// What the HLS player of a call is doing. ``CallState/hlsPlaybackState``
/// publishes it.
public struct HLSPlaybackState: Equatable, Sendable {
    /// The player loads the stream, before the first play.
    public static let loading: Self = .init(rawValue: "loading")
    /// The stream plays.
    public static let playing: Self = .init(rawValue: "playing")
    /// The player waits for data, after it played.
    public static let buffering: Self = .init(rawValue: "buffering")
    /// The player seeks to the live edge.
    public static let seeking: Self = .init(rawValue: "seeking")
    /// The player is paused.
    public static let paused: Self = .init(rawValue: "paused")
    /// The stream played to its end.
    public static let ended: Self = .init(rawValue: "ended")

    /// The name of the state.
    public let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

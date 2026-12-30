//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class PlaybackResponseReason: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let aboveMax = PlaybackResponseReason(rawValue: "above_max")
    public static let hint = PlaybackResponseReason(rawValue: "hint")
    public static let percentage = PlaybackResponseReason(rawValue: "percentage")
    public static let platformCapacity = PlaybackResponseReason(rawValue: "platform_capacity")
}

public final class PlaybackResponseType: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let hls = PlaybackResponseType(rawValue: "hls")
}

/// How the client should play the call when it is not given SFU credentials
public final class PlaybackResponse: Sendable, Decodable {
    /// URL of the HLS playlist to play
    public let playlistUrl: String
    /// Why this mode was chosen. One of: percentage, hint, above_max, platform_capacity
    public let reason: PlaybackResponseReason
    /// Token to send as stats_token on HLS stats reports for this call session
    public let statsToken: String?
    /// Playback mode. One of: hls
    public let type: PlaybackResponseType

    public init(playlistUrl: String, reason: PlaybackResponseReason, statsToken: String? = nil, type: PlaybackResponseType) {
        self.playlistUrl = playlistUrl
        self.reason = reason
        self.statsToken = statsToken
        self.type = type
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.playlistUrl = try container.decode(String.self, forKey: .playlistUrl)
        self.reason = try container.decode(PlaybackResponseReason.self, forKey: .reason)
        self.statsToken = try container.decodeIfPresent(String.self, forKey: .statsToken)
        self.type = try container.decode(PlaybackResponseType.self, forKey: .type)
    }
}

extension PlaybackResponse: Hashable {
    public static func == (lhs: PlaybackResponse, rhs: PlaybackResponse) -> Bool {
        lhs.playlistUrl == rhs.playlistUrl &&
            lhs.reason == rhs.reason &&
            lhs.statsToken == rhs.statsToken &&
            lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(playlistUrl)
        hasher.combine(reason)
        hasher.combine(statsToken)
        hasher.combine(type)
    }
}

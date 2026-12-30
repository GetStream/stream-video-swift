//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

/// HLSSettings is the payload for HLS settings
public final class HLSSettingsResponse: Sendable, Decodable {
    public let autoOn: Bool
    public let enabled: Bool
    /// Whether HLS is the live version of the composite recording: it renders with the recording's layout and starts and stops with the recording
    public let followRecording: Bool?
    public let qualityTracks: [String]

    public init(autoOn: Bool, enabled: Bool, followRecording: Bool? = nil, qualityTracks: [String]) {
        self.autoOn = autoOn
        self.enabled = enabled
        self.followRecording = followRecording
        self.qualityTracks = qualityTracks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.autoOn = try container.decode(Bool.self, forKey: .autoOn)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        self.followRecording = try container.decodeIfPresent(Bool.self, forKey: .followRecording)
        self.qualityTracks = try container.decode([String].self, forKey: .qualityTracks)
    }
}

extension HLSSettingsResponse: Hashable {
    public static func == (lhs: HLSSettingsResponse, rhs: HLSSettingsResponse) -> Bool {
        lhs.autoOn == rhs.autoOn &&
            lhs.enabled == rhs.enabled &&
            lhs.followRecording == rhs.followRecording &&
            lhs.qualityTracks == rhs.qualityTracks
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(autoOn)
        hasher.combine(enabled)
        hasher.combine(followRecording)
        hasher.combine(qualityTracks)
    }
}

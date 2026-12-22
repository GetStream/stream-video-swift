//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class HLSSettingsRequest: Sendable, Encodable, JSONEncodable {
    /// Whether HLS broadcasting should start automatically
    public let autoOn: Bool?
    /// Whether HLS broadcasting is enabled
    public let enabled: Bool?
    /// Whether HLS is the live version of the composite recording. When true, HLS renders with the recording's layout, starts and stops with the recording (also in backstage: a stop live that keeps the recording running keeps HLS running too), and cannot be started or stopped on its own. Requires auto_on false, broadcasting and HLS enabled, a video recording that is not disabled, and the highest quality track matching the recording quality
    public let followRecording: Bool?
    /// Quality tracks for HLS. One of: 360p, 480p, 720p, 1080p, 1440p, portrait-360x640, portrait-480x854, portrait-720x1280, portrait-1080x1920, portrait-1440x2560
    public let qualityTracks: [String]

    public init(autoOn: Bool? = nil, enabled: Bool? = nil, followRecording: Bool? = nil, qualityTracks: [String]) {
        self.autoOn = autoOn
        self.enabled = enabled
        self.followRecording = followRecording
        self.qualityTracks = qualityTracks
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(autoOn, forKey: .autoOn)
        try container.encodeIfPresent(enabled, forKey: .enabled)
        try container.encodeIfPresent(followRecording, forKey: .followRecording)
        try container.encode(qualityTracks, forKey: .qualityTracks)
    }
}

extension HLSSettingsRequest: Hashable {
    public static func == (lhs: HLSSettingsRequest, rhs: HLSSettingsRequest) -> Bool {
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

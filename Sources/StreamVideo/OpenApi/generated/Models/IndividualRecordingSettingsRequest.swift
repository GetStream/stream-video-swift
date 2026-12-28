//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class IndividualRecordingSettingsRequestMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let autoOn = IndividualRecordingSettingsRequestMode(rawValue: "auto-on")
    public static let available = IndividualRecordingSettingsRequestMode(rawValue: "available")
    public static let disabled = IndividualRecordingSettingsRequestMode(rawValue: "disabled")
}

public final class IndividualRecordingSettingsRequest: Sendable, Encodable, JSONEncodable {
    /// Recording mode. One of: available, disabled, auto-on
    public let mode: IndividualRecordingSettingsRequestMode
    /// Output types to include: audio_only, video_only, audio_video, screenshare_audio_only, screenshare_video_only, screenshare_audio_video
    public let outputTypes: [String]?

    public init(mode: IndividualRecordingSettingsRequestMode, outputTypes: [String]? = nil) {
        self.mode = mode
        self.outputTypes = outputTypes
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encode(mode, forKey: .mode)
        try container.encodeIfPresent(outputTypes, forKey: .outputTypes)
    }
}

extension IndividualRecordingSettingsRequest: Hashable {
    public static func == (lhs: IndividualRecordingSettingsRequest, rhs: IndividualRecordingSettingsRequest) -> Bool {
        lhs.mode == rhs.mode &&
            lhs.outputTypes == rhs.outputTypes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mode)
        hasher.combine(outputTypes)
    }
}

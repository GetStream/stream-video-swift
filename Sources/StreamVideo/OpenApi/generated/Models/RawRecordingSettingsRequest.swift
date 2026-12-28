//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class RawRecordingSettingsRequestMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let autoOn = RawRecordingSettingsRequestMode(rawValue: "auto-on")
    public static let available = RawRecordingSettingsRequestMode(rawValue: "available")
    public static let disabled = RawRecordingSettingsRequestMode(rawValue: "disabled")
}

public final class RawRecordingSettingsRequest: Sendable, Encodable, JSONEncodable {
    /// If true, only audio tracks will be recorded
    public let audioOnly: Bool?
    /// Recording mode. One of: available, disabled, auto-on
    public let mode: RawRecordingSettingsRequestMode

    public init(audioOnly: Bool? = nil, mode: RawRecordingSettingsRequestMode) {
        self.audioOnly = audioOnly
        self.mode = mode
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(audioOnly, forKey: .audioOnly)
        try container.encode(mode, forKey: .mode)
    }
}

extension RawRecordingSettingsRequest: Hashable {
    public static func == (lhs: RawRecordingSettingsRequest, rhs: RawRecordingSettingsRequest) -> Bool {
        lhs.audioOnly == rhs.audioOnly &&
            lhs.mode == rhs.mode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(audioOnly)
        hasher.combine(mode)
    }
}

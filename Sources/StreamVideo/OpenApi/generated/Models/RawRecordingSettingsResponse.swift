//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class RawRecordingSettingsResponseMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let autoOn = RawRecordingSettingsResponseMode(rawValue: "auto-on")
    public static let available = RawRecordingSettingsResponseMode(rawValue: "available")
    public static let disabled = RawRecordingSettingsResponseMode(rawValue: "disabled")
}

public final class RawRecordingSettingsResponse: Sendable, Decodable {
    public let audioOnly: Bool?
    public let mode: RawRecordingSettingsResponseMode

    public init(audioOnly: Bool? = nil, mode: RawRecordingSettingsResponseMode) {
        self.audioOnly = audioOnly
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.audioOnly = try container.decodeIfPresent(Bool.self, forKey: .audioOnly)
        self.mode = try container.decode(RawRecordingSettingsResponseMode.self, forKey: .mode)
    }
}

extension RawRecordingSettingsResponse: Hashable {
    public static func == (lhs: RawRecordingSettingsResponse, rhs: RawRecordingSettingsResponse) -> Bool {
        lhs.audioOnly == rhs.audioOnly &&
            lhs.mode == rhs.mode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(audioOnly)
        hasher.combine(mode)
    }
}

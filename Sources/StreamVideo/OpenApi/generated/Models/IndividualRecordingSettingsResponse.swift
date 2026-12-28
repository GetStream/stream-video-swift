//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class IndividualRecordingSettingsResponseMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let autoOn = IndividualRecordingSettingsResponseMode(rawValue: "auto-on")
    public static let available = IndividualRecordingSettingsResponseMode(rawValue: "available")
    public static let disabled = IndividualRecordingSettingsResponseMode(rawValue: "disabled")
}

public final class IndividualRecordingSettingsResponse: Sendable, Decodable {
    public let mode: IndividualRecordingSettingsResponseMode
    public let outputTypes: [String]?

    public init(mode: IndividualRecordingSettingsResponseMode, outputTypes: [String]? = nil) {
        self.mode = mode
        self.outputTypes = outputTypes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.mode = try container.decode(IndividualRecordingSettingsResponseMode.self, forKey: .mode)
        self.outputTypes = try container.decodeIfPresent([String].self, forKey: .outputTypes)
    }
}

extension IndividualRecordingSettingsResponse: Hashable {
    public static func == (lhs: IndividualRecordingSettingsResponse, rhs: IndividualRecordingSettingsResponse) -> Bool {
        lhs.mode == rhs.mode &&
            lhs.outputTypes == rhs.outputTypes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mode)
        hasher.combine(outputTypes)
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class LifecycleSettingsResponseMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let reusable = LifecycleSettingsResponseMode(rawValue: "reusable")
    public static let singleUse = LifecycleSettingsResponseMode(rawValue: "single_use")
}

/// LifecycleSettings is the payload for call lifecycle settings
public final class LifecycleSettingsResponse: Sendable, Decodable {
    /// Call lifecycle mode. One of: reusable, single_use. A single_use call cannot be reused once it has ended; the server ends it when its ring settles without an answer: when the caller cancels the ring, or when the ring times out on the server (missed_call_timeout_ms) without anyone accepting or joining. Fixed at call creation
    public let mode: LifecycleSettingsResponseMode

    public init(mode: LifecycleSettingsResponseMode) {
        self.mode = mode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.mode = try container.decode(LifecycleSettingsResponseMode.self, forKey: .mode)
    }
}

extension LifecycleSettingsResponse: Hashable {
    public static func == (lhs: LifecycleSettingsResponse, rhs: LifecycleSettingsResponse) -> Bool {
        lhs.mode == rhs.mode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mode)
    }
}

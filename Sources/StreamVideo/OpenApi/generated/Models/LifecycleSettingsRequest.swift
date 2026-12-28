//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class LifecycleSettingsRequestMode: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let reusable = LifecycleSettingsRequestMode(rawValue: "reusable")
    public static let singleUse = LifecycleSettingsRequestMode(rawValue: "single_use")
}

public final class LifecycleSettingsRequest: Sendable, Encodable, JSONEncodable {
    /// Call lifecycle mode. One of: reusable, single_use. A single_use call cannot be reused once it has ended; the server ends it when its ring settles without an answer: when the caller cancels the ring, or when the ring times out on the server (missed_call_timeout_ms) without anyone accepting or joining. Fixed at call creation
    public let mode: LifecycleSettingsRequestMode?

    public init(mode: LifecycleSettingsRequestMode? = nil) {
        self.mode = mode
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(mode, forKey: .mode)
    }
}

extension LifecycleSettingsRequest: Hashable {
    public static func == (lhs: LifecycleSettingsRequest, rhs: LifecycleSettingsRequest) -> Bool {
        lhs.mode == rhs.mode
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(mode)
    }
}

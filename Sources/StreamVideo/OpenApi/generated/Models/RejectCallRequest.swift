//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class RejectCallRequest: Sendable, Encodable, JSONEncodable {
    /// Reason for rejecting the call
    public let reason: String?
    /// The ring this rejection answers
    public let ringId: String?

    public init(reason: String? = nil, ringId: String? = nil) {
        self.reason = reason
        self.ringId = ringId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encodeIfPresent(ringId, forKey: .ringId)
    }
}

extension RejectCallRequest: Hashable {
    public static func == (lhs: RejectCallRequest, rhs: RejectCallRequest) -> Bool {
        lhs.reason == rhs.reason &&
            lhs.ringId == rhs.ringId
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(reason)
        hasher.combine(ringId)
    }
}

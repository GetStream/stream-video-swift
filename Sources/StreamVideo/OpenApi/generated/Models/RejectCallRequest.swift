//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class RejectCallRequest: Sendable, Encodable, JSONEncodable {
    /// Reason for rejecting the call
    public let reason: String?
    /// The ring this reject answers, from the ring_id of the call.ring event or of the ring, get-or-create or join response. When it names no pending ring of the call that rang the user, the newest such ring is rejected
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

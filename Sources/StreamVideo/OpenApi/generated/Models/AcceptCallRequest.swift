//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

/// AcceptCallRequest is the payload for accepting a call.
public final class AcceptCallRequest: Sendable, Encodable, JSONEncodable {
    /// The ring this accept answers, from the ring_id of the call.ring event or of the ring, get-or-create or join response. When it names no pending ring of the call that rang the user, the newest such ring is accepted
    public let ringId: String?

    public init(ringId: String? = nil) {
        self.ringId = ringId
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(ringId, forKey: .ringId)
    }
}

extension AcceptCallRequest: Hashable {
    public static func == (lhs: AcceptCallRequest, rhs: AcceptCallRequest) -> Bool {
        lhs.ringId == rhs.ringId
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ringId)
    }
}

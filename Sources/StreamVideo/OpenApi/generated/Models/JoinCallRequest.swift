//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class JoinCallRequest: Sendable, Encodable, JSONEncodable {
    
    public enum JoinCallRequestPrefer: String, Sendable, Codable, CaseIterable {
        case hls
        case unknown = "_unknown"

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let decodedValue = try? container.decode(String.self),
               let value = Self(rawValue: decodedValue) {
                self = value
            } else {
                self = .unknown
            }
        }
    }

    /// if true the call will be created if it doesn't exist
    public let create: Bool?
    /// CallRequest is the payload for creating a call.
    public let data: CallRequest?
    /// the encryption mode the client intends to use for this join; the join is rejected if it does not match the call's encryption configuration
    public let e2ee: Bool?
    /// if true, the participant will be marked as publsihing to large audience
    public let hintHighScaleLivestreamPublisher: Bool?
    public let location: String
    public let membersLimit: Int?
    /// If the participant is migrating from another SFU, then this is the ID of the previous SFU
    public let migratingFrom: String?
    /// List of SFU IDs to exclude when picking a new SFU for the participant
    public let migratingFromList: [String]?
    public let notify: Bool?
    /// Playback modes other than WebRTC that the client can play. One of: hls. When empty, the response always contains SFU credentials
    public let playbackCapabilities: [String]?
    /// Playback mode the client prefers for this join, e.g. after a failed WebRTC join. One of: hls. Only honoured when listed in playback_capabilities and the call has a live HLS broadcast
    public let prefer: JoinCallRequestPrefer?
    /// if true and the call is created, the notification will include ring=true
    public let ring: Bool?
    /// The ring this join answers, from the ring_id of the call.ring event or of the ring, get-or-create or join response. Recorded against that ring; ignored when it names no ring of this call that rang the user
    public let ringId: String?
    /// SDK session ID for this call, the same value the SDK sends for its WebRTC sessions and HLS stats reports
    public let unifiedSessionId: String?
    public let video: Bool?

    public init(
        create: Bool? = nil,
        data: CallRequest? = nil,
        e2ee: Bool? = nil,
        hintHighScaleLivestreamPublisher: Bool? = nil,
        location: String,
        membersLimit: Int? = nil,
        migratingFrom: String? = nil,
        migratingFromList: [String]? = nil,
        notify: Bool? = nil,
        playbackCapabilities: [String]? = nil,
        prefer: JoinCallRequestPrefer? = nil,
        ring: Bool? = nil,
        ringId: String? = nil,
        unifiedSessionId: String? = nil,
        video: Bool? = nil
    ) {
        self.create = create
        self.data = data
        self.e2ee = e2ee
        self.hintHighScaleLivestreamPublisher = hintHighScaleLivestreamPublisher
        self.location = location
        self.membersLimit = membersLimit
        self.migratingFrom = migratingFrom
        self.migratingFromList = migratingFromList
        self.notify = notify
        self.playbackCapabilities = playbackCapabilities
        self.prefer = prefer
        self.ring = ring
        self.ringId = ringId
        self.unifiedSessionId = unifiedSessionId
        self.video = video
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: StringCodingKey.self)
        try container.encodeIfPresent(create, forKey: .create)
        try container.encodeIfPresent(data, forKey: .data)
        try container.encodeIfPresent(e2ee, forKey: .e2ee)
        try container.encodeIfPresent(hintHighScaleLivestreamPublisher, forKey: .hintHighScaleLivestreamPublisher)
        try container.encode(location, forKey: .location)
        try container.encodeIfPresent(membersLimit, forKey: .membersLimit)
        try container.encodeIfPresent(migratingFrom, forKey: .migratingFrom)
        try container.encodeIfPresent(migratingFromList, forKey: .migratingFromList)
        try container.encodeIfPresent(notify, forKey: .notify)
        try container.encodeIfPresent(playbackCapabilities, forKey: .playbackCapabilities)
        try container.encodeIfPresent(prefer, forKey: .prefer)
        try container.encodeIfPresent(ring, forKey: .ring)
        try container.encodeIfPresent(ringId, forKey: .ringId)
        try container.encodeIfPresent(unifiedSessionId, forKey: .unifiedSessionId)
        try container.encodeIfPresent(video, forKey: .video)
    }
}

extension JoinCallRequest: Hashable {
    public static func == (lhs: JoinCallRequest, rhs: JoinCallRequest) -> Bool {
        lhs.create == rhs.create &&
            lhs.data == rhs.data &&
            lhs.e2ee == rhs.e2ee &&
            lhs.hintHighScaleLivestreamPublisher == rhs.hintHighScaleLivestreamPublisher &&
            lhs.location == rhs.location &&
            lhs.membersLimit == rhs.membersLimit &&
            lhs.migratingFrom == rhs.migratingFrom &&
            lhs.migratingFromList == rhs.migratingFromList &&
            lhs.notify == rhs.notify &&
            lhs.playbackCapabilities == rhs.playbackCapabilities &&
            lhs.prefer == rhs.prefer &&
            lhs.ring == rhs.ring &&
            lhs.ringId == rhs.ringId &&
            lhs.unifiedSessionId == rhs.unifiedSessionId &&
            lhs.video == rhs.video
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(create)
        hasher.combine(data)
        hasher.combine(e2ee)
        hasher.combine(hintHighScaleLivestreamPublisher)
        hasher.combine(location)
        hasher.combine(membersLimit)
        hasher.combine(migratingFrom)
        hasher.combine(migratingFromList)
        hasher.combine(notify)
        hasher.combine(playbackCapabilities)
        hasher.combine(prefer)
        hasher.combine(ring)
        hasher.combine(ringId)
        hasher.combine(unifiedSessionId)
        hasher.combine(video)
    }
}

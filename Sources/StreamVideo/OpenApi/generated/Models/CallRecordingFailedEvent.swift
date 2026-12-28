//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

public final class CallRecordingFailedEventRecordingType: RawRepresentable, Codable, CustomStringConvertible, Hashable, Sendable {
    public let rawValue: String

    public var description: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static let composite = CallRecordingFailedEventRecordingType(rawValue: "composite")
    public static let individual = CallRecordingFailedEventRecordingType(rawValue: "individual")
    public static let raw = CallRecordingFailedEventRecordingType(rawValue: "raw")
}

/// This event is sent when call recording has failed
public final class CallRecordingFailedEvent: Sendable, Event, Decodable, WSCallEvent {
    public let callCid: String
    public let createdAt: Date
    public let egressId: String
    /// The type of recording
    public let recordingType: CallRecordingFailedEventRecordingType
    /// The type of event: "call.recording_failed" in this case
    public let type: String

    public init(
        callCid: String,
        createdAt: Date,
        egressId: String,
        recordingType: CallRecordingFailedEventRecordingType,
        type: String = "call.recording_failed"
    ) {
        self.callCid = callCid
        self.createdAt = createdAt
        self.egressId = egressId
        self.recordingType = recordingType
        self.type = type
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: StringCodingKey.self)
        self.callCid = try container.decode(String.self, forKey: .callCid)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.egressId = try container.decode(String.self, forKey: .egressId)
        self.recordingType = try container.decode(CallRecordingFailedEventRecordingType.self, forKey: .recordingType)
        self.type = try container.decode(String.self, forKey: .type)
    }
}

extension CallRecordingFailedEvent: Hashable {
    public static func == (lhs: CallRecordingFailedEvent, rhs: CallRecordingFailedEvent) -> Bool {
        lhs.callCid == rhs.callCid &&
            lhs.createdAt == rhs.createdAt &&
            lhs.egressId == rhs.egressId &&
            lhs.recordingType == rhs.recordingType &&
            lhs.type == rhs.type
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(callCid)
        hasher.combine(createdAt)
        hasher.combine(egressId)
        hasher.combine(recordingType)
        hasher.combine(type)
    }
}

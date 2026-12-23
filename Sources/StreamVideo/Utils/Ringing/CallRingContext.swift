//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// Tracks the newest ring of a call, so that accept, reject and join
/// can name the ring they answer.
@MainActor
final class CallRingContext {

    /// The `ring_id` to send back, or `nil` when it is not known.
    private(set) var ringId: String?

    nonisolated init() {}

    /// Stores the id of a `call.ring` event or VoIP push. A ring without
    /// an id clears the id, because an older ring's id is not safe to send.
    func didReceiveRing(ringId: String?) { self.ringId = ringId }

    /// Stores the id of a ring, get-or-create or join response. A
    /// response without an id did not ring, so the current id stays.
    func didReceiveResponse(ringId: String?) {
        guard let ringId else { return }
        self.ringId = ringId
    }

    /// Clears the id when the event ends the ring for the current user.
    /// A reject by the call creator cancels the ring. In a group call,
    /// other members can miss or reject it while the id is still needed.
    func didReceiveEvent(_ event: VideoEvent, currentUserId: String) {
        switch event {
        case .typeCallEndedEvent, .typeCallDeletedEvent:
            reset()
        case let .typeCallMissedEvent(event)
            where event.members.contains { $0.userId == currentUserId }:
            reset()
        case let .typeCallRejectedEvent(event)
            where event.user.id == currentUserId
            || event.user.id == event.call.createdBy.id:
            reset()
        default:
            break
        }
    }

    /// Clears the id on leave or when the ring ends.
    func reset() { ringId = nil }
}

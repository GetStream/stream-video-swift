//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

extension CallKitService {
    /// The calls that the service tracks, keyed by CallKit UUID. Thread safe.
    ///
    /// The registry has a lock and is not in the store state.
    /// The push adapter calls `reportIncomingCall` on its PushKit queue.
    /// `buildCallUpdate` must find or insert the cid entry in one locked
    /// step, before CallKit gets the report and before `reportIncomingCall`
    /// returns. This keeps one UUID for duplicate pushes.
    /// A store write is asynchronous.
    final class CallRegistry: Sequence, @unchecked Sendable {
        private let queue = UnfairQueue()
        private var storage: [UUID: CallEntry] = [:]

        /// The tracked call at the UUID. Setting `nil` removes the call.
        subscript(uuid: UUID) -> CallEntry? {
            get { queue.sync { storage[uuid] } }
            set { queue.sync { storage[uuid] = newValue } }
        }

        /// The number of tracked calls.
        var count: Int { queue.sync { storage.count } }

        /// Returns the cid's entry, or inserts `newEntry`, in one locked step.
        func entry(
            for cid: String,
            orInsert newEntry: CallEntry
        ) -> CallEntry {
            queue.sync {
                for entry in storage.values where entry.call.cId == cid {
                    return entry
                }
                storage[newEntry.callUUID] = newEntry
                return newEntry
            }
        }

        /// Iterates a snapshot of the tracked calls, taken under the lock.
        func makeIterator() -> IndexingIterator<[CallEntry]> {
            queue.sync { Array(storage.values) }.makeIterator()
        }
    }
}

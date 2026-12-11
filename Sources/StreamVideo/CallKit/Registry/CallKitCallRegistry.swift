//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

/// Owns the per-call state of ``CallKitService``.
///
/// Per-call values change between synchronous, observable steps, so they have
/// one synchronous owner. Every access to a ``Registration`` field goes
/// through the registry and runs inside its lock, except the active call UUID.
final class CallKitCallRegistry: @unchecked Sendable {

    /// The state of one call.
    final class Registration: @unchecked Sendable {
        let call: Call
        let callUUID: UUID
        fileprivate var createdBy: User?
        fileprivate var hasBeenAnswered = false
        fileprivate var ringingTimedOut = false
        fileprivate var isEndedElsewhere = false
        fileprivate var leaveReason: String?
        fileprivate var leaveInitiator: Call.LeaveInitiator = .callkit

        fileprivate init(call: Call, callUUID: UUID) {
            self.call = call
            self.callUUID = callUUID
        }
    }

    private var storage: [UUID: Registration] = [:]
    private let storageAccessQueue = UnfairQueue()

    /// The number of registrations.
    var count: Int { storageAccessQueue.sync { storage.count } }

    /// The UUID of the call that was answered last.
    ///
    /// The registry never clears it. It is kept unsynchronized on purpose to
    /// preserve the behaviour of the service: ``forEachWhileLocked(_:)`` runs
    /// callbacks while the lock is held, and a replaceable UUID factory that
    /// reads this value from there must not deadlock.
    var activeCallUUID: UUID?

    /// Registers a call, or finds the one that is already registered for the
    /// cid.
    ///
    /// A registration at an occupied UUID is replaced.
    /// - Returns: The UUID of the registration that matches the cid, or
    ///   `callUUID`.
    func register(cid: String, callUUID: UUID, call: Call) -> UUID {
        storageAccessQueue.sync {
            if let existing = storage.values.first(where: { $0.call.cId == cid }) {
                return existing.callUUID
            }
            storage[callUUID] = Registration(call: call, callUUID: callUUID)
            return callUUID
        }
    }

    func registration(for callUUID: UUID) -> Registration? {
        storageAccessQueue.sync { storage[callUUID] }
    }

    func registration(forCid cid: String) -> Registration? {
        storageAccessQueue.sync { storage.first { $0.value.call.cId == cid }?.value }
    }

    /// Marks the registration as answered, even if it was removed.
    func markAnswered(_ registration: Registration) {
        storageAccessQueue.sync { registration.hasBeenAnswered = true }
    }

    func isAnswered(_ registration: Registration) -> Bool {
        storageAccessQueue.sync { registration.hasBeenAnswered }
    }

    func createdBy(of registration: Registration) -> User? {
        storageAccessQueue.sync { registration.createdBy }
    }

    func setCreatedBy(_ user: User, for registration: Registration) {
        storageAccessQueue.sync { registration.createdBy = user }
    }

    /// Marks the call of the cid as ended, unless a cause was already stored.
    ///
    /// - Returns: The registration and whether this call stored the cause, or
    ///   `nil` when no call matches the cid.
    func markEnded(
        cid: String,
        ringingTimedOut: Bool,
        leaveReason: String?
    ) -> (registration: Registration, isFirst: Bool)? {
        storageAccessQueue.sync {
            guard
                let registration = storage.first(where: { $0.value.call.cId == cid })?.value
            else {
                return nil
            }

            guard !hasEndCause(registration) else {
                return (registration, false)
            }

            storeEndCause(
                in: registration,
                ringingTimedOut: ringingTimedOut,
                leaveReason: leaveReason
            )
            return (registration, true)
        }
    }

    /// Whether a cause was already stored. Call it while holding the lock.
    private func hasEndCause(_ registration: Registration) -> Bool {
        registration.leaveReason != nil
            || registration.isEndedElsewhere
            || registration.ringingTimedOut
    }

    /// Stores the cause. Call it while holding the lock.
    private func storeEndCause(
        in registration: Registration,
        ringingTimedOut: Bool,
        leaveReason: String?
    ) {
        if ringingTimedOut {
            registration.ringingTimedOut = true
        } else {
            registration.isEndedElsewhere = true
        }

        if let leaveReason {
            registration.leaveReason = leaveReason
        }
        switch leaveReason {
        case StreamRejectionReasonProvider.HandledCallReason.callEventReceived.rawValue:
            registration.leaveInitiator = .remoteEvent
        case StreamRejectionReasonProvider.HandledCallReason.autoLeave.rawValue:
            registration.leaveInitiator = .app
        default:
            break
        }

        storage[registration.callUUID] = registration
    }

    func leaveInitiator(of registration: Registration) -> Call.LeaveInitiator {
        storageAccessQueue.sync { registration.leaveInitiator }
    }

    func leaveReason(of registration: Registration) -> String? {
        storageAccessQueue.sync { registration.leaveReason }
    }

    func ringingTimedOut(of registration: Registration) -> Bool {
        storageAccessQueue.sync { registration.ringingTimedOut }
    }

    func isEndedElsewhere(of registration: Registration) -> Bool {
        storageAccessQueue.sync { registration.isEndedElsewhere }
    }

    /// Removes the registration. It does not clear ``activeCallUUID``.
    func remove(_ callUUID: UUID) {
        storageAccessQueue.sync { storage[callUUID] = nil }
    }

    /// Calls `body` for each registration while the lock is held.
    ///
    /// The body must not call the registry.
    func forEachWhileLocked(_ body: (Registration) -> Void) {
        storageAccessQueue.sync { storage.values.forEach(body) }
    }
}

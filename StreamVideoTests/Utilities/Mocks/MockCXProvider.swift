//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore

final class MockCXProvider: CXProvider {
    enum Invocation {
        case reportNewIncomingCall(uuid: UUID, update: CXCallUpdate, completion: (Error?) -> Void)
        case reportCall(uuid: UUID, endedAt: Date?, reason: CXCallEndedReason)
    }

    private let queue = UnfairQueue()
    private var _invocations: [Invocation] = []
    /// Recorded from several queues, so reads and writes are locked.
    var invocations: [Invocation] { queue.sync { _invocations } }
    var reportNewIncomingCallError: Error?
    /// Runs inside `reportNewIncomingCall`, before the completion.
    var onReportNewIncomingCall: (() -> Void)?

    convenience init() {
        self.init(configuration: .init(localizedName: "test"))
    }

    override func reportNewIncomingCall(
        with UUID: UUID,
        update: CXCallUpdate,
        completion: @escaping (Error?) -> Void
    ) {
        queue.sync {
            _invocations.append(
                .reportNewIncomingCall(
                    uuid: UUID,
                    update: update,
                    completion: completion
                )
            )
        }
        onReportNewIncomingCall?()
        completion(reportNewIncomingCallError)
    }

    override func reportCall(
        with UUID: UUID,
        endedAt dateEnded: Date?,
        reason endedReason: CXCallEndedReason
    ) {
        queue.sync {
            _invocations.append(
                .reportCall(
                    uuid: UUID,
                    endedAt: dateEnded,
                    reason: endedReason
                )
            )
        }
    }

    func reset() {
        queue.sync { _invocations = [] }
    }
}

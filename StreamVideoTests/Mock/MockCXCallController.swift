//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation
import StreamCore

#if compiler(>=6.0)
extension CXAction: @retroactive @unchecked Sendable {}
#else
extension CXAction: @unchecked Sendable {}
#endif

final class MockCXCallController: CXCallController, @unchecked Sendable {
    private let access = UnfairQueue()
    private var actions: [CXAction] = []
    private var lastRequest: (CXTransaction, (Error?) -> Void)?

    var requestWasCalledWith: (CXTransaction, (Error?) -> Void)? {
        access.sync { lastRequest }
    }

    var requestedActions: [CXAction] {
        access.sync { actions }
    }

    func reset() {
        access.sync {
            lastRequest = nil
            actions = []
        }
    }

    override func request(
        _ transaction: CXTransaction,
        completion: @escaping ((any Error)?) -> Void
    ) {
        access.sync {
            actions.append(contentsOf: transaction.actions)
            lastRequest = (transaction, completion)
        }
    }

    override func requestTransaction(with action: CXAction) async throws {
        access.sync {
            actions.append(action)
            lastRequest = (.init(action: action), { _ in })
        }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
import StreamCore
@testable import StreamVideo

/// Records the names of the events a ``CallKitService`` publishes, starting
/// with the current one. Events can arrive from any thread.
final class CallKitEventRecorder: @unchecked Sendable {

    private let queue = UnfairQueue()
    private var storage: [String] = []
    private var cancellable: AnyCancellable?

    var names: [String] { queue.sync { storage } }

    init(_ subject: CurrentValueSubject<CallKitService.Event, Never>) {
        cancellable = subject.sink { [weak self] event in
            guard let self else { return }
            queue.sync { self.storage.append(event.name) }
        }
    }
}

private extension CallKitService.Event {
    var name: String {
        switch self {
        case .idle: return "idle"
        case .accept: return "accept"
        case .joining: return "joining"
        case .joined: return "joined"
        case .reject: return "reject"
        }
    }
}

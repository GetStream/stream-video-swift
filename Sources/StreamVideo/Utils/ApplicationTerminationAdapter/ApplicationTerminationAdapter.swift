//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Publishes an event when the system is about to terminate the app.
///
/// The event reaches subscribers synchronously on the thread that posts the
/// notification, which is the main thread. The system stops the process soon
/// after the notification handlers return.
///
/// Each event carries a closure that adds work. A subscriber must call it
/// synchronously in its sink. The adapter blocks the posting thread until all
/// added work ends. It runs the work one piece after another, and it cancels
/// each piece after 0.5 s. The work must not need the main thread, because
/// that thread waits. A subscriber that adds no work does not delay the app.
///
/// iOS gives no delivery confirmation and does not send the notification for
/// a crash or a suspended app.
final class ApplicationTerminationAdapter {

    /// Work that a subscriber asks the adapter to wait for.
    typealias Work = @Sendable () async throws -> Void

    private let timeout: TimeInterval = 0.5
    private let notificationCenter: NotificationCenter
    private let subject = PassthroughSubject<(@escaping Work) -> Void, Never>()
    private let disposableBag = DisposableBag()

    /// Emits once when the app is about to terminate, with a closure that
    /// adds work to wait for.
    var publisher: AnyPublisher<(@escaping Work) -> Void, Never> {
        subject.eraseToAnyPublisher()
    }

    /// Initializes the adapter with a notification center.
    /// - Parameter notificationCenter: The notification center to use.
    init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        observeApplicationWillTerminate()
    }

    // MARK: - Private Helpers

    private func observeApplicationWillTerminate() {
        #if canImport(UIKit)
        notificationCenter
            .publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.didReceiveApplicationWillTerminate() }
            .store(in: disposableBag)
        #endif
    }

    private func didReceiveApplicationWillTerminate() {
        let queue = OperationQueue(maxConcurrentOperationCount: 1)
        subject.send { [timeout] work in
            queue.addTaskOperation {
                try await Task(timeoutInSeconds: timeout) { try await work() }
                    .value
            }
        }
        queue.waitUntilAllOperationsAreFinished()
    }
}

enum ApplicationTerminationAdapterKey: InjectionKey {
    nonisolated(unsafe) static var currentValue: ApplicationTerminationAdapter = .init()
}

extension InjectedValues {
    var applicationTerminationAdapter: ApplicationTerminationAdapter {
        get { Self[ApplicationTerminationAdapterKey.self] }
        set { Self[ApplicationTerminationAdapterKey.self] = newValue }
    }
}

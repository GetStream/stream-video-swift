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
/// after the notification handlers return. A subscriber must not move its work
/// to the main queue, because that queue never runs again.
///
/// iOS gives no delivery confirmation and does not send the notification for
/// a crash or a suspended app.
final class ApplicationTerminationAdapter {

    private let notificationCenter: NotificationCenter
    private let subject = PassthroughSubject<Void, Never>()
    private let disposableBag = DisposableBag()

    /// Emits once when the app is about to terminate.
    var publisher: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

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
        subject.send()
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

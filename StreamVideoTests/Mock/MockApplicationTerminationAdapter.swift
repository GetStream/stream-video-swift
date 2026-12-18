//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
#if canImport(UIKit)
import UIKit
#endif

/// Wraps a real adapter that listens to its own notification center.
final class MockApplicationTerminationAdapter {

    private let notificationCenter = NotificationCenter()
    private var previousValue: ApplicationTerminationAdapter?
    private lazy var adapter = ApplicationTerminationAdapter(
        notificationCenter: notificationCenter
    )

    func simulateApplicationWillTerminate() {
        #if canImport(UIKit)
        notificationCenter.post(
            name: UIApplication.willTerminateNotification,
            object: nil
        )
        #endif
    }

    func dismantle() {
        if let previousValue {
            ApplicationTerminationAdapterKey.currentValue = previousValue
            InjectedValues[\.applicationTerminationAdapter] = previousValue
        }
    }

    /// We call this just before the object that needs to use the mock is
    /// about to be created.
    func makeShared() {
        previousValue = InjectedValues[\.applicationTerminationAdapter]
        ApplicationTerminationAdapterKey.currentValue = adapter
        InjectedValues[\.applicationTerminationAdapter] = adapter
    }
}

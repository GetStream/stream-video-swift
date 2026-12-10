//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideo
import XCTest
#if canImport(UIKit)
import UIKit
#endif

final class ApplicationTerminationAdapter_Tests: XCTestCase, @unchecked Sendable {

    private lazy var notificationCenter: NotificationCenter! = .init()
    private lazy var subject: ApplicationTerminationAdapter! = .init(
        notificationCenter: notificationCenter
    )
    private var cancellables: [AnyCancellable]! = []

    override func tearDown() {
        cancellables = nil
        subject = nil
        notificationCenter = nil
        super.tearDown()
    }

    // MARK: - publisher

    #if canImport(UIKit)
    func test_publisher_applicationWillTerminate_emitsOneEventSynchronously() {
        var eventsCount = 0
        subject!
            .publisher
            .sink { _ in eventsCount += 1 }
            .store(in: &cancellables)

        notificationCenter.post(
            name: UIApplication.willTerminateNotification,
            object: nil
        )

        XCTAssertEqual(eventsCount, 1)
    }

    func test_publisher_unrelatedNotification_emitsNothing() {
        var eventsCount = 0
        subject!
            .publisher
            .sink { _ in eventsCount += 1 }
            .store(in: &cancellables)

        notificationCenter.post(
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )

        XCTAssertEqual(eventsCount, 0)
    }
    #endif
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
@testable import StreamVideoSwiftUI
import SwiftUI
import XCTest

final class View_OptionalPublisher_Tests: XCTestCase, @unchecked Sendable {

    @MainActor
    func test_onReceive_publisherAppears_keepsTheContent() async {
        let source = Source()
        let counter = Counter()
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(
            rootView: Host(source: source, counter: counter)
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        await fulfilmentInMainActor { counter.appearances == 1 }

        source.subject = CurrentValueSubject(1)

        await fulfilmentInMainActor { counter.received == [1] }
        XCTAssertEqual(counter.appearances, 1)
        XCTAssertEqual(counter.disappearances, 0)
    }

    @MainActor
    private final class Source: ObservableObject {
        @Published var subject: CurrentValueSubject<Int, Never>?
    }

    @MainActor
    private final class Counter {
        var appearances = 0
        var disappearances = 0
        var received: [Int] = []
    }

    private struct Host: View {
        @ObservedObject var source: Source
        let counter: Counter

        var body: some View {
            Color.clear
                .onAppear { counter.appearances += 1 }
                .onDisappear { counter.disappearances += 1 }
                .onReceive(source.subject) { counter.received.append($0) }
        }
    }
}

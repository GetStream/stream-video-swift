//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation
@testable import StreamVideo
import XCTest

@MainActor
final class HLSPlayerNativeBackend_Tests: StreamVideoTestCase, @unchecked Sendable {

    private let url = URL(string: "https://example.com/live.m3u8")!

    func test_invalidate_emptiesTheItemOfTheAVPlayer() async {
        let subject = HLSPlayer(playerItem: AVPlayerItem(url: url))
        XCTAssertNotNil(subject.currentItem)

        subject.invalidate()

        await fulfilmentInMainActor { subject.currentItem == nil }
    }

    func test_pause_tellsThatTheUserPaused() async {
        let subject = HLSPlayer(playerItem: nil)
        let states = StateRecorder(subject.isPausedByUser)

        subject.pause()

        await fulfillment { states.values.last == true }
    }

    func test_play_tellsThatTheUserPlays() async {
        let subject = HLSPlayer(playerItem: nil)
        subject.pause()
        let states = StateRecorder(subject.isPausedByUser)

        subject.play()

        await fulfillment { states.values.last == false }
    }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [Bool] = []
    private var cancellable: AnyCancellable?
    var values: [Bool] { lock.withLock { states } }

    init(_ publisher: AnyPublisher<Bool, Never>) {
        cancellable = publisher.sink { [weak self] value in
            guard let self else { return }
            lock.withLock { self.states.append(value) }
        }
    }
}

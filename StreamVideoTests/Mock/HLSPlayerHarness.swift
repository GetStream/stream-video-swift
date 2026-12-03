//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
@testable import StreamVideo

/// An ``HLSPlayer`` with a double of its `AVPlayer`. The members of the
/// double are reachable on the harness.
@dynamicMemberLookup
final class HLSPlayerHarness: @unchecked Sendable {

    let player: HLSPlayer
    let backend = MockHLSPlayerBackend()

    @MainActor
    init(
        item: AVPlayerItem? = nil,
        configuration: HLSPlayer.Configuration = .init(),
        playlistInspector: HLSPlaylistInspector = .init()
    ) {
        backend.currentItem = item
        player = HLSPlayer(
            playerItem: nil,
            backend: backend,
            configuration: configuration,
            playlistInspector: playlistInspector
        )
    }

    subscript<T>(dynamicMember keyPath: KeyPath<MockHLSPlayerBackend, T>) -> T {
        backend[keyPath: keyPath]
    }

    subscript<T>(dynamicMember keyPath: ReferenceWritableKeyPath<MockHLSPlayerBackend, T>) -> T {
        get { backend[keyPath: keyPath] }
        set { backend[keyPath: keyPath] = newValue }
    }

    func simulate(_ status: AVPlayer.TimeControlStatus, reason: AVPlayer.WaitingReason? = nil) {
        backend.simulate(status, reason: reason)
    }

    /// Waits until the player is idle: a round of the store and of the main
    /// actor changes neither the state nor what the backend recorded. An
    /// action can dispatch the next one, so one round is not enough.
    @MainActor
    func settle() async {
        var previous = fingerprint()
        var stableRounds = 0
        while stableRounds < 4 {
            try? await player.store.dispatch([HLSPlayer.Namespace.Action]()).result()
            // The middleware calls the player on the main actor, in order.
            await Task { @MainActor in }.value
            await Task.yield()
            let current = fingerprint()
            stableRounds = current == previous ? stableRounds + 1 : 0
            previous = current
        }
    }

    private func fingerprint() -> [AnyHashable] {
        [
            AnyHashable("\(player.store.state)"),
            backend.playCount,
            backend.pauseCount,
            backend.seekTimes.count,
            backend.replacedItems.count
        ]
    }

    @MainActor
    func play() async {
        player.play()
        await settle()
    }

    @MainActor
    func pause() async {
        player.pause()
        await settle()
    }

    @MainActor
    func invalidate() async {
        player.invalidate()
        await settle()
    }
}

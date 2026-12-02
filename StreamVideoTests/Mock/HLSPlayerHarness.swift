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

    func simulate(_ status: AVPlayer.TimeControlStatus) {
        backend.simulate(status)
    }

    /// Waits until the store processed every action that it received, and
    /// the effects started to observe.
    @MainActor
    func settle() async {
        try? await player.store.dispatch([HLSPlayer.Namespace.Action]()).result()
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
    func playFromLiveEdge() async {
        player.playFromLiveEdge()
        await settle()
    }

    @MainActor
    func invalidate() async {
        player.invalidate()
        await settle()
    }
}

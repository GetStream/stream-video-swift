//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

/// The `AVPlayer` of an HLS call. ``Call/hlsPlayer()`` returns it.
///
/// It behaves like `AVPlayer`, and it keeps a live stream at the live edge. A
/// paused live stream falls behind, and its window can slide past the paused
/// position. A stalled stream falls behind too. Call `play()` on the main
/// thread, like on `AVPlayer`.
///
/// Unless you paused the player, it returns to the live edge when it is
/// behind: when `play()` starts a stopped player, when playback recovers from
/// a stall, and when the app returns to the foreground. A small drift does
/// not cause a seek.
///
/// The SDK resumes the player after the system paused it, for example when
/// the app returns to the foreground. It never resumes a player that you
/// paused with `pause()`.
///
/// Only ``Call/hlsPlayer()`` returns a player that the SDK manages: it mutes
/// with the audio output of the call, resumes after a system pause, and stops
/// when the call leaves HLS. You cannot create a player yourself. The
/// live-edge seek belongs to `play()` and to the cases above. Setting `rate`
/// or calling `playImmediately(atRate:)` does not seek.
public final class HLSPlayer: AVPlayer, @unchecked Sendable {

    /// Whether the player stays at the live edge. The SDK keeps it `true`.
    ///
    /// When `true`, `play()` on a stopped player first seeks to the
    /// recommended offset from the live edge, inside the seekable range. The
    /// player also seeks there after a stall, and when the app returns to the
    /// foreground, if it is behind by more than that offset. A paused player
    /// never seeks on its own. When `false`, the player continues where the
    /// stream stopped, like `AVPlayer`. The default is `true`.
    nonisolated var resumeFromLive: Bool {
        get { store.state.resumesFromLive }
        set { store.dispatch(.setResumesFromLive(newValue)) }
    }

    /// Called once when the player fails to load the stream: the error cannot
    /// be fixed by loading again, or the attempts ran out. The argument is
    /// the code of a failure that AVFoundation did not report, or nil.
    var onFailure: ((String?) -> Void)?

    nonisolated let store: Store<Namespace>
    private let effects: [StoreEffect<Namespace>]
    private let disposableBag = DisposableBag()

    /// Creates the player.
    /// - Parameters:
    ///   - playerItem: The item to play.
    ///   - backend: Drives the `AVPlayer`. The default is the player itself.
    ///   - configuration: The timing of the attempts to load the stream.
    ///   - playlistInspector: Fetches the playlist of a load that hangs.
    ///   - applicationStateAdapter: Tells when the app returns to the
    ///     foreground.
    ///   - store: The store of the player. The default store drives the
    ///     backend.
    init(
        playerItem: AVPlayerItem?,
        backend: HLSPlayerBackend? = nil,
        configuration: Configuration = .init(),
        playlistInspector: HLSPlaylistInspector = .init(),
        applicationStateAdapter: AppStateProviding = InjectedValues[\.applicationStateAdapter],
        store: Store<Namespace>? = nil
    ) {
        let nativeBackend = NativeBackend()
        let backend = backend ?? nativeBackend
        let effects: [StoreEffect<Namespace>] = [
            Namespace.ReloadEffect(
                backend: backend,
                configuration: configuration,
                playlistInspector: playlistInspector
            ),
            Namespace.StallEffect(backend: backend),
            Namespace.UserPauseEffect(backend: backend),
            Namespace.SystemPauseEffect(
                backend: backend,
                applicationStateAdapter: applicationStateAdapter
            )
        ]
        self.effects = effects
        self.store = store ?? Namespace.store(
            initialState: .init(),
            middleware: [Namespace.PlaybackMiddleware(backend: backend)],
            effects: Set(effects)
        )
        // `init(playerItem:)` of `AVPlayer` calls `init()`, which this class
        // does not inherit.
        super.init()
        if let playerItem { replaceCurrentItem(with: playerItem) }
        nativeBackend.attach(
            to: self,
            play: { [weak self] in self?.playNatively() },
            pause: { [weak self] in self?.pauseNatively() }
        )
        observeFailure()
    }

    /// Plays the stream. A stopped player continues near the live edge. A
    /// player that already plays does not seek, because a seek during
    /// playback would stall it.
    override public func play() {
        store.dispatch(.play)
    }

    /// Pauses the stream. The SDK keeps it paused when the system would
    /// resume it.
    override public func pause() {
        store.dispatch(.pause)
    }

    /// Restarts near the live edge and plays.
    func playFromLiveEdge() {
        store.dispatch(.playFromLiveEdge)
    }

    /// Mutes the player while the audio output is off. The current value
    /// applies at once.
    /// - Parameter audioOutputOn: Whether the audio output of the call is on.
    func startObserving(audioOutputOn: AnyPublisher<Bool, Never>) {
        observeAudioOutput(audioOutputOn)
    }

    /// Stops the observers and the stream. The player is not used again.
    func invalidate() {
        disposableBag.removeAll()
        effects.forEach { store.remove($0) }
        onFailure = nil
        store.dispatch(.invalidate)
    }

    // MARK: - Private Helpers

    private func playNatively() { super.play() }

    private func pauseNatively() { super.pause() }

    private func observeAudioOutput(_ audioOutputOn: AnyPublisher<Bool, Never>) {
        audioOutputOn
            .removeDuplicates()
            .sink { [weak self] in self?.didChange(audioOutputOn: $0) }
            .store(in: disposableBag)
    }

    private func didChange(audioOutputOn: Bool) {
        isMuted = !audioOutputOn
    }

    private func observeFailure() {
        store
            .publisher(\.failure)
            // The store publishes on its own queue.
            .receive(on: DispatchQueue.main)
            .compactMap { $0 }
            .removeDuplicates()
            .sink { [weak self] in self?.didFail(with: $0) }
            .store(in: disposableBag)
    }

    private func didFail(with failure: Namespace.State.Failure) {
        onFailure?(failure.code)
    }
}

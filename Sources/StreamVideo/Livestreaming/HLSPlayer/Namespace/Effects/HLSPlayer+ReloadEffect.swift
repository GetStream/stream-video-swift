//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

extension HLSPlayer.Namespace {

    /// A new broadcast is announced before its playlist has segments. The
    /// first load then hangs without an error, or fails after a while.
    /// `AVPlayer` retries neither, so the effect loads the same URL again
    /// until it plays.
    ///
    /// A failure that loading again cannot fix, such as a malformed
    /// playlist, ends the attempts at once. Ten attempts per ready state
    /// take about a minute with the backoff. A longer outage needs a new
    /// player, which the SDK creates when the host comes back with a new
    /// playlist. The last item gets its chance to load before the player
    /// fails.
    final class ReloadEffect: StoreEffect<HLSPlayer.Namespace>, @unchecked Sendable {

        private let backend: HLSPlayerBackend
        private let configuration: HLSPlayer.Configuration
        private let playlistInspector: HLSPlaylistInspector
        private let disposableBag = DisposableBag()

        /// Loads a failed stream again. See ``scheduleReload(after:)``.
        @MainActor private var reloadTask: Task<Void, Never>?

        init(
            backend: HLSPlayerBackend,
            configuration: HLSPlayer.Configuration,
            playlistInspector: HLSPlaylistInspector
        ) {
            self.backend = backend
            self.configuration = configuration
            self.playlistInspector = playlistInspector
            super.init()
        }

        override func set(
            statePublisher: AnyPublisher<HLSPlayer.Namespace.State, Never>?
        ) {
            disposableBag.removeAll()
            guard statePublisher != nil else {
                Task(disposableBag: disposableBag) { @MainActor [weak self] in
                    self?.cancelReload()
                }
                return
            }
            // A notification can arrive as soon as the player exists, so these
            // subscribe at once.
            observeFailedToPlayToEnd()
            observeErrorLog()
            Task(disposableBag: disposableBag) { @MainActor [weak self] in
                // The effect can detach before this task runs.
                guard !Task.isCancelled else { return }
                self?.observeItemStatus()
            }
        }

        // MARK: - Observations

        /// Follows the status of the item. The status changes on any thread.
        @MainActor
        private func observeItemStatus() {
            backend
                .itemStatusPublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.didChange(itemStatus: $0) }
                .store(in: disposableBag)
        }

        /// Playback can also fail after it started, for example when the
        /// stream is cut. A failure that loading again cannot fix ends the
        /// attempts at once. Any other failure changes nothing here: the item
        /// status decides about the reload.
        private func observeFailedToPlayToEnd() {
            NotificationCenter.default
                .publisher(for: .AVPlayerItemFailedToPlayToEndTime)
                // The notification is not Sendable and names no thread.
                .map { notification in
                    (
                        item: (notification.object as? AVPlayerItem).map(ObjectIdentifier.init),
                        error: notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                    )
                }
                .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in
                    self?.didFailToPlayToEnd(item: $0.item, error: $0.error)
                }
                .store(in: disposableBag)
        }

        /// A load that hangs, for example on a playlist with an empty body,
        /// keeps the item unknown. AVFoundation only logs the error. A
        /// terminal one ends the attempts at once. The log of a ready item
        /// is not about the load.
        private func observeErrorLog() {
            NotificationCenter.default
                .publisher(for: .AVPlayerItemNewErrorLogEntry)
                // The notification is not Sendable and names no thread.
                .map { ($0.object as? AVPlayerItem).map(ObjectIdentifier.init) }
                .sinkTask(storeIn: disposableBag) { @MainActor [weak self] in
                    self?.didLogError(item: $0)
                }
                .store(in: disposableBag)
        }

        // MARK: - Reactions

        @MainActor
        private func didChange(itemStatus status: AVPlayerItem.Status?) {
            switch status {
            case .failed:
                if let failure = backend.currentItem?.error.map(HLSPlaybackError.init) {
                    dispatcher?.dispatch(.didRecordFailure(failure))
                    if failure.isFatal {
                        log.warning("HLS stream failed and loading it again cannot fix it. Giving up.")
                        fail(with: failure)
                        return
                    }
                }
                scheduleReload(after: backoffDelay)
            case .readyToPlay:
                cancelReload()
                dispatcher?.dispatch(.didBecomeReady)
            case .unknown where backend.currentItem != nil:
                // A fixed load timeout. A slow network can hit it too, and
                // then the effect loads the same URL again.
                scheduleReload(after: configuration.loadTimeout)
            default:
                break
            }
        }

        @MainActor
        private func didFailToPlayToEnd(item: ObjectIdentifier?, error: Error?) {
            guard
                item == backend.currentItem.map(ObjectIdentifier.init),
                let error
            else { return }
            let failure = HLSPlaybackError(error)
            guard failure.isFatal else { return }
            log.warning("HLS playback failed and loading it again cannot fix it. Giving up.")
            fail(with: failure)
        }

        @MainActor
        private func didLogError(item: ObjectIdentifier?) {
            guard
                item == backend.currentItem.map(ObjectIdentifier.init),
                backend.currentItem?.status == .unknown
            else { return }
            failIfLoggedErrorIsTerminal()
        }

        // MARK: - Failing

        /// Fails when the latest error log event of the item is terminal.
        /// - Returns: Whether the player failed.
        @MainActor
        @discardableResult
        private func failIfLoggedErrorIsTerminal() -> Bool {
            guard let failure = HLSPlaybackError(latestLogOf: backend.currentItem) else {
                return false
            }
            dispatcher?.dispatch(.didRecordFailure(failure))
            guard failure.isFatal else { return false }
            log.warning("HLS stream logged an error that loading it again cannot fix. Giving up.")
            fail(with: failure)
            return true
        }

        /// Stops the attempts to load the stream. A later status does not
        /// start them again, until the stream is ready to play.
        @MainActor
        private func fail(with error: HLSPlaybackError) {
            cancelReload()
            dispatcher?.dispatch(.fail(with: error))
        }

        // MARK: - Reloading

        private var backoffDelay: TimeInterval {
            min(
                configuration.initialReloadDelay * pow(2, Double(state?.reloadCount ?? 0)),
                configuration.maxReloadDelay
            )
        }

        @MainActor
        private func cancelReload() {
            reloadTask?.cancel()
            reloadTask = nil
        }

        /// Replaces the item with a new one for the same URL after `delay`.
        /// It does nothing when the item changed meanwhile, or the player
        /// stopped.
        @MainActor
        private func scheduleReload(after delay: TimeInterval) {
            // A failed player does not load the stream again until the stream
            // is ready.
            guard state?.failure == nil, let url = backend.currentItemURL else { return }
            cancelReload()
            reloadTask = Task(disposableBag: disposableBag) { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await self?.reloadItem(at: url, after: delay)
            }
        }

        @MainActor
        private func reloadItem(at url: URL, after delay: TimeInterval) async {
            guard isCurrent(url), let state else { return }
            guard state.reloadCount < configuration.maxReloads else {
                log.warning("HLS stream did not load after \(configuration.maxReloads) attempts. Giving up.")
                fail(with: state.lastFailure ?? HLSPlaybackError(code: HLSPlaybackErrorCodes.loadTimeout))
                return
            }
            // Only a load that hangs has an error in the log, and a playlist
            // to fetch. The log can have the error before the notification
            // reached us. AVFoundation reports nothing for an empty master
            // playlist. The fetch ends with the task, when the reload, the
            // stop, or a ready item cancels it.
            if backend.currentItem?.status == .unknown {
                guard !failIfLoggedErrorIsTerminal() else { return }
                let failure = await playlistInspector.inspectPlaylist(
                    at: url,
                    timeout: configuration.playlistTimeout
                )
                if let failure {
                    guard isCurrent(url) else { return }
                    log.warning("HLS playlist cannot play (\(failure.code)). Giving up.")
                    fail(with: failure)
                    return
                }
            }
            guard isCurrent(url) else { return }
            reloadTask = nil
            dispatcher?.dispatch(.didReload)
            log.debug("HLS stream did not load after \(delay)s. Loading it again.")
            backend.replaceCurrentItem(with: configuration.makeItem(url))
            // The user's pause stays: a reload does not play the stream.
            dispatcher?.dispatch(.resume)
        }

        /// Whether the reload of `url` still applies: it was not cancelled,
        /// and the item did not change.
        @MainActor
        private func isCurrent(_ url: URL) -> Bool {
            !Task.isCancelled && backend.currentItemURL == url
        }
    }
}

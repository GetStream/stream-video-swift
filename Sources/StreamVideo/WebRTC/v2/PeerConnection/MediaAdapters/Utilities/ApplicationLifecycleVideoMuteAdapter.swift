//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

/// An adapter that handles video muting based on the application's lifecycle events.
final class ApplicationLifecycleVideoMuteAdapter {

    /// Adapter for observing application state changes.
    @Injected(\.applicationStateAdapter) private var applicationStateAdapter

    /// The session ID associated with the current video call.
    private let sessionID: String

    /// Adapter for interacting with the SFU (Selective Forwarding Unit).
    private let sfuAdapter: SFUAdapter

    /// A container for managing disposables.
    private let disposableBag = DisposableBag()

    /// Sends the mute requests in order, so a late mute can't override a
    /// newer unmute.
    private let processingQueue = OperationQueue(maxConcurrentOperationCount: 1)

    /// `true` while this adapter keeps the video track muted because the
    /// application is in the background.
    @Atomic private(set) var isMuted = false

    /// Initializes the adapter with the given session ID and SFU adapter.
    ///
    /// - Parameters:
    ///   - sessionID: The session ID for the video call.
    ///   - sfuAdapter: The adapter for SFU interactions.
    init(
        sessionID: String,
        sfuAdapter: SFUAdapter
    ) {
        self.sessionID = sessionID
        self.sfuAdapter = sfuAdapter
    }

    deinit {
        // A queued request must not run after a reconnect replaces the adapter.
        processingQueue.cancelAllOperations()
    }

    /// Updates the call settings and removes all disposables if video is off.
    ///
    /// - Parameter callSettings: The settings for the current call.
    func didUpdateCallSettings(_ callSettings: CallSettings) {
        guard !callSettings.videoOn, !disposableBag.isEmpty else {
            return
        }
        disposableBag.removeAll()
        processingQueue.cancelAllOperations()
        isMuted = false
        log.debug("\(type(of: self)) is now deactivated.", subsystems: .webRTC)
    }

    /// Starts capturing video and sets up muting based on app state.
    ///
    /// It applies for the whole call when one of the following is true:
    /// - The device is running iOS 16 or lower.
    /// - ``AVCaptureSession.isMultitaskingCameraAccessSupported`` is `false`.
    ///
    /// When multitasking camera access is supported, it applies only if the
    /// application is in the background at capture start, for example when
    /// the user answers a call from the lock screen. The camera sends no
    /// frames in that case. The adapter mutes the video track and unmutes it
    /// when the application moves to the foreground. It then stops observing.
    ///
    /// - Parameter capturer: The video capturer.
    func didStartCapturing(with capturer: StreamVideoCapturing) async {
        let supportsBackgrounding = await capturer.supportsBackgrounding()
        guard
            !supportsBackgrounding
            || applicationStateAdapter.state == .background
        else {
            return
        }
        var statePublisher = applicationStateAdapter
            .statePublisher
            .filter { $0 != .unknown }
            .eraseToAnyPublisher()
        if supportsBackgrounding {
            // Observe only the initial background period: the replayed
            // background state and the first foreground state.
            statePublisher = statePublisher
                .drop(while: { $0 != .background })
                .removeDuplicates()
                .prefix(2)
                .eraseToAnyPublisher()
        }

        statePublisher
            .log(.debug, subsystems: .webRTC) {
                "Application state changed to \($0) and we are going to update the video track mute state."
            }
            // Set the flag before the SFU request, so a SetPublisher call
            // that runs in between reports the same state.
            .handleEvents(receiveOutput: { [weak self] in self?.isMuted = $0 == .background })
            .sinkTask(queue: processingQueue) { [weak sfuAdapter, sessionID] state in
                try await sfuAdapter?.updateTrackMuteState(
                    .video,
                    isMuted: state == .background,
                    for: sessionID
                )
            }
            .store(in: disposableBag)

        log.debug("\(type(of: self)) is now activated.", subsystems: .webRTC)
    }
}

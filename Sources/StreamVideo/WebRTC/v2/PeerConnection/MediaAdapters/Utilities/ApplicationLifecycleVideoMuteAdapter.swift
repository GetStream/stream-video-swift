//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Combine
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

    /// Holds the mute state that this adapter applies. It changes before the
    /// SFU request, so `SetPublisher` reports the same state.
    private let isMutedSubject = CurrentValueSubject<Bool, Never>(false)

    /// `true` while this adapter keeps the video track muted because the
    /// application is in the background.
    var isMuted: Bool { isMutedSubject.value }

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
        isMutedSubject.send(false)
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
        observeApplicationState(supportsBackgrounding: supportsBackgrounding)

        log.debug("\(type(of: self)) is now activated.", subsystems: .webRTC)
    }

    /// Observes the application state and keeps the video track mute state
    /// in sync with it.
    ///
    /// When the device supports backgrounding, it observes only the initial
    /// background period: the replayed background state and the first
    /// foreground state.
    private func observeApplicationState(supportsBackgrounding: Bool) {
        var statePublisher = applicationStateAdapter
            .statePublisher
            .filter { $0 != .unknown }
            .eraseToAnyPublisher()

        if supportsBackgrounding {
            statePublisher = statePublisher
                .drop(while: { $0 != .background })
                .removeDuplicates()
                .prefix(2)
                .eraseToAnyPublisher()
        }

        statePublisher
            .sink { [weak self] in self?.didChangeApplicationState($0) }
            .store(in: disposableBag)
    }

    /// Updates the mute flag, then sends the mute state to the SFU in order.
    private func didChangeApplicationState(_ state: ApplicationState) {
        let isMuted = state == .background
        log.debug(
            "Application state changed to \(state). Video muted: \(isMuted).",
            subsystems: .webRTC
        )
        isMutedSubject.send(isMuted)
        processingQueue.addTaskOperation { [weak sfuAdapter, sessionID] in
            try await sfuAdapter?.updateTrackMuteState(
                .video,
                isMuted: isMuted,
                for: sessionID
            )
        }
    }
}

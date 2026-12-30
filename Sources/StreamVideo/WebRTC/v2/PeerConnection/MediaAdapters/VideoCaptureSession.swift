//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamWebRTC

struct VideoCaptureSession: Sendable {
    var position: AVCaptureDevice.Position

    var device: CaptureDeviceProtocol?

    /// The local video track for the screen share.
    var localTrack: RTCVideoTrack

    /// The video capturer for the screen share.
    var capturer: StreamVideoCapturing
}

/// A class that provides and manages the active screen sharing session.
final class VideoCaptureSessionProvider: @unchecked Sendable {

    private let disposableBag = DisposableBag()
    private let stopQueue = UnfairQueue()

    /// Set from the call state before each join.
    var captureSession: AVCaptureSession?

    /// The currently active screen sharing session, if any.
    ///
    /// When set to nil, it automatically stops the capture of the previous session.
    var activeSession: VideoCaptureSession? {
        didSet {
            if activeSession == nil {
                Task(disposableBag: disposableBag) {
                    do {
                        try await oldValue?.capturer.stopCapture()
                    } catch {
                        log.error(error)
                    }
                }
            }
        }
    }

    /// Stops the camera for a call that does not use it.
    ///
    /// It awaits the capturer first, because `stopRunning()` throws while the
    /// capturer configures the session. It stops ``captureSession`` too, as
    /// the lobby can leave it running before there is a capturer.
    func stopCamera() async {
        do {
            try await activeSession?.capturer.stopCapture()
        } catch {
            log.error(error)
        }
        activeSession = nil
        // Two clean ups can overlap when a join fails or the user cancels it.
        // Concurrent `stopRunning()` calls block one of them for 9 seconds.
        stopQueue.sync { captureSession?.stopRunning() }
    }

    /// Cleans up resources when the instance is deallocated.
    ///
    /// This deinitializer ensures that any active capture is stopped when the provider is destroyed.
    deinit {
        // swiftlint:disable discourage_task_init
        Task { [activeSession] in
            do {
                try await activeSession?.capturer.stopCapture()
            } catch {
                log.error(error)
            }
        }
        // swiftlint:enable discourage_task_init
    }
}

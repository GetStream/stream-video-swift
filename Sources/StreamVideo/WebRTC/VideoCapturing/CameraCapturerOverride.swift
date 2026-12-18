//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamWebRTC

/// Lets the app supply the camera capturer the SDK publishes from, instead of the
/// SDK's own `RTCCameraVideoCapturer`.
///
/// Use it when the published camera video comes from a source the SDK does not
/// manage itself: for example both cameras at once through an
/// `AVCaptureMultiCamSession`, composited into one picture, or an external
/// camera. Set it before the call publishes its camera (the capturer is built
/// when the camera is first turned on in a call) and clear it (`nil`) to go
/// back to the SDK's own camera for later calls.
///
/// The capturer delivers its frames to the delegate it is built with, so the
/// SDK's processing pipeline (video filters) still applies. Because the SDK
/// does not own the capture device in this mode, its camera-specific
/// operations (flip, zoom, focus, capture-quality and system-pressure
/// adjustments, interruption handling) do nothing: the app handles them.
public struct CameraCapturerOverride: Sendable {
    /// Builds the capturer, which sends its frames to the given delegate.
    public var makeCapturer: @Sendable (RTCVideoCapturerDelegate) -> RTCVideoCapturer
    /// Called when the call starts capturing (the camera is turned on).
    public var start: @Sendable (RTCVideoCapturer) async throws -> Void
    /// Called when the call stops capturing (the camera is turned off or the
    /// call is left). This may arrive after the call has been left.
    public var stop: @Sendable (RTCVideoCapturer) async -> Void

    public init(
        makeCapturer: @escaping @Sendable (RTCVideoCapturerDelegate) -> RTCVideoCapturer,
        start: @escaping @Sendable (RTCVideoCapturer) async throws -> Void,
        stop: @escaping @Sendable (RTCVideoCapturer) async -> Void
    ) {
        self.makeCapturer = makeCapturer
        self.start = start
        self.stop = stop
    }
}

/// Starts and stops an app-supplied camera capturer (`CameraCapturerOverride`).
final class CameraCapturerOverrideHandler: StreamVideoCapturerActionHandler, @unchecked Sendable {

    private let override: CameraCapturerOverride

    init(_ override: CameraCapturerOverride) {
        self.override = override
    }

    // MARK: - StreamVideoCapturerActionHandler

    func handle(_ action: StreamVideoCapturer.Action) async throws {
        switch action {
        case let .startCapture(_, _, _, _, videoCapturer, _, _):
            try await override.start(videoCapturer)
        case let .stopCapture(videoCapturer):
            await override.stop(videoCapturer)
        default:
            break
        }
    }
}

/// Provides the default value of the `CameraCapturerOverride` (none: the SDK's own camera).
enum CameraCapturerOverrideKey: InjectionKey {
    nonisolated(unsafe) static var currentValue: CameraCapturerOverride?
}

extension InjectedValues {

    /// The app-supplied camera capturer, read when a call builds its camera
    /// capturer. `nil` (the default) uses the SDK's own camera.
    public var cameraCapturerOverride: CameraCapturerOverride? {
        get { Self[CameraCapturerOverrideKey.self] }
        set { Self[CameraCapturerOverrideKey.self] = newValue }
    }
}

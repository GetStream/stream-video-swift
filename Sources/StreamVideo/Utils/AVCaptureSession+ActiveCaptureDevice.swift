//
// Copyright © 2027 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Foundation
import StreamWebRTC

extension AVCaptureSession {
    /// WebRTC adds the camera of the call as the last input.
    var activeVideoCaptureDevice: AVCaptureDevice? {
        inputs
            .lazy
            .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .last { $0.hasMediaType(.video) }
    }

    /// Removes the inputs of other cameras, so that the session accepts the
    /// camera of the call. A multi-camera session keeps them.
    func removeCameraInputs(otherThan device: CaptureDeviceProtocol) {
        guard !(self is AVCaptureMultiCamSession) else { return }
        inputs
            .compactMap { $0 as? AVCaptureDeviceInput }
            .filter { $0.device.hasMediaType(.video) && $0.device !== device }
            .forEach { removeInput($0) }
    }

    /// Whether the SDK can add its video output to the session.
    var acceptsVideoDataOutput: Bool {
        !staleVideoDataOutputs.isEmpty || canAddOutput(AVCaptureVideoDataOutput())
    }

    /// Removes the video outputs that earlier SDK capturers left behind.
    /// Before iOS 16.0 a session accepts only one.
    func removeStaleVideoDataOutputs() {
        staleVideoDataOutputs.forEach { removeOutput($0) }
    }

    private var staleVideoDataOutputs: [AVCaptureVideoDataOutput] {
        outputs
            .compactMap { $0 as? AVCaptureVideoDataOutput }
            .filter {
                $0.sampleBufferDelegate == nil
                    || $0.sampleBufferDelegate is RTCCameraVideoCapturer
            }
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@preconcurrency import AVFoundation
import CoreImage
import StreamVideo
import StreamVideoSwiftUI

@MainActor
private func content() {
    container {
        let call = streamVideo.call(callType: "default", callId: "123")
        let camera = call.camera
        let microphone = call.microphone
        let speaker = call.speaker
    }

    asyncContainer {
        try await call.camera.enable() // enable the camera
        try await call.camera.disable() // disable the camera
        try await call.camera.flip() // switch between front and back camera
    }

    container {
        call.camera.direction // front/back
        call.camera.status // enabled/ disabled.
    }

    asyncContainer {
        try await call.microphone.enable() // enable the microphone
        try await call.microphone.disable() // disable the microphone
    }

    asyncContainer {
        try await call.microphone.toggle()
    }

    asyncContainer {
        try await call.speaker.toggleSpeakerPhone()
    }

    asyncContainer {
        // Focus on a specific point (normalized coordinates 0-1)
        try await call.focus(at: CGPoint(x: 0.5, y: 0.5))

        // Zoom the camera (factor relative to current zoom level)
        try await call.zoom(by: 2.0)
    }

    asyncContainer {
        let session = AVCaptureSession()

        // Show your own camera preview before the call.
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }
        // Add this layer to your view.
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        DispatchQueue.global(qos: .userInitiated).async {
            session.startRunning()
        }

        // The call continues with the same session.
        try call.setVideoCaptureSession(session)
        try await call.join(create: true)
    }

    asyncContainer {
        guard
            AVCaptureMultiCamSession.isMultiCamSupported,
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        else { return }
        let frontCamera = try FrontCamera(device: device)

        // The SDK adds the back camera to this session.
        try call.setVideoCaptureSession(frontCamera.session)
        call.setVideoFilter(frontCamera.videoFilter)
        try await call.join(create: true, callSettings: CallSettings(cameraPosition: .back))
    }
}

final class FrontCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureMultiCamSession()
    private let lock = NSLock()
    private var frame: CIImage?

    init(device: AVCaptureDevice) throws {
        super.init()
        // A multi-camera session supports only some camera formats.
        if let format = device.formats.first(where: {
            $0.isMultiCamSupported && $0.formatDescription.dimensions.width >= 640
        }) {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
        }

        let output = AVCaptureVideoDataOutput()
        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "front-camera"))
        session.addInput(try AVCaptureDeviceInput(device: device))
        session.addOutput(output)
    }

    /// Keeps the latest frame of the front camera.
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        lock.withLock { frame = CIImage(cvPixelBuffer: pixelBuffer) }
    }

    /// Draws the front camera in a corner of the back camera.
    var videoFilter: VideoFilter {
        VideoFilter(id: "front-camera", name: "Front camera") { [self] input in
            let back = input.originalImage
            guard let front = lock.withLock({ frame }) else { return back }
            let scale = back.extent.width / 4 / front.extent.width
            return front
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .composited(over: back)
        }
    }
}

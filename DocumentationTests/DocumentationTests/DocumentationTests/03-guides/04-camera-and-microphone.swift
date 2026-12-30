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
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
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
            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
            let frontCamera = FrontCamera(device: device)
        else { return }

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

    var videoFilter: VideoFilter {
        VideoFilter(id: "front-camera", name: "Front camera") { input in
            self.draw(on: input)
        }
    }

    init?(device: AVCaptureDevice) {
        super.init()
        let output = AVCaptureVideoDataOutput()
        guard
            let input = try? AVCaptureDeviceInput(device: device),
            let format = device.formats.first(where: {
                $0.isMultiCamSupported && $0.formatDescription.dimensions.width >= 640
            }),
            session.canAddInput(input),
            session.canAddOutput(output),
            (try? device.lockForConfiguration()) != nil
        else { return nil }
        device.activeFormat = format
        device.unlockForConfiguration()

        output.setSampleBufferDelegate(self, queue: DispatchQueue(label: "front-camera"))
        session.addInputWithNoConnections(input)
        session.addOutputWithNoConnections(output)
        let ports = input.ports.filter { $0.mediaType == .video }
        let connection = AVCaptureConnection(inputPorts: ports, output: output)
        guard session.canAddConnection(connection) else { return nil }
        session.addConnection(connection)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        lock.withLock { frame = image }
    }

    private func draw(on input: VideoFilter.Input) -> CIImage {
        let background = input.originalImage
        guard var front = lock.withLock({ frame }) else { return background }
        // In landscape, the two cameras are upside down to each other.
        if [.up, .down].contains(input.originalImageOrientation) {
            front = front.oriented(.down)
        }
        let scale = background.extent.width / 4 / front.extent.width
        return front
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .composited(over: background)
            .cropped(to: background.extent)
    }
}

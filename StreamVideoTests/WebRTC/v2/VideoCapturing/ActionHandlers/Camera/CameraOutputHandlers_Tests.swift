//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
@testable import StreamVideo
import XCTest

/// The session lives as long as the call, so an output of the app is still
/// attached when the app joins the same call again.
final class CameraOutputHandlers_Tests: XCTestCase, @unchecked Sendable {

    private let captureSession = AVCaptureSession()

    func test_handle_addVideoOutput_alreadyAttached_addsItAgain() async throws {
        let subject = CameraVideoOutputHandler()
        let output = AVCaptureVideoDataOutput()
        let action = StreamVideoCapturer.Action.addVideoOutput(
            videoOutput: output,
            videoCaptureSession: captureSession
        )
        try await subject.handle(action)

        try await subject.handle(action)

        XCTAssertEqual(captureSession.outputs, [output])
    }

    func test_handle_addCapturePhotoOutput_alreadyAttached_addsItAgain() async throws {
        let subject = CameraCapturePhotoHandler()
        let output = AVCapturePhotoOutput()
        let action = StreamVideoCapturer.Action.addCapturePhotoOutput(
            capturePhotoOutput: output,
            videoCaptureSession: captureSession
        )
        try await subject.handle(action)

        try await subject.handle(action)

        XCTAssertEqual(captureSession.outputs, [output])
    }
}

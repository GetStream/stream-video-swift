//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
@testable import StreamVideo
import StreamWebRTC
import XCTest

final class AVCaptureSession_Tests: XCTestCase, @unchecked Sendable {

    func test_acceptsVideoDataOutput_onlyLeftoverOutput_returnsTrue() {
        let subject = FullCaptureSession()
        XCTAssertFalse(subject.acceptsVideoDataOutput)

        subject.addOutput(AVCaptureVideoDataOutput())

        XCTAssertTrue(subject.acceptsVideoDataOutput)
    }

    func test_removeStaleVideoDataOutputs_keepsOnlyOutputsOfTheApp() {
        let subject = AVCaptureSession()
        let appDelegate = SampleBufferDelegate()
        let appOutput = AVCaptureVideoDataOutput()
        appOutput.setSampleBufferDelegate(appDelegate, queue: .main)
        subject.addOutput(appOutput)
        subject.addOutput(AVCaptureVideoDataOutput())
        // The capturer adds its own output to the session.
        let capturer = RTCCameraVideoCapturer(
            delegate: RTCPeerConnectionFactory().videoSource(),
            captureSession: subject
        )
        XCTAssertEqual(subject.outputs.count, 3)

        subject.removeStaleVideoDataOutputs()

        XCTAssertEqual(subject.outputs, [appOutput])
        withExtendedLifetime((appDelegate, capturer)) {}
    }
}

private final class SampleBufferDelegate: NSObject,
    AVCaptureVideoDataOutputSampleBufferDelegate {}

/// The simulator has no camera, so this only records stop requests.
final class StopCountingCaptureSession: AVCaptureSession, @unchecked Sendable {
    private(set) nonisolated(unsafe) var stopRunningCount = 0
    override nonisolated func stopRunning() { stopRunningCount += 1 }
}

/// Behaves like a session before iOS 16.0 that has a video output.
final class FullCaptureSession: AVCaptureSession, @unchecked Sendable {
    override nonisolated func canAddOutput(_ output: AVCaptureOutput) -> Bool { false }
}

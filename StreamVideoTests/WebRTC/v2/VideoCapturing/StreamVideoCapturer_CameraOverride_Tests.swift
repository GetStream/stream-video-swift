//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@testable import StreamVideo
import StreamWebRTC
import XCTest

final class StreamVideoCapturer_CameraOverride_Tests: XCTestCase,
    @unchecked Sendable {

    private final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var made: [RTCVideoCapturer] = []
        var delegates: [RTCVideoCapturerDelegate] = []
        var started: [RTCVideoCapturer] = []
        var stopped: [RTCVideoCapturer] = []
    }

    private var recorder: Recorder!

    override func setUp() {
        super.setUp()
        recorder = Recorder()
    }

    override func tearDown() {
        InjectedValues[\.cameraCapturerOverride] = nil
        recorder = nil
        super.tearDown()
    }

    private func installOverride() {
        let recorder = self.recorder!
        InjectedValues[\.cameraCapturerOverride] = CameraCapturerOverride(
            makeCapturer: { delegate in
                let capturer = RTCVideoCapturer(delegate: delegate)
                recorder.lock.withLock {
                    recorder.made.append(capturer)
                    recorder.delegates.append(delegate)
                }
                return capturer
            },
            start: { capturer in
                recorder.lock.withLock { recorder.started.append(capturer) }
            },
            stop: { capturer in
                recorder.lock.withLock { recorder.stopped.append(capturer) }
            }
        )
    }

    private func makeSubject() -> StreamVideoCapturer {
        StreamVideoCapturer.cameraCapturer(
            with: PeerConnectionFactory.mock().makeVideoSource(forScreenShare: false),
            audioDeviceModule: .init(MockRTCAudioDeviceModule()),
            usesProcessingPipeline: true,
            usesNewCapturingPipeline: true
        )
    }

    // MARK: - With an override

    func test_cameraCapturer_withOverride_buildsTheOverrideCapturerOnce() {
        installOverride()

        let subject = makeSubject()

        XCTAssertEqual(recorder.made.count, 1)
        let handler: CameraCapturerOverrideHandler? = subject.actionHandler()
        XCTAssertNotNil(handler)
        let simulatorHandler: SimulatorCaptureHandler? = subject.actionHandler()
        XCTAssertNil(simulatorHandler)
    }

    func test_startCapture_withOverride_callsStartWithTheOverrideCapturer() async throws {
        installOverride()
        let subject = makeSubject()

        try await subject.startCapture(
            position: .back,
            dimensions: .init(width: 720, height: 1280),
            frameRate: 30
        )

        XCTAssertEqual(recorder.started.count, 1)
        XCTAssertTrue(recorder.started.first === recorder.made.first)
        XCTAssertTrue(recorder.stopped.isEmpty)
    }

    func test_stopCapture_withOverride_callsStopWithTheOverrideCapturer() async throws {
        installOverride()
        let subject = makeSubject()

        try await subject.stopCapture()

        XCTAssertEqual(recorder.stopped.count, 1)
        XCTAssertTrue(recorder.stopped.first === recorder.made.first)
    }

    func test_cameraCapturer_withOverride_framesGoThroughTheProcessingPipeline() {
        installOverride()

        _ = makeSubject()

        XCTAssertTrue(recorder.delegates.first is StreamVideoProcessPipeline)
    }

    // MARK: - Without an override

    func test_cameraCapturer_withoutOverride_isUnchanged() {
        let subject = makeSubject()

        XCTAssertTrue(recorder.made.isEmpty)
        let handler: CameraCapturerOverrideHandler? = subject.actionHandler()
        XCTAssertNil(handler)
        #if targetEnvironment(simulator)
        let simulatorHandler: SimulatorCaptureHandler? = subject.actionHandler()
        XCTAssertNotNil(simulatorHandler)
        #endif
    }
}

//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

#if STREAM_AUDIO_ONLY

import AVFoundation
import Foundation
import StreamWebRTC
import UIKit

// An audio-only StreamWebRTC has no video, data channel or logger classes.
// These stand-ins have the names and the members the SDK uses, so that the
// video code compiles. None of them does any work:
// - a track, a source or a data channel cannot be created, so the code that
//   takes one never runs;
// - a capturer never captures and a renderer never draws.
// `PeerConnectionFactory` and the media adapters keep the video code
// unreachable.

// MARK: - Tracks and sources

/// Stand-in for the WebRTC video source. It has no initializer.
public class RTCVideoSource: RTCMediaSource, RTCVideoCapturerDelegate,
    @unchecked Sendable {
    public func adaptOutputFormat(
        toWidth width: Int32,
        height: Int32,
        fps: Int32
    ) {}

    public func capturer(
        _ capturer: RTCVideoCapturer,
        didCapture frame: RTCVideoFrame
    ) {}
}

/// Stand-in for the WebRTC video track. It has no initializer.
public class RTCVideoTrack: RTCMediaStreamTrack {
    public var source: RTCVideoSource {
        preconditionFailure("No video in an audio-only build.")
    }

    public var shouldReceive: Bool {
        get { false }
        set { _ = newValue }
    }

    public func add(_ renderer: any RTCVideoRenderer) {}

    public func remove(_ renderer: any RTCVideoRenderer) {}
}

extension RTCMediaStream {
    /// An audio-only peer connection never receives a video track.
    public var videoTracks: [RTCVideoTrack] { [] }
}

// MARK: - Frames

public enum RTCVideoRotation: Int, CustomStringConvertible, Sendable {
    case _0 = 0
    case _90 = 90
    case _180 = 180
    case _270 = 270
}

public protocol RTCVideoFrameBuffer: NSObjectProtocol {
    var width: Int32 { get }
    var height: Int32 { get }
    func toI420() -> any RTCI420BufferProtocol
}

public protocol RTCYUVPlanarBuffer: RTCVideoFrameBuffer {
    var chromaWidth: Int32 { get }
    var chromaHeight: Int32 { get }
    var dataY: UnsafePointer<UInt8> { get }
    var dataU: UnsafePointer<UInt8> { get }
    var dataV: UnsafePointer<UInt8> { get }
    var strideY: Int32 { get }
    var strideU: Int32 { get }
    var strideV: Int32 { get }
}

public protocol RTCI420BufferProtocol: RTCYUVPlanarBuffer {}

/// Stand-in for the WebRTC I420 buffer. It has no initializer: only WebRTC
/// creates one, from a decoded frame.
public final class RTCI420Buffer: NSObject, RTCI420BufferProtocol {
    override private init() {}

    public var width: Int32 { 0 }
    public var height: Int32 { 0 }
    public var chromaWidth: Int32 { 0 }
    public var chromaHeight: Int32 { 0 }
    public var dataY: UnsafePointer<UInt8> { Self.empty }
    public var dataU: UnsafePointer<UInt8> { Self.empty }
    public var dataV: UnsafePointer<UInt8> { Self.empty }
    public var strideY: Int32 { 0 }
    public var strideU: Int32 { 0 }
    public var strideV: Int32 { 0 }
    public func toI420() -> any RTCI420BufferProtocol { self }

    public func cropAndScale(
        with offsetX: Int32,
        offsetY: Int32,
        cropWidth: Int32,
        cropHeight: Int32,
        scaleWidth: Int32,
        scaleHeight: Int32
    ) -> any RTCVideoFrameBuffer { self }

    private nonisolated(unsafe) static let empty = UnsafePointer(
        UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    )
}

/// Stand-in for the WebRTC pixel buffer wrapper. It keeps the pixel buffer
/// and cannot convert it.
public final class RTCCVPixelBuffer: NSObject, RTCVideoFrameBuffer,
    @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let cropX: Int32
    public let cropY: Int32
    public let cropWidth: Int32
    public let cropHeight: Int32
    public let width: Int32
    public let height: Int32

    public init(pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
        cropX = 0
        cropY = 0
        cropWidth = Int32(CVPixelBufferGetWidth(pixelBuffer))
        cropHeight = Int32(CVPixelBufferGetHeight(pixelBuffer))
        width = cropWidth
        height = cropHeight
    }

    public init(
        pixelBuffer: CVPixelBuffer,
        adaptedWidth: Int32,
        adaptedHeight: Int32,
        cropWidth: Int32,
        cropHeight: Int32,
        cropX: Int32,
        cropY: Int32
    ) {
        self.pixelBuffer = pixelBuffer
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
        width = adaptedWidth
        height = adaptedHeight
    }

    public func toI420() -> any RTCI420BufferProtocol {
        preconditionFailure("No video in an audio-only build.")
    }

    public func requiresCropping() -> Bool { false }

    public func requiresScaling(toWidth width: Int32, height: Int32) -> Bool {
        false
    }

    public func bufferSizeForCroppingAndScaling(
        toWidth width: Int32,
        height: Int32
    ) -> Int32 { 0 }

    @discardableResult
    public func cropAndScale(
        to outputPixelBuffer: CVPixelBuffer,
        withTempBuffer tmpBuffer: UnsafeMutableRawPointer?
    ) -> Bool { false }
}

/// Stand-in for the WebRTC video frame.
public final class RTCVideoFrame: NSObject, @unchecked Sendable {
    public let buffer: any RTCVideoFrameBuffer
    public let rotation: RTCVideoRotation
    public let timeStampNs: Int64
    public var timeStamp: Int32 = 0

    public var width: Int32 { buffer.width }
    public var height: Int32 { buffer.height }

    public init(
        buffer frameBuffer: any RTCVideoFrameBuffer,
        rotation: RTCVideoRotation,
        timeStampNs: Int64
    ) {
        buffer = frameBuffer
        self.rotation = rotation
        self.timeStampNs = timeStampNs
    }
}

// MARK: - Capture

public protocol RTCVideoCapturerDelegate: NSObjectProtocol {
    func capturer(_ capturer: RTCVideoCapturer, didCapture frame: RTCVideoFrame)
}

/// Stand-in for the WebRTC capturer base class.
public class RTCVideoCapturer: NSObject, @unchecked Sendable {
    public weak var delegate: (any RTCVideoCapturerDelegate)?

    public init(delegate: any RTCVideoCapturerDelegate) {
        self.delegate = delegate
    }
}

/// Stand-in for the WebRTC camera capturer. It never starts the camera.
public final class RTCCameraVideoCapturer: RTCVideoCapturer {
    public let captureSession: AVCaptureSession

    public init(
        delegate: any RTCVideoCapturerDelegate,
        captureSession: AVCaptureSession = .init()
    ) {
        self.captureSession = captureSession
        super.init(delegate: delegate)
    }

    public class func captureDevices() -> [AVCaptureDevice] { [] }

    public class func supportedFormats(
        for device: AVCaptureDevice
    ) -> [AVCaptureDevice.Format] { [] }

    public func startCapture(
        with device: AVCaptureDevice,
        format: AVCaptureDevice.Format,
        fps: Int,
        completionHandler: (@Sendable ((any Error)?) -> Void)? = nil
    ) {
        completionHandler?(nil)
    }

    public func stopCapture(completionHandler: (@Sendable () -> Void)? = nil) {
        completionHandler?()
    }

    public func preferredOutputPixelFormat() -> FourCharCode {
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }
}

/// Stand-in for the WebRTC file capturer. It never reads the file.
public final class RTCFileVideoCapturer: RTCVideoCapturer {
    public func startCapturing(
        fromFileNamed nameOfFile: String,
        onError errorBlock: ((any Error) -> Void)? = nil
    ) {}

    public func stopCapture() {}
}

// MARK: - Rendering

public enum RTCFrameBufferPolicy: Int, CustomStringConvertible, Sendable {
    case none = 0
    case wrapOnlyExistingNV12 = 1
    case copyToNV12 = 2
    case convertWithPoolToNV12 = 3
}

public enum RTCVideoRenderingBackend: Int, CustomStringConvertible,
    Sendable {
    case `default` = 0
    case sharedMetal = 1
}

public protocol RTCVideoRenderer: NSObjectProtocol {
    func setSize(_ size: CGSize)
    func renderFrame(_ frame: RTCVideoFrame?)
}

public protocol RTCVideoViewDelegate: AnyObject {
    func videoView(
        _ videoView: any RTCVideoRenderer,
        didChangeVideoSize size: CGSize
    )
}

/// Stand-in for the WebRTC rendering view. It stays empty.
open class RTCVideoRenderingView: UIView, RTCVideoRenderer {
    public weak var delegate: (any RTCVideoViewDelegate)?
    public var videoContentMode: UIView.ContentMode = .scaleAspectFit
    public var isEnabled = true
    public var rotationOverride: NSValue?
    public var maxInFlightFrames = 1
    public var renderingBackend: RTCVideoRenderingBackend = .default

    open nonisolated func setSize(_ size: CGSize) {}

    open nonisolated func renderFrame(_ frame: RTCVideoFrame?) {}
}

/// Stand-in for the WebRTC Picture in Picture renderer. It stays empty.
public final class RTCPictureInPictureVideoRenderer: UIView, RTCVideoRenderer {
    public weak var delegate: (any RTCVideoViewDelegate)?
    public var isEnabled = true
    public var videoGravity: AVLayerVideoGravity = .resizeAspect
    public var resizesFramesToRendererSize = false

    public nonisolated func setSize(_ size: CGSize) {}

    public nonisolated func renderFrame(_ frame: RTCVideoFrame?) {}
}

// MARK: - Codecs

/// Stand-in for the WebRTC video codec description.
public final class RTCVideoCodecInfo: NSObject {
    public let name: String
    public let parameters: [String: String]
    public let scalabilityModes: [String]

    public init(
        name: String,
        parameters: [String: String]? = nil,
        scalabilityModes: [String]? = nil
    ) {
        self.name = name
        self.parameters = parameters ?? [:]
        self.scalabilityModes = scalabilityModes ?? []
    }
}

// MARK: - Data channels

public enum RTCDataChannelState: Int, CustomStringConvertible, Sendable {
    case connecting = 0
    case open = 1
    case closing = 2
    case closed = 3
}

/// Stand-in for the WebRTC data channel. It has no initializer: an audio-only
/// peer connection never opens one.
public final class RTCDataChannel: NSObject, Encodable {
    override private init() {}

    public var label: String { "" }
    public var isOrdered: Bool { false }
    public var maxPacketLifeTime: UInt16 { 0 }
    public var maxRetransmits: UInt16 { 0 }
    public var `protocol`: String { "" }
    public var isNegotiated: Bool { false }
    public var channelId: Int32 { -1 }
    public var readyState: RTCDataChannelState { .closed }
    public var bufferedAmount: UInt64 { 0 }
}

// MARK: - Logging

/// Stand-in for the WebRTC log callback. An audio-only StreamWebRTC is built
/// without log output, so the handler is never called.
public final class RTCCallbackLogger: NSObject {
    public var severity: RTCLoggingSeverity = .info

    public func start(messageHandler handler: ((String) -> Void)?) {}

    public func stop() {}
}

#endif

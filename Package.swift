// swift-tools-version:5.10

import Foundation
import PackageDescription

// The local StreamWebRTC is an audio-only build: no video, data channel,
// frame encryption or logger classes.
let audioOnly: [SwiftSetting] = [.define("STREAM_AUDIO_ONLY")]

let package = Package(
    name: "StreamVideo",
    defaultLocalization: "en",
    platforms: [.iOS(.v13)],
    products: [
        .library(
            name: "StreamVideo",
            targets: ["StreamVideo"]
        ),
        .library(
            name: "StreamVideoSwiftUI",
            targets: ["StreamVideoSwiftUI"]
        ),
        .library(
            name: "StreamVideoUIKit",
            targets: ["StreamVideoUIKit"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", "1.38.0"..."1.39.0"),
        // Audio-only StreamWebRTC, built locally from GetStream/webrtc.
        .package(path: "../stream-video-swift-webrtc"),
        .package(url: "https://github.com/GetStream/stream-core-swift.git", from: "0.16.0")
    ],
    targets: [
        .target(
            name: "StreamVideo",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "StreamWebRTC", package: "stream-video-swift-webrtc"),
                .product(name: "StreamCore", package: "stream-core-swift")
            ],
            swiftSettings: audioOnly
        ),
        .target(
            name: "StreamVideoSwiftUI",
            dependencies: ["StreamVideo"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: audioOnly
        ),
        .target(
            name: "StreamVideoUIKit",
            dependencies: ["StreamVideo", "StreamVideoSwiftUI"],
            swiftSettings: audioOnly
        )
    ]
)

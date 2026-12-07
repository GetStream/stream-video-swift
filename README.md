# StreamVideo iOS

<p align="center">
  <a href="https://www.swift.org/package-manager/"><img src="https://img.shields.io/badge/SPM-compatible-green" /></a>
</p>
<p align="center">
  <a href="https://getstream.io/video/docs/ios/"><img src="https://img.shields.io/badge/iOS-13%2B-lightblue" /></a>
  <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-5.9%2B-orange.svg" /></a>
</p>
<p align="center">
  <img id="stream-video-label" alt="StreamVideo" src="https://img.shields.io/badge/StreamVideo-8.07%20MB-blue"/>
  <img id="stream-video-swiftui-label" alt="StreamVideoSwiftUI" src="https://img.shields.io/badge/StreamVideoSwiftUI-2.48%20MB-blue"/>
  <img id="stream-video-uikit-label" alt="StreamVideoUIKit" src="https://img.shields.io/badge/StreamVideoUIKit-2.6%20MB-blue"/>
  <img id="stream-web-rtc-label" alt="StreamWebRTC" src="https://img.shields.io/badge/StreamWebRTC-12.48%20MB-blue"/>
</p>
<p align="center">
  <a href="https://deepwiki.com/GetStream/stream-video-swift"><img src="https://deepwiki.com/badge.svg" alt="Ask DeepWiki"></a>
</p>

![Stream Video for iOS Header image](https://github.com/GetStream/stream-video-swift/assets/12433593/e4a44ae5-a8eb-4ac7-8910-28187aa011f6)

This is the official iOS SDK for StreamVideo, a platform for building apps with video and audio calling support. The repository includes a low-level SDK and a set of reusable UI components, available in both UIKit and SwiftUI.

## Current Version

**v1** is the current major version. Read the [documentation](https://getstream.io/video/docs/ios/), and find the latest release on the [releases page](https://github.com/GetStream/stream-video-swift/releases).

Newer features include:

- **Closed captions and transcriptions**
- **Noise cancellation**
- **Picture in picture**
- **Livestreaming**: host and watch livestreams, with HLS and RTMP
- **Ringing calls** with CallKit
- **Video filters**, such as background blur
- **End-to-end encryption**
- **High-fidelity audio**
- **Speaking while muted** detection

## Quick Links

- [Video & Audio Calling Tutorial](https://getstream.io/video/sdk/ios/tutorial/video-calling/)
- [AI Agent Skills](https://getstream.io/agent-skills/docs/skills/stream-swift/) for Claude Code, Cursor, and Codex
- [MCP Server](https://mcp.getstream.io/mcp)
- [Documentation](https://getstream.io/video/docs/ios/)

## What is Stream?

Stream Video is a set of SDKs and a backend API for adding in-app video calling, audio calls, audio rooms and livestreaming to your app. The SDKs include UI components and call state handling, and calls run on Stream's global edge network.

With Stream's video components, you can use our SDK to build in-app video calling, audio rooms, audio calls, or live streaming. The best place to get started is with our tutorials:

- [Video & Audio Calling Tutorial](https://getstream.io/video/sdk/ios/tutorial/video-calling/)
- [Audio Rooms Tutorial](https://getstream.io/video/sdk/ios/tutorial/audio-room/)
- [Livestreaming Tutorial](https://getstream.io/video/sdk/ios/tutorial/livestreaming/)

Stream provides UI components and state handling that make it easy to build video calling for your app. All calls run on Stream's network of edge servers around the world, ensuring optimal latency and reliability.

## 👩‍💻 Free for Makers 👨‍💻

Stream is free for most side and hobby projects. To qualify, your project/company needs to have < 5 team members and < $10k in monthly revenue. Makers get $100 in monthly credit for video for free.

## 💡Supported Features💡

Here are some of the features we support:

- Developer experience: Great SDKs, docs, tutorials and support so you can build quickly
- Edge network: Servers around the world ensure optimal latency and reliability
- Chat: Stored chat, reactions, threads, typing indicators, URL previews etc
- Security & Privacy: Based in USA and EU, Soc2 certified, GDPR compliant
- Dynascale: Automatically switch resolutions, fps, bitrate, codecs and paginate video on large calls
- Screen sharing
- Picture in picture support
- Active speaker
- Custom events
- Geofencing
- Notifications and ringing calls
- Opus DTX & Red for reliable audio
- Webhooks & SQS
- Backstage mode
- Flexible permissions system
- Joining calls by ID, link or invite
- Enabling and disabling audio and video when in calls
- Flipping, Enabling and disabling camera in calls
- Enabling and disabling speakerphone in calls
- Push notification providers support
- Call recording
- Broadcasting to HLS
- Noise cancellation

Check our [docs](https://getstream.io/video/docs/ios/) to get more details about the supported features and integration guides.

## Repo Overview 😎

This repository contains the following parts:
- low-level client for calling (can be used standalone if you want to build your own UI)
- SwiftUI SDK (UI components developed in SwiftUI)
- UIKit SDK (wrappers for easier usage in UIKit apps)

### Working in this repository

| Location | Purpose |
| --- | --- |
| `Sources/` | SDK modules: StreamVideo, StreamVideoSwiftUI, and StreamVideoUIKit. |
| `StreamVideoTests/`, `StreamVideoSwiftUITests/`, `StreamVideoUIKitTests/` | SDK tests and snapshots. |
| `DemoApp/`, `DemoAppUIKit/`, `CallIntent/`, `ScreenSharing/` | Sample apps and their extensions. |
| `SwiftUIDemoAppUITests/`, `TestTools/`, `DocumentationTests/` | Demo UI tests, shared test helpers, and documentation examples. |
| `fastlane/`, `Scripts/`, `.github/` | Build, test, generation, and release automation. |

Start with [repository guidance](AGENTS.md) for shared conventions.
The [development](skills/development/SKILL.md), [test](skills/test/SKILL.md),
[review](skills/review/SKILL.md), [release](skills/release/SKILL.md), and
[profile](skills/profile/SKILL.md) skills describe each workflow.
These files travel with the checkout. They require no agent plugin.
If your agent does not discover `skills/`, include the relevant file path
in your request.
The [optional setup guide](skills/setup.md) explains companion skills and
installation choices for your agent.

### Main Principles

- Progressive disclosure: The SDK can be used easily with very minimal knowledge of it. As you become more familiar with it, you can dig deeper and start customizing it on all levels.
- Swift native API: Uses Swift's powerful language features to make the SDK usage easy and type-safe.
- Familiar behavior: The UI elements are good platform citizens and behave like native elements; they respect `tintColor`, padding, light/dark mode, dynamic font sizes, etc.
- Fully open-source implementation: You have access to the complete source code of the SDK on GitHub.

### Low-Level Client

The low-level client is used for establishing audio and video calls. It integrates with Stream's backend infrastructure, and implements the WebRTC protocol.

Here are the most important components that the low-level client provides:
- `StreamVideo` - the main SDK object.
- `Call` - an object that provides info about the call state, as well as methods for updating it.

#### StreamVideo

This is the main object for interfacing with the low-level client. It needs to be initialized with an API key and a user/token, before the SDK can be used.

```swift
let streamVideo = StreamVideo(
    apiKey: "key1",
    user: user.userInfo,
    token: user.token,
    videoConfig: VideoConfig(),
    tokenProvider: { result in
      yourNetworkService.loadToken(completion: result)
    }
)
```

#### Call

The `Call` class provides all the information about the call, such as its participants, whether the call is being recorded, etc. It also provides methods to perform standard actions available during a call, such as muting/unmuting users, sending reactions, changing the camera input, granting permissions, recording, etc.

You get a `Call` from `StreamVideo` with `func call(callType: String, callId: String, callSettings: CallSettings? = nil) -> Call`, for example `streamVideo.call(callType: "default", callId: "123")`. This doesn't create the call on the backend yet: call `join(create: true)` to create and join it, or `create(memberIds:)` to create it with members.

### SwiftUI SDK

The SwiftUI SDK provides out of the box UI components, ready to be used in your app.

The simplest way to add calling support to your hosting view is to attach the `CallModifier`:

```swift
struct CallView: View {

    @StateObject var viewModel: CallViewModel

    init() {
        _viewModel = StateObject(wrappedValue: CallViewModel())
    }

    var body: some View {
        HomeView(viewModel: viewModel)
            .modifier(CallModifier(viewModel: viewModel))
    }
}

```

You can customize the look and feel of the screens presented in the calling flow, by implementing the corresponding methods in our `ViewFactory`.

Most of our components are public, so you can use them as building blocks if you want to build your custom UI.

All the texts, images, fonts and sounds used in the SDK are configurable via our `Appearance` class, to help you brand the views to be inline with your hosting app.

### UIKit SDK

The UIKit SDK provides UIKit wrappers around the SwiftUI views. Its main integration point is the `CallViewController` which you can easily push in your navigation stack, or add as a modal screen.

```swift
private func didTapStartButton() {
    let next = CallViewController.make(with: callViewModel)
    next.modalPresentationStyle = .fullScreen
    next.startCall(
            callType: "default",
            callId: callId,
            members: members
        )
    self.navigationController?.present(next, animated: true)
}
```

The `CallViewController` is created with a `CallViewModel` - the same one used in our SwiftUI SDK.

At the moment, all the customizations in the UIKit SDK, need to be done in SwiftUI.

## Chat SDK

We also offer [Chat SDK](https://github.com/GetStream/stream-chat-swift) that seamlessly integrates with our Video SDK. To find out more about this product, please check our [docs](https://getstream.io/chat/docs/ios/).

## Roadmap

The Video roadmap and changelog are on the [Roadmap & Changelog](https://getstream.io/video/docs/api/roadmap-and-changelog/) page and in [GitHub discussion #127](https://github.com/GetStream/protocol/discussions/127).

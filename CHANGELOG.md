# StreamVideo iOS SDK CHANGELOG

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

# 2.0.0

### ✅ Added
- UI has been redesigned with the Stream Design System

### 🔄 Changed
- The `Appearance` object has been replaced with `VideoAppearance` object
- `ViewFactory` methods now take an `options` argument

# Upcoming

### ✅ Added
- Add `Call.leaveAndWait(initiator:reason:)`, which returns when the SDK has released the call. [#1532](https://github.com/GetStream/stream-video-swift/pull/1532)
- Add `CallNotification.leaveReasonUserInfoKey` and `CallNotification.activeCallReplacedReason` for `CallNotification.callEnded`. [#1503](https://github.com/GetStream/stream-video-swift/pull/1503)
- Add `Call.setMaxConsecutiveNegotiationFailures(_:)` to set how many consecutive publish negotiation rejections end the call. [#1499](https://github.com/GetStream/stream-video-swift/pull/1499)
- Add the `OwnCapability` values `sendClosedCaptionsCall`, `startFrameRecordCall`, `stopFrameRecordCall`, `startIndividualRecordCall`, `stopIndividualRecordCall`, `startRawRecordCall` and `stopRawRecordCall`. [#1387](https://github.com/GetStream/stream-video-swift/pull/1387)
- Add the `TranscriptionSettingsLanguage` and `TranscriptionSettingsRequestLanguage` values `bg`, `et`, `sk` and `sl`. [#1387](https://github.com/GetStream/stream-video-swift/pull/1387)
- Accepting, rejecting and joining a ringing call now send the ring id, so the backend can match each answer to its ring. [#1512](https://github.com/GetStream/stream-video-swift/pull/1512)
- Add `followRecording` to the HLS settings, `qualityGrade` to `CallStatsReportSummaryResponse` and `model` to `CallTranscription`. [#1526](https://github.com/GetStream/stream-video-swift/pull/1526)
- Add `Call.setVideoCaptureSession(_:)` to supply the `AVCaptureSession` of the call's camera. [#1541](https://github.com/GetStream/stream-video-swift/pull/1541)
- Add the `OwnCapability` value `transcodeCall` and the `PlaybackResponseReason` values `aboveMax` and `platformCapacity`. [#1526](https://github.com/GetStream/stream-video-swift/pull/1526)

### 🐞 Fixed
- Leaving a call while it joins no longer lets the join continue. [#1532](https://github.com/GetStream/stream-video-swift/pull/1532)
- Video, call state and leaving now work after you leave a call and join the same `Call` object again. [#1538](https://github.com/GetStream/stream-video-swift/pull/1538)
- Stopped audio no longer restarts, and a muted microphone stays muted, after the audio engine fails to start. [#1515](https://github.com/GetStream/stream-video-swift/pull/1515)
- The audio session now deactivates at the end of a call when playout failed to start. [#1515](https://github.com/GetStream/stream-video-swift/pull/1515)
- Joining another call now leaves the current call before starting the new join. [#1503](https://github.com/GetStream/stream-video-swift/pull/1503)
- A call now leaves with the reason `repeated_negotiation_failures` when the SFU keeps rejecting published tracks, instead of staying joined without outgoing media. [#1499](https://github.com/GetStream/stream-video-swift/pull/1499)
- A second call answered through CallKit now uses the speaker when requested. [#1518](https://github.com/GetStream/stream-video-swift/pull/1518)
- Local video now starts when a call is joined after Picture-in-Picture was used, without a camera toggle. [#1510](https://github.com/GetStream/stream-video-swift/pull/1510)

### 🔄 Changed
- **Breaking:** The minimum supported version is now iOS 15, and the package requires Swift 6.0 (Xcode 16). [#1528](https://github.com/GetStream/stream-video-swift/pull/1528)
- **Breaking:** Remove `CallContainer_iOS13`, `IncomingCallView_iOS13`, `LobbyView_iOS13`, `LocalParticipantViewModifier_iOS13`, `BackportStateObject`, `PublishedObject` and the `View.onChange(of:perform:)` backport. Use the types without the `_iOS13` suffix and the SwiftUI equivalents. [#1528](https://github.com/GetStream/stream-video-swift/pull/1528)
- `activeCall` is now `nil` while a new call replaces the current call. [#1503](https://github.com/GetStream/stream-video-swift/pull/1503)
- String enums in the API models, such as `OwnCapability`, are now `RawRepresentable` classes with a static property for each value. [#1387](https://github.com/GetStream/stream-video-swift/pull/1387)
- Unknown server values keep their `rawValue` and no longer decode as `.unknown`. [#1387](https://github.com/GetStream/stream-video-swift/pull/1387)
- `IngressAudioEncodingOptionsRequestChannels` and `IngressSourceRequestFps` are now typealiases of `Int`, so `._1`, `._2`, `._30` and `._60` no longer compile. Use `Int` values instead. [#1387](https://github.com/GetStream/stream-video-swift/pull/1387)
- Updated WebRTC to 156.0.12. [#1515](https://github.com/GetStream/stream-video-swift/pull/1515)
- The camera of `LobbyView` now stays on when you join. [#1541](https://github.com/GetStream/stream-video-swift/pull/1541)
- Deprecate `ReportHLSStatsRequest.timestamp`, which the backend ignores. [#1526](https://github.com/GetStream/stream-video-swift/pull/1526)

# [1.59.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.59.0)
_December 18, 2026_

### ✅ Added
- Add `LivestreamPlayer.JoinPolicy.live`, which joins when the livestream goes live and again after each restart, and `onDismiss` to close the player screen. [#1481](https://github.com/GetStream/stream-video-swift/pull/1481)

### 🐞 Fixed
- Keep the content of `onReceive` with an optional publisher when the publisher appears or goes. Before, SwiftUI rebuilt the content, for example the call screen under `onCallEnded`. [#1481](https://github.com/GetStream/stream-video-swift/pull/1481)
- Publishing simulcast video no longer fails when the SFU rejects layers with duplicate quality. [#1496](https://github.com/GetStream/stream-video-swift/pull/1496)
- Remote video is requested in pixels instead of points, so the SFU sends sharper video. [#1490](https://github.com/GetStream/stream-video-swift/pull/1490)
- A call answered from the lock screen now sends video muted until the app is in the foreground. [#1491](https://github.com/GetStream/stream-video-swift/pull/1491)
- Leaving a call no longer sends ICE restart and subscription update requests to the closed session. [#1492](https://github.com/GetStream/stream-video-swift/pull/1492)
- Other participants now see the user leave when the app is terminated during a call. [#1493](https://github.com/GetStream/stream-video-swift/pull/1493)
- Picture-in-Picture now starts and stays open when the app goes to the background. [#1495](https://github.com/GetStream/stream-video-swift/pull/1495)
- Local video now starts when a call is joined after Picture-in-Picture was used, without a camera toggle. [#1510](https://github.com/GetStream/stream-video-swift/pull/1510)

### 🔄 Changed
- Updated WebRTC to 156.0.10. [#1520](https://github.com/GetStream/stream-video-swift/pull/1520)
- `LivestreamPlayer` no longer shows its controls on the error view. Give the viewer your own way to leave the screen. [#1481](https://github.com/GetStream/stream-video-swift/pull/1481)

# [1.58.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.58.1)
_December 09, 2026_

### 🐞 Fixed
- Stop joining a call from CallKit when accepting it fails or the call ends before it is accepted. [#1476](https://github.com/GetStream/stream-video-swift/pull/1476)
- Leaving a call while it reconnects now ends the call and releases media. [#1475](https://github.com/GetStream/stream-video-swift/pull/1475)
- Audio session policy updates made before CallKit activates the call now wait for the activation. [#1474](https://github.com/GetStream/stream-video-swift/pull/1474)
- A call joined in the app keeps its audio when an earlier CallKit call ends. [#1477](https://github.com/GetStream/stream-video-swift/pull/1477)

### 🔄 Changed

# [1.58.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.58.0)
_December 04, 2026_

### ✅ Added
- Audio session policies can set other-audio ducking on `AudioSessionConfiguration`. The default matches the current voice-processing ducking. [#1441](https://github.com/GetStream/stream-video-swift/pull/1441)
- Add HLS playback for livestreams. Opt in with `enableHLSPlayback` when you join. [#1408](https://github.com/GetStream/stream-video-swift/pull/1408), [#1409](https://github.com/GetStream/stream-video-swift/pull/1409), [#1445](https://github.com/GetStream/stream-video-swift/pull/1445), [#1448](https://github.com/GetStream/stream-video-swift/pull/1448), [#1463](https://github.com/GetStream/stream-video-swift/pull/1463), [#1465](https://github.com/GetStream/stream-video-swift/pull/1465)

### 🐞 Fixed
- Report the microphone level to VoiceOver as one value. [#1444](https://github.com/GetStream/stream-video-swift/pull/1444)
- Turning the camera off now stops outgoing video even if the server rejects the request or video permission has been revoked. [#1452](https://github.com/GetStream/stream-video-swift/pull/1452)
- Failed API requests no longer write the user token to the logs. [#1451](https://github.com/GetStream/stream-video-swift/pull/1451)
- Keep the lobby microphone level meter running when a new client or the audio device module reports its initial state. [#1412](https://github.com/GetStream/stream-video-swift/pull/1412)
- Keep recording when other audio session state changes and the audio session category stays the same. [#1434](https://github.com/GetStream/stream-video-swift/pull/1434)
- Stop the microphone level meter when a call ends right after it starts. [#1436](https://github.com/GetStream/stream-video-swift/pull/1436)
- Keep the microphone off after the lobby closes without a call. [#1437](https://github.com/GetStream/stream-video-swift/pull/1437)
- Stop restarting an active recording when other audio session state changes. [#1439](https://github.com/GetStream/stream-video-swift/pull/1439)
- Fix a rare crash or missed SFU connection state update when a call joins. [#1416](https://github.com/GetStream/stream-video-swift/pull/1416)
- Stop reading the audio session state after a call ends. [#1462](https://github.com/GetStream/stream-video-swift/pull/1462)
- Fix a rare hang when a call sets up or tears down its audio session. [#1467](https://github.com/GetStream/stream-video-swift/pull/1467)

### 🔄 Changed

# [1.57.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.57.0)
_November 18, 2026_

### ✅ Added
- `String.audioCall`, the identifier of the built-in `audio_call` call type, for 1:1 and group voice calls that ring and can't be reused once they have ended. [#1385](https://github.com/GetStream/stream-video-swift/pull/1385)
- `String.agent`, the identifier of the built-in `agent` call type, for conversations between a user and an AI agent. [#1385](https://github.com/GetStream/stream-video-swift/pull/1385)
- Add 51 properties to 33 API models. For example: `CallResponse.translating`, `CallSettingsResponse.lifecycle`, `CallIngressResponse.srt` and `whip`, `translation` and `speechSegmentConfig` on `TranscriptionSettings`, and the composite, individual and raw recording options on `GoLiveRequest` and `StopLiveRequest`. [#1397](https://github.com/GetStream/stream-video-swift/pull/1397)

### 🐞 Fixed

- Restore the microphone after a background interruption, and after an interruption that ends while the app is in the foreground. [#1430](https://github.com/GetStream/stream-video-swift/pull/1430)
- Restart the microphone when another part of the app deactivates the audio session during a call. [#1406](https://github.com/GetStream/stream-video-swift/pull/1406)
- Leave a livestream when the SFU reports that the live segment ended, unless the user can join backstage. A user who can join backstage follows the SFU reconnect strategy. [#1400](https://github.com/GetStream/stream-video-swift/pull/1400)
- Mark the call as backstage when the SFU reports that the live segment ended. [#1400](https://github.com/GetStream/stream-video-swift/pull/1400)
- Record `liveEndedAt` when the SFU reports that the live segment ended. [#1400](https://github.com/GetStream/stream-video-swift/pull/1400)
- Leave a livestream when backstage is disabled, even if the user can join backstage. [#1400](https://github.com/GetStream/stream-video-swift/pull/1400)
- Apply and clear a video background after reconnection. The rebuilt publisher uses the capture session that stayed open. [#1402](https://github.com/GetStream/stream-video-swift/pull/1402)
- Apply the loudspeaker when call settings request it, after an idle route already reported Speaker. [#1395](https://github.com/GetStream/stream-video-swift/pull/1395)

### 🔄 Changed

- Updated WebRTC to 156.0.7. [#1425](https://github.com/GetStream/stream-video-swift/pull/1425)
- Deprecate `GoLiveRequest.startRtmpBroadcasts`, `OwnUserResponse.pushNotifications`, `PushNotificationSettingsResponse`, and `revokeTokensIssuedBefore` on `OwnUserResponse`, `UserResponse` and `UserEventPayload`. The video API no longer has them. The response fields are always `nil`, and the API ignores `startRtmpBroadcasts`. Deprecate `Call.goLive(startRtmpBroadcasts:)`; use `goLive(startHls:startRecording:startTranscription:)` instead. [#1378](https://github.com/GetStream/stream-video-swift/pull/1378)
- Remove 20 unused API models that no endpoint or event returns, for example `AggregatedStats`, `UserStats` and `VideoResolution`. [#1378](https://github.com/GetStream/stream-video-swift/pull/1378)
- Remove the public `CodingKeys` enums from the API models to reduce binary size. The models encode and decode the same JSON as before. [#1379](https://github.com/GetStream/stream-video-swift/pull/1379)
- API models now conform only to the coding direction the API uses, to reduce binary size. Request models are `Encodable`, and response and event models are `Decodable`. [#1381](https://github.com/GetStream/stream-video-swift/pull/1381)
- The public initializers of some API models take new required arguments, for example `CallRecording` and `CallResponse`. [#1397](https://github.com/GetStream/stream-video-swift/pull/1397)
- `IngressAudioEncodingOptionsRequest.channels` and `IngressSourceRequest.fps` are now `Int`, and the `IngressAudioEncodingOptionsRequestChannels` and `IngressSourceRequestFps` enums are deprecated. [#1397](https://github.com/GetStream/stream-video-swift/pull/1397)
- API model properties are now `let` constants, and the models are `Sendable` without `@unchecked`. To change a value, create a new model. [#1390](https://github.com/GetStream/stream-video-swift/pull/1390)

### 🐞 Fixed

- Start the microphone when CallKit activates a call that was accepted while another call still owned audio. [#1394](https://github.com/GetStream/stream-video-swift/pull/1394)

# [1.56.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.56.1)
_October 28, 2026_

### 🐞 Fixed

- Release the microphone after hang-up when the app creates a new `StreamVideo` client between calls. [#1382](https://github.com/GetStream/stream-video-swift/pull/1382)

# [1.56.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.56.0)
_October 27, 2026_

### 🐞 Fixed

- Fix a crash during `StreamVideo.connect()` (`Fatal error: Received an output without requesting demand`) by requiring StreamCore 0.16.0, whose timer publisher now honors Combine demand. [#1376](https://github.com/GetStream/stream-video-swift/pull/1376)
- Outgoing ring requests now fail when no coordinator connection is available, so callers do not start a ring without receiving its events. [#1373](https://github.com/GetStream/stream-video-swift/pull/1373)
- Prevent the caller from cancelling an accepted outgoing ring. Explicit hang-up leaves locally, while timeout recovery preserves the original ring deadline. [#1374](https://github.com/GetStream/stream-video-swift/pull/1374)
- Keep locally answered CallKit calls connected when an incoming-call check finishes late or a duplicate call report arrives. [#1366](https://github.com/GetStream/stream-video-swift/pull/1366)
- Aborted join events now identify the leave source and reason. Use `Call.leave(initiator:reason:)` with typed `Call.LeaveInitiator` values such as `.user` and `.app`. Existing `leave(reason:)` calls remain compatible and report `unknown`. [#1363](https://github.com/GetStream/stream-video-swift/pull/1363)
- Cancelled call joins now discard late authentication responses instead of continuing the connection. [#1362](https://github.com/GetStream/stream-video-swift/pull/1362)
- Accepted-call events no longer make the incoming call UI reject a call that is joining on this device. [#1365](https://github.com/GetStream/stream-video-swift/pull/1365)
- Honor explicit SFU reconnect strategies and keep the call connected when an error has no reconnect instruction. [#1369](https://github.com/GetStream/stream-video-swift/pull/1369)

# [1.55.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.55.0)
_October 13, 2026_

### 🐞 Fixed

- Configure and activate audio before capture starts, and prepare call transports before capture to avoid an engine rebuild during joining. [#1355](https://github.com/GetStream/stream-video-swift/pull/1355)
- Fixed a launch crash when an iOS app that uses StreamVideo runs on Mac. [#1344](https://github.com/GetStream/stream-video-swift/issues/1344)
- Kept blocking WebRTC operations and peer connection teardown off UI and Swift concurrency threads. [#1345](https://github.com/GetStream/stream-video-swift/pull/1345)
- Old call connections now stop negotiating when reconnection cleanup begins. [#1342](https://github.com/GetStream/stream-video-swift/pull/1342)
- Calls now finish cleanup and stop reporting stats when released during hang-up. [#1328](https://github.com/GetStream/stream-video-swift/pull/1328)
- Reduced UI freezes when updating video views or logging media events. [#1346](https://github.com/GetStream/stream-video-swift/pull/1346)
- Calls no longer enter a repeated subscriber renegotiation loop after a fast reconnect, and subscriber answers identify the offer they answer. [#1343](https://github.com/GetStream/stream-video-swift/pull/1343)
- OBS video remains identified as RTMP when its track is paused and resumed, so viewers can return to the correct video source. [#1331](https://github.com/GetStream/stream-video-swift/pull/1331)
- Muting now stops outgoing audio even if the server rejects the request or speaking permission has been revoked. [#1327](https://github.com/GetStream/stream-video-swift/pull/1327)
- Stale migration callbacks no longer interrupt call recovery, and rejected state transitions preserve reconnection timers and subscriptions. [#1350](https://github.com/GetStream/stream-video-swift/pull/1350)
- Repeated video-view cleanup no longer detaches a track from a reused renderer. [#1348](https://github.com/GetStream/stream-video-swift/pull/1348)
- Failed SDP negotiations now roll back pending offers so later negotiations can succeed. A failed rollback requests call recovery. [#1352](https://github.com/GetStream/stream-video-swift/pull/1352)
- Late WebRTC callbacks no longer accept remote SDP after close or report first frames from retired track registrations. [#1349](https://github.com/GetStream/stream-video-swift/pull/1349)
- Preserved CallKit audio activation during rejoin and migration so microphone capture and playback can recover without another system activation callback. [#1351](https://github.com/GetStream/stream-video-swift/pull/1351)

# [1.54.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.54.0)
_October 01, 2026_

### ✅ Added
- Added framed AES-GCM end-to-end encryption via `Call.setE2EEManager(_:)` and `EncryptionManager`. Attach the manager before `join()`, or pass `nil` to detach it. [#1249](https://github.com/GetStream/stream-video-swift/pull/1249)
- `Call.create`, `CallViewModel.startCall`, `joinCall`, and `joinAndRingCall` accept optional `encryption` settings so get-or-create can set mode `auto-on`. [#1249](https://github.com/GetStream/stream-video-swift/pull/1249)
- `Call.getRingState(callSessionId:)` and `VideoConfig.ringStatePolling`, to tune or turn off ring state polling. [#1302](https://github.com/GetStream/stream-video-swift/pull/1302)

### 🐞 Fixed

- The joining screen now closes when answering a CallKit call fails. [#1334](https://github.com/GetStream/stream-video-swift/pull/1334)
- A caller no longer stays stuck ringing when an accept, reject, or end event is lost. [#1302](https://github.com/GetStream/stream-video-swift/pull/1302)
- Fixed a race condition when compressing WebRTC statistics concurrently. [#1311](https://github.com/GetStream/stream-video-swift/pull/1311)
- The microphone indicator in the floating local-participant view is now left-aligned when connection quality is unavailable. [#1287](https://github.com/GetStream/stream-video-swift/pull/1287)
- A join that fails with an unrecoverable error is no longer retried, and a call that failed to join is no longer reused by the next join. [#1335](https://github.com/GetStream/stream-video-swift/pull/1335)

# [1.53.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.53.0)
_September 18, 2026_

### ✅ Added
- `MicrophoneManager.setAudioBitrateProfile(_:)` switches in-call capture between voice and music (hi-fi). Requires dashboard `hifi_audio_enabled`. Music disables Apple Voice Processing and software NS/HPF, and raises the audio bitrate to 128 kbps. [#1260](https://github.com/GetStream/stream-video-swift/pull/1260)

### 🔄 Changed
- The bundled incoming call ringtone ships as AAC (`incoming.m4a`) instead of uncompressed PCM (`incoming.wav`), matching the outgoing sound. `Sounds.incomingCallSound` now defaults to `"incoming.m4a"`. Apps that replace `Sounds.incomingCallSound` are unaffected; apps that only override `Sounds.bundle` need an `incoming.m4a` in their bundle.

### 🐞 Fixed
- Mute/unmute while music mode is on no longer chops or delays published audio. Switching to music rebuilds the local audio source with NS/HPF off, so unmute republish no longer restores software processing while Voice Processing is still disabled. Mute still unpublishes the track.

# [1.52.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.52.0)
_September 09, 2026_

### ✅ Added
- Added support for Xcode 27. [#1263](https://github.com/GetStream/stream-video-swift/pull/1263)
- `StreamVideo.getEdges()` returns the list of edges (datacenters) available for hosting calls [#1247](https://github.com/GetStream/stream-video-swift/pull/1247).
- `Call.deleteRecording(callSessionId:filename:)` for deleting a recording of a call session [#1244](https://github.com/GetStream/stream-video-swift/pull/1244).
- Added `Call.delete(hard:)` for deleting a call. [#1243](https://github.com/GetStream/stream-video-swift/pull/1243)
- `CallDeletedEvent` now updates `Call.state` instead of being ignored. [#1243](https://github.com/GetStream/stream-video-swift/pull/1243)
- `Call.startFrameRecording(recordingExternalStorage:)` and `Call.stopFrameRecording()`, along with the `CallState.frameRecordingStatus` property that tracks frame recording for the active call. [#1246](https://github.com/GetStream/stream-video-swift/pull/1246)
- `Call.stopAllRTMPBroadcasts()` to stop every RTMP-out broadcast of a call in one call [#1245](https://github.com/GetStream/stream-video-swift/pull/1245).

### 🐞 Fixed
- Mid-call permission changes from the SFU are now applied on `Call.state.ownCapabilities`, instead of the `callGrantsUpdated` event being ignored. [#1250](https://github.com/GetStream/stream-video-swift/pull/1250)
- After a WebSocket reconnect during ringing, the SDK reloads the ringing call and applies accept, reject, or end from the refreshed session so the caller is not stuck on stale local state. [#1253](https://github.com/GetStream/stream-video-swift/pull/1253)
- Transient peer-connection disconnections no longer trigger an immediate full rejoin, allowing the existing ICE restart flow to recover the session. [#1231](https://github.com/GetStream/stream-video-swift/pull/1231)
- `CallParticipant.withUpdated(...)` no longer resets `source` to `.webRTCUnspecified`, which previously broke the `videoIngressSource` and `participantSource` sort comparators after any participant update. `source` is now also part of `CallParticipant` equality. [#1251](https://github.com/GetStream/stream-video-swift/pull/1251)
- Fast reconnects no longer report a duration of zero in SFU telemetry. The `.fast` branch of the join telemetry shadowed the value that carried the elapsed time, so `timeSeconds` was always `0`. [#1255](https://github.com/GetStream/stream-video-swift/pull/1255)
- `Call.collectUserFeedback(rating:reason:custom:)` now reports the call's user session id, so feedback can be correlated with the call session and its stats on the backend. The id is retained after the call ends, which makes it available to post-call rating screens. [#1254](https://github.com/GetStream/stream-video-swift/pull/1254)

### 🔄 Changed
- `defaultSortPreset` and `speakerLayoutSortPreset` now rank screensharing participants above pinned ones. Previously a pinned participant would lead the call even while somebody else was sharing their screen. [#1256](https://github.com/GetStream/stream-video-swift/pull/1256)

# [1.51.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.51.0)
_August 13, 2026_

### 🐞 Fixed
- Prevent CallKit-driven joins from disconnecting and rejoining while waiting for audio-session activation. [#1218](https://github.com/GetStream/stream-video-swift/pull/1218)
- Fixed a crash caused by completing a PushKit VoIP notification before CallKit finished reporting its incoming call. [#1221](https://github.com/GetStream/stream-video-swift/pull/1221)
- Fixed a crash that could occur when setting up call participant observation from a background thread. [#1225](https://github.com/GetStream/stream-video-swift/pull/1225)
- Fixed microphone state restoration after joining or resuming a call, and prevented participant video rendering from blocking the main thread while querying WebRTC track state. [#1237](https://github.com/GetStream/stream-video-swift/pull/1237)

### 🔄 Changed

# [1.50.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.50.1)
_July 31, 2026_

### 🐞 Fixed
- Fixed the SPM resolution failure in 1.50.0 for version-pinned integrations, by pinning StreamCore to a released version instead of a branch. [#1215](https://github.com/GetStream/stream-video-swift/pull/1215)

# [1.50.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.50.0)
_July 29, 2026_

### 🐞 Fixed
- Fixed camera flips reverting to the front camera during active calls. [#1206](https://github.com/GetStream/stream-video-swift/pull/1206)
- Hanging up an outgoing call right after starting it now reliably stops the callee from ringing. [#1207](https://github.com/GetStream/stream-video-swift/pull/1207)

### 🔄 Changed
- Drop CocoaPods and XCFrameworks support. [#1210](https://github.com/GetStream/stream-video-swift/pull/1210), [#1213](https://github.com/GetStream/stream-video-swift/pull/1213)

# [1.49.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.49.0)
_July 08, 2026_

### 🐞 Fixed
- Fixed a crash that could occur when starting a new ringing call replaced a previous one that was still ringing. [#1184](https://github.com/GetStream/stream-video-swift/pull/1184)
- Fixed an audio crash that could occur when the audio device module was updated from multiple threads at the same time. [#1179](https://github.com/GetStream/stream-video-swift/pull/1179)
- Local video could fail to start when joining a call if the camera capture session stopped unexpectedly (e.g. after a capture-server connection loss), because the capturer did not restart it. [#1175](https://github.com/GetStream/stream-video-swift/pull/1175)
- The microphone now recovers after an audio-session interruption ends while the app is backgrounded, instead of staying silent (recording but capturing nothing) until you leave and rejoin the call. [#1174](https://github.com/GetStream/stream-video-swift/pull/1174)
- Local video sometimes failed to start when joining a call, because the publisher negotiation was debounced on the main run loop and could be delayed while the call UI was presenting.[#1173](https://github.com/GetStream/stream-video-swift/pull/1173)
- Constant audio route changes while joining a call no longer mute the microphone, so captured audio reaches the published track. [#1172](https://github.com/GetStream/stream-video-swift/pull/1172)

# [1.48.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.48.0)
_June 19, 2026_

### 🔄 Changed
- Added support for SFU-provided WebRTC degradation preferences for outgoing video and screen-share tracks.[#1153](https://github.com/GetStream/stream-video-swift/pull/1153)
- Exposed `callJoinInterceptor` on `CallKitAdapter` and `CallKitService` so CallKit-answered calls honor `CallJoinIntercepting`. [#1160](https://github.com/GetStream/stream-video-swift/pull/1160)

### 🐞 Fixed
- The CallKit system UI no longer shows a running call duration before the user is actually connected. [#1162](https://github.com/GetStream/stream-video-swift/pull/1162)

# [1.47.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.47.1)
_May 26, 2026_

### 🐞 Fixed
- An audio issue that can cause the local AVAudioEngine to fail to initialise.[#1148](https://github.com/GetStream/stream-video-swift/pull/1148)
- Prevent calls from advancing from stale WebRTC join work after the connection flow has moved on. [#1150](https://github.com/GetStream/stream-video-swift/pull/1150)

# [1.47.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.47.0)
_May 22, 2026_

### ✅ Added
- Added `CreateCallOptions.highScaleLivestreamPublisherHint` so `Call.join(options: ...)` can mark publishers for high-scale livestream join routing. [#1134](https://github.com/GetStream/stream-video-swift/pull/1134)

### 🔄 Changed
- Exposed the subscribed remote `RTCAudioTrack` on `CallParticipant`. [#1136](https://github.com/GetStream/stream-video-swift/pull/1136)

# [1.46.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.46.0)
_April 20, 2026_

### 🔄 Changed
- Added optional leave reasons to `Call.leave` and `CallViewModel.hangUp`, and propagated them through the WebRTC leave flow so SFU leave requests include explicit end-of-call context. [#1100](https://github.com/GetStream/stream-video-swift/pull/1100)
- Added an optional join interception hook so apps can delay or abort call entry after the join response is applied locally. [#1108](https://github.com/GetStream/stream-video-swift/pull/1108)
- Exposed `participantAutoLeavePolicy` on `CallKitAdapter` and `CallKitService` so CallKit flows can share the same auto-leave rules as `CallViewModel`.

### 🐞 Fixed
- Prevent abrupt call endings caused by audio-session readiness timing. [#1098](https://github.com/GetStream/stream-video-swift/pull/1098)
- Prevent repeated screen-sharing permission prompts on reconnection after screen capture is denied. [#1102](https://github.com/GetStream/stream-video-swift/pull/1102)
- Prevent hanging up while a call is still joining from briefly showing the in-call UI after the join finishes in the background. [#1101](https://github.com/GetStream/stream-video-swift/pull/1101)
- Delay microphone and camera permission prompts until the app is in the foreground and the WebRTC join has completed. [#1103](https://github.com/GetStream/stream-video-swift/pull/1103)
- Prevent outgoing ringing time from being counted toward call duration. [#1106](https://github.com/GetStream/stream-video-swift/pull/1106)
- Replay buffered subscriber ICE trickles during join so remote audio does not wait for a later subscriber ICE restart before becoming audible. [#1111](https://github.com/GetStream/stream-video-swift/pull/1111)
- Fix join-call timeout caused by a `PassthroughSubject` race where the response was emitted before the subscription was established. [#1113](https://github.com/GetStream/stream-video-swift/pull/1113)
- CallKit-managed calls now respect the configured `participantAutoLeavePolicy`. [#1112](https://github.com/GetStream/stream-video-swift/pull/1112)
- Prevent `CallViewModel` from entering `.inCall` from participant updates before the call is ready, while preserving the CallKit join handoff to `.inCall`. [#1109](https://github.com/GetStream/stream-video-swift/pull/1109)
- Handle CallKit ringing edge cases by ending already-handled incoming calls with explicit leave reasons when they were answered, rejected, missed, or ended elsewhere. [#1115](https://github.com/GetStream/stream-video-swift/pull/1115)

# [1.45.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.45.0)
_March 31, 2026_

### 🔄 Changed
- Picture-in-Picture participant views no longer show the speaking decoration. [#1090](https://github.com/GetStream/stream-video-swift/pull/1090)

### 🐞 Fixed
- Require only publisher peer-connection readiness before join completion so subscriber setup can continue without blocking join state. [#1091](https://github.com/GetStream/stream-video-swift/pull/1091)
- Start SFU subscription updates earlier in the join flow and keep them active across stage transitions to improve subscriber warm-up and reduce delayed remote media on join. [#1091](https://github.com/GetStream/stream-video-swift/pull/1091)
- Use peer-connection readiness-aware joining for CallKit accepted calls so incoming-call joins do not complete before WebRTC is ready. [#1091](https://github.com/GetStream/stream-video-swift/pull/1091)
- Prevent crashes during audio filter teardown by detaching custom processing callbacks before filter release and synchronizing callback handler access. [#1089](https://github.com/GetStream/stream-video-swift/pull/1089)
- Fixed audio-room permission handling to keep microphone/camera state synchronized with `ownCapabilities` after join, grant/reject, and revoke flows. [#1093](https://github.com/GetStream/stream-video-swift/pull/1093)

# [1.44.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.44.0)
_March 19, 2026_

### ✅ Added
- Added `WebRTCJoinPolicy` to `Call.join()` so applications can delay join
  completion until publisher and subscriber peer connections are ready.

### 🔄 Changed
- Propagated publish/unpublish failures from local video and screen-share capture
  sessions instead of swallowing them after logging. [#1072](https://github.com/GetStream/stream-video-swift/pull/1072)
- The SDK will now end an outgoing call if the app moves to background while ringing. [#1078](https://github.com/GetStream/stream-video-swift/pull/1078)
- `CallViewModel` now waits briefly for peer-connection readiness before an accepted ringing call is surfaced as joined. [#1080](https://github.com/GetStream/stream-video-swift/pull/1080)

### 🐞 Fixed
- Fix call teardown ordering by posting `callEnded` only after active/ringing cleanup
  and keep `CallSession` token values in sync with `StreamVideo` token updates. [#1071](https://github.com/GetStream/stream-video-swift/pull/1071)
- Fix local mediaAdapters not reacting to changed own capabilities. [#1070](https://github.com/GetStream/stream-video-swift/pull/1070)
- Fix label color when presenting. [#1077](https://github.com/GetStream/stream-video-swift/pull/1077)
- Ensure CallKit push token updates and invalidation mutate `deviceToken` on the main actor to avoid Swift concurrency/actor-isolation issues. [#1076](https://github.com/GetStream/stream-video-swift/pull/1076)
- Ensure CallKit joins keep the answer action completion alive until WebRTC has configured the audio device module. [#1081](https://github.com/GetStream/stream-video-swift/pull/1081)
- Update incoming call acceptance to move `CallViewModel` into `.joining` before the call finishes entering, so the joining UI appears immediately. [#1079](https://github.com/GetStream/stream-video-swift/pull/1079)

# [1.43.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.43.0)
_February 27, 2026_

### 🔄 Changed
- Expose `SystemEnvironment` so that version information are publically available. [#1060](https://github.com/GetStream/stream-video-swift/pull/1060)

### 🐞 Fixed
- Ensure ringing calls are dismissed when a matching `call.ended` event is received. [#1061](https://github.com/GetStream/stream-video-swift/pull/1061)

# [1.42.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.42.0)
_February 10, 2026_

### ✅ Added
- Added support for raw and individual recording. [#1043](https://github.com/GetStream/stream-video-swift/pull/1043)

### 🔄 Changed
- Join flow now is aligned with the internal SFU connection state. [#1059](https://github.com/GetStream/stream-video-swift/pull/1059)

### 🐞 Fixed
- Speaker will now be disabled while ringing during the ringAndJoin flow. [#1059](https://github.com/GetStream/stream-video-swift/pull/1059)

# [1.41.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.41.0)
_February 02, 2026_

### ✅ Added
- Swift 6 support [#1031](https://github.com/GetStream/stream-video-swift/pull/1031)

# [1.40.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.40.0)
_January 16, 2026_

### 🐞 Fixed
- CallSettings not propagating correctly when were set using the CallViewModel **before** joining a call. [#1023](https://github.com/GetStream/stream-video-swift/pull/1023)
- An issue causing microphone to stop recording when screen was locked and `always-display-on` was enabled. [#1026](https://github.com/GetStream/stream-video-swift/pull/1026)

### 🔄 Changed
- The initializer of `AudioSessionConfiguration` is now marked as `public` to allow custom `AudioSessionPolicy` implementations. [`#1025`](https://github.com/GetStream/stream-video-swift/pull/1025)

# [1.39.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.39.0)
_December 24, 2025_

### ✅ Added
- Support for capture inApp audio during ScreenSharing sessions. [#1020](https://github.com/GetStream/stream-video-swift/pull/1020)

# [1.38.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.38.2)
_December 22, 2025_

### 🔄 Changed
- Improve reconnection logic. [#1013](https://github.com/GetStream/stream-video-swift/pull/1013)

# [1.38.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.38.1)
_December 15, 2025_

### ✅ Added
- Configuration in `CallKitAdapter` to skip calls from showing in the `Recents` app. [#1008](https://github.com/GetStream/stream-video-swift/pull/1008)

### 🐞 Fixed
- An issue causing the local participant waveform to activate while the local participant wasn't speaking. [#1009](https://github.com/GetStream/stream-video-swift/pull/1009)

# [1.38.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.38.0)
_December 09, 2025_

### ✅ Added
- Improved support for moderation events handling. [#1004](https://github.com/GetStream/stream-video-swift/pull/1004)

### 🐞 Fixed
- Pass the missing rejection reason to API calls. [#1003](https://github.com/GetStream/stream-video-swift/pull/1003)
- Mic and camera prompts showing up when not necessary. [#1005](https://github.com/GetStream/stream-video-swift/pull/1005)

# [1.37.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.37.0)
_November 28, 2025_

### ✅ Added
- A Livestream focused AudioSessionPolicy that has support for stereo playout. [#975](https://github.com/GetStream/stream-video-swift/pull/975)

# [1.36.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.36.0)
_November 19, 2025_

### ✅ Added
- Add support for ringing individual members. [#995](https://github.com/GetStream/stream-video-swift/pull/995)

### 🐞 Fixed
- Ensure SFU track and participant updates create missing participants. [#996](https://github.com/GetStream/stream-video-swift/pull/996)

# [1.35.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.35.0)
_November 05, 2025_

### ✅ Added
- SwiftUI modifiers that surface moderation blur and warning events in `CallView`. [#987](https://github.com/GetStream/stream-video-swift/pull/987)

# [1.34.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.34.2)
_October 24, 2025_

### 🔄 Changed

- Update WebRTC to 137.0.42 which brings performance improvements on video rendering. [#983](https://github.com/GetStream/stream-video-swift/pull/983)

# [1.34.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.34.1)
_October 14, 2025_

### 🐞 Fixed
- An issue that was causing the speaker to toggle nonstop. [#968](https://github.com/GetStream/stream-video-swift/pull/968)

# [1.34.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.34.0)
_October 07, 2025_

### 🔄 Changed
- Permissions prompts won't show up when moving to background for a call that has already ended but the feedback screen is visible. [#951](https://github.com/GetStream/stream-video-swift/pull/951)

# [1.33.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.33.0)
_September 15, 2025_

### 🔄 Changed
- Updated WebRTC version to 135.0.41. [#942](https://github.com/GetStream/stream-video-swift/pull/942)
- Reworked the AudioFilter pipeline to be more robust and flexible. [#942](https://github.com/GetStream/stream-video-swift/pull/942)
- **Breaking** `StreamAudioFilterProcessingModule`, `AudioFilterCapturePostProcessingModule`, `StreamAudioFilterCapturePostProcessingModule` have been removed. [#942](https://github.com/GetStream/stream-video-swift/pull/942)

# [1.32.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.32.0)
_September 08, 2025_

### ✅ Added
- When the user is missing a permission, the SDK will prompt them to accept any missing permission. [#915](https://github.com/GetStream/stream-video-swift/pull/915)
- You can now set the `ViewFactory` instance to be used from Picture-in-Picture. [#934](https://github.com/GetStream/stream-video-swift/pull/934)
- `CallParticipant` now exposes the `source` property, which can be used to distinguish between WebRTC users and ingest sources like RTMP or SIP. [#93](https://github.com/GetStream/stream-video-swift/pull/933)
- Add the user action to kick a participant from a call. [#928](https://github.com/GetStream/stream-video-swift/pull/928)

### 🔄 Changed
- Improved the LastParticipantLeavePolicy to be more robust. [#925](https://github.com/GetStream/stream-video-swift/pull/925)

# [1.31.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.31.0)
_August 21, 2025_

### 🐞 Fixed
- An issue that was causing the local participant's audio waveform visualization to stop working. [#912](https://github.com/GetStream/stream-video-swift/pull/912)
- Proximity policies weren't updating CallSettings correctly. That would cause issues where Speaker may not be reenabled or video not being stopped/restarted when proximity changes. [#913](https://github.com/GetStream/stream-video-swift/pull/913)

# [1.30.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.30.0)
_August 08, 2025_


### ✅ Added
- The SDK now handles the interruptions produced from AVCaptureSession to ensure video capturing is active when needed. [#907](https://github.com/GetStream/stream-video-swift/pull/907)

### 🐞 Fixed
- AudioSession management issues that were causing audio not being recorded during calls. [#906](https://github.com/GetStream/stream-video-swift/pull/906)

# [1.29.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.29.1)
_July 25, 2025_

### 🐞 Fixed
- An issue that caused the CallViewModel to end outgoing group calls prematurely when a participant rejected the call. [#901](https://github.com/GetStream/stream-video-swift/pull/901)

# [1.29.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.29.0)
_July 21, 2025_

### ✅ Added
- `ClientCapabilities` have been added to support remote subscriber track pause. [#888](https://github.com/GetStream/stream-video-swift/pull/888)

### 🐞 Fixed
- An issue causing a reconnection loop when connection was recoevered. [#895](https://github.com/GetStream/stream-video-swift/pull/895)

# [1.28.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.28.1)
_July 11, 2025_

### 🐞 Fixed
- Fix an issue where CallKit audio was not functioning properly. [#885](https://github.com/GetStream/stream-video-swift/pull/885)

# [1.28.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.28.0)
_July 01, 2025_

### 🔄 Changed
- Performance improvements around timers. [#877](https://github.com/GetStream/stream-video-swift/pull/877)
- Improve VideoCapturer handling [#872](https://github.com/GetStream/stream-video-swift/pull/872)

### 🐞 Fixed
- An issue causing the CallSettings to be misaligned with the UI components. [#882](https://github.com/GetStream/stream-video-swift/pull/882)

# [1.27.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.27.2)
_June 25, 2025_

### 🐞 Fixed
- Fix an issue causing video not showing in some scenarios. [#870](https://github.com/GetStream/stream-video-swift/pull/870)

# [1.27.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.27.1)
_June 25, 2025_

### 🐞 Fixed
- Reconnection loop when a user tries to rejoin an ended call but they don't have permissions to join ended calls. [#864](https://github.com/GetStream/stream-video-swift/pull/864)
- When receiving calls while the app is not running, the Call layout may appear wrong for 1:1 calls. [#863](https://github.com/GetStream/stream-video-swift/pull/863)

# [1.27.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.27.0)
_June 23, 2025_

### 🔄 Changed
- Performance improvements. [#861](https://github.com/GetStream/stream-video-swift/pull/861)

### ✅ Added
- Support for receiving stereo audio. [#860](https://github.com/GetStream/stream-video-swift/pull/860)

# [1.26.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.26.0)
_June 19, 2025_

### ✅ Added
- `UIApplication.shared.isIdleTimerDisabled` handling is now happening on the SDK, removing the need to do it on UI level. [#853](https://github.com/GetStream/stream-video-swift/pull/853)

### 🔄 Changed
- Improved behavior in bad-network conditions. [#852](https://github.com/GetStream/stream-video-swift/pull/852)

### 🐞 Fixed
- CallKit ending 1:1 calls prematurely. [#850](https://github.com/GetStream/stream-video-swift/pull/850)
- Fixed an issue that was causing confusion to the shared AudioSession object when multiple Call instances are in memory. [#852](https://github.com/GetStream/stream-video-swift/pull/852)

# [1.25.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.25.0)
_June 16, 2025_

### 🐞 Fixed
- The CallViewModel will now respect the dashboard's `CallSettings` when starting a `Call` with `ring:true` and without provided `CallSettings`. [#841](https://github.com/GetStream/stream-video-swift/pull/841)

# [1.24.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.24.0)
_June 02, 2025_

### ✅ Added
- Stats V2 reporting. [#806](https://github.com/GetStream/stream-video-swift/pull/806)
- `CallViewController` was updated to accept the `video` flag when starting a call. [#811](https://github.com/GetStream/stream-video-swift/pull/811)
- `team` property when creating calls through `CallViewModel` and/or `CallViewController` [#817](https://github.com/GetStream/stream-video-swift/pull/817)

### 🔄 Changed
- When joining a Call, if the user has an external audio device connected, we will ignore the remote `CallSettings.speakerOn = true`. [#819](https://github.com/GetStream/stream-video-swift/pull/819)
- CallKit will report correctly the rejection reason when ringing timeout is reached. [#820](https://github.com/GetStream/stream-video-swift/pull/820)

### 🐞 Fixed
- Fix a retain cycle that was causing StreamVideo to leak in projects using NoiseCancellation. [#814](https://github.com/GetStream/stream-video-swift/pull/814)
- Fix occasional crash caused inside `MicrophoneChecker`. [#813](https://github.com/GetStream/stream-video-swift/pull/813)
- Fix `video` parameter wasn't respected when creating Calls, causing CallKit notifications to always show a call as `audio`. [#818](https://github.com/GetStream/stream-video-swift/pull/818)

# [1.22.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.22.2)
_May 13, 2025_

### 🐞 Fixed
- Fix an issue that was causing CallSettings misalignment during reconnection [#810](https://github.com/GetStream/stream-video-swift/pull/810)
- Synchronize CallKit audioSession with the audioSession in the app. [#807](https://github.com/GetStream/stream-video-swift/pull/807)

# [1.22.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.22.1)
_May 08, 2025_

### 🐞 Fixed
- Fix an issue that when the app was becoming active from the application switcher, Picture-in-Picture wasn't stopped. [#803](https://github.com/GetStream/stream-video-swift/pull/803)

### 🔄 Changed
- Update OutgoingCallView to get updates from ringing call [#798](https://github.com/GetStream/stream-video-swift/pull/798)

# [1.22.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.22.0)
_May 05, 2025_

### ✅ Added
- You can now configure policies based on the the device's proximity information. Those policies can be used to toggle speaker and video. [#770](https://github.com/GetStream/stream-video-swift/pull/770)

### 🐞 Fixed
- Fix ringing flow issues. [#792](https://github.com/GetStream/stream-video-swift/pull/792)
- Fix a few points that were negatively affecting Picture-in-Picture lifecycle. [#796](https://github.com/GetStream/stream-video-swift/pull/796)

# [1.21.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.21.1)
_April 25, 2025_

### 🔄 Changed
- Improved the flow of joining a call [#747](https://github.com/GetStream/stream-video-swift/pull/747)

### 🐞 Fixed
- Fix an issue causing audio/video misalignment with the server. [#772](https://github.com/GetStream/stream-video-swift/pull/772)
- Fix an issue causing the speaker to mute when video was off. [#771](https://github.com/GetStream/stream-video-swift/pull/771)

# [1.21.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.21.0)
_April 22, 2025_

### ✅ Added
- Countdown timer and waiting participants info to the livestream player [#754](https://github.com/GetStream/stream-video-swift/pull/754)
- EventPublisher for `Call` objects. [#759](https://github.com/GetStream/stream-video-swift/pull/759)
- You can now access the `custom-data` attached on a Call object you received as incoming. [#766](https://github.com/GetStream/stream-video-swift/pull/766)

### 🔄 Changed
- `CallViewModel.callingState` transition to `.idle` just before moving to `.inCall` after the user has accepted the call. [#759](https://github.com/GetStream/stream-video-swift/pull/759)
- `AudioSession` mode wasn't configured correctly for audio-only calls. [#762](https://github.com/GetStream/stream-video-swift/pull/762)
- Updated WebRTC version to 125.6422.070 [#760](https://github.com/GetStream/stream-video-swift/pull/760)
- Picture-in-Picture improved UI and stability fixes. [#724](https://github.com/GetStream/stream-video-swift/pull/724)

### 🐞 Fixed
- Sound resources weren't loaded correctly when the SDK was linked via SPM. [#757](https://github.com/GetStream/stream-video-swift/pull/757)
- Redefined the priorities by which dashboard audio settings will be applied. [#758](https://github.com/GetStream/stream-video-swift/pull/758)

# [1.20.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.20.0)
_April 07, 2025_

### 🔄 Changed
- Updated WebRTC version to 125.6422.066 [#748](https://github.com/GetStream/stream-video-swift/pull/748)

### 🐞 Fixed
- CallKit should only handle the CallAccepted events that match the userId of the current user. [#733](https://github.com/GetStream/stream-video-swift/pull/733)
- During a reconnection/migration the current user will not be appearing twice any more. [#731](https://github.com/GetStream/stream-video-swift/pull/731)
- ParticipantsCount and AnonymousParticipantsCount weren't updating correctly. [#736](https://github.com/GetStream/stream-video-swift/pull/736)
- Fast reconnection flow was unable to recover subscriber connections. [#741](https://github.com/GetStream/stream-video-swift/pull/741)
- CallSettings weren't set correctly (either when you were passing manually or from dashboard) when a call was joined without setting the create flag to `true`. [#745](https://github.com/GetStream/stream-video-swift/pull/745)
- Resolves a potential issue that was could cause the WebSocketClient to crash when deallocating. [#746](https://github.com/GetStream/stream-video-swift/pull/746)

# [1.19.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.19.2)
_March 27, 2025_

### 🐞 Fixed
- SPM dependency for SwiftProtobuf was outdated and sometimes Xcode couldn't fetch the latest required version. [#730](https://github.com/GetStream/stream-video-swift/pull/730)

# [1.19.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.19.1)
_March 25, 2025_

### 🐞 Fixed
- Fix an issue that was keeping the Picture-in-Picture active while the app was in the foreground [#723](https://github.com/GetStream/stream-video-swift/pull/723)
- Update WebRTC to resolve a crash on HangUp [#727](https://github.com/GetStream/stream-video-swift/pull/727)

# [1.19.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.19.0)
_March 20, 2025_

### 🐞 Fixed
- Fix an issue that was stopping NoiseCancellation from being activated [#705](https://github.com/GetStream/stream-video-swift/pull/705)
- Fix an issue where SetPublisher request was firing when nothing was published [#706](https://github.com/GetStream/stream-video-swift/pull/706)
- The VideoRendererView for the localParticipant, will flip **only** the front camera feed, not the back one [#708](https://github.com/GetStream/stream-video-swift/pull/708)
- Attempt to fix a race condition caused in the MicrophoneChecker. [#718](https://github.com/GetStream/stream-video-swift/pull/718)

### ✅ Added
- Better handling for blocked users [#707](https://github.com/GetStream/stream-video-swift/pull/707)

### ✅ Added
- Expose publicly the `StreamPictureInPictureAdapter` so it can be used outside of the `CallViewModel` [#711](https://github.com/GetStream/stream-video-swift/pull/711)

# [1.18.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.18.0)
_March 06, 2025_

### ✅ Added
- Support for Swift 6 [#684](https://github.com/GetStream/stream-video-swift/pull/684)

### 🐞 Fixed
- Fix a race condition caused in the MicrophoneChecker. [#700](https://github.com/GetStream/stream-video-swift/pull/700)

# [1.17.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.17.0)
_February 14, 2025_

### ✅ Added
- You can now configure the policy used by SDK's AudioSession. `DefaultAudioSessionPolicy` is meant to be used for active participants in a call (1:1, group calls) and `OwnCapabilitiesAudioSessionPolicy` was designed to be used from call participants who don't actively participate in the call, but they may do in the future (e.g. Livestream viewers, Twitter Space listener etc)

### 🐞 Fixed
- When a call is being created from another device than the one starting the call, if you don't provide any members, the SDK will get the information from the backend [#660](https://github.com/GetStream/stream-video-swift/pull/660)
- The `OutgoingCallView` provided by the default `ViewFactory` implementation won't show the current user in the ringing member bubbles [#660](https://github.com/GetStream/stream-video-swift/pull/660)

### 🔄 Changed
- The provided `CallControls` and `CallTopView` component will now respect user's capabilities in order to show/hide the video, audio and toggleCamerat buttons. [#661](https://github.com/GetStream/stream-video-swift/pull/661) [#666](https://github.com/GetStream/stream-video-swift/pull/666)

# [1.16.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.16.0)
_January 31, 2025_

### ✅ Added
- You can now override the default `UserAvatar`, that is used across various SDK components, by using overriding the new `makeUserAvatar` method on your `ViewFactory` implementation. [#644](https://github.com/GetStream/stream-video-swift/pull/644)

### 🐞 Fixed
- Fix an issue that was causing the video capturer to no be cleaned up when the call was ended, causing the camera access system indicator to remain on while the `CallEnded` screen is visible. [#636](https://github.com/GetStream/stream-video-swift/pull/636)
- Fix an issue which was not dismissing incoming call screen if the call was accepted on another device. [#640](https://github.com/GetStream/stream-video-swift/pull/640)

# [1.15.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.15.0)
_January 14, 2025_

### ✅ Added
- CallKit availability policies allows you to control wether `Callkit` should be enabled/disabled based on different rules [#611](https://github.com/GetStream/stream-video-swift/pull/611)
- Support for setting a ringtone for CallKit calls [#628](https://github.com/GetStream/stream-video-swift/pull/628)
- Codec negotiation during calls (#606)(https://github.com/GetStream/stream-video-swift/pull/606)
- When moving to background/foreground while your video is active, if the device doesn't support [AVCaptureSession.isMultitaskingCameraAccessSupported](https://developer.apple.com/documentation/avfoundation/avcapturesession/ismultitaskingcameraaccesssupported) the SDK will mute/unmute the track to ensure that other participants have some feedback from your track. [#633](https://github.com/GetStream/stream-video-swift/pull/633)

### 🐞 Fixed
- By observing the `CallKitPushNotificationAdapter.deviceToken` you will be notified with an empty `deviceToken` value, once the object unregister push notifications. [#608](https://github.com/GetStream/stream-video-swift/pull/608)
- When a call you receive a ringing while the app isn't running (and the screen is locked), websocket connection wasn't recovered. [#600](https://github.com/GetStream/stream-video-swift/pull/600)
- Sorting order on Fullscreen Layout and Picture-in-Picture wasn't respecting dominant speaker change. [#613](https://github.com/GetStream/stream-video-swift/pull/613)

# [1.14.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.14.1)
_November 12, 2024_

### 🐞 Fixed
- When joining one call after another, the last frame of the previous call was flashing for a split second in the new call [#596](https://github.com/GetStream/stream-video-swift/pull/596)

# [1.14.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.14.0)
_November 06, 2024_

### ✅ Added
- You can now provide the incoming video quality setting for some or all participants [#571](https://github.com/GetStream/stream-video-swift/pull/571)
- You can now set the time a user can remain in the call - after their connection disrupted - while waiting for their network connection to recover [#573](https://github.com/GetStream/stream-video-swift/pull/573)
- You can now provide the preferred Video stream codec to use [#583](https://github.com/GetStream/stream-video-swift/pull/583)
- Sync microphone mute state between the SDK and CallKit [#590](https://github.com/GetStream/stream-video-swift/pull/590)

### 🐞 Fixed
- Toggling the speaker during a call wasn't always working. [#585](https://github.com/GetStream/stream-video-swift/pull/585)
- In some cases when joining a call setup wasn't completed correctly which lead in issues during the call (e.g. missing video tracks or mute state not updating). [#586](https://github.com/GetStream/stream-video-swift/pull/586)

# [1.13.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.13.0)
_October 08, 2024_

### 🐞 Fixed

- Improved performance on lower end devices [#557](https://github.com/GetStream/stream-video-swift/pull/557)
- CallKitService access issue when ending calls [#566](https://github.com/GetStream/stream-video-swift/pull/566)

# [1.12.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.12.0)
_September 27, 2024_

### ✅ Added
- You can now pass your customData when initializing a `CallViewModel` [#530](https://github.com/GetStream/stream-video-swift/pull/530)

### 🔄 Changed
- Updated the default sorting for Participants during a call to minimize the movement of already visible tiles [#515](https://github.com/GetStream/stream-video-swift/pull/515)
- **Breaking** The `StreamDeviceOrientation` values now are `.portrait(isUpsideDown: Bool)` & `.landscape(isLeft: Bool)`. [#534](https://github.com/GetStream/stream-video-swift/pull/534)

### 🐞 Fixed
- An `MissingPermissions` error was thrown when creating a `StreamVideo` with anonymous user type. [#525](https://github.com/GetStream/stream-video-swift/pull/525)

# [1.10.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.10.0)
_August 29, 2024_

### ✅ Added
- Participants (regular and anonymous) count, can be accessed - before or after joining a call - from the `Call.state.participantCount` & `Call.state.anonymousParticipantCount` respectively. [#496](https://github.com/GetStream/stream-video-swift/pull/496)
- You can now provide the `CallSettings` when you start a ringing call [#497](https://github.com/GetStream/stream-video-swift/pull/497)

### 🔄 Changed
- The following `Call` APIs have been now marked as async to provide better observability.
    - `func focus(at point: CGPoint)`
    - `func addCapturePhotoOutput(_ capturePhotoOutput: AVCapturePhotoOutput)`
    - `func removeCapturePhotoOutput(_ capturePhotoOutput: AVCapturePhotoOutput)`
    - `func addVideoOutput(_ videoOutput: AVCaptureVideoDataOutput)`
    - `func removeVideoOutput(_ videoOutput: AVCaptureVideoDataOutput)`
    - `func zoom(by factor: CGFloat)`

# [1.0.9](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.9)
_July 19, 2024_

### ✅ Added
- Support for custom participant sorting in the Call object. [#438](https://github.com/GetStream/stream-video-swift/pull/438)
- Ability to join call in advance with joinAheadTimeSeconds parameter. [#446](https://github.com/GetStream/stream-video-swift/pull/446)
- Missed calls support [#449](https://github.com/GetStream/stream-video-swift/pull/449)
- IncomingCallViewModel has been simplified and the `hideIncomingCallScreen` property as also the `stopTimer` have been removed. [#449](https://github.com/GetStream/stream-video-swift/pull/449)

# [1.0.8](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.8)
_June 17, 2024_

### ✅ Added
- A new `ParticipantAutoLeavePolicy` that allows you to set when a user should automatically leave a call. [#434](https://github.com/GetStream/stream-video-swift/pull/434)

### 🔄 Changed

# [1.0.7](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.7)
_June 10, 2024_

### ✅ Added
- Support for session timers. [#425](https://github.com/GetStream/stream-video-swift/pull/425)
- Rejecting call contains a reason parameter. [#428](https://github.com/GetStream/stream-video-swift/issues/428)

# [1.0.6](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.6)
_May 30, 2024_

### ✅ Added
- In `CallKitService` you can now configure if calls support Video. Depending on the value `CallKit` will suffix either the word `Audio` (when false) or `Video` when true, next to the application's name. [#420](https://github.com/GetStream/stream-video-swift/pull/420)

# [1.0.5](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.5)
_May 28, 2024_

### 🔄 Changed

# [1.0.4](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.4)
_May 27, 2024_

### 🔄 Changed
- `CallKitAdapter` will dispatch voIP notification reporting to the MainActor. [#411](https://github.com/GetStream/stream-video-swift/pull/411)

# [1.0.3](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.3)
_May 22, 2024_

### 🔄 Changed
- `Call` objects for the same `cId` will reference the same memory instance. [#404](https://github.com/GetStream/stream-video-swift/pull/404)
- `CallKitService.callEnded` now accepts the cId of the call to end. [#406](https://github.com/GetStream/stream-video-swift/pull/406)
- `CallKitService.State` has been deprecated. [#406](https://github.com/GetStream/stream-video-swift/pull/406)

### 🐞 Fixed
- Video tracks for anonymous users not displaying

# [1.0.2](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.2)
_May 17, 2024_

### 🔄 Changed

### ✅ Added
- An `originalName` property on the `User` that will hold the name provided when initialized. [#391](https://github.com/GetStream/stream-video-swift/pull/391

# [1.0.1](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.1)
_May 10, 2024_

### 🔄 Changed

### ✅ Added
- A viewModifier that allows you to present a view whenever a call ends. [#382](https://github.com/GetStream/stream-video-swift/pull/382)

# [1.0.0](https://github.com/GetStream/stream-video-swift/releases/tag/1.0.0)
_May 01, 2024_

### 🔄 Changed
- The return type of `call.get()` is now the API type `GetCallResponse` which encapsulates the previous `CallResponse` under the `call` property. [#335](https://github.com/GetStream/stream-video-swift/pull/335)
- Remove Nuke dependency from the SwiftUI SDK. [#340](https://github.com/GetStream/stream-video-swift/pull/340)
- `members` type changed from `MemberRequest` to `Member` in `startCall` and `enterLobby` in `CallViewModel`. [#368](https://github.com/GetStream/stream-video-swift/pull/368)

### ✅ Added
- The SDK now provides a CallKit integration out of the box. [#334](https://github.com/GetStream/stream-video-swift/pull/334)
- Infrastructure required for NoiseCancellation support [#353](https://github.com/GetStream/stream-video-swift/pull/353)
- User `call_display_name` property from VoIP push notifications, whenever is available [#361](https://github.com/GetStream/stream-video-swift/pull/361)

### 🐞 Fixed
- An issue where VoIP push notifications for ended calls, were received when the user connects [#336](https://github.com/GetStream/stream-video-swift/pull/336)

# [0.5.3](https://github.com/GetStream/stream-video-swift/releases/tag/0.5.3)
_March 19, 2024_

### 🐞 Fixed
- CallView positioning when placed inside a UIKit container. [#329](https://github.com/GetStream/stream-video-swift/pull/329)

# [0.5.2](https://github.com/GetStream/stream-video-swift/releases/tag/0.5.2)
_March 15, 2024_

### ✅ Added
- Stats reporting. [#313](https://github.com/GetStream/stream-video-swift/pull/313)

# [0.5.1](https://github.com/GetStream/stream-video-swift/releases/tag/0.5.1)
_March 05, 2024_

### ✅ Added
- New API that allows adding/removing capturePhotoOutput, videoOutput on the local participant's AVCaptureSession. [#301](https://github.com/GetStream/stream-video-swift/pull/301)
- New API that allows zooming the local participant's camera. [#301](https://github.com/GetStream/stream-video-swift/pull/301)
- VideoFilters for blurring or setting an image as background. [#309](https://github.com/GetStream/stream-video-swift/pull/309)

### 🐞 Fixed
- Updated Web Socket reconnection logic. [#314](https://github.com/GetStream/stream-video-swift/pull/314)

# [0.5.0](https://github.com/GetStream/stream-video-swift/releases/tag/0.5.0)
_February 15, 2024_

### 🔄 Changed

- The following API changes occurred as part of the redesign. [#269](https://github.com/GetStream/stream-video-swift/pull/269) & [#270](https://github.com/GetStream/stream-video-swift/pull/270)
    - `OutgoingCallView` now accepts an additional `callTopView` parameter to align with the updated design.
    - `CallParticipantsInfoView` and the `ViewFactory.makeParticipantsListView` method aren't accept the `availableFrame` anymore.
    - `ParticipantsGridLayout` `orientation` parameter isn't required anymore.
    - The `onRotate` ViewModifier has been removed. You can use the `InjectedValues[\.orientationAdapter]` which is an ObservableObject that can provide information regarding device orientation.

# [0.4.2](https://github.com/GetStream/stream-video-swift/releases/tag/0.4.2)
_December 08, 2023_

### ⚠️ Important

- Nuke dependency is no longer exposed. If you were using this dependency we were exposing, you would need to import it manually. This is due to our newest addition supporting Module Stable XCFramework, see more below in the "Added" section. If you encounter any SPM-related problems, be sure to reset the package caches.

### ✅ Added
- Add support for pre-built XCFrameworks
- Fast reconnection
- New redesigned UI components. [#236](https://github.com/GetStream/stream-video-swift/pull/236)

### 🔄 Changed
- You can now focus on a desired point in the local video stream. [#221](https://github.com/GetStream/stream-video-swift/pull/221)
- The following API changes occurred as part of the redesign. [#221](https://github.com/GetStream/stream-video-swift/pull/221)
    - `CornerDragableView` has been renamed to `CornerDraggableView` and initializer changed.
    - `LocalParticipantViewModifier` & `VideoCallParticipantModifier` now accept a few parameters that allow you to further control their presentation.
    - `ScreenSharingView` now accepts a `isZoomEnabled` parameter to control if the the view will be zoom-able.
    - `LocalVideoView` now accepts a `availableFrame` parameter.

# [0.4.1](https://github.com/GetStream/stream-video-swift/releases/tag/0.4.1)
_October 16, 2023_

### 🐞 Fixed
- Video tracks remain disabled when they become visible [#191](https://github.com/GetStream/stream-video-swift/pull/191)

# [0.4.0](https://github.com/GetStream/stream-video-swift/releases/tag/0.4.0)
_October 11, 2023_

### ✅ Added
- Picture-in-Picture support
- Livestream Player
- Call stats report

### 🔄 Changed
- Factory method for creating `LocalParticipantViewModifier`
- `availableSize` has been replaced by `availableFrame` in most Views.

### 🐞 Fixed
- Current user overlay view size when camera is off
- Thermal state improvements
- Benchmark tests for up to 1000 users

# [0.3.0](https://github.com/GetStream/stream-video-swift/releases/tag/0.3.0)
_August 25, 2023_

### ✅ Added
- Screensharing from iOS devices
- Remote pinning of users
- Add XCPrivacy manifest
- Custom Audio Filters

### 🔄 Changed
- Factory method for creating `VideoCallParticipantView`
- `VideoCallParticipantView` init method

### 🐞 Fixed
- Stability improvements
- CPU usage improvements

# [0.2.0](https://github.com/GetStream/stream-video-swift/releases/tag/0.2.0)
_July 18, 2023_

### ✅ Added
- SDK version info sent in all requests
- Call participants shown in the lobby view
- Support for setting default audio device
- Improved test coverage

# [0.1.0](https://github.com/GetStream/stream-video-swift/releases/tag/0.1.0)
_July 07, 2023_

### ✅ Added

- StreamVideo iOS SDK 🚀

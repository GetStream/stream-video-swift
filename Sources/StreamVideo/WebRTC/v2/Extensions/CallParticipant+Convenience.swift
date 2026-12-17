//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation

extension CallParticipant {

    /// Generates a list of track subscription details for the current
    /// participant, based on the incoming video policy. The details include
    /// information about the participant's video, audio, and screen-sharing
    /// tracks.
    ///
    /// - Parameters:
    ///   - incomingVideoQualitySettings: The settings that determine
    ///     whether video is allowed, manually controlled, or disabled for
    ///     specific session IDs.
    ///   - screenScale: Converts the track size from points to pixels. The
    ///     manual target size is already in pixels and is not scaled.
    /// - Returns: An array of `Stream_Video_Sfu_Signal_TrackSubscriptionDetails`
    ///   containing the participant's track details.
    func trackSubscriptionDetails(
        incomingVideoQualitySettings: IncomingVideoQualitySettings,
        screenScale: CGFloat = InjectedValues[\.screenProperties].scale
    ) -> [Stream_Video_Sfu_Signal_TrackSubscriptionDetails] {
        var result = [Stream_Video_Sfu_Signal_TrackSubscriptionDetails]()

        #if !STREAM_AUDIO_ONLY
        /// If the participant has video and the video is not disabled by the incoming video quality settings,
        /// add the video track subscription details.
        if hasVideo, !incomingVideoQualitySettings.isVideoDisabled(for: sessionId) {
            result.append(
                .init(
                    for: userId,
                    sessionId: sessionId,
                    /// If the session is covered by the incoming video quality
                    /// setting, use the target size (pixels). Otherwise, use
                    /// the track's size converted from points to pixels.
                    size: incomingVideoQualitySettings.contains(sessionId) == true
                        ? incomingVideoQualitySettings.targetSize
                        : CGSize(
                            width: trackSize.width * screenScale,
                            height: trackSize.height * screenScale
                        ),
                    type: .video
                )
            )
        }
        #endif

        /// If the participant has audio, add the audio track subscription details.
        if hasAudio {
            result.append(
                .init(
                    for: userId,
                    sessionId: sessionId,
                    type: .audio
                )
            )
        }

        /// If the participant is sharing their screen, add the screen-sharing track subscription details.
        if isScreensharing {
            #if !STREAM_AUDIO_ONLY
            result.append(
                .init(
                    for: userId,
                    sessionId: sessionId,
                    type: .screenShare
                )
            )
            #endif

            /// We subscribe to screenShareAudio anytime a user is screenSharing. In the future
            /// that should be driven by events to know if the user is actually publishing audio.
            result.append(
                .init(
                    for: userId,
                    sessionId: sessionId,
                    type: .screenShareAudio
                )
            )
        }

        return result
    }
}

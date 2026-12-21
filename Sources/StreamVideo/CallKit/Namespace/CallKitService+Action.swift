//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

@preconcurrency import CallKit
import Foundation

extension CallKitService.Namespace {

    /// The CallKit actions and the events that the service handles.
    enum StoreAction: Sendable, StoreActionBoxProtocol {

        /// The service reported an incoming call to CallKit.
        case didReportIncomingCall(
            callUUID: UUID,
            cid: String,
            localizedCallerName: String,
            callerId: String,
            hasVideo: Bool
        )

        /// The system asks to answer a call.
        case performAnswerCall(CXAnswerCallAction)

        /// The system asks to mute or unmute a call.
        case performSetMutedCall(CXSetMutedCallAction)

        /// CallKit activated the audio session.
        case didActivateAudioSession

        /// A ringing or active call ended. The first cause wins.
        case callEnded(cId: String, ringingTimedOut: Bool, leaveReason: String?)

        /// The system asks to end a call.
        case performEndCall(CXEndCallAction)

        /// The participant auto-leave policy asks to end the active call.
        case didTriggerParticipantAutoLeave

        /// A user accepted a call on another device.
        case callAccepted(CallAcceptedEvent)

        /// A user rejected a call on another device.
        case callRejected(CallRejectedEvent)
    }
}

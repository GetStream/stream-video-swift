//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import CallKit
import Foundation

extension CallKitService.Namespace {

    /// The CallKit actions and the events that the service handles.
    enum StoreAction: Sendable, StoreActionBoxProtocol {

        /// The system asks to mute or unmute a call.
        case performSetMutedCall(CXSetMutedCallAction)

        /// CallKit activated the audio session.
        case didActivateAudioSession
    }
}

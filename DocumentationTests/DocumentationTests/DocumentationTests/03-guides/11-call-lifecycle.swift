//
// Copyright © 2027 Stream.io Inc. All rights reserved.
//

import Combine
import StreamVideo
import StreamVideoSwiftUI
import SwiftUI

@MainActor
private func content() {
    container {
        streamVideo.call(callType: "", callId: "")
    }
}

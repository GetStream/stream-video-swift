//
// Copyright © 2027 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine

#if compiler(<6.0)
extension AVAudioRecorder: @unchecked Sendable {}
#endif

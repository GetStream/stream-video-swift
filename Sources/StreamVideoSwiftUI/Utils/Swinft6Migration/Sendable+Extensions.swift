//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import AVFoundation
import Combine
import Foundation

#if compiler(<6.2)
#if compiler(>=6.0)
extension CurrentValueSubject: @retroactive @unchecked Sendable {}
extension PassthroughSubject: @retroactive @unchecked Sendable {}
#else
extension CurrentValueSubject: @unchecked Sendable {}
extension PassthroughSubject: @unchecked Sendable {}
#endif
#endif

// The layer of the HLS player travels through the Picture-in-Picture store.
// `AVPlayerLayer` is not `Sendable` in the SDK, and the app uses it on the main
// thread.
#if compiler(>=6.0)
extension AVPlayerLayer: @retroactive @unchecked Sendable {}
#else
extension AVPlayerLayer: @unchecked Sendable {}
#endif

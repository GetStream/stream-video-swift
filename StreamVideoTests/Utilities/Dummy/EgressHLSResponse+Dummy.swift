//
// Copyright © 2027 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamVideo

extension EgressHLSResponse {
    static func dummy(
        playlistUrl: String = ""
    ) -> EgressHLSResponse {
        .init(playlistUrl: playlistUrl, status: "")
    }
}

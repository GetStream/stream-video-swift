//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

/// Indicates that the SFU rejected a publisher negotiation.
final class NegotiationError: ClientError, @unchecked Sendable {

    /// Wraps the SFU response error that rejected the negotiation.
    ///
    /// - Parameter error: The `Stream_Video_Sfu_Models_Error` returned by the
    ///   SFU or the `NSError` thrown for an SFU error response.
    init(
        _ error: Error,
        file: StaticString = #fileID,
        line: UInt = #line
    ) {
        super.init(with: error, file, line)
    }

    override var localizedDescription: String {
        let details = (underlyingError as? Stream_Video_Sfu_Models_Error)?.message
            ?? (underlyingError as NSError?)?.userInfo["message"] as? String
            ?? ""
        let message = "The SFU rejected the publisher negotiation."
        return details.isEmpty ? message : "\(message) \(details)"
    }
}

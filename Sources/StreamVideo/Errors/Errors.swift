//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
import StreamCore

extension Stream_Video_Sfu_Models_Error:
    Error,
    ReflectiveStringConvertible {}

extension Stream_Video_Sfu_Event_Error:
    Error,
    ReflectiveStringConvertible {}

extension Error {
    var isRateLimitError: Bool {
        if let error = (self as? ClientError)?.underlyingError as? ErrorPayload,
           error.statusCode == 429 {
            return true
        }
        return false
    }
}

extension Error {
    var isTokenExpiredError: Bool {
        if let error = self as? APIError, ClosedRange.tokenInvalidErrorCodes ~= error.code {
            return true
        }
        return false
    }
    
    /// A Boolean value indicating whether the SFU answered with an error.
    ///
    /// The generated `signal.twirp.swift` throws an `NSError` in the
    /// `"stream"` domain with a `"message"` entry when a response carries
    /// an error. The SFU models error is used when the error is read from
    /// the response. Neither is a transport failure. The generated client
    /// throws it after its own retries for `shouldRetry` errors are used
    /// up, or at once for other errors, so `SFUAdapter.setPublisher` does
    /// not retry it again.
    /// A `"stream"` error without a message, such as an invalid URL, is
    /// not an SFU response.
    var isSFUResponseError: Bool {
        if self is Stream_Video_Sfu_Models_Error { return true }
        let nsError = self as NSError
        return nsError.domain == "stream"
            && nsError.userInfo["message"] is String
    }

    var hasClientErrors: Bool {
        if let apiError = self as? APIError,
           ClosedRange.clientErrorCodes ~= apiError.statusCode {
            return false
        }
        return true
    }
}

extension ClosedRange where Bound == Int {
    /// The error codes for token-related errors. Typically, a refreshed token is required to recover.
    static let tokenInvalidErrorCodes: Self = 40...42
    
    /// The range of HTTP request status codes for client errors.
    static let clientErrorCodes: Self = 400...499
}

struct APIErrorContainer: Codable {
    let error: APIError
}

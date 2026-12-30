//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
import XCTest

final class HLSSettingsResponse_Tests: XCTestCase, @unchecked Sendable {

    func test_decode_withFollowRecording_exposesTheValue() throws {
        let subject = try decode(
            #"{"auto_on":false,"enabled":true,"follow_recording":true,"quality_tracks":["720p"]}"#
        )

        XCTAssertEqual(subject.followRecording, true)
    }

    func test_decode_withoutFollowRecording_hasNoValue() throws {
        let subject = try decode(
            #"{"auto_on":false,"enabled":true,"quality_tracks":["720p"]}"#
        )

        XCTAssertNil(subject.followRecording)
        XCTAssertEqual(subject.qualityTracks, ["720p"])
    }

    // MARK: - Private Helpers

    private func decode(_ json: String) throws -> HLSSettingsResponse {
        try JSONDecoder.streamCore.decode(
            HLSSettingsResponse.self,
            from: Data(json.utf8)
        )
    }
}

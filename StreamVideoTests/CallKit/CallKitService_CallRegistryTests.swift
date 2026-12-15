//
// Copyright © 2026 Stream.io Inc. All rights reserved.
//

import Foundation
@testable import StreamVideo
import XCTest

final class CallKitService_CallRegistryTests: XCTestCase, @unchecked Sendable {

    private lazy var mockStreamVideo: MockStreamVideo! = .init()
    private lazy var callUUID: UUID! = .init()
    private lazy var entry: CallKitService.CallEntry! = .init(
        call: .dummy(),
        callUUID: callUUID
    )
    private lazy var subject: CallKitService.CallRegistry! = .init()

    override func setUp() {
        super.setUp()
        _ = mockStreamVideo
    }

    override func tearDown() {
        subject = nil
        entry = nil
        callUUID = nil
        mockStreamVideo = nil
        super.tearDown()
    }

    // MARK: - subscript

    func test_subscript_setEntry_entryIsReturned() {
        subject[callUUID] = entry

        XCTAssertTrue(subject[callUUID] === entry)
        XCTAssertEqual(subject.count, 1)
    }

    func test_subscript_setNil_entryIsRemoved() {
        subject[callUUID] = entry

        subject[callUUID] = nil

        XCTAssertNil(subject[callUUID])
        XCTAssertEqual(subject.count, 0)
    }

    // MARK: - Sequence

    func test_iteration_returnsTrackedEntries() {
        subject[callUUID] = entry

        XCTAssertEqual(Array(subject), [entry])
        XCTAssertTrue(subject.first { $0.call.cId == entry.call.cId } === entry)
    }

    func test_iteration_insertDuringIteration_iteratesSnapshot() {
        subject[callUUID] = entry
        let newEntry = CallKitService.CallEntry(call: entry.call)
        var iterated: [CallKitService.CallEntry] = []

        for item in subject {
            subject[newEntry.callUUID] = newEntry
            iterated.append(item)
        }

        XCTAssertEqual(iterated, [entry])
        XCTAssertEqual(subject.count, 2)
    }

    // MARK: - entry(for:orInsert:)

    func test_entryOrInsert_unknownCid_insertsEntry() {
        let result = subject.entry(for: entry.call.cId, orInsert: entry)

        XCTAssertTrue(result === entry)
        XCTAssertTrue(subject[callUUID] === entry)
        XCTAssertEqual(subject.count, 1)
    }

    func test_entryOrInsert_duplicateCid_returnsFirstEntryAndSkipsNewEntry() {
        subject[callUUID] = entry
        let newEntry = CallKitService.CallEntry(call: entry.call)

        let result = subject.entry(for: entry.call.cId, orInsert: newEntry)

        XCTAssertTrue(result === entry)
        XCTAssertNil(subject[newEntry.callUUID])
        XCTAssertEqual(subject.count, 1)
    }

    func test_entryOrInsert_otherCidTracked_insertsNewEntry() {
        subject[callUUID] = entry
        let newEntry = CallKitService.CallEntry(call: .dummy())

        let result = subject.entry(for: newEntry.call.cId, orInsert: newEntry)

        XCTAssertTrue(result === newEntry)
        XCTAssertTrue(subject[newEntry.callUUID] === newEntry)
        XCTAssertEqual(subject.count, 2)
    }

    func test_entryOrInsert_concurrentCallsForSameCid_insertsOneEntry() {
        let subject: CallKitService.CallRegistry = self.subject
        let cid = entry.call.cId
        let newEntries = (0..<200).map { _ in
            CallKitService.CallEntry(call: self.entry.call)
        }

        DispatchQueue.concurrentPerform(iterations: newEntries.count) {
            _ = subject.entry(for: cid, orInsert: newEntries[$0])
        }

        XCTAssertEqual(subject.count, 1)
    }
}

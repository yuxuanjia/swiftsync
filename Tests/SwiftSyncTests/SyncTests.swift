import Foundation
import XCTest
@testable import SwiftSync

private struct BrokenStore: SnapshotStore {
    struct WriteError: Error {}
    func load() -> Data? { nil }
    func save(_ snapshot: Data) throws { throw WriteError() }
}

private actor EditingTransport: Transport {
    let replica: Replica
    init(_ replica: Replica) { self.replica = replica }
    func exchange(_ local: Document) async throws -> Document {
        try await replica.edit("note", value: "updated while waiting")
        return local
    }
}

@MainActor
final class SyncTests: XCTestCase {
    func testAllArrivalOrdersConverge() throws {
        let origin = try Document(id: "x")
        var states = [Document]()
        for key in ["a", "b", "c"] {
            var next = origin
            try next.write(key, for: "cue", writer: key)
            states.append(next)
        }
        let expected = try states.reduce(origin) { try $0.merging($1) }
        for i in states.indices {
            for j in states.indices where j != i {
                let k = 3 - i - j
                let merged = try states[i].merging(states[j].merging(states[k]))
                XCTAssertEqual(merged, expected)
                XCTAssertEqual(try merged.merging(merged), expected)
            }
        }
        XCTAssertEqual(expected["cue"].map(\.writer), ["a","b","c"])
    }

    func testConcurrentDeleteAndEditSurviveUntilReview() async throws {
        let a = try Replica(writer: "a", documentID: "x")
        let b = try Replica(writer: "b", documentID: "x")
        let hub = try Relay(documentID: "x")
        try await a.edit("cue", value: "white")
        let before = try await a.sync(with: hub)
        try await b.sync(with: hub)
        try await a.edit("cue", value: nil)
        try await b.edit("cue", value: "gold")
        try await b.edit("sound", value: "rain")
        try await b.sync(with: hub)
        let after = try await a.sync(with: hub)
        XCTAssertEqual(after["cue"].map(\.value), [nil, "gold"])
        XCTAssertEqual(after["sound"].first?.value, "rain")
        for stale in [nil, before["cue"]] {
            do {
                try await a.edit("cue", value: "wrong", reviewing: stale)
                XCTFail("Stale review was accepted")
            } catch SyncError.staleSelection {}
        }
        try await a.edit("cue", value: nil, reviewing: after["cue"])
        let agreed = try await a.sync(with: hub)
        let confirmed = try await b.sync(with: hub)
        XCTAssertEqual(agreed, confirmed)
        XCTAssertEqual(confirmed["cue"].count, 1)
        XCTAssertNil(confirmed["cue"][0].value)
        XCTAssertEqual(try confirmed.merging(before), confirmed)
        XCTAssertEqual(try confirmed.merging(after), confirmed)
    }

    func testFailedSaveDoesNotChangeMemory() async throws {
        let a = try Replica(writer: "a", documentID: "x", store: BrokenStore())
        do {
            try await a.edit("cue", value: "a")
            XCTFail()
        } catch is BrokenStore.WriteError {}
        let doc = await a.document
        XCTAssertTrue(doc.fields.isEmpty)
    }

    func testLostReplyIsSafeToRetry() async throws {
        let a = try Replica(writer: "a", documentID: "x")
        let hub = try Relay(documentID: "x")
        try await a.edit("cue", value: "blue")
        await hub.loseNextReply()
        let result = try await a.sync(with: hub, retries: 1)
        let attempts = await hub.exchanges
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(result["cue"].count, 1)
        XCTAssertEqual(result["cue"][0].clock, ["a": 1])
    }

    func testInFlightResponsePreservesEdits() async throws {
        let a = try Replica(writer: "a", documentID: "x")
        try await a.edit("note", value: "old")
        let result = try await a.sync(with: EditingTransport(a))
        XCTAssertEqual(result["note"][0].value, "updated while waiting")
    }

    func testWrongDocumentIsNotRetried() async throws {
        let a = try Replica(writer: "a", documentID: "x")
        let hub = try Relay(documentID: "y")
        do {
            try await a.sync(with: hub, retries: 2)
            XCTFail()
        } catch SyncError.wrongDocument {}
        let attempts = await hub.exchanges
        XCTAssertEqual(attempts, 1)
    }

    func testDuplicateWriterIsRejected() throws {
        var a = try Document(id: "x")
        var b = a
        try a.write("red", for: "cue", writer: "a")
        try b.write("blue", for: "cue", writer: "a")
        XCTAssertThrowsError(try a.merging(b)) {
            XCTAssertEqual($0 as? SyncError, .duplicateWriter)
        }
    }

    func testFileRestartAndIdentityCheck() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileStore(url: url)
        let first = try Replica(writer: "a", documentID: "x", store: store)
        try await first.edit("cue", value: "green")
        let restarted = try Replica(writer: "a", documentID: "x", store: store)
        try await restarted.edit("cue", value: "blue")
        let doc = await restarted.document
        XCTAssertEqual(doc["cue"][0].clock, ["a": 2])
        XCTAssertThrowsError(try Replica(writer: "b", documentID: "x", store: store))
        try Data("bad".utf8).write(to: url)
        XCTAssertThrowsError(try Replica(writer: "a", documentID: "x", store: store))
    }

    #if canImport(SwiftData)
    func testSwiftDataReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("sync.store")
        let original = try Replica(writer: "a", documentID: "x",
                                   store: SwiftDataStore(url: url, id: "a.x"))
        try await original.edit("cue", value: "blue")
        let restored = try Replica(writer: "a", documentID: "x",
                                   store: SwiftDataStore(url: url, id: "a.x"))
        let doc = await restored.document
        XCTAssertEqual(doc["cue"].first?.value, "blue")
    }
    #endif
}

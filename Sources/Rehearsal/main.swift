import Foundation
import SwiftSync

func rehearsal() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let disk = FileStore(url: directory.appendingPathComponent("desk.json"))
    let relay = try Relay(documentID: "scene-4")
    var desk = try Replica(writer: "desk", documentID: "scene-4", store: disk)
    let booth = try Replica(writer: "booth", documentID: "scene-4")
    try await desk.edit("light", value: "White")
    try await desk.sync(with: relay)
    try await booth.sync(with: relay)
    print("01  Shared     Both stations see White")
    await relay.setOnline(false)
    try await desk.edit("light", value: "Amber")
    try await booth.edit("light", value: "Blue")
    try await booth.edit("sound", value: "Rain")
    do {
        try await desk.sync(with: relay)
    } catch SyncError.offline {
        print("02  Offline    Desk and booth keep editing independently")
    }
    desk = try Replica(writer: "desk", documentID: "scene-4", store: disk)
    let restored = await desk.document
    print("03  Relaunch   Desk restored \(restored["light"].first?.value ?? "missing") from disk")
    await relay.setOnline(true)
    await relay.loseNextReply()
    try await booth.sync(with: relay, retries: 1)
    let mixed = try await desk.sync(with: relay)
    let names = mixed["light"].compactMap(\.value).joined(separator: " + ")
    print("04  Merge      Lights await review (\(names)), sound merged (\(mixed["sound"][0].value ?? "-"))")
    try await desk.edit("light", value: "Blue fading to amber", reviewing: mixed["light"])
    let final = try await desk.sync(with: relay)
    let confirmed = try await booth.sync(with: relay)
    precondition(final == confirmed && final["light"].count == 1)
    print("05  Agreed     \(confirmed["light"][0].value ?? "-") · \(confirmed["sound"][0].value ?? "-")")
}

func benchmark() async throws {
    let clock = ContinuousClock()
    for count in [10, 100, 1000] {
        let a = try Replica(writer: "A", documentID: "load")
        let b = try Replica(writer: "B", documentID: "load")
        for index in 0..<count {
            try await a.edit("cue-\(index)", value: "amber")
            try await b.edit("cue-\(index)", value: "blue")
        }
        let first = await a.document
        let second = await b.document
        let start = clock.now
        var checksum = 0
        for _ in 0..<100 {
            let result = try first.merging(second)
            checksum += result["cue-0"].count
        }
        let elapsed = start.duration(to: clock.now)
        precondition(checksum == 200)
        print("\(count) concurrent fields, 100 in-memory merges: \(elapsed)")
    }
}

if CommandLine.arguments.contains("--benchmark") {
    try await benchmark()
} else {
    try await rehearsal()
}

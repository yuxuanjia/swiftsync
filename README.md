# SwiftSync

An offline-first Swift package for small shared documents. When a director edits a lighting cue at the desk and the booth changes it during a blackout, the crew can review both suggestions. Independent sound edits merge automatically.

![A two-writer cue conflict resolved into a new lighting transition](docs/merge.svg)

## Run the rehearsal

Use Swift 6 or newer on macOS 14+. The library also targets iOS 17+. There are no third-party dependencies.

```sh
swift test
swift run rehearsal
swift run -c release rehearsal --benchmark
```

The [command-line demo](Sources/Rehearsal/main.swift) simulates two stations, a disconnection, a local restart and a dropped reply. It writes a temporary checkpoint and removes it on exit. [Recorded output](docs/demo.txt).

## Use the package

Add this folder as a local Swift package and link the SwiftSync product. In an async throwing context, use a distinct writer ID per device and keep it with its checkpoint.

```swift
import Foundation
import SwiftSync

func rehearse(checkpoint: URL) async throws {
    let relay = try Relay(documentID: "scene-4")
    let desk = try Replica(writer: "desk", documentID: "scene-4",
                           store: FileStore(url: checkpoint))
    let booth = try Replica(writer: "booth", documentID: "scene-4")
    try await desk.edit("light", value: "Amber")
    try await booth.edit("light", value: "Blue")
    try await booth.sync(with: relay)
    let observed = try await desk.sync(with: relay, retries: 1)
    if observed["light"].count > 1 {
        // In an app, display both options and ask the user for the resolution.
        try await desk.edit("light", value: "Blue fading to amber", reviewing: observed["light"])
        try await desk.sync(with: relay)
        try await booth.sync(with: relay)
    }
}
```

Start the example with an unused file in a writable directory. For SwiftData, pass `try SwiftDataStore(url: databaseURL, id: "desk.scene-4")` instead. Use a dedicated database and one active owner per checkpoint. Without a store, a replica lives in memory.

## Design and guarantees

- [Replica](Sources/SwiftSync/Replica.swift) isolates local writes in an actor. A synchronous save must succeed before the actor publishes new state. After awaiting the transport, the actor merges the reply into its **current** state so edits made in flight survive.
- [Document](Sources/SwiftSync/Document.swift) stores a version vector per field candidate. Each write takes the componentwise maximum of the observed clocks, then increments the writer's counter. Merge unions candidates and discards causally older versions. For valid independent writer histories this operation is associative, commutative and idempotent. A missing wall clock or a replayed response cannot pick the winner.
- A removal keeps a version with a nil payload. A concurrent edit can therefore conflict with a removal. Pass the exact candidates shown to the reviewer to resolve them. A changed selection fails with `staleSelection`.
- [Persistence](Sources/SwiftSync/Persistence.swift) stores a versioned JSON checkpoint in an atomically replaced file or a SwiftData row. The full state carries all outstanding local edits, even after restart. Corrupt checkpoints and mismatched identities throw on open.
- The caller schedules sync after reconnect. Each exchange sends a complete state and returns the merged state. Transient errors can retry after 40 ms, doubling up to 1 s. A dropped acknowledgment replays the state safely. Call sync again to send edits made during the preceding request. Eventual convergence needs repeated successful exchanges by every writer.

## Evidence

[Nine XCTest cases](Tests/SwiftSyncTests/SyncTests.swift) exercise all six arrival permutations of three concurrent writers, replay, stale conflict resolution, deletion, write failure, actor reentrancy, lost acknowledgments, invalid identity and reopening both stores.

One local release run on Apple silicon with Swift 6.4.4 measured 100 merges of two documents with competing writes on every field.

| Fields | Total time for 100 merges |
| ---: | ---: |
| 10 | 0.38 ms |
| 100 | 4.10 ms |
| 1,000 | 37.49 ms |

The benchmark times the in-memory merge loop and a single field lookup per iteration. It excludes fixture setup, serialization, storage and transport. Run it locally to measure your hardware.

## Boundaries

Relay is an in-process test double. To add a server, implement Transport with durable, atomic state joins for each document and authenticated, bounded requests. The sample assumes trusted peers with unique, persistent writer identities. Never clone writer IDs across devices or reuse one after losing its checkpoint. Full snapshots, retained tombstones and growing version vectors make this design best suited to small teams and bounded documents. This package does not edit individual characters or collect obsolete writer metadata.

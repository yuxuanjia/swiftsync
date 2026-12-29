import Foundation

public protocol Transport: Sendable {
    func exchange(_ local: Document) async throws -> Document
}

private struct Checkpoint: Codable {
    let format: Int
    let writer: String
    let document: Document
}

/// One writer identity, one document and exclusive ownership of its checkpoint store.
public actor Replica {
    public let writer: String
    public private(set) var document: Document
    private let store: (any SnapshotStore)?

    public init(writer: String, documentID: String, store: sending (any SnapshotStore)? = nil) throws {
        guard !writer.isEmpty else { throw SyncError.invalidName }
        self.writer = writer
        if let bytes = try store?.load() {
            let restored = try JSONDecoder().decode(Checkpoint.self, from: bytes)
            guard restored.format == 1 else { throw SyncError.invalidCheckpoint }
            guard restored.writer == writer else { throw SyncError.wrongOwner }
            guard restored.document.id == documentID else { throw SyncError.wrongDocument }
            document = restored.document
        } else {
            document = try Document(id: documentID)
        }
        self.store = store
    }

    private func commit(_ next: Document) throws {
        guard next != document else { return }
        if let store {
            let checkpoint = Checkpoint(format: 1, writer: writer, document: next)
            try store.save(JSONEncoder().encode(checkpoint))
        }
        document = next
    }

    /// Supply what the editor saw to reject a change after a concurrent refresh.
    /// Conflicted fields always require an explicit selection of the versions reviewed.
    public func edit(_ field: String, value: String?, reviewing: [Version]? = nil) throws {
        let current = document[field]
        if let reviewing {
            guard reviewing == current else { throw SyncError.staleSelection }
        } else if current.count > 1 {
            throw SyncError.staleSelection
        }
        var next = document
        try next.write(value, for: field, writer: writer)
        try commit(next)
    }

    /// Incremental exponential backoff applies only to transient transport errors.
    /// Returning a document describes local state, not proof of global convergence.
    @discardableResult
    public func sync(with remote: any Transport, retries: UInt = 0) async throws -> Document {
        var remaining = retries
        var delay = 40
        while true {
            try Task.checkCancellation()
            let reply: Document
            do {
                reply = try await remote.exchange(document)
            } catch let error as SyncError where remaining > 0 &&
                    (error == .offline || error == .acknowledgmentLost) {
                remaining -= 1
                try await Task.sleep(for: .milliseconds(delay))
                delay = min(delay * 2, 1_000)
                continue
            }
            // An edit may have happened while waiting. Merge into the live state.
            try commit(document.merging(reply))
            return document
        }
    }
}

/// A deterministic in-process transport for rehearsal and fault injection.
public actor Relay: Transport {
    private var document: Document
    private var online = true
    private var dropNext = false
    public private(set) var exchanges = 0

    public init(documentID: String) throws {
        document = try Document(id: documentID)
    }

    public func setOnline(_ value: Bool) { online = value }
    public func loseNextReply() { dropNext = true }

    public func exchange(_ local: Document) throws -> Document {
        exchanges += 1
        guard online else { throw SyncError.offline }
        document = try document.merging(local)
        if dropNext {
            dropNext = false
            throw SyncError.acknowledgmentLost
        }
        return document
    }
}

import Foundation
#if canImport(SwiftData)
import SwiftData
#endif

/// One owner per store. The replica actor serializes all load/save operations.
public protocol SnapshotStore {
    func load() throws -> Data?
    func save(_ snapshot: Data) throws
}

public struct FileStore: SnapshotStore, Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func save(_ snapshot: Data) throws {
        try snapshot.write(to: url, options: .atomic)
    }
}

#if canImport(SwiftData)
@Model
final class StoredState {
    @Attribute(.unique) var id: String
    var payload: Data

    init(id: String, payload: Data) {
        self.id = id
        self.payload = payload
    }
}

/// A dedicated SwiftData container holding one opaque checkpoint per replica.
/// A context stays local to its synchronous call.
public struct SwiftDataStore: SnapshotStore, Sendable {
    private let container: ModelContainer
    private let id: String

    public init(url: URL, id: String) throws {
        self.id = id
        let config = ModelConfiguration(url: url, cloudKitDatabase: .none)
        container = try ModelContainer(for: StoredState.self, configurations: config)
    }

    private func find(in context: ModelContext) throws -> StoredState? {
        let key = id
        var rows = FetchDescriptor<StoredState>(predicate: #Predicate { $0.id == key })
        rows.fetchLimit = 1
        return try context.fetch(rows).first
    }

    public func load() throws -> Data? {
        try find(in: ModelContext(container))?.payload
    }

    public func save(_ snapshot: Data) throws {
        let context = ModelContext(container)
        if let row = try find(in: context) {
            row.payload = snapshot
        } else {
            context.insert(StoredState(id: id, payload: snapshot))
        }
        try context.save()
    }
}
#endif

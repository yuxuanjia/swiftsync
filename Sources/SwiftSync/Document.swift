import Foundation

public enum SyncError: Error, Equatable {
    case invalidCheckpoint
    case wrongOwner
    case wrongDocument
    case duplicateWriter
    case counterExhausted
    case invalidName
    case staleSelection
    case offline
    case acknowledgmentLost
}

/// A single candidate. A nil value is an explicit removal, retained for future merges.
public struct Version: Codable, Equatable, Sendable {
    public let writer: String
    public let value: String?
    public let clock: [String: UInt64]

    fileprivate func covers(_ other: Version) -> Bool {
        other.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
    }
}

/// A state-based multi-value register per field. Transport may duplicate or reorder states.
public struct Document: Codable, Equatable, Sendable {
    public let id: String
    private var entries: [String: [Version]] = [:]

    public init(id: String) throws {
        guard !id.isEmpty else { throw SyncError.invalidName }
        self.id = id
    }

    public var fields: [String] { entries.keys.sorted() }

    /// All concurrent versions in stable writer order. No automatic winner.
    public subscript(field: String) -> [Version] { entries[field, default: []] }

    mutating func write(_ value: String?, for field: String, writer: String) throws {
        guard !writer.isEmpty, !field.isEmpty else { throw SyncError.invalidName }
        var clock = [String: UInt64]()
        for candidate in self[field] {
            clock.merge(candidate.clock, uniquingKeysWith: max)
        }
        guard clock[writer] != UInt64.max else { throw SyncError.counterExhausted }
        clock[writer, default: 0] += 1
        entries[field] = [Version(writer: writer, value: value, clock: clock)]
    }

    /// Keep the maximal elements of the union under the version-vector order.
    private static func frontier(_ candidates: [Version]) throws -> [Version] {
        var result: [Version] = []
        for version in candidates {
            var covered = false
            for current in result {
                if current == version {
                    covered = true
                    break
                }
                if current.clock == version.clock ||
                    (current.writer == version.writer &&
                     current.clock[current.writer] == version.clock[version.writer]) {
                    throw SyncError.duplicateWriter
                }
                if current.covers(version) {
                    covered = true
                    break
                }
                if version.writer == current.writer && !version.covers(current) {
                    throw SyncError.duplicateWriter
                }
            }
            if !covered {
                result.removeAll { version.covers($0) }
                result.append(version)
            }
        }
        return result.sorted { $0.writer < $1.writer }
    }

    public func merging(_ other: Document) throws -> Document {
        guard id == other.id else { throw SyncError.wrongDocument }
        var next = self
        for (field, versions) in other.entries {
            next.entries[field] = try Self.frontier(self[field] + versions)
        }
        return next
    }

    private enum CodingKeys: CodingKey { case id, entries }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(String.self, forKey: .id))
        let fields = try values.decode([String: [Version]].self, forKey: .entries)
        for (name, versions) in fields {
            guard !name.isEmpty, !versions.isEmpty, versions.allSatisfy({ version in
                version.clock[version.writer] != nil &&
                version.clock.allSatisfy { !$0.key.isEmpty && $0.value > 0 }
            }) else { throw SyncError.invalidCheckpoint }
            entries[name] = try Self.frontier(versions)
        }
    }
}

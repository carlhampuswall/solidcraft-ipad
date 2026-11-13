import CryptoKit
import Foundation

/// Sync metadata is separate from the unchanged SolidCraft design container.
struct ProjectSyncRevision: Codable, Equatable, Sendable {
    let version: Int
    let id: UUID
    let projectID: UUID
    let name: String
    let payloadHash: String
    let createdAt: Date
    /// Nearest parent first. Full ancestry permits out-of-order transport delivery.
    let ancestors: [UUID]
}

enum ProjectSyncDisposition: String, Codable, Sendable {
    case advanced, conflict, duplicate, stale
}

struct ProjectSyncReceipt: Sendable {
    let disposition: ProjectSyncDisposition
    let revision: ProjectSyncRevision
}

enum ProjectSyncStoreError: Error {
    case invalidArchive, oversized, invalidState, missingRevision, exhaustedHistory
}

/// All access belongs to the host's serial sync queue. Each archive is immutable;
/// the small index is atomically replaced only after its archive is durable.
final class ProjectSyncStore {
    static let maximumPayloadBytes = 128 * 1024 * 1024
    static let maximumHeaderBytes = 1024 * 1024
    static let maximumArchiveBytes = maximumPayloadBytes + maximumHeaderBytes + 12
    static let archiveExtension = "screvision"
    private static let magic = Data("SCREV001".utf8)
    private static let maximumRevisions = 32768
    private static let maximumAncestors = 16384
    private struct Index: Codable {
        var version = 1
        var heads: [String: UUID] = [:]
        var conflicts: [String: [UUID]] = [:]
    }
    let root: URL
    private var index: Index
    private let files = FileManager.default
    private var indexFile: URL { root.appendingPathComponent("index.json") }

    init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("index.json")
        if FileManager.default.fileExists(atPath: file.path) {
            let bytes = try Self.read(file, maximum: 8 * 1024 * 1024)
            index = try JSONDecoder().decode(Index.self, from: bytes)
            guard index.version == 1, index.heads.count <= 4096, index.conflicts.count <= 4096,
                  index.heads.keys.allSatisfy({ UUID(uuidString: $0) != nil }),
                  index.conflicts.allSatisfy({ UUID(uuidString: $0.key) != nil && $0.value.count <= 4096 }) else {
                throw ProjectSyncStoreError.invalidState
            }
        } else { index = Index() }
        try recoverUnindexedArchives()
    }

    /// A process can stop after persisting an archive but before replacing its
    /// index. Replay only unreachable archives; indexed ancestry also protects
    /// a user's explicit recovery selection from being reset on next launch.
    private func recoverUnindexedArchives() throws {
        var reachable: [UUID: Set<UUID>] = [:]
        for (key, id) in index.heads {
            guard let project = UUID(uuidString: key) else { throw ProjectSyncStoreError.invalidState }
            let tip = try revision(revisionID: id, projectID: project)
            reachable[project, default: []].formUnion([tip.id] + tip.ancestors)
        }
        for (key, ids) in index.conflicts {
            guard let project = UUID(uuidString: key) else { throw ProjectSyncStoreError.invalidState }
            for id in ids {
                let tip = try revision(revisionID: id, projectID: project)
                reachable[project, default: []].formUnion([tip.id] + tip.ancestors)
            }
        }
        for file in try archiveURLs() {
            guard let project = UUID(uuidString: file.deletingLastPathComponent().lastPathComponent),
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { throw ProjectSyncStoreError.invalidState }
            if reachable[project]?.contains(id) == true { continue }
            let bytes = try Self.read(file, maximum: Self.maximumArchiveBytes)
            let metadata = try Self.decode(bytes).revision
            guard metadata.projectID == project, metadata.id == id else { throw ProjectSyncStoreError.invalidState }
            _ = try ingest(bytes)
            reachable[project, default: []].formUnion([metadata.id] + metadata.ancestors)
        }
    }

    func head(projectID: UUID) throws -> ProjectSyncRevision? {
        guard let id = index.heads[projectID.uuidString] else { return nil }
        return try revision(revisionID: id, projectID: projectID)
    }

    func heads() throws -> [ProjectSyncRevision] {
        try index.heads.keys.sorted().compactMap { key in
            guard let projectID = UUID(uuidString: key) else { throw ProjectSyncStoreError.invalidState }
            return try head(projectID: projectID)
        }
    }

    func archiveURLs() throws -> [URL] {
        var result: [URL] = []
        for directory in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw ProjectSyncStoreError.invalidState }
            for file in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where file.pathExtension == Self.archiveExtension {
                guard result.count < Self.maximumRevisions else { throw ProjectSyncStoreError.oversized }
                result.append(file)
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    func revisions() throws -> [ProjectSyncRevision] {
        try archiveURLs().map { try Self.decode(Self.read($0, maximum: Self.maximumArchiveBytes)).revision }
    }

    func conflicts(projectID: UUID) throws -> [ProjectSyncRevision] {
        try (index.conflicts[projectID.uuidString] ?? []).map { try revision(revisionID: $0, projectID: projectID) }
    }

    func revision(revisionID: UUID, projectID: UUID) throws -> ProjectSyncRevision {
        let revision = try Self.decode(archive(revisionID: revisionID, projectID: projectID)).revision
        guard revision.id == revisionID, revision.projectID == projectID else { throw ProjectSyncStoreError.invalidState }
        return revision
    }

    func archive(revisionID: UUID, projectID: UUID) throws -> Data {
        try Self.read(archiveFile(revisionID: revisionID, projectID: projectID), maximum: Self.maximumArchiveBytes)
    }

    func payload(revisionID: UUID, projectID: UUID) throws -> Data {
        try Self.decode(archive(revisionID: revisionID, projectID: projectID)).payload
    }

    @discardableResult
    func publish(projectID: UUID, name: String, file: URL) throws -> ProjectSyncRevision {
        let payload = try Self.read(file, maximum: Self.maximumPayloadBytes)
        return try publish(projectID: projectID, name: name, payload: payload)
    }

    @discardableResult
    func publish(projectID: UUID, name: String, payload: Data) throws -> ProjectSyncRevision {
        guard !payload.isEmpty, payload.count <= Self.maximumPayloadBytes else { throw ProjectSyncStoreError.oversized }
        let previous = try head(projectID: projectID)
        let hash = Self.digest(payload)
        if let previous, previous.payloadHash == hash, previous.name == name { return previous }
        let ancestors = previous.map { [$0.id] + $0.ancestors } ?? []
        guard ancestors.count <= Self.maximumAncestors else { throw ProjectSyncStoreError.exhaustedHistory }
        let revision = ProjectSyncRevision(version: 1, id: UUID(), projectID: projectID, name: name,
            payloadHash: hash, createdAt: Date(), ancestors: ancestors)
        _ = try ingest(Self.encode(revision: revision, payload: payload))
        return revision
    }

    /// A transport never directly replaces a working design. The host applies an
    /// advanced receipt only after protecting unsaved edits and checking ownership.
    @discardableResult
    func ingest(_ archive: Data) throws -> ProjectSyncReceipt {
        let decoded = try Self.decode(archive)
        let incoming = decoded.revision
        let destination = archiveFile(revisionID: incoming.id, projectID: incoming.projectID)
        let alreadyStored = files.fileExists(atPath: destination.path)
        if alreadyStored {
            guard try Self.read(destination, maximum: Self.maximumArchiveBytes) == archive else { throw ProjectSyncStoreError.invalidArchive }
        }
        let current = try head(projectID: incoming.projectID)
        let knownBranches = try conflicts(projectID: incoming.projectID)
        for known in (current.map { [$0] } ?? []) + knownBranches {
            if let position = incoming.ancestors.firstIndex(of: known.id) {
                guard Array(incoming.ancestors.dropFirst(position + 1)) == known.ancestors else { throw ProjectSyncStoreError.invalidArchive }
            }
            if let position = known.ancestors.firstIndex(of: incoming.id) {
                guard Array(known.ancestors.dropFirst(position + 1)) == incoming.ancestors else { throw ProjectSyncStoreError.invalidArchive }
            }
        }
        if alreadyStored && (current?.id == incoming.id || current?.ancestors.contains(incoming.id) == true ||
            knownBranches.contains(where: { $0.id == incoming.id || $0.ancestors.contains(incoming.id) })) {
            return ProjectSyncReceipt(disposition: .duplicate, revision: incoming)
        }
        let disposition: ProjectSyncDisposition
        if let current {
            if incoming.ancestors.contains(current.id) { disposition = .advanced }
            else if current.ancestors.contains(incoming.id) { disposition = .stale }
            else { disposition = .conflict }
        } else { disposition = .advanced }
        let directory = destination.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let count = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).count
        guard alreadyStored || count < Self.maximumRevisions else { throw ProjectSyncStoreError.oversized }
        if !alreadyStored { try Self.write(archive, to: destination) }
        var updated = index
        let key = incoming.projectID.uuidString
        if disposition == .advanced { updated.heads[key] = incoming.id }
        if disposition == .conflict {
            var branches = updated.conflicts[key] ?? []
            // An arriving ancestor of a known branch is already preserved there.
            let descendantExists = try branches.contains { id in
                try revision(revisionID: id, projectID: incoming.projectID).ancestors.contains(incoming.id)
            }
            if !descendantExists {
                branches.removeAll { incoming.ancestors.contains($0) }
                branches.append(incoming.id)
                guard branches.count <= 4096 else { throw ProjectSyncStoreError.oversized }
                updated.conflicts[key] = branches
            }
        }
        try persist(updated)
        return ProjectSyncReceipt(disposition: disposition, revision: incoming)
    }

    /// Explicit conflict resolution preserves the old head as another branch.
    func selectHead(projectID: UUID, revisionID: UUID) throws {
        let selected = try revision(revisionID: revisionID, projectID: projectID)
        var updated = index
        let key = projectID.uuidString
        var branches = updated.conflicts[key] ?? []
        branches.removeAll { $0 == revisionID || selected.ancestors.contains($0) }
        if let previous = updated.heads[key], previous != revisionID, !selected.ancestors.contains(previous), !branches.contains(previous) {
            branches.append(previous)
        }
        updated.heads[key] = revisionID
        updated.conflicts[key] = branches
        try persist(updated)
    }

    /// Captured local archive URLs are immutable and may be copied on a separate
    /// cloud worker without holding the serial revision or transport queue.
    static func copyCloudArchive(from local: URL, to directory: URL) throws {
        let bytes = try read(local, maximum: maximumArchiveBytes)
        let revision = try decode(bytes).revision
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = revision.projectID.uuidString + "-" + revision.id.uuidString + "." + archiveExtension
        let remote = directory.appendingPathComponent(name)
        try coordinatedWrite(remote) { destination in
            if FileManager.default.fileExists(atPath: destination.path) {
                guard try read(destination, maximum: maximumArchiveBytes) == bytes else { throw ProjectSyncStoreError.invalidArchive }
            } else { try write(bytes, to: destination) }
        }
    }

    static func cloudArchiveURLs(directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == archiveExtension }
        guard urls.count <= maximumRevisions else { throw ProjectSyncStoreError.oversized }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func readCloudArchive(_ file: URL) throws -> Data {
        try coordinatedRead(file) { url in
            let bytes = try read(url, maximum: maximumArchiveBytes)
            _ = try decode(bytes)
            return bytes
        }
    }

    /// Convenience for tests and offline import. Interactive hosts use the static
    /// cloud helpers on a worker, then ingest one result at a time on their queue.
    func synchronise(directory: URL) throws -> [ProjectSyncReceipt] {
        for file in try archiveURLs() { try Self.copyCloudArchive(from: file, to: directory) }
        var receipts: [ProjectSyncReceipt] = []
        for remote in try Self.cloudArchiveURLs(directory: directory) {
            receipts.append(try ingest(Self.readCloudArchive(remote)))
        }
        return receipts
    }

    private func archiveFile(revisionID: UUID, projectID: UUID) -> URL {
        root.appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent(revisionID.uuidString).appendingPathExtension(Self.archiveExtension)
    }

    private func persist(_ updated: Index) throws {
        let bytes = try JSONEncoder().encode(updated)
        guard bytes.count <= 8 * 1024 * 1024, updated.heads.count <= 4096 else { throw ProjectSyncStoreError.oversized }
        try Self.write(bytes, to: indexFile)
        index = updated
    }

    static func digest(_ payload: Data) -> String { SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined() }

    static func encode(revision: ProjectSyncRevision, payload: Data) throws -> Data {
        let header = try JSONEncoder().encode(revision)
        guard header.count <= maximumHeaderBytes, payload.count <= maximumPayloadBytes else { throw ProjectSyncStoreError.oversized }
        var result = magic
        let length = UInt32(header.count)
        result.append(contentsOf: [UInt8((length >> 24) & 255), UInt8((length >> 16) & 255), UInt8((length >> 8) & 255), UInt8(length & 255)])
        result.append(header)
        result.append(payload)
        _ = try decode(result)
        return result
    }

    static func decode(_ archive: Data) throws -> (revision: ProjectSyncRevision, payload: Data) {
        guard archive.count >= 13, archive.count <= maximumArchiveBytes, archive.prefix(8) == magic else { throw ProjectSyncStoreError.invalidArchive }
        let prefix = Array(archive.prefix(12))
        let length = (Int(prefix[8]) << 24) | (Int(prefix[9]) << 16) | (Int(prefix[10]) << 8) | Int(prefix[11])
        guard length > 0, length <= maximumHeaderBytes, length < archive.count - 12 else { throw ProjectSyncStoreError.invalidArchive }
        let headerEnd = archive.startIndex + 12 + length
        let revision = try JSONDecoder().decode(ProjectSyncRevision.self, from: archive.subdata(in: (archive.startIndex + 12)..<headerEnd))
        guard revision.version == 1, !revision.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              revision.name.utf8.count <= 160, !revision.name.hasPrefix("."), !revision.name.contains(":"),
              !revision.name.contains("/"), !revision.name.contains("\\"),
              revision.name.rangeOfCharacter(from: .controlCharacters) == nil,
              revision.payloadHash.utf8.count == 64, revision.payloadHash.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains(String($0))) }),
              revision.createdAt.timeIntervalSince1970.isFinite,
              revision.ancestors.count <= maximumAncestors, !revision.ancestors.contains(revision.id),
              Set(revision.ancestors).count == revision.ancestors.count else { throw ProjectSyncStoreError.invalidArchive }
        let payload = archive.subdata(in: headerEnd..<archive.endIndex)
        guard payload.count <= maximumPayloadBytes, digest(payload) == revision.payloadHash else { throw ProjectSyncStoreError.invalidArchive }
        return (revision, payload)
    }

    private static func write(_ bytes: Data, to file: URL) throws {
        try bytes.write(to: file, options: .atomic)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private static func read(_ file: URL, maximum: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0, size <= maximum else { throw ProjectSyncStoreError.oversized }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: maximum + 1) ?? Data()
        guard !bytes.isEmpty, bytes.count <= maximum else { throw ProjectSyncStoreError.oversized }
        return bytes
    }

    private static func coordinatedRead<T>(_ file: URL, operation: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error> = .failure(ProjectSyncStoreError.invalidArchive)
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in result = Result { try operation(url) } }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func coordinatedWrite(_ file: URL, operation: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(ProjectSyncStoreError.invalidArchive)
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in result = Result { try operation(url) } }
        if let coordinationError { throw coordinationError }
        try result.get()
    }
}

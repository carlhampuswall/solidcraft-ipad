import Foundation

private enum StoreTestError: Error { case failed(String) }

@main
struct ProjectSyncStoreTests {
    static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw StoreTestError.failed(message) }
    }

    static func rejects(_ operation: () throws -> Void, _ message: String) throws {
        do { try operation() } catch { return }
        throw StoreTestError.failed(message)
    }

    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-SyncTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try ProjectSyncStore(root: directory.appendingPathComponent("writer"))
        let readerRoot = directory.appendingPathComponent("reader")
        let reader = try ProjectSyncStore(root: readerRoot)
        let project = UUID()
        let firstBytes = Data("first native design".utf8)
        let first = try writer.publish(projectID: project, name: "Bracket", payload: firstBytes)
        let firstArchive = try writer.archive(revisionID: first.id, projectID: project)
        let second = try writer.publish(projectID: project, name: "Bracket", payload: Data("second native design".utf8))
        let secondArchive = try writer.archive(revisionID: second.id, projectID: project)
        try require(try writer.publish(projectID: project, name: "Bracket", payload: Data("second native design".utf8)) == second, "Identical saves must not generate sync feedback")
        try require(try reader.ingest(secondArchive).disposition == .advanced, "Child may arrive before its parent")
        try require(try reader.ingest(firstArchive).disposition == .stale, "Delayed iCloud ancestor must not downgrade direct update")
        try require(try reader.head(projectID: project)?.id == second.id, "Newest head must remain current")
        try require(try reader.ingest(secondArchive).disposition == .duplicate, "Duplicate transport delivery must be harmless")
        try require(try reader.payload(revisionID: first.id, projectID: project) == firstBytes, "Historical design bytes must be recoverable")
        let reopened = try ProjectSyncStore(root: readerRoot)
        try require(try reopened.head(projectID: project)?.id == second.id, "Head must persist across launches")

        let offline = try ProjectSyncStore(root: directory.appendingPathComponent("offline"))
        _ = try offline.ingest(firstArchive)
        let fork = try offline.publish(projectID: project, name: "Bracket", payload: Data("independent offline changes".utf8))
        let forkArchive = try offline.archive(revisionID: fork.id, projectID: project)
        try require(try reader.ingest(forkArchive).disposition == .conflict, "Concurrent edits must be preserved as a conflict")
        try require(try reader.head(projectID: project)?.id == second.id, "Conflict must not replace working head")
        try require(try reader.conflicts(projectID: project).map(\.id) == [fork.id], "Conflict branch must be discoverable")
        let forkNext = try offline.publish(projectID: project, name: "Bracket", payload: Data("continued offline changes".utf8))
        _ = try reader.ingest(offline.archive(revisionID: forkNext.id, projectID: project))
        try require(try reader.conflicts(projectID: project).map(\.id) == [forkNext.id], "Conflict descendants should replace branch tips, preserving archives")
        try reader.selectHead(projectID: project, revisionID: forkNext.id)
        try require(try reader.head(projectID: project)?.id == forkNext.id, "Explicit recovery may select another branch")
        try require(try reader.conflicts(projectID: project).map(\.id) == [second.id], "Selecting a conflict must retain previous head")
        try require(try reader.revisions().count == 4, "Every revision must remain available for backup")

        let restored = try ProjectSyncStore(root: readerRoot)
        try require(try restored.head(projectID: project)?.id == forkNext.id, "Startup must preserve an explicit conflict selection")
        // Simulate termination between durable archive write and index replace.
        let crashRoot = directory.appendingPathComponent("interrupted")
        let interrupted = try ProjectSyncStore(root: crashRoot)
        _ = try interrupted.ingest(firstArchive)
        let orphanFile = crashRoot.appendingPathComponent(project.uuidString).appendingPathComponent(second.id.uuidString).appendingPathExtension(ProjectSyncStore.archiveExtension)
        try secondArchive.write(to: orphanFile, options: .atomic)
        let recovered = try ProjectSyncStore(root: crashRoot)
        try require(try recovered.head(projectID: project)?.id == second.id, "Startup must replay an archive written before an interrupted index update")
        try FileManager.default.removeItem(at: crashRoot.appendingPathComponent("index.json"))
        let rebuilt = try ProjectSyncStore(root: crashRoot)
        try require(try rebuilt.head(projectID: project)?.id == second.id, "A missing index must rebuild heads from immutable ancestry")

        let cloud = directory.appendingPathComponent("cloud")
        _ = try writer.synchronise(directory: cloud)
        let newDevice = try ProjectSyncStore(root: directory.appendingPathComponent("new-device"))
        _ = try newDevice.synchronise(directory: cloud)
        try require(try newDevice.head(projectID: project)?.id == second.id, "Cloud import order must not change newest head")
        _ = try newDevice.synchronise(directory: cloud)
        try require(try newDevice.revisions().count == 2, "Repeated cloud sync must not duplicate backups")

        var corrupt = secondArchive
        corrupt[corrupt.count - 1] ^= 1
        try rejects({ _ = try reader.ingest(corrupt) }, "Payload corruption must fail integrity checks")
        var hugeHeader = firstArchive
        hugeHeader.replaceSubrange(8..<12, with: [255, 255, 255, 255])
        try rejects({ _ = try reader.ingest(hugeHeader) }, "Hostile header lengths must be bounded")
        for count in 0..<min(firstArchive.count, 200) {
            try rejects({ _ = try ProjectSyncStore.decode(Data(firstArchive.prefix(count))) }, "Truncated archives must fail")
        }
        try rejects({ _ = try writer.publish(projectID: UUID(), name: "../outside", payload: firstBytes) }, "Invalid project names must fail")
        try rejects({ _ = try writer.publish(projectID: UUID(), name: "Empty", payload: Data()) }, "Empty design payloads must fail")
        let colliding = ProjectSyncRevision(version: 1, id: first.id, projectID: project, name: "Changed", payloadHash: ProjectSyncStore.digest(firstBytes), createdAt: first.createdAt, ancestors: [])
        try rejects({ _ = try reader.ingest(ProjectSyncStore.encode(revision: colliding, payload: firstBytes)) }, "Immutable revision IDs must reject changed metadata")
        let cyclic = ProjectSyncRevision(version: 1, id: first.id, projectID: project, name: "Cycle", payloadHash: ProjectSyncStore.digest(firstBytes), createdAt: first.createdAt, ancestors: [first.id])
        try rejects({ _ = try ProjectSyncStore.encode(revision: cyclic, payload: firstBytes) }, "Revision ancestry must reject self-cycles")
        let symbolic = directory.appendingPathComponent("symbolic.solidcraft")
        let source = directory.appendingPathComponent("source.solidcraft")
        try firstBytes.write(to: source)
        try FileManager.default.createSymbolicLink(at: symbolic, withDestinationURL: source)
        try rejects({ _ = try writer.publish(projectID: UUID(), name: "Symlink", file: symbolic) }, "Design snapshots must reject symbolic links")
        print("PASS Apple sync store: out-of-order delivery, persistence, interrupted writes, deduplication, conflicts, recovery, cloud archives, hostile input")
    }
}

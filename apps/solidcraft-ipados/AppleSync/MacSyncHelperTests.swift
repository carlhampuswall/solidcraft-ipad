import Foundation

/// No Keychain, networking, preferences or user-library access.
@main
struct MacSyncHelperTests {
    enum Failure: Error { case failed(String) }
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-Helper-Test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Part.solidcraft")
        try Data("abc".utf8).write(to: file)
        let hash = try MacSyncWorkingFile.payloadHash(file)
        guard hash == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" else {
            throw Failure.failed("working file digest differs from the SHA-256 reference")
        }
        let link = root.appendingPathComponent("Link.solidcraft")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        do { _ = try MacSyncWorkingFile.payloadHash(link); throw Failure.failed("symlink accepted") }
        catch is ProjectSyncStoreError {}
        let large = root.appendingPathComponent("Large.solidcraft")
        try Data([1]).write(to: large)
        let output = try FileHandle(forWritingTo: large)
        try output.truncate(atOffset: UInt64(ProjectSyncStore.maximumPayloadBytes + 1))
        try output.close()
        do { _ = try MacSyncWorkingFile.payloadHash(large); throw Failure.failed("oversized file accepted") }
        catch is ProjectSyncStoreError {}
        try Data().write(to: file)
        do { _ = try MacSyncWorkingFile.payloadHash(file); throw Failure.failed("empty file accepted") }
        catch is ProjectSyncStoreError {}
        print("PASS helper working-file hashes, empty files, symlinks and oversized files")
    }
}

import CryptoKit
import Foundation

/// The explicitly selected private folder is the enrollment authority. Only
/// public keys are exchanged there; first-seen peer keys are pinned locally.
/// All access belongs to the host's serial cloud worker, never the main queue.
final class ProjectSyncCloudPairing {
    struct Peer: Codable, Equatable {
        let id: UUID
        let name: String
        let publicKey: Data
    }

    struct Scan {
        let peers: [Peer]
        let rejected: Bool
    }

    enum Failure: Error { case invalidIdentity, invalidRecord, invalidPins, changedOwnIdentity }

    private struct Record: Codable {
        var version = 1
        let peer: Peer
    }

    private struct Pins: Codable {
        var version = 1
        var keys: [String: Data] = [:]
    }

    private static let maximumRecordBytes = 4096
    private static let maximumPinsBytes = 32 * 1024
    private static let maximumRecords = 128
    private static let maximumDevices = 64
    private let privateKey: Curve25519.KeyAgreement.PrivateKey
    private let local: Peer
    private let pinFile: URL

    init(privateKey: Data, deviceID: UUID, displayName: String, pinDirectory: URL) throws {
        guard privateKey.count == 32 else { throw Failure.invalidIdentity }
        let agreement = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey)
        let name = String(displayName.prefix(64))
        let peer = Peer(id: deviceID, name: name, publicKey: agreement.publicKey.rawRepresentation)
        guard Self.valid(peer) else { throw Failure.invalidIdentity }
        self.privateKey = agreement
        local = peer
        try FileManager.default.createDirectory(at: pinDirectory, withIntermediateDirectories: true)
        pinFile = pinDirectory.appendingPathComponent("cloud-pairing-pins.json")
        _ = try Self.readPins(pinFile)
    }

    func exchange(in directory: URL) throws -> Scan {
        let folderInfo = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderInfo.isDirectory == true, folderInfo.isSymbolicLink != true else { throw Failure.invalidRecord }
        let localFile = directory.appendingPathComponent(Self.filename(local))
        let localBytes = try JSONEncoder().encode(Record(peer: local))
        #if DEBUG
        projectSyncTrace("enrollment.own.write.begin")
        #endif
        try Self.writeCoordinated(localBytes, to: localFile)
        #if DEBUG
        projectSyncTrace("enrollment.own.write.end")
        #endif
        let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "scpeer" }
        // Reject the whole enrollment list if it is excessive, retaining cloud
        // backup operation without trusting an arbitrary filesystem prefix.
        guard entries.count <= Self.maximumRecords else { return Scan(peers: [], rejected: true) }
        var groups: [UUID: [Peer]] = [:]
        var rejected = false
        for file in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                #if DEBUG
                projectSyncTrace("enrollment.peer.read \(file.lastPathComponent)")
                #endif
                let record = try JSONDecoder().decode(Record.self, from: Self.readCoordinated(file))
                #if DEBUG
                projectSyncTrace("enrollment.peer.read.end")
                #endif
                guard record.version == 1, Self.valid(record.peer), Self.filename(record.peer) == file.lastPathComponent else {
                    throw Failure.invalidRecord
                }
                if record.peer.id == local.id {
                    if record.peer.publicKey != local.publicKey { rejected = true }
                    continue
                }
                guard groups[record.peer.id] != nil || groups.count < Self.maximumDevices else {
                    rejected = true
                    continue
                }
                groups[record.peer.id, default: []].append(record.peer)
            } catch { rejected = true }
        }
        #if DEBUG
        projectSyncTrace("enrollment.pins.begin")
        #endif
        let scan = try enroll(groups: groups, rejected: rejected)
        #if DEBUG
        projectSyncTrace("enrollment.pins.end")
        #endif
        return scan
    }

    /// Old and replacement coordinators can overlap during suspension. The
    /// entire local trust decision is coordinated, including its initial read;
    /// an atomic final rename alone would still lose another host's new pins.
    private func enroll(groups: [UUID: [Peer]], rejected: Bool) throws -> Scan {
        var coordinationError: NSError?
        var result: Result<Scan, Error> = .failure(Failure.invalidPins)
        NSFileCoordinator().coordinate(writingItemAt: pinFile, options: [], error: &coordinationError) { url in
            result = Result {
                let pins = try Self.readPins(url)
                var updated = pins
                var accepted: [Peer] = []
                var rejected = rejected
                // Cloud reads have all finished before this local exclusive
                // accessor starts, avoiding locks across provider downloads.
                for id in groups.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                    guard let records = groups[id] else { continue }
                    if let pinned = pins.keys[id.uuidString] {
                        let matching = records.filter { $0.publicKey == pinned }
                        if records.contains(where: { $0.publicKey != pinned }) { rejected = true }
                        if let peer = matching.first { accepted.append(peer) }
                    } else {
                        let keys = Set(records.map(\.publicKey))
                        guard keys.count == 1, let peer = records.first, updated.keys.count < Self.maximumDevices else {
                            rejected = true
                            continue
                        }
                        // Reject low-order points before pinning the identity.
                        do { _ = try deriveKey(with: peer) }
                        catch { rejected = true; continue }
                        updated.keys[id.uuidString] = peer.publicKey
                        accepted.append(peer)
                    }
                }
                if updated.keys != pins.keys { try Self.writeLocal(try JSONEncoder().encode(updated), to: url) }
                return Scan(peers: accepted, rejected: rejected)
            }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func readPins(_ file: URL) throws -> Pins {
        guard FileManager.default.fileExists(atPath: file.path) else { return Pins() }
        let loaded = try JSONDecoder().decode(Pins.self, from: read(file, maximum: maximumPinsBytes))
        guard loaded.version == 1, loaded.keys.count <= maximumDevices,
              loaded.keys.allSatisfy({ UUID(uuidString: $0.key) != nil && $0.value.count == 32 }) else { throw Failure.invalidPins }
        return loaded
    }

    func deriveKey(with peer: Peer) throws -> Data {
        guard Self.valid(peer), peer.id != local.id, peer.publicKey != local.publicKey else { throw Failure.invalidRecord }
        let remote = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer.publicKey)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: remote)
        let ordered = [local, peer].sorted { $0.id.uuidString < $1.id.uuidString }
        var context = Data("SolidCraft.CloudPairing.v1\n".utf8)
        // UUID strings and public keys have fixed lengths, making this transcript
        // unambiguous. Device names never affect the cryptographic identity.
        for member in ordered {
            context.append(Data(member.id.uuidString.utf8))
            context.append(member.publicKey)
        }
        let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self,
            salt: Data("SolidCraft.CloudPairing.TLS-PSK.v1".utf8), sharedInfo: context, outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    private static func valid(_ peer: Peer) -> Bool {
        !peer.name.isEmpty && peer.name.utf8.count <= 256 &&
            peer.name.rangeOfCharacter(from: .controlCharacters) == nil && peer.publicKey.count == 32
    }

    private static func filename(_ peer: Peer) -> String {
        let digest = SHA256.hash(data: peer.publicKey).map { String(format: "%02x", $0) }.joined()
        return peer.id.uuidString + "-" + digest + ".scpeer"
    }

    private static func read(_ file: URL, maximum: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= maximum else { throw Failure.invalidRecord }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let bytes = try input.read(upToCount: maximum + 1) ?? Data()
        guard !bytes.isEmpty, bytes.count <= maximum else { throw Failure.invalidRecord }
        return bytes
    }

    private static func readCoordinated(_ file: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(Failure.invalidRecord)
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result { try read(url, maximum: maximumRecordBytes) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private static func writeCoordinated(_ bytes: Data, to file: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(Failure.invalidRecord)
        NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: &coordinationError) { url in
            #if DEBUG
            projectSyncTrace("enrollment.own.write.accessor")
            #endif
            result = Result {
                if FileManager.default.fileExists(atPath: url.path) {
                    let existing = try JSONDecoder().decode(Record.self, from: read(url, maximum: maximumRecordBytes))
                    let current = try JSONDecoder().decode(Record.self, from: bytes)
                    guard existing.version == 1, existing.peer.id == current.peer.id,
                          existing.peer.publicKey == current.peer.publicKey else { throw Failure.changedOwnIdentity }
                    // The public key is immutable. A harmless device rename can
                    // update its label without changing enrollment or TLS keys.
                    if existing.peer.name == current.peer.name { return }
                }
                try writeLocal(bytes, to: url)
            }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    private static func writeLocal(_ bytes: Data, to file: URL) throws {
        try bytes.write(to: file, options: .atomic)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        try output.synchronize()
    }
}

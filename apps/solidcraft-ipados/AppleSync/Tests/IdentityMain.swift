import Foundation
import CryptoKit

@main
struct ProjectSyncIdentityTests {
    enum CheckError: Error { case failed }

    static func main() throws {
        let input = String(repeating: "0123456789abcdef", count: 4)
        let decoded = try ProjectSyncIdentity.decodePairingCode(input)
        guard decoded.count == 32,
              decoded.prefix(8) == Data([1, 35, 69, 103, 137, 171, 205, 239]),
              try ProjectSyncIdentity.decodePairingCode(" \n" + input.uppercased() + "\t") == decoded else {
            throw CheckError.failed
        }
        for invalid in ["", String(input.dropLast()), input + "0", String(repeating: "g", count: 64),
                        String(repeating: "é", count: 32), " " + String(input.dropLast())] {
            do {
                _ = try ProjectSyncIdentity.decodePairingCode(invalid)
                throw CheckError.failed
            } catch ProjectSyncIdentity.Failure.invalidPairingCode {}
        }
        print("PASS exact pairing-code bytes, uppercase/paste whitespace, malformed and Unicode rejection; no Keychain mutation")
        try cloudPairing()
    }

    private static func cloudPairing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-CloudPairingTests-" + UUID().uuidString)
        let folder = root.appendingPathComponent("cloud", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let aID = UUID(), bID = UUID(), cID = UUID()
        let aKey = Data(repeating: 1, count: 32), bKey = Data(repeating: 2, count: 32), cKey = Data(repeating: 3, count: 32)
        let a = try ProjectSyncCloudPairing(privateKey: aKey, deviceID: aID, displayName: "iPad", pinDirectory: root.appendingPathComponent("a"))
        let b = try ProjectSyncCloudPairing(privateKey: bKey, deviceID: bID, displayName: "Mac", pinDirectory: root.appendingPathComponent("b"))
        guard try a.exchange(in: folder).peers.isEmpty else { throw CheckError.failed }
        let bScan = try b.exchange(in: folder)
        let aScan = try a.exchange(in: folder)
        guard !aScan.rejected, !bScan.rejected, let peerB = aScan.peers.first, let peerA = bScan.peers.first,
              peerB.id == bID, peerA.id == aID else { throw CheckError.failed }
        let agreed = try a.deriveKey(with: peerB)
        guard agreed.count == 32, try b.deriveKey(with: peerA) == agreed else { throw CheckError.failed }
        let renamed = ProjectSyncCloudPairing.Peer(id: bID, name: "Renamed Mac", publicKey: peerB.publicKey)
        let otherID = ProjectSyncCloudPairing.Peer(id: cID, name: "Same public key, different device", publicKey: peerB.publicKey)
        guard try a.deriveKey(with: renamed) == agreed, try a.deriveKey(with: otherID) != agreed else { throw CheckError.failed }
        let c = try ProjectSyncCloudPairing(privateKey: cKey, deviceID: cID, displayName: "Other Mac", pinDirectory: root.appendingPathComponent("c"))
        _ = try c.exchange(in: folder)
        let all = try a.exchange(in: folder)
        guard all.peers.count == 2, all.peers.map(\.id) == all.peers.map(\.id).sorted(by: { $0.uuidString < $1.uuidString }) else {
            throw CheckError.failed
        }
        let existingFiles = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in existingFiles {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard !text.contains(aKey.base64EncodedString()), !text.contains(bKey.base64EncodedString()),
                  !text.contains(cKey.base64EncodedString()), !text.lowercased().contains("private") else { throw CheckError.failed }
        }
        // An attacker who can write the enrollment folder can announce a new
        // identity, but cannot silently substitute an already pinned device key.
        let replacement = try ProjectSyncCloudPairing(privateKey: cKey, deviceID: bID, displayName: "Replaced Mac", pinDirectory: root.appendingPathComponent("replacement"))
        _ = try replacement.exchange(in: folder)
        let pinned = try a.exchange(in: folder)
        guard pinned.rejected, pinned.peers.contains(peerB),
              pinned.peers.filter({ $0.id == bID }).count == 1 else { throw CheckError.failed }
        let restored = try ProjectSyncCloudPairing(privateKey: aKey, deviceID: aID, displayName: "iPad", pinDirectory: root.appendingPathComponent("a"))
        guard try restored.exchange(in: folder).peers.contains(peerB) else { throw CheckError.failed }
        let fresh = try ProjectSyncCloudPairing(privateKey: Data(repeating: 4, count: 32), deviceID: UUID(), displayName: "Fresh device", pinDirectory: root.appendingPathComponent("fresh"))
        let ambiguous = try fresh.exchange(in: folder)
        guard ambiguous.rejected, !ambiguous.peers.contains(where: { $0.id == bID }) else { throw CheckError.failed }
        try Data("not JSON".utf8).write(to: folder.appendingPathComponent("malformed.scpeer"))
        try Data(repeating: 0, count: 4097).write(to: folder.appendingPathComponent("oversized.scpeer"))
        if let existing = existingFiles.first {
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("symlink.scpeer"), withDestinationURL: existing)
        }
        let malformed = try a.exchange(in: folder)
        guard malformed.rejected, malformed.peers.contains(peerB) else { throw CheckError.failed }
        do {
            _ = try a.deriveKey(with: .init(id: UUID(), name: "Invalid point", publicKey: Data(repeating: 0, count: 32)))
            throw CheckError.failed
        } catch is CryptoKitError {} catch ProjectSyncCloudPairing.Failure.invalidRecord {}
        let excessive = root.appendingPathComponent("excessive", isDirectory: true)
        try FileManager.default.createDirectory(at: excessive, withIntermediateDirectories: true)
        for index in 0..<129 { try Data([0]).write(to: excessive.appendingPathComponent("\(index).scpeer")) }
        let bounded = try a.exchange(in: excessive)
        guard bounded.rejected, bounded.peers.isEmpty else { throw CheckError.failed }
        print("PASS public-only cloud enrollment, reciprocal X25519 keys, UUID binding, stable pins, ambiguous/substituted keys, malformed/symlink/oversized records and device bounds")
        try concurrentPins(root: root, localKey: aKey, localID: aID, firstKey: bKey, firstID: bID, secondKey: cKey, secondID: cID)
    }

    private static func concurrentPins(root: URL, localKey: Data, localID: UUID,
                                       firstKey: Data, firstID: UUID, secondKey: Data, secondID: UUID) throws {
        let firstFolder = root.appendingPathComponent("first-concurrent-cloud", isDirectory: true)
        let secondFolder = root.appendingPathComponent("second-concurrent-cloud", isDirectory: true)
        for folder in [firstFolder, secondFolder] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let firstPeer = try ProjectSyncCloudPairing(privateKey: firstKey, deviceID: firstID, displayName: "First peer", pinDirectory: root.appendingPathComponent("first-peer"))
        let secondPeer = try ProjectSyncCloudPairing(privateKey: secondKey, deviceID: secondID, displayName: "Second peer", pinDirectory: root.appendingPathComponent("second-peer"))
        _ = try firstPeer.exchange(in: firstFolder)
        _ = try secondPeer.exchange(in: secondFolder)
        for iteration in 0..<8 {
            let pins = root.appendingPathComponent("concurrent-pins-\(iteration)")
            let old = try ProjectSyncCloudPairing(privateKey: localKey, deviceID: localID, displayName: "Old host", pinDirectory: pins)
            let replacement = try ProjectSyncCloudPairing(privateKey: localKey, deviceID: localID, displayName: "Replacement host", pinDirectory: pins)
            let identities = [old, replacement]
            let folders = [firstFolder, secondFolder]
            let lock = NSLock()
            var errors: [String] = []
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    let result = try identities[index].exchange(in: folders[index])
                    if result.rejected || result.peers.count != 1 {
                        lock.lock(); errors.append("Concurrent enrollment rejected"); lock.unlock()
                    }
                } catch { lock.lock(); errors.append(String(describing: error)); lock.unlock() }
            }
            let bytes = try Data(contentsOf: pins.appendingPathComponent("cloud-pairing-pins.json"))
            let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            let saved = object?["keys"] as? [String: String]
            guard errors.isEmpty, saved?.count == 2, saved?[firstID.uuidString] != nil,
                  saved?[secondID.uuidString] != nil else { throw CheckError.failed }
        }
        // Check both durable pins after a host restart, including the identity
        // whose write could otherwise have been lost by the competing host.
        let changedFirst = try ProjectSyncCloudPairing(privateKey: Data(repeating: 5, count: 32), deviceID: firstID,
            displayName: "Substituted first", pinDirectory: root.appendingPathComponent("changed-first"))
        let changedSecond = try ProjectSyncCloudPairing(privateKey: Data(repeating: 6, count: 32), deviceID: secondID,
            displayName: "Substituted second", pinDirectory: root.appendingPathComponent("changed-second"))
        _ = try changedFirst.exchange(in: firstFolder)
        _ = try changedSecond.exchange(in: secondFolder)
        let restored = try ProjectSyncCloudPairing(privateKey: localKey, deviceID: localID, displayName: "Restored",
            pinDirectory: root.appendingPathComponent("concurrent-pins-7"))
        let first = try restored.exchange(in: firstFolder), second = try restored.exchange(in: secondFolder)
        let firstPublic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: firstKey).publicKey.rawRepresentation
        let secondPublic = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secondKey).publicKey.rawRepresentation
        guard first.rejected, second.rejected, first.peers.count == 1, second.peers.count == 1,
              first.peers.first?.publicKey == firstPublic, second.peers.first?.publicKey == secondPublic else {
            throw CheckError.failed
        }
        print("PASS overlapping coordinators preserve both pins and reject both later substitutions")
    }
}

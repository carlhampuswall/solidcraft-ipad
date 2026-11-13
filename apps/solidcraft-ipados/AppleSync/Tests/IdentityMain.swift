import Foundation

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
    }
}

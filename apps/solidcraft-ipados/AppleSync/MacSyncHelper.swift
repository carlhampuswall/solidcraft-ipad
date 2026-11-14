import Foundation
import CryptoKit

/// Apple services run out of process; the Rust desktop retains all CAD ownership.
/// Standard input/output carry bounded JSON control messages, never design bytes.
#if !PROJECT_SYNC_HELPER_TESTS
@main
struct MacSyncHelper {
    // The command handlers intentionally capture Runner weakly. Retain its
    // service root explicitly for the complete lifetime of this process.
    private static var retainedRunner: Runner?

    static func main() {
        do {
            let runner = try Runner()
            retainedRunner = runner
            runner.run()
            dispatchMain()
        } catch {
            FileHandle.standardError.write(Data("SolidCraft sync could not start: \(error)\n".utf8))
        }
    }
}

#endif

enum MacSyncWorkingFile {
    static func payloadHash(_ file: URL) throws -> String {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size > 0, size <= ProjectSyncStore.maximumPayloadBytes else { throw ProjectSyncStoreError.oversized }
        let input = try FileHandle(forReadingFrom:file)
        defer { try? input.close() }
        var digest = SHA256()
        var count = 0
        while let chunk = try input.read(upToCount:64 * 1024), !chunk.isEmpty {
            count += chunk.count
            guard count <= ProjectSyncStore.maximumPayloadBytes else { throw ProjectSyncStoreError.oversized }
            digest.update(data:chunk)
        }
        guard count == size else { throw ProjectSyncStoreError.invalidState }
        return digest.finalize().map { String(format:"%02x", $0) }.joined()
    }
}

private final class Runner {
    private let queue = DispatchQueue(label: "SolidCraft.sync.helper")
    private let defaults = UserDefaults(suiteName: "com.solidcraft.desktop.project-sync") ?? .standard
    private let root: URL
    private let coordinator: ProjectSyncCoordinator
    private var pending: [String: (Bool) -> Void] = [:]
    private let standardInput = FileHandle.standardInput
    private var input = Data()
    private var paths: [String: String]
    private var projects: [String: [String: String]]
    private var cloudURL: URL?
    private var cloudScope = false
    private var automaticPairing: Bool { !defaults.bool(forKey: "SolidCraft.sync.automaticPairingDisabled") }

    init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        root = support.appendingPathComponent("SolidCraft/ProjectSync", isDirectory: true)
        paths = defaults.dictionary(forKey: "SolidCraft.sync.paths") as? [String: String] ?? [:]
        projects = defaults.dictionary(forKey: "SolidCraft.sync.projects") as? [String: [String: String]] ?? [:]
        let device = ProjectSyncIdentity.loadOrCreateDeviceID(defaults: defaults)
        coordinator = try ProjectSyncCoordinator(root: root.appendingPathComponent("Revisions", isDirectory: true),
            deviceID: device, displayName: Host.current().localizedName ?? "Mac")
        coordinator.onEvent = { [weak self] event in self?.queue.async { self?.event(event) } }
    }

    func run() {
        #if DEBUG
        projectSyncTrace("helper.runner.start")
        #endif
        standardInput.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { exit(0) }
            self?.queue.async { self?.receive(bytes) }
        }
        queue.async {
            if let bookmark = self.defaults.data(forKey: "SolidCraft.sync.cloudBookmark") {
                do {
                    var stale = false
                    let url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
                        relativeTo: nil, bookmarkDataIsStale: &stale)
                    try self.cloud(url)
                } catch { self.emit(["event": "failed", "message": String(describing: error)]) }
            }
            self.emit(["event": "ready"])
            self.emit(["event": "automatic_pairing", "enabled": self.automaticPairing])
            self.emitProjects()
        }
    }

    private func emit(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message), data.count <= 1024 * 1024 else { return }
        FileHandle.standardOutput.write(data + Data([10]))
    }

    private func receive(_ bytes: Data) {
        guard input.count + bytes.count <= 1024 * 1024 else { exit(1) }
        input.append(bytes)
        while let newline = input.firstIndex(of: 10) {
            let line = input.prefix(upTo: newline)
            input.removeSubrange(...newline)
            do {
                guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                try command(message)
            } catch { emit(["event": "failed", "message": String(describing: error)]) }
        }
    }

    private func command(_ message: [String: Any]) throws {
        #if DEBUG
        let known = ["enable", "pair", "automatic_pairing", "connect", "cloud", "open", "attach", "publish", "ack", "edit", "offline", "projects", "history", "restore", "stop"]
        let kind = message["command"] as? String ?? "unknown"
        projectSyncTrace("helper.command.\(known.contains(kind) ? kind : "unknown")")
        #endif
        switch message["command"] as? String {
        case "enable":
            if try ProjectSyncIdentity.pairingKey() == nil { _ = try ProjectSyncIdentity.generatePairingCode() }
            if let key = try ProjectSyncIdentity.pairingKey() { coordinator.start(pairingKey: key) }
            emit(["event": "pairing", "code": try ProjectSyncIdentity.pairingCode() ?? ""])
        case "pair":
            guard let code = message["code"] as? String else { return }
            let key = try ProjectSyncIdentity.decodePairingCode(code)
            coordinator.stop()
            _ = try ProjectSyncIdentity.usePairingCode(code)
            defaults.set(true, forKey: "SolidCraft.sync.automaticPairingDisabled")
            coordinator.setAutomaticPairing(false)
            coordinator.start(pairingKey: key)
            emit(["event": "pairing", "code": code])
            emit(["event": "automatic_pairing", "enabled": false])
        case "automatic_pairing":
            guard let enabled = message["enabled"] as? Bool else { return }
            defaults.set(!enabled, forKey: "SolidCraft.sync.automaticPairingDisabled")
            coordinator.setAutomaticPairing(enabled)
            emit(["event": "automatic_pairing", "enabled": enabled])
        case "connect":
            if let text = message["peer"] as? String, let id = UUID(uuidString: text) { coordinator.connect(peerID: id) }
        case "cloud":
            if let path = message["path"] as? String, path.hasPrefix("/"), path.utf8.count < 4096 {
                try cloud(URL(fileURLWithPath: path, isDirectory: true))
            }
        case "open", "attach":
            guard let path = message["path"] as? String, path.hasPrefix("/"), path.utf8.count < 4096 else { return }
            let key = URL(fileURLWithPath: path).standardizedFileURL.path
            if message["command"] as? String == "attach", paths[key] == nil {
                emit(["event":"unmanaged", "path":path])
                return
            }
            let project = paths[key].flatMap(UUID.init(uuidString:)) ?? UUID()
            guard paths.count < 4096 || paths[key] != nil else {
                emit(["event":"stale", "project":project.uuidString, "path":path])
                return
            }
            do {
                let hash = try MacSyncWorkingFile.payloadHash(URL(fileURLWithPath: path))
                coordinator.backupIfMissing(projectID: project, name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, file: URL(fileURLWithPath: path))
                coordinator.open(projectID: project, expectedPayloadHash: hash) { accepted in
                    self.queue.async {
                        guard accepted else {
                            self.emit(["event":"stale", "project":project.uuidString, "path":path])
                            self.emitProjects()
                            return
                        }
                        self.paths[key] = project.uuidString
                        self.projects[project.uuidString] = ["id":project.uuidString, "name":URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent, "path":path]
                        self.defaults.set(self.paths, forKey:"SolidCraft.sync.paths")
                        self.defaults.set(self.projects, forKey:"SolidCraft.sync.projects")
                        self.emit(["event":"opened", "project":project.uuidString, "path":path])
                        self.emitProjects()
                    }
                }
            } catch {
                emit(["event":"stale", "project":project.uuidString, "path":path])
                emit(["event":"failed", "message":String(describing:error)])
            }
        case "publish":
            guard let text = message["project"] as? String, let id = UUID(uuidString: text),
                  let path = message["path"] as? String, path.hasPrefix("/"), path.utf8.count < 4096 else { return }
            let token = message["token"] as? String ?? ""
            coordinator.publish(projectID: id, name: message["name"] as? String ?? "Project", file: URL(fileURLWithPath: path)) { result in
                self.queue.async {
                    switch result {
                    case .success(let revision):
                        let workingPath = URL(fileURLWithPath: path).standardizedFileURL.path
                        if self.paths[workingPath] == id.uuidString {
                            // Received snapshots may have been loaded into an existing
                            // working file. Open project must follow that file after a save.
                            self.projects[id.uuidString] = ["id": id.uuidString, "name": revision.name, "path": workingPath]
                            self.defaults.set(self.projects, forKey: "SolidCraft.sync.projects")
                            self.emitProjects()
                        }
                        self.emit(["event": "published", "token": token, "ok": true])
                    case .failure(let error): self.emit(["event": "published", "token": token, "ok": false, "message": String(describing: error)])
                    }
                }
            }
        case "ack":
            if let token = message["token"] as? String { pending.removeValue(forKey: token)?(message["ok"] as? Bool == true) }
        case "edit": coordinator.requestEditing()
        case "offline": coordinator.setOfflineEditing()
        case "projects": emitProjects()
        case "history":
            coordinator.history { revisions in
                self.queue.async { self.emit(["event": "history", "revisions": revisions.prefix(1000).map { ["project": $0.projectID.uuidString, "revision": $0.id.uuidString, "name": $0.name, "date": ISO8601DateFormatter().string(from: $0.createdAt)] }]) }
            }
        case "restore":
            if let p = message["project"] as? String, let project = UUID(uuidString: p),
               let r = message["revision"] as? String, let revision = UUID(uuidString: r) {
                coordinator.restore(revisionID: revision, projectID: project)
            }
        case "stop": coordinator.stop()
        default: break
        }
    }

    deinit {
        #if DEBUG
        projectSyncTrace("helper.runner.deinit")
        #endif
    }

    private func cloud(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
        let access = url.startAccessingSecurityScopedResource()
        let bookmark = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        if cloudScope { cloudURL?.stopAccessingSecurityScopedResource() }
        cloudURL = url; cloudScope = access
        defaults.set(bookmark, forKey: "SolidCraft.sync.cloudBookmark")
        coordinator.setCloudDirectory(url, automaticPairing: automaticPairing)
        emit(["event": "cloud", "path": url.path])
    }

    private func safeName(_ name: String) -> String {
        let clean = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: ":", with: "_")
        return clean.isEmpty || clean.hasPrefix(".") ? "Project" : String(clean.prefix(120))
    }

    private func emitProjects() {
        emit(["event":"projects", "projects": Array(projects.values.prefix(256))])
    }

    private func callback(_ completion: @escaping (Bool) -> Void) -> String {
        let token = UUID().uuidString
        pending[token] = completion
        queue.asyncAfter(deadline: .now() + 60) { self.pending.removeValue(forKey: token)?(false) }
        return token
    }

    private func event(_ event: ProjectSyncCoordinator.Event) {
        switch event {
        case .status(let key): emit(["event": "status", "message": key])
        case .failed(let message): emit(["event": "failed", "message": message])
        case .peers(let peers): emit(["event": "peers", "peers": peers.map { ["id": $0.id.uuidString, "name": $0.name] }])
        case .accessChanged(let editing): emit(["event": "access", "editing": editing])
        case .prepareHandoff(let complete): emit(["event": "handoff", "token": callback(complete)])
        case .checkpoint(let complete): emit(["event": "checkpoint", "token": callback(complete)])
        case .received(let revision, let file, let complete):
            let destination = root.appendingPathComponent("Projects", isDirectory: true)
                .appendingPathComponent(revision.projectID.uuidString, isDirectory: true)
                .appendingPathComponent(revision.id.uuidString, isDirectory: true)
                .appendingPathComponent(safeName(revision.name)).appendingPathExtension("solidcraft")
            do {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(contentsOf: file).write(to: destination, options: .atomic)
                paths[destination.path] = revision.projectID.uuidString
                projects[revision.projectID.uuidString] = ["id": revision.projectID.uuidString, "name": revision.name, "path": destination.path]
                defaults.set(projects, forKey: "SolidCraft.sync.projects")
                emitProjects()
                defaults.set(paths, forKey: "SolidCraft.sync.paths")
                emit(["event": "received", "project": revision.projectID.uuidString, "revision": revision.id.uuidString,
                    "name": revision.name, "path": destination.path, "token": callback(complete)])
            } catch { complete(false); emit(["event": "failed", "message": String(describing: error)]) }
        }
    }
}

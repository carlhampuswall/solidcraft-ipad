import CryptoKit
import Foundation

/// Publishes locally saved designs to files managed by the selected Files provider.
struct ProjectDriveSync {
    private struct Revision: Codable, Equatable {
        let bytes: Int
        let sha256: String
    }

    private struct Link: Codable {
        var folder: Data
        let filename: String
        var published: Revision?
        var publishing: Revision?
    }

    private let directory: URL
    private var linkFile: URL { directory.appendingPathComponent(".drive-sync.json") }
    private let files = FileManager.default
    // File providers may block while materialising a document. Keep their I/O
    // off both the viewport and engine queues.
    static let queue = DispatchQueue(label: "SolidCraft.project-drive", qos: .utility, autoreleaseFrequency: .workItem)

    init(projectFile: URL) {
        directory = projectFile.deletingLastPathComponent()
    }

    var isEnabled: Bool { files.fileExists(atPath: linkFile.path) }

    func enable(_ project: ProjectRecord, in folder: URL) throws {
        guard !isEnabled else { throw ProjectLibrary.failure("drive_unavailable") }
        let didAccess = folder.startAccessingSecurityScopedResource()
        #if os(iOS)
        guard didAccess else { throw ProjectLibrary.failure("drive_unavailable") }
        #endif
        defer { if didAccess { folder.stopAccessingSecurityScopedResource() } }
        let bookmark = try folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        guard bookmark.count <= 64 * 1024 else { throw ProjectLibrary.failure("drive_unavailable") }
        let filename = try ProjectLibrary.validName(project.name) + ".solidcraft"
        let link = Link(folder: bookmark, filename: filename)
        try publish(project.file, link: link, in: folder, enabling: true)
    }

    func disable() throws {
        if isEnabled { try files.removeItem(at: linkFile) }
    }

    func publish(_ projectFile: URL) throws {
        guard isEnabled else { return }
        var link = try loadLink()
        var stale = false
        let folder = try URL(resolvingBookmarkData: link.folder, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        let didAccess = folder.startAccessingSecurityScopedResource()
        #if os(iOS)
        guard didAccess else { throw ProjectLibrary.failure("drive_unavailable") }
        #endif
        defer { if didAccess { folder.stopAccessingSecurityScopedResource() } }
        if stale {
            let bookmark = try folder.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            guard bookmark.count <= 64 * 1024 else { throw ProjectLibrary.failure("drive_unavailable") }
            link.folder = bookmark
            try store(link)
        }
        try publish(projectFile, link: link, in: folder, enabling: false)
    }

    private func publish(_ projectFile: URL, link: Link, in folder: URL, enabling: Bool) throws {
        let folderValues = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folderValues.isDirectory == true, folderValues.isSymbolicLink != true else {
            throw ProjectLibrary.failure("drive_unavailable")
        }
        let staging = files.temporaryDirectory.appendingPathComponent("SolidCraft-Drive-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let snapshot = staging.appendingPathComponent(link.filename)
        try files.copyItem(at: projectFile, to: snapshot)
        let local = try fingerprint(snapshot)
        let target = folder.appendingPathComponent(link.filename)
        var coordinationError: NSError?
        var result: Result<Void, Error> = .failure(ProjectLibrary.failure("drive_unavailable"))
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { coordinated in
            result = Result {
                var link = link
                let remote = try remoteRevision(coordinated, link: link, enabling: enabling)

                // Reconcile an interrupted write before accepting another revision.
                if let remote, remote == link.publishing {
                    link.published = remote
                    link.publishing = nil
                    try store(link)
                }
                guard remote == link.published else { throw ProjectLibrary.failure("drive_conflict") }
                if local == remote { return }
                if link.publishing != local {
                    link.publishing = local
                    try store(link)
                }

                // Stage on the destination volume so replacement never exposes partial bytes.
                let scratch = coordinated.deletingLastPathComponent()
                    .appendingPathComponent(".SolidCraft-Drive-" + UUID().uuidString)
                defer { try? files.removeItem(at: scratch) }
                try files.copyItem(at: snapshot, to: scratch)
                if remote == nil {
                    try files.moveItem(at: scratch, to: coordinated)
                } else {
                    _ = try files.replaceItemAt(coordinated, withItemAt: scratch)
                }
                link.published = local
                link.publishing = nil
                try store(link)
            }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    private func remoteRevision(_ file: URL, link: Link, enabling: Bool) throws -> Revision? {
        let values: URLResourceValues
        do {
            values = try file.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey,
            ])
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return nil
        }
        if enabling { throw ProjectLibrary.failure("drive_name_in_use") }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              values.ubiquitousItemHasUnresolvedConflicts != true else { throw ProjectLibrary.failure("drive_conflict") }
        if values.isUbiquitousItem == true, let status = values.ubiquitousItemDownloadingStatus, status != .current {
            try files.startDownloadingUbiquitousItem(at: file)
            throw ProjectLibrary.failure("drive_unavailable")
        }
        guard let size = values.fileSize, size == link.published?.bytes || size == link.publishing?.bytes else {
            throw ProjectLibrary.failure("drive_conflict")
        }
        return try fingerprint(file)
    }

    private func loadLink() throws -> Link {
        let values = try linkFile.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= 100 * 1024 else { throw ProjectLibrary.failure("drive_unavailable") }
        let link = try JSONDecoder().decode(Link.self, from: Data(contentsOf: linkFile))
        let name = String(link.filename.dropLast(".solidcraft".count))
        guard link.filename.hasSuffix(".solidcraft"), try ProjectLibrary.validName(name) == name,
              !link.folder.isEmpty, link.folder.count <= 64 * 1024,
              [link.published, link.publishing].compactMap({ $0 }).allSatisfy({ $0.bytes > 0 && $0.sha256.utf8.count == 64 }) else {
            throw ProjectLibrary.failure("drive_unavailable")
        }
        return link
    }

    private func store(_ link: Link) throws {
        try JSONEncoder().encode(link).write(to: linkFile, options: .atomic)
    }

    private func fingerprint(_ file: URL) throws -> Revision {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let expected = values.fileSize, expected > 0 else { throw ProjectLibrary.failure("drive_conflict") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytes = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            guard chunk.count <= expected - bytes else { throw ProjectLibrary.failure("drive_conflict") }
            bytes += chunk.count
            hash.update(data: chunk)
        }
        guard bytes == expected else { throw ProjectLibrary.failure("drive_conflict") }
        return Revision(bytes: bytes, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

enum ProjectDriveChange: Sendable {
    case enable(URL)
    case publish
    case disable

    var savesBeforePublishing: Bool {
        if case .disable = self { return false }
        return true
    }
}

import UIKit
import UniformTypeIdentifiers

/// Native file/network services only. Every design is opened and saved by Rust.
final class AppleProjectSyncHost: NSObject, UIDocumentPickerDelegate {
    private weak var session: NativeSession?
    private weak var presenter: UIViewController?
    private var coordinator: ProjectSyncCoordinator?
    private var starting = false
    private let setupQueue = DispatchQueue(label: "SolidCraft.sync.setup", qos: .utility)
    private var peers: [ProjectSyncNetwork.Peer] = []
    private var connected = false
    private var generation = UUID()
    private var message = "ui.sync.disabled"
    private var restoring = false
    private let defaults = NativeEnvironment.current.preferences
    private let enabledKey = "SolidCraft.sync.enabled"
    private let cloudKey = "SolidCraft.sync.cloudBookmark"
    private let automaticPairingDisabledKey = "SolidCraft.sync.automaticPairingDisabled"

    init(session: NativeSession) {
        self.session = session
        super.init()
        session.onSyncProjectChange = { [weak self] project in self?.selected(project) }
        session.onProjectSaved = { [weak self] project in self?.publish(project) }
        if defaults?.bool(forKey: enabledKey) == true { activate() }
    }

    func activate() {
        guard coordinator == nil, !starting, defaults?.bool(forKey: enabledKey) == true,
              NativeEnvironment.current.diagnosticDirectory == nil else { return }
        let token = UUID(); generation = token; starting = true
        let preferences = defaults ?? .standard
        let device = ProjectSyncIdentity.loadOrCreateDeviceID(defaults: preferences)
        let name = UIDevice.current.name
        let bookmark = preferences.data(forKey: cloudKey)
        setupQueue.async { [weak self] in
            let result = Result { () throws -> (ProjectSyncCoordinator, Data?, URL?, String?) in
                let root = try NativeEnvironment.current.supportDirectory().appendingPathComponent("SolidCraft/Sync", isDirectory: true)
                let coordinator = try ProjectSyncCoordinator(root: root, deviceID: device, displayName: name)
                var directory: URL?
                var bookmarkError: String?
                if let bookmark {
                    do {
                        var stale = false
                        directory = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                    } catch { bookmarkError = String(describing: error) }
                }
                return (coordinator, try ProjectSyncIdentity.pairingKey(), directory, bookmarkError)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.starting = false
                switch result {
                case .failure(let error): self.showFailure(error)
                case .success(let (coordinator, key, directory, bookmarkError)):
                    self.coordinator = coordinator
                    coordinator.onEvent = { [weak self] event in
                        DispatchQueue.main.async {
                            guard let self, self.generation == token else { return }
                            self.receive(event)
                        }
                    }
                    #if DEBUG
                    projectSyncTrace("host.activate folder=\(directory != nil) manualKey=\(key != nil)")
                    #endif
                    if let key { coordinator.start(pairingKey: key) }
                    if let directory {
                        coordinator.setCloudDirectory(directory, automaticPairing: !preferences.bool(forKey: self.automaticPairingDisabledKey))
                    }
                    self.message = "ui.sync.saved"
                    if let bookmarkError { self.message = bookmarkError }
                    if let project = self.session?.currentProject { self.selected(project) }
                    self.session?.listProjects { [weak self] result in
                        guard let self, self.generation == token, case .success(let projects) = result else { return }
                        for project in projects {
                            coordinator.backupIfMissing(projectID: project.id, name: project.name, file: project.file)
                        }
                    }
                }
            }
        }
    }

    func suspend() {
        generation = UUID(); starting = false
        coordinator?.stop(); coordinator = nil
        connected = false; peers = []
    }

    private func selected(_ project: ProjectRecord) {
        guard !restoring, let coordinator else { return }
        coordinator.open(projectID: project.id)
        coordinator.backupIfMissing(projectID: project.id, name: project.name, file: project.file)
    }

    private func publish(_ project: ProjectRecord) {
        guard !restoring, session?.syncEditing == true else { return }
        coordinator?.publish(projectID: project.id, name: project.name, file: project.file)
    }

    private func checkpoint(freeze: Bool, completion: @escaping (Bool) -> Void) {
        guard let session, let coordinator else { completion(false); return }
        if !freeze && !session.syncEditing { completion(true); return }
        let token = generation
        let projectID = session.currentProject?.id
        let wasEditing = session.syncEditing
        let finish: (Bool) -> Void = { [weak self] success in
            DispatchQueue.main.async {
                guard let self, self.generation == token, session.currentProject?.id == projectID else { completion(false); return }
                if !success && wasEditing { session.setSyncEditing(true) { _ in completion(false) } }
                else { completion(success) }
            }
        }
        let save = {
            session.saveProject { result in
                guard case .success = result, let project = session.currentProject, project.id == projectID else { finish(false); return }
                coordinator.publish(projectID: project.id, name: project.name, file: project.file) { result in
                    finish((try? result.get()) != nil)
                }
            }
        }
        session.setSyncEditing(false) { success in if success { save() } else { finish(false) } }
    }

    private func receive(_ event: ProjectSyncCoordinator.Event) {
        switch event {
        case .status(let key):
            message = key
            if key == "ui.sync.connected" { connected = true }
            if key == "ui.sync.disconnected" { connected = false }
        case .peers(let peers): self.peers = peers
        case .accessChanged(let editing):
            session?.setSyncEditing(editing)
            if !editing && message != "ui.sync.conflict" { message = "ui.sync.viewer" }
        case .checkpoint(let completion): checkpoint(freeze: false, completion: completion)
        case .prepareHandoff(let completion): checkpoint(freeze: true, completion: completion)
        case .received(let revision, let file, let completion):
            guard let session else { completion(false); return }
            restoring = true
            session.receiveSyncedProject(revision, source: file) { [weak self] success in
                self?.restoring = false; completion(success)
            }
        case .failed(let error):
            #if DEBUG
            projectSyncTrace("host.failure \(error)")
            #endif
            message = error
            // Keep the last error visible in the sync panel; networking does not
            // repeatedly interrupt modelling with modal alerts.
        }
    }

    func present(from controller: UIViewController) {
        presenter = controller
        let enabled = defaults?.bool(forKey: enabledKey) == true
        let panel = UIAlertController(title: text("title"), message: NativeText.value(message), preferredStyle: .actionSheet)
        add(panel, enabled ? "disable" : "enable") { [weak self] in
            guard let self else { return }
            self.defaults?.set(!enabled, forKey: self.enabledKey)
            if enabled { self.suspend(); self.session?.setSyncEditing(true) }
            else { self.activate() }
        }
        if enabled {
            add(panel, "choose_cloud") { [weak self] in self?.chooseCloud() }
            if defaults?.bool(forKey: automaticPairingDisabledKey) == true {
                add(panel, "automatic_pairing") { [weak self] in
                    guard let self else { return }
                    self.defaults?.set(false, forKey: self.automaticPairingDisabledKey)
                    self.coordinator?.setAutomaticPairing(true)
                }
            }
            add(panel, "new_pairing_key") { [weak self] in self?.newPairingCode() }
            add(panel, "apply_pairing_key") { [weak self] in self?.enterPairingCode() }
            for peer in peers {
                panel.addAction(UIAlertAction(title: peer.name, style: .default) { [weak self] _ in self?.coordinator?.connect(peerID: peer.id) })
            }
            if session?.syncEditing == false {
                add(panel, connected ? "edit_here" : "work_offline") { [weak self] in
                    if self?.connected == true { self?.coordinator?.requestEditing() }
                    else { self?.coordinator?.setOfflineEditing() }
                }
            }
            add(panel, "history") { [weak self] in self?.showHistory() }
        }
        panel.addAction(UIAlertAction(title: text("close"), style: .cancel))
        show(panel)
    }

    private func newPairingCode() {
        do {
            let code = try ProjectSyncIdentity.generatePairingCode()
            defaults?.set(true, forKey: automaticPairingDisabledKey)
            restart()
            let panel = UIAlertController(title: text("pairing_key"), message: text("pairing_help"), preferredStyle: .alert)
            panel.addTextField { field in field.text = code; field.isEnabled = true; field.autocorrectionType = .no; field.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
            add(panel, "copy") { UIPasteboard.general.string = code }
            panel.addAction(UIAlertAction(title: text("close"), style: .cancel))
            show(panel)
        } catch { showFailure(error) }
    }

    private func enterPairingCode() {
        let panel = UIAlertController(title: text("apply_pairing_key"), message: text("pairing_help"), preferredStyle: .alert)
        panel.addTextField { field in field.autocorrectionType = .no; field.autocapitalizationType = .none; field.isSecureTextEntry = true }
        add(panel, "apply_pairing_key") { [weak self, weak panel] in
            guard let self else { return }
            do {
                _ = try ProjectSyncIdentity.usePairingCode(panel?.textFields?.first?.text ?? "")
                self.defaults?.set(true, forKey: self.automaticPairingDisabledKey)
                self.restart()
            } catch { self.showFailure(error) }
        }
        panel.addAction(UIAlertAction(title: text("close"), style: .cancel))
        show(panel)
    }

    private func chooseCloud() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let directory = urls.first else { return }
        let access = directory.startAccessingSecurityScopedResource()
        defer { if access { directory.stopAccessingSecurityScopedResource() } }
        do {
            let data = try directory.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            defaults?.set(data, forKey: cloudKey)
            defaults?.set(false, forKey: automaticPairingDisabledKey)
            coordinator?.setCloudDirectory(directory, automaticPairing: true)
        } catch { showFailure(error) }
    }

    private func showHistory() {
        coordinator?.history { [weak self] revisions in
            DispatchQueue.main.async {
                guard let self else { return }
                let panel = UIAlertController(title: self.text("history"), message: self.connected ? self.text("restore_offline") : nil, preferredStyle: .actionSheet)
                for revision in revisions.filter({ $0.projectID == self.session?.currentProject?.id }).sorted(by: { $0.createdAt > $1.createdAt }).prefix(30) {
                    let title = revision.name + " · " + revision.createdAt.formatted(date: .abbreviated, time: .shortened)
                    let action = UIAlertAction(title: title, style: .default) { [weak self] _ in
                        self?.coordinator?.restore(revisionID: revision.id, projectID: revision.projectID)
                    }
                    action.isEnabled = !self.connected
                    panel.addAction(action)
                }
                panel.addAction(UIAlertAction(title: self.text("close"), style: .cancel))
                self.show(panel)
            }
        }
    }

    private func restart() { suspend(); activate() }
    private func text(_ key: String) -> String { NativeText.value("ui.sync." + key) }
    private func add(_ panel: UIAlertController, _ key: String, action: @escaping () -> Void) {
        panel.addAction(UIAlertAction(title: text(key), style: .default) { _ in action() })
    }
    private func show(_ panel: UIAlertController) {
        if let popover = panel.popoverPresentationController, let view = presenter?.view {
            popover.sourceView = view; popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        presenter?.present(panel, animated: true)
    }
    private func showFailure(_ error: Error) {
        message = String(describing: error)
        let panel = UIAlertController(title: text("title"), message: message, preferredStyle: .alert)
        panel.addAction(UIAlertAction(title: text("close"), style: .cancel))
        show(panel)
    }
}

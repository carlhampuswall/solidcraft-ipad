import UIKit
import UniformTypeIdentifiers

/// The phone workspace presents the same project library, model tree and camera
/// commands through a controller that only opens, imports and inspects designs.
final class FileViewerController: UIViewController, NativeSceneController, UIDocumentPickerDelegate {
    private let session = NativeSession()
    private let canvas = MetalCanvas()
    private let titleLabel = WorkspaceStyle.label(.headline)
    private let browser = ViewerModelBrowser()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let message = WorkspaceStyle.label(.footnote)
    private let files = DispatchQueue(label: "SolidCraft.viewer.files", qos: .userInitiated)
    private var active = false
    private var closed = false
    private var opening = false
    private var importSelection = false
    private var filename: String?
    private var projectID: UUID?

    private lazy var projectsButton = WorkspaceButton(ProjectText.text("title")) { [weak self] in self?.showProjects() }
    private lazy var openButton = WorkspaceButton(NativeText.value("ui.ipados.viewer.open_file"), prominent: true) { [weak self] in self?.chooseFile() }
    private lazy var modelButton = WorkspaceButton(WorkspaceStyle.text("browser")) { [weak self] in self?.toggleModel() }
    private lazy var viewButton = WorkspaceButton(WorkspaceStyle.text("view"), action: {})
    private lazy var fitButton = WorkspaceButton(WorkspaceStyle.text("fit")) { [weak self] in self?.fitModel() }
    private lazy var panel = WorkspacePanel(title: WorkspaceStyle.text("browser")) { [weak self] in self?.showModel(false) }
    private let viewport = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WorkspaceStyle.background
        projectsButton.artwork("folder", compact: true)
        modelButton.artwork("list", compact: true)
        viewButton.artwork("view_isometric", compact: true)
        fitButton.artwork("fit", compact: true)
        viewButton.showsMenuAsPrimaryAction = true
        viewButton.suppressesChoicesIndicator = true
        viewButton.menu = UIMenu(title: WorkspaceStyle.text("view"), children: standardViews())
        titleLabel.accessibilityTraits.insert(.header)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let toolbar = UIStackView(arrangedSubviews: [projectsButton, titleLabel, modelButton, viewButton, fitButton])
        toolbar.alignment = .center
        toolbar.spacing = 2
        message.numberOfLines = 0
        message.textAlignment = .center
        message.textColor = WorkspaceStyle.error
        message.isHidden = true

        browser.translatesAutoresizingMaskIntoConstraints = false
        panel.content.addSubview(browser)
        NSLayoutConstraint.activate([
            browser.leadingAnchor.constraint(equalTo: panel.content.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: panel.content.trailingAnchor),
            browser.topAnchor.constraint(equalTo: panel.content.topAnchor),
            browser.bottomAnchor.constraint(equalTo: panel.content.bottomAnchor),
        ])
        browser.onSelect = { [weak self] entity in
            guard let self, !self.opening, !self.closed else { return }
            self.canvas.cancelInput()
            self.session.selectEntity(entity.dictionary, additive: false)
        }
        panel.isHidden = true
        viewport.addArrangedSubview(canvas)
        viewport.distribution = .fillEqually
        viewport.spacing = 4
        let content = UIStackView(arrangedSubviews: [toolbar, viewport, message])
        content.axis = .vertical
        [content, openButton, spinner].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let safe = view.safeAreaLayoutGuide
        let restingBottom = content.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        restingBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: safe.topAnchor),
            restingBottom,
            content.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            openButton.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            openButton.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            spinner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
        ])

        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = WorkspaceStyle.text("viewport")
        canvas.bodyMoveTapEnabled = false
        canvas.historyGesturesEnabled = false
        canvas.onResize = { [weak self] in self?.updateSurface() }
        canvas.onCancel = { [weak self] in self?.session.cancelInput() }
        canvas.onInput = { [weak self] sample in self?.session.record(sample) }
        session.onWorkspace = { [weak self] state in self?.browser.display(state) }
        session.onFailure = { [weak self] error in self?.showError(error.message) }
        session.onFrame = { [weak self] presented, revision, viewport, camera, document, metrics, _, _, _ in
            guard let self, self.active, presented, let metrics, metrics.count == 3,
                  let size = self.canvas.pixelSize,
                  abs(metrics[0] * metrics[2] - Double(size.width)) < 0.01,
                  abs(metrics[1] * metrics[2] - Double(size.height)) < 0.01,
                  abs(metrics[2] - Double(self.canvas.contentScaleFactor)) < 0.000001 else { return }
            self.canvas.geometryRevision = revision
            self.canvas.viewportEpoch = viewport
            self.canvas.cameraEpoch = camera
            self.canvas.documentID = document
        }
        updateControls()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        viewport.axis = view.bounds.width > view.bounds.height ? .horizontal : .vertical
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        canvas.updateDrawableSize()
    }

    func activate() {
        loadViewIfNeeded()
        active = true
        session.activate()
        updateSurface()
    }

    func suspend() {
        guard active else { return }
        active = false
        canvas.cancelInput()
        session.suspend()
    }

    func shutdown() {
        closed = true
        suspend()
        session.stop()
    }

    private func updateSurface() {
        guard active, let layer = canvas.metalLayer, let size = canvas.pixelSize else { return }
        session.present(layer: layer, width: size.width, height: size.height, scale: Double(canvas.contentScaleFactor))
    }

    private func showProjects() {
        guard !opening, presentedViewController == nil else { return }
        canvas.cancelInput()
        let projects = ProjectBrowserController(viewer: true)
        let navigation = UINavigationController(rootViewController: projects)
        navigation.modalPresentationStyle = .pageSheet
        projects.onClose = { [weak projects] in projects?.dismiss(animated: true) }
        projects.onOpen = { [weak self, weak projects] project in
            projects?.dismiss(animated: true) { self?.openProject(project) }
        }
        projects.onImport = { [weak self, weak projects] in
            projects?.dismiss(animated: true) { self?.chooseFile(importing: true) }
        }
        projects.onOpenFile = { [weak self, weak projects] in
            projects?.dismiss(animated: true) { self?.chooseFile() }
        }
        projects.loadViewIfNeeded()
        projects.setBusy(true)
        present(navigation, animated: true) { [weak self, weak projects] in
            self?.session.listProjectContents { [weak self, weak projects] result in
                guard let self, let projects else { return }
                projects.setBusy(false)
                switch result {
                case .success(let contents): projects.display(contents, current: self.projectID)
                case .failure(let error): projects.showError(error)
                }
            }
        }
    }

    private func openProject(_ project: ProjectRecord) {
        beginOpening()
        openDesign(at: project.file) { [weak self] success in
            self?.finishOpening(success ? project.name : nil, projectID: project.id)
        }
    }

    private func chooseFile(importing: Bool = false) {
        guard !opening, presentedViewController == nil else { return }
        canvas.cancelInput()
        importSelection = importing
        let types = ProjectLibrary.importExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.delegate = self
        picker.shouldShowFileExtensions = true
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let source = urls.first, !opening, !closed else { return }
        let importing = importSelection
        beginOpening()
        files.async { [weak self] in
            let result = Result { try ViewerFile(source, importing: importing) }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.closed else { return }
                switch result {
                case .success(let copy):
                    self.openDesign(at: copy.url) { [weak self] success in
                        guard let self else { return }
                        if success, let project = copy.project {
                            // The destination is a newly reserved project, separate from the provider's source.
                            self.session.command("file.save_as", params: ["path": project.file.path]) { [weak self] result in
                                switch result {
                                case .success:
                                    copy.keepProject = true
                                    self?.finishOpening(project.name, projectID: project.id)
                                case .failure:
                                    self?.finishOpening(source.lastPathComponent)
                                }
                            }
                        } else {
                            self.finishOpening(success ? source.lastPathComponent : nil)
                        }
                    }
                case .failure(let error):
                    self.showError(NativeText.value(error.localizedDescription))
                    self.finishOpening(nil)
                }
            }
        }
    }

    private func openDesign(at url: URL, completion: @escaping (Bool) -> Void) {
        session.command("doc.open", params: ["path": url.path, "read_only": true]) { result in
            if case .success = result { completion(true) } else { completion(false) }
        }
    }

    private func beginOpening() {
        canvas.cancelInput()
        message.isHidden = true
        opening = true
        updateControls()
    }

    private func finishOpening(_ name: String?, projectID: UUID? = nil) {
        opening = false
        if let name {
            filename = name
            self.projectID = projectID
            fitModel()
        }
        updateControls()
    }

    private func standardViews() -> [UIMenuElement] {
        ["isometric", "front", "back", "left", "right", "top", "bottom"].map { direction in
            let label = NativeText.value("cmd.view_" + direction)
            return UIAction(title: label, image: WorkspaceIcon.image("view_" + direction, traits: traitCollection)) { [weak self] _ in
                self?.canvas.cancelInput()
                self?.session.command("view." + direction)
            }
        }
    }

    private func fitModel() { session.command("view.fit") }

    private func toggleModel() { showModel(panel.isHidden) }

    private func showModel(_ visible: Bool) {
        guard panel.isHidden == visible else { return }
        canvas.cancelInput()
        if visible {
            viewport.addArrangedSubview(panel)
        } else {
            panel.endEditing(true)
            viewport.removeArrangedSubview(panel)
            panel.removeFromSuperview()
        }
        panel.isHidden = !visible
        modelButton.active(visible)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        fitModel()
    }

    private func updateControls() {
        titleLabel.text = filename ?? "SolidCraft"
        let canView = filename != nil && !opening
        projectsButton.availability(enabled: !opening)
        modelButton.availability(enabled: canView)
        viewButton.availability(enabled: canView)
        fitButton.availability(enabled: canView)
        openButton.isHidden = filename != nil || opening
        viewport.isUserInteractionEnabled = canView
        canvas.accessibilityElementsHidden = !canView
        if opening { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    private func showError(_ text: String) {
        message.text = text
        message.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: text)
    }
}

/// Keeps the bounded provider copy alive through evaluation and rolls back an
/// unfinished import if the controller closes or the engine refuses the save.
private final class ViewerFile {
    let url: URL
    let project: ProjectRecord?
    private let library: ProjectLibrary?
    var keepProject = false

    init(_ source: URL, importing: Bool) throws {
        let copy = try ProjectLibrary.stageImport(source)
        do {
            library = importing ? try ProjectLibrary.applicationLibrary() : nil
            project = try library?.reserve(name: source.deletingPathExtension().lastPathComponent)
            url = copy
        } catch {
            try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        if !keepProject, let project { try? library?.remove(project) }
    }
}

private final class ViewerModelBrowser: UIView, UITableViewDataSource, UITableViewDelegate {
    var onSelect: ((WorkspaceEntity) -> Void)?
    private let table = UITableView(frame: .zero, style: .plain)
    private let query = BrowserSearchField()
    private let message = WorkspaceStyle.label(.footnote, secondary: true)
    private var document: String?
    private var nodes: [BrowserSearchNode] = []
    private var rows: [String: WorkspaceRow] = [:]
    private var collapsed: Set<String> = []
    private var parents: Set<String> = []
    private var visibleIDs: [String] = []
    private var searching = false

    init() {
        super.init(frame: .zero)
        query.placeholder = BrowserText.text("find")
        query.accessibilityLabel = BrowserText.text("find")
        query.clearButtonMode = .whileEditing
        query.borderStyle = .roundedRect
        query.addAction(UIAction { [weak self] _ in self?.updateRows() }, for: .editingChanged)
        message.textAlignment = .center
        message.numberOfLines = 0
        table.backgroundView = message
        table.backgroundColor = .clear
        table.keyboardDismissMode = .onDrag
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "model-row")
        table.accessibilityIdentifier = "viewer-model-browser"
        let stack = UIStackView(arrangedSubviews: [query, table])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (browser: ViewerModelBrowser, _: UITraitCollection) in
            browser.table.reloadData()
        }
    }

    required init?(coder: NSCoder) { nil }

    func display(_ state: WorkspaceState) {
        if document != state.document_id {
            document = state.document_id
            collapsed = []
            query.text = nil
        }
        rows = Dictionary(state.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        parents = Set(state.rows.compactMap(\.parent_id))
        nodes = state.rows.map { BrowserSearchNode(id: $0.id, parent: $0.parent_id, name: name($0)) }
        updateRows()
    }

    private func name(_ row: WorkspaceRow) -> String {
        row.browser?.localised == true ? NativeText.value(row.label) : row.label
    }

    private func updateRows() {
        let projection = BrowserSearchProjection.make(nodes: nodes, query: query.text ?? "", collapsed: collapsed)
        visibleIDs = projection.ids
        searching = projection.searching
        message.text = searching ? BrowserText.text("no_matches") : WorkspaceStyle.text("empty")
        message.isHidden = !visibleIDs.isEmpty
        table.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visibleIDs.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "model-row", for: indexPath)
        guard visibleIDs.indices.contains(indexPath.row), let row = rows[visibleIDs[indexPath.row]] else { return cell }
        let container = parents.contains(row.id)
        var content = cell.defaultContentConfiguration()
        content.text = name(row)
        content.image = WorkspaceIcon.image(row.browser?.icon ?? "component", traits: traitCollection, size: 24)
        content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        content.textProperties.font = .preferredFont(forTextStyle: container ? .headline : .body)
        content.textProperties.color = row.browser?.drawn == false ? .secondaryLabel : .label
        var depth = 0
        var parent = row.parent_id
        while let id = parent, depth < 4 { depth += 1; parent = rows[id]?.parent_id }
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 8 + CGFloat(depth) * 12, bottom: 8, trailing: 4)
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.listPlainCell()
        background.backgroundColor = row.selected ? WorkspaceStyle.selectionFill : .clear
        cell.backgroundConfiguration = background
        cell.accessibilityIdentifier = "workspace-row-" + row.id
        cell.accessibilityTraits = row.selected ? [.button, .selected] : .button
        cell.accessoryView = nil
        if container && !searching {
            let disclosure = WorkspaceButton(WorkspaceStyle.text(collapsed.contains(row.id) ? "open_group" : "close_group")) { [weak self] in
                self?.toggle(row.id)
            }
            disclosure.artwork(collapsed.contains(row.id) ? "chevron_right" : "chevron", compact: true)
            disclosure.frame = CGRect(x: 0, y: 0, width: BrowserRowColumns.touch, height: BrowserRowColumns.touch)
            cell.accessoryView = disclosure
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard visibleIDs.indices.contains(indexPath.row), let row = rows[visibleIDs[indexPath.row]] else { return }
        if let entity = row.entity { onSelect?(entity) }
        else if parents.contains(row.id) && !searching { toggle(row.id) }
    }

    private func toggle(_ id: String) {
        if !collapsed.insert(id).inserted { collapsed.remove(id) }
        updateRows()
    }
}

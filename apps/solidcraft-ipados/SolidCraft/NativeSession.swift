import Foundation
import QuartzCore

struct BridgeError: Error, CustomStringConvertible {
    let code: String
    private let sourceMessage: String
    init(code: String, message: String) { self.code = code; sourceMessage = message }
    var message: String { sourceMessage.hasPrefix("ui.ipados.") ? NativeText.value(sourceMessage) : sourceMessage }
    var description: String { "\(code): \(message)" }
}

/// Read-only presentation data from the authoritative Rust session. These values
/// never become a second document model or a source of modelling semantics.
struct WorkspaceState: Decodable {
    let title: String
    let document_id: String
    let revision: UInt64
    let geometry_revision: UInt64
    let can_undo: Bool
    let can_redo: Bool
    let dirty: Bool?
    let rows: [WorkspaceRow]
    let tools: [WorkspaceTool]
    let active_tool: String
    let selection: [WorkspaceEntity]
    let selection_features: [UInt64]?
    let selection_edge_length_mm: Double?
    let selection_edge_radius_mm: Double?
    let radius: WorkspaceRadius?
    let sketch: WorkspaceSketch?
    let planes: [WorkspacePlane]?
    let modelling: ModellingPresentation?
    let assembly: AssemblyPresentation?
}

struct WorkspacePlane: Decodable { let name: String }

/// Presentation-only projection of the native sketch inspection/selection APIs.
struct WorkspaceSketch: Decodable {
    let id: UInt64
    let name: String
    let status: String
    let solved: Bool
    let dof: Int
    let fully_constrained: Bool
    let failing: [String]
    let constraints: [WorkspaceConstraint]
    let eligible_constraints: [WorkspaceConstraintAction]?
    let eligible_dimensions: [String]?
    let fillet: WorkspaceConstraintAction?
    let profiles: [WorkspaceProfile]
    let curves: [WorkspaceSketchCurve]
    let report: Report?
    let projection_sources: [SketchProjectionSource]?
    let projection_links: [SketchProjectionLink]?
    struct Report: Decodable { let folded: [String]; let oversized: Int? }
}
struct WorkspaceSketchCurve: Decodable { let id: String; let type: String; let link: String? }
struct WorkspaceProfile: Decodable { let index: Int; let area_mm2: Double }
struct WorkspaceConstraint: Decodable {
    let id: String
    let name: String
    let dimension: Bool
    let driven: Bool
    let param: String?
    let expression: String?
    let entities: [String]
}
struct WorkspaceConstraintAction: Decodable {
    let command: String
    let params: [String: PresentationJSON]
    var dictionary: [String: Any] { params.mapValues(\.value) }
}
typealias ModellingState = ModellingResponse<WorkspaceState>

struct SketchInputPresentation: Decodable, Equatable {
    struct Snap: Decodable, Equatable { let kind: String; let at: [Double]; let persistent: Bool }
    struct Feedback: Decodable, Equatable { let width: Double; let height: Double; let radius: Double }
    let prompt: String
    let snap: Snap?
    let snapping: Bool
    let auto_constraints: Bool
    let construction: Bool?
    let tool: String?
    let feedback: Feedback?
    let projection: ProjectionPickPresentation?
    let finish_chain_at: [Double]?
}
struct SketchAnnotationPresentation: Decodable {
    let id: String
    let points: [Double]
    let value: Double
    let units: String
    let driven: Bool
    let selected: Bool
    let entity: WorkspaceEntity
    let dimension_type: String?
}
struct SketchConstraintIndicator: Decodable { let id: String; let name: String; let points: [Double]; let selected: Bool }
struct ReferenceLabelPresentation: Decodable {
    let name: String
    let entity: WorkspaceEntity
    let position: [Double]
    let selected: Bool
}
struct SketchDependents: Decodable { let deleted_with_it: [String]; let would_fail: [String] }

struct BrowserDeleteImpact: Decodable {
    let deleted: [String]
    let deleted_joints: [UInt64]
    let would_fail: [String]
    let skipped: [String]
}

struct WorkspaceRow: Decodable {
    let id: String
    let parent_id: String?
    let label: String
    let kind: String
    let entity: WorkspaceEntity?
    let selected: Bool
    let assembly: AssemblyRowPresentation?
    let browser: BrowserRowPresentation?
}

struct BrowserStepShare {
    let rowID: String
    let documentID: String
    let geometryRevision: UInt64

    func resolve(in workspace: WorkspaceState) throws -> (name: String, bodies: [String]) {
        guard workspace.document_id == documentID, workspace.geometry_revision == geometryRevision,
              let row = workspace.rows.first(where: { $0.id == rowID }) else {
            throw BridgeError(code: "stale_selection", message: "ui.ipados.workspace.invalidated")
        }
        let bodies: [String]
        switch row.entity?.type {
        case "body":
            bodies = [row.entity?.name].compactMap { $0 }
        case "occurrence":
            // The browser projection identifies each placed body and its
            // ancestors, including collapsed folders and nested occurrences.
            let children = Dictionary(grouping: workspace.rows, by: \.parent_id)
            var pending = [row]
            var seen: Set<String> = []
            var names: [String] = []
            while let item = pending.popLast() {
                guard seen.insert(item.id).inserted else { continue }
                if item.entity?.type == "body", let name = item.entity?.name { names.append(name) }
                pending.append(contentsOf: children[item.id] ?? [])
            }
            bodies = names
        default:
            bodies = []
        }
        // An empty list means the entire design to the STEP exporter.
        guard !bodies.isEmpty else { throw BridgeError(code: "empty_selection", message: "ui.ipados.modelling.no_inputs") }
        return (row.label, bodies)
    }
}

struct BrowserRowPresentation: Decodable {
    struct Command: Decodable {
        let command: String
        let params: [String: PresentationJSON]
    }
    let icon: String
    let localised: Bool?
    let container: Bool?
    let visible: Bool?
    let drawn: Bool?
    let visibility: [String: PresentationJSON]?
    let rename: Command?
    let duplicate: Command?
    let component: UInt64?
    let folder: String?
    let group: UInt64?
    let key: String?
}

struct WorkspaceTool: Decodable {
    let id: String
    let enabled: Bool
    let reason: String?
}

struct WorkspaceRadius: Decodable {
    let feature: UInt64
    let expression: String
    let value: Double
    let units: String
}

struct NumericState: Decodable {
    let token: UInt64?
    let expression: String?
    let value: Double?
    let units: String
    let preview: Bool
    let committed: Bool
    let workspace: WorkspaceState
    let viewport: NumericViewport?
}

struct NumericViewport: Decodable {
    struct Handle: Decodable { let radius: Double }
    let volume_mm3: Double?
    let preview_volume_mm3: Double?
    let handle: Handle?
}

/// The existing engine selection schema, retained only for rendering and sending
/// a browser row back through the viewport's single selection path.
struct WorkspaceEntity: Decodable, Equatable {
    enum Identifier: Decodable, Equatable {
        case number(UInt64)
        case text(String)
        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(UInt64.self) { self = .number(number) }
            else { self = .text(try value.decode(String.self)) }
        }
        var value: Any {
            switch self { case .number(let value): return value; case .text(let value): return value }
        }
        var readout: String {
            switch self { case .number(let value): return String(value); case .text(let value): return value }
        }
    }
    let type: String
    let name: String?
    let body: String?
    let index: Int?
    let point: [Double]?
    let id: Identifier?
    let path: [UInt64]?
    let sketch: UInt64?
    var dictionary: [String: Any] {
        var value: [String: Any] = ["type": type]
        if let name { value["name"] = name }
        if let body { value["body"] = body }
        if let index { value["index"] = index }
        if let point { value["point"] = point }
        if let id { value["id"] = id.value }
        if let path { value["path"] = path }
        if let sketch { value["sketch"] = sketch }
        return value
    }
    var readout: String {
        let identity = index.map(String.init) ?? id?.readout ?? name ?? path?.map(String.init).joined(separator: "/") ?? ""
        return [type, body ?? name ?? "", identity].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Immutable handle, one CAD worker, one input/render worker. Only surface calls enter
/// LifecycleGate; the main-thread background suspension cannot wait for CAD evaluation.
final class NativeSession {
    var onFailure: ((BridgeError) -> Void)?
    var onFrame: ((Bool, UInt64?, UInt64?, UInt64?, String?, [Double]?, Bool, Bool, String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onWorkspace: ((WorkspaceState) -> Void)?
    var onCommandWillBegin: ((String) -> Void)?
    var onProjectChange: ((ProjectRecord) -> Void)?
    var onDriveSyncIssueChange: ((UUID, String?) -> Void)?
    private var driveSyncIssues: [UUID: String] = [:]
    // Main-queue state: one upload and at most one follow-up per project.
    private var drivePublications: [UUID: Bool] = [:]
    var currentDriveSyncIssue: String? { currentProject.flatMap { driveSyncIssues[$0.id] } }
    private(set) var currentProject: ProjectRecord?
    // Main-thread snapshot for presenting Projects without waiting for CAD work.
    private(set) var cachedProjectContents: ProjectLibraryContents?
    private var projectLibraryGeneration = UUID()
    private var projectBusy = false
    private var referenceTimer: DispatchSourceTimer?
    private var referenceCheckPending = false
    private var referenceWarning: String?
    private var autosave: DispatchWorkItem?
    private var autosaveFailure: (document: String, revision: UInt64)?
    private let fileExport = DispatchQueue(label: "SolidCraft.export", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private static let selectedProjectKey = "SolidCraft.projects.selected"
    #if DEBUG
    private var projectLibraryOverride: ProjectLibrary?
    #endif
    var onSketchInput: ((SketchInputPresentation?) -> Void)?
    var onSketchAnnotations: (([SketchAnnotationPresentation]) -> Void)?
    var onConstraintIndicators: (([SketchConstraintIndicator]) -> Void)?
    var onReferenceLabels: (([ReferenceLabelPresentation]) -> Void)?
    var onViewPresentation: ((ViewControlsPresentation) -> Void)?
    var onModelValue: ((ModelValuePresentation?) -> Void)?
    var onMoveHandles: ((UInt64?, [String: [Double]]?, Bool) -> Void)?
    var onModelHandleSettled: ((UInt64, BridgeError?) -> Void)?
    var onModelDismissed: ((UInt64) -> Void)?
    var onModelApplyRequested: ((UInt64) -> Void)?
    private var lastModelApplyRequest: [UInt64]?
    var onBodyMoveRequested: ((BodyMoveRequest) -> Void)?
    private var lastBodyMoveRequest: BodyMoveRequest?
    private let engine = DispatchQueue(label: "SolidCraft.engine", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let display = DispatchQueue(label: "SolidCraft.viewport", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let state = BridgeState()
    private let lifecycle = LifecycleGate()
    private var alive = true // main only

    init() {
        state.onManagedSave = { [weak self] file in
            DispatchQueue.main.async { self?.scheduleDrivePublication(of: file) }
        }
    }

    func start(completion: @escaping (Result<String, BridgeError>) -> Void) {
        engine.async { [weak self, state] in
            var initialContents: ProjectLibraryContents?
            let result = Result { () throws -> (String, ProjectRecord?, ProjectLibraryContents?) in
                // Diagnostic drivers retain their disposable fixture and never
                // read, replace or autosave a person's library project.
                if NativeEnvironment.current.diagnosticDirectory != nil {
                    let data = try state.request(Data("{\"kind\":\"fixture\"}".utf8), lane: .engine)
                    return (String(decoding: data, as: UTF8.self), nil, nil)
                }
                let library = try ProjectLibrary.applicationLibrary()
                let projects = try library.projects()
                // Reuse the startup scan, even when restoring a large design.
                let contents = try? ProjectLibraryContents(projects: projects, organisation: library.organisation())
                initialContents = contents
                let selected = NativeEnvironment.current.preferences?.string(forKey: Self.selectedProjectKey)
                let restore = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.projects.restoreLast") as? Bool ?? true
                if restore, let project = projects.first(where: { $0.id.uuidString == selected }) ?? projects.first {
                    let data = try Self.replaceProject(state, source: project.file, project: project)
                    return (String(decoding: data, as: UTF8.self), project, contents)
                }
                let support = library.root.deletingLastPathComponent()
                let legacy = support.appendingPathComponent("Modelling.solidcraft")
                let migrateLegacy = restore && FileManager.default.fileExists(atPath: legacy.path)
                let project = try library.reserve(name: migrateLegacy ? NativeText.value("ui.ipados.projects.recovered") : NativeText.value("ui.ipados.projects.starter"))
                do {
                    let data: Data
                    if migrateLegacy {
                        data = try Self.replaceProject(state, source: legacy, project: project)
                    } else {
                        _ = try state.request(Data("{\"kind\":\"fixture\"}".utf8), lane: .engine)
                        data = try Self.fileCommand(state, "file.save_as", params: ["path": project.file.path])
                    }
                    let createdContents = contents.map { ProjectLibraryContents(projects: [project] + $0.projects, organisation: $0.organisation) }
                    return (String(decoding: data, as: UTF8.self), project, createdContents)
                } catch { try? library.remove(project); throw error }
            }.mapError(BridgeState.error)
            // A failed document restore must still leave Projects ready to open.
            let contents = (try? result.get())?.2 ?? initialContents
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                self.cachedProjectContents = contents
                if case .success(let value) = result {
                    if let project = value.1 { self.selectProject(project) }
                }
                if let contents {
                    self.scheduleDrivePublications(in: contents, except: self.currentProject?.id)
                }
                completion(result.map { $0.0 })
                self.refreshWorkspace()
                self.redraw()
            }
        }
    }

    func command(_ command: String, params: [String: Any] = [:],
                 completion: ((Result<Void, BridgeError>) -> Void)? = nil) {
        performCommand(command, params: params, completion: completion)
    }

    func projectSketch(_ params: [String: Any], completion: @escaping (Result<Void, BridgeError>) -> Void) {
        performCommand("sketch.project", params: params, requestKind: "sketch_project", completion: completion)
    }

    private func performCommand(_ command: String, params: [String: Any], requestKind: String = "command",
                                completion: ((Result<Void, BridgeError>) -> Void)?) {
        guard alive else { return }
        onCommandWillBegin?(command)
        let isView = command.hasPrefix("view.") || command.hasPrefix("select.") || command.hasPrefix("tool.") || command == "input.cancel"
        let lane: BridgeState.Lane = isView ? .viewport : .engine
        let queue = isView ? display : engine
        let activity = isView ? nil : UUID()
        do {
            var request: [String: Any] = ["kind": requestKind, "params": params]
            if requestKind == "command" { request["command"] = command }
            let data = try JSONSerialization.data(withJSONObject: request)
            if let activity { commandActivities.insert(activity); publishActivityStatus() }
            queue.async { [weak self, state] in
                do {
                    let reply = try state.request(data, lane: lane)
                    let viewPresentation = isView ? (try? JSONDecoder().decode(ViewControlsPresentation.Envelope.self, from: reply).result) : nil
                    // Some viewport controls (Finish spline and saved snapping)
                    // enqueue real CAD work without another Pencil sample.
                    if isView && (command.hasPrefix("tool.") || command.hasPrefix("select.")) { self?.drainToolWork() }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive else { return }
                        if let activity { self.commandActivities.remove(activity); self.publishActivityStatus() }
                        if !command.hasPrefix("view.") { self.refreshWorkspace() }
                        if let viewPresentation { self.onViewPresentation?(viewPresentation) }
                        completion?(.success(()))
                        self.redraw()
                    }
                } catch {
                    let failure = BridgeState.error(error)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive else { return }
                        if let activity { self.commandActivities.remove(activity); self.publishActivityStatus() }
                        self.onFailure?(failure)
                        completion?(.failure(failure))
                    }
                }
            }
        } catch {
            let failure = BridgeState.error(error)
            onFailure?(failure)
            completion?(.failure(failure))
        }
    }

    // Main-thread presentation only. One delayed reveal avoids flashing status
    // during a fast Pencil preview; no progress callback requests a render frame.
    private var commandActivities: Set<UUID> = []
    var toolActivityInFlight: Bool { toolActivityTicket != nil }
    private var toolActivityTicket: UInt64?
    private var toolActivityToken: UUID?
    private var toolActivityVisible = false
    private var publishedActivityStatus = ""

    private func publishActivityStatus() {
        let busy = lifecycle.ticket != nil && (!commandActivities.isEmpty || toolActivityVisible)
        let message = busy ? NativeText.value("ui.ipados.updating") : ""
        guard message != publishedActivityStatus else { return }
        publishedActivityStatus = message
        onStatus?(message)
    }

    private func beginToolActivity(ticket: UInt64, evaluating: Bool = true) {
        guard alive, lifecycle.accepts(ticket) else { return }
        toolActivityTicket = ticket
        // Hold tap-away Apply during the quiet period. Show Updating only for CAD.
        guard evaluating, toolActivityToken == nil else { return }
        let token = UUID()
        toolActivityToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.alive, self.lifecycle.accepts(ticket), self.toolActivityToken == token else { return }
            self.toolActivityVisible = true
            self.publishActivityStatus()
        }
    }

    private func endToolActivity(ticket: UInt64, awaitingPreview: Bool = false) {
        guard toolActivityTicket == ticket else { return }
        toolActivityTicket = awaitingPreview ? ticket : nil
        toolActivityToken = nil
        toolActivityVisible = false
        publishActivityStatus()
    }

    /// Main-thread request coalescing bounds presentation reads. Rust derives the
    /// tree only when document geometry changes; ordinary navigation never requests it.
    private var workspaceRead = PresentationRead.idle
    private var numericGeneration: UInt64 = 0 // main; invalidate old editor callbacks on begin/cancel/suspend
    private var modellingGeneration: UInt64 = 0
    private var lastWorkspaceDocument: String?
    private var lastWorkspaceRevision: UInt64?
    private var lastWorkspaceSelection: [WorkspaceEntity]?
    private var lastWorkspaceTool: String?

    func refreshWorkspace() {
        guard alive, let ticket = lifecycle.ticket, workspaceRead.begin() else { return }
        let expected = numericGeneration
        engine.async { [weak self, state, lifecycle] in
            let result = Result { () throws -> WorkspaceState? in
                guard lifecycle.accepts(ticket) else { return nil }
                let data = try state.request(Data("{\"kind\":\"workspace\"}".utf8), lane: .engine)
                return try JSONDecoder().decode(WorkspaceEnvelope.self, from: data).result
            }.mapError(BridgeState.error)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                defer { if self.workspaceRead.finish() { self.refreshWorkspace() } }
                if lifecycle.accepts(ticket), self.numericGeneration == expected {
                    switch result {
                    case .success(let workspace?): self.onWorkspace?(workspace); self.scheduleAutosave(workspace)
                    case .success(nil): break
                    case .failure(let failure): self.onFailure?(failure)
                    }
                }
            }
        }
    }

    private struct WorkspaceEnvelope: Decodable { let result: WorkspaceState }
    private struct NumericEnvelope: Decodable { let result: NumericState }
    private struct ModellingEnvelope: Decodable { let result: ModellingState }

    private static func fileCommand(_ state: BridgeState, _ command: String, params: [String: Any]) throws -> Data {
        let kind = ["component.links", "component.update_links", "component.relink"].contains(command) ? "project_reference" : "command"
        return try state.request(JSONSerialization.data(withJSONObject: ["kind": kind, "command": command, "params": params]), lane: .engine)
    }

    private static func replaceProject(_ state: BridgeState, source: URL?, project: ProjectRecord, repair: Bool = false) throws -> Data {
        var request: [String: Any] = ["kind": "document", "name": project.name, "destination": project.file.path]
        if let source { request["source"] = source.path }
        if repair { request["repair"] = true }
        return try state.request(JSONSerialization.data(withJSONObject: request), lane: .engine)
    }

    private func selectProject(_ project: ProjectRecord) {
        currentProject = project
        autosaveFailure = nil
        referenceWarning = nil
        #if DEBUG
        if projectLibraryOverride == nil { NativeEnvironment.current.preferences?.set(project.id.uuidString, forKey: Self.selectedProjectKey) }
        #else
        NativeEnvironment.current.preferences?.set(project.id.uuidString, forKey: Self.selectedProjectKey)
        #endif
        onProjectChange?(project)
        monitorProjectReferences()
        if lifecycle.ticket != nil { scheduleDrivePublication(of: project.file) }
    }

    private func monitorProjectReferences() {
        referenceTimer?.cancel(); referenceTimer = nil
        guard alive, currentProject != nil, lifecycle.ticket != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 3, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.refreshProjectReferences() }
        referenceTimer = timer
        timer.resume()
    }

    /// File polling runs on the existing serial engine queue. The bridge also
    /// refuses commands during numeric/model edits; active sketches defer it.
    private func refreshProjectReferences() {
        guard alive, let project = currentProject, let ticket = lifecycle.ticket,
              !projectBusy, !referenceCheckPending, commandActivities.isEmpty, toolActivityTicket == nil else { return }
        referenceCheckPending = true
        #if DEBUG
        let libraryOverride = projectLibraryOverride
        #else
        let libraryOverride: ProjectLibrary? = nil
        #endif
        engine.async { [weak self, state, lifecycle] in
            let result = Result { () throws -> ProjectReferenceUpdate in
                guard lifecycle.accepts(ticket) else { return ProjectReferenceUpdate() }
                struct Status: Decodable {
                    struct Eligibility: Decodable { let ready: Bool }
                    let result: Eligibility
                }
                let reply = try state.request(Data("{\"kind\":\"project_reference_status\"}".utf8), lane: .engine)
                guard try JSONDecoder().decode(Status.self, from: reply).result.ready else { return ProjectReferenceUpdate() }
                let library = try libraryOverride ?? ProjectLibrary.applicationLibrary()
                return try library.refreshProjectReferences { try Self.fileCommand(state, $0, params: $1) }
            }.mapError(BridgeState.error)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                self.referenceCheckPending = false
                guard lifecycle.accepts(ticket), self.currentProject?.id == project.id else { return }
                switch result {
                case .success(let report):
                    let warning = report.warnings.isEmpty ? nil : ProjectText.text(report.failed ? "reference_warning" : "reference_warnings") + "\n" + report.warnings.map { NativeText.value($0) }.joined(separator: "\n")
                    if let warning, warning != self.referenceWarning { self.onFailure?(BridgeError(code: "project_reference", message: warning)) }
                    self.referenceWarning = warning
                    if report.changed { self.refreshWorkspace(); self.redraw() }
                case .failure(let error):
                    // A newly opened editor wins over background link refresh.
                    if error.code != "disabled", self.referenceWarning != error.description {
                        self.referenceWarning = error.description; self.onFailure?(error)
                    }
                }
            }
        }
    }

    private func projectTask<T>(_ operation: @escaping (BridgeState, ProjectLibrary, ProjectRecord?) throws -> T,
                                refreshContents: Bool = true,
                                completion: @escaping (Result<T, BridgeError>) -> Void) {
        guard alive, !projectBusy else {
            completion(.failure(BridgeError(code: "busy", message: "ui.ipados.projects.busy"))); return
        }
        autosave?.cancel(); autosave = nil
        projectBusy = true
        // A mutation supersedes any background list refresh already in flight.
        let generation = UUID(); projectLibraryGeneration = generation
        let current = currentProject
        let activity = UUID(); commandActivities.insert(activity); publishActivityStatus()
        #if DEBUG
        let libraryOverride = projectLibraryOverride
        #else
        let libraryOverride: ProjectLibrary? = nil
        #endif
        engine.async { [weak self, state] in
            let library = Result { try libraryOverride ?? ProjectLibrary.applicationLibrary() }
            let result = Result { try operation(state, library.get(), current) }.mapError(BridgeState.error)
            // Publish a fresh list before mutation callbacks can reopen Projects.
            // A failed transaction can also have rolled files back on disk.
            let contents = refreshContents ? try? library.get().contents() : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                if refreshContents, self.projectLibraryGeneration == generation { self.cachedProjectContents = contents }
                self.projectBusy = false
                self.commandActivities.remove(activity); self.publishActivityStatus()
                completion(result)
                self.refreshWorkspace(); self.redraw()
            }
        }
    }

    private static func saveProject(_ state: BridgeState, _ project: ProjectRecord?) throws {
        if let project {
            _ = try state.request(JSONSerialization.data(withJSONObject: ["kind": "save_document", "path": project.file.path]), lane: .engine)
            state.onManagedSave?(project.file)
        }
    }

    private func scheduleDrivePublications(in contents: ProjectLibraryContents, except excluded: UUID?) {
        ProjectDriveSync.queue.async { [weak self] in
            let files = contents.projects.compactMap { project -> URL? in
                guard project.id != excluded, ProjectDriveSync(projectFile: project.file).isEnabled else { return nil }
                return project.file
            }
            DispatchQueue.main.async { [weak self] in
                for file in files { self?.scheduleDrivePublication(of: file) }
            }
        }
    }

    private func scheduleDrivePublication(of file: URL) {
        let directory = file.deletingLastPathComponent()
        guard alive, let id = UUID(uuidString: directory.lastPathComponent),
              ProjectDriveSync(projectFile: file).isEnabled else { return }
        if drivePublications[id] != nil {
            drivePublications[id] = true
            return
        }
        drivePublications[id] = false
        ProjectDriveSync.queue.async { [weak self] in
            let result = Result {
                let library = ProjectLibrary(root: directory.deletingLastPathComponent())
                if let project = try library.project(id: id) {
                    try ProjectDriveSync(projectFile: project.file).publish(project.file)
                }
            }.mapError(Self.driveError)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                self.updateDriveIssue(for: id, result: result)
                if self.drivePublications.removeValue(forKey: id) == true {
                    self.scheduleDrivePublication(of: file)
                }
            }
        }
    }

    func changeDriveSync(_ change: ProjectDriveChange, for requested: ProjectRecord,
                         completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, library, current in
            guard let project = try library.project(id: requested.id), project.file == requested.file else {
                throw ProjectLibrary.failure("invalid_project")
            }
            if current?.id == project.id, change.savesBeforePublishing {
                // The explicit action publishes after the local save succeeds.
                _ = try state.request(JSONSerialization.data(withJSONObject: ["kind": "save_document", "path": project.file.path]), lane: .engine)
            }
            return project
        }, refreshContents: false) { [weak self] result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let project):
                ProjectDriveSync.queue.async { [weak self] in
                    let sync = ProjectDriveSync(projectFile: project.file)
                    let result = Result {
                        switch change {
                        case .enable(let folder): try sync.enable(project, in: folder)
                        case .publish: try sync.publish(project.file)
                        case .disable: try sync.disable()
                        }
                    }.mapError(Self.driveError)
                    let issue = sync.isEnabled ? result : .success(())
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive else { return }
                        self.updateDriveIssue(for: project.id, result: issue)
                        completion(result)
                    }
                }
            }
        }
    }

    private static func driveError(_ error: Error) -> BridgeError {
        let message = error.localizedDescription
        return BridgeError(code: "project_drive",
                           message: message.hasPrefix("ui.ipados.projects.drive_") ? message : "ui.ipados.projects.drive_unavailable")
    }

    private func updateDriveIssue(for id: UUID, result: Result<Void, BridgeError>) {
        let issue: String?
        switch result {
        case .failure(let error): issue = error.message
        case .success: issue = nil
        }
        guard driveSyncIssues[id] != issue else { return }
        driveSyncIssues[id] = issue
        onDriveSyncIssueChange?(id, issue)
    }

    func listProjects(completion: @escaping (Result<[ProjectRecord], BridgeError>) -> Void) {
        listProjectContents { completion($0.map(\.projects)) }
    }

    func listProjectContents(completion: @escaping (Result<ProjectLibraryContents, BridgeError>) -> Void) {
        guard alive else { return }
        let generation = projectLibraryGeneration
        #if DEBUG
        let libraryOverride = projectLibraryOverride
        #else
        let libraryOverride: ProjectLibrary? = nil
        #endif
        // Keep disk reads serialized with library writes. Browsing does not
        // cancel autosave, occupy projectBusy or recompute/redraw the CAD model.
        engine.async { [weak self] in
            let result = Result { try (libraryOverride ?? ProjectLibrary.applicationLibrary()).contents() }.mapError(BridgeState.error)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                #if DEBUG
                guard self.projectLibraryOverride?.root == libraryOverride?.root else { return }
                #endif
                guard self.projectLibraryGeneration == generation else {
                    self.listProjectContents(completion: completion); return
                }
                self.cachedProjectContents = try? result.get()
                completion(result)
            }
        }
    }

    func organiseProjects(_ change: ProjectLibraryChange, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ _, library, _ in _ = try library.organise(change) }, completion: completion)
    }

    func saveProject(completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, _, current in
            guard current != nil else { throw ProjectLibrary.failure("invalid_project") }
            try Self.saveProject(state, current)
        }, completion: completion)
    }

    /// Save first; never discard a dirty project merely to browse another one.
    func openProject(_ project: ProjectRecord, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, library, current in
            guard try library.projects().contains(where: { $0.id == project.id && $0.file == project.file }) else { throw ProjectLibrary.failure("invalid_project") }
            try Self.saveProject(state, current)
            if current?.id != project.id { _ = try Self.replaceProject(state, source: project.file, project: project) }
            return project
        }) { [weak self] result in
            if case .success(let project) = result { self?.selectProject(project) }
            completion(result.map { _ in () })
        }
    }

    /// Preserve a warned source and its working recovery sidecar. Repair uses a
    /// separate project; modelling still requires explicitly resolved references.
    func openProjectForRepair(_ source: ProjectRecord, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, library, current in
            guard try library.projects().contains(where: { $0.id == source.id && $0.file == source.file }) else { throw ProjectLibrary.failure("invalid_project") }
            try Self.saveProject(state, current)
            let name = ProjectText.text("repair_name").replacingOccurrences(of: "{name}", with: source.name)
            let project = try library.reserve(name: name)
            do { _ = try Self.replaceProject(state, source: source.file, project: project, repair: true); return project }
            catch { try? library.remove(project); throw error }
        }) { [weak self] result in
            if case .success(let project) = result { self?.selectProject(project) }
            completion(result.map { _ in () })
        }
    }

    func createProject(name: String, copying source: ProjectRecord? = nil, folder: UUID? = nil,
                       completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, library, current in
            try Self.saveProject(state, current)
            let project = try library.reserve(name: name, folder: folder)
            do { _ = try Self.replaceProject(state, source: source?.file, project: project); return project }
            catch { try? library.remove(project); throw error }
        }) { [weak self] result in
            if case .success(let project) = result { self?.selectProject(project) }
            completion(result.map { _ in () })
        }
    }

    func renameProject(_ project: ProjectRecord, to name: String, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ state, library, current in
            if current?.id == project.id { try Self.saveProject(state, current) }
            return try library.rename(project, to: name) { renamed in
                if current?.id == project.id {
                    // Saving under a new name can advance the document revision.
                    // Publish through the command path so picking keeps a current scene.
                    _ = try Self.fileCommand(state, "file.save_as", params: ["path": renamed.file.path])
                }
            }
        }) { [weak self] result in
            if case .success(let project) = result, self?.currentProject?.id == project.id { self?.selectProject(project) }
            completion(result.map { _ in () })
        }
    }

    func deleteProject(_ project: ProjectRecord, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        projectTask({ _, library, current in
            guard current?.id != project.id else { throw ProjectLibrary.failure("delete_current") }
            try library.remove(project)
        }, completion: completion)
    }

    func importProject(from source: URL, insert: Bool, completion: @escaping (Result<[String], BridgeError>) -> Void) {
        projectTask({ state, library, current in
            try Self.saveProject(state, current)
            let data: Data
            var created: ProjectRecord?
            let ext = source.pathExtension.lowercased()
            if insert && ProjectLibrary.nativeExtensions.contains(ext) {
                data = try library.withProjectReference(source, remember: true) { readable in
                    try Self.fileCommand(state, "component.insert_design", params: ["path": readable.path, "reuse": true])
                }
            } else {
                let staged = try ProjectLibrary.stageImport(source)
                defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
                if insert {
                    let command = ["step", "stp"].contains(ext) ? "file.insert_step" : "file.insert_mesh"
                    data = try Self.fileCommand(state, command, params: ["path": staged.path])
                    // An autosave failure leaves the undoable import visible.
                } else {
                    let project = try library.reserve(name: source.deletingPathExtension().lastPathComponent)
                    do { data = try Self.replaceProject(state, source: staged, project: project); created = project }
                    catch { try? library.remove(project); throw error }
                }
            }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let result = json?["result"] as? [String: Any]
            let command = result?["command"] as? [String: Any]
            let value = (command?["value"] as? [String: Any]) ?? command
            return (created, value?["warnings"] as? [String] ?? [])
        }) { [weak self] result in
            if case .success(let value) = result, let project = value.0 { self?.selectProject(project) }
            completion(result.map { $0.1 })
        }
    }

    func exportProject(format: String, browserPart: BrowserStepShare? = nil,
                       completion: @escaping (Result<URL, BridgeError>) -> Void) {
        projectTask({ state, _, current in
            guard ["solidcraft", "step", "stl", "obj", "3mf"].contains(format) else { throw ProjectLibrary.failure("unsupported_export") }
            let part = try browserPart.map { target in
                guard format == "step" else { throw ProjectLibrary.failure("unsupported_export") }
                let data = try state.request(Data("{\"kind\":\"workspace\"}".utf8), lane: .engine)
                return try target.resolve(in: JSONDecoder().decode(WorkspaceEnvelope.self, from: data).result)
            }
            try Self.saveProject(state, current)
            guard let current else { throw ProjectLibrary.failure("invalid_project") }
            let name = part.flatMap {
                let filename = $0.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
                return try? ProjectLibrary.validName(filename)
            }
            return (try ProjectExportFiles(project: current, format: format, name: name), part?.bodies)
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let (files, bodies)):
                guard let frozen = files.snapshot else { completion(.success(files.deliver())); return }
                let activity = UUID(); self.commandActivities.insert(activity); self.publishActivityStatus()
                self.fileExport.async { [weak self] in
                    let exported = Result {
                        let copy = BridgeState()
                        defer { copy.close() }
                        _ = try Self.fileCommand(copy, "doc.open", params: ["path": frozen.path, "read_only": true])
                        var params: [String: Any] = ["path": files.output.path, "format": format]
                        if let bodies { params["bodies"] = bodies }
                        _ = try Self.fileCommand(copy, "file.export", params: params)
                    }.mapError(BridgeState.error)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive else { return }
                        self.commandActivities.remove(activity); self.publishActivityStatus()
                        completion(exported.map { files.deliver() })
                    }
                }
            }
        }
    }

    #if DEBUG
    /// Give the disposable launch fixture a temporary native file for exercising
    /// the production export path, without selecting or changing a library project.
    func developmentPrepareExportFixture(completion: @escaping (Result<URL, BridgeError>) -> Void) {
        projectTask({ state, _, _ in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-Share-Check-" + UUID().uuidString, isDirectory: true)
            do {
                let project = try ProjectLibrary(root: root).reserve(name: "STEP Share Check")
                try Self.saveProject(state, project)
                return (root, project, try ProjectLibrary(root: root).contents())
            } catch { try? FileManager.default.removeItem(at: root); throw error }
        }, refreshContents: false) { [weak self] result in
            if case .success(let value) = result {
                self?.projectLibraryOverride = ProjectLibrary(root: value.0)
                self?.projectLibraryGeneration = UUID()
                self?.cachedProjectContents = value.2
                self?.currentProject = value.1; self?.onProjectChange?(value.1)
            }
            completion(result.map { $0.0 })
        }
    }

    func developmentClearExportFixture(_ root: URL) {
        autosave?.cancel(); autosave = nil; currentProject = nil
        projectLibraryOverride = nil
        projectLibraryGeneration = UUID(); cachedProjectContents = nil
        try? FileManager.default.removeItem(at: root)
    }
    #endif

    private func scheduleAutosave(_ workspace: WorkspaceState) {
        autosave?.cancel(); autosave = nil
        guard workspace.dirty == true, currentProject != nil, !projectBusy,
              autosaveFailure?.document != workspace.document_id || autosaveFailure?.revision != workspace.geometry_revision else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.saveProject { [weak self] result in
                switch result {
                case .failure(let error):
                    self?.autosaveFailure = (workspace.document_id, workspace.geometry_revision)
                    self?.onFailure?(error)
                case .success: self?.autosaveFailure = nil
                }
            }
        }
        autosave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func requestModelling(action: String, token: UInt64? = nil, operation: String? = nil, feature: UInt64? = nil,
                          rollback: Bool? = nil, applyOnTapAway: Bool = false, automaticFaceExtrude: Bool = false,
                          params: [String: PresentationJSON]? = nil, bodyMoveRequest: BodyMoveRequest? = nil,
                          completion: @escaping (Result<ModellingState, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        if action == "begin" || action == "cancel" { modellingGeneration &+= 1 }
        let expected = modellingGeneration
        var request: [String: Any] = ["kind": "model", "action": action]
        if let token { request["token"] = token }
        if let operation { request["operation"] = operation }
        if let feature { request["feature"] = feature }
        if let rollback { request["rollback"] = rollback }
        if applyOnTapAway { request["apply_on_tap_away"] = true }
        if automaticFaceExtrude { request["automatic_face_extrude"] = true }
        if let bodyMoveRequest { request["body_move_request"] = bodyMoveRequest.parameters }
        if let params { request["params"] = params.mapValues(\.value) }
        do {
            let data = try JSONSerialization.data(withJSONObject: request)
            engine.async { [weak self, state, lifecycle] in
                guard lifecycle.accepts(ticket) else { return }
                let result = Result { () throws -> ModellingState in
                    let reply = try state.request(data, lane: .engine)
                    return try JSONDecoder().decode(ModellingEnvelope.self, from: reply).result
                }.mapError(BridgeState.error)
                guard lifecycle.accepts(ticket) else {
                    if action == "begin", case .success(let model) = result, let lateToken = model.token {
                        do {
                            let cancel = try JSONSerialization.data(withJSONObject: ["kind": "model", "action": "cancel", "token": lateToken])
                            _ = try state.request(cancel, lane: .engine)
                        } catch { NSLog("%@", BridgeState.error(error).description) }
                    }
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket), self.modellingGeneration == expected else { return }
                    completion(result)
                    guard lifecycle.accepts(ticket), self.modellingGeneration == expected else { return }
                    if case .success(let model) = result { self.onWorkspace?(model.workspace); self.scheduleAutosave(model.workspace) }
                    self.redraw()
                }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    private func observeWorkspaceContext(_ viewport: BridgeState.ViewportReport) {
        if let view = viewport.viewPresentation { onViewPresentation?(view) }
        if let token = viewport.input?.dismissed_model_token { onModelDismissed?(token) }
        if let request = viewport.input?.requested_body_move, request != lastBodyMoveRequest {
            lastBodyMoveRequest = request
            onBodyMoveRequested?(request)
        }
        if let request = viewport.input?.requested_model_apply, request.count == 2, request != lastModelApplyRequest {
            lastModelApplyRequest = request
            onModelApplyRequested?(request[0])
        }
        onSketchInput?(viewport.input?.sketch)
        let changed = lastWorkspaceDocument != viewport.document_id
            || lastWorkspaceRevision != viewport.geometry_revision
            || lastWorkspaceSelection != viewport.selection
            || lastWorkspaceTool != viewport.input?.tool
        guard changed else { return }
        lastWorkspaceDocument = viewport.document_id
        lastWorkspaceRevision = viewport.geometry_revision
        lastWorkspaceSelection = viewport.selection
        lastWorkspaceTool = viewport.input?.tool
        refreshWorkspace()
    }

    func selectEntity(_ entity: [String: Any], additive: Bool,
                      completion: ((Result<Void, BridgeError>) -> Void)? = nil) {
        command("select.entity", params: ["entity": entity, "additive": additive], completion: completion)
    }

    /// The host requests automatic previews and explicit commits. Rust owns tokens,
    /// expression parsing, units, stale-selection checks and the single history action.
    /// Validation failure is returned to the field, without replacing its draft.
    func requestNumeric(action: String, token: UInt64? = nil, expression: String? = nil, dimension: String? = nil,
                        completion: @escaping (Result<NumericState, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        if action == "begin" || action == "cancel" { numericGeneration &+= 1 }
        let expected = numericGeneration
        var request: [String: Any] = ["kind": "numeric", "action": action]
        if let token { request["token"] = token }
        if let expression { request["expression"] = expression }
        if let dimension { request["dimension"] = dimension }
        do {
            let data = try JSONSerialization.data(withJSONObject: request)
            engine.async { [weak self, state, lifecycle] in
                // A queued begin must not recreate an editor after resign-active
                // has synchronously cancelled Rust's current numeric transaction.
                guard lifecycle.accepts(ticket) else { return }
                let result = Result { () throws -> NumericState in
                    let reply = try state.request(data, lane: .engine)
                    return try JSONDecoder().decode(NumericEnvelope.self, from: reply).result
                }.mapError(BridgeState.error)
                guard lifecycle.accepts(ticket) else {
                    if action == "begin", case .success(let numeric) = result, let lateToken = numeric.token {
                        // No lifecycle/render lock is held during this engine call.
                        // A stale token means suspension already performed cleanup.
                        do {
                            let cancel = try JSONSerialization.data(withJSONObject: ["kind": "numeric", "action": "cancel", "token": lateToken])
                            _ = try state.request(cancel, lane: .engine)
                        } catch {
                            let failure = BridgeState.error(error)
                            if failure.code != "stale_edit" { NSLog("%@", failure.description) }
                        }
                    }
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket), self.numericGeneration == expected else { return }
                    completion(result)
                    // The completion can synchronously cancel or start another edit.
                    guard lifecycle.accepts(ticket), self.numericGeneration == expected else { return }
                    if case .success(let numeric) = result { self.onWorkspace?(numeric.workspace); self.scheduleAutosave(numeric.workspace) }
                    self.redraw()
                }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    func previewSketchPlane(_ plane: Any, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["kind": "sketch_plane", "plane": plane])
            engine.async { [weak self, state, lifecycle] in
                guard lifecycle.accepts(ticket) else { return }
                let result = Result { _ = try state.request(data, lane: .engine) }.mapError(BridgeState.error)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    completion(result); self.redraw()
                }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    func cancelSketchPlane() {
        guard alive else { return }
        engine.async { [weak self, state] in
            do { _ = try state.request(Data("{\"kind\":\"sketch_plane_cancel\"}".utf8), lane: .engine) }
            catch { self?.failure(error) }
            DispatchQueue.main.async { [weak self] in self?.redraw() }
        }
    }

    func sketchDependents(_ id: Any, completion: @escaping (Result<SketchDependents, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "timeline.dependents", "params": ["feature": id]])
            engine.async { [weak self, state, lifecycle] in
                guard lifecycle.accepts(ticket) else { return }
                let result = Result { try JSONDecoder().decode(EngineCommandEnvelope<SketchDependents>.self, from: state.request(data, lane: .engine)).result.command.value }.mapError(BridgeState.error)
                DispatchQueue.main.async { [weak self] in guard let self, self.alive, lifecycle.accepts(ticket) else { return }; completion(result) }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    /// Query the existing engine delete command without changing selection/history.
    func browserDeleteImpact(_ params: [String: Any], completion: @escaping (Result<BrowserDeleteImpact, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        do {
            var values = params; values["dry_run"] = true
            let data = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "selection.delete", "params": values])
            engine.async { [weak self, state, lifecycle] in
                guard lifecycle.accepts(ticket) else { return }
                let result = Result {
                    try JSONDecoder().decode(EngineCommandEnvelope<BrowserDeleteImpact>.self,
                        from: state.request(data, lane: .engine)).result.command.value
                }.mapError(BridgeState.error)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    completion(result)
                }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    func evaluateTransformExpressions(_ fields: [(name: String, expression: String, kind: String)],
                                      completion: @escaping (Result<[String: Double], BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        engine.async { [weak self, state, lifecycle] in
            let result = Result { () throws -> [String: Double] in
                var values: [String: Double] = [:]
                for field in fields {
                    guard lifecycle.accepts(ticket) else { throw BridgeError(code: "stale_edit", message: "ui.ipados.workspace.invalidated") }
                    let data = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "expr.evaluate", "params": ["expression": field.expression, "kind": field.kind]])
                    let evaluated = try JSONDecoder().decode(EngineCommandEnvelope<ExpressionReply>.self, from: state.request(data, lane: .engine)).result.command.value
                    guard evaluated.ok, let value = evaluated.value, value.isFinite else {
                        throw BridgeError(code: "numeric_validation", message: evaluated.error ?? "ui.ipados.workspace.numeric_required")
                    }
                    values[field.name] = value
                }
                return values
            }.mapError(BridgeState.error)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive, lifecycle.accepts(ticket) else { return }; completion(result)
            }
        }
    }
    private struct ExpressionReply: Decodable { let ok: Bool; let value: Double?; let error: String? }

    func proposeSketchTransform(command: String, params: [String: Any], commit: Bool,
                                completion: @escaping (Result<Void, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "tool.propose", "params": ["command": command, "params": params, "commit": commit]])
            display.async { [weak self, state, lifecycle] in
                guard lifecycle.accepts(ticket) else { return }
                do {
                    _ = try state.request(data, lane: .viewport)
                    self?.engine.async { [weak self, state, lifecycle] in
                        guard lifecycle.accepts(ticket) else { return }
                        let result = Result { () throws -> Void in
                            let data = try state.request(Data("{\"kind\":\"tool_work\",\"immediate_only\":true}".utf8), lane: .engine)
                            let work = try JSONDecoder().decode(SketchToolWorkEnvelope.self, from: data).result
                            guard work.accepts(commit: commit) else {
                                throw BridgeError(code: "stale_edit", message: "ui.ipados.workspace.invalidated")
                            }
                        }.mapError(BridgeState.error)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                            completion(result); if commit { self.refreshWorkspace() }; self.redraw()
                        }
                    }
                } catch {
                    let failure = BridgeState.error(error)
                    DispatchQueue.main.async { completion(.failure(failure)) }
                }
            }
        } catch { completion(.failure(BridgeState.error(error))) }
    }

    func present(layer: CAMetalLayer, width: UInt32, height: UInt32, scale: Double) {
        guard alive, let ticket = lifecycle.ticket else { return }
        display.async { [weak self, state, lifecycle] in
            do {
                let data = try JSONSerialization.data(withJSONObject: ["kind": "viewport", "metrics": [
                    "width_points": Double(width) / scale, "height_points": Double(height) / scale, "scale": scale
                ]])
                _ = try state.request(data, lane: .viewport)
                _ = try lifecycle.rendering(ticket: ticket) {
                    try state.present(layer: layer, width: width, height: height)
                }
                DispatchQueue.main.async { [weak self] in self?.redraw() }
            } catch { self?.failure(error) }
        }
    }

    private let input = InputMailbox()
    private var toolBusy = false // display queue; at most one queued/running CAD job
    private var extrusionDelay = ExtrusionDragPreviewDelay() // display queue
    private var extrusionTimer: DispatchSourceTimer?
#if DEBUG
    private let inputTracing = ProcessInfo.processInfo.arguments.contains("--input-trace")
    private let inputTraceStarted = Date().timeIntervalSince1970
    private var inputTraceBatches: [[String: Any]] = [] // display queue only

    /// Opt-in, local-only evidence of actual UIKit samples and the viewport that
    /// accepted or rejected them. Bound the trace and keep file I/O off main.
    private func traceInput(_ samples: [InputSample], before: Data?, reply: Data?, failure: Error? = nil) {
        guard inputTracing, samples.contains(where: { $0.id != 0 }) else { return }
        do {
            var entry: [String: Any] = ["received_at": Date().timeIntervalSince1970,
                "samples": try JSONSerialization.jsonObject(with: JSONEncoder().encode(samples))]
            if let before { entry["before"] = try JSONSerialization.jsonObject(with: before) }
            if let reply { entry["reply"] = try JSONSerialization.jsonObject(with: reply) }
            if let failure { entry["failure"] = String(describing: failure) }
            inputTraceBatches.append(entry)
            if inputTraceBatches.count > 64 { inputTraceBatches.removeFirst(inputTraceBatches.count - 64) }
            var data = try JSONSerialization.data(withJSONObject: ["started_at": inputTraceStarted, "batches": inputTraceBatches])
            while data.count > 1_048_576, inputTraceBatches.count > 1 {
                inputTraceBatches.removeFirst()
                data = try JSONSerialization.data(withJSONObject: ["started_at": inputTraceStarted, "batches": inputTraceBatches])
            }
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            try data.write(to: documents.appendingPathComponent("input-trace.json"), options: .atomic)
        } catch { NSLog("SolidCraft input trace could not be saved: %@", String(describing: error)) }
    }
#endif

    func record(_ sample: InputSample) {
        guard alive, let ticket = lifecycle.ticket else { return }
        guard let inputToken = input.append(sample) else { return }
        display.async { [weak self, state, lifecycle, input] in
            guard let batch = input.take(token: inputToken) else { return }
            guard lifecycle.accepts(ticket) else { return }
#if DEBUG
            let before = self?.inputTracing == true ? try? state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport) : nil
#endif
            do {
                if batch.cancelled { _ = try state.request(Data("{\"kind\":\"command\",\"command\":\"input.cancel\",\"params\":{}}".utf8), lane: .viewport) }
                let events = try JSONEncoder().encode(batch.samples)
                let reply = try state.request(Data("{\"kind\":\"input_batch\",\"events\":".utf8) + events + Data("}".utf8), lane: .viewport)
#if DEBUG
                self?.traceInput(batch.samples, before: before, reply: reply)
#endif
                self?.drainToolWork(viewport: reply)
                DispatchQueue.main.async { [weak self] in self?.redraw() }
            } catch {
#if DEBUG
                self?.traceInput(batch.samples, before: before, reply: nil, failure: error)
#endif
                self?.cancelInput(); self?.failure(error)
            }
        }
    }

    /// Runs on display. The Rust mailbox replaces pending previews, while this gate
    /// bounds work on the engine queue. Cancellation invalidates in-flight tickets.
    @discardableResult
    private func drainToolWork(viewport: Data? = nil, expecting: ExtrusionDragPreviewDelay.Proposal? = nil) -> ToolPending.Pending? {
        guard let ticket = lifecycle.ticket else { return nil }
        do {
            let data = try viewport ?? state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)
            let pending = try JSONDecoder().decode(ToolPending.self, from: data).result
            let proposal = pending.extrusionProposal
            if let expecting, expecting != proposal { clearExtrusionDelay(); return pending }
            let deadline = extrusionDelay.waitUntil(proposal, now: .now())
            if let deadline, !toolBusy {
                if extrusionTimer == nil {
                    DispatchQueue.main.async { [weak self] in self?.beginToolActivity(ticket: ticket, evaluating: false) }
                    let timer = DispatchSource.makeTimerSource(queue: display)
                    timer.setEventHandler { [weak self] in
                        guard let self, self.lifecycle.accepts(ticket), let expected = self.extrusionDelay.proposal else { return }
                        self.drainToolWork(expecting: expected)
                    }
                    extrusionTimer = timer
                    timer.activate()
                }
                extrusionTimer?.schedule(deadline: deadline)
                return pending
            }
            guard pending.tool_pending else { clearExtrusionDelay(); return pending }
            extrusionTimer?.cancel(); extrusionTimer = nil
            guard !toolBusy else { return pending }
            // A delayed job can wait behind other CAD work. Rust checks the same
            // token and depth revision again before taking anything from its mailbox.
            var request: [String: Any] = ["kind": "tool_work"]
            if let proposal {
                request["model_token"] = proposal.modelToken
                request["extrusion_drag_version"] = proposal.version
            } else { request["immediate_only"] = true }
            let toolRequest = try JSONSerialization.data(withJSONObject: request)
            toolBusy = true
            DispatchQueue.main.async { [weak self] in self?.beginToolActivity(ticket: ticket) }
            engine.async { [weak self, state, lifecycle] in
                let result = Result { () throws -> Bool in
                    guard lifecycle.accepts(ticket) else { return false }
                    let reply = try state.request(toolRequest, lane: .engine)
                    return try JSONDecoder().decode(SketchToolWorkEnvelope.self, from: reply).result.worked == true
                }.mapError(BridgeState.error)
                self?.display.async { [weak self] in
                    guard let self else { return }
                    self.toolBusy = false
                    let latest = self.drainToolWork()
                    let stillBusy = self.toolBusy
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                        if !stillBusy { self.endToolActivity(ticket: ticket, awaitingPreview: latest?.tool_pending == true) }
                        self.redraw()
                        // A held preview or discarded request cannot settle a released handle.
                        guard proposal == nil else { return }
                        if case .success(false) = result { return }
                        let failure: BridgeError?
                        if case .failure(let error) = result { failure = error } else { failure = nil }
                        if let token = pending.model_token {
                            if !stillBusy, latest?.tool_pending == false, latest?.model_token == token, latest?.model_handle_held == false {
                                self.onModelHandleSettled?(token, failure)
                            }
                        } else if let failure { self.onFailure?(failure) }
                    }
                }
            }
            return pending
        } catch { clearExtrusionDelay(); failure(error); return nil }
    }

    private struct ToolPending: Decodable {
        struct Pending: Decodable {
            let tool_pending: Bool
            let model_token: UInt64?
            let model_handle_held: Bool?
            let extrusion_drag_version: UInt64?

            var extrusionProposal: ExtrusionDragPreviewDelay.Proposal? {
                guard tool_pending, model_handle_held == true, let model_token, let extrusion_drag_version else { return nil }
                return .init(modelToken: model_token, version: extrusion_drag_version)
            }
        }
        let result: Pending
    }

    func cancelInput() {
        input.clear()
        display.async { [weak self, state] in
            self?.clearExtrusionDelay()
            do { _ = try state.request(Data("{\"kind\":\"command\",\"command\":\"input.cancel\",\"params\":{}}".utf8), lane: .viewport) }
            catch { self?.failure(error) }
            DispatchQueue.main.async { [weak self] in self?.redraw() }
        }
    }

    private func clearExtrusionDelay() {
        if extrusionTimer != nil, !toolBusy, let ticket = lifecycle.ticket {
            DispatchQueue.main.async { [weak self] in self?.endToolActivity(ticket: ticket) }
        }
        extrusionTimer?.cancel(); extrusionTimer = nil
        extrusionDelay = ExtrusionDragPreviewDelay()
    }

    func activate() {
        lifecycle.activate(); publishActivityStatus(); monitorProjectReferences()
        if let file = currentProject?.file { scheduleDrivePublication(of: file) }
        if let cachedProjectContents {
            scheduleDrivePublications(in: cachedProjectContents, except: currentProject?.id)
        }
    }

    func suspend() {
        referenceTimer?.cancel(); referenceTimer = nil
        autosave?.cancel(); autosave = nil
        if currentProject != nil || projectBusy {
            // A queued import may still change the document and a project switch
            // may change its path. Resolve both on the engine queue after that work.
            engine.async { [weak self, state] in
                do {
                    let reply = try state.request(Data("{\"kind\":\"save_document\",\"only_if_dirty\":true}".utf8), lane: .engine)
                    struct Saved: Decodable {
                        struct Outcome: Decodable {
                            struct Value: Decodable { let path: String }
                            let value: Value?
                        }
                        let result: Outcome
                    }
                    if let saved = try? JSONDecoder().decode(Saved.self, from: reply),
                       let path = saved.result.value?.path {
                        state.onManagedSave?(URL(fileURLWithPath: path))
                    }
                }
                catch {
                    let failure = BridgeState.error(error)
                    DispatchQueue.main.async { [weak self] in if self?.alive == true { self?.onFailure?(failure) } }
                }
            }
        }
        input.clear()
        numericGeneration &+= 1
        modellingGeneration &+= 1
        lastWorkspaceDocument = nil
        lastWorkspaceRevision = nil
        lastWorkspaceSelection = nil
        lastWorkspaceTool = nil
        toolActivityTicket = nil
        toolActivityToken = nil
        toolActivityVisible = false
        let result = Result { try lifecycle.suspend { try state.suspend() } }
        display.async { [weak self] in self?.clearExtrusionDelay() }
        publishActivityStatus()
        if case .failure(let error) = result, alive { onFailure?(BridgeState.error(error)) }
    }

    func stop() {
        guard alive else { return }
        suspend()
        alive = false
        onFailure = nil
        onFrame = nil
        onStatus = nil
        onWorkspace = nil; onProjectChange = nil; onCommandWillBegin = nil; onDriveSyncIssueChange = nil
        onModelDismissed = nil; onModelApplyRequested = nil
        onSketchInput = nil; onSketchAnnotations = nil; onConstraintIndicators = nil; onReferenceLabels = nil; onViewPresentation = nil; onModelValue = nil; onMoveHandles = nil
        // Engine work finishes before the display queue releases the retained layer/handle.
        engine.async { [state, lifecycle, display] in
            display.async { lifecycle.exclusive { state.close() } }
        }
    }

    private var frameRead = PresentationRead.idle
    private func redraw(retries: Int = 2) {
        guard alive, let ticket = lifecycle.ticket, frameRead.begin() else { return }
        display.async { [weak self, state, lifecycle] in
            let result = Result { try lifecycle.rendering(ticket: ticket) { try state.redraw() } ?? nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.alive else { return }
                defer { if self.frameRead.finish() { self.redraw() } }
                guard lifecycle.accepts(ticket) else { return }
                let retryDelay: Double
                switch result {
                case .success(nil): return
                case .success(let frame?):
                    if let viewport = frame.viewport {
                        self.observeWorkspaceContext(viewport)
                    }
                    self.onFrame?(frame.presented == true, frame.geometry_revision, frame.viewport?.viewport_epoch, frame.viewport?.camera_epoch, frame.viewport?.document_id, frame.viewport?.metrics.map { [$0.width_points, $0.height_points, $0.scale] }, frame.viewport?.preview == true, frame.viewport?.preview_stale == true, frame.viewport?.readout ?? "")
                    if frame.presented == true {
                        self.onSketchAnnotations?(frame.viewport?.annotations ?? [])
                        self.onConstraintIndicators?(frame.viewport?.constraint_indicators ?? [])
                        self.onReferenceLabels?(frame.viewport?.reference_labels ?? [])
                        self.onMoveHandles?(frame.viewport?.model_token, frame.viewport?.move_handles, frame.viewport?.model_handle_held == true)
                        self.onModelValue?(frame.viewport?.model_value)
                    }
                    #if DEBUG
                    if frame.presented == true, let next = self.sketchCheckAfterFrame {
                        self.sketchCheckAfterFrame = nil; next()
                    }
                    if frame.presented == true, let viewport = frame.viewport, let check = self.selectionCheckFrame,
                       viewport.document_id == check.report.document_id,
                       viewport.geometry_revision == check.report.geometry_revision,
                       viewport.viewport_epoch == check.report.viewport_epoch,
                       viewport.camera_epoch == check.report.camera_epoch,
                       viewport.selection == check.report.selection {
                        self.selectionCheckFrame = nil
                        check.completion(.success(viewport.selection))
                    }
                    #endif
                    guard frame.presented != true else { return }
                    retryDelay = 0.08
                case .failure(let error):
                    self.onFailure?(BridgeState.error(error))
                    retryDelay = 0.2
                }
                // A new request already has its own retry budget. Otherwise retry
                // this frame only while it still belongs to the active scene.
                if retries > 0, self.frameRead != .requestedAgain {
                    DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
                        if lifecycle.accepts(ticket) { self?.redraw(retries: retries - 1) }
                    }
                }
            }
        }
    }

    #if DEBUG
    private var sketchCheckAfterFrame: (() -> Void)?
    private var sketchCheckToken: UInt64?
    private var sketchCheckDimension: WorkspaceConstraint?
    private var sketchCheckCompletion: ((WorkspaceState) -> Void)?
    private var selectionCheckGeneration: UInt64 = 0
    private var selectionCheckFrame: (report: BridgeState.ViewportReport, completion: (Result<[WorkspaceEntity], BridgeError>) -> Void)?

    /// Device acceptance only: actual samples enter the production mailbox.
    /// World points belong to the disposable fixture, never a user's design.
    func developmentSurfaceDrag(from start: [Double], to end: [Double], source: InputSample.Source,
                                pauseAndReverse: Bool = false, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        developmentGesture(.drag(start, end), source: source, pauseAndReverse: pauseAndReverse, completion: completion)
    }

    enum DevelopmentGesture {
        case drag([Double], [Double])
        case bodyTap([Double], count: UInt32)
        case dragMoveCenter
        case dragMoveXY
        case dragMoveX
        case dragRotate(String)
    }

    func developmentGesture(_ gesture: DevelopmentGesture, source: InputSample.Source,
                            pauseAndReverse: Bool = false, completion: @escaping (Result<Void, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else {
            completion(.failure(BridgeError(code: "surface_check", message: "Viewport inactive"))); return
        }
        display.async { [weak self, state, lifecycle] in
            do {
                let report = try JSONDecoder().decode(DevelopmentViewport.self,
                    from: state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)).result
                guard let metrics = report.metrics else { throw BridgeError(code: "surface_check", message: "Missing metrics") }
                func project(_ world: [Double]) throws -> [Double] {
                    let request = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": ["point": world]])
                    let point = try JSONDecoder().decode(DevelopmentProjection.self, from: state.request(request, lane: .viewport)).result.points
                    guard point.count == 2, point.allSatisfy(\.isFinite), point[0] >= 0, point[1] >= 0,
                          point[0] < metrics.width_points, point[1] < metrics.height_points else {
                        throw BridgeError(code: "surface_check", message: "Handle projection outside viewport")
                    }
                    return point
                }
                let first: [Double], last: [Double]
                switch gesture {
                case .drag(let start, let end):
                    first = try project(start); last = try project(end)
                case .bodyTap(let world, _):
                    first = try project(world); last = first
                case .dragMoveCenter:
                    guard let center = report.move_handles?["center"], center.count == 2 else {
                        throw BridgeError(code: "body_move_check", message: "Missing free move grip")
                    }
                    first = center
                    last = [center[0] + 32, center[1] - 21]
                case .dragMoveXY:
                    guard let grip = report.move_handles?["plane_xy"], grip.count == 2 else {
                        throw BridgeError(code: "body_move_check", message: "Missing XY plane handle")
                    }
                    first = grip
                    last = [grip[0] + 32, grip[1] + 8]
                case .dragMoveX:
                    guard let center = report.move_handles?["center"], let x = report.move_handles?["x"],
                          center.count == 2, x.count == 2, hypot(x[0] - center[0], x[1] - center[1]) > 5 else {
                        throw BridgeError(code: "body_move_check", message: "Missing X arrow")
                    }
                    first = x
                    last = zip(x, center).map { $0 + ($0 - $1) * 0.75 }
                case .dragRotate(let axis):
                    let key = "rotate_" + axis
                    guard let grip = report.move_handles?[key], let end = report.move_handles?[key + "_positive"],
                          grip.count == 2, end.count == 2 else {
                        throw BridgeError(code: "body_move_check", message: "Missing rotation grip " + axis)
                    }
                    first = grip; last = end
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    func send(_ phase: InputSample.Phase, fraction: Double, tap: UInt32 = 0) {
                        let point = zip(first, last).map { $0 + ($1 - $0) * fraction }
                        var sample = InputSample(source: source, phase: phase, id: 9400 + UInt64(tap),
                            x_points: point[0], y_points: point[1], x_pixels: point[0] * metrics.scale, y_pixels: point[1] * metrics.scale,
                            scale: metrics.scale, timestamp: ProcessInfo.processInfo.systemUptime,
                            pressure: nil, altitude: nil, geometry_revision: report.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                        sample.viewport_epoch = report.viewport_epoch; sample.camera_epoch = report.camera_epoch
                        sample.document_id = report.document_id; sample.display_preview = report.preview == true
                        sample.tap_count = tap; sample.body_move_tap = tap == 2
                        self.record(sample)
                    }
                    if case .bodyTap(_, let count) = gesture {
                        send(.began, fraction: 0, tap: count); send(.ended, fraction: 0, tap: count)
                        completion(.success(())); return
                    }
                    send(.began, fraction: 0)
                    guard pauseAndReverse else {
                        send(.moved, fraction: 1); send(.ended, fraction: 1)
                        completion(.success(())); return
                    }
                    // Cross the form preview debounce with the same Pencil down,
                    // then reverse. Losing capture at the pause leaves the wrong depth.
                    for i in 1...36 {
                        let returning = i > 24
                        let fraction = returning ? 1.5 - Double(i - 24) / 24 : Double(i) / 16
                        let delay = Double(i) / 120 + (returning ? 0.65 : 0)
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            guard self.alive, lifecycle.accepts(ticket) else { return }
                            send(.moved, fraction: fraction)
                            if i == 36 {
                                send(.ended, fraction: 1)
                                completion(.success(()))
                            }
                        }
                    }
                }
            } catch {
                let failure = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }

    typealias MoveOrbitFrame = (yaw: Double, pitch: Double, handles: [String: [Double]])

    /// Send one sample from a held finger and wait for the matching Metal frame before
    /// the device fixture captures its pixels and advances to the next position.
    func developmentOrbitContact(_ phase: InputSample.Phase, at point: CGPoint,
                                 completion: @escaping (Result<MoveOrbitFrame, BridgeError>) -> Void) {
        let error = BridgeError(code: "orbit_contact", message: "End-on orbit lost its viewport or Move draft")
        guard alive, let ticket = lifecycle.ticket else { completion(.failure(error)); return }
        display.async { [weak self, state, lifecycle] in
            do {
                let snapshot = try state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)
                let before = try JSONDecoder().decode(DevelopmentViewport.self, from: snapshot).result
                guard let metrics = before.metrics, before.model_token != nil else { throw error }
                var sample = InputSample(source: .finger, phase: phase, id: 9430,
                    x_points: point.x, y_points: point.y, x_pixels: point.x * metrics.scale, y_pixels: point.y * metrics.scale,
                    scale: metrics.scale, timestamp: ProcessInfo.processInfo.systemUptime, pressure: nil, altitude: nil,
                    geometry_revision: before.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                sample.viewport_epoch = before.viewport_epoch; sample.camera_epoch = before.camera_epoch
                sample.document_id = before.document_id; sample.display_preview = before.preview == true
                let reply = try state.request(Data("{\"kind\":\"input\",\"event\":".utf8) + JSONEncoder().encode(sample) + Data("}".utf8), lane: .viewport)
                let after = try JSONDecoder().decode(DevelopmentViewport.self, from: reply).result
                guard after.model_token == before.model_token, after.document_id == before.document_id, after.geometry_revision == before.geometry_revision,
                      after.selection == before.selection, after.model_handle_held != true, let handles = after.move_handles,
                      let yaw = after.camera?.yaw, let pitch = after.camera?.pitch else { throw error }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    self.selectionCheckFrame = (after, { result in completion(result.map { _ in (yaw, pitch, handles) }) })
                    self.redraw()
                }
            } catch {
                let failure = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }

    typealias MoveOrbitMeasurements = (rotationProjectionError: Double, axisRadiusChange: Double, undersideMinTipSpacing: Double, touchDown: CGPoint)

    /// Orbit the disposable box into the opposite underside view. In each visible octant,
    /// check the translation radii and independently project the camera-facing rotation grips.
    func developmentMoveOrbit(boxSize: [Double], clearCanvasPoints: [CGPoint],
                              completion: @escaping (Result<MoveOrbitMeasurements, BridgeError>) -> Void) {
        let error = { (message: String) in BridgeError(code: "move_orbit_check", message: message) }
        guard boxSize.count == 3, alive, let ticket = lifecycle.ticket else { completion(.failure(error("Missing orbit fixture"))); return }
        display.async { [weak self, state, lifecycle] in
            do {
                func point(_ xy: [Double]?) throws -> CGPoint {
                    guard let xy, xy.count == 2, xy.allSatisfy(\.isFinite) else { throw error("Missing projected point") }
                    return CGPoint(x: xy[0], y: xy[1])
                }
                func project(_ world: [Double]) throws -> CGPoint {
                    let query = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": ["point": world]])
                    return try point(JSONDecoder().decode(DevelopmentProjection.self, from: state.request(query, lane: .viewport)).result.points)
                }
                let snapshot = try state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)
                let initial = try JSONDecoder().decode(DevelopmentViewport.self, from: snapshot).result
                guard let metrics = initial.metrics, initial.camera?.fov == 0, let initialYaw = initial.camera?.yaw,
                      initial.model_token != nil else { throw error("Expected an orthographic Move draft") }
                let center = boxSize.map { $0 / 2 }
                let pivot = try project(center)
                let basis = try (0..<3).map { i in
                    var world = center; world[i] += 1
                    return try project(world)
                }
                let rotationKeys = ["rotate_x", "rotate_y", "rotate_z"]
                var radii: [[Double]] = []
                for (i, key) in rotationKeys.enumerated() {
                    let u = (i + 1) % 3, v = (i + 2) % 3
                    let plane = CGAffineTransform(a: basis[u].x - pivot.x, b: basis[u].y - pivot.y,
                                                  c: basis[v].x - pivot.x, d: basis[v].y - pivot.y, tx: pivot.x, ty: pivot.y)
                    guard abs(plane.a * plane.d - plane.b * plane.c) > 1e-6 else { throw error("Start isometric to resolve " + key) }
                    let uv = try point(initial.move_handles?[key]).applying(plane.inverted())
                    var radius = [0.0, 0.0, 0.0]; radius[u] = abs(uv.x); radius[v] = abs(uv.y)
                    radii.append(radius)
                }
                var box = CGRect.null
                for x in [0, boxSize[0]] {
                    for y in [0, boxSize[1]] {
                        for z in [0, boxSize[2]] {
                            let corner = try project([x, y, z])
                            box = box.union(CGRect(origin: corner, size: CGSize(width: 1, height: 1)))
                        }
                    }
                }
                guard let start = clearCanvasPoints.first(where: { $0.y > 160 && !box.insetBy(dx: -8, dy: -8).contains($0) }) else {
                    throw error("No clear canvas beside the projected fixture")
                }
                func axisRadius(_ key: String, _ frame: BridgeState.ViewportReport) throws -> Double {
                    let center = try point(frame.move_handles?["center"]), tip = try point(frame.move_handles?[key])
                    return hypot(tip.x - center.x, tip.y - center.y)
                }
                let axes = try ["x", "y", "z"].map { key in (key, try axisRadius(key, initial)) }
                let dx: CGFloat = start.x < metrics.width_points / 2 ? 200 : -200
                var report = initial
                var maxError = 0.0
                var radiusChange = 0.0
                var sawEdgeOn = false
                let time = ProcessInfo.processInfo.systemUptime
                // Cross a side plane at isometric pitch, then cross XY into the underside.
                // The path keeps all three shafts clear of the eye axis.
                for step in 0...33 {
                    let x = start.x + dx * Double(min(step, 16)) / 16
                    let y = start.y - 154 * Double(min(max(step - 16, 0), 16)) / 16
                    var sample = InputSample(source: .finger, phase: step == 0 ? .began : step == 33 ? .ended : .moved, id: 9420,
                        x_points: x, y_points: y, x_pixels: x * metrics.scale, y_pixels: y * metrics.scale, scale: metrics.scale,
                        timestamp: time + Double(step) / 60, pressure: nil, altitude: nil, geometry_revision: report.geometry_revision,
                        consumed: false, shift: false, button: 0, scroll: 0)
                    sample.viewport_epoch = report.viewport_epoch; sample.camera_epoch = report.camera_epoch
                    sample.document_id = report.document_id; sample.display_preview = report.preview == true
                    let reply = try state.request(Data("{\"kind\":\"input\",\"event\":".utf8) + JSONEncoder().encode(sample) + Data("}".utf8), lane: .viewport)
                    report = try JSONDecoder().decode(DevelopmentViewport.self, from: reply).result
                    guard report.geometry_revision == initial.geometry_revision, report.document_id == initial.document_id,
                          report.selection == initial.selection, report.model_token == initial.model_token,
                          report.model_handle_held != true, report.preview == initial.preview else { throw error("Orbit changed the Move draft") }
                    for (axis, initialRadius) in axes {
                        let change = abs(try axisRadius(axis, report) - initialRadius)
                        guard change < 0.5 else { throw error("\(axis) translation tip changed radius by \(change) at step \(step)") }
                        radiusChange = max(radiusChange, change)
                    }
                    guard let yaw = report.camera?.yaw, let pitch = report.camera?.pitch else { throw error("Missing orbit angles") }
                    let back = [-sin(yaw) * cos(pitch), -cos(yaw) * cos(pitch), sin(pitch)]
                    for (i, key) in rotationKeys.enumerated() {
                        if abs(back[i]) < 0.10 {
                            guard report.move_handles?[key] == nil else { throw error("Flattened grip still visible: " + key) }
                            if i == 2 { sawEdgeOn = true }
                            continue
                        }
                        // At a silhouette, a small dead band retains the last signed bearing.
                        // Compare against an unambiguous camera-facing projection on either side.
                        guard abs(back[i]) > 0.25, abs(back[(i + 1) % 3]) > 0.10, abs(back[(i + 2) % 3]) > 0.10 else { continue }
                        let world = (0..<3).map { j in center[j] + radii[i][j] * (back[j] >= 0 ? 1 : -1) }
                        let expected = try project(world), actual = try point(report.move_handles?[key])
                        let distance = hypot(actual.x - expected.x, actual.y - expected.y)
                        guard distance < 0.5 else { throw error("\(key) jumped \(distance) points during orbit step \(step)") }
                        maxError = max(maxError, distance)
                    }
                }
                guard let yaw = report.camera?.yaw, let pitch = report.camera?.pitch, abs(yaw - initialYaw) > 1, pitch < -0.5, sawEdgeOn else {
                    throw error("Finger orbit did not cross the edge-on orientation into the underside")
                }
                let tips = try axes.map { try point(report.move_handles?[$0.0]) }
                let spacing = (0..<3).map { i in
                    let a = tips[i], b = tips[(i + 1) % 3]
                    return hypot(a.x - b.x, a.y - b.y)
                }.min() ?? 0
                guard spacing > axes[0].1 else { throw error("Underside translation tips overlap") }
                let final = report, deviation = (maxError, radiusChange, spacing, start)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    self.selectionCheckFrame = (final, { result in completion(result.map { _ in deviation }) })
                    self.redraw()
                }
            } catch {
                let failure = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }

    /// Synthetic finger contacts in the production native bridge. Completion
    /// waits for the exact resulting frame; this is not physical touch input.
    func developmentTwist(_ angle: Double, enabled: Bool, completion: @escaping (Result<Double, BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else { return }
        display.async { [weak self, state, lifecycle] in
            do {
                func snapshot() throws -> (BridgeState.ViewportReport, [String: Any]) {
                    let data = try state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)
                    guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let result = envelope["result"] as? [String: Any] else {
                        throw BridgeError(code: "twist_check", message: "Missing snapshot")
                    }
                    return (try JSONDecoder().decode(DevelopmentViewport.self, from: data).result, result)
                }
                let (before, beforeJSON) = try snapshot()
                guard let metrics = before.metrics, let roll = before.camera?.roll else {
                    throw BridgeError(code: "twist_check", message: "Missing camera/metrics")
                }
                let x = metrics.width_points / 2, y = metrics.height_points / 2
                let events: [(InputSample.Phase, UInt64, Double, Double)] = [
                    (.began, 9200, x - 100, y), (.began, 9201, x + 100, y),
                    (.moved, 9201, x - 100 + 200 * cos(angle), y + 200 * sin(angle)),
                    (.ended, 9201, x - 100 + 200 * cos(angle), y + 200 * sin(angle)), (.ended, 9200, x - 100, y)
                ]
                for (index, value) in events.enumerated() {
                    let (stamp, _) = try snapshot()
                    var sample = InputSample(source: .finger, phase: value.0, id: value.1,
                        x_points: value.2, y_points: value.3, x_pixels: value.2 * metrics.scale, y_pixels: value.3 * metrics.scale,
                        scale: metrics.scale, timestamp: ProcessInfo.processInfo.systemUptime + Double(index) * 0.01,
                        pressure: nil, altitude: nil, geometry_revision: stamp.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                    sample.viewport_epoch = stamp.viewport_epoch; sample.camera_epoch = stamp.camera_epoch; sample.document_id = stamp.document_id
                    sample.display_preview = stamp.preview ?? false
                    _ = try state.request(Data("{\"kind\":\"input\",\"event\":".utf8) + JSONEncoder().encode(sample) + Data("}".utf8), lane: .viewport)
                }
                let (after, afterJSON) = try snapshot()
                let delta = (after.camera?.roll ?? .nan) - roll
                let input = afterJSON["input"] as? [String: Any]
                guard abs(delta - (enabled ? angle : 0)) < 0.000001,
                      before.document_id == after.document_id, before.geometry_revision == after.geometry_revision,
                      before.selection == after.selection, input?["contacts"] as? Int == 0,
                      (beforeJSON["volume_mm3"] as? Double) == (afterJSON["volume_mm3"] as? Double) else {
                    throw BridgeError(code: "twist_check", message: "Angle, document, selection or contact cleanup failed: \(delta)")
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket) else { return }
                    self.selectionCheckFrame = (after, { result in completion(result.map { _ in delta }) })
                    self.redraw()
                }
            } catch {
                let error = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Synthetic actual samples through the production mailbox, followed by a
    /// matching presented frame. This never claims physical Pencil delivery.
    func developmentSelectionTap(_ world: [Double]?, completion: @escaping (Result<[WorkspaceEntity], BridgeError>) -> Void) {
        guard alive, let ticket = lifecycle.ticket else {
            completion(.failure(BridgeError(code: "selection_taps_check", message: "Viewport is inactive"))); return
        }
        let expected = selectionCheckGeneration
        display.async { [weak self, state, lifecycle] in
            do {
                let report = try JSONDecoder().decode(DevelopmentViewport.self, from: state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)).result
                guard let metrics = report.metrics else { throw BridgeError(code: "selection_taps_check", message: "Viewport metrics are missing") }
                var point = [30.0, 30.0]
                if let world {
                    let data = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": ["point": world]])
                    point = try JSONDecoder().decode(DevelopmentProjection.self, from: state.request(data, lane: .viewport)).result.points
                }
                guard point.count == 2 else { throw BridgeError(code: "selection_taps_check", message: "Face projection is missing") }
                let target = point
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive, lifecycle.accepts(ticket), self.selectionCheckGeneration == expected else { return }
                    let contact = UInt64(9100) + self.selectionCheckGeneration
                    let time = ProcessInfo.processInfo.systemUptime
                    let samples: [(InputSample.Phase, UInt64, Double, Double)] = [
                        (.hover, 0, -16, -12), (.hover, 0, 0, 0), (.cancelled, 0, 0, 0),
                        (.began, contact, 0, 0), (.moved, contact, 6, 0), (.ended, contact, 8, 0)
                    ]
                    for (index, value) in samples.enumerated() {
                        let x = target[0] + value.2, y = target[1] + value.3
                        var sample = InputSample(source: .pencil, phase: value.0, id: value.1,
                            x_points: x, y_points: y, x_pixels: x * metrics.scale, y_pixels: y * metrics.scale,
                            scale: metrics.scale, timestamp: time + Double(index) * 0.001,
                            pressure: nil, altitude: nil, geometry_revision: report.geometry_revision,
                            consumed: false, shift: false, button: 0, scroll: 0)
                        sample.viewport_epoch = report.viewport_epoch; sample.camera_epoch = report.camera_epoch
                        sample.document_id = report.document_id; sample.display_preview = report.preview ?? false
                        self.record(sample)
                    }
                    self.display.async { [weak self, state] in
                        let result = Result {
                            try JSONDecoder().decode(DevelopmentViewport.self, from: state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)).result
                        }.mapError(BridgeState.error)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.alive, lifecycle.accepts(ticket), self.selectionCheckGeneration == expected else { return }
                            switch result {
                            case .success(let updated): self.selectionCheckFrame = (updated, completion); self.redraw()
                            case .failure(let error): completion(.failure(error))
                            }
                        }
                    }
                }
            } catch {
                let failure = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }

    func endDevelopmentSelectionTapsCheck() {
        selectionCheckGeneration &+= 1
        selectionCheckFrame = nil
    }

    /// Opt-in device smoke: real engine, synthetic Pencil samples and native
    /// numeric APIs. It never claims physical touch, Pencil or UI tap coverage.
    func developmentSketchCheck(completion: @escaping (WorkspaceState) -> Void) {
        sketchCheckCompletion = completion
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.failDevelopmentSketch(BridgeError(code: "sketch_check", message: "Timed out waiting for sketch verification"))
        }
        developmentSketchStep(0)
    }

    // Called on main, including when an expected presented frame never arrives.
    private func failDevelopmentSketch(_ error: Error) {
        guard alive, sketchCheckCompletion != nil else { return }
        sketchCheckCompletion = nil
        sketchCheckAfterFrame = nil
        let failure = BridgeState.error(error)
        onFailure?(failure)
        NSLog("SolidCraft Step 6 sketch check FAIL: %@", failure.description)
    }

    private func developmentSketchStep(_ index: Int) {
        guard alive, sketchCheckCompletion != nil else { return }
        let advance: () -> Void = { [weak self] in
            guard let self, self.sketchCheckCompletion != nil else { return }
            NSLog("SolidCraft Step 6 synthetic sketch check %d", index)
            self.sketchCheckAfterFrame = { [weak self] in self?.developmentSketchStep(index + 1) }
            self.redraw()
        }
        let done: (Result<Void, BridgeError>) -> Void = { [weak self] result in
            switch result { case .success: advance(); case .failure(let error): self?.failDevelopmentSketch(error) }
        }
        switch index {
        case 0: command("sketch.create", params: ["plane": "XY", "name": "Step 6 rectangle"], completion: done)
        case 1: command("tool.set", params: ["tool": "sketch.rectangle.two_point"], completion: done)
        case 2: developmentSketchTap([0, 0, 0], completion: done)
        case 3: developmentSketchTap([40, 30, 0], completion: done)
        case 4: command("tool.set", params: ["tool": "select"], completion: done)
        case 5, 8: selectEntity(["type": "sketch_curve", "id": index == 5 ? "l1" : "l2"], additive: false, completion: done)
        case 6, 9, 15:
            requestNumeric(action: "begin", dimension: index == 15 ? nil : "length") { [weak self] result in
                guard let self else { return }
                do {
                    let numeric = try result.get()
                    guard let token = numeric.token else { throw BridgeError(code: "sketch_check", message: "Numeric editor returned no token") }
                    self.sketchCheckToken = token; advance()
                } catch { self.failDevelopmentSketch(error) }
            }
        case 7, 10, 16:
            let expression = index == 7 ? "40 mm" : (index == 10 ? "30 mm" : "60 mm")
            requestNumeric(action: "commit", token: sketchCheckToken, expression: expression) { [weak self] result in
                guard let self else { return }
                do {
                    let numeric = try result.get()
                    guard numeric.committed else { throw BridgeError(code: "sketch_check", message: "Numeric dimension did not commit") }
                    self.sketchCheckToken = nil
                    if index == 7 { self.sketchCheckDimension = numeric.workspace.sketch?.constraints.first(where: { $0.dimension && !$0.driven }) }
                    advance()
                } catch { self.failDevelopmentSketch(error) }
            }
        case 11: command("sketch.finish", completion: done)
        case 12: command("sketch.edit", params: ["sketch": "Step 6 rectangle"], completion: done)
        case 13: command("tool.cancel", completion: done)
        case 14:
            guard let dimension = sketchCheckDimension else { failDevelopmentSketch(BridgeError(code: "sketch_check", message: "Width dimension missing")); return }
            selectEntity(["type": "sketch_constraint", "id": dimension.id], additive: false, completion: done)
        case 17: command("edit.undo", completion: done)
        case 18: command("edit.redo", completion: done)
        case 19:
            guard let dimension = sketchCheckDimension else { failDevelopmentSketch(BridgeError(code: "sketch_check", message: "Width dimension missing")); return }
            selectEntity(["type": "sketch_constraint", "id": dimension.id], additive: false, completion: done)
        default:
            let dimensionID = sketchCheckDimension?.id
            engine.async { [weak self, state] in
                do {
                    let data = try state.request(Data("{\"kind\":\"workspace\"}".utf8), lane: .engine)
                    let workspace = try JSONDecoder().decode(WorkspaceEnvelope.self, from: data).result
                    guard let sketch = workspace.sketch, sketch.status.lowercased() == "solved", sketch.profiles.count == 1,
                          let area = sketch.profiles.first?.area_mm2, abs(area - 1800) < 0.001,
                          sketch.constraints.contains(where: { $0.id == dimensionID && $0.expression == "60 mm" }) else {
                        throw BridgeError(code: "sketch_check", message: "Reopened 60 × 30 profile or retained width expression failed")
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.alive, let completion = self.sketchCheckCompletion else { return }
                        self.sketchCheckCompletion = nil
                        self.onWorkspace?(workspace); completion(workspace)
                        NSLog("SolidCraft Step 6 sketch check PASS (real engine; synthetic Pencil input and numeric editor APIs; hardware unverified)")
                    }
                } catch { DispatchQueue.main.async { [weak self] in self?.failDevelopmentSketch(error) } }
            }
        }
    }

    func developmentSketchTap(_ world: [Double], completion: @escaping (Result<Void, BridgeError>) -> Void) {
        display.async { [weak self, state] in
            do {
                let project = try state.request(JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": ["point": world]]), lane: .viewport)
                let p = try JSONDecoder().decode(DevelopmentProjection.self, from: project).result
                let report = try JSONDecoder().decode(DevelopmentViewport.self, from: state.request(Data("{\"kind\":\"snapshot\"}".utf8), lane: .viewport)).result
                guard p.points.count == 2 else { throw BridgeError(code: "sketch_check", message: "Missing viewport projection") }
                for phase in [InputSample.Phase.began, .ended] {
                    var sample = InputSample(source: .pencil, phase: phase, id: 6000,
                        x_points: p.points[0], y_points: p.points[1], x_pixels: p.points[0] * p.scale, y_pixels: p.points[1] * p.scale,
                        scale: p.scale, timestamp: ProcessInfo.processInfo.systemUptime, pressure: nil, altitude: nil,
                        geometry_revision: p.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                    sample.viewport_epoch = report.viewport_epoch; sample.camera_epoch = report.camera_epoch; sample.document_id = report.document_id
                    sample.display_preview = report.preview ?? false
                    let payload = Data("{\"kind\":\"input\",\"event\":".utf8) + (try JSONEncoder().encode(sample)) + Data("}".utf8)
                    _ = try state.request(payload, lane: .viewport)
                }
                self?.engine.async { [weak self, state] in
                    let result = Result { _ = try state.request(Data("{\"kind\":\"tool_work\"}".utf8), lane: .engine) }.mapError(BridgeState.error)
                    DispatchQueue.main.async { [weak self] in guard self?.alive == true else { return }; completion(result) }
                }
            } catch {
                let failure = BridgeState.error(error)
                DispatchQueue.main.async { completion(.failure(failure)) }
            }
        }
    }

    private var workspaceCheckToken: UInt64?
    private var workspaceCheckVolume: Double = 0
    private var workspaceCheckCommittedVolume: Double = 0

    /// Opt-in, software-injected bridge workflow. This exercises real commands,
    /// numeric preview and history; it does not represent UI taps or Pencil hardware.
    func developmentWorkspaceCheck() { developmentWorkspaceStep(0) }

    private func developmentWorkspaceStep(_ index: Int) {
        guard alive else { return }
        let advance: () -> Void = { [weak self] in
            NSLog("SolidCraft Step 5 synthetic workspace check %d", index)
            self?.developmentWorkspaceStep(index + 1)
        }
        let commandDone: (Result<Void, BridgeError>) -> Void = { [weak self] result in
            switch result { case .success: advance(); case .failure(let error): self?.failure(error) }
        }
        switch index {
        case 0, 8, 11:
            selectEntity(["type": "body", "name": "Post"], additive: false, completion: commandDone)
        case 1:
            command("tool.set", params: ["tool": "post_radius"], completion: commandDone)
        case 2, 9, 12:
            engine.async { [weak self, state] in
                let result = Result { () throws -> WorkspaceState in
                    let data = try state.request(Data("{\"kind\":\"workspace\"}".utf8), lane: .engine)
                    return try JSONDecoder().decode(WorkspaceEnvelope.self, from: data).result
                }.mapError(BridgeState.error)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive else { return }
                    do {
                        let workspace = try result.get()
                        let expected = index == 12 ? 12.0 : 7.0
                        guard let radius = workspace.radius, abs(radius.value - expected) < 0.001,
                              workspace.rows.contains(where: { $0.kind == "body" && $0.label == "Post" && $0.selected }) else {
                            throw BridgeError(code: "workspace_check", message: "Browser/inspector selection or history radius mismatch")
                        }
                        self.onWorkspace?(workspace)
                        advance()
                    } catch { self.failure(error) }
                }
            }
        case 3, 13:
            requestNumeric(action: "begin") { [weak self] result in
                guard let self, self.alive else { return }
                do {
                    let numeric = try result.get()
                    guard let token = numeric.token, let volume = numeric.viewport?.volume_mm3,
                          numeric.workspace.can_undo == false else {
                        throw BridgeError(code: "workspace_check", message: "Numeric begin or history isolation failed")
                    }
                    self.workspaceCheckToken = token
                    if index == 3 { self.workspaceCheckVolume = volume }
                    advance()
                } catch { self.failure(error) }
            }
        case 4:
            requestNumeric(action: "preview", token: workspaceCheckToken, expression: "12 +") { [weak self] result in
                switch result {
                case .failure(let error) where error.code == "numeric_validation": advance()
                case .failure(let error): self?.failure(error)
                case .success: self?.failure(BridgeError(code: "workspace_check", message: "Incomplete expression was accepted"))
                }
            }
        case 5, 6, 14, 15:
            let action = index == 6 ? "commit" : (index == 15 ? "cancel" : "preview")
            let expression: String? = index == 15 ? nil : (index == 14 ? "14 mm" : "12 mm")
            requestNumeric(action: action, token: workspaceCheckToken, expression: expression) { [weak self] result in
                guard let self, self.alive else { return }
                do {
                    let numeric = try result.get()
                    if index == 5 || index == 14 {
                        guard numeric.preview, let preview = numeric.viewport?.preview_volume_mm3,
                              let committed = numeric.viewport?.volume_mm3, preview > committed else {
                            throw BridgeError(code: "workspace_check", message: "Real numeric geometry preview did not grow")
                        }
                    }
                    if index == 6 {
                        guard numeric.committed, !numeric.preview, numeric.token == nil,
                              let volume = numeric.viewport?.volume_mm3, volume > self.workspaceCheckVolume,
                              let radius = numeric.viewport?.handle?.radius, abs(radius - 12) < 0.001 else {
                            throw BridgeError(code: "workspace_check", message: "Numeric confirmation did not commit geometry")
                        }
                        self.workspaceCheckCommittedVolume = volume
                    }
                    if index == 15 {
                        guard !numeric.preview, numeric.token == nil,
                              let volume = numeric.viewport?.volume_mm3,
                              abs(volume - self.workspaceCheckCommittedVolume) < 0.001,
                              let radius = numeric.viewport?.handle?.radius, abs(radius - 12) < 0.001 else {
                            throw BridgeError(code: "workspace_check", message: "Cancellation changed committed geometry")
                        }
                    }
                    advance()
                } catch { self.failure(error) }
            }
        case 7: command("edit.undo", completion: commandDone)
        case 10: command("edit.redo", completion: commandDone)
        default:
            workspaceCheckToken = nil
            NSLog("SolidCraft Step 5 workspace check PASS (synthetic bridge input; UI and hardware unverified)")
        }
    }

    /// Step 4 software-injected device workflow. Never describes physical Pencil
    /// verification. It exercises the same typed boundary, real preview and history.
    func developmentInputCheck() {
        let steps: [(String, [String: Any])] = [
            ("view.isometric", [:]), ("tool.set", ["tool": "post_radius"]),
            ("sample.pencil.began", ["id": 2000, "point": [17,4,35]]),
            ("sample.pencil.moved", ["id": 2000, "point": [22,4,35]]),
            ("work.preview", [:]),
            ("sample.finger.began", ["id": 2001, "point": [-10,0,10]]),
            ("sample.finger.began", ["id": 2002, "point": [30,0,10]]),
            ("sample.finger.moved", ["id": 2002, "point": [34,3,10]]),
            ("sample.pencil.moved", ["id": 2000, "point": [30,4,35]]),
            ("check.suspended", [:]),
            ("sample.finger.ended", ["id": 2001, "point": [-10,0,10]]),
            ("sample.finger.ended", ["id": 2002, "point": [34,3,10]]),
            ("sample.pencil.moved", ["id": 2000, "point": [22,4,35]]),
            ("sample.pencil.ended", ["id": 2000, "point": [22,4,35]]),
            ("work.commit", [:]), ("edit.undo", [:]), ("check.undo", [:]),
            ("edit.redo", [:]), ("check.redo", [:]),
            ("sample.pencil.began", ["id": 2000, "point": [22,4,35]]),
            ("sample.pencil.moved", ["id": 2000, "point": [26,4,35]]),
            ("work.preview", [:]), ("input.cancel", [:]), ("check.cancelled", [:])
        ]
        developmentInputStep(steps, index: 0)
    }
    private func developmentInputStep(_ steps: [(String, [String: Any])], index: Int) {
        guard alive else { return }
        guard steps.indices.contains(index) else {
            NSLog("SolidCraft Step 4 input check PASS (synthetic input; hardware unverified)")
            return
        }
        let (command, params) = steps[index]
        engine.async { [weak self, state] in
            do {
                var payload: Data
                if command.hasPrefix("sample.") {
                    let parts = command.split(separator: ".")
                    let project = try state.request(JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": ["point": params["point"] ?? []]]), lane: .engine)
                    let p = try JSONDecoder().decode(DevelopmentProjection.self, from: project).result
                    guard p.points.count == 2 else { throw BridgeError(code: "input_check", message: "missing projection") }
                    let sample = InputSample(source: parts[1] == "pencil" ? .pencil : .finger,
                        phase: parts[2] == "began" ? .began : (parts[2] == "ended" ? .ended : .moved),
                        id: (params["id"] as? UInt64) ?? UInt64(params["id"] as? Int ?? 0),
                        x_points: p.points[0], y_points: p.points[1], x_pixels: p.points[0] * p.scale, y_pixels: p.points[1] * p.scale,
                        scale: p.scale, timestamp: ProcessInfo.processInfo.systemUptime, pressure: nil, altitude: nil,
                        geometry_revision: p.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                    payload = Data("{\"kind\":\"input\",\"event\":".utf8) + (try JSONEncoder().encode(sample)) + Data("}".utf8)
                } else if command.hasPrefix("work.") {
                    payload = Data("{\"kind\":\"tool_work\"}".utf8)
                } else if command.hasPrefix("check.") {
                    // Snapshot on the viewport lane is read-only, including during edits.
                    payload = Data("{\"kind\":\"snapshot\"}".utf8)
                } else {
                    payload = try JSONSerialization.data(withJSONObject: ["kind": "command", "command": command, "params": params])
                }
                let lane: BridgeState.Lane = command.hasPrefix("check.") ? .viewport : .engine
                // Checks use the display queue so the viewport response lane remains serial.
                let reply: Data
                if lane == .viewport { reply = try self?.display.sync { try state.request(payload, lane: .viewport) } ?? Data() }
                else { reply = try state.request(payload, lane: .engine) }
                if command.hasPrefix("check.") || command.hasPrefix("work.") {
                    let envelope = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
                    let result = envelope?["result"] as? [String: Any] ?? [:]
                    let report = (result["viewport"] as? [String: Any]) ?? result
                    let input = report["input"] as? [String: Any] ?? [:]
                    let handle = report["handle"] as? [String: Any] ?? [:]
                    let radius = handle["radius"] as? Double ?? 0
                    let volume = report["volume_mm3"] as? Double ?? 0
                    let preview = report["preview_volume_mm3"] as? Double
                    var valid = true
                    if command == "work.preview" { valid = preview.map { $0 > volume } ?? false }
                    if command == "work.commit" { valid = result["committed"] as? Bool == true && abs(radius - 12) < 0.001 }
                    if command == "check.suspended" { valid = input["edit"] as? String == "suspended" && abs((input["radius"] as? Double ?? 0) - 12) < 0.001 }
                    if command == "check.undo" { valid = abs(radius - 7) < 0.001 }
                    if command == "check.redo" || command == "check.cancelled" { valid = abs(radius - 12) < 0.001 && preview == nil }
                    guard valid else { throw BridgeError(code: "input_check", message: command + " assertion failed") }
                    NSLog("SolidCraft Step 4 %@: radius=%.6f committed=%.6f mm3 preview=%@", command, radius, volume, String(describing: preview))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive else { return }
                    self.redraw()
                    NSLog("SolidCraft Step 4 check %d: %@", index, command)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.developmentInputStep(steps, index: index + 1) }
                }
            } catch { self?.failure(error) }
        }
    }

    /// Opt-in repeatable device smoke workflow. Samples are synthetic: this verifies the
    /// native boundary and renderer, never actual finger/Pencil hardware or hover support.
    func developmentCheck() {
        let steps: [(String, [String: Any])] = [
            ("view.navigate", ["motion": "orbit", "delta": [45, 20]]),
            ("view.navigate", ["motion": "pan", "delta": [24, 12], "viewport": [800, 600]]),
            ("view.navigate", ["motion": "zoom", "factor": 0.8]),
            ("view.fit", [:]),
            ("view.front", [:]), ("view.back", [:]), ("view.left", [:]), ("view.right", [:]),
            ("view.bottom", [:]), ("view.isometric", [:]), ("view.top", [:]),
            ("tap.body", ["point": [-8, 0, 10]]), ("tap.face", ["point": [-8, 0, 10]]),
            ("tap.edge", ["point": [0, -15, 10]]), ("tap.vertex", ["point": [-20, -15, 10]]),
            ("select.multiple", ["enabled": true]), ("tap.face", ["point": [-8, 0, 10]]),
            ("select.clear", [:]), ("view.perspective", ["enabled": true]),
            ("view.isometric", [:]),
            ("timeline.edit", ["feature": "Viewport post", "set": ["height": "40"]]),
            ("edit.undo", [:]), ("edit.redo", [:])
        ]
        developmentStep(steps, index: 0)
    }

    private func developmentStep(_ steps: [(String, [String: Any])], index: Int) {
        guard alive else { return }
        guard steps.indices.contains(index) else {
            NSLog("SolidCraft Step 3 development check complete (synthetic input)")
            return
        }
        let (command, params) = steps[index]
        let isTap = command.hasPrefix("tap.")
        let isDisplay = isTap || command.hasPrefix("view.") || command.hasPrefix("select.") || command.hasPrefix("tool.") || command == "input.cancel"
        let queue = isDisplay ? display : engine
        queue.async { [weak self, state] in
            do {
                if isTap {
                    let filter = String(command.dropFirst(4))
                    if ProcessInfo.processInfo.arguments.contains("--auto-face-extrude-check") {
                        _ = try state.request(Data("{\"kind\":\"command\",\"command\":\"select.clear\",\"params\":{}}".utf8), lane: .viewport)
                    }
                    _ = try state.request(JSONSerialization.data(withJSONObject: ["kind": "command", "command": "select.filter", "params": ["filter": filter]]), lane: .viewport)
                    let project = try state.request(JSONSerialization.data(withJSONObject: ["kind": "command", "command": "view.project", "params": params]), lane: .viewport)
                    let projected = try JSONDecoder().decode(DevelopmentProjection.self, from: project).result
                    let p = projected.points
                    guard p.count == 2 else { throw BridgeError(code: "projection", message: "expected two coordinates") }
                    for phase in [InputSample.Phase.began, .ended] {
                        let sample = InputSample(source: .pencil, phase: phase, id: 1000,
                            x_points: p[0], y_points: p[1], x_pixels: p[0] * projected.scale, y_pixels: p[1] * projected.scale,
                            scale: projected.scale, timestamp: ProcessInfo.processInfo.systemUptime, pressure: nil, altitude: nil,
                            geometry_revision: projected.geometry_revision, consumed: false, shift: false, button: 0, scroll: 0)
                        let event = try JSONEncoder().encode(sample)
                        let reply = try state.request(Data("{\"kind\":\"input\",\"event\":".utf8) + event + Data("}".utf8), lane: .viewport)
                        if phase == .ended {
                            let report = try JSONDecoder().decode(DevelopmentPick.self, from: reply).result
                            guard report.selection.last?.type == filter else {
                                throw BridgeError(code: "development_pick", message: "expected " + filter)
                            }
                            NSLog("SolidCraft Step 3 synthetic pick: %@", report.readout)
                        }
                    }
                } else {
                    _ = try state.request(JSONSerialization.data(withJSONObject: ["kind": "command", "command": command, "params": params]), lane: isDisplay ? .viewport : .engine)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.alive else { return }
                    NSLog("SolidCraft Step 3 check %d: %@", index, command)
                    self.redraw()
                    if index == 12, ProcessInfo.processInfo.arguments.contains("--viewport-check-hold-face") { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.developmentStep(steps, index: index + 1) }
                }
            } catch { self?.failure(error) }
        }
    }
    private struct DevelopmentPick: Decodable { let result: BridgeState.ViewportReport }
    private struct DevelopmentProjection: Decodable {
        struct Point: Decodable { let points: [Double]; let scale: Double; let geometry_revision: UInt64 }
        let result: Point
    }
    private struct DevelopmentViewport: Decodable { let result: BridgeState.ViewportReport }
    #endif

    private func failure(_ error: Error) {
        let failure = BridgeState.error(error)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.alive else { return }
            self.onFailure?(failure)
        }
    }

    deinit {
        guard alive else { return } // stop() already scheduled destruction on both queues.
        do { try lifecycle.suspend { try state.suspend() } }
        catch { NSLog("%@", BridgeState.error(error).description) }
        engine.async { [state, lifecycle, display] in display.async { lifecycle.exclusive { state.close() } } }
    }
}

private final class LifecycleGate {
    private let lock = NSLock()
    private var active = false
    private var generation: UInt64 = 0
    var ticket: UInt64? { lock.lock(); defer { lock.unlock() }; return active ? generation : nil }

    func activate() { lock.lock(); active = true; generation &+= 1; lock.unlock() }
    func suspend(_ operation: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        active = false; generation &+= 1
        try operation()
    }
    func rendering<T>(ticket: UInt64, _ operation: () throws -> T) rethrows -> T? {
        lock.lock(); defer { lock.unlock() }
        guard active, ticket == generation else { return nil }
        return try operation()
    }
    func exclusive(_ operation: () -> Void) { lock.lock(); defer { lock.unlock() }; operation() }
    func accepts(_ ticket: UInt64) -> Bool { lock.lock(); defer { lock.unlock() }; return active && ticket == generation }
}

private final class BridgeState {
    var onManagedSave: ((URL) -> Void)?
    enum Lane { case engine, viewport, surface }
    private let handle: UInt64 = sc_session_create()
    private var layer: CAMetalLayer? // display queue, or lifecycle lock during suspension
    private var width: UInt32 = 0
    private var height: UInt32 = 0
    private var closed = false
    private var attached = false

    func present(layer: CAMetalLayer, width: UInt32, height: UInt32) throws {
        if !attached || self.layer !== layer {
            try check(sc_surface_attach(handle, Unmanaged.passUnretained(layer).toOpaque(), width, height), lane: .surface)
            self.layer = layer; attached = true
        } else if self.width != width || self.height != height {
            try check(sc_surface_resize(handle, width, height), lane: .surface)
        }
        self.width = width; self.height = height
    }

    func redraw() throws -> FrameReport? {
        guard handle != 0, let layer else { return nil }
        if !attached { try present(layer: layer, width: width, height: height) }
        do {
            try check(sc_surface_draw(handle), lane: .surface)
            return try JSONDecoder().decode(Envelope<FrameReport>.self, from: response(.surface)).result
        } catch { attached = false; throw error }
    }
    func suspend() throws {
        guard handle != 0 else { return }
        try check(sc_surface_suspend(handle), lane: .surface)
        attached = false
    }
    func close() {
        guard !closed else { return }
        closed = true
        _ = sc_surface_suspend(handle)
        _ = sc_session_destroy(handle)
        layer = nil; attached = false
    }
    func request(_ data: Data, lane: Lane) throws -> Data {
        guard handle != 0 else { throw BridgeError(code: "session_create", message: "handle=0") }
        let status = data.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            return lane == .engine ? sc_request(handle, bytes.baseAddress, bytes.count) : sc_view_request(handle, bytes.baseAddress, bytes.count)
        }
        try check(status, lane: lane)
        return try response(lane)
    }
    private func check(_ status: Int32, lane: Lane) throws {
        guard status != 0 else { return }
        if let data = try? response(lane), let envelope = try? JSONDecoder().decode(Envelope<Empty>.self, from: data), let error = envelope.error {
            throw BridgeError(code: error.code, message: error.message)
        }
        throw BridgeError(code: "bridge", message: "status=\(status)")
    }
    private func response(_ lane: Lane) throws -> Data {
        let count: Int
        switch lane {
        case .engine: count = sc_response_len(handle)
        case .viewport: count = sc_view_response_len(handle)
        case .surface: count = sc_surface_response_len(handle)
        }
        guard count > 0, count <= 4_194_304 else { throw BridgeError(code: "response_size", message: "bytes=\(count)") }
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> Int32 in
            let bytes = buffer.bindMemory(to: UInt8.self)
            switch lane {
            case .engine: return sc_response_copy(handle, bytes.baseAddress, bytes.count)
            case .viewport: return sc_view_response_copy(handle, bytes.baseAddress, bytes.count)
            case .surface: return sc_surface_response_copy(handle, bytes.baseAddress, bytes.count)
            }
        }
        guard status == 0 else { throw BridgeError(code: "response_copy", message: "status=\(status)") }
        return data
    }
    static func error(_ error: Error) -> BridgeError { (error as? BridgeError) ?? BridgeError(code: "native", message: error.localizedDescription) }
    private struct Empty: Decodable {}
    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable { let code: String; let message: String }
        let ok: Bool
        let error: Failure?
        let result: T?
    }
    struct FrameReport: Decodable {
        let presented: Bool?
        let geometry_revision: UInt64?
        let viewport: ViewportReport?
    }
    struct ViewportReport: Decodable {
        typealias Entity = WorkspaceEntity
        struct Input: Decodable {
            let tool: String
            let edit: String?
            let sketch: SketchInputPresentation?
            let dismissed_model_token: UInt64?
            let requested_model_apply: [UInt64]?
            let requested_body_move: BodyMoveRequest?
        }
        let input: Input?
        let annotations: [SketchAnnotationPresentation]?
        let constraint_indicators: [SketchConstraintIndicator]?
        let reference_labels: [ReferenceLabelPresentation]?
        let origin: ViewControlsPresentation.Origin?
        let grid: ViewControlsPresentation.Grid?
        let planar: Bool?
        let camera: ViewControlsPresentation.Camera?
        var viewPresentation: ViewControlsPresentation? {
            guard let origin, let grid, let planar, let camera else { return nil }
            return ViewControlsPresentation(origin: origin, grid: grid, planar: planar, camera: camera)
        }
        let model_value: ModelValuePresentation?
        let model_token: UInt64?
        let model_handle_held: Bool?
        let move_handles: [String: [Double]]?
        let selection: [Entity]
        let hover: Entity?
        let geometry_revision: UInt64?
        let updating: Bool
        struct Metrics: Decodable { let width_points: Double; let height_points: Double; let scale: Double }
        let metrics: Metrics?
        let preview: Bool?
        let preview_stale: Bool?
        let camera_epoch: UInt64?
        let viewport_epoch: UInt64?
        let document_id: String?
        var readout: String {
            let picks = selection.isEmpty ? NativeText.value("ui.ipados.no_selection") : selection.prefix(4).map(\.readout).joined(separator: " | ")
            let preselect = hover.map { " · \(NativeText.value("ui.ipados.hover")): \($0.readout)" } ?? ""
            return "r\(geometry_revision ?? 0) · \(picks)\(preselect)" + (updating ? " · \(NativeText.value("ui.ipados.updating"))" : "")
        }
    }
}

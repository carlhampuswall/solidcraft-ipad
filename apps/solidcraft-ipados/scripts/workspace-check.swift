import CoreGraphics
import Foundation

@main
struct WorkspaceChecks {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: "WorkspaceChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    private static func checkLaunchEnvironment() throws {
        try require(NativeEnvironment.current.preferences === UserDefaults.standard &&
                    NativeEnvironment.current.diagnosticDirectory == nil, "normal launches lost the application domain")
        let suite = "SolidCraft-Environment-Check-" + UUID().uuidString
        let firstCheck = NativeEnvironment.diagnostic(suite: suite)
        let checkLibrary = try ProjectLibrary.applicationLibrary(in: firstCheck)
        let firstRoot = try firstCheck.supportDirectory()
        defer { try? FileManager.default.removeItem(at: firstRoot) }
        guard let settings = firstCheck.preferences else { throw ProjectLibrary.failure("missing_test_suite") }
        defer { settings.removePersistentDomain(forName: suite) }
        let key = suite + ".selection"
        settings.set("diagnostic selection", forKey: key)
        let scratch = try checkLibrary.reserve(name: "Disposable")
        try Data("isolated".utf8).write(to: scratch.file)
        try Data("working".utf8).write(to: scratch.recoveryFile)
        let legacy = checkLibrary.root.deletingLastPathComponent().appendingPathComponent("Modelling.solidcraft")
        try Data("legacy".utf8).write(to: legacy)
        try require(UserDefaults.standard.object(forKey: key) == nil && checkLibrary.root == firstRoot.appendingPathComponent("SolidCraft/Projects", isDirectory: true),
                    "diagnostics escaped their preference or storage domain")
        guard let icon = ProjectLibraryIcon.emoji("🚗") else { throw ProjectLibrary.failure("missing_emoji_fixture") }
        let unavailablePreferences = ProjectIconPreferences(defaults: nil)
        unavailablePreferences.toggleFavorite(icon)
        try require(unavailablePreferences.favorites.isEmpty, "missing diagnostic defaults fell through to user preferences")
        let restarted = NativeEnvironment.diagnostic(suite: suite)
        let restartedLibrary = try ProjectLibrary.applicationLibrary(in: restarted)
        let restartedRoot = try restarted.supportDirectory()
        defer { try? FileManager.default.removeItem(at: restartedRoot) }
        let restoredProjects = try restartedLibrary.projects()
        try require(restarted.preferences?.object(forKey: key) == nil && restartedRoot != firstRoot && restoredProjects.isEmpty &&
                    !FileManager.default.fileExists(atPath: restartedLibrary.root.deletingLastPathComponent().appendingPathComponent("Modelling.solidcraft").path),
                    "a restarted diagnostic restored preferences, project recovery or a legacy file from a previous run")
    }

    private static func checkProjectDrive() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("SolidCraft-Drive-Check-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let folder = root.appendingPathComponent("Files", isDirectory: true)
        let library = ProjectLibrary(root: root.appendingPathComponent("Projects", isDirectory: true))
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try library.reserve(name: "Drive Design")
        let destination = folder.appendingPathComponent("Drive Design.solidcraft")
        let recovery = Data("local recovery".utf8)
        let original = Data("original".utf8)
        let edited = Data("new edit".utf8)
        let latest = Data("next one".utf8)
        let external = Data("external".utf8)
        try original.write(to: project.file)
        try recovery.write(to: project.recoveryFile)
        let sync = ProjectDriveSync(projectFile: project.file)
        try sync.publish(project.file)
        try require(!sync.isEnabled && !files.fileExists(atPath: destination.path), "local project was published before opt-in")

        try external.write(to: destination)
        do {
            try sync.enable(project, in: folder)
            throw ProjectLibrary.failure("accepted_drive_collision")
        } catch {
            try require(error.localizedDescription == "ui.ipados.projects.drive_name_in_use", "an existing file should block opt-in")
        }
        let collisionBytes = try Data(contentsOf: destination)
        try require(!sync.isEnabled && collisionBytes == external, "opt-in changed an existing Files document")
        try files.removeItem(at: destination)

        try sync.enable(project, in: folder)
        let first = try Data(contentsOf: destination)
        let linkFile = project.file.deletingLastPathComponent().appendingPathComponent(".drive-sync.json")
        let firstLink = try Data(contentsOf: linkFile)
        try require(sync.isEnabled && first == original, "opt-in did not publish the saved design")
        let renamed = try library.rename(project, to: "Renamed Locally")
        try edited.write(to: renamed.file, options: .atomic)
        let reopened = ProjectDriveSync(projectFile: renamed.file)
        try reopened.publish(renamed.file)
        let second = try Data(contentsOf: destination)
        let working = try Data(contentsOf: renamed.recoveryFile)
        try require(second == edited && working == recovery, "a save after rename did not update only the same synced file")

        // Recreate the state after Files accepted the update and the app quit
        // before recording completion locally.
        let secondLink = try Data(contentsOf: linkFile)
        guard var interrupted = try JSONSerialization.jsonObject(with: firstLink) as? [String: Any],
              let secondState = try JSONSerialization.jsonObject(with: secondLink) as? [String: Any],
              let publishedRevision = secondState["published"] else {
            throw ProjectLibrary.failure("missing_drive_receipt")
        }
        interrupted["publishing"] = publishedRevision
        try JSONSerialization.data(withJSONObject: interrupted).write(to: linkFile, options: .atomic)
        try latest.write(to: renamed.file, options: .atomic)
        try ProjectDriveSync(projectFile: renamed.file).publish(renamed.file)
        let resumed = try Data(contentsOf: destination)
        try require(resumed == latest, "publication did not recover an interrupted update")

        try external.write(to: destination, options: .atomic)
        do {
            try reopened.publish(renamed.file)
            throw ProjectLibrary.failure("accepted_drive_conflict")
        } catch {
            try require(error.localizedDescription == "ui.ipados.projects.drive_conflict", "same-size remote edits should block publication")
        }
        let remoteConflict = try Data(contentsOf: destination)
        let localConflict = try Data(contentsOf: renamed.file)
        try require(remoteConflict == external && localConflict == latest, "publication overwrote a conflicting version")

        try files.removeItem(at: destination)
        do {
            try reopened.publish(renamed.file)
            throw ProjectLibrary.failure("accepted_drive_deletion")
        } catch {
            try require(error.localizedDescription == "ui.ipados.projects.drive_conflict", "a removed cloud file should stay removed")
        }
        try require(!files.fileExists(atPath: destination.path), "publication recreated a removed cloud file")

        try edited.write(to: destination)
        try reopened.disable()
        try original.write(to: renamed.file, options: .atomic)
        try reopened.publish(renamed.file)
        let last = try Data(contentsOf: destination)
        try require(!reopened.isEnabled && last == edited, "disabling publication modified the iCloud Drive file")
    }

    static func main() throws {
        try checkLaunchEnvironment()
        try checkProjectDrive()
        try require(NativeText.catalogueIDs(for: "zh-Hant-TW").first == "zh-TW" &&
                    NativeText.catalogueIDs(for: "zh-HK").first == "zh-TW" &&
                    NativeText.catalogueIDs(for: "zh-Hans-TW") == ["zh"],
                    "Chinese locale matching lost the preferred script")
        try require(NativeText.catalogueIDs(for: "en_GB") == ["en-GB", "en"] &&
                    NativeText.catalogueIDs(for: "sv-SE") == ["sv-SE", "sv"],
                    "regional catalogues must fall back to their base language")
        try require(ToolLabels.restored(nil) && ToolLabels.restored(true) && !ToolLabels.restored(false),
                    "tool labels lost their visible default or saved icon-only setting")
        for height in [CGFloat(32), 44, 52, 80] {
            for width in [height, 164, 220] {
                let button = CGRect(x: 0, y: 0, width: width, height: height)
                for surface in [button, CGRect(x: 0, y: (height - 44) / 2, width: 44, height: 44),
                                CGRect(x: width - 44, y: (height - 44) / 2, width: 44, height: 44)] {
                    guard let mark = MenuDisclosureLayout.frame(in: surface, clippedTo: button) else {
                        try require(false, "visible menu button lost its disclosure triangle"); continue
                    }
                    let visible = surface.intersection(button)
                    let radius = min(visible.width, visible.height) / 2
                    let center = CGPoint(x: visible.maxX - radius, y: visible.maxY - radius)
                    try require(button.contains(mark) && visible.contains(mark), "disclosure triangle escaped its button or mirrored icon surface")
                    for vertex in [CGPoint(x: mark.minX, y: mark.maxY), CGPoint(x: mark.maxX, y: mark.minY),
                                   CGPoint(x: mark.maxX, y: mark.maxY)] {
                        try require(hypot(vertex.x - center.x, vertex.y - center.y) < radius,
                                    "disclosure triangle crossed the rounded corner")
                    }
                }
            }
        }
        for surface in [CGRect.zero, CGRect(x: 50, y: 50, width: 44, height: 44), CGRect(x: 0, y: 0, width: 4, height: 4)] {
            try require(MenuDisclosureLayout.frame(in: surface, clippedTo: CGRect(x: 0, y: 0, width: 44, height: 44)) == nil,
                        "a collapsed or detached menu button drew a triangle outside its surface")
        }
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 834, height: 1140), CGSize(width: 390, height: 700)] {
            for largeText in [false, true] {
                for right in [false, true] {
                    for browser in [false, true] {
                        let labelled = WorkspaceLayout.resolve(size: size, browser: browser, inspector: false,
                            railRight: right, largeText: largeText, minimumHeaderHeight: 112,
                            historyToggleWidth: 150, viewButtonSize: CGSize(width: 130, height: 52),
                            toolLabels: true, historyActionsWidth: 220)
                        try require(labelled.canvas == CGRect(origin: .zero, size: size), "labels rebased the floating Metal view")
                        try require(labelled.rail.width == ToolLabels.railWidth(enabled: true, largeText: largeText),
                                    "tool captions were squeezed into the icon column")
                        for bar in [labelled.rail, labelled.navigation] where bar.height > 0 {
                            try require(!bar.intersects(labelled.topBar) && !bar.intersects(labelled.history),
                                        "labelled tools overlap the header or undo controls")
                        }
                        try require(!labelled.history.intersects(labelled.featureHistory), "undo labels overlap History")
                        let icons = WorkspaceLayout.resolve(size: size, browser: browser, inspector: false,
                            railRight: right, largeText: largeText, toolLabels: false)
                        try require(icons.rail.width == (largeText ? 56 : 52), "hiding labels did not restore compact rails")
                    }
                }
            }
        }
        let quickDefaults = ["select", "line", "circle", "modify"]
        for family in SketchToolFamily.allCases {
            try require(family.tools.first == family.defaultTool && family.tools.count == family.icons.count,
                        "a sketch family lost its default tool or choice icons")
            try require(SketchToolFamily.forButton(family.defaultTool) == family && !family.contains("select") && !family.contains(nil),
                        "the first press cannot start a sketch family's default tool")
            for tool in family.tools {
                try require(family.contains(tool), "an active sketch variant cannot reopen its family choices")
            }
        }
        try require(SketchToolFamily.line.contains("sketch.arc.three_point") &&
                    SketchToolFamily.line.contains("sketch.spline.fit_point") &&
                    !SketchToolFamily.rectangle.contains("sketch.line"),
                    "arc/spline choices escaped Line or activated Rectangle")
        let sketchBar = ["select", "sketch.point", "sketch.line", "sketch.rectangle.two_point", "sketch.circle.center",
                         "sketch.offset", "sketch.fillet", "sketch.trim", "sketch.delete", "sketch.tools", "tools.more"]
        try require(ToolGrouping.ordered(sketchBar, enabled: true) == sketchBar &&
                    Set(sketchBar.dropFirst().dropLast().map(ToolGrouping.family)) == ["sketch"],
                    "Point or the sketch menu escaped the shared sketch background")
        let customizedBar = ["select", "modelling", "assembly", "solid.fillet", "joint.create", "sketch.create", "tools.more"]
        try require(ToolGrouping.ordered(customizedBar, enabled: true) ==
                    ["select", "modelling", "solid.fillet", "sketch.create", "assembly", "joint.create", "tools.more"],
                    "pinned modelling and assembly tools did not join their families in saved relative order")
        try require(ToolGrouping.ordered(customizedBar, enabled: false) == customizedBar,
                    "an ungrouped tool stack changed the saved placement")
        let navigationBar = ["navigation.home", "navigation.projection", "navigation.inspector", "navigation.constraints",
                             "navigation.dimensions", "navigation.construction", "view.front", "navigation.more"]
        try require(ToolGrouping.ordered(navigationBar, enabled: true) ==
                    ["navigation.home", "navigation.projection", "view.front", "navigation.inspector", "navigation.constraints",
                     "navigation.dimensions", "navigation.construction", "navigation.more"],
                    "view shortcuts did not join the view group or Properties/More lost their separate backgrounds")
        for standalone in ["select", "tools.more", "navigation.more", "navigation.inspector", "tool.cancel"] {
            try require(!["sketch", "view", "modelling", "assembly", "sketch-settings"].contains(ToolGrouping.family(standalone)),
                        "a workspace-wide or completion action joined a tool family")
        }
        try require(ToolGrouping.family("edit.undo") == ToolGrouping.family("edit.redo"),
                    "Undo and Redo lost their shared history background")
        var quick = QuickAccessLayout(defaults: quickDefaults)
        try require(quick.order == quickDefaults, "quick access changed the initial tools")
        quick.remove("line")
        try require(quick.overflow(from: ["line", "circle", "extend", "line"]) == ["line", "extend"],
                    "quick access and overflow contain duplicate tools or lose a removed tool")
        quick.add("extend"); quick.add("extend")
        quick.move("extend", beside: "select", after: false)
        try require(quick.order == ["extend", "select", "circle", "modify"], "quick access cannot add/reorder a deeper tool")
        quick.move("select", beside: "modify", after: true)
        try require(quick.order == ["extend", "circle", "modify", "select"], "dragging down loses hidden mode tools")
        let unchangedQuick = quick
        quick.move("missing", beside: "select", after: false)
        quick.move("select", beside: "missing", after: false)
        quick.move("select", beside: "select", after: true)
        try require(quick == unchangedQuick, "invalid drag changed quick access")
        let restoredQuick = QuickAccessLayout(defaults: quickDefaults, saved: quick.saved)
        try require(restoredQuick == quick && !restoredQuick.contains("line"), "relaunch lost order or restored a removed tool")
        let upgradedQuick = QuickAccessLayout(defaults: quickDefaults + ["fillet"], saved: quick.saved)
        try require(upgradedQuick.order == quick.order + ["fillet"] && !upgradedQuick.contains("line"),
                    "new default tool erased a customization")
        for id in quick.order { quick.remove(id) }
        try require(QuickAccessLayout(defaults: quickDefaults, saved: quick.saved).order.isEmpty,
                    "removing every quick tool did not persist")
        try require(QuickAccessLayout(defaults: quickDefaults, saved: Data("bad".utf8)).order == quickDefaults,
                    "malformed quick-access preferences did not recover defaults")
        let duplicateQuick = Data(#"{"order":["select","select","","circle"],"knownDefaults":["select","line","circle","modify"]}"#.utf8)
        try require(QuickAccessLayout(defaults: quickDefaults, saved: duplicateQuick).order == ["select", "circle"],
                    "saved quick access accepted empty or duplicate identities")
        let groupedCommands: Set<String> = ["joint.create", "solid.fillet", "solid.pattern.circular", "solid.extrude", "parameters.add", "sketch.trim", "sketch.project"]
        let menuDefaults = ["select", "assembly", "modify", "pattern", "modelling"]
        let menuCatalog = menuDefaults + groupedCommands.sorted() + ["post_radius", "joint.create"]
        var menuLayout = QuickAccessLayout(defaults: menuDefaults)
        try require(menuLayout.overflow(from: menuCatalog, excluding: groupedCommands) == ["post_radius"],
                    "Tools repeated commands already reachable in category menus")
        menuLayout.remove("assembly"); menuLayout.remove("modify"); menuLayout.remove("select")
        try require(menuLayout.overflow(from: menuCatalog, excluding: groupedCommands) == ["select", "assembly", "modify", "post_radius"],
                    "removing a category lost its overflow menu or repeated its child commands")
        menuLayout.add("joint.create")
        try require(!menuLayout.overflow(from: menuCatalog, excluding: groupedCommands).contains("joint.create"),
                    "pinning a category command duplicated it in Tools")
        menuLayout.remove("joint.create")
        let restoredMenus = QuickAccessLayout(defaults: menuDefaults, saved: menuLayout.saved)
        try require(restoredMenus.overflow(from: menuCatalog, excluding: groupedCommands) == menuLayout.overflow(from: menuCatalog, excluding: groupedCommands),
                    "relaunch restored duplicate category commands in Tools")
        try require(HistoryFeatureEmphasis.enabled(nil) && HistoryFeatureEmphasis.enabled(true) && !HistoryFeatureEmphasis.enabled(false),
                    "history selection preference lost its default or saved value")
        try require(HistoryFeatureEmphasis.resolve(selected: true, editing: false, enabled: true) == .selection &&
                    HistoryFeatureEmphasis.resolve(selected: true, editing: true, enabled: true) == .editing &&
                    HistoryFeatureEmphasis.resolve(selected: false, editing: true, enabled: true) == .editing &&
                    HistoryFeatureEmphasis.resolve(selected: false, editing: false, enabled: true) == .none,
                    "selection, deselection or input picking replaced the feature editor's history state")
        try require(HistoryFeatureEmphasis.resolve(selected: true, editing: false, enabled: false) == .editing &&
                    HistoryFeatureEmphasis.resolve(selected: false, editing: true, enabled: false) == .none,
                    "disabling history selection did not restore the previous direct-feature state")
        try require(ModellingFormPresentation.rollbackEditing(nil) && ModellingFormPresentation.rollbackEditing(true) &&
                    !ModellingFormPresentation.rollbackEditing(false), "feature rollback lost its default or legacy preference")
        let sketchEdit = ModellingFormPresentation.sketchEditParameters(["sketch": UInt64(7)], rollback: true)
        try require(sketchEdit["sketch"] as? UInt64 == 7 && sketchEdit["restore_marker"] is NSNull,
                    "sketch editing did not request temporary rollback and restoration to the latest feature")
        try require(ModellingFormPresentation.sketchEditParameters(["sketch": UInt64(7)], rollback: false)["restore_marker"] == nil,
                    "legacy sketch editing moved the history marker")
        try require(BrowserSwipeActions.leading(available: true, rename: true, folder: true, item: true) == [.rename, .newFolder, .moveToFolder],
                    "body/sketch swipes lost rename, grouping or existing-folder movement")
        try require(BrowserSwipeActions.leading(available: true, rename: false, folder: true, item: false) == [.newFolder],
                    "built-in folders offered rename or item movement")
        try require(BrowserSwipeActions.leading(available: true, rename: true, folder: false, item: false) == [.rename],
                    "an ungroupable row offered folder actions")
        try require(BrowserSwipeActions.leading(available: false, rename: true, folder: true, item: true).isEmpty &&
                    BrowserSwipeActions.trailing(available: false, target: .body("Post")).isEmpty,
                    "a competing edit still exposed swipe actions")
        func deletion(_ kind: String, type: String? = nil, name: String? = nil, feature: UInt64? = nil, path: [UInt64]? = nil,
                      component: UInt64? = nil, joint: UInt64? = nil, group: UInt64? = nil) -> BrowserDeleteTarget? {
            BrowserDeleteTarget.resolve(kind: kind, entityType: type, name: name, feature: feature, path: path, component: component, joint: joint, group: group)
        }
        try require(deletion("body", type: "body", name: "Post") == .body("Post") &&
                    deletion("sketch", type: "feature", feature: 7) == .feature(7) &&
                    deletion("feature", type: "feature", feature: 9) == .feature(9) &&
                    deletion("occurrence", type: "occurrence", path: [3, 8]) == .occurrence([3, 8]) &&
                    deletion("component", component: 4) == .component(4) && deletion("joint", joint: 6) == .joint(6) &&
                    deletion("folder", group: 5) == .folder(5), "swipe deletion lost a supported row identity")
        for target in [deletion("component", component: 0), deletion("folder"), deletion("body", type: "face", name: "Post"),
                       deletion("occurrence", type: "occurrence", path: []), deletion("origin", type: "feature", feature: 7), deletion("sketch")] {
            try require(target == nil && BrowserSwipeActions.trailing(available: true, target: target).isEmpty,
                        "the document root, origin, built-in folder or incomplete row offered Delete")
        }
        try require(BrowserDeleteTarget.body("Post").parameters == ["items": .array([.object(["type": .string("body"), "name": .string("Post")])])],
                    "body deletion depended on the unrelated current selection")
        try require(BrowserDeleteTarget.feature(7).parameters == ["items": .array([.object(["type": .string("feature"), "id": .unsignedInteger(7)])])],
                    "sketch deletion lost its exact feature identity")
        try require(BrowserDeleteTarget.occurrence([3, 8]).parameters == ["items": .array([.object(["type": .string("occurrence"), "path": .array([.unsignedInteger(3), .unsignedInteger(8)])])])],
                    "nested occurrence deletion lost its complete placement path")
        try require(BrowserDeleteTarget.component(4).parameters == ["components": .array([.unsignedInteger(4)])] &&
                    BrowserDeleteTarget.joint(6).parameters == ["joints": .array([.unsignedInteger(6)])], "assembly deletion lost its command targets")
        try require(BrowserDeleteTarget.folder(5).command == "browser.ungroup" && BrowserDeleteTarget.folder(5).parameters == ["group": .unsignedInteger(5)] &&
                    BrowserDeleteTarget.body("Post").command == "selection.delete", "removing a folder would delete its contents")
        try require(!SketchHeaderAction.immediateEditing(nil) && !SketchHeaderAction.immediateEditing(false) &&
                    SketchHeaderAction.immediateEditing(true), "sketch selection lost explicit editing or its legacy preference")
        try require(SketchHeaderAction.resolve(inSketch: false, selection: [7], sketches: [7, 8], available: true) == .edit(7),
                    "selecting a sketch did not offer Edit sketch")
        try require(SketchHeaderAction.resolve(inSketch: false, selection: [8], sketches: [7, 8], available: true) == .edit(8),
                    "Edit sketch retained the previously selected sketch")
        for selection: [UInt64?] in [[], [nil], [9], [7, 8], [7, nil]] {
            try require(SketchHeaderAction.resolve(inSketch: false, selection: selection, sketches: [7, 8], available: true) == nil,
                        "an empty, mixed, multiple or non-sketch selection offered Edit sketch")
        }
        try require(SketchHeaderAction.resolve(inSketch: false, selection: [7], sketches: [], available: true) == nil,
                    "a deleted sketch or replacement document left Edit sketch available")
        try require(SketchHeaderAction.resolve(inSketch: true, selection: [nil], sketches: [], available: true) == .finish,
                    "active sketch geometry selection replaced Finish sketch")
        for inSketch in [false, true] {
            try require(SketchHeaderAction.resolve(inSketch: inSketch, selection: [7], sketches: [7], available: false) == nil,
                        "a competing edit or plane chooser exposed the sketch header action")
        }
        let projection = try JSONDecoder().decode(ProjectionPickPresentation.self, from: Data(#"{"document_id":"document","geometry_revision":12,"sketch":8,"source":7,"name":"Source","selected":["c1","p2"],"filter":"auto","source_count":2}"#.utf8))
        let projectionParams = projection.parameters(construction: true, linked: false)
        try require(projectionParams?["source"] as? UInt64 == 7 && projectionParams?["sketch"] as? UInt64 == 8 &&
                    projectionParams?["entities"] as? [String] == ["c1", "p2"] && projectionParams?["linked"] as? Bool == false &&
                    projectionParams?["construction"] as? Bool == true && projectionParams?["all"] as? Bool == false,
                    "visual reference picks lost their source, points, options or context")
        let edgeTemplate = "Edge length: {length} mm"
        let edgeLocale = Locale(identifier: "en_US")
        try require(EdgeLengthReadout.restored(nil) && EdgeLengthReadout.restored(true) && !EdgeLengthReadout.restored(false),
                    "edge length preference lost its default or saved value")
        try require(EdgeLengthReadout.text(lengthMM: 40, enabled: true, template: edgeTemplate, locale: edgeLocale) == "Edge length: 40 mm",
                    "edge length omitted its label or units")
        try require(EdgeLengthReadout.text(lengthMM: 12.34567, enabled: true, template: edgeTemplate, locale: Locale(identifier: "de_DE")) == "Edge length: 12,346 mm",
                    "edge length did not use locale-aware rounding")
        try require(EdgeLengthReadout.text(lengthMM: 40, enabled: false, template: edgeTemplate) == nil,
                    "disabled edge length preference did not restore the previous status")
        for value: Double? in [nil, .nan, .infinity, -1] {
            try require(EdgeLengthReadout.text(lengthMM: value, enabled: true, template: edgeTemplate) == nil,
                        "an unavailable or invalid edge produced a length readout")
        }
        let radiusTemplate = "Radius: {radius} mm"
        let diameterTemplate = "Diameter: {diameter} mm"
        try require(EdgeLengthReadout.diameterRestored(nil) && EdgeLengthReadout.diameterRestored(true) && !EdgeLengthReadout.diameterRestored(false),
                    "circular-edge diameter preference lost its default or saved radius mode")
        try require(EdgeLengthReadout.text(lengthMM: 2 * .pi * 7, radiusMM: 7, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, locale: edgeLocale) == "Edge length: 43.982 mm · Diameter: 14 mm",
            "a circular rim did not display diameter by default beside its circumference")
        try require(EdgeLengthReadout.text(lengthMM: .pi * 7, radiusMM: 7, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, locale: edgeLocale) == "Edge length: 21.991 mm · Diameter: 14 mm",
            "a semicircle did not retain arc length beside its diameter")
        try require(EdgeLengthReadout.text(lengthMM: 12.34567, radiusMM: 4.12345, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, locale: Locale(identifier: "de_DE")) == "Edge length: 12,346 mm · Diameter: 8,247 mm",
            "round-edge diameter did not use locale-aware precision after doubling the radius")
        try require(EdgeLengthReadout.text(lengthMM: .pi * 7, radiusMM: 7, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, showDiameter: false, locale: edgeLocale) == "Edge length: 21.991 mm · Radius: 7 mm",
            "disabling circular-edge diameter did not restore the radius readout")
        try require(EdgeLengthReadout.text(lengthMM: 12.34567, radiusMM: 4.12345, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, showDiameter: false, locale: Locale(identifier: "de_DE")) == "Edge length: 12,346 mm · Radius: 4,123 mm",
            "round-edge length and radius did not share locale-aware precision")
        for showDiameter in [true, false] {
            try require(EdgeLengthReadout.text(lengthMM: 40, radiusMM: 7, enabled: false, template: edgeTemplate,
                radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, showDiameter: showDiameter) == nil,
                "disabled measurement preference left a circular-edge readout")
            for radius: Double? in [nil, .nan, .infinity, -1] {
                try require(EdgeLengthReadout.text(lengthMM: 40, radiusMM: radius, enabled: true, template: edgeTemplate,
                    radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, showDiameter: showDiameter, locale: edgeLocale) == "Edge length: 40 mm",
                    "a straight or invalid-radius edge displayed a fabricated circular measurement")
            }
        }
        try require(EdgeLengthReadout.text(lengthMM: 40, radiusMM: .greatestFiniteMagnitude, enabled: true, template: edgeTemplate,
            radiusTemplate: radiusTemplate, diameterTemplate: diameterTemplate, locale: edgeLocale) == "Edge length: 40 mm",
            "an overflowing diameter displayed a non-finite measurement")
        // Boolean presentation follows typed options, never labels or truthy strings.
        let automatic = ModellingFormPresentation.initialParameters(operation: "solid.extrude", feature: nil,
            automatic: true, legacyDepth: false, supplied: nil)
        try require(automatic == ["distance": .string("")], "automatic Extrude proposed a default distance")
        for (operation, feature, enabled, legacy) in [("solid.extrude", UInt64?.none, false, false),
            ("solid.extrude", UInt64(7), true, false), ("solid.revolve", nil, true, false),
            ("solid.extrude", nil, true, true)] {
            try require(ModellingFormPresentation.initialParameters(operation: operation, feature: feature,
                automatic: enabled, legacyDepth: legacy, supplied: nil) == nil,
                "manual/feature editing or the legacy preference lost its initial value")
        }
        let supplied: [String: PresentationJSON] = ["distance": .string("7 mm"), "operation": .string("join")]
        try require(ModellingFormPresentation.initialParameters(operation: "solid.extrude", feature: nil,
            automatic: true, legacyDepth: false, supplied: supplied) == supplied, "explicit user distance was overwritten")
        for source in [PresentationJSON.object(["sketch": .integer(1)]), .object(["face_body": .string("Stock")])] {
            var params: [String: PresentationJSON] = ["profile": source, "distance": .string("")]
            try require(ModellingFormPresentation.needsExtrusionDistance(params), "empty face/sketch depth allowed confirmation")
            params["distance"] = .string(" \n ")
            try require(ModellingFormPresentation.needsExtrusionDistance(params), "whitespace depth allowed confirmation")
            params["through_all"] = .bool(true)
            try require(!ModellingFormPresentation.needsExtrusionDistance(params), "Through All incorrectly required a blind depth")
            params["through_all"] = .bool(false); params["distance"] = .string("7 mm")
            try require(!ModellingFormPresentation.needsExtrusionDistance(params), "entered distance was ignored")
        }
        let booleanOptions: [PresentationJSON] = [.bool(false), .bool(true)]
        let combine: [String: PresentationJSON] = ["keep_tools": .bool(false), "target": .string("Target"), "tools": .array([.string("Tool")])]
        try require(!ModellingFormPresentation.needsCombineBodies(combine), "complete body picks disabled Combine")
        for target in [PresentationJSON.null, .string("")] {
            var params = combine; params["target"] = target
            try require(ModellingFormPresentation.needsCombineBodies(params), "Combine accepted a missing target")
        }
        for tools in [PresentationJSON.array([]), .array([.string("Target")]), .array([.integer(1)])] {
            var params = combine; params["tools"] = tools
            try require(ModellingFormPresentation.needsCombineBodies(params), "Combine accepted missing or invalid tool bodies")
        }
        try require(!ModellingFormPresentation.needsCombineBodies([:]), "unrelated tools required Combine bodies")
        for options in [booleanOptions, Array(booleanOptions.reversed())] {
            for value in [false, true] {
                try require(ModellingFormPresentation.booleanValue(kind: "choice", options: options, selected: .bool(value)) == value,
                            "boolean control changed its typed value or depended on option order")
            }
        }
        for selected: PresentationJSON? in [nil, .null, .string("false"), .integer(0)] {
            try require(ModellingFormPresentation.booleanValue(kind: "choice", options: booleanOptions, selected: selected) == nil,
                        "non-boolean selection was coerced into a switch")
        }
        let otherOptions: [[PresentationJSON]] = [[], [.bool(false)], [.bool(true), .bool(true)],
            [.string("false"), .string("true")], [.integer(0), .integer(1)], [.bool(false), .null],
            [.bool(false), .bool(true), .null]]
        for options in otherOptions {
            try require(ModellingFormPresentation.booleanValue(kind: "choice", options: options, selected: .bool(false)) == nil,
                        "a switch hid an option or replaced a non-boolean choice")
        }
        for kind in ["reference", "references", "inline_choice", "text"] {
            try require(ModellingFormPresentation.booleanValue(kind: kind, options: booleanOptions, selected: .bool(true)) == nil,
                        "boolean options replaced another field's presentation contract")
        }
        // Reordering retains opaque references exactly, including IDs beyond Double precision.
        let opaqueReference = PresentationJSON.object(["feature": .unsignedInteger(UInt64.max),
            "profiles": .array([.object(["curves": .array([.string("edge-2"), .string("edge-1")])])])])
        let references: [PresentationJSON] = [.string("Body2"), opaqueReference, .string("Body1")]
        try require(ModellingFormPresentation.removing(at: 1, from: references) == [.string("Body2"), .string("Body1")],
                    "removing a reference changed the remaining order")
        try require(ModellingFormPresentation.removing(at: 0, from: [opaqueReference]) == [], "last reference could not be removed")
        try require(ModellingFormPresentation.moving(from: 0, to: 2, in: references) == [opaqueReference, .string("Body1"), .string("Body2")],
                    "moving down swapped distant inputs instead of retaining their order")
        try require(ModellingFormPresentation.moving(from: 2, to: 0, in: references) == [.string("Body1"), .string("Body2"), opaqueReference],
                    "moving up changed opaque reference content or intervening order")
        try require(ModellingFormPresentation.moving(from: 1, to: 1, in: references) == references, "moving to the same position changed the list")
        for index in [Int.min, -1, references.count, Int.max] {
            try require(ModellingFormPresentation.removing(at: index, from: references) == nil, "invalid removal index was accepted")
            try require(ModellingFormPresentation.moving(from: index, to: 0, in: references) == nil, "invalid move source was accepted")
            try require(ModellingFormPresentation.moving(from: 0, to: index, in: references) == nil, "invalid move destination was accepted")
        }
        try require(ModellingFormPresentation.removing(at: 0, from: []) == nil &&
                    ModellingFormPresentation.moving(from: 0, to: 0, in: []) == nil, "empty reference list accepted an index")
        try require(references == [.string("Body2"), opaqueReference, .string("Body1")], "reference presentation mutated the original draft")
        try require(DragResolution.restored(nil) == 0.1, "drag resolution must default to 0.1 mm")
        try require(DragResolution.restored(.nan) == 0.1 && DragResolution.restored(-1) == 0.1, "invalid saved drag resolution")
        for step in DragResolution.options { try require(DragResolution.restored(step) == step, "saved drag resolution was not restored") }
        for (value, expected) in [(12.34, 12.3), (12.36, 12.4), (-12.36, -12.4)] {
            try require(abs(DragResolution.snapped(value, units: "mm", step: 0.1) - expected) < 1e-10, "slider resolution failed")
        }
        try require(DragResolution.snapped(12.3456, units: "mm", step: 0) == 12.3456, "continuous slider behaviour changed")
        try require(DragResolution.snapped(12.3456, units: "deg", step: 0.1) == 12.3456, "length resolution changed an angle")
        try require(DragResolution.snapped(12.3456, units: "", step: 0.1) == 12.3456, "length resolution changed a unitless slider")
        try require(WorkspaceSelectionFilter(storedValue: nil) == .auto, "new workspaces exclude edges from Pencil selection")
        try require(WorkspaceSelectionFilter(storedValue: "unknown") == .auto, "invalid saved selection filter did not fall back to Auto")
        for filter in WorkspaceSelectionFilter.allCases {
            try require(WorkspaceSelectionFilter(storedValue: filter.rawValue) == filter, "saved selection filter was not restored")
        }
        func dismissFaceExtrude(_ selection: [String], automatic: Bool = true, committing: Bool = false) -> Bool {
            SelectionToolTrigger<String>.shouldDismiss(automatic: automatic, committing: committing,
                                                     selection: selection, source: { $0.hasPrefix("face:") ? "face" : nil })
        }
        try require(dismissFaceExtrude([]), "deselecting the last face left automatic Extrude active")
        try require(dismissFaceExtrude(["edge:1"]), "switching away from faces left automatic Extrude active")
        try require(!dismissFaceExtrude(["face:top"]), "a remaining face dismissed automatic Extrude")
        try require(!dismissFaceExtrude([], automatic: false), "deselection cancelled a manually opened tool")
        try require(!dismissFaceExtrude([], committing: true), "deselection interrupted Apply")
        var faceExtrude = SelectionToolTrigger<String>()
        func selectionReport(_ selection: [String], enabled: Bool = true, idle: Bool = true,
                             document: String = "part", revision: UInt64 = 1) -> Bool {
            faceExtrude.update(document: document, revision: revision, selection: selection,
                               enabled: enabled, idle: idle, source: { $0.hasPrefix("face:") ? "face" : nil })
        }
        try require(!selectionReport([]), "initial workspace opened Extrude")
        try require(selectionReport(["face:top"]), "selecting a face did not activate Extrude")
        try require(!selectionReport(["face:top"]), "a refresh reopened Extrude after cancellation")
        try require(selectionReport(["face:top", "face:side"]), "adding a face did not activate Extrude")
        try require(!selectionReport(["face:top"]), "deselecting a face opened Extrude")
        for selection in [[], ["edge:1"], ["vertex:1"], ["body:1"], ["feature:1"], ["profile:1"], ["face:top", "edge:1"]] {
            try require(!selectionReport(selection), "non-face or mixed selection opened Extrude")
        }
        try require(!selectionReport(["face:top"], enabled: false), "legacy preference opened Extrude")
        try require(!selectionReport(["face:top"]), "enabling the preference reopened an existing selection")
        _ = selectionReport([])
        try require(!selectionReport(["face:top"], idle: false), "face selection interrupted another interaction")
        try require(!selectionReport(["face:top"]), "a blocked selection opened Extrude after its interaction ended")
        try require(!selectionReport(["face:side"], revision: 2), "geometry publication opened Extrude")
        try require(!selectionReport(["face:top"], document: "other", revision: 2), "document replacement opened Extrude")
        _ = selectionReport([], document: "other", revision: 2)
        try require(selectionReport(["face:top"], document: "other", revision: 2), "reselecting a face did not reopen Extrude")
        var sketchExtrude = SelectionToolTrigger<String>()
        func extrudeSource(_ value: String) -> String? {
            let parts = value.split(separator: ":")
            if parts.first == "face" { return "face" }
            if parts.first == "profile", parts.count == 3 { return "profile:" + parts[1] }
            return nil
        }
        func sketchSelectionReport(_ selection: [String], enabled: Bool = true, idle: Bool = true,
                                   revision: UInt64 = 1) -> Bool {
            sketchExtrude.update(document: "part", revision: revision, selection: selection,
                                 enabled: true, idle: idle, source: { value in
                if value.hasPrefix("profile:"), !enabled { return nil }
                return extrudeSource(value)
            })
        }
        _ = sketchSelectionReport([])
        try require(sketchSelectionReport(["profile:1:0"]), "selecting a sketch region did not open Extrude")
        try require(!sketchSelectionReport(["profile:1:0"]), "a refresh reopened sketch Extrude")
        try require(sketchSelectionReport(["profile:1:0", "profile:1:1"]), "adding a sketch region did not open Extrude")
        try require(!sketchSelectionReport(["profile:1:0"]), "removing a sketch region reopened Extrude")
        try require(!sketchSelectionReport(["profile:1:0", "face:top"]), "mixed face and sketch sources opened Extrude")
        try require(!sketchSelectionReport(["profile:1:0", "profile:2:0"]), "regions from different sketches opened Extrude")
        try require(!sketchSelectionReport(["plane:XY"]), "an empty reference plane opened Extrude")
        try require(!sketchSelectionReport(["profile:1:0"], enabled: false), "disabled sketch preference opened Extrude")
        try require(!sketchSelectionReport(["profile:1:0"]), "enabling sketch Extrude reopened the existing selection")
        try require(sketchSelectionReport(["face:top"], enabled: false), "sketch preference disabled automatic face Extrude")
        _ = sketchSelectionReport([])
        try require(!sketchSelectionReport(["profile:1:0"], idle: false), "sketch selection interrupted an active tool")
        try require(!sketchSelectionReport(["profile:1:0"]), "a blocked sketch selection opened Extrude later")
        try require(!sketchSelectionReport(["profile:1:1"], revision: 2), "geometry publication opened sketch Extrude")
        _ = sketchSelectionReport([], revision: 2)
        try require(sketchSelectionReport(["profile:1:0"], revision: 2), "reselecting a sketch region did not reopen Extrude")
        for selection in [["profile:1:0"], ["face:top"]] {
            try require(!SelectionToolTrigger<String>.shouldDismiss(automatic: true, committing: false,
                selection: selection, source: extrudeSource), "an extrusion source dismissed automatic Extrude")
        }
        try require(SelectionToolTrigger<String>.shouldDismiss(automatic: true, committing: false,
            selection: [], source: extrudeSource), "clearing sketch selection left automatic Extrude open")
        try require(!SelectionToolTrigger<String>.shouldDismiss(automatic: true, committing: true,
            selection: [], source: extrudeSource), "clearing sketch selection interrupted Apply")
        try require(!SelectionToolTrigger<String>.shouldDismiss(automatic: false, committing: false,
            selection: [], source: extrudeSource), "clearing sketch selection cancelled a manual tool")
        try require(EdgeToolSelection.restored(nil) && EdgeToolSelection.restored(true) && !EdgeToolSelection.restored(false),
                    "edge tools did not preserve the enabled default and manual preference")
        struct EdgePick: Equatable { let type: String; let body: String?; let index: Int }
        let edge1 = EdgePick(type: "edge", body: "Base", index: 1)
        let edge2 = EdgePick(type: "edge", body: "Base", index: 2)
        let otherBody = EdgePick(type: "edge", body: "Post", index: 1)
        func edgeSource(_ pick: EdgePick) -> String? { EdgeToolSelection.source(type: pick.type, body: pick.body) }
        var edgeTrigger = SelectionToolTrigger<EdgePick>()
        func edgeReport(_ picks: [EdgePick], enabled: Bool = true, idle: Bool = true,
                        document: String = "part", revision: UInt64 = 1) -> Bool {
            edgeTrigger.update(document: document, revision: revision, selection: picks,
                               enabled: enabled, idle: idle, source: edgeSource)
        }
        try require(!edgeReport([]) && edgeReport([edge1]), "selecting a body edge did not offer edge tools")
        try require(!edgeReport([edge1]), "refresh reopened a dismissed edge selector")
        try require(edgeReport([edge1, edge2]) && !edgeReport([edge2]), "edge addition/removal did not preserve selection intent")
        for pick in [EdgePick(type: "sketch_curve", body: nil, index: 1), EdgePick(type: "face", body: "Base", index: 1),
                     EdgePick(type: "vertex", body: "Base", index: 1), EdgePick(type: "edge", body: nil, index: 1),
                     EdgePick(type: "edge", body: "", index: 1)] {
            try require(edgeSource(pick) == nil && !edgeReport([pick]), "non-body-edge selection offered solid edge tools")
            try require(!SelectionToolTrigger<EdgePick>.isCompatible([edge1, pick], source: edgeSource), "mixed picks kept the edge selector")
        }
        try require(!edgeReport([edge1, otherBody]) && !SelectionToolTrigger<EdgePick>.isCompatible([edge1, otherBody], source: edgeSource),
                    "edges of different bodies offered one edge operation")
        try require(!edgeReport([edge1], enabled: false) && !edgeReport([edge1]), "manual preference or preference change opened edge tools")
        _ = edgeReport([])
        try require(!edgeReport([edge1], idle: false) && !edgeReport([edge1]), "edge selection interrupted another tool or opened later")
        try require(!edgeReport([edge2], revision: 2) && !edgeReport([edge1], document: "other", revision: 2),
                    "geometry or document publication opened edge tools")
        _ = edgeReport([], document: "other", revision: 2)
        try require(edgeReport([edge1], document: "other", revision: 2), "reselecting an edge did not reopen edge tools")
        try require(SelectionToolTrigger<EdgePick>.shouldDismiss(automatic: true, committing: false, selection: [], source: edgeSource),
                    "deselecting the last edge left an automatic edge draft open")
        try require(!SelectionToolTrigger<EdgePick>.shouldDismiss(automatic: true, committing: true, selection: [], source: edgeSource) &&
                    !SelectionToolTrigger<EdgePick>.shouldDismiss(automatic: false, committing: false, selection: [], source: edgeSource),
                    "edge deselection interrupted Apply or a manually opened draft")
        let dimensionContext = DimensionTapTracker.Context(document: "sketch", geometry: 1, viewport: 2, camera: 3)
        let wideCaption = CGRect(x: -14, y: 58, width: 100, height: 44)
        let helperTarget = DimensionTapTracker.hitFrame(wideCaption, helper: true)
        try require(helperTarget.size == CGSize(width: 44, height: 44) && helperTarget.contains(CGPoint(x: 36, y: 80)),
                    "a wide free-size caption lost its centred native touch target")
        try require(!helperTarget.contains(CGPoint(x: 0, y: 80)), "a wide helper caption stole its vertical edge's contact")
        try require(DimensionTapTracker.hitFrame(wideCaption, helper: false) == wideCaption, "existing dimension targets changed")
        let dimensionPoint = CGPoint(x: 100, y: 80)
        var dimensionTap = DimensionTapTracker()
        dimensionTap.begin(id: 1, point: dimensionPoint, target: "edge:l1", context: dimensionContext)
        try require(dimensionTap.end(id: 1, point: dimensionPoint, context: dimensionContext, cancelled: false) == "edge:l1", "dimension tap did not open its original target")
        dimensionTap.begin(id: 1, point: dimensionPoint, target: "edge:l1", context: dimensionContext)
        try require(dimensionTap.end(id: 1, point: CGPoint(x: 105.5, y: 80), context: dimensionContext, cancelled: false) == nil,
                    "a short committed dimension drag also opened the editor")
        for interruption in ["drag", "return", "multitouch", "cancel", "display", "suspend", "edge"] {
            dimensionTap.cancel()
            dimensionTap.begin(id: 1, point: dimensionPoint, target: interruption == "edge" ? nil : "dimension:d1", context: dimensionContext)
            if interruption == "drag" || interruption == "return" { dimensionTap.move(id: 1, point: CGPoint(x: 107, y: 80)) }
            if interruption == "multitouch" {
                dimensionTap.begin(id: 2, point: dimensionPoint, target: nil, context: dimensionContext)
                _ = dimensionTap.end(id: 2, point: dimensionPoint, context: dimensionContext, cancelled: false)
            }
            if interruption == "suspend" { dimensionTap.cancel() }
            let context = interruption == "display" ? DimensionTapTracker.Context(document: "sketch", geometry: 1, viewport: 2, camera: 4) : dimensionContext
            let end = interruption == "drag" ? CGPoint(x: 107, y: 80) : dimensionPoint
            try require(dimensionTap.end(id: 1, point: end, context: context, cancelled: interruption == "cancel") == nil, "\(interruption) opened a dimension editor")
        }
        // A busy display lane must preserve the Pencil contact through a burst
        // of actual samples, including its final lift, without an input.cancel.
        func pencil(_ phase: InputSample.Phase, _ sequence: UInt64, _ id: UInt64 = 91) -> InputSample {
            var sample = InputSample(source: .pencil, phase: phase, id: id,
                x_points: Double(sequence), y_points: 100, x_pixels: Double(sequence) * 2, y_pixels: 200,
                scale: 2, timestamp: Double(sequence), pressure: nil, altitude: nil,
                geometry_revision: 1, consumed: false, shift: false, button: 0, scroll: 0)
            sample.sequence = sequence; sample.viewport_epoch = 1; sample.camera_epoch = 1; sample.document_id = "design"
            return sample
        }
        let mailbox = InputMailbox()
        let inputToken = mailbox.append(pencil(.began, 1))
        for sequence in UInt64(2)...1000 { _ = mailbox.append(pencil(.moved, sequence)) }
        _ = mailbox.append(pencil(.ended, 1001))
        guard let inputToken, let batch = mailbox.take(token: inputToken) else { throw NSError(domain: "InputChecks", code: 1) }
        try require(!batch.cancelled, "Pencil sample backlog cancelled an active resize")
        try require(batch.samples.count <= 128, "native input buffer exceeded its bound")
        try require(batch.samples.first?.phase == .began && batch.samples.last?.phase == .ended, "backlog dropped contact boundaries")
        try require(batch.samples.dropLast().last?.sequence == 1000, "backlog lost the latest actual drag position")
        try require(zip(batch.samples, batch.samples.dropFirst()).allSatisfy { $0.sequence < $1.sequence }, "coalescing reordered Pencil samples")
        let reversing = InputMailbox()
        let reversingToken = reversing.append(pencil(.began, 1))
        for sequence in UInt64(2)...1000 {
            let position = sequence <= 500 ? sequence : 1000 - sequence
            var sample = InputSample(source: .pencil, phase: .moved, id: 91,
                x_points: Double(position), y_points: 100, x_pixels: Double(position) * 2, y_pixels: 200,
                scale: 2, timestamp: Double(sequence), pressure: nil, altitude: nil,
                geometry_revision: 1, consumed: false, shift: false, button: 0, scroll: 0)
            sample.sequence = sequence
            _ = reversing.append(sample)
        }
        guard let reversingToken, let reverseBatch = reversing.take(token: reversingToken) else { throw NSError(domain: "InputChecks", code: 2) }
        try require(!reverseBatch.cancelled && reverseBatch.samples.contains(where: { $0.x_points == 500 }), "coalescing lost a direction reversal")
        try require(reverseBatch.samples.last?.x_points == 0, "reverse drag lost its final actual position")
        let hovering = InputMailbox()
        let hoverToken = hovering.append(pencil(.hover, 1))
        _ = hovering.append(pencil(.began, 2))
        for sequence in UInt64(3)...1000 { _ = hovering.append(pencil(.hover, sequence)) }
        _ = hovering.append(pencil(.ended, 1001))
        guard let hoverToken, let hoverBatch = hovering.take(token: hoverToken) else { throw NSError(domain: "InputChecks", code: 3) }
        try require(!hoverBatch.cancelled && hoverBatch.samples.count <= 128, "hover backlog cancelled a tap or exceeded the buffer bound")
        try require(hoverBatch.samples.filter { $0.phase != .hover }.map(\.phase) == [.began, .ended], "hover backlog lost tap boundaries")
        try require(zip(hoverBatch.samples, hoverBatch.samples.dropFirst()).allSatisfy { $0.sequence < $1.sequence }, "hover eviction reordered input")
        // Hover exits use cancelled/id zero, not a real contact cancellation.
        // Preserve three successive taps (select, clear, select) under that traffic.
        let exitingHover = InputMailbox()
        let exitingToken = exitingHover.append(pencil(.began, 1, 91))
        _ = exitingHover.append(pencil(.ended, 2, 91))
        for sequence in UInt64(3)...400 { _ = exitingHover.append(pencil(.cancelled, sequence, 0)) }
        _ = exitingHover.append(pencil(.began, 401, 92))
        _ = exitingHover.append(pencil(.ended, 402, 92))
        for sequence in UInt64(403)...800 { _ = exitingHover.append(pencil(.cancelled, sequence, 0)) }
        _ = exitingHover.append(pencil(.began, 801, 93))
        _ = exitingHover.append(pencil(.ended, 802, 93))
        guard let exitingToken, let exitingBatch = exitingHover.take(token: exitingToken) else { throw NSError(domain: "InputChecks", code: 3) }
        let exitingContacts = exitingBatch.samples.filter { $0.id != 0 }
        try require(!exitingBatch.cancelled && exitingBatch.samples.count <= 128, "hover exit backlog cancelled successive taps or exceeded the buffer bound")
        try require(exitingContacts.map(\.phase) == [.began, .ended, .began, .ended, .began, .ended]
                    && exitingContacts.map(\.id) == [91, 91, 92, 92, 93, 93], "hover exits lost select/clear/select tap boundaries")
        try require(zip(exitingBatch.samples, exitingBatch.samples.dropFirst()).allSatisfy { $0.sequence < $1.sequence }, "hover exit eviction reordered input")
        let fullContacts = InputMailbox()
        let fullToken = fullContacts.append(pencil(.began, 1))
        for sequence in UInt64(2)...128 { _ = fullContacts.append(pencil(.scroll, sequence)) }
        _ = fullContacts.append(pencil(.hover, 129))
        guard let fullToken, let fullBatch = fullContacts.take(token: fullToken) else { throw NSError(domain: "InputChecks", code: 3) }
        try require(!fullBatch.cancelled && fullBatch.samples.count == 128 && fullBatch.samples.first?.phase == .began,
                    "incoming hover cancelled a full queue of authoritative input")
        let fullExitContacts = InputMailbox()
        let fullExitToken = fullExitContacts.append(pencil(.began, 1))
        for sequence in UInt64(2)...128 { _ = fullExitContacts.append(pencil(.scroll, sequence)) }
        _ = fullExitContacts.append(pencil(.cancelled, 129, 0))
        guard let fullExitToken, let fullExitBatch = fullExitContacts.take(token: fullExitToken) else { throw NSError(domain: "InputChecks", code: 3) }
        try require(!fullExitBatch.cancelled && fullExitBatch.samples.count == 128 && fullExitBatch.samples.first?.phase == .began,
                    "incoming hover exit cancelled a full queue of authoritative input")
        let cancelledContact = InputMailbox()
        let cancelledToken = cancelledContact.append(pencil(.began, 1))
        _ = cancelledContact.append(pencil(.cancelled, 2))
        for sequence in UInt64(3)...1000 { _ = cancelledContact.append(pencil(.cancelled, sequence, 0)) }
        guard let cancelledToken, let cancelledBatch = cancelledContact.take(token: cancelledToken) else { throw NSError(domain: "InputChecks", code: 3) }
        try require(!cancelledBatch.cancelled && cancelledBatch.samples.filter { $0.id != 0 }.map(\.phase) == [.began, .cancelled],
                    "hover exits discarded a real contact cancellation")
        let uncertain = InputMailbox()
        let uncertainToken = uncertain.append(pencil(.began, 1))
        for sequence in UInt64(2)...130 { _ = uncertain.append(pencil(.scroll, sequence)) }
        guard let uncertainToken, let uncertainBatch = uncertain.take(token: uncertainToken) else { throw NSError(domain: "InputChecks", code: 3) }
        try require(uncertainBatch.cancelled, "uncompressible input must retain conservative cancellation")
        let staleInputToken = mailbox.append(pencil(.began, 1002))
        mailbox.clear()
        if let staleInputToken { try require(mailbox.take(token: staleInputToken) == nil, "cancelled input batch survived a context change") }
        // On-model value chips stay readable, clear of both the grip and chrome.
        let grip = CGPoint(x: 200, y: 200)
        let viewport = CGRect(x: 0, y: 0, width: 390, height: 400)
        let size = CGSize(width: 44, height: 44)
        let above = ModelValuePlacement.resolve(anchor: grip, size: size, bounds: viewport, obstacles: [], preferAbove: true)
        try require(above?.midX == grip.x && (above?.maxY ?? grip.y) <= grip.y - 26, "Boolean control must clear the grip above its centre")
        if let above {
            let alternate = ModelValuePlacement.resolve(anchor: grip, size: size, bounds: viewport, obstacles: [above], preferAbove: true)
            try require(alternate != nil && alternate?.intersects(above) == false, "Obstructed Boolean control needs a reachable position")
        }
        for bounds in [CGRect(x: 0, y: 0, width: 1194, height: 790), CGRect(x: 0, y: 0, width: 390, height: 420)] {
            for anchor in [CGPoint(x: bounds.midX, y: bounds.midY), CGPoint(x: bounds.maxX - 5, y: bounds.midY), CGPoint(x: 5, y: 5)] {
                let obstacle = CGRect(x: bounds.maxX - 100, y: 0, width: 100, height: 120)
                if let frame = ModelValuePlacement.resolve(anchor: anchor, size: CGSize(width: 100, height: 48), bounds: bounds, obstacles: [obstacle]) {
                    try require(bounds.contains(frame), "handle value escaped the visible viewport")
                    try require(!frame.intersects(obstacle), "handle value covers workspace controls")
                    try require(!frame.intersects(CGRect(x: anchor.x - 26, y: anchor.y - 26, width: 52, height: 52)), "value chip steals handle drags")
                }
            }
        }
        try require(ModelValuePlacement.resolve(anchor: CGPoint(x: 100, y: 100), size: CGSize(width: 100, height: 48), bounds: CGRect(x: 0, y: 0, width: 300, height: 300), obstacles: []) != nil, "normal viewport lost exact value entry")
        try require(ModelValuePlacement.resolve(anchor: .zero, size: CGSize(width: 100, height: 48), bounds: .zero, obstacles: []) == nil, "collapsed viewport exposes a value chip")
        let movePoints: [String: [Double]] = [
            "center": [200, 200], "x": [258, 200], "y": [200, 142], "z": [159, 241],
            "rotate_x_bounds": [254, 177, 300, 223], "rotate_y_bounds": [137, 104, 190, 155], "rotate_z_bounds": [138, 247, 192, 291],
            "plane_xy_bounds": [213, 172, 231, 189], "plane_yz_bounds": [174, 177, 193, 195], "plane_zx_bounds": [201, 213, 218, 229]
        ]
        let panels = [CGRect(x: 275, y: 30, width: 115, height: 340), CGRect(x: 0, y: 150, width: 140, height: 130)]
        guard let move = MoveHandlePlacement(points: movePoints, viewport: viewport),
              let distance = move.controlFrame(at: CGPoint(x: 258, y: 200), size: CGSize(width: 90, height: 44),
                                               bounds: viewport, obstacles: panels),
              let copy = move.copyFrame(size: CGSize(width: 100, height: 44), bounds: viewport, obstacles: panels + [distance]) else {
            throw NSError(domain: "WorkspaceChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Move controls cannot be reached beside open panels"])
        }
        for frame in [distance, copy] {
            try require(viewport.contains(frame) && !(panels + move.grips).contains(where: { frame.intersects($0) }),
                        "Move control covers a grip or panel")
        }
        try require(!distance.intersects(copy), "Create copy overlaps the active distance")
        let clear = CGRect(x: 0, y: 0, width: 600, height: 600), copySize = CGSize(width: 100, height: 44)
        var fixedCopy: CGRect?
        for step in 0..<24 {
            var points = ["center": [300.0, 300.0]]
            for (i, key) in ["x", "y", "z"].enumerated() {
                let angle = Double(step + i * 8) * .pi / 12
                points[key] = [300 + 58 * cos(angle), 300 + 58 * sin(angle)]
            }
            let placement = MoveHandlePlacement(points: points, viewport: clear)
            guard let below = placement?.copyFrame(size: copySize, bounds: clear, obstacles: []) else {
                throw NSError(domain: "WorkspaceChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing Copy during orbit"])
            }
            try require(below.midX == 300 && below.minY > 358 && (fixedCopy == nil || fixedCopy == below), "Copy moved around the pivot during orbit")
            fixedCopy = below
        }
        guard let angle = move.controlFrame(at: CGPoint(x: 165, y: 269), size: CGSize(width: 90, height: 44),
                                            bounds: viewport, obstacles: panels + [copy]) else {
            throw NSError(domain: "WorkspaceChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Rotation angle control is unreachable"])
        }
        try require(move.grips.count == 9 && !(panels + move.grips + [copy]).contains(where: { angle.intersects($0) }),
                    "Angle entry covers another grip or control")
        let finishBounds = CGRect(x: 8, y: 8, width: 784, height: 584)
        for anchor in [CGPoint(x: 400, y: 300), CGPoint(x: 15, y: 15), CGPoint(x: 785, y: 585)] {
            let obstacle = CGRect(x: 700, y: 100, width: 90, height: 300)
            guard let frame = ModelValuePlacement.resolve(anchor: anchor, size: CGSize(width: 96, height: 44), bounds: finishBounds, obstacles: [obstacle]) else {
                throw NSError(domain: "WorkspaceChecks", code: 1, userInfo: [NSLocalizedDescriptionKey: "Line Apply/Cancel controls disappeared near a viewport corner"])
            }
            try require(finishBounds.contains(frame) && !frame.intersects(obstacle), "Line Apply/Cancel controls escaped the canvas or covered chrome")
            try require(!frame.intersects(CGRect(x: anchor.x - 26, y: anchor.y - 26, width: 52, height: 52)), "Line Apply/Cancel controls cover the endpoint drag target")
            try require(hypot(frame.midX - anchor.x, frame.midY - anchor.y) <= 120, "Line Apply/Cancel controls are too far from the endpoint")
        }
        let handleJSON = Data(#"{"token":750,"parameter":"extent.distance","position":[400,300],"value":15,"units":"mm","expression":"plate_depth + 5 mm","valid":true}"#.utf8)
        let handleValue = try JSONDecoder().decode(ModelValuePresentation.self, from: handleJSON)
        try require(handleValue.expression == "plate_depth + 5 mm" && handleValue.token == 750 && handleValue.value == 15, "handle response replaced an expression or lost its transaction")
        // No simulator or UIKit runtime. Verify the geometry policy used by the
        // controller, including resizable windows and keyboard-reduced bounds.
        var cases = 0
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 1024, height: 700),
                     CGSize(width: 834, height: 1140), CGSize(width: 390, height: 760),
                     CGSize(width: 320, height: 480), CGSize(width: 1194, height: 360)] {
            for largeText in [false, true] {
                for railRight in [false, true] {
                    for panels in [(false, false), (true, false), (false, true), (true, true)] {
                        let layout = WorkspaceLayout.resolve(size: size, browser: panels.0, inspector: panels.1,
                                                             railRight: railRight, largeText: largeText, compactChrome: false)
                        let bounds = CGRect(origin: .zero, size: size)
                        for frame in [layout.topBar, layout.status, layout.rail, layout.canvas] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                            try require(frame.width >= 0 && frame.height >= 0, "negative frame")
                            try require(bounds.contains(frame), "chrome outside available window: \(size), \(frame)")
                        }
                        try require(!layout.canvas.intersects(layout.rail), "rail overlaps rendering/picking bounds")
                        try require(!layout.canvas.intersects(layout.topBar), "toolbar overlaps rendering/picking bounds")
                        try require(!layout.canvas.intersects(layout.status), "status overlaps rendering/picking bounds")
                        if layout.compact {
                            try require(layout.browser == nil || layout.inspector == nil, "compact presents two panels")
                            try require(layout.topBar.height >= (largeText ? 128 : 104), "compact controls lack second row")
                        } else {
                            try require(layout.canvas.width >= 360, "wide layout leaves insufficient model area")
                            if let frame = layout.browser { try require(!layout.canvas.intersects(frame), "docked browser overlaps picking") }
                            if let frame = layout.inspector { try require(!layout.canvas.intersects(frame), "docked inspector overlaps picking") }
                        }
                        let mirror = WorkspaceLayout.resolve(size: size, browser: panels.0, inspector: panels.1,
                                                             railRight: !railRight, largeText: largeText, compactChrome: false)
                        try require(layout.canvas.width == mirror.canvas.width, "handedness changes usable viewport width")
                        try require(layout.rail.minX == size.width - mirror.rail.maxX, "rail placement does not mirror")
                        cases += 1
                    }
                }
            }
        }
        for invalid in [CGSize.zero, CGSize(width: -10, height: -20), CGSize(width: CGFloat.nan, height: CGFloat.infinity)] {
            let layout = WorkspaceLayout.resolve(size: invalid, browser: true, inspector: true, railRight: false, largeText: true, compactChrome: false)
            try require(layout.canvas.width.isFinite && layout.canvas.height.isFinite, "invalid dimensions escaped")
            try require(layout.canvas.width >= 0 && layout.canvas.height >= 0, "invalid dimensions became negative")
        }
        // Device inspection exposed standard-size tool words being split across
        // syllables in the old64pt rail. Give the production text-labelled rail
        // its full width while retaining the minimum canvas at docking thresholds.
        for largeText in [false, true] {
            for width in [CGFloat(834), 1000, 1024, 1120, 1194] {
                let layout = WorkspaceLayout.resolve(size: CGSize(width: width, height: 790), browser: true, inspector: true,
                                                     railRight: false, largeText: largeText, compactChrome: false)
                try require(layout.rail.width == (largeText ? 160 : 112), "tool rail compresses text-labelled controls")
                if !layout.compact { try require(layout.canvas.width >= 360, "wider tool labels squeezed the docked canvas") }
                cases += 1
            }
        }
        // iPad window resizing and the keyboard can briefly leave almost no
        // client area. Chrome can collapse, but cannot create invalid surfaces.
        for width in [1, 44, 68, 80, 150, 280, 1000] {
            for height in [1, 55, 100, 150, 300] {
                for railRight in [false, true] {
                    let size = CGSize(width: width, height: height)
                    let layout = WorkspaceLayout.resolve(size: size, browser: true, inspector: true,
                                                         railRight: railRight, largeText: true, compactChrome: false)
                    for frame in [layout.topBar, layout.status, layout.rail, layout.canvas] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                        try require(frame.width.isFinite && frame.height.isFinite, "transient size created invalid drawable")
                        try require(frame.width >= 0 && frame.height >= 0, "transient size created negative drawable")
                        try require(frame.minX >= 0 && frame.minY >= 0 && frame.maxX <= size.width && frame.maxY <= size.height,
                                    "transient chrome escaped bounds")
                    }
                    cases += 1
                }
            }
        }
        // The controller supplies real scaled UIFont line heights. Large text
        // and the keyboard can consume the entire client height; the remaining
        // Metal surface must collapse cleanly rather than overlap the chrome.
        for item in [(CGSize(width: 390, height: 760), CGFloat(180), CGFloat(96)),
                     (CGSize(width: 320, height: 340), CGFloat(220), CGFloat(110)),
                     (CGSize(width: 1194, height: 360), CGFloat(180), CGFloat(120)),
                     (CGSize(width: 834, height: 280), CGFloat(250), CGFloat(96)),
                     (CGSize(width: 1024, height: 200), CGFloat(340), CGFloat(144))] {
            for railRight in [false, true] {
                let (size, header, status) = item
                let layout = WorkspaceLayout.resolve(size: size, browser: true, inspector: true,
                                                     railRight: railRight, largeText: true,
                                                     minimumHeaderHeight: header, minimumStatusHeight: status, compactChrome: false)
                for frame in [layout.topBar, layout.status, layout.rail, layout.canvas] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                    try require(frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width.isFinite && frame.height.isFinite,
                                "scaled type created nonfinite geometry")
                    try require(frame.width >= 0 && frame.height >= 0, "scaled type created negative geometry")
                    try require(frame.minX >= 0 && frame.minY >= 0 && frame.maxX <= size.width && frame.maxY <= size.height,
                                "scaled type escaped keyboard-reduced bounds")
                }
                try require(layout.topBar.height >= min(header, size.height), "scaled header was clipped despite available height")
                try require(layout.status.height >= min(status, max(0, size.height - layout.topBar.height)), "scaled status was clipped despite available height")
                try require(layout.canvas.minY >= layout.topBar.maxY && layout.canvas.maxY <= layout.status.minY,
                            "scaled type overlaps rendering/picking bounds")
                try require(!layout.canvas.intersects(layout.rail), "scaled type rail overlaps viewport")
                if !layout.compact {
                    if let frame = layout.browser { try require(!layout.canvas.intersects(frame), "scaled browser overlaps viewport") }
                    if let frame = layout.inspector { try require(!layout.canvas.intersects(frame), "scaled inspector overlaps viewport") }
                }
                cases += 1
            }
        }
        // The browser starts at its button's top-left and shifts the chrome to
        // its right. Handedness still controls the modelling/navigation rails.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 834, height: 1140), CGSize(width: 600, height: 420)] {
            for largeText in [false, true] {
                for railRight in [false, true] {
                    let closed = WorkspaceLayout.resolve(size: size, browser: false, inspector: false, railRight: railRight, largeText: largeText)
                    let opened = WorkspaceLayout.resolve(size: size, browser: true, inspector: false, railRight: railRight, largeText: largeText)
                    guard let browser = opened.browser else { throw NSError(domain: "BrowserChecks", code: 1) }
                    try require(browser.minX == closed.browserAccess.minX && browser.minY == closed.browserAccess.minY, "browser does not open from its button")
                    for frame in [opened.rail, opened.topBar, opened.navigation, opened.history, opened.browserAccess, opened.status] {
                        try require(!frame.intersects(browser), "browser covers adjacent workspace controls")
                    }
                    try require(opened.canvas == closed.canvas, "unpinned browser changes picking coordinates")
                    let legacy = WorkspaceLayout.resolve(size: size, browser: true, inspector: false, railRight: railRight, largeText: largeText, leftBrowser: false)
                    try require(legacy.browser?.minY == legacy.topBar.maxY + 8, "legacy browser no longer starts below the header")
                    try require(legacy.canvas == closed.canvas, "legacy browser changes the viewport")
                    cases += 1
                }
            }
        }
        // Edit/Finish sketch enlarge only the centre header. Side controls keep
        // their anchors, including when the browser leaves a narrow workspace.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 834, height: 1140),
                     CGSize(width: 600, height: 420), CGSize(width: 390, height: 760)] {
            for largeText in [false, true] {
                for railRight in [false, true] {
                    for browser in [false, true] {
                        for expanded in [false, true] {
                            func resolve(header: CGFloat, content: CGFloat = 192) -> WorkspaceLayout {
                                WorkspaceLayout.resolve(size: size, browser: browser, inspector: false,
                                    railRight: railRight, largeText: largeText, minimumHeaderHeight: header,
                                    railContentHeight: content, historyExpanded: expanded)
                            }
                            let idle = resolve(header: largeText ? 76 : 52)
                            let editing = resolve(header: largeText ? 164 : 104)
                            try require(idle.topBar.height < editing.topBar.height, "sketch header fixture did not expand")
                            try require(idle.rail == editing.rail && idle.navigation == editing.navigation && idle.viewAccess == editing.viewAccess,
                                        "Edit/Finish sketch moved the side controls: size=\(size) browser=\(browser) mirrored=\(railRight)")
                            for layout in [idle, editing] {
                                try require(layout.navigation.minY == layout.viewAccess.maxY + 8,
                                            "navigation is not directly below View")
                                try require(layout.topBar.isEmpty || (!layout.topBar.intersects(layout.viewAccess) && !layout.topBar.intersects(layout.rail) && !layout.topBar.intersects(layout.navigation)),
                                            "sketch header overlaps a side control: size=\(size) browser=\(browser) mirrored=\(railRight) header=\(layout.topBar) rail=\(layout.rail) navigation=\(layout.navigation) view=\(layout.viewAccess)")
                                try require(!layout.rail.intersects(layout.browserAccess) && !layout.rail.intersects(layout.viewAccess) && !layout.rail.intersects(layout.featureHistory),
                                            "centred tool rail covers another control")
                            }
                            if size.height >= 760 {
                                for content in [CGFloat(192), 460] {
                                    if content == 460 && size.width < 600 { continue }
                                    let layout = resolve(header: 164, content: content)
                                    let availableHeight = size.height - (expanded ? (largeText ? 84 : 60) : 0)
                                    try require(layout.rail.height == content && layout.rail.midY == availableHeight / 2,
                                                "tool rail is not vertically centred as its content changes: size=\(size) large=\(largeText) mirrored=\(railRight) browser=\(browser) expanded=\(expanded) content=\(content) rail=\(layout.rail) settings=\(layout.settingsAccess)")
                                }
                            }
                            try require(idle.canvas == editing.canvas, "sketch header changed rendering/picking coordinates")
                            cases += 1
                        }
                    }
                }
            }
        }
        // Floating panels must not resize the viewport. Only an explicitly
        // pinned wide browser consumes content width; closing it restores it.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 1024, height: 700),
                     CGSize(width: 834, height: 1140), CGSize(width: 600, height: 420),
                     CGSize(width: 390, height: 760), CGSize(width: 320, height: 340)] {
            for largeText in [false, true] {
                for railRight in [false, true] {
                    let closed = WorkspaceLayout.resolve(size: size, browser: false, inspector: false, railRight: railRight, largeText: largeText)
                    try require(closed.canvas == CGRect(origin: .zero, size: size), "closed chrome consumes model space")
                    try require(closed.canvas.width >= size.width * 0.8, "floating workspace misses viewport width target")
                    try require(closed.rail.width >= 44 && closed.rail.width <= 56, "icon rail loses touch width")
                    try require(closed.topBar.width < size.width && closed.topBar.height < 100, "floating header became a full-width banner")
                    for panels in [(true, false), (false, true)] {
                        let opened = WorkspaceLayout.resolve(size: size, browser: panels.0, inspector: panels.1, railRight: railRight, largeText: largeText)
                        try require(opened.canvas == closed.canvas, "floating panel rebases rendering or picking")
                        try require(!opened.compact, "floating panel incorrectly owns a full-screen modal scrim")
                        for frame in [opened.topBar, opened.status, opened.rail, opened.navigation, opened.history, opened.browserAccess] + [opened.browser, opened.inspector].compactMap({ $0 }) {
                            try require(CGRect(origin: .zero, size: size).contains(frame), "floating chrome escaped a resized window")
                        }
                    }
                    let pinned = WorkspaceLayout.resolve(size: size, browser: true, inspector: false, railRight: railRight, largeText: largeText, pinnedBrowser: true)
                    if size.width >= (largeText ? 1180 : 1000), let browser = pinned.browser {
                        try require(pinned.canvas.width >= 360 && !pinned.canvas.intersects(browser), "pinning covers the remaining viewport")
                    } else { try require(pinned.canvas == closed.canvas, "narrow pin preference consumes viewport") }
                    cases += 1
                }
            }
        }
        for size in [CGSize.zero, CGSize(width: 1, height: 1), CGSize(width: 44, height: 55), CGSize(width: -10, height: CGFloat.infinity)] {
            let layout = WorkspaceLayout.resolve(size: size, browser: true, inspector: true, railRight: true, largeText: true)
            for frame in [layout.topBar, layout.status, layout.rail, layout.canvas, layout.navigation, layout.history] {
                try require(frame.width.isFinite && frame.height.isFinite && frame.width >= 0 && frame.height >= 0, "invalid floating drawable")
            }
        }
        // Bottom controls use the home-indicator area by default. Top/side
        // insets, the keyboard boundary and the previous spacing remain usable.
        for size in [CGSize(width: 1366, height: 1024), CGSize(width: 1194, height: 834), CGSize(width: 834, height: 1194),
                     CGSize(width: 600, height: 420), CGSize(width: 390, height: 844)] {
            for keyboard in [false, true] {
                let viewport = CGRect(x: 0, y: 0, width: size.width, height: size.height - (keyboard ? 300 : 0))
                let safe = CGRect(x: 12, y: 24, width: size.width - 24, height: size.height - 44)
                let oldChrome = CGRect(x: safe.minX, y: safe.minY, width: safe.width,
                                    height: max(0, min(safe.maxY, viewport.maxY) - safe.minY))
                let chrome = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: viewport)
                try require(chrome.minX == safe.minX && chrome.minY == safe.minY && chrome.width == safe.width,
                            "bottom extension changed top/side system insets")
                try require(chrome.maxY == viewport.maxY, "bottom safe area is still reserved for chrome")
                let restored = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: viewport, useBottomSafeArea: false)
                try require(restored == oldChrome, "bottom spacing preference does not restore the previous bounds")
                for available in [chrome, restored] {
                    for compactChrome in [false, true] {
                        for historyExpanded in [false, true] {
                            let layout = WorkspaceLayout.resolve(size: available.size, browser: true, inspector: true,
                                railRight: false, largeText: false, compactChrome: compactChrome, historyExpanded: historyExpanded)
                                .placed(in: available, viewport: viewport)
                            try require(layout.featureHistory.maxY == available.maxY - 8,
                                        "history does not use the available bottom space")
                            try require(layout.featureHistory.intersects(safe) && viewport.contains(layout.featureHistory),
                                        "history escaped the window/keyboard boundary")
                            try require(layout.topBar.minY >= safe.minY, "header moved under the status bar")
                            cases += 1
                        }
                    }
                }
                for railRight in [false, true] {
                    for largeText in [false, true] {
                        let closed = WorkspaceLayout.resolve(size: chrome.size, browser: false, inspector: false,
                            railRight: railRight, largeText: largeText).placed(in: chrome, viewport: viewport)
                        try require(closed.canvas == viewport, "safe area leaves unused viewport strips")
                        for panel in [(false, false), (true, false), (true, true)] {
                            let layout = WorkspaceLayout.resolve(size: chrome.size, browser: panel.0, inspector: true,
                                railRight: railRight, largeText: largeText, pinnedBrowser: panel.1).placed(in: chrome, viewport: viewport)
                            try require(layout.canvas.minY == viewport.minY && layout.canvas.maxY == viewport.maxY,
                                        "panel leaves top or bottom viewport strips")
                            try require(viewport.contains(layout.canvas), "placed viewport escaped window/keyboard bounds")
                            for frame in [layout.topBar, layout.status, layout.rail, layout.navigation, layout.history, layout.browserAccess] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                                try require(chrome.contains(frame), "full-window layout moved controls outside usable bounds")
                            }
                            if panel.1, chrome.width >= (largeText ? 1180 : 1000), let browser = layout.browser {
                                try require(!layout.canvas.intersects(browser), "full-window expansion covers pinned browser")
                            } else { try require(layout.canvas == closed.canvas, "floating panel changes full-window picking bounds") }
                            cases += 1
                        }
                    }
                }
            }
        }
        for width: CGFloat in [600, 834, 1194, 1366] {
            for topInset: CGFloat in [0, 24, 50, 80] {
                for largeText in [false, true] {
                    for browser in [false, true] {
                        let viewport = CGRect(x: 0, y: 0, width: width, height: 700)
                        let chrome = CGRect(x: 0, y: topInset, width: width, height: 700 - topInset)
                        let source = WorkspaceLayout.resolve(size: chrome.size, browser: browser, inspector: true,
                            railRight: false, largeText: largeText)
                        let layout = source.placed(in: chrome, viewport: viewport)
                        try require(layout.topBar.minY == chrome.minY + 8,
                                    "floating document header lost its top safe-area spacing")
                        for frame in [layout.rail, layout.navigation, layout.browserAccess, layout.viewAccess] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                            try require(!layout.topBar.intersects(frame), "document header covers another control")
                        }
                        cases += 1
                    }
                }
            }
        }
        let numericPanel = WorkspaceLayout.resolve(size: CGSize(width: 1194, height: 790), browser: false, inspector: true,
                                                   railRight: false, largeText: false, inspectorContentHeight: 500, navigationContentHeight: 146)
        try require(numericPanel.inspector?.height == 500, "simple numeric editor became a full-height inspector")
        try require(numericPanel.navigation.height == 146, "navigation surface retains unused permanent space")
        // The Properties popup follows the icon rather than a fixed screen edge.
        // Include safe-area origins, mirrored toolbars and keyboard-sized bounds.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 744, height: 790), CGSize(width: 320, height: 260)] {
            for origin in [CGPoint.zero, CGPoint(x: 24, y: 50)] {
                let container = CGRect(origin: origin, size: size)
                for right in [false, true] {
                    for sourceY in [container.minY + 24, container.midY, container.maxY - 68] {
                        let source = CGRect(x: right ? container.maxX - 52 : container.minX + 8,
                                            y: sourceY, width: 44, height: 44)
                        for height: CGFloat in [180, 620, 760] {
                            guard let popup = InspectorPopoverLayout.resolve(container: container, source: source,
                                preferredSize: CGSize(width: 380, height: height)) else {
                                throw NSError(domain: "PropertiesPopup", code: 1)
                            }
                            try require(container.insetBy(dx: 8, dy: 8).contains(popup.frame), "Properties popup escaped usable bounds")
                            try require(!popup.frame.intersects(source), "Properties popup covers its button")
                            try require(popup.tip.y == source.midY, "Properties pointer missed its icon vertically")
                            try require(abs(popup.tip.x - (right ? source.minX - 2 : source.maxX + 2)) < 0.5,
                                        "Properties pointer detached from its icon")
                            try require(popup.baseStart.y >= popup.frame.minY + 14 && popup.baseEnd.y <= popup.frame.maxY - 14,
                                        "Properties pointer overlaps a rounded corner")
                            let moved = source.offsetBy(dx: 0, dy: sourceY == container.midY ? 8 : -8)
                            let following = InspectorPopoverLayout.resolve(container: container, source: moved,
                                preferredSize: CGSize(width: 380, height: height))
                            try require(following?.tip.y == moved.midY, "Properties pointer did not follow toolbar scrolling")
                            cases += 1
                        }
                    }
                }
            }
        }
        for source in [CGRect(x: -100, y: 20, width: 44, height: 44), CGRect(x: 10, y: 10, width: 0, height: 44),
                       CGRect(x: CGFloat.nan, y: 10, width: 44, height: 44)] {
            try require(InspectorPopoverLayout.resolve(container: CGRect(x: 0, y: 0, width: 600, height: 400),
                source: source, preferredSize: CGSize(width: 320, height: 620)) == nil,
                "Properties accepted a missing or invalid anchor")
        }
        for width: CGFloat in [320, 390, 500, 744] {
            for labels in [false, true] {
                for large in [false, true] {
                    let container = CGRect(x: 0, y: 24, width: width, height: 450)
                    let workspace = WorkspaceLayout.resolve(size: container.size, browser: false, inspector: true,
                        railRight: false, largeText: large, toolLabels: labels).placed(in: container, viewport: container)
                    let source = CGRect(x: workspace.navigation.maxX - 44, y: workspace.navigation.minY + 54, width: 44, height: 44)
                    let popup = InspectorPopoverLayout.resolve(container: container, source: source,
                        preferredSize: CGSize(width: large ? 380 : 320, height: 620))
                    try require((popup?.frame.width ?? 0) >= 248, "labelled rails collapsed Properties in a narrow window")
                    cases += 1
                }
            }
        }
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 744, height: 790), CGSize(width: 500, height: 400)] {
            for right in [false, true] {
                for large in [false, true] {
                    let closed = WorkspaceLayout.resolve(size: size, browser: false, inspector: false, railRight: right, largeText: large)
                    let opened = WorkspaceLayout.resolve(size: size, browser: false, inspector: true, railRight: right, largeText: large,
                                                         inspectorContentHeight: 620, inspectorPreferredWidth: 380)
                    try require(closed.canvas == opened.canvas, "compact inspector changed the Metal picking/camera bounds")
                    if let panel = opened.inspector {
                        try require(CGRect(origin: .zero, size: size).contains(panel), "compact inspector escaped a narrow/keyboard-reduced window")
                        try require(panel.width <= 380, "compact inspector exceeded its requested readable width")
                    }
                }
            }
        }
        try require(WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: false, numericEditActive: false), "document shortcuts unavailable at rest")
        try require(!WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: true, numericEditActive: false), "text undo routes to document")
        try require(!WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: false, numericEditActive: true), "numeric draft permits unrelated history action")
        // Scrubbing snaps in content coordinates and preserves the final Pencil
        // position when evaluation is slower than the incoming drag samples.
        let centres: [CGFloat] = [30, 78, 126]
        for (x, position) in [(CGFloat(-100), 0), (8, 0), (31, 1), (80, 2), (140, 3), (1000, 3)] {
            try require(HistoryScrubGeometry.position(at: x, centres: centres) == position, "history drag snapped to the wrong feature gap")
            try require(HistoryScrubGeometry.position(at: x + 200, centres: centres.map { $0 + 200 }) == position, "scroll offset changed the dragged feature boundary")
        }
        try require(HistoryScrubGeometry.position(at: .nan, centres: centres) == nil, "nonfinite marker contact was accepted")
        try require(HistoryScrubGeometry.position(at: 10, centres: []) == nil, "empty history exposed a draggable boundary")
        try require(HistoryScrubGeometry.position(at: 10, centres: [30, 20]) == nil, "unordered feature frames were accepted")
        var scrub = HistoryScrubQueue()
        scrub.begin(at: 3); scrub.move(to: 2)
        guard let firstScrub = scrub.next() else { throw NSError(domain: "HistoryScrub", code: 1) }
        scrub.move(to: 1); scrub.move(to: 0); scrub.end()
        try require(scrub.next() == nil, "a drag queued multiple concurrent evaluations")
        scrub.complete(firstScrub, succeeded: true)
        guard let finalScrub = scrub.next() else { throw NSError(domain: "HistoryScrub", code: 2) }
        try require(finalScrub.position == 0, "Pencil lift lost its latest requested history position")
        try require(!scrub.complete(firstScrub, succeeded: true), "an old completion accepted a second time")
        scrub.complete(finalScrub, succeeded: true)
        try require(scrub.active, "marker stopped tracking before the authoritative workspace acknowledged it")
        scrub.acknowledge(0)
        try require(!scrub.active, "final marker position never settled")
        // Reversing to the starting position must still run after a slower
        // earlier request, even if the cached workspace still reports that start.
        scrub.begin(at: 3); scrub.move(to: 1)
        guard let reverse = scrub.next() else { throw NSError(domain: "HistoryScrub", code: 3) }
        scrub.move(to: 3); scrub.end(); scrub.complete(reverse, succeeded: true); scrub.acknowledge(3)
        guard let returnToStart = scrub.next() else { throw NSError(domain: "HistoryScrub", code: 4) }
        try require(returnToStart.position == 3, "stale workspace echo discarded the final reverse drag")
        scrub.cancel(); scrub.begin(at: 0); scrub.move(to: 2)
        guard let replacement = scrub.next() else { throw NSError(domain: "HistoryScrub", code: 5) }
        try require(!scrub.complete(returnToStart, succeeded: true) && scrub.inFlight == replacement, "completion from a cancelled document moved its replacement")
        scrub.complete(replacement, succeeded: false)
        try require(!scrub.active && scrub.next() == nil, "failed timeline command continued the drag")
        // Playback must show every evaluated stage, including the empty start
        // when replaying a finished model. Slow evaluations cannot queue ahead.
        var playback = HistoryPlaybackQueue()
        playback.begin(at: 3, count: 3)
        for position in 0...3 {
            guard let step = playback.next() else { throw NSError(domain: "HistoryPlayback", code: 1) }
            try require(step.position == position && playback.next() == nil, "playback skipped a stage or queued concurrent evaluations")
            try require(playback.active, "playback stopped before the stage was presented")
            try require(playback.complete(step, succeeded: true), "presented playback stage was rejected")
            try require(!playback.complete(step, succeeded: true), "playback accepted a duplicate callback")
        }
        try require(!playback.active && playback.next() == nil, "playback did not stop at the end")
        playback.begin(at: 1, count: 3)
        guard let paused = playback.next() else { throw NSError(domain: "HistoryPlayback", code: 2) }
        try require(paused.position == 2, "playback did not resume from the current marker")
        playback.cancel(); playback.begin(at: 2, count: 3)
        guard let resumed = playback.next() else { throw NSError(domain: "HistoryPlayback", code: 3) }
        try require(resumed.position == 3 && !playback.complete(paused, succeeded: true) && playback.inFlight == resumed,
                    "a paused run's late callback changed its replacement")
        playback.complete(resumed, succeeded: false)
        try require(!playback.active && playback.next() == nil, "failed playback continued")
        playback.begin(at: 0, count: 0)
        try require(!playback.active && playback.next() == nil, "empty history allowed playback")
        playback.begin(at: 0, count: 1)
        guard let only = playback.next() else { throw NSError(domain: "HistoryPlayback", code: 4) }
        try require(only.position == 1, "single-feature playback missed its final stage")
        playback.complete(only, succeeded: true)
        try require(!playback.active, "single-feature playback never finished")
        // A long View page must scroll above History, including in short windows;
        // a short page should retain its natural height without empty space.
        for container in [CGRect(x: 0, y: 24, width: 1366, height: 976),
                          CGRect(x: 0, y: 24, width: 1024, height: 720),
                          CGRect(x: 0, y: 24, width: 390, height: 400)] {
            let source = CGRect(x: container.maxX - 100, y: container.minY + 8, width: 88, height: 44)
            let large = ViewPopoverLayout.size(contentHeight: 1400, container: container, source: source)
            try require(large.height <= 560 && source.maxY + large.height + 80 <= container.maxY,
                        "View covered the workspace bottom controls")
            try require(large.width <= container.width - 24, "View exceeded a narrow window")
            let short = ViewPopoverLayout.size(contentHeight: 180, container: container, source: source)
            try require(short.height == 180, "short View page expanded unnecessarily")
        }
        // Decode the existing Rust viewport projection, including automatic
        // effective visibility; every subset must advertise the correct action.
        for mask in 0..<128 {
            let visible = (0..<7).map { mask & (1 << $0) != 0 }
            let json = try JSONSerialization.data(withJSONObject: ["result": [
                "origin": ["visible": visible, "choosing": mask % 2 == 0],
                "grid": ["visible": true, "vertical": mask % 3 == 0, "integrated_axes": mask % 2 == 0], "planar": false, "camera": ["fov": 0]
            ]])
            let projection = try JSONDecoder().decode(ViewControlsPresentation.Envelope.self, from: json).result
            let expected: ViewControlsPresentation.Visibility = mask == 0 ? .none : (mask == 127 ? .all : .some)
            try require(projection.visibility == expected, "reference master lost an effective mixed state")
            try require(projection.masterTarget == (mask != 127), "reference master must show every mixed or hidden set")
            for (index, item) in ["O", "X", "Y", "Z", "XY", "XZ", "YZ"].enumerated() {
                try require(projection.originVisible(item) == visible[index], "individual reference did not match the master source")
            }
            try require(projection.grid.visible, "reference projection changed the independent grid")
            try require(projection.grid.vertical == (mask % 3 == 0), "vertical grid preference did not decode from authoritative viewport")
            try require(projection.grid.integrated_axes == (mask % 2 == 0), "grid axis preference did not decode from authoritative viewport")
            cases += 1
        }
        // Selected View buttons follow the actual camera, including orbit and
        // roll away from a standard orientation, rather than the last button.
        let orientations: [(String, Double, Double)] = [
            ("front", 0, 0), ("back", .pi, 0), ("left", .pi / 2, 0), ("right", -.pi / 2, 0),
            ("top", 0, .pi / 2 - 0.000001), ("bottom", 0, -.pi / 2 + 0.000001),
            ("isometric", -.pi / 4, 0.6154797086703874)
        ]
        for (name, yaw, pitch) in orientations {
            for fov in [0.0, 0.6] {
                let cameraJSON = try JSONSerialization.data(withJSONObject: ["fov": fov, "yaw": yaw + 2 * Double.pi, "pitch": pitch, "roll": 0])
                let camera = try JSONDecoder().decode(ViewControlsPresentation.Camera.self, from: cameraJSON)
                try require(camera.standardView == name, "View selection does not match native camera orientation")
                cases += 1
            }
        }
        for values in [["fov": 0.0, "yaw": 0.3, "pitch": 0.2, "roll": 0.0],
                       ["fov": 0.0, "yaw": 0.0, "pitch": 0.0, "roll": 0.2], ["fov": 0.0]] {
            let json = try JSONSerialization.data(withJSONObject: values)
            let camera = try JSONDecoder().decode(ViewControlsPresentation.Camera.self, from: json)
            try require(camera.standardView == nil, "free-orbit or unavailable camera falsely selected a standard View")
        }
        // Long translations and Dynamic Type enlarge just the labelled controls.
        let ordinaryViewLayout = WorkspaceLayout.resolve(size: CGSize(width: 1194, height: 790), browser: false,
            inspector: false, railRight: false, largeText: false, historyToggleWidth: 112, viewButtonSize: CGSize(width: 96, height: 52))
        let largeViewLayout = WorkspaceLayout.resolve(size: CGSize(width: 1194, height: 790), browser: false,
            inspector: false, railRight: false, largeText: false, historyToggleWidth: 220, viewButtonSize: CGSize(width: 180, height: 52))
        try require(ordinaryViewLayout.rail == largeViewLayout.rail && ordinaryViewLayout.canvas == largeViewLayout.canvas &&
                    ordinaryViewLayout.topBar == largeViewLayout.topBar && ordinaryViewLayout.browserAccess == largeViewLayout.browserAccess,
                    "View/History labels moved the left rail, document header or rendering coordinates")
        try require(largeViewLayout.featureHistory.width == 220 && largeViewLayout.viewAccess.width == 180 &&
                    largeViewLayout.navigation.width == ordinaryViewLayout.navigation.width,
                    "label sizing discarded measured text width or widened the navigation icons")
        // History starts as one touch target. Its expanded strip stays above the
        // keyboard, clear of chrome, and never rebases the floating Metal view.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 834, height: 1140),
                     CGSize(width: 390, height: 420), CGSize(width: 320, height: 240)] {
            for compactChrome in [false, true] {
                for largeText in [false, true] {
                    for railRight in [false, true] {
                        for browser in [false, true] {
                            let closed = WorkspaceLayout.resolve(size: size, browser: browser, inspector: !browser,
                                railRight: railRight, largeText: largeText, compactChrome: compactChrome)
                            let opened = WorkspaceLayout.resolve(size: size, browser: browser, inspector: !browser,
                                railRight: railRight, largeText: largeText, compactChrome: compactChrome, historyExpanded: true)
                            let bounds = CGRect(origin: .zero, size: size)
                            try require(closed.featureHistory.width == 112 && closed.featureHistory.height >= 44, "collapsed history does not fit its text and icon")
                            try require(opened.featureHistory.width >= size.width - 16, "expanded history does not expose the full strip")
                            for layout in [closed, opened] {
                                try require(bounds.contains(layout.featureHistory), "history escaped the keyboard-reduced window")
                                if compactChrome {
                                    try require(bounds.contains(layout.viewAccess), "View escaped the available window")
                                    for other in [layout.topBar, layout.navigation, layout.browserAccess, layout.rail] where !other.isEmpty {
                                        try require(!layout.viewAccess.intersects(other), "standalone View overlaps other chrome: size=\(size) railRight=\(railRight) browser=\(browser) expanded=\(layout.featureHistory.width > 112) view=\(layout.viewAccess) other=\(other)")
                                    }
                                    try require(layout.viewAccess.maxY <= layout.navigation.minY, "View is not above the navigation controls")
                                }
                                for frame in [layout.topBar, layout.rail, layout.navigation, layout.history, layout.status] + [layout.browser, layout.inspector].compactMap({ $0 }) {
                                    try require(!frame.intersects(layout.featureHistory), "history covers chrome: size=\(size) floating=\(compactChrome) large=\(largeText) railRight=\(railRight) browser=\(browser) frame=\(frame) history=\(layout.featureHistory)")
                                }
                            }
                            if compactChrome { try require(opened.canvas == closed.canvas, "expanding history changed rendering/picking coordinates") }
                            cases += 1
                        }
                    }
                }
            }
        }
        // A long or mirrored toolbar must leave the standalone Settings gear
        // tappable above History, including when captions move undo/redo up.
        for size in [CGSize(width: 1194, height: 790), CGSize(width: 834, height: 1140),
                     CGSize(width: 390, height: 420), CGSize(width: 320, height: 240)] {
            for railRight in [false, true] {
                for largeText in [false, true] {
                    for labels in [false, true] {
                        for expanded in [false, true] {
                            let source = WorkspaceLayout.resolve(size: size, browser: true, inspector: true,
                                railRight: railRight, largeText: largeText, railContentHeight: 2000,
                                navigationContentHeight: 2000, historyExpanded: expanded,
                                toolLabels: labels, historyActionsWidth: labels ? 300 : 100)
                            let chrome = CGRect(x: 12, y: 24, width: size.width, height: size.height)
                            let layout = source.placed(in: chrome, viewport: chrome)
                            try require(chrome.contains(layout.settingsAccess) &&
                                        layout.settingsAccess.width == ToolLabels.railWidth(enabled: labels, largeText: largeText) &&
                                        layout.settingsAccess.height == min(52, layout.featureHistory.height),
                                        "Settings lost its toolbar caption space, row height or safe-area placement")
                            let rightRail = railRight ? layout.rail : layout.navigation
                            try require(layout.settingsAccess.maxX == rightRail.maxX,
                                        "Settings icon column is not aligned with the right toolbar")
                            try require(layout.settingsAccess.maxX == layout.featureHistory.maxX && layout.settingsAccess.maxY + 8 == layout.featureHistory.minY,
                                        "Settings is not at the right edge above History")
                            for frame in [layout.rail, layout.navigation, layout.history, layout.featureHistory] where !frame.isEmpty {
                                try require(!frame.intersects(layout.settingsAccess), "toolbar or history covers Settings")
                            }
                            cases += 1
                        }
                    }
                }
            }
        }
        try require(!WorkspaceFocusPolicy.viewportInputEnabled(modalPresented: true, textEntryActive: false), "dismissal tap can reach viewport")
        try require(!WorkspaceFocusPolicy.viewportInputEnabled(modalPresented: false, textEntryActive: true), "typing leaves viewport active")
        try require(WorkspaceFocusPolicy.viewportInputEnabled(modalPresented: false, textEntryActive: false), "viewport unavailable at rest")
        // These fixtures reproduce the generic command envelope returned by the
        // real C ABI, including the command-value layer and sibling viewport data.
        struct ExpressionValue: Decodable { let ok: Bool; let value: Double?; let error: String? }
        struct DependentsValue: Decodable { let deleted_with_it: [String]; let would_fail: [String] }
        let expressionJSON = Data(#"{"ok":true,"result":{"command":{"value":{"ok":true,"value":25.4,"error":null},"document_id":"fixture","revision":2,"geometry_revision":1,"changed":false},"viewport":{"preview":false}}}"#.utf8)
        let expression = try JSONDecoder().decode(EngineCommandEnvelope<ExpressionValue>.self, from: expressionJSON).result.command.value
        try require(expression.ok && expression.value == 25.4, "native expression command value was not decoded")
        let invalidJSON = Data(#"{"ok":true,"result":{"command":{"value":{"ok":false,"value":null,"error":"incomplete expression"}},"viewport":{}}}"#.utf8)
        let invalid = try JSONDecoder().decode(EngineCommandEnvelope<ExpressionValue>.self, from: invalidJSON).result.command.value
        try require(!invalid.ok && invalid.value == nil && invalid.error == "incomplete expression", "expression validation result was lost")
        let dependentsJSON = Data(#"{"ok":true,"result":{"command":{"value":{"deleted_with_it":["Extrusion1"],"would_fail":["Fillet1"]}},"viewport":{}}}"#.utf8)
        let dependents = try JSONDecoder().decode(EngineCommandEnvelope<DependentsValue>.self, from: dependentsJSON).result.command.value
        try require(dependents.deleted_with_it == ["Extrusion1"] && dependents.would_fail == ["Fillet1"], "native dependency command value was not decoded")
        let committedJSON = Data(#"{"ok":true,"result":{"worked":true,"committed":true,"viewport":{}}}"#.utf8)
        let committedWork = try JSONDecoder().decode(SketchToolWorkEnvelope.self, from: committedJSON).result
        try require(committedWork.accepts(commit: true) && !committedWork.accepts(commit: false), "commit result cannot be confused with preview")
        let previewJSON = Data(#"{"ok":true,"result":{"worked":true,"committed":false,"viewport":{}}}"#.utf8)
        let previewWork = try JSONDecoder().decode(SketchToolWorkEnvelope.self, from: previewJSON).result
        try require(previewWork.accepts(commit: false) && !previewWork.accepts(commit: true), "preview result cannot be reported as applied")
        for cancelledJSON in [#"{"ok":true,"result":{"worked":false}}"#, #"{"ok":true,"result":{"discarded":true}}"#] {
            let work = try JSONDecoder().decode(SketchToolWorkEnvelope.self, from: Data(cancelledJSON.utf8)).result
            try require(!work.accepts(commit: true) && !work.accepts(commit: false), "cancelled or stale work reported success")
        }
        // Production modelling forms edit opaque native definitions. Nested
        // expression edits must preserve extent mode and references exactly;
        // large native integer IDs must survive JSON without Double rounding.
        let definitionJSON = Data(#"{"extent":{"type":"distance","distance":"width / 2"},"target":{"feature":18446744073709551615,"face":2},"sections":[{"sketch":9007199254740993,"profiles":[1]}]}"#.utf8)
        let definition = try JSONDecoder().decode([String: PresentationJSON].self, from: definitionJSON)
        try require(PresentationJSON.parameter("extent.distance", in: definition) == .string("width / 2"), "original expression was normalised")
        let draft = PresentationJSON.setting("extent.distance", value: .string("width / 2 + 1 mm"), in: definition)
        try require(PresentationJSON.parameter("extent.distance", in: draft) == .string("width / 2 + 1 mm"), "nested expression did not update")
        try require(PresentationJSON.parameter("extent.type", in: draft) == .string("distance"), "extent mode was replaced")
        try require(draft["extent.distance"] == nil && draft["target"] == definition["target"] && draft["sections"] == definition["sections"], "draft corrupted opaque native references")
        try require(PresentationJSON.parameter("extent.distance", in: definition) == .string("width / 2"), "draft mutated original definition")
        let turns: [String: PresentationJSON] = ["rotation_steps": .array([
            .object(["axis": .array([.number(1), .number(0), .number(0)]), "angle": .string("firstTurn")]),
            .object(["axis": .array([.number(0), .number(1), .number(0)]), "angle": .string("30 deg")])
        ])]
        let revised = PresentationJSON.setting("rotation_steps.1.angle", value: .string("-20 deg"), in: turns)
        try require(PresentationJSON.parameter("rotation_steps.1.angle", in: revised) == .string("-20 deg") &&
                    PresentationJSON.parameter("rotation_steps.0", in: revised) == PresentationJSON.parameter("rotation_steps.0", in: turns) &&
                    PresentationJSON.parameter("rotation_steps.1.axis", in: revised) == PresentationJSON.parameter("rotation_steps.1.axis", in: turns),
                    "editing a saved rotation changed its axis or an earlier turn")
        try require(PresentationJSON.setting("rotation_steps.9.angle", value: .string("0 deg"), in: turns) == turns,
                    "an invalid rotation index damaged the saved turns")
        let exactJSON = try JSONSerialization.data(withJSONObject: draft.mapValues(\.value), options: [.sortedKeys])
        let roundTrip = try JSONDecoder().decode([String: PresentationJSON].self, from: exactJSON)
        try require(roundTrip == draft && PresentationJSON.parameter("target.feature", in: roundTrip) == .unsignedInteger(UInt64.max), "native integer reference did not round-trip")
        try require(draft != definition, "changed expressions could reuse old preview eligibility")
        // Preview validation follows the exact draft revision. UIKit owns raw
        // text and selection; the policy never parses or normalises expressions.
        var queuedPreviews: [DispatchWorkItem] = []
        var previewValues: [Int] = []
        var frameRead = PresentationRead.idle
        try require(frameRead.begin(), "first frame must start immediately")
        try require(!frameRead.begin() && !frameRead.begin(), "foreground requests must coalesce behind an old frame")
        try require(frameRead.finish(), "completing an old frame must preserve the foreground request")
        try require(frameRead.begin() && !frameRead.finish(), "one foreground frame must drain all pending requests")

        let debouncer = DraftPreviewDebouncer { queuedPreviews.append($0) }
        debouncer.schedule { previewValues.append(1) }
        debouncer.schedule { previewValues.append(2) }
        queuedPreviews.forEach { $0.perform() }; queuedPreviews.removeAll()
        try require(previewValues == [2], "rapid draft edits evaluated superseded previews")
        debouncer.schedule { previewValues.append(3) }
        debouncer.cancel()
        queuedPreviews.forEach { $0.perform() }; queuedPreviews.removeAll()
        try require(previewValues == [2], "Apply or Cancel allowed a delayed preview to run")
        debouncer.schedule { previewValues.append(4) }
        queuedPreviews.forEach { $0.perform() }
        try require(previewValues == [2, 4], "a new draft could not preview after cancellation")
        var extrusionDelay = ExtrusionDragPreviewDelay()
        let start = DispatchTime(uptimeNanoseconds: 1_000_000_000)
        let firstDepth = ExtrusionDragPreviewDelay.Proposal(modelToken: 1, version: 1)
        let nextDepth = ExtrusionDragPreviewDelay.Proposal(modelToken: 1, version: 2)
        let nextTool = ExtrusionDragPreviewDelay.Proposal(modelToken: 2, version: 2)
        try require(extrusionDelay.waitUntil(firstDepth, now: start) == start + .milliseconds(100), "a moving extrusion started exact CAD immediately")
        try require(extrusionDelay.waitUntil(nextDepth, now: start + .milliseconds(60)) == start + .milliseconds(160), "a newer depth inherited the earlier deadline")
        try require(extrusionDelay.waitUntil(nextDepth, now: start + .milliseconds(100)) == start + .milliseconds(160), "polling postponed a stationary preview")
        try require(extrusionDelay.waitUntil(nextDepth, now: start + .milliseconds(160)) == nil, "a stationary depth never evaluated")
        try require(extrusionDelay.waitUntil(nextTool, now: start + .milliseconds(170)) == start + .milliseconds(270), "a replacement draft inherited the previous depth")
        try require(extrusionDelay.waitUntil(nil, now: start + .milliseconds(171)) == nil && extrusionDelay.proposal == nil, "lift or cancellation waited for an old timer")
        try require(NumericEntryPreference.popupFirst(nil), "numeric fields must open the popup by default")
        try require(NumericEntryPreference.popupFirst(true), "saved numeric popup preference was ignored")
        try require(!NumericEntryPreference.popupFirst(false), "native keyboard compatibility preference was ignored")
        var numericDraft = NumericDraftValidation()
        try require(!numericDraft.isValidated, "a new numeric draft was already validated")
        let originalNumericRevision = numericDraft.revision
        numericDraft.changed() // a fast edit while the first preview is pending
        try require(!numericDraft.complete(revision: originalNumericRevision, valid: true), "an older preview validated newer numeric input")
        try require(!numericDraft.isValidated, "a stale numeric preview validated newer input")
        let currentNumericRevision = numericDraft.revision
        try require(numericDraft.complete(revision: currentNumericRevision, valid: true) && numericDraft.isValidated, "the current numeric preview did not enable Apply")
        numericDraft.changed() // edit away, then back to exactly the original text
        numericDraft.changed()
        try require(!numericDraft.complete(revision: currentNumericRevision, valid: true) && !numericDraft.isValidated, "retyping old text reused its earlier validation")
        try require(numericDraft.complete(revision: numericDraft.revision, valid: false) && !numericDraft.isValidated, "invalid expression enabled Apply")
        try require(numericDraft.complete(revision: numericDraft.revision, valid: true) && numericDraft.isValidated, "correcting an invalid expression did not recover validation")
        try require(!numericDraft.complete(revision: originalNumericRevision, valid: false) && numericDraft.isValidated, "a stale error removed newer validation")
        // This is the native model bridge envelope shape: real profile-selection
        // payloads, expression text, nullable feature IDs and ordered input arrays.
        // The production response decoder is generic only over the workspace body.
        struct ModelWorkspace: Decodable { let modelling: ModellingPresentation }
        struct ModelEnvelope: Decodable { let result: ModellingResponse<ModelWorkspace> }
        let modelJSON = Data(#"{"ok":true,"result":{"token":11,"operation":"solid.extrude","feature":null,"params":{"profile":{"sketch":7,"profiles":[{"curves":["l1","l2","l3","l4"]}]},"distance":"height / 2","direction":"positive","operation":"new_body","target":null},"fields":[{"key":"profile","label":"Profile","kind":"reference","options":[{"label":"Sketch · region 1","value":{"sketch":7,"profiles":[{"curves":["l1","l2","l3","l4"]}]}}]},{"key":"distance","label":"Distance","kind":"expression","options":[],"units":"mm"},{"key":"direction","label":"Direction","kind":"choice","options":[{"label":"positive","value":"positive"}]},{"key":"sections","label":"Ordered sections","kind":"references","options":[]}],"valid":true,"workspace":{"modelling":{"tools":[{"id":"solid.extrude","label":"cmd.solid.extrude"}],"timeline":[{"id":7,"name":"Sketch","kind":"Sketch","order":0,"suppressed":false,"error":null,"warning":null,"stale":false}],"parameters":[{"name":"height","expression":"20 mm","unit":"mm","value":20}]}},"viewport":{"preview":true}}}"#.utf8)
        let model = try JSONDecoder().decode(ModelEnvelope.self, from: modelJSON).result
        try require(model.token == 11 && model.feature == nil && model.valid == true && model.operation == "solid.extrude", "native modelling context was not decoded")
        try require(model.fields?.map(\.kind) == ["reference", "expression", "choice", "references"], "modelling input field kinds were lost")
        try require(model.fields?.first?.options?.first?.value == model.params?["profile"], "real profile reference did not match its option")
        try require(model.params?["distance"] == .string("height / 2") && model.fields?[1].units == "mm", "expression or units were changed")
        let operationJSON = Data(#"{"key":"operation","label":"Operation","kind":"inline_choice","options":[{"label":"New Body","value":"new"},{"label":"Union","value":"join"},{"label":"Intersect","value":"intersect"},{"label":"Subtract","value":"cut"}]}"#.utf8)
        let operation = try JSONDecoder().decode(ModellingResponse<ModelWorkspace>.Field.self, from: operationJSON)
        try require(ModellingFormPresentation.compactToolControls(nil) && !ModellingFormPresentation.compactToolControls(false), "compact tool controls lost their default or previous presentation preference")
        for field in model.fields ?? [] {
            let placement = ModellingFormPresentation.placement(field, operation: model.operation, params: model.params ?? [:])
            let expected: ModellingFormPresentation.ControlPlacement = ["profile", "direction"].contains(field.key) ? .additional : .primary
            try require(placement == expected, "compact Extrude hid a value or an unfilled source, or expanded a populated source")
        }
        try require(ModellingFormPresentation.placement(operation, operation: model.operation, params: model.params ?? [:]) == .primary, "compact Extrude hid its operation choices")
        for (key, kind, command, params, expected) in [
            ("targets", "references", "solid.extrude", ["operation": PresentationJSON.string("new_body")], ModellingFormPresentation.ControlPlacement.additional),
            ("targets", "references", "solid.extrude", ["operation": .string("cut")], .primary),
            ("features", "references", "solid.pattern.circular", ["source_mode": .string("bodies")], .additional),
            ("bodies", "references", "solid.pattern.circular", ["source_mode": .string("features")], .additional),
            ("name", "text", "component.rename", [:], .primary),
            ("name", "text", "parameters.add", [:], .primary),
            ("copy", "choice", "solid.move", ["copy": .bool(false)], .primary),
            ("body", "choice", "solid.move", ["body": .string("Block")], .primary),
            ("name", "reference", "parameters.change", ["name": .string("length")], .primary),
            ("name", "text", "solid.box", [:], .additional)
        ] {
            let field = try JSONDecoder().decode(ModellingResponse<ModelWorkspace>.Field.self,
                from: Data("{\"key\":\"\(key)\",\"kind\":\"\(kind)\",\"label\":\"Input\"}".utf8))
            try require(ModellingFormPresentation.placement(field, operation: command, params: params) == expected, "compact controls hid a required input or showed an inactive source: " + command + "/" + key)
        }
        for (reference, dimension) in [("edges", "radius"), ("edges", "distance"), ("faces", "thickness"), ("faces", "distance")] {
            let data = Data("[{\"key\":\"\(reference)\",\"label\":\"Source\",\"kind\":\"references\"},{\"key\":\"\(dimension)\",\"label\":\"Size\",\"kind\":\"expression\",\"units\":\"mm\"}]".utf8)
            let fields = try JSONDecoder().decode([ModellingResponse<ModelWorkspace>.Field].self, from: data)
            try require(ModellingFormPresentation.usesDirectSurfaceControls(fields, compact: true), "surface tool fell back to text selectors")
            try require(!ModellingFormPresentation.usesDirectSurfaceControls(fields, compact: false), "expanded inspector lost the previous reference lists")
            let populated: [String: PresentationJSON] = [reference: .array([.string("opaque-source")])]
            let compactSource = ModellingFormPresentation.placement(fields[0], operation: "sketch.fillet", params: populated)
            try require(compactSource == (reference == "edges" ? .hidden : .additional), "populated surface inputs occupy the primary tool controls")
            for empty: PresentationJSON in [.null, .array([]), .string("")] {
                try require(ModellingFormPresentation.placement(fields[0], operation: "solid.fillet", params: [reference: empty]) == .primary, "an unfilled surface source was hidden")
            }
            try require(ModellingFormPresentation.placement(fields[1], operation: "sketch.fillet", params: populated) == .primary, "compact surface tool hid its editable value")
        }
        try require(!ModellingFormPresentation.usesDirectSurfaceControls(model.fields ?? [], compact: true), "unrelated tools acquired surface controls")
        for field in ["edges", "profile", "target", "tools"] {
            try require(ModellingFormPresentation.isPickingMultipleInputs(selectionField: field),
                        "selection changes during a preview would be dropped for \(field)")
        }
        for field: String? in [nil, "face", "faces", "plane", "unknown"] {
            try require(!ModellingFormPresentation.isPickingMultipleInputs(selectionField: field),
                        "an unrelated source acquired multiple-input picking")
        }
        for field in ["target", "tools"] {
            try require(!ModellingFormPresentation.automaticallyPreviews(selectionField: field),
                        "an automatic preview would stop multi-input picking after the first selection")
        }
        for field: String? in [nil, "edges", "faces", "profile", "plane"] {
            try require(ModellingFormPresentation.automaticallyPreviews(selectionField: field),
                        "live edge picking, single-input or ordinary forms lost their automatic preview")
        }
        for mode in ["equal", "two_distances", "angle"] {
            let params: [String: PresentationJSON] = ["chamfer_mode": .string(mode)]
            try require(ModellingFormPresentation.visibleSurfaceField("distance2", params: params) == (mode == "two_distances"), "chamfer showed an inactive second distance")
            try require(ModellingFormPresentation.visibleSurfaceField("angle", params: params) == (mode == "angle"), "chamfer showed an inactive angle")
            try require(ModellingFormPresentation.visibleSurfaceField("distance", params: params), "chamfer hid its primary numeric input")
            try require(ModellingFormPresentation.surfaceChoiceIcon(field: "chamfer_mode", value: .string(mode)) != nil, "chamfer mode lost its visual choice")
        }
        let allFields = (model.fields ?? []) + [operation]
        let ordered = InspectorPresentation.orderedFields(allFields, compact: true)
        try require(ordered.map(\.key) == ["profile", "distance", "operation", "direction", "sections"], "compact Extrude hid or reordered additional references")
        try require(ordered[2].options?.map(\.value) == [.string("new"), .string("join"), .string("intersect"), .string("cut")], "boolean presentation changed the engine's option IDs/order")
        try require(InspectorPresentation.orderedFields(allFields, compact: false).map(\.key) == ["operation", "profile", "distance", "direction", "sections"], "previous inspector ordering is unavailable")
        try require(InspectorPresentation.choiceIcon(field: "operation", value: .string("new_body")) == "body", "feature edits lost the distinct New Body icon")
        try require(InspectorPresentation.choiceIcon(field: "other", value: .string("cut")) == nil, "operation artwork was assigned to an unrelated choice")
        try require(model.workspace.modelling.timeline.first?.id == 7 && model.workspace.modelling.parameters.first?.expression == "20 mm", "feature history or named parameters were lost")
        try require(model.workspace.modelling.activeFeatureCount == 1, "older timeline payload lost its end-position fallback")
        let rolledHistory = Data(#"{"tools":[],"timeline":[{"id":7,"name":"Sketch","kind":"Sketch","order":0,"suppressed":false}],"position":0,"parameters":[]}"#.utf8)
        let history = try JSONDecoder().decode(ModellingPresentation.self, from: rolledHistory)
        try require(history.activeFeatureCount == 0 && history.timeline.count == 1, "rollback position must preserve future feature icons")
        try require(history.documentPosition(for: 1) == 1, "older timeline payload lost its document-position fallback")
        let faceHistoryJSON = Data(#"{"tools":[],"timeline":[{"id":1,"name":"Box","kind":"BoxFeature","order":0,"document_order":0,"suppressed":false},{"id":3,"name":"Extrude1","kind":"ExtrudeFeature","order":1,"document_order":2,"suppressed":false},{"id":5,"name":"Extrude2","kind":"ExtrudeFeature","order":2,"document_order":4,"suppressed":false}],"position":2,"parameters":[]}"#.utf8)
        let faceHistory = try JSONDecoder().decode(ModellingPresentation.self, from: faceHistoryJSON)
        try require(faceHistory.activeFeatureCount == 2, "internal boundaries changed the visible rollback position")
        for (visible, document) in [0, 1, 3, 5].enumerated() {
            try require(faceHistory.documentPosition(for: visible) == document, "history scrub stopped on an internal boundary")
        }
        try require(faceHistory.documentPosition(for: -1) == nil && faceHistory.documentPosition(for: 4) == nil, "invalid history positions were accepted")
        let diagnosticsJSON = Data(#"{"tools":[],"timeline":[{"id":1,"name":"Attachment","kind":"Sketch","order":0,"suppressed":false,"warning":"Face changed"},{"id":2,"name":"Round","kind":"Fillet","order":1,"suppressed":false,"error":"Radius too large","warning":"Older warning"},{"id":3,"name":"Cached cut","kind":"Cut","order":2,"suppressed":false,"stale":true},{"id":4,"name":"Suppressed","kind":"Fillet","order":3,"suppressed":true,"error":"Old error"},{"id":5,"name":"Future","kind":"Fillet","order":4,"suppressed":false,"error":"Old error"}],"position":4,"parameters":[]}"#.utf8)
        let diagnostics = try JSONDecoder().decode(ModellingPresentation.self, from: diagnosticsJSON)
        try require(diagnostics.attentionFeatures.map(\.id) == [1, 2, 3], "suppressed/future diagnostics leaked into current attention markers")
        try require(diagnostics.timeline[0].diagnosticSeverity == .warning, "a valid feature warning was promoted to an error")
        try require(diagnostics.timeline[1].diagnosticSeverity == .error && diagnostics.timeline[2].diagnosticSeverity == .error,
                    "an error or stale displayed shape was downgraded to a warning")
        try require(diagnostics.firstAttentionFeature?.id == 2, "an earlier warning hid a later failed feature")
        let warningOnly = ModellingPresentation(tools: [], timeline: [diagnostics.timeline[0]], position: nil, parameters: [])
        try require(warningOnly.firstAttentionFeature?.id == 1 && warningOnly.firstAttentionFeature?.diagnosticSeverity == .warning,
                    "warning-only documents lost their affected feature")
        let repaired = ModellingPresentation(tools: [], timeline: faceHistory.timeline, position: nil, parameters: [])
        try require(repaired.attentionFeatures.isEmpty && repaired.firstAttentionFeature == nil, "healthy features retained an attention marker")
        let finishedModelJSON = Data(#"{"ok":true,"result":{"token":null,"valid":true,"committed":true,"workspace":{"modelling":{"tools":[],"timeline":[],"parameters":[]}},"viewport":{}}}"#.utf8)
        let finishedModel = try JSONDecoder().decode(ModelEnvelope.self, from: finishedModelJSON).result
        try require(finishedModel.token == nil && finishedModel.fields == nil && finishedModel.params == nil, "completed model response requires an active form")
        struct AssemblyWorkspace: Decodable { let assembly: AssemblyPresentation }
        let assemblyJSON = Data(#"{"token":23,"operation":"joint.drive","feature":null,"params":{"joint":4,"value":"requested_angle"},"fields":[{"key":"value","label":"Angle","kind":"slider","min":-45,"max":45,"value":10,"units":"deg","options":[]}],"valid":true,"feedback":["Requested 90 deg; native limit reached at 45 deg."],"reply":{"moved":false,"reason":"The joint is not connected to grounded geometry."},"workspace":{"assembly":{"active_component":5,"active_name":"Moving arm","active_path":[9007199254740993,7],"tools":[{"id":"joint.create","label":"cmd.joint.create"}],"diagnostics":["Floating occurrence"],"actions":[{"label":"Return to root","command":"component.activate","params":{"component":0}}]}}}"#.utf8)
        let assembly = try JSONDecoder().decode(ModellingResponse<AssemblyWorkspace>.self, from: assemblyJSON)
        try require(assembly.fields?.first?.kind == "slider" && assembly.fields?.first?.min == -45 && assembly.fields?.first?.max == 45 && assembly.fields?.first?.value == 10, "joint slider bounds or current native value were lost")
        try require(assembly.feedback?.first?.contains("45 deg") == true && PresentationJSON.parameter("moved", in: { if case .object(let value) = assembly.reply { return value }; return [:] }()) == .bool(false), "no-movement feedback was presented as movement")
        try require(assembly.workspace.assembly.active_path == [9007199254740993, 7], "nested authoring path was rounded or shortened")
        try require(assembly.workspace.assembly.actions.first?.command == "component.activate" && assembly.workspace.assembly.actions.first?.params["component"] == .integer(0), "assembly action arguments changed")
        let clampedJSON = Data(#"{"token":23,"operation":"joint.drive","params":{"joint":4,"value":"75 deg"},"fields":[{"key":"value","label":"Angle","kind":"slider","min":0,"max":50,"value":50,"units":"deg"}],"valid":true,"feedback":["Native value: 50 deg"],"reply":{"moved":true,"values":[{"name":"Angle","value":50,"unit":"deg"}]},"workspace":{"assembly":{"active_component":0,"active_name":"Root","active_path":[],"tools":[],"diagnostics":[],"actions":[]}}}"#.utf8)
        let clamped = try JSONDecoder().decode(ModellingResponse<AssemblyWorkspace>.self, from: clampedJSON)
        try require(clamped.params?["value"] == .string("75 deg") && clamped.fields?.first?.value == 50 && clamped.feedback == ["Native value: 50 deg"], "clamped motion replaced requested expression or hid the actual value")
        let rowJSON = Data(#"{"component":5,"path":[9007199254740993,7],"joint":null,"active":true,"grounded":false,"visible":true,"pending":true,"diagnostic":"Shared placement","actions":[{"label":"Move","operation":"occurrence.move","params":{"occurrence":7,"path":[9007199254740993,7]},"confirm":"This changes every placement of the shared definition."}]}"#.utf8)
        let row = try JSONDecoder().decode(AssemblyRowPresentation.self, from: rowJSON)
        try require(row.path == [9007199254740993,7] && row.active == true && row.pending == true && row.grounded == false && row.actions.first?.operation == "occurrence.move" && row.actions.first?.confirm != nil, "assembly row identity or confirmation was lost")
        let proposalA: [String: PresentationJSON] = ["value": .string("10 deg")]
        let proposalB: [String: PresentationJSON] = ["value": .string("20 deg")]
        let proposalC: [String: PresentationJSON] = ["value": .string("30 deg")]
        var previews = ModellingPreviewQueue()
        try require(previews.offer(proposalA), "first slider preview was not scheduled")
        try require(!previews.offer(proposalB) && !previews.offer(proposalC) && previews.active == proposalA, "slider input scheduled multiple in-flight evaluations")
        try require(previews.complete() == proposalC, "latest slider sample was dropped")
        try require(previews.offer(proposalA) && !previews.offer(proposalB) && !previews.offer(proposalA) && previews.complete() == nil, "returning to the in-flight value scheduled a redundant preview")
        try require(previews.offer(proposalA) && !previews.offer(proposalC), "slider cancellation fixture failed")
        previews.clear()
        try require(previews.active == nil && previews.complete() == nil, "cancelled slider preview survived its generation")
        try require(previews.offer(proposalA) && !previews.offer(proposalC), "context change fixture failed")
        previews.discardPending()
        try require(previews.active == proposalA && previews.complete() == nil, "changing context released the active worker or kept a proposal for the old controls")
        let labels = ["cmd.joint_drive": "Drive Joints", "cmd.component_create": "New Component", "ui.extrude": "Extrude", "ui.pattern_on_path": "Pattern on Path", "ui.ipados.assembly.field.a_point_x": "First world origin X"]
        let lookup: (String) -> String = { labels[$0] ?? $0 }
        try require(PresentationLabelKey.label("cmd.joint.drive", lookup: lookup) == "Drive Joints", "dotted native joint label did not resolve its canonical key")
        try require(PresentationLabelKey.label("cmd.component_create", lookup: lookup) == "New Component", "canonical command label was rewritten")
        try require(PresentationLabelKey.label("cmd.solid.extrude", lookup: lookup) == "Extrude" && PresentationLabelKey.label("cmd.solid.pattern.path", lookup: lookup) == "Pattern on Path", "legacy modelling command labels did not reuse their native catalogue")
        try require(PresentationLabelKey.label("ui.ipados.assembly.field.a_point_x", lookup: lookup) == "First world origin X", "UI namespace punctuation changed")
        try require(PresentationLabelKey.label("Arm.1 / Bracket_2", lookup: lookup) == "Arm.1 / Bracket_2" && PresentationLabelKey.label("cmd.unknown.command", lookup: lookup) == "cmd.unknown.command", "user text or unknown label fallback was changed")
        let libraryRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-Library-Check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: libraryRoot) }
        let library = ProjectLibrary(root: libraryRoot)
        guard let defaults = UserDefaults(suiteName: "SolidCraft-Projects-Check-" + UUID().uuidString) else { throw ProjectLibrary.failure("defaults_unavailable") }
        try require(!ProjectLibrary.showsBrowserOnLaunch(defaults: defaults), "Projects must stay closed on launch by default")
        defaults.set(true, forKey: ProjectLibrary.showBrowserOnLaunchKey)
        try require(ProjectLibrary.showsBrowserOnLaunch(defaults: defaults), "opt-in Projects launch behaviour is not reachable")
        defaults.set(false, forKey: ProjectLibrary.showBrowserOnLaunchKey)
        try require(!ProjectLibrary.showsBrowserOnLaunch(defaults: defaults), "disabled Projects launch preference was ignored")
        defaults.removeObject(forKey: ProjectLibrary.showBrowserOnLaunchKey)
        try require(!ProjectLibrary.showsBrowserOnLaunch(defaults: defaults), "resetting the Projects launch preference did not restore direct-to-workspace launch")
        defer { defaults.removeObject(forKey: ProjectIconPreferences.key) }
        let iconPreferences = ProjectIconPreferences(defaults: defaults)
        let baseIcons = ProjectLibraryIcon.common + ProjectLibraryIcon.emojiChoices
        try require(iconPreferences.sections(base: baseIcons).icons == baseIcons && iconPreferences.favorites.isEmpty, "empty icon preferences changed the original palette order")
        guard let favoriteCar = ProjectLibraryIcon.emoji("🚗"), let favoriteCustom = ProjectLibraryIcon.emoji("🦄") else { throw ProjectLibrary.failure("missing_favorite_fixture") }
        iconPreferences.addFavorite(favoriteCustom)
        iconPreferences.addFavorite(favoriteCustom)
        try require(iconPreferences.favorites == [favoriteCustom] && iconPreferences.useCount(favoriteCustom) == 0, "favoriting applied an icon or changed its usage")
        for _ in 0..<3 { iconPreferences.recordUse(.box) }
        for _ in 0..<2 { iconPreferences.recordUse(favoriteCar) }
        iconPreferences.recordUse(.component)
        iconPreferences.recordUse(favoriteCustom)
        let frequentlyUsed = iconPreferences.sections(base: baseIcons)
        try require(frequentlyUsed.favorites == [favoriteCustom] && Array(frequentlyUsed.icons.prefix(3)) == [.box, favoriteCar, .component], "normal icons are not sorted by descending use count")
        try require(!frequentlyUsed.icons.contains(favoriteCustom), "pinned icon was duplicated in the normal grid")
        iconPreferences.toggleFavorite(.box)
        try require(iconPreferences.favorites == [favoriteCustom, .box] && iconPreferences.sections(base: baseIcons).icons.first == favoriteCar, "new favorite did not leave the normal grid")
        iconPreferences.toggleFavorite(.box)
        try require(iconPreferences.sections(base: baseIcons).icons.first == .box, "unfavoriting lost the icon's frequency")
        iconPreferences.toggleFavorite(favoriteCustom)
        try require(iconPreferences.sections(base: baseIcons).icons.contains(favoriteCustom), "used custom emoji disappeared after unpinning")
        iconPreferences.toggleFavorite(favoriteCustom)
        let reopenedIconPreferences = ProjectIconPreferences(defaults: defaults)
        try require(reopenedIconPreferences.favorites == [favoriteCustom] && reopenedIconPreferences.useCount(.box) == 3, "favorites or counts did not survive reopening")
        let zeroUseIcons = reopenedIconPreferences.sections(base: baseIcons).icons.filter { reopenedIconPreferences.useCount($0) == 0 }
        try require(zeroUseIcons == baseIcons.filter { $0 != .box && $0 != favoriteCar && $0 != .component }, "tied usage counts changed the stable base order")
        let malformedPreferences: [String: Any] = ["version": 1, "favorites": [favoriteCustom.rawValue, favoriteCustom.rawValue, "unknown_icon"],
            "uses": ["box": Int.max, favoriteCar.rawValue: -5, "unknown_icon": 20]]
        defaults.set(try JSONSerialization.data(withJSONObject: malformedPreferences), forKey: ProjectIconPreferences.key)
        try require(iconPreferences.favorites == [favoriteCustom] && iconPreferences.useCount(.box) == 1_000_000 && iconPreferences.useCount(favoriteCar) == 0, "malformed icon preferences were not bounded and normalized")
        iconPreferences.recordUse(.box)
        try require(iconPreferences.useCount(.box) == 1_000_000, "usage counter overflowed its maximum")
        defaults.set(Data(repeating: 0, count: 2 * 1024 * 1024 + 1), forKey: ProjectIconPreferences.key)
        try require(iconPreferences.favorites.isEmpty && iconPreferences.sections(base: baseIcons).icons == baseIcons, "oversized icon preferences did not recover defaults")
        iconPreferences.recordUse(favoriteCar)
        try require(iconPreferences.useCount(favoriteCar) == 1 && (defaults.data(forKey: ProjectIconPreferences.key)?.count ?? 0) < 1024, "successful use did not repair malformed preferences")
        defaults.removeObject(forKey: ProjectIconPreferences.key)
        let emptyProjects = try library.projects()
        try require(emptyProjects.isEmpty, "new library is not empty")
        let projectA = try library.reserve(name: "  Bracket  ")
        let projectB = try library.reserve(name: "Bracket")
        try require(projectA.id != projectB.id && projectA.file != projectB.file, "same-name projects overwrite each other")
        try require(projectA.file.pathExtension == "solidcraft" && projectB.file.pathExtension == "solidcraft", "native extension compatibility changed the library save default")
        try Data("first design".utf8).write(to: projectA.file)
        try Data("second design".utf8).write(to: projectB.file)
        try Data("last working design".utf8).write(to: projectA.recoveryFile)
        for deliver in [false, true] {
            let output: URL
            let snapshot: URL
            do {
                let export = try ProjectExportFiles(project: projectA, format: "step")
                guard let frozen = export.snapshot else { throw ProjectLibrary.failure("missing_export_snapshot") }
                snapshot = frozen; output = export.output
                try require(frozen.deletingLastPathComponent() == projectA.file.deletingLastPathComponent(),
                            "export snapshot changed the base for linked components")
                try Data("converted".utf8).write(to: output)
                if deliver { _ = export.deliver() }
            }
            let directory = output.deletingLastPathComponent()
            defer { try? FileManager.default.removeItem(at: directory) }
            try require(!FileManager.default.fileExists(atPath: snapshot.path), "finished or abandoned export leaked the project snapshot")
            try require(FileManager.default.fileExists(atPath: directory.path) == deliver &&
                        FileManager.default.fileExists(atPath: output.path) == deliver,
                        "share lifetime did not match export handoff")
        }
        let projectList = try library.projects()
        try require(Set(projectList.map(\.id)) == Set([projectA.id, projectB.id]) && projectList.allSatisfy { $0.name == "Bracket" }, "library loses project identity or display name")
        let renamed = try library.rename(projectA, to: "  Support 界  ")
        let renamedBytes = try Data(contentsOf: renamed.file)
        try require(renamed.id == projectA.id && renamed.name == "Support 界" && renamedBytes == Data("first design".utf8), "renaming lost identity, name or design bytes")
        let renamedRecovery = try Data(contentsOf: renamed.recoveryFile)
        try require(renamedRecovery == Data("last working design".utf8) && !FileManager.default.fileExists(atPath: projectA.recoveryFile.path), "rename lost the working recovery file")
        try require(!FileManager.default.fileExists(atPath: projectA.file.path), "rename left an old project file")
        let referenceLibrary = ProjectLibrary(root: libraryRoot.appendingPathComponent("References"))
        let referenceSource = try referenceLibrary.reserve(name: "Referenced design")
        try Data("source version one".utf8).write(to: referenceSource.file)
        let referencedBytes = try referenceLibrary.withProjectReference(referenceSource.file, remember: true) { readable -> Data in
            try require(readable == referenceSource.file, "project insertion must read the real source, not a staging copy")
            return try Data(contentsOf: readable)
        }
        try require(referencedBytes == Data("source version one".utf8), "reference did not read the original project")
        let renamedReference = try referenceLibrary.rename(referenceSource, to: "Renamed referenced design")
        let rebound = try referenceLibrary.referenceURL(referenceSource.file)
        try require(rebound == renamedReference.file, "project reference lost UUID identity after rename")
        let exactComponent: UInt64 = 9_007_199_254_740_993
        var linkedPath = referenceSource.file.path
        var cachedReference = referencedBytes
        var updates = 0, relinks = 0, listings = 0
        var hasDigest = true
        func referenceCommand(_ command: String, _ params: [String: Any]) throws -> Data {
            let value: [String: Any]
            switch command {
            case "component.links":
                listings += 1
                let current = try? Data(contentsOf: URL(fileURLWithPath: linkedPath))
                let changed: Any = hasDigest ? (current.map { $0 != cachedReference } as Any? ?? NSNull()) : NSNull()
                value = ["links": [["component": exactComponent, "file": linkedPath, "found": current != nil, "changed": changed]]]
            case "component.relink", "component.update_links":
                try require(params["component"] as? UInt64 == exactComponent, "reference update rounded its component identity")
                if command == "component.relink" {
                    guard let path = params["path"] as? String else { throw ProjectLibrary.failure("reference_test_path") }
                    linkedPath = path; relinks += 1
                } else { updates += 1; hasDigest = true }
                cachedReference = try Data(contentsOf: URL(fileURLWithPath: linkedPath))
                value = ["warnings": []]
            default: throw ProjectLibrary.failure("unexpected_reference_command")
            }
            return try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["command": ["value": value]]])
        }
        var referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(referenceReport.changed && !referenceReport.failed && relinks == 1 && linkedPath == renamedReference.file.path, "renamed source was not rebound through the existing engine command")
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(!referenceReport.changed && updates == 0 && relinks == 1, "unchanged references must not create undoable updates")
        try require(listings == 2, "polling a readable link listed every link again")
        try Data("source version two".utf8).write(to: renamedReference.file)
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(referenceReport.changed && updates == 1 && cachedReference == Data("source version two".utf8), "saved source changes did not refresh the reference")
        try FileManager.default.removeItem(at: renamedReference.file)
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(referenceReport.failed && !referenceReport.changed && !referenceReport.warnings.isEmpty && cachedReference == Data("source version two".utf8), "missing reference did not preserve its cached display and report a warning")
        try Data("source version three".utf8).write(to: renamedReference.file)
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(referenceReport.changed && !referenceReport.failed && updates == 2, "restored source did not resume reference updates")
        hasDigest = false
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(referenceReport.changed && updates == 3, "a readable legacy link never acquired a digest")
        referenceReport = try referenceLibrary.refreshProjectReferences(command: referenceCommand)
        try require(!referenceReport.changed && updates == 3, "legacy link was updated again after acquiring a digest")
        let refused = try referenceLibrary.refreshProjectReferences { command, _ in
            try require(command == "component.links", "attempted an engine write on a refused reference")
            let link: [String: Any] = ["component": exactComponent, "file": renamedReference.file.path,
                                       "found": NSNull(), "reason": "refused by engine"]
            return try JSONSerialization.data(withJSONObject: ["result": ["links": [link]]])
        }
        try require(refused.failed && !refused.changed && refused.warnings == ["refused by engine"],
                    "native reference refresh ignored the engine's access decision")
        let externalReference = libraryRoot.appendingPathComponent("External source.sc")
        try Data("external project".utf8).write(to: externalReference)
        _ = try referenceLibrary.withProjectReference(externalReference, remember: true) { try Data(contentsOf: $0) }
        let reopenedReferences = ProjectLibrary(root: referenceLibrary.root)
        let externalURL = try reopenedReferences.referenceURL(externalReference)
        try require(externalURL.resolvingSymlinksInPath() == externalReference.resolvingSymlinksInPath(), "Files source bookmark was not retained across library reopen")
        let externalMoved = libraryRoot.appendingPathComponent("Moved external source.sc")
        try FileManager.default.moveItem(at: externalReference, to: externalMoved)
        let movedURL = try reopenedReferences.referenceURL(externalReference)
        try require(movedURL.resolvingSymlinksInPath() == externalMoved.resolvingSymlinksInPath(), "Files bookmark did not follow its source rename")
        let bookmarkFile = referenceLibrary.root.appendingPathComponent(".reference-bookmarks.json")
        try Data("corrupt bookmark metadata".utf8).write(to: bookmarkFile)
        do {
            _ = try reopenedReferences.referenceURL(externalReference)
            throw ProjectLibrary.failure("accepted_corrupt_references")
        } catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_corrupt_references", "corrupt reference metadata was silently replaced") }
        let unchanged = try library.rename(renamed, to: renamed.name)
        try require(unchanged == renamed, "unchanged name did not preserve the project")
        do {
            _ = try library.rename(renamed, to: "Failed rename") { _ in throw ProjectLibrary.failure("save_failed") }
            throw ProjectLibrary.failure("accepted_failed_save")
        } catch {
            try require((error as NSError).localizedDescription == "ui.ipados.projects.save_failed", "failed persistence was not reported")
        }
        try require(FileManager.default.fileExists(atPath: renamed.file.path), "failed save did not restore the previous name")
        let rolledBackRecovery = try Data(contentsOf: renamed.recoveryFile)
        try require(rolledBackRecovery == Data("last working design".utf8), "failed rename did not restore recovery alongside the design")
        let restored = try library.rename(renamed, to: "Bracket")
        let caseOnly = try library.rename(restored, to: "bracket")
        try require(caseOnly.id == projectA.id && caseOnly.name == "bracket", "case-only rename failed")
        try library.remove(caseOnly)
        try require(FileManager.default.fileExists(atPath: projectB.file.path), "deleting one project erased an equally named design")
        for name in ["", "  ", "../Design", "a/b", "a\\b", "a:b", ".", "..", ".Hidden", "a\n", String(repeating: "界", count: 100)] {
            // Trailing whitespace is allowed and removed; an embedded control is not.
            if name == "a\n" { continue }
            do { _ = try library.reserve(name: name); throw ProjectLibrary.failure("accepted_bad_name") }
            catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_bad_name", "unsafe project name was accepted") }
        }
        let forged = ProjectRecord(id: projectB.id, file: libraryRoot.appendingPathComponent("elsewhere/Bracket.solidcraft"), modified: Date())
        do { try library.remove(forged); throw ProjectLibrary.failure("accepted_bad_path") }
        catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_bad_path", "deletion escaped the checked project path") }
        do { _ = try library.rename(forged, to: "Outside"); throw ProjectLibrary.failure("accepted_bad_path") }
        catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_bad_path", "rename escaped the checked project path") }
        do { _ = try library.rename(projectB, to: "../Outside"); throw ProjectLibrary.failure("accepted_bad_name") }
        catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_bad_name", "rename accepted path traversal") }
        try require(FileManager.default.fileExists(atPath: projectB.file.path), "invalid deletion touched the current library")
        let organisedLibrary = ProjectLibrary(root: libraryRoot.appendingPathComponent("Organisation"))
        let emptyOrganisation = try organisedLibrary.organisation()
        try require(emptyOrganisation == ProjectOrganisation(), "existing flat libraries need no migration")
        let oldPlacement = try JSONDecoder().decode(ProjectPlacement.self, from: Data("{\"archived\":false}".utf8))
        try require(oldPlacement.icon == .project, "old project placements lost their default icon")
        for icon in ProjectLibraryIcon.common {
            let encoded = try JSONEncoder().encode(icon)
            let decoded = try JSONDecoder().decode(ProjectLibraryIcon.self, from: encoded)
            try require(decoded == icon && String(data: encoded, encoding: .utf8) == "\"" + icon.rawValue + "\"", "legacy icon encoding changed")
        }
        let emojiExamples = ["🚗", "🏠", "❤️", "👩🏽‍🔧", "👨‍👩‍👧‍👦", "🇸🇪", "1️⃣", "🏳️‍🌈", "🦄"]
        for value in emojiExamples {
            guard let icon = ProjectLibraryIcon.emoji(value) else { throw ProjectLibrary.failure("rejected_valid_emoji") }
            let decoded = try JSONDecoder().decode(ProjectLibraryIcon.self, from: JSONEncoder().encode(icon))
            try require(icon.isValid && icon.emojiText == value && decoded == icon, "emoji sequence did not round trip intact")
        }
        try require(ProjectLibraryIcon.emojiChoices.count > 40 && Set(ProjectLibraryIcon.emojiChoices).count == ProjectLibraryIcon.emojiChoices.count, "emoji palette lost its variety or contains duplicates")
        for value in ["", "text", "1", "#", "🚗🏠", "a🏠", "../icon.png", String(repeating: "🚗", count: 1000)] {
            try require(ProjectLibraryIcon.emoji(value) == nil, "emoji entry accepted text, multiple symbols or an oversized input")
        }
        for value in ["", "../outside", "Icon", "emoji:text", "emoji:🚗🏠", String(repeating: "x", count: 97)] {
            let bytes = try JSONEncoder().encode(value)
            do {
                _ = try JSONDecoder().decode(ProjectLibraryIcon.self, from: bytes)
                throw ProjectLibrary.failure("accepted_bad_icon")
            } catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_bad_icon", "unsafe icon identifier decoded") }
        }
        var organisation = try organisedLibrary.organise(.createFolder("Work", parent: nil))
        guard let work = organisation.folders.first else { throw ProjectLibrary.failure("missing_test_folder") }
        organisation = try organisedLibrary.organise(.createFolder("Parts", parent: work.id))
        guard let parts = organisation.folders.first(where: { $0.parent == work.id }) else { throw ProjectLibrary.failure("missing_test_folder") }
        organisation = try organisedLibrary.organise(.folderIcon(work.id, .component))
        _ = try organisedLibrary.organise(.renameFolder(parts.id, "Fasteners"))
        let design = try organisedLibrary.reserve(name: "Bolt 10", folder: parts.id)
        let secondDesign = try organisedLibrary.reserve(name: "Bolt 2", folder: parts.id)
        try Data("unchanged native design".utf8).write(to: design.file)
        try Data("working recovery".utf8).write(to: design.recoveryFile)
        try Data("second native design".utf8).write(to: secondDesign.file)
        let old = Date(timeIntervalSince1970: 100)
        let recent = Date(timeIntervalSince1970: 200)
        let sortingRecords = [ProjectRecord(id: design.id, file: design.file, modified: recent), ProjectRecord(id: secondDesign.id, file: secondDesign.file, modified: old)]
        organisation = try organisedLibrary.organisation()
        try require(organisation.folder(work.id)?.icon == .component && organisation.path(parts.id) == "Work / Fasteners", "folder icon or nested path was not persisted")
        guard let car = ProjectLibraryIcon.emoji("🚗"), let house = ProjectLibraryIcon.emoji("🏠") else { throw ProjectLibrary.failure("missing_emoji_fixture") }
        organisation = try organisedLibrary.organise(.projectIcon(design.id, car))
        organisation = try organisedLibrary.organise(.folderIcon(work.id, house))
        try require(organisation.placement(design.id).icon == car && organisation.placement(design.id).folder == parts.id && !organisation.placement(design.id).archived, "setting a project emoji changed its folder or archive state")
        try require(organisation.folder(work.id)?.icon == house && organisation.placement(secondDesign.id).icon == .project, "project and folder emoji choices leaked between items")
        do {
            _ = try organisedLibrary.organise(.projectIcon(design.id, ProjectLibraryIcon("../outside")))
            throw ProjectLibrary.failure("accepted_bad_icon")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_organisation", "invalid icon was accepted") }
        let iconAfterFailure = try organisedLibrary.organisation()
        try require(iconAfterFailure == organisation, "invalid icon changed saved organisation")
        do {
            _ = try organisedLibrary.organise(.projectIcon(UUID(), car))
            throw ProjectLibrary.failure("accepted_missing_project")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_project", "icon was assigned to a missing project") }
        try require(organisation.visibleProjects(sortingRecords, in: nil, archive: false).isEmpty, "nested projects leaked into the root")
        try require(organisation.visibleProjects(sortingRecords, in: parts.id, archive: false).map(\.id) == [design.id, secondDesign.id], "default modification sorting changed")
        let tiedRecords = sortingRecords.map { ProjectRecord(id: $0.id, file: $0.file, modified: old) }
        try require(ProjectSort.modified.sorted(tiedRecords).map(\.id) == tiedRecords.map(\.id).sorted { $0.uuidString < $1.uuidString }, "default date ties no longer preserve UUID order")
        organisation = try organisedLibrary.organise(.sort(.nameAscending, folder: parts.id, archive: false))
        try require(organisation.visibleProjects(sortingRecords, in: parts.id, archive: false).map(\.id) == [secondDesign.id, design.id], "natural project name sorting failed")
        try require(organisation.sort(folder: nil, archive: false) == .modified, "sorting one folder changed another location")
        organisation = try organisedLibrary.organise(.sort(.nameDescending, folder: parts.id, archive: false))
        try require(organisation.visibleProjects(sortingRecords, in: parts.id, archive: false).map(\.id) == [design.id, secondDesign.id], "descending name sorting failed")
        try require(organisation.visibleProjects(sortingRecords, in: work.id, archive: false, query: "bolt").count == 2, "folder search omitted descendants")
        try require(organisation.visibleFolders(in: nil, archive: false, query: "fast").map(\.id) == [parts.id], "folder search omitted nested folders")
        let movableProjects: Set<UUID> = [design.id, secondDesign.id]
        try require(organisation.moveChange(for: .project(design.id), to: work.id, existingProjects: movableProjects) == .moveProject(design.id, to: work.id), "project drop into a folder was refused")
        try require(organisation.moveChange(for: .project(design.id), to: nil, existingProjects: movableProjects) == .moveProject(design.id, to: nil), "project drop back to Projects was refused")
        try require(organisation.moveChange(for: .project(design.id), to: parts.id, existingProjects: movableProjects) == nil, "dropping into the current folder produced a move")
        try require(organisation.moveChange(for: .project(design.id), to: work.id, existingProjects: []) == nil, "a deleted project remained draggable")
        try require(organisation.moveChange(for: .project(design.id), to: UUID(), existingProjects: movableProjects) == nil, "drop accepted a deleted destination")
        try require(organisation.moveChange(for: .folder(parts.id), to: nil, existingProjects: movableProjects) == .moveFolder(parts.id, to: nil), "folder drop back to Projects was refused")
        try require(organisation.moveChange(for: .folder(parts.id), to: work.id, existingProjects: movableProjects) == nil, "folder drop into its current parent produced a move")
        try require(organisation.moveChange(for: .folder(work.id), to: work.id, existingProjects: movableProjects) == nil, "folder could be dropped into itself")
        try require(organisation.moveChange(for: .folder(work.id), to: parts.id, existingProjects: movableProjects) == nil, "folder could be dropped into its descendant")
        try require(organisation.moveChange(for: .folder(UUID()), to: work.id, existingProjects: movableProjects) == nil, "a deleted folder remained draggable")
        do {
            _ = try organisedLibrary.organise(.moveFolder(work.id, to: parts.id))
            throw ProjectLibrary.failure("accepted_folder_cycle")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.folder_cycle", "moving a folder into its descendant was not rejected") }
        let organisationAfterFailedMove = try organisedLibrary.organisation()
        try require(organisationAfterFailedMove == organisation, "failed folder move changed persisted metadata")
        organisation = try organisedLibrary.organise(.archiveProject(secondDesign.id, true))
        organisation = try organisedLibrary.organise(.archiveFolder(work.id, true))
        try require(organisation.moveChange(for: .project(design.id), to: nil, existingProjects: movableProjects) == nil, "project inside an archived folder remained draggable")
        try require(organisation.moveChange(for: .folder(parts.id), to: nil, existingProjects: movableProjects) == nil, "folder inside an archived ancestor remained draggable")
        var activeDropSource = organisation
        activeDropSource.placements[design.id.uuidString] = ProjectPlacement()
        try require(activeDropSource.moveChange(for: .project(design.id), to: work.id, existingProjects: movableProjects) == nil, "archived drop destination was accepted")
        try require(organisation.visibleFolders(in: nil, archive: false).isEmpty && organisation.visibleFolders(in: nil, archive: true).map(\.id) == [work.id], "archived folder was lost or remained active")
        try require(organisation.visibleProjects(sortingRecords, in: nil, archive: true).isEmpty, "archive root duplicated projects inside an archived folder")
        try require(organisation.visibleProjects(sortingRecords, in: parts.id, archive: true).count == 2, "archived folder lost its contents")
        try require(organisation.visibleProjects(sortingRecords, in: nil, archive: false, query: "Bolt").isEmpty, "active search leaked archived projects")
        try require(organisation.visibleProjects(sortingRecords, in: nil, archive: true, query: "Bolt").count == 2, "archive search omitted descendants")
        do {
            _ = try organisedLibrary.organise(.moveProject(design.id, to: nil))
            throw ProjectLibrary.failure("accepted_archived_move")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_project", "archived project moved without being restored") }
        do {
            _ = try organisedLibrary.reserve(name: "Hidden", folder: parts.id)
            throw ProjectLibrary.failure("accepted_archived_destination")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_folder", "new project entered an archived folder") }
        organisation = try organisedLibrary.organise(.archiveProject(design.id, false))
        try require(!organisation.isArchived(project: design.id) && organisation.placement(design.id).folder == nil, "individual restore from an archived folder did not return to Projects")
        organisation = try organisedLibrary.organise(.archiveFolder(work.id, false))
        try require(organisation.moveChange(for: .project(secondDesign.id), to: work.id, existingProjects: movableProjects) == nil, "individually archived project remained draggable")
        try require(!organisation.isArchived(folder: parts.id) && organisation.isArchived(project: secondDesign.id), "restoring a folder changed an individually archived project")
        organisation = try organisedLibrary.organise(.archiveProject(secondDesign.id, false))
        try require(organisation.placement(secondDesign.id).folder == parts.id, "restore lost the original active folder")
        organisation = try organisedLibrary.organise(.moveProject(design.id, to: work.id))
        organisation = try organisedLibrary.organise(.moveFolder(parts.id, to: nil))
        try require(organisation.placement(design.id).icon == car && organisation.folder(work.id)?.icon == house, "moves, sorting or archiving lost custom emoji")
        try require(organisation.folder(parts.id)?.parent == nil && organisation.placement(secondDesign.id).folder == parts.id, "moving a folder lost its project membership")
        let restartedLibrary = ProjectLibrary(root: organisedLibrary.root)
        let restartedOrganisation = try restartedLibrary.organisation()
        let designAfterOrganisation = try Data(contentsOf: design.file)
        let recoveryAfterOrganisation = try Data(contentsOf: design.recoveryFile)
        try require(restartedOrganisation == organisation, "library organisation did not survive a new session")
        try require(designAfterOrganisation == Data("unchanged native design".utf8), "organisation changed CAD file bytes")
        try require(recoveryAfterOrganisation == Data("working recovery".utf8), "organisation changed recovery bytes")
        do {
            _ = try organisedLibrary.organise(.moveProject(design.id, to: UUID()))
            throw ProjectLibrary.failure("accepted_missing_folder")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_folder", "unknown folder was accepted") }
        let metadataFile = organisedLibrary.root.appendingPathComponent(".organisation.json")
        var corruptOrganisation = organisation
        corruptOrganisation.folders.append(work)
        try JSONEncoder().encode(corruptOrganisation).write(to: metadataFile)
        do {
            _ = try organisedLibrary.organise(.createFolder("Unsafe overwrite", parent: nil))
            throw ProjectLibrary.failure("accepted_corrupt_metadata")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_organisation", "corrupt metadata was silently replaced") }
        try FileManager.default.removeItem(at: metadataFile)
        try FileManager.default.createSymbolicLink(at: metadataFile, withDestinationURL: design.file)
        do {
            _ = try organisedLibrary.organisation()
            throw ProjectLibrary.failure("accepted_metadata_link")
        } catch { try require((error as NSError).localizedDescription == "ui.ipados.projects.invalid_organisation", "metadata followed a symbolic link") }
        let stepFile = libraryRoot.appendingPathComponent("Bracket.STP")
        try Data("ISO-10303-21;".utf8).write(to: stepFile)
        let staged = try ProjectLibrary.stageImport(stepFile)
        try require(staged != stepFile && staged.lastPathComponent == stepFile.lastPathComponent, "import overwrote its source or lost its format")
        try FileManager.default.removeItem(at: stepFile)
        let stagedBytes = try Data(contentsOf: staged)
        try require(stagedBytes == Data("ISO-10303-21;".utf8), "staged import depended on an external URL")
        try FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        for nativeExtension in ["SC", "solidcraft"] {
            let nativeSource = libraryRoot.appendingPathComponent("Desktop design").appendingPathExtension(nativeExtension)
            let nativeBytes = Data("native container staging fixture".utf8)
            try nativeBytes.write(to: nativeSource)
            let stagedNative = try ProjectLibrary.stageImport(nativeSource)
            let stagedNativeBytes = try Data(contentsOf: stagedNative)
            let sourceNativeBytes = try Data(contentsOf: nativeSource)
            try require(stagedNative != nativeSource && stagedNative.lastPathComponent == nativeSource.lastPathComponent, "native import overwrote its source or changed its extension")
            try require(stagedNativeBytes == nativeBytes && sourceNativeBytes == nativeBytes, "native import did not preserve both source and staged bytes")
            try FileManager.default.removeItem(at: stagedNative.deletingLastPathComponent())
        }
        let desktopFile = projectB.file.deletingPathExtension().appendingPathExtension("sc")
        try FileManager.default.moveItem(at: projectB.file, to: desktopFile)
        let desktopProjects = try library.projects()
        try require(desktopProjects.count == 1 && desktopProjects.first?.id == projectB.id, "library did not discover the current desktop native extension")
        try require(desktopProjects.first?.file.resolvingSymlinksInPath().standardizedFileURL == desktopFile.resolvingSymlinksInPath().standardizedFileURL, "desktop native discovery changed the project path")
        let desktopBytes = try Data(contentsOf: desktopFile)
        try require(desktopProjects.first?.file.pathExtension == "sc" && desktopBytes == Data("second design".utf8), "desktop native discovery lost its extension or bytes")
        if let desktop = desktopProjects.first {
            let renamedDesktop = try library.rename(desktop, to: "Desktop renamed")
            try require(renamedDesktop.file.pathExtension == "sc", "rename changed the native format extension")
        }
        let empty = libraryRoot.appendingPathComponent("Empty.step")
        try Data().write(to: empty)
        do { _ = try ProjectLibrary.stageImport(empty); throw ProjectLibrary.failure("accepted_empty") }
        catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_empty", "empty import was accepted") }
        let oversized = libraryRoot.appendingPathComponent("Oversized.step")
        try Data().write(to: oversized)
        let sparse = try FileHandle(forWritingTo: oversized)
        try sparse.truncate(atOffset: UInt64(ProjectLibrary.maximumImportBytes + 1))
        try sparse.close()
        do { _ = try ProjectLibrary.stageImport(oversized); throw ProjectLibrary.failure("accepted_oversized") }
        catch { try require((error as NSError).localizedDescription != "ui.ipados.projects.accepted_oversized", "oversized import bypassed its limit") }
        try require(ProjectLibrary.importExtensions.contains("step") && ProjectLibrary.importExtensions.contains("stp") && !ProjectLibrary.importExtensions.contains("exe"), "import extension contract changed")
        try require(!BrowserFeatureVisibility.restored(nil) && !BrowserFeatureVisibility.restored(false) &&
                    BrowserFeatureVisibility.restored(true), "browser feature preference lost its default or saved value")
        let objectRows: [(id: String, parent: String?, kind: String, folder: String?)] = [
            ("root", nil, "component", nil), ("bodies", "root", "folder", "bodies"),
            ("body", "bodies", "body", "bodies"), ("sketches", "root", "folder", "sketches"),
            ("sketch", "sketches", "sketch", "sketches"), ("construction", "root", "folder", "construction"),
            ("plane", "construction", "feature", "construction"), ("axis", "construction", "feature", "construction"),
            ("point", "construction", "feature", "construction"), ("occurrence", "root", "occurrence", nil),
            ("joint", "root", "joint", nil), ("extrude", "root", "feature", nil), ("fillet", "root", "feature", nil)
        ]
        for showFeatures in [false, true] {
            let nodes = objectRows.filter {
                BrowserFeatureVisibility.includes(kind: $0.kind, folder: $0.folder, showFeatures: showFeatures)
            }.map { BrowserSearchNode(id: $0.id, parent: $0.parent, name: $0.id) }
            let ids = BrowserSearchProjection.make(nodes: nodes, query: "", collapsed: []).ids
            try require(ids == objectRows.map(\.id).filter { showFeatures || !["extrude", "fillet"].contains($0) },
                        "browser hid model objects or failed to restore legacy feature rows")
            let search = BrowserSearchProjection.make(nodes: nodes, query: "extrude", collapsed: ["root"])
            try require(search.ids == (showFeatures ? ["root", "extrude"] : []) && search.matches.count == (showFeatures ? 1 : 0),
                        "browser search exposed hidden operations or lost the legacy preference")
            try require(BrowserSearchProjection.make(nodes: nodes, query: "plane", collapsed: ["root", "construction"]).ids == ["root", "construction", "plane"],
                        "hiding history operations removed construction search or ancestor expansion")
        }
        let browserNodes = [
            BrowserSearchNode(id: "root", parent: nil, name: "SolidCraft"),
            BrowserSearchNode(id: "bodies", parent: "root", name: "Bodies"),
            BrowserSearchNode(id: "folder", parent: "bodies", name: "Frame"),
            BrowserSearchNode(id: "a:Post", parent: "folder", name: "Póst"),
            BrowserSearchNode(id: "b:Post", parent: "bodies", name: "Post"),
            BrowserSearchNode(id: "other", parent: "bodies", name: "Base")
        ]
        let closed: Set<String> = ["bodies", "folder"]
        let ordinaryBrowser = BrowserSearchProjection.make(nodes: browserNodes, query: "", collapsed: closed)
        try require(ordinaryBrowser.ids == ["root", "bodies"], "unfiltered browser ignores stored collapsed state")
        let found = BrowserSearchProjection.make(nodes: browserNodes, query: "  POST  ", collapsed: closed)
        try require(found.ids == ["root", "bodies", "folder", "a:Post", "b:Post"], "find loses order, ancestor context or duplicate occurrence identities")
        try require(found.matches == ["a:Post", "b:Post"], "find counts context or loses case/diacritic matches")
        try require(BrowserSearchProjection.make(nodes: browserNodes, query: "frame", collapsed: closed).ids == ["root", "bodies", "folder"], "matching folder incorrectly includes unrelated descendants")
        try require(BrowserSearchProjection.make(nodes: browserNodes, query: "missing", collapsed: closed).ids.isEmpty, "no-results still shows unrelated roots")
        try require(BrowserSearchProjection.make(nodes: browserNodes, query: "   ", collapsed: closed).ids == ordinaryBrowser.ids, "whitespace query fails to restore tree")
        let renamedBrowser = browserNodes.filter { $0.id != "a:Post" }.map {
            BrowserSearchNode(id: $0.id, parent: $0.parent, name: $0.id == "b:Post" ? "Rail" : $0.name)
        }
        try require(BrowserSearchProjection.make(nodes: renamedBrowser, query: "post", collapsed: closed).matches.isEmpty, "renamed/deleted row remains in results")
        try require(BrowserSearchProjection.make(nodes: browserNodes, query: "post", collapsed: closed).ids == found.ids, "undo/refresh does not recover original identities")
        let cycle = [BrowserSearchNode(id: "a", parent: "b", name: "post"), BrowserSearchNode(id: "b", parent: "a", name: "post")]
        try require(BrowserSearchProjection.make(nodes: cycle, query: "post", collapsed: []).ids.isEmpty, "malformed browser cycle invented a root")
        let largeTree = [BrowserSearchNode(id: "root", parent: nil, name: "Root")] + (0..<10000).map {
            BrowserSearchNode(id: String($0), parent: "root", name: "Part \($0)")
        }
        try require(BrowserSearchProjection.make(nodes: largeTree, query: "part 9999", collapsed: ["root"]).ids == ["root", "9999"], "large-tree search lost identity or collapsed ancestor")
        for width: CGFloat in [200, 280, 320, 380] {
            for height: CGFloat in [44, 56, 90] {
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                let eye = BrowserRowColumns.eye(in: bounds), disclosure = BrowserRowColumns.disclosure(in: bounds)
                try require(bounds.contains(eye) && bounds.contains(disclosure) && !eye.intersects(disclosure), "browser eye/disclosure targets overlap or clip")
                try require(eye.width == 44 && eye.height == 44 && disclosure.width == 44 && BrowserRowColumns.width == 88, "browser controls lost fixed touch columns")
            }
        }
        let bookmark = BrowserScrollBookmark(id: "a:Post", displacement: -8, fallback: 100)
        try require(bookmark.restoredY(rowY: 320, maximum: 500) == 312, "search restoration lost row-relative scroll")
        try require(bookmark.restoredY(rowY: nil, maximum: 50) == 50, "deleted scroll anchor not clamped")
        try require(bookmark.restoredY(rowY: 0, maximum: 500) == 0, "scroll restoration escaped top")
        print("Workspace layout/focus/command decoding checks PASS: \(cases) adaptive cases; no simulator or device launch")
    }
}

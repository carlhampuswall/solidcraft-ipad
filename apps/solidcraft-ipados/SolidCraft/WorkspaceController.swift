import UIKit
import UniformTypeIdentifiers
#if DEBUG
import Darwin
#endif

/// One adaptive native workspace around the existing Metal view and Rust session.
/// Panels change the actual canvas frame; they never invent a second pick origin.
final class FoundationController: UIViewController, UITableViewDataSource, UITableViewDelegate, UIDocumentPickerDelegate, UIPopoverPresentationControllerDelegate, UIGestureRecognizerDelegate {
    private let canvas = MetalCanvas()
    private let session = NativeSession()
    private let workspace = UIView()
    private let top = UIView()
    private lazy var documentHeaderHold: UILongPressGestureRecognizer = {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(documentHeaderHeld(_:)))
        hold.cancelsTouchesInView = true
        hold.delegate = self
        return hold
    }()
    private let titleLabel = WorkspaceStyle.label(.headline)
    private let subtitle = WorkspaceStyle.label(.caption2, secondary: true)
    private let status = WorkspaceStatusLabel()
    private let topScroll = UIScrollView()
    private let topActions = UIStackView()
    private let railScroll = UIScrollView()
    private let rail = WorkspaceToolStack()
    private let extrusionRailScroll = ContextualRailScrollView()
    private var pendingDraftApply: ModellingSubmission?
    private var draftAppliesOnTapAway = false
    private var applySolidOnTapAway = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.applySolidOnTapAway") as? Bool ?? true
    private weak var resultPicker: ExtrudeResultPicker?
    private let navigationScroll = UIScrollView()
    private let navigationActions = WorkspaceToolStack()
    private var railQuickAccess: QuickAccessBar?
    private var navigationQuickAccess: QuickAccessBar?
    private var additionalQuickTools: [String: WorkspaceButton] = [:]
    private var additionalNavigationTools: [String: WorkspaceButton] = [:]
    private var customizeToolbars = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.quickAccess.enabled") as? Bool ?? true
    private var holdInMore = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.quickAccess.holdInMore") as? Bool ?? true
    private weak var navigationOverflow: QuickAccessOverflowController?
    private var showToolLabels = ToolLabels.current
    private lazy var navigationMoreButton = WorkspaceButton(QuickAccessText.text("more")) { [weak self] in self?.showNavigationMore() }
    private let historyActions = WorkspaceToolStack()
    private let featureHistory = FeatureHistoryBar()
    private var historyExpanded = false
    private let table = UITableView(frame: .zero, style: .plain)
    private let inspectorScroll = UIScrollView()
    private let properties = UIStackView()
    private let scrim = UIControl()
    private let browserSearchBar = UIStackView()
    private let browserSearchField = BrowserSearchField()
    private let browserMatchCount = WorkspaceStyle.label(.caption1, secondary: true)
    private lazy var browserFindButton = WorkspaceButton(BrowserText.text("find")) { [weak self] in self?.toggleBrowserSearch() }
    private lazy var browserSearchDismiss = WorkspaceButton(BrowserText.text("dismiss_find")) { [weak self] in self?.dismissBrowserSearch() }
    private var browserSearchOpen = false
    private var browserSearchBookmark: BrowserScrollBookmark?
    private var browserSearching = false
    private var visibleOriginRows: [String] = []
    private let browserOriginPrefix = "native-origin:"
    private let browserMessage = WorkspaceStyle.label(.body, secondary: true)
    private lazy var browserPanel = WorkspacePanel(title: WorkspaceStyle.text("browser")) { [weak self] in self?.closePanels() }
    private lazy var inspectorPanel = WorkspacePanel(title: WorkspaceStyle.text("inspector")) { [weak self] in self?.closePanels() }
    private let inspectorPointer = WorkspacePanelPointer()
    private lazy var undoButton = WorkspaceButton(NativeText.value("ui.ipados.undo")) { [weak self] in self?.run("edit.undo") }
    private lazy var redoButton = WorkspaceButton(NativeText.value("ui.ipados.redo")) { [weak self] in self?.run("edit.redo") }
    private lazy var browserButton = WorkspaceButton(WorkspaceStyle.text("browser")) { [weak self] in self?.toggleBrowser() }
    private lazy var inspectorButton = WorkspaceButton(WorkspaceStyle.text("inspector")) { [weak self] in self?.toggleInspector() }
    private lazy var viewButton = WorkspaceButton(WorkspaceStyle.text("view"), activationEvent: .primaryActionTriggered) { [weak self] in self?.showViewControls() }
    private lazy var selectButton = WorkspaceButton(WorkspaceStyle.text("select")) { [weak self] in self?.setTool("select") }
    private lazy var radiusButton = WorkspaceButton(WorkspaceStyle.text("radius")) { [weak self] in self?.setTool("post_radius") }
    private lazy var settingsButton = WorkspaceButton(WorkspaceStyle.text("settings")) { [weak self] in self?.showSettings() }
    private lazy var toolsMoreButton = WorkspaceButton(WorkspaceStyle.text("tools"), action: {})
    private var settingsSections: [WorkspaceSettingsSection] = []
    private var settingsActions: [UIAction] { settingsSections.flatMap(\.actions) }
    private weak var settingsPopover: WorkspaceSettingsController?
    private lazy var modellingButton = WorkspaceButton(ModellingText.text("tools"), action: {})
    private lazy var assemblyButton = WorkspaceButton(AssemblyText.text("tools"), action: {})
    private lazy var cancelToolButton = WorkspaceButton(SketchText.text("cancel_segment")) { [weak self] in
        guard let self else { return }
        if self.planeChoosing || self.planeDraft != nil { self.cancelSketchPlane() }
        else { self.run("tool.cancel") }
    }
    private lazy var createSketchButton = WorkspaceButton(SketchText.text("create")) { [weak self] in self?.chooseSketchPlane() }
    private lazy var sketchToolsButton = WorkspaceButton(SketchText.text("draw"), action: {})
    private lazy var finishSketchButton = WorkspaceButton(SketchText.text("finish"), prominent: true) { [weak self] in self?.performSketchHeaderAction() }
    private lazy var finishChainButton = WorkspaceButton(SketchText.text("finish_chain")) { [weak self] in self?.finishSketchChain() }
    private lazy var endpointApplyButton = WorkspaceButton(WorkspaceStyle.text("apply"), prominent: true) { [weak self] in
        self?.performEndpointAction(cancel: false)
    }
    private lazy var endpointCancelButton = WorkspaceButton(SketchText.text("cancel_last_line")) { [weak self] in
        self?.performEndpointAction(cancel: true)
    }
    private lazy var endpointActions: UIStackView = {
        let row = UIStackView(arrangedSubviews: [endpointApplyButton, endpointCancelButton])
        row.axis = .horizontal; row.spacing = 8; row.distribution = .fillEqually
        row.accessibilityIdentifier = "sketch-endpoint-actions"
        row.isHidden = true
        return row
    }()
    private var endpointActionInFlight = false
    private lazy var documentActionsButton = WorkspaceButton(ProjectText.text("title")) { [weak self] in self?.showProjects() }
    private lazy var homeButton = WorkspaceButton(WorkspaceStyle.text("home")) { [weak self] in
        guard let self else { return }
        self.runViewCommand(self.homeToolbar ? "view.home" : "view.fit")
    }
    private lazy var projectionButton = WorkspaceButton(NativeText.value("ui.ipados.perspective")) { [weak self] in
        self?.togglePerspective()
    }
    private lazy var modifyButton = WorkspaceButton(WorkspaceStyle.text("modify"), action: {})
    private lazy var patternButton = WorkspaceButton(WorkspaceStyle.text("pattern"), action: {})
    private lazy var constraintsButton = WorkspaceButton(WorkspaceStyle.text("constraints"), activationEvent: .primaryActionTriggered) { [weak self] in self?.showConstraints() }
    private lazy var dimensionsButton = WorkspaceButton(SketchText.text("dimension"), activationEvent: .primaryActionTriggered) { [weak self] in self?.showDimensions() }
    private lazy var constructionButton = WorkspaceButton(SketchText.text("construction")) { [weak self] in
        guard let self, self.state?.sketch != nil else { return }
        self.run("tool.construction", params: ["enabled": self.sketchInput?.construction != true])
    }
    private lazy var sketchQuickTools: [(String, WorkspaceButton)] = [
        ("sketch.point", "draw_point"),
        ("sketch.line", "line"), ("sketch.rectangle.two_point", "rectangle"),
        ("sketch.circle.center", "circle"), ("sketch.offset", "offset"), ("sketch.fillet", "fillet"), ("sketch.delete", "delete"), ("sketch.trim", "trim")
    ].map { id, label in
        (id, WorkspaceButton(SketchText.text(label)) { [weak self] in self?.activateSketchTool(id) })
    }
    private var state: WorkspaceState?
    private var selectionExtrudeTrigger = SelectionToolTrigger<WorkspaceEntity>()
    private var selectionEdgeTrigger = SelectionToolTrigger<WorkspaceEntity>()
    private var edgeSelectorContext: (document: String, revision: UInt64)?
    private enum AutomaticModellingSource { case extrude, edges }
    private var historyActivation: (feature: UInt64, document: String)?
    private var editSketchOnHistorySelection = SketchHeaderAction.immediateEditing(NativeEnvironment.current.preferences?.object(forKey: SketchHeaderAction.immediateEditingKey) as? Bool)
    private var highlightHistorySelection = HistoryFeatureEmphasis.enabled(NativeEnvironment.current.preferences?.object(forKey: HistoryFeatureEmphasis.preferenceKey) as? Bool)
    private var rollbackFeatureEditing = ModellingFormPresentation.rollbackEditing(NativeEnvironment.current.preferences?.object(forKey: ModellingFormPresentation.rollbackEditingKey) as? Bool)
    private var issuingHistoryPlaybackCommand = false
    private var historyPlaybackGeneration: UInt64 = 0
    private var historyPlaybackFrame: (document: String, position: Int, complete: (Bool) -> Void)?
    private var visibleRows: [WorkspaceRow] = []
    private var rowByID: [String: WorkspaceRow] = [:]
    private var parents: Set<String> = []
    private var collapsed: Set<String> = []
    private var browserOpen = false
    private var browserAnimationGeneration: UInt64 = 0
    private var browserControlsEnabled: Bool?
    private var inspectorOpen = false
    private var multiple = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.multipleSelection") as? Bool ?? true
    private var filter = WorkspaceSelectionFilter(storedValue: NativeEnvironment.current.preferences?.string(forKey: "SolidCraft.workspace.selectionFilter"))
    private var perspective = false
    private weak var viewControlsPopover: WorkspaceViewPopover?
    private var viewPresentation: ViewControlsPresentation?
    private var viewControlPending = false
    private var active = false
    private var generation: UInt64 = 0
    private var failure: String?
    private var pending = ""
    private var previewStale = false
    private var developmentCheckStarted = false
#if DEBUG
    private var groupedInspectorFrameReady = false
    private var gridAxesCheckAfterFrame: (() -> Void)?
    private var assemblyCheckRunning = false
    private var assemblyCheckTicket: UInt64 = 0
    private var assemblyCheckSignal: DispatchSourceSignal?
    private var assemblyCheckContinue: (() -> Void)?
    private var assemblyCheckWorkspace: ((WorkspaceState) -> Void)?
    private var browserCheckWorkspace: ((WorkspaceState) -> Void)?
    private var historyCheckWorkspace: ((WorkspaceState) -> Void)?
    private var historyDeleteConfirmation: (() -> Void)?
    private var browserDeleteConfirmation: (() -> Void)?
    private var browserNameSubmission: (() -> Void)?
    private var historyMenuDelete: (() -> Void)?
    private var historyMenuSuppress: (() -> Void)?
    private var assemblyCheckBegan: ((Result<ModellingState, BridgeError>) -> Void)?
    private var assemblyCheckEvaluated: ((Result<ModellingState, BridgeError>, Bool) -> Void)?
    private var assemblyCheckCancelled: ((Result<ModellingState, BridgeError>) -> Void)?
    private var assemblyCheckFrame: (document: String, revision: UInt64, preview: Bool, stage: String, next: () -> Void)?
    private var assemblyCheckLog: URL?
    private var assemblyCheckFile: URL?
    private var assemblyCheckFrameID: UInt64 = 0
    private var assemblyCheckArmID: UInt64 = 0
    private var assemblyCheckSlideID: UInt64 = 0
    private var assemblyCheckHingeID: UInt64 = 0
    private var assemblyCheckSliderID: UInt64 = 0
#endif
    private var layout: WorkspaceLayout?
    private var numericToken: UInt64?
    private var numericContext: (document: String, revision: UInt64)?
    private var referenceDimensionID: String?
    private var editor: NumericExpressionEditor?
    private weak var inlineNumericEditor: NumericValueEditorController?
    private var numericStarting = false
    private var numericGeneration: UInt64 = 0
    private let modellingAutomaticPreview = DraftPreviewDebouncer()
    private var transformCommitPending = false
    private var sketchInput: SketchInputPresentation?
    private var projectionConstruction = true
    private var projectionLinked = true
    private var projectionBusy = false
    private var planeDraft: (value: Any, label: String)?
    private var planeGeneration: UInt64 = 0
    private var planeConfirming = false
    private var planeChoosing = false
    private var referenceLabels: [String: WorkspaceButton] = [:]
    private var latestReferenceLabels: [ReferenceLabelPresentation] = []
    private var showAllConstraints = false
    private var annotationLabels: [String: SketchDimensionControl] = [:]
    private var sketchAnnotations: [String: SketchAnnotationPresentation] = [:]
    private var constraintLabels: [String: UILabel] = [:]
    private struct TransformDraft {
        let entities: [String]
        let rotate: Bool
        let copy: Bool
        var offset = false
        var fillet: WorkspaceConstraintAction?
        var chain = true
        var flip = false
    }
    private var transformDraft: TransformDraft?
    private var transformEditors: [(name: String, kind: String, editor: NumericExpressionEditor)] = []
    private var transformGeneration: UInt64 = 0
    private var transformMessage: WorkspaceMessage?
    private var transformBusy = false
    private var automaticFaceParameters: [String: PresentationJSON]?
    private var modellingSelectionSource: AutomaticModellingSource?
    private var modellingStarting = false
    private var modellingToken: UInt64?
    private var modellingFeature: UInt64?
    private var modellingContext: (document: String, revision: UInt64)?
    private var modellingGeneration: UInt64 = 0
    private var modellingInspector: ModellingInspector?
    private var modelValue: ModelValuePresentation?
    private var acceptsModelValueFrame = false
    private weak var modelValueEditor: NumericValueEditorController?
    private lazy var modelValueButton = WorkspaceButton(HandleText.text("edit_value")) { [weak self] in self?.editModelValue() }
    private var moveHandlePlacement: MoveHandlePlacement?
    private var moveHandleHeld = false
    private lazy var moveCopyButton = WorkspaceButton(NativeText.value("ui.ipados.body_move.copy")) { [weak self] in
        guard let self, let form = self.modellingInspector, form.operation == "solid.move", form.handleEntryEnabled,
              self.moveHandlePlacement != nil, self.moveControlsReady, case .bool(let copy) = form.params["copy"] else { return }
        form.selectFieldChoice("copy", value: .bool(!copy))
    }
    private var moveControlsReady: Bool {
        !moveHandleHeld && !session.toolActivityInFlight && handleRead == nil && presentedViewController == nil
    }
    private var modellingSelectionPending = false
    private var handleRead: UUID?
    private var modellingInspectPending = false
    private var modellingCommitting = false
    private var modellingPreviewQueue = ModellingPreviewQueue()
    private var modellingFormVersion: UInt64 = 0
    private var modellingContextInspectInFlight = false
    private var pendingModellingContext: [String: PresentationJSON]?
    private var modellingContextNeedsRefresh = false
    private enum ModellingSubmission: String { case preview, commit, viewportTap = "viewport_tap" }
    private var submitAfterModellingContext: ModellingSubmission?
    private var selectedAssemblyRowID: String?
    private var lastOperationFeedback: [String] = []
    private weak var projectsBrowser: ProjectBrowserController?
    private var projectsStartupReady = false
    private var projectsStartupHandled = false
    private var importingIntoProject = false
    private var pendingExport: URL?
    private var preparingExport = false
    private var hasLocalSave = false
    private var localSaveLabel: String?
    private var documentStatus = WorkspaceStyle.text("unsaved_session")
    private var keyboardTop: CGFloat?
    // Toolbar and browser placement are fixed; ignore saved legacy preferences.
    private let railRight = false
    private static let handleButtonAppearanceKey = "SolidCraft.workspace.numericMenusFollowAppearance"
    private var handleButtonsFollowAppearance = (NativeEnvironment.current.preferences?.bool(forKey: handleButtonAppearanceKey) ?? false)
    private var appearance = (NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.appearance") as? Int) ?? 2
    // The floating workspace is the only supported presentation; ignore saved legacy values.
    private let compactChrome = true
    private var homeToolbar = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.homeToolbar") as? Bool ?? true
    private var compactInspector = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.compactInspector") as? Bool ?? true
    private var compactToolControls = ModellingFormPresentation.compactToolControls(NativeEnvironment.current.preferences?.object(forKey: ModellingFormPresentation.compactToolControlsKey) as? Bool)
    private var tuckExtrudeOptions = NativeEnvironment.current.preferences?.object(forKey: ModellingFormPresentation.tuckExtrudeOptionsKey) as? Bool ?? true
    private var useBottomSafeArea = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.useBottomSafeArea") as? Bool ?? true
    private var pinnedBrowser = (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.pinnedBrowser") ?? false)
    private var featuresInBrowser = BrowserFeatureVisibility.restored(NativeEnvironment.current.preferences?.object(forKey: BrowserFeatureVisibility.key) as? Bool)
    private let leftBrowser = true
    private var diagnostics = (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.diagnostics") ?? false)
    private var gridVisible = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.gridVisible") as? Bool ?? true
    private var verticalGrid = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.verticalGrid") as? Bool ?? false
    private var integratedGridAxes = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.integratedGridAxes") as? Bool ?? true
    private var vibrantAxes = (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.vibrantAxes") ?? false)
    private var originInBrowser = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.originInBrowser") as? Bool ?? false
    private var resetChromeOffsets = false
    private var sketchRotationSnap = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.sketchRotationSnap") as? Bool ?? true
    private var twoFingerTwist = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.twoFingerTwist") as? Bool ?? true
    private var viewpointOrbit = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.viewpointOrbit") as? Bool ?? true
    private var dragStepMM = DragResolution.current
    private var directHandles = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.directHandles") as? Bool ?? true
    private var automaticSubtract = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.automaticSubtract") as? Bool ?? true
    private var extrusionDragOutline = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.extrusionDragOutline") as? Bool ?? true
    private var inlineDimensions = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.inlineDimensions") as? Bool ?? true
    private var freeDimensions = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.freeDimensions") as? Bool ?? true
    private var distinguishDimensions = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.distinguishDimensions") as? Bool ?? true
    private var repeatRectangles = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.repeatRectangles") as? Bool ?? false
    private var constructionDashes = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.constructionDashes") as? Bool ?? true
    private var constrainedGreen = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.constrainedGreen") as? Bool ?? true
    private var cancelToolsOnDismiss = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.cancelToolsOnDismiss") as? Bool ?? true
    private var extrudeOnSketchSelection = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.extrudeOnSketchSelection") as? Bool ?? true
    private var extrudeOnFaceSelection = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.extrudeOnFaceSelection") as? Bool ?? true
    private var edgeToolsOnSelection = EdgeToolSelection.restored(NativeEnvironment.current.preferences?.object(forKey: EdgeToolSelection.key) as? Bool)
    private var automaticExtrudeDepth = (NativeEnvironment.current.preferences?.bool(forKey: ModellingFormPresentation.automaticExtrudeDepthKey) ?? false)
    private var edgeLengthReadout = EdgeLengthReadout.restored(NativeEnvironment.current.preferences?.object(forKey: EdgeLengthReadout.key) as? Bool)
    private var edgeDiameterReadout = EdgeLengthReadout.diameterRestored(NativeEnvironment.current.preferences?.object(forKey: EdgeLengthReadout.diameterKey) as? Bool)
    private var visualPlaneSelection = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.visualPlaneSelection") as? Bool ?? true
    private var revealSketchPlanes = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.revealSketchPlanes") as? Bool ?? true
    private var legacyOriginPlanes = (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.legacyOriginPlanes") ?? false)
    private var axisLabelsVisible = (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.axisLabels") ?? false)
    private var originVisibility = NativeEnvironment.current.preferences?.dictionary(forKey: "SolidCraft.workspace.originVisibility") as? [String: Bool] ?? [:]
    private static let originItems = ["O", "X", "Y", "Z", "XY", "XZ", "YZ"]
    private static let originAxes = ["X", "Y", "Z"]
    private static let originPlanes = ["XY", "XZ", "YZ"]
    private var originExpanded = true

    private var numericEditing: Bool { numericStarting || numericToken != nil || referenceDimensionID != nil || transformDraft != nil }
    private var modellingEditing: Bool { modellingStarting || modellingToken != nil }
    private var textEntryActive: Bool { browserSearchField.isFirstResponder || modelValueEditor?.editor.field.isFirstResponder == true || editor?.field.isFirstResponder == true || transformEditors.contains { $0.editor.field.isFirstResponder } || modellingInspector?.textEntryActive == true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WorkspaceStyle.background
        applyAppearance()
        view.addSubview(workspace)
        workspace.addSubview(canvas)
        let tapAway = UITapGestureRecognizer(target: self, action: #selector(applyDraftFromChrome))
        tapAway.delegate = self
        tapAway.delaysTouchesEnded = true
        workspace.addGestureRecognizer(tapAway)
        workspace.addSubview(top)
        workspace.addSubview(status)
        workspace.addSubview(railScroll)
        workspace.addSubview(extrusionRailScroll)
        extrusionRailScroll.isHidden = true
        extrusionRailScroll.contentInsetAdjustmentBehavior = .never
        extrusionRailScroll.backgroundColor = .clear
        extrusionRailScroll.showsVerticalScrollIndicator = false
        workspace.addSubview(featureHistory)
        workspace.addSubview(scrim)
        workspace.addSubview(browserPanel)
        workspace.addSubview(inspectorPanel)
        workspace.addSubview(inspectorPointer)
        navigationScroll.delegate = self
        scrim.backgroundColor = WorkspaceStyle.scrim
        scrim.addAction(UIAction { [weak self] _ in self?.closePanels() }, for: .touchUpInside)
        scrim.accessibilityLabel = WorkspaceStyle.text("close")
        scrim.accessibilityIdentifier = "workspace-modal-scrim"
        top.addSubview(titleLabel); top.addSubview(subtitle); top.addSubview(topScroll)
        top.addGestureRecognizer(documentHeaderHold)
        titleLabel.numberOfLines = 1
        titleLabel.accessibilityTraits = .header
        subtitle.numberOfLines = 2
        updateSubtitle()
        topActions.axis = .horizontal; topActions.spacing = 2
        [undoButton, redoButton, browserButton, inspectorButton, viewButton].forEach(topActions.addArrangedSubview)
        topScroll.addSubview(topActions)
        topScroll.showsHorizontalScrollIndicator = true
        topActions.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topActions.leadingAnchor.constraint(equalTo: topScroll.contentLayoutGuide.leadingAnchor),
            topActions.trailingAnchor.constraint(equalTo: topScroll.contentLayoutGuide.trailingAnchor),
            topActions.topAnchor.constraint(equalTo: topScroll.contentLayoutGuide.topAnchor),
            topActions.bottomAnchor.constraint(equalTo: topScroll.contentLayoutGuide.bottomAnchor),
            topActions.heightAnchor.constraint(equalTo: topScroll.frameLayoutGuide.heightAnchor)
        ])
        rail.axis = .vertical; rail.spacing = 8; rail.alignment = .fill
        [selectButton, createSketchButton, sketchToolsButton, finishChainButton, finishSketchButton, modellingButton, assemblyButton, radiusButton, toolsMoreButton, cancelToolButton].forEach(rail.addArrangedSubview)
        railScroll.addSubview(rail)
        rail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rail.leadingAnchor.constraint(equalTo: railScroll.contentLayoutGuide.leadingAnchor),
            rail.trailingAnchor.constraint(equalTo: railScroll.contentLayoutGuide.trailingAnchor),
            rail.topAnchor.constraint(equalTo: railScroll.contentLayoutGuide.topAnchor),
            rail.bottomAnchor.constraint(equalTo: railScroll.contentLayoutGuide.bottomAnchor),
            rail.widthAnchor.constraint(equalTo: railScroll.frameLayoutGuide.widthAnchor)
        ])
        railScroll.showsVerticalScrollIndicator = false
        railScroll.backgroundColor = WorkspaceStyle.surface
        railScroll.layer.cornerRadius = WorkspaceStyle.radius
        canvas.accessibilityIdentifier = "native-cad-surface"
        canvas.isAccessibilityElement = true
        canvas.accessibilityLabel = WorkspaceStyle.text("viewport")
        canvas.accessibilityHint = WorkspaceStyle.text("select_hint")
        status.numberOfLines = 2
        status.accessibilityIdentifier = "workspace-status"
        status.text = WorkspaceStyle.text("loading")
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 56
        table.dataSource = self; table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "model-row")
        table.accessibilityIdentifier = "workspace-model-browser"
        // Avoid UIKit's context-menu preview, which can summon the keyboard.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(browserRowHeld(_:)))
        hold.cancelsTouchesInView = true
        table.addGestureRecognizer(hold)
        let secondary = UITapGestureRecognizer(target: self, action: #selector(browserRowHeld(_:)))
        secondary.buttonMaskRequired = .secondary
        secondary.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        table.addGestureRecognizer(secondary)
        browserPanel.content.addSubview(table)
        browserFindButton.systemArtwork("magnifyingglass", compact: true)
        browserFindButton.accessibilityIdentifier = "browser-find"
        browserPanel.setHeaderAction(browserFindButton)
        browserSearchBar.axis = .vertical; browserSearchBar.spacing = 4
        let searchEntry = UIStackView(arrangedSubviews: [browserSearchField, browserSearchDismiss])
        searchEntry.axis = .horizontal; searchEntry.spacing = 4
        browserSearchField.placeholder = BrowserText.text("find")
        browserSearchField.accessibilityLabel = BrowserText.text("find")
        browserSearchField.accessibilityIdentifier = "browser-search-field"
        browserSearchField.font = .preferredFont(forTextStyle: .body)
        browserSearchField.adjustsFontForContentSizeCategory = true
        browserSearchField.backgroundColor = WorkspaceStyle.fieldBackground
        browserSearchField.borderStyle = .roundedRect
        browserSearchField.clearButtonMode = .always
        browserSearchField.autocorrectionType = .no
        browserSearchField.spellCheckingType = .no
        browserSearchField.autocapitalizationType = .none
        browserSearchField.returnKeyType = .done
        browserSearchField.addAction(UIAction { [weak self] _ in self?.browserQueryChanged() }, for: .editingChanged)
        browserSearchField.addAction(UIAction { [weak self] _ in
            self?.browserSearchField.resignFirstResponder(); self?.updateAvailability()
        }, for: .editingDidEndOnExit)
        browserSearchField.addAction(UIAction { [weak self] _ in
            self?.canvas.cancelInput(); self?.updateAvailability()
        }, for: [.editingDidBegin, .editingDidEnd])
        browserSearchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        browserSearchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        browserSearchDismiss.artwork("close", compact: true)
        browserSearchDismiss.widthAnchor.constraint(equalToConstant: 44).isActive = true
        browserSearchDismiss.accessibilityIdentifier = "browser-dismiss-find"
        browserMatchCount.numberOfLines = 0
        browserMatchCount.accessibilityIdentifier = "browser-match-count"
        browserSearchBar.addArrangedSubview(searchEntry); browserSearchBar.addArrangedSubview(browserMatchCount)
        browserSearchBar.isHidden = true
        browserPanel.content.addSubview(browserSearchBar)
        browserMessage.textAlignment = .center
        browserMessage.text = WorkspaceStyle.text("loading")
        browserMessage.isUserInteractionEnabled = true
        browserMessage.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(retryBrowser)))
        table.backgroundView = browserMessage
        inspectorPanel.content.addSubview(inspectorScroll)
        inspectorScroll.keyboardDismissMode = .interactive
        inspectorScroll.addSubview(properties)
        properties.axis = .vertical; properties.spacing = 18
        properties.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            properties.topAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.topAnchor, constant: 12),
            properties.leadingAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.leadingAnchor, constant: 16),
            properties.trailingAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.trailingAnchor, constant: -16),
            properties.bottomAnchor.constraint(equalTo: inspectorScroll.contentLayoutGuide.bottomAnchor, constant: -20),
            properties.widthAnchor.constraint(equalTo: inspectorScroll.frameLayoutGuide.widthAnchor, constant: -32)
        ])
        for (button, id) in [(undoButton, "undo"), (redoButton, "redo"), (browserButton, "browser"),
                             (inspectorButton, "inspector"), (viewButton, "view"), (selectButton, "select"),
                             (radiusButton, "radius"), (settingsButton, "settings"), (toolsMoreButton, "tools")] {
            button.accessibilityIdentifier = "workspace-" + id
        }
        configureChrome()
        featureHistory.onPreferredSizeChange = { [weak self] in self?.view.setNeedsLayout() }
        featureHistory.onToggle = { [weak self] in
            guard let self else { return }
            self.canvas.cancelInput()
            self.historyExpanded.toggle()
            self.featureHistory.setExpanded(self.historyExpanded)
            self.relayoutPanels()
        }
        featureHistory.onSelect = { [weak self] id in
            guard let self else { return }
            if self.state?.modelling?.attentionFeatures.contains(where: { $0.id == id }) == true {
                self.showFeatureDiagnostics(id)
            } else { self.activateHistoryFeature(id) }
        }
        featureHistory.onShowActions = { [weak self] id, source in self?.showHistoryFeatureActions(id, source: source) }
        featureHistory.onMove = { [weak self] position in
            self?.historyActivation = nil; self?.moveHistory(to: position)
        }
        featureHistory.onScrubBegan = { [weak self] in self?.historyActivation = nil; self?.canvas.cancelInput() }
        featureHistory.onScrubMove = { [weak self] position, completion in
            guard let self else { completion(false); return }
            self.moveHistory(to: position) { result in
                if case .success = result { completion(true) } else { completion(false) }
            }
        }
        featureHistory.onPlaybackChanged = { [weak self] in
            guard let self else { return }
            self.historyPlaybackGeneration &+= 1
            self.historyActivation = nil
            if !self.featureHistory.isPlaying { self.historyPlaybackFrame = nil }
            self.updateAvailability()
        }
        featureHistory.onPlaybackMove = { [weak self] position, completion in
            guard let self, self.active, self.historyCanNavigate, let document = self.state?.document_id else { completion(false); return }
            let expected = self.historyPlaybackGeneration
            self.issuingHistoryPlaybackCommand = true
            self.moveHistory(to: position) { [weak self] result in
                guard let self, self.historyPlaybackGeneration == expected, self.featureHistory.isPlaying else { return }
                guard case .success = result, self.state?.document_id == document else { completion(false); return }
                self.historyPlaybackFrame = (document, position, completion)
                self.completeHistoryPlaybackFrame()
            }
            self.issuingHistoryPlaybackCommand = false
        }
        session.onCommandWillBegin = { [weak self] command in
            guard let self, !self.issuingHistoryPlaybackCommand, !command.hasPrefix("view.") else { return }
            self.canvas.resetSelectionTapAction()
            self.featureHistory.cancelPlayback()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: FoundationController, _: UITraitCollection) in
            controller.rebuildMenus()
            if controller.compactChrome {
                [controller.top, controller.status].forEach(WorkspaceStyle.floatingSurface)
            }
        }
        canvas.onResize = { [weak self] in self?.updateSurface() }
        canvas.connectedEdgeSelectionEnabled = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.connectedEdgeSelection") as? Bool ?? true
        canvas.bodyMoveTapEnabled = NativeEnvironment.current.preferences?.object(forKey: BodyMoveRequest.preferenceKey) as? Bool ?? true
        canvas.historyGesturesEnabled = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.historyGestures") as? Bool ?? true
        canvas.onUndo = { [weak self] in
            guard let self, self.active, self.undoButton.isEnabled else { return }
            self.run("edit.undo")
        }
        canvas.onRedo = { [weak self] in
            guard let self, self.active, self.redoButton.isEnabled else { return }
            self.run("edit.redo")
        }
        canvas.onPreviousTool = { [weak self] in
            guard let self, !self.numericEditing, !self.modellingEditing else { return }
            self.session.command("tool.previous")
        }
        canvas.onCancel = { [weak self] in self?.session.cancelInput() }
        canvas.onInput = { [weak self] sample in
            if sample.phase == .began { self?.historyActivation = nil }
            var sample = sample
            if let self, sample.body_move_tap, self.modellingEditing {
                sample.body_move_tap = self.modellingSelectionSource == .extrude && !self.modellingCommitting &&
                    (self.modellingStarting || self.automaticFaceParameters != nil && self.modellingInspector?.params == self.automaticFaceParameters)
            }
            self?.session.record(sample)
        }
        canvas.onAppearanceChange = { [weak self] in self?.updateCanvasAppearance() }
        session.onFailure = { [weak self] error in self?.showFailure(error) }
        session.onWorkspace = { [weak self] value in self?.receive(value) }
        session.onSketchInput = { [weak self] value in
            guard let self, self.sketchInput != value else { return }
            let projectionChanged = self.sketchInput?.projection != value?.projection
            let constructionChanged = self.sketchInput?.construction != value?.construction
            self.sketchInput = value; self.updateStatus(); self.rebuildMenus()
            if value?.finish_chain_at == nil { self.endpointActionInFlight = false }
            self.layoutEndpointActions()
            if constructionChanged || projectionChanged { self.updateAvailability() }
            if projectionChanged { self.rebuildInspector(); self.view.setNeedsLayout() }
        }
        session.onSketchAnnotations = { [weak self] annotations in self?.showSketchAnnotations(annotations) }
        canvas.dimensionAt = { [weak self] point in
            guard let self, self.sketchInput?.projection == nil else { return nil }
            return self.annotationLabels.filter { id, label in
                guard let annotation = self.sketchAnnotations[id] else { return false }
                return DimensionTapTracker.hitFrame(label.frame, helper: annotation.dimension_type != nil).contains(point)
            }.min { a, b in
                hypot(a.value.center.x - point.x, a.value.center.y - point.y) < hypot(b.value.center.x - point.x, b.value.center.y - point.y)
            }?.key
        }
        canvas.onDimensionTap = { [weak self] id in self?.editSketchAnnotation(id) }
        session.onConstraintIndicators = { [weak self] indicators in self?.showConstraintIndicators(indicators) }
        session.onReferenceLabels = { [weak self] labels in self?.showReferenceLabels(labels) }
        session.onViewPresentation = { [weak self] value in
            guard let self, self.viewPresentation != value else { return }
            self.viewPresentation = value
            self.perspective = value.camera.fov > 0
            self.rebuildViewMenu()
            self.projectionButton.active(self.perspective)
            self.table.reloadSections(IndexSet(integer: 0), with: .none)
        }
        modelValueButton.accessibilityIdentifier = "workspace-model-value"
        modelValueButton.accessibilityLabel = HandleText.text("edit_value")
        modelValueButton.isHidden = true
        WorkspaceStyle.floatingSurface(modelValueButton)
        workspace.insertSubview(modelValueButton, aboveSubview: canvas)
        moveCopyButton.accessibilityIdentifier = "workspace-move-copy"
        moveCopyButton.isHidden = true
        WorkspaceStyle.floatingSurface(moveCopyButton)
        workspace.insertSubview(moveCopyButton, aboveSubview: canvas)
        endpointApplyButton.artwork("finish", compact: true)
        endpointApplyButton.accessibilityIdentifier = "sketch-endpoint-finish"
        endpointApplyButton.accessibilityHint = SketchText.text("finish_chain")
        endpointCancelButton.artwork("close", compact: true)
        endpointCancelButton.configuration?.baseForegroundColor = WorkspaceStyle.error
        endpointCancelButton.accessibilityIdentifier = "sketch-endpoint-cancel"
        workspace.insertSubview(endpointActions, aboveSubview: canvas)
        session.onMoveHandles = { [weak self] token, points, held in
            guard let self else { return }
            self.moveHandlePlacement = self.acceptsModelValueFrame && token != nil && token == self.modellingToken
                ? points.flatMap { MoveHandlePlacement(points: $0, viewport: self.canvas.frame) } : nil
            self.moveHandleHeld = held
        }
        session.onModelValue = { [weak self] value in
            guard let self else { return }
            self.modelValue = self.acceptsModelValueFrame ? value : nil
            self.layoutModelValue()
        }
        session.onModelHandleSettled = { [weak self] token, error in self?.readHandleResult(token, error: error) }
        session.onBodyMoveRequested = { [weak self] request in
            guard let self, self.canvas.bodyMoveTapEnabled, let state = self.state,
                  state.document_id == request.document_id, state.geometry_revision == request.geometry_revision else { return }
            // The engine may have rejected a first-tap Extrude while the second
            // contact was already down. Its callback cannot replace this form.
            if self.modellingStarting && self.modellingSelectionSource == .extrude { self.clearModelling() }
            guard self.canOpenSelectionTool(state) else { return }
            self.beginModelling(operation: "solid.move", bodyMoveRequest: request)
        }
        session.onModelApplyRequested = { [weak self] token in
            guard let self, self.modellingToken == token else { return }
            self.requestDraftApply(.viewportTap)
        }
        session.onModelDismissed = { [weak self] token in
            guard let self, self.modellingToken == token else { return }
            // Rust already invalidated the token and any pending preview. Drop
            // the matching native form even if selection was already empty.
            self.cancelModelling(alreadyDismissed: true)
            self.inspectorOpen = false; self.browserOpen = false
            self.relayoutPanels(); self.session.refreshWorkspace()
        }
        session.onStatus = { [weak self] message in
            guard let self else { return }
            self.pending = message; self.failure = nil; self.updateStatus(); self.updateAvailability()
            self.showStartupProjectsIfReady()
        }
        session.onFrame = { [weak self] presented, revision, epoch, cameraEpoch, documentID, metrics, preview, previewStale, _ in
            guard let self, self.active else { return }
            self.acceptsModelValueFrame = false
            if presented {
                guard let metrics, metrics.count == 3, let pixels = self.canvas.pixelSize,
                      abs(metrics[0] * metrics[2] - Double(pixels.width)) < 0.01,
                      abs(metrics[1] * metrics[2] - Double(pixels.height)) < 0.01,
                      abs(metrics[2] - Double(self.canvas.contentScaleFactor)) < 0.000001 else { return }
                self.canvas.geometryRevision = revision; self.canvas.viewportEpoch = epoch
                self.canvas.cameraEpoch = cameraEpoch; self.canvas.documentID = documentID
                self.canvas.displayingPreview = preview
                self.completeHistoryPlaybackFrame()
                self.acceptsModelValueFrame = true
                let staleChanged = self.previewStale != previewStale
                self.previewStale = previewStale
                if previewStale && staleChanged { self.modellingInspector?.invalidatePreview() }
                if staleChanged { self.updateStatus() }
            }
            #if DEBUG
            if presented {
                self.groupedInspectorFrameReady = true
                if let next = self.gridAxesCheckAfterFrame {
                    self.gridAxesCheckAfterFrame = nil
                    next()
                }
            }
            if presented, !self.developmentCheckStarted {
                if ProcessInfo.processInfo.arguments.contains("--input-check") {
                    self.developmentCheckStarted = true; self.session.developmentInputCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--viewport-check") {
                    self.developmentCheckStarted = true; self.session.developmentCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--workspace-check") {
                    self.developmentCheckStarted = true; self.session.developmentWorkspaceCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--sketch-check") {
                    self.developmentCheckStarted = true
                    self.session.developmentSketchCheck { [weak self] workspace in
                        guard let self else { return }
                        self.receive(workspace); self.inspectorOpen = true; self.browserOpen = false
                        self.rebuildInspector(); self.relayoutPanels()
                    }
                } else if ProcessInfo.processInfo.arguments.contains("--surface-handles-check") {
                    self.developmentCheckStarted = true; self.checkSurfaceHandlesOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--body-rotation-check") {
                    self.developmentCheckStarted = true; self.checkBodyMoveOnDevice(rotate: true)
                } else if ProcessInfo.processInfo.arguments.contains("--body-move-check") {
                    self.developmentCheckStarted = true; self.checkBodyMoveOnDevice(rotate: false)
                } else if ProcessInfo.processInfo.arguments.contains("--numeric-entry-check") {
                    self.developmentCheckStarted = true; self.checkNumericEntryOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--inline-dimension-check") {
                    self.developmentCheckStarted = true; self.checkInlineDimensionsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--reference-dimension-check") {
                    self.developmentCheckStarted = true; self.checkReferenceDimensionsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--sketch-toolbar-check") {
                    self.developmentCheckStarted = true; self.checkSketchToolbarOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--quick-access-check") {
                    self.developmentCheckStarted = true; self.checkQuickAccessOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--tool-menus-check") {
                    self.developmentCheckStarted = true; self.checkToolMenusOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--sketch-fillet-check") {
                    self.developmentCheckStarted = true; self.checkSketchFilletOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--compact-tool-controls-check") {
                    self.developmentCheckStarted = true; self.checkCompactToolControlsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--sketch-projection-check") {
                    self.developmentCheckStarted = true; self.checkSketchProjectionOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--sketch-attachment-check") {
                    self.developmentCheckStarted = true; self.checkSketchAttachmentOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--line-finish-check") {
                    self.developmentCheckStarted = true; self.checkLineFinishOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--constraints-menu-check") {
                    self.developmentCheckStarted = true; self.checkConstraintsMenuOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--assembly-check") || ProcessInfo.processInfo.arguments.contains("--face-extrude-check") || ProcessInfo.processInfo.arguments.contains("--compact-inspector-check") {
                    self.developmentCheckStarted = true; self.startAssemblyCheck()
                } else if ProcessInfo.processInfo.arguments.contains("--tool-dismissal-check") {
                    self.developmentCheckStarted = true; self.checkToolDismissalOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--edge-tools-check") {
                    self.developmentCheckStarted = true; self.checkEdgeToolsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--edge-length-check") {
                    self.developmentCheckStarted = true; self.checkEdgeLengthOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--selection-taps-check") {
                    self.developmentCheckStarted = true; self.checkSelectionTapsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--toolbar-selection-check") {
                    self.developmentCheckStarted = true; self.checkToolbarSelectionOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--feature-diagnostics-check") {
                    self.developmentCheckStarted = true; self.checkFeatureDiagnosticsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--grouped-inspector-check") {
                    self.startGroupedInspectorCheckIfReady()
                } else if ProcessInfo.processInfo.arguments.contains("--settings-check") {
                    self.developmentCheckStarted = true; self.checkSettingsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--tool-labels-check") {
                    self.developmentCheckStarted = true; self.checkToolLabelsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--properties-popup-check") {
                    self.developmentCheckStarted = true; self.checkPropertiesPopupOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--chrome-check") {
                    self.developmentCheckStarted = true; self.checkChromeOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--browser-check") || ProcessInfo.processInfo.arguments.contains("--browser-actions-check") || ProcessInfo.processInfo.arguments.contains("--browser-swipes-check") {
                    self.developmentCheckStarted = true; self.checkBrowserOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--history-playback-check") {
                    self.developmentCheckStarted = true; self.checkHistoryPlaybackOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--history-check") {
                    self.developmentCheckStarted = true; self.checkHistoryOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--deferred-changes-check") {
                    self.developmentCheckStarted = true; self.checkDeferredChangesOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--grid-axes-check") {
                    self.developmentCheckStarted = true; self.checkGridAxesOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--view-controls-check") {
                    self.developmentCheckStarted = true; self.checkViewControlsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--history-actions-check") {
                    self.developmentCheckStarted = true; self.checkHistoryActionsOnDevice()
                } else if ProcessInfo.processInfo.arguments.contains("--step-share-check") || ProcessInfo.processInfo.arguments.contains("--projects-check") {
                    self.developmentCheckStarted = true; self.checkStepSharingOnDevice()
                }
            }
            if presented { self.assemblyCheckPresented(document: documentID, revision: revision, preview: preview) }
            #endif
        }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        let expected = generation
        session.onDriveSyncIssueChange = { [weak self] id, issue in
            guard let self, self.session.currentProject?.id == id else { return }
            self.updateSubtitle()
            if let issue { UIAccessibility.post(notification: .announcement, argument: issue) }
        }
        session.onProjectChange = { [weak self] project in
            guard let self else { return }
            self.hasLocalSave = true
            self.documentStatus = ProjectText.text("saved")
            self.collapsed.removeAll(); self.selectedAssemblyRowID = nil
            self.titleLabel.text = project.name
            self.titleLabel.accessibilityLabel = project.name
            self.updateSubtitle()
        }
        session.start { [weak self] result in
            guard let self, self.generation == expected else { return }
            switch result {
            case .success:
                self.failure = nil
                self.updateCanvasAppearance()
                self.session.command("view.grid", params: ["visible": self.gridVisible, "vertical": self.verticalGrid, "integrated_axes": self.integratedGridAxes, "vibrant_axes": self.vibrantAxes])
                self.session.command("view.touch_orbit", params: ["follows_viewpoint": self.viewpointOrbit])
                self.session.command("view.touch_twist", params: ["enabled": self.twoFingerTwist])
                self.session.command("view.sketch_rotation_snap", params: ["enabled": self.sketchRotationSnap])
                self.session.command("view.drag_precision", params: ["step_mm": self.dragStepMM])
                self.session.command("view.tool_handles", params: ["enabled": self.directHandles])
                self.session.command("view.automatic_subtract", params: ["enabled": self.automaticSubtract])
                self.session.command("view.extrusion_drag_outline", params: ["enabled": self.extrusionDragOutline])
                self.session.command("view.tool_dismissal", params: ["cancel_on_dismiss": self.cancelToolsOnDismiss])
                self.session.command("tool.free_dimensions", params: ["enabled": self.freeDimensions])
                self.session.command("tool.repeat_rectangles", params: ["enabled": self.repeatRectangles])
                self.session.command("view.construction_dashes", params: ["enabled": self.constructionDashes])
                self.session.command("select.filter", params: ["filter": self.filter.rawValue])
                self.session.command("select.multiple", params: ["enabled": self.multiple])
                self.session.command("view.origin_style", params: ["legacy": self.legacyOriginPlanes])
                for (item, visible) in self.originVisibility {
                    self.session.command("view.origin", params: ["item": item, "visible": visible])
                }
                self.updateSurface()
                self.projectsStartupReady = true
                self.showStartupProjectsIfReady()
            case .failure(let error):
                self.showFailure(error)
                self.projectsStartupReady = true
                self.showStartupProjectsIfReady()
            }
        }
        rebuildMenus(); rebuildInspector(); updateAvailability()
    }

    private func configureChrome() {
        railQuickAccess?.cancelDrag(); navigationQuickAccess?.cancelDrag()
        resetChromeOffsets = true
        for stack in [topActions, rail, navigationActions, historyActions] {
            stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        }
        documentActionsButton.removeFromSuperview()
        viewButton.removeFromSuperview()
        settingsButton.removeFromSuperview()
        homeButton.updateTitle(WorkspaceStyle.text(homeToolbar ? "home" : "fit"))
        let chromeIcons: [(WorkspaceButton, String)] = [
            (undoButton, "undo"), (redoButton, "redo"), (browserButton, "list"),
            (inspectorButton, "inspect"), (selectButton, "select"),
            (radiusButton, "dimension"), (settingsButton, "settings"), (modellingButton, "extrude"),
            (modifyButton, "fillet"), (patternButton, "pattern_rect"), (assemblyButton, "component"),
            (cancelToolButton, "sketch_cancel"), (createSketchButton, "sketch"),
            (sketchToolsButton, "sketch"), (finishSketchButton, "finish"), (finishChainButton, "finish"),
            (documentActionsButton, "folder"), (homeButton, homeToolbar ? "home" : "fit"), (projectionButton, "perspective"),
            (constraintsButton, "c_parallel"), (dimensionsButton, "dimension"), (constructionButton, "construction")
        ]
        chromeIcons.forEach { $0.0.artwork($0.1, compact: compactChrome) }
        toolsMoreButton.systemArtwork("ellipsis", compact: compactChrome)
        documentActionsButton.artwork("folder", compact: true)
        viewButton.artwork("view_isometric")
        viewButton.configuration?.imagePlacement = .trailing
        viewButton.configuration?.baseForegroundColor = WorkspaceStyle.foreground
        viewButton.accessibilityIdentifier = "workspace-view-menu"
        for button in [constraintsButton, dimensionsButton] { button.toolVariants(true) }
        for button in [undoButton, redoButton, viewButton, settingsButton, toolsMoreButton, navigationMoreButton] { button.suppressesChoicesIndicator = true }
        viewButton.showsLargeContentViewer = false
        for interaction in viewButton.interactions where interaction is UILargeContentViewerInteraction { viewButton.removeInteraction(interaction) }
        for (id, button) in sketchQuickTools {
            button.commandArtwork(id, compact: true)
            button.accessibilityIdentifier = "workspace-tool-" + id
            button.toolVariants(SketchToolFamily.forButton(id) != nil)
        }
        rail.spacing = compactChrome ? 2 : 8
        if compactChrome {
            documentActionsButton.translatesAutoresizingMaskIntoConstraints = true
            top.addSubview(documentActionsButton)
            // Completion must remain visible while the drawing tools scroll.
            finishSketchButton.artwork("finish")
            finishSketchButton.translatesAutoresizingMaskIntoConstraints = true
            top.addSubview(finishSketchButton)
            [selectButton, createSketchButton].forEach(rail.addArrangedSubview)
            sketchQuickTools.forEach { rail.addArrangedSubview($0.1) }
            [sketchToolsButton, finishChainButton, modellingButton, modifyButton,
             patternButton, assemblyButton, radiusButton, toolsMoreButton, cancelToolButton].forEach(rail.addArrangedSubview)
            navigationActions.axis = .vertical; navigationActions.spacing = 2
            [homeButton, projectionButton, inspectorButton, constraintsButton, dimensionsButton, constructionButton].forEach(navigationActions.addArrangedSubview)
            viewButton.translatesAutoresizingMaskIntoConstraints = true
            workspace.addSubview(viewButton)
            WorkspaceStyle.floatingSurface(viewButton)
            settingsButton.translatesAutoresizingMaskIntoConstraints = true
            workspace.addSubview(settingsButton)
            historyActions.axis = .horizontal; historyActions.spacing = 2; historyActions.distribution = .fillEqually
            [undoButton, redoButton].forEach(historyActions.addArrangedSubview)
            // UIStackView turns this off while it owns the browser button. Its
            // floating frame is manually laid out after leaving that stack.
            browserButton.translatesAutoresizingMaskIntoConstraints = true
            workspace.addSubview(browserButton); workspace.addSubview(historyActions); workspace.addSubview(navigationScroll)
            if navigationActions.superview == nil {
                navigationScroll.addSubview(navigationActions)
                navigationActions.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    navigationActions.leadingAnchor.constraint(equalTo: navigationScroll.contentLayoutGuide.leadingAnchor),
                    navigationActions.trailingAnchor.constraint(equalTo: navigationScroll.contentLayoutGuide.trailingAnchor),
                    navigationActions.topAnchor.constraint(equalTo: navigationScroll.contentLayoutGuide.topAnchor),
                    navigationActions.bottomAnchor.constraint(equalTo: navigationScroll.contentLayoutGuide.bottomAnchor),
                    navigationActions.widthAnchor.constraint(equalTo: navigationScroll.frameLayoutGuide.widthAnchor)
                ])
            }
            navigationScroll.showsVerticalScrollIndicator = false
            [top, railScroll, navigationScroll, historyActions, browserButton, status].forEach(WorkspaceStyle.floatingSurface)
            subtitle.numberOfLines = 1
        } else {
            [undoButton, redoButton, browserButton, inspectorButton, viewButton].forEach(topActions.addArrangedSubview)
            [selectButton, createSketchButton, sketchToolsButton, finishChainButton, finishSketchButton,
             modellingButton, assemblyButton, radiusButton, toolsMoreButton, cancelToolButton].forEach(rail.addArrangedSubview)
            top.backgroundColor = .clear; status.backgroundColor = .clear
            subtitle.numberOfLines = 2
        }
        topScroll.isHidden = compactChrome
        navigationScroll.isHidden = !compactChrome; historyActions.isHidden = !compactChrome
        for scroll in [topScroll, railScroll, navigationScroll] { scroll.contentInsetAdjustmentBehavior = .never }
        topScroll.showsHorizontalScrollIndicator = !compactChrome
        // Panels are above visible chrome. Their bounds alone own UI contacts;
        // there is no full-screen hit-testing overlay in the floating layout.
        workspace.bringSubviewToFront(scrim)
        workspace.bringSubviewToFront(browserPanel); workspace.bringSubviewToFront(inspectorPanel)
        workspace.bringSubviewToFront(inspectorPointer)
        homeButton.accessibilityIdentifier = homeToolbar ? "workspace-home" : "workspace-fit"
        projectionButton.accessibilityIdentifier = "workspace-projection"
        documentActionsButton.accessibilityIdentifier = "workspace-document-actions"
        documentActionsButton.showsLargeContentViewer = false
        for interaction in documentActionsButton.interactions where interaction is UILargeContentViewerInteraction {
            documentActionsButton.removeInteraction(interaction)
        }
        constraintsButton.accessibilityIdentifier = "workspace-constraints"
        dimensionsButton.accessibilityIdentifier = "workspace-dimensions"
        constructionButton.accessibilityIdentifier = "workspace-construction"
        finishSketchButton.accessibilityIdentifier = "workspace-finish-sketch"
        cancelToolButton.accessibilityIdentifier = "workspace-cancel-tool"
        configureQuickAccess()
        // Projects keeps its compact icon-only presentation beside the title.
        let labelledControls = chromeIcons.map(\.0).filter { $0 !== documentActionsButton } + sketchQuickTools.map(\.1) + [navigationMoreButton, toolsMoreButton]
            + Array(additionalQuickTools.values) + Array(additionalNavigationTools.values)
        labelledControls.forEach { $0.toolLabels(showToolLabels) }
        viewButton.toolLabels(showToolLabels, mirrored: !railRight)
        settingsButton.toolLabels(showToolLabels, mirrored: true)
        for button in navigationActions.arrangedSubviews.compactMap({ $0 as? WorkspaceButton }) {
            button.toolLabels(showToolLabels, mirrored: !railRight)
        }
        featureHistory.toolLabels(showToolLabels)
        historyActions.identify(undoButton, as: "edit.undo")
        historyActions.identify(redoButton, as: "edit.redo")
        historyActions.groupsTools = true
        historyActions.updateGroups()
        // Group backgrounds span only the icon column. Captions keep their
        // separate chips and the wide scroll hosts stay transparent.
        for host in [railScroll, navigationScroll, historyActions] {
            host.backgroundColor = .clear; host.layer.borderWidth = 0; host.clipsToBounds = true
        }
        if state != nil { updateAvailability(); updateStatus() }
        view.setNeedsLayout()
    }

    private func receive(_ value: WorkspaceState) {
        if let context = modellingContext,
           context.document != value.document_id || context.revision != value.geometry_revision {
            clearModelling()
            failure = WorkspaceStyle.text("invalidated")
        }
        if let context = numericContext,
           context.document != value.document_id || context.revision != value.geometry_revision {
            // An external authoritative update invalidates the draft; never apply it
            // to a replacement document. Ordinary selection reports do not steal focus.
            numericGeneration &+= 1
            numericToken = nil; numericContext = nil; numericStarting = false
            clearNumericEditor()
            clearTransform()
            failure = WorkspaceStyle.text("invalidated")
        }
        let previous = state
        state = value
        if let context = edgeSelectorContext,
           context.document != value.document_id || context.revision != value.geometry_revision ||
            value.sketch != nil || value.active_tool != "select" ||
            !SelectionToolTrigger<WorkspaceEntity>.isCompatible(value.selection, source: { self.edgeSelectionSource($0) }) {
            edgeSelectorContext = nil; inspectorOpen = false
            relayoutPanels()
        }
        if SelectionToolTrigger<WorkspaceEntity>.shouldDismiss(
            automatic: modellingSelectionSource != nil, committing: modellingCommitting,
            selection: value.selection, source: {
                self.modellingSelectionSource == .edges ? self.edgeSelectionSource($0) : self.extrudeSelectionSource($0)
            }) {
            // Cancel the draft as well as its chrome, including a begin request
            // still in flight. The generation guards discard its late callback.
            cancelModelling()
            inspectorOpen = false
            relayoutPanels()
        }
        if let label = localSaveLabel {
            documentStatus = label; localSaveLabel = nil; hasLocalSave = true
        } else if hasLocalSave {
            if value.dirty == true { documentStatus = ModellingText.text("unsaved_changes") }
            else if value.dirty == false { documentStatus = ProjectText.text("saved") }
            else if previous?.geometry_revision != value.geometry_revision || previous?.document_id != value.document_id { documentStatus = ModellingText.text("unsaved_changes") }
        }
        updateSubtitle()
        if value.sketch != nil { planeDraft = nil; planeChoosing = false }
        if let previous, previous.document_id != value.document_id || previous.geometry_revision != value.geometry_revision,
           planeChoosing || planeDraft != nil {
            cancelSketchPlane()
        }
        if planeChoosing, planeDraft == nil, let selected = value.selection.first {
            if selected.type == "plane", let name = selected.name {
                previewSketchPlane(name, label: name)
            } else if selected.type == "face", let point = selected.point, let body = selected.body {
                var plane: [String: Any] = ["face": point, "body": body]
                if let index = selected.index { plane["index"] = index }
                if let path = selected.path { plane["path"] = path }
                previewSketchPlane(plane, label: SketchText.text("selected_face"))
            }
        }
        titleLabel.text = session.currentProject?.name ?? value.title
        titleLabel.accessibilityLabel = titleLabel.text
        canvas.accessibilityValue = value.selection.isEmpty ? NativeText.value("ui.ipados.no_selection") : value.selection.map(\.readout).joined(separator: ", ")
        if previous?.document_id != value.document_id {
            browserSearchField.resignFirstResponder(); browserSearchField.text = ""
            browserSearchOpen = false; browserSearching = false; browserSearchBookmark = nil
            browserSearchBar.isHidden = true; browserFindButton.active(false)
            collapsed.removeAll(); selectedAssemblyRowID = nil; lastOperationFeedback = []
        }
        if previous?.selection != value.selection, previous?.geometry_revision == value.geometry_revision {
            if let id = selectedAssemblyRowID, let row = value.rows.first(where: { $0.id == id }),
               row.entity == nil || !value.selection.contains(where: { $0 == row.entity }) {
                selectedAssemblyRowID = nil
            }
            lastOperationFeedback = []
        }
        do {
            rowByID = Dictionary(value.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            parents = Set(value.rows.compactMap(\.parent_id))
            if let id = selectedAssemblyRowID, rowByID[id] == nil { selectedAssemblyRowID = nil }
        }
        if previous?.selection != value.selection && !browserSearching {
            for row in value.rows where row.selected {
                var parent = row.parent_id
                var visited: Set<String> = []
                while let id = parent, visited.insert(id).inserted {
                    collapsed.remove(id); parent = rowByID[id]?.parent_id
                }
            }
        }
        updateRows()
        if !numericEditing && !modellingEditing { rebuildInspector() }
        if modellingToken != nil && previous?.selection != value.selection { inspectModelling() }
        updateAvailability(); rebuildMenus(); updateStatus(); view.setNeedsLayout()
        completeHistoryPlaybackFrame()
        showStartupProjectsIfReady()
#if DEBUG
        assemblyCheckWorkspace?(value)
        browserCheckWorkspace?(value)
        historyCheckWorkspace?(value)
        startGroupedInspectorCheckIfReady()
#endif
        openActivatedHistoryFeature()
        let idle = canOpenSelectionTool(value)
        if selectionExtrudeTrigger.update(document: value.document_id, revision: value.geometry_revision,
                                     selection: value.selection, enabled: true, idle: idle,
                                     source: { self.extrudeSelectionSource($0, respectingPreferences: true) }) {
            openAfterSelectionTap(value) { $0.beginModelling(operation: "solid.extrude", fromSelection: .extrude) }
        }
        if selectionEdgeTrigger.update(document: value.document_id, revision: value.geometry_revision,
                                       selection: value.selection, enabled: edgeToolsOnSelection, idle: idle,
                                       source: { self.edgeSelectionSource($0) }),
           EdgeToolSelection.operations.allSatisfy({ operation in value.modelling?.tools.contains { $0.id == operation } == true }) {
            openAfterSelectionTap(value) { controller in
                controller.edgeSelectorContext = (value.document_id, value.geometry_revision)
                controller.inspectorOpen = true; controller.browserOpen = false
                controller.rebuildInspector(); controller.relayoutPanels()
            }
        }
        if active, pending.isEmpty, !numericEditing, !modellingEditing, presentedViewController == nil,
           value.active_tool == "sketch.fillet", let fillet = value.sketch?.fillet {
            if edgeToolsOnSelection && fillet.params["points"] != nil { beginModelling(operation: "sketch.fillet") }
            else { beginTransform(entities: [], rotate: false, copy: false, fillet: fillet) }
        }
    }

    private func edgeSelectionSource(_ entity: WorkspaceEntity) -> String? {
        EdgeToolSelection.source(type: entity.type, body: entity.body)
    }

    private func canOpenSelectionTool(_ value: WorkspaceState) -> Bool {
        active && pending.isEmpty && !numericEditing && !modellingEditing &&
            !planeChoosing && planeDraft == nil && value.sketch == nil && value.active_tool == "select" &&
            !textEntryActive && presentedViewController == nil && !featureHistory.isScrubbing && !featureHistory.isPlaying
    }

    private func openAfterSelectionTap(_ source: WorkspaceState, action: @escaping (FoundationController) -> Void) {
        guard canvas.bodyMoveTapEnabled, let type = source.selection.first?.type, type == "face" || type == "edge" else {
            action(self); return
        }
        canvas.afterSingleSelectionTap { [weak self] in
            guard let self, let current = self.state, self.canOpenSelectionTool(current),
                  current.document_id == source.document_id, current.geometry_revision == source.geometry_revision,
                  current.selection == source.selection else { return }
            action(self)
        }
    }

    private func rebuildEdgeSelector(_ context: WorkspaceState) {
        inspectorPanel.setTitle(WorkspaceStyle.text("edge_tools"))
        let hint = WorkspaceStyle.label(.body, secondary: true)
        hint.text = WorkspaceStyle.text("edge_tools_hint"); properties.addArrangedSubview(hint)
        for operation in EdgeToolSelection.operations {
            guard let tool = context.modelling?.tools.first(where: { $0.id == operation }) else { continue }
            let button = WorkspaceButton(ModellingText.label(tool.label)) { [weak self] in
                guard let self, self.active, self.pending.isEmpty, !self.numericEditing, !self.modellingEditing,
                      self.edgeSelectorContext != nil, let current = self.state,
                      current.document_id == context.document_id, current.geometry_revision == context.geometry_revision,
                      current.sketch == nil, current.active_tool == "select",
                      SelectionToolTrigger<WorkspaceEntity>.isCompatible(current.selection, source: { self.edgeSelectionSource($0) }) else { return }
                self.beginModelling(operation: operation, fromSelection: .edges)
            }
            button.commandArtwork(operation)
            button.accessibilityIdentifier = "workspace-edge-" + operation
            properties.addArrangedSubview(button)
        }
        properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("selected_count"), value: String(context.selection.count)))
    }

    private func extrudeSelectionSource(_ entity: WorkspaceEntity, respectingPreferences: Bool = false) -> String? {
        switch entity.type {
        case "face" where !respectingPreferences || extrudeOnFaceSelection: return "face"
        case "profile" where !respectingPreferences || extrudeOnSketchSelection:
            // A draft can use multiple regions of one sketch, but cannot mix
            // sketches or combine sketch regions with solid faces.
            return entity.sketch.map { "profile:\($0)" }
        default: return nil
        }
    }

    private func updateRows() {
        guard let state else { return }
        let nodes = state.rows.filter {
            BrowserFeatureVisibility.includes(kind: $0.kind, folder: $0.browser?.folder, showFeatures: featuresInBrowser)
        }.map { BrowserSearchNode(id: $0.id, parent: $0.parent_id, name: browserName($0)) }
        var referenceNodes: [BrowserSearchNode] = []
        if originInBrowser {
            referenceNodes = [BrowserSearchNode(id: browserOriginPrefix + "all", parent: nil, name: SketchText.text("origin_references"))]
            referenceNodes += Self.originItems.map {
                BrowserSearchNode(id: browserOriginPrefix + $0, parent: browserOriginPrefix + "all",
                                  name: $0 == "O" ? SketchText.text("origin_point") : $0)
            }
        }
        var collapsedIDs = collapsed
        if !originExpanded { collapsedIDs.insert(browserOriginPrefix + "all") }
        let projection = BrowserSearchProjection.make(nodes: referenceNodes + nodes,
            query: browserSearchOpen ? browserSearchField.text ?? "" : "", collapsed: collapsedIDs)
        browserSearching = projection.searching
        visibleRows = projection.ids.compactMap { rowByID[$0] }
        visibleOriginRows = projection.ids.filter { $0.hasPrefix(browserOriginPrefix) }
            .map { String($0.dropFirst(browserOriginPrefix.count)) }
        browserMatchCount.text = BrowserText.text("match_count").replacingOccurrences(of: "{count}", with: String(projection.matches.count))
        browserMatchCount.isHidden = !projection.searching
        browserMessage.text = visibleRows.isEmpty && visibleOriginRows.isEmpty ?
            (projection.searching ? BrowserText.text("no_matches") : WorkspaceStyle.text("empty")) : nil
        table.reloadData()
    }

    private func browserBookmark() -> BrowserScrollBookmark {
        let first = table.indexPathsForVisibleRows?.sorted().first
        let id = first.flatMap { index -> String? in
            if index.section == 0, visibleOriginRows.indices.contains(index.row) { return browserOriginPrefix + visibleOriginRows[index.row] }
            return visibleRows.indices.contains(index.row) ? visibleRows[index.row].id : nil
        }
        return BrowserScrollBookmark(id: id, displacement: first.map { table.contentOffset.y - table.rectForRow(at: $0).minY } ?? 0,
                                     fallback: table.contentOffset.y)
    }

    private func restoreBrowserBookmark() {
        guard let bookmark = browserSearchBookmark else { return }
        browserSearchBookmark = nil
        table.layoutIfNeeded()
        var index: IndexPath?
        if let id = bookmark.id {
            if let row = visibleRows.firstIndex(where: { $0.id == id }) { index = IndexPath(row: row, section: 1) }
            else if let row = visibleOriginRows.firstIndex(where: { browserOriginPrefix + $0 == id }) { index = IndexPath(row: row, section: 0) }
        }
        let maximum = max(0, table.contentSize.height - table.bounds.height)
        table.setContentOffset(CGPoint(x: 0, y: bookmark.restoredY(rowY: index.map { table.rectForRow(at: $0).minY }, maximum: maximum)), animated: false)
    }

    private func browserQueryChanged() {
        let wasSearching = browserSearching
        if !wasSearching && browserSearchBookmark == nil { browserSearchBookmark = browserBookmark() }
        updateRows(); view.setNeedsLayout(); view.layoutIfNeeded()
        if wasSearching && !browserSearching { restoreBrowserBookmark() }
    }

    private func toggleBrowserSearch() {
        guard !numericEditing && !modellingEditing && !planeConfirming && pending.isEmpty else { return }
        if browserSearchOpen { dismissBrowserSearch(); return }
        browserSearchBookmark = browserBookmark()
        canvas.cancelInput(); browserSearchOpen = true; browserSearchBar.isHidden = false
        browserFindButton.active(true); updateRows(); view.setNeedsLayout(); view.layoutIfNeeded()
        browserSearchField.becomeFirstResponder(); updateAvailability()
        UIAccessibility.post(notification: .layoutChanged, argument: browserSearchField)
    }

    private func dismissBrowserSearch() {
        browserSearchField.resignFirstResponder(); browserSearchField.text = ""
        browserSearchOpen = false; browserSearchBar.isHidden = true; browserFindButton.active(false)
        updateRows(); view.setNeedsLayout(); view.layoutIfNeeded(); restoreBrowserBookmark(); updateAvailability()
        UIAccessibility.post(notification: .layoutChanged, argument: browserFindButton)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? visibleOriginRows.count : visibleRows.count
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "model-row", for: indexPath)
        cell.accessibilityCustomActions = nil
        if indexPath.section == 0 {
            guard visibleOriginRows.indices.contains(indexPath.row) else { return cell }
            let id = visibleOriginRows[indexPath.row]
            return originCell(cell, row: id == "all" ? 0 : (Self.originItems.firstIndex(of: id).map { $0 + 1 } ?? 0))
        }
        guard visibleRows.indices.contains(indexPath.row) else { return cell }
        let row = visibleRows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.text = browserName(row)
        content.image = WorkspaceIcon.image(row.browser?.icon ?? "component", traits: traitCollection, size: 24)
        content.imageProperties.maximumSize = CGSize(width: 24, height: 24)
        content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        content.imageToTextPadding = 8
        content.secondaryText = nil
        let diagnostic = state?.modelling?.attentionFeatures.first {
            row.entity?.type == "feature" && row.entity?.id?.readout == String($0.id)
        }
        if let severity = diagnostic?.diagnosticSeverity {
            content.secondaryText = FeatureDiagnosticStyle.label(severity)
            content.secondaryTextProperties.color = FeatureDiagnosticStyle.textColor(severity)
        }
        content.textProperties.font = .preferredFont(forTextStyle: parents.contains(row.id) ? .headline : .body)
        content.textProperties.numberOfLines = 1
        content.textProperties.color = row.browser?.drawn == false ? .secondaryLabel : .label
        var depth = 0
        var parent = row.parent_id
        var visited: Set<String> = []
        while let id = parent, visited.insert(id).inserted { depth += 1; parent = rowByID[id]?.parent_id }
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 16 + CGFloat(min(depth, 4)) * 12, bottom: 10, trailing: 8)
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.listPlainCell()
        let selected = row.selected || selectedAssemblyRowID == row.id
        background.backgroundColor = selected ? WorkspaceStyle.selectionFill : .clear
        background.cornerRadius = 8
        if let severity = diagnostic?.diagnosticSeverity {
            background.strokeColor = FeatureDiagnosticStyle.color(severity)
            background.strokeWidth = 2
        }
        cell.backgroundConfiguration = background
        let controls = UIStackView()
        controls.axis = .horizontal
        let document = state?.document_id
        let revision = state?.geometry_revision
        if let browser = row.browser, browser.visibility != nil, let visible = browser.visible {
            let label = BrowserText.text(visible ? "hide" : "show") + ": " + browserName(row)
            let eye = WorkspaceButton(label) { [weak self] in
                guard let self, let current = self.currentBrowserRow(row.id, document: document, revision: revision) else { return }
                self.setBrowserVisibility(current)
            }
            eye.artwork("eye", compact: true)
            eye.active(visible)
            eye.alpha = visible ? 1 : 0.45
            eye.availability(enabled: browserCanChange)
            eye.accessibilityIdentifier = "browser-visibility-" + row.id
            eye.accessibilityValue = BrowserText.text(browser.drawn == false ? "hidden" : "visible")
            eye.widthAnchor.constraint(equalToConstant: 44).isActive = true
            controls.addArrangedSubview(eye)
        } else { controls.addArrangedSubview(browserEmptyControl()) }
        if row.browser?.container == true || parents.contains(row.id) {
            let expand = WorkspaceButton(WorkspaceStyle.text(collapsed.contains(row.id) ? "open_group" : "close_group") + ": " + browserName(row)) { [weak self] in self?.toggleGroup(row.id) }
            expand.artwork(!browserSearching && collapsed.contains(row.id) ? "chevron_right" : "chevron", compact: true)
            expand.availability(enabled: !browserSearching)
            expand.widthAnchor.constraint(equalToConstant: 44).isActive = true
            controls.addArrangedSubview(expand)
        } else { controls.addArrangedSubview(browserEmptyControl()) }
        controls.frame = CGRect(x: 0, y: 0, width: BrowserRowColumns.width, height: BrowserRowColumns.touch)
        cell.accessoryType = .none
        cell.accessoryView = controls.arrangedSubviews.isEmpty ? nil : controls
        cell.accessibilityLabel = browserName(row)
        cell.accessibilityValue = row.browser?.drawn.map { BrowserText.text($0 ? "visible" : "hidden") }
        if let diagnostic {
            cell.accessibilityValue = [cell.accessibilityValue, FeatureDiagnosticStyle.title(diagnostic), FeatureDiagnosticStyle.detail(diagnostic)]
                .compactMap { $0 }.joined(separator: ". ")
        }
        cell.accessibilityCustomActions = browserMenu(row).children.map { item in
            UIAccessibilityCustomAction(name: item.title) { [weak self, weak cell] _ in
                guard let self, let cell, self.browserCanChange, self.presentedViewController == nil else { return false }
                if let action = item.action { self.canvas.cancelInput(); self.view.endEditing(true); action() }
                else { self.showBrowserActions(row, source: cell, menu: BrowserActionMenu(title: item.title, children: item.children)) }
                return true
            }
        }
        cell.accessibilityTraits = selected ? [.button, .selected] : .button
        cell.accessibilityHint = numericEditing ? WorkspaceStyle.text("editing_lock") : BrowserText.text("hold_for_actions")
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = "workspace-row-" + row.id
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if indexPath.section == 0 {
            guard visibleOriginRows.indices.contains(indexPath.row) else { return }
            let reference = visibleOriginRows[indexPath.row]
            if reference == "all" { if !browserSearching { originExpanded.toggle(); updateRows() } }
            else if Self.originItems.contains(reference) {
                let item = reference
                setOriginVisibility(item: item, visible: !originVisible(item))
            }
            return
        }
        guard !numericEditing, visibleRows.indices.contains(indexPath.row) else { return }
        historyActivation = nil
        let row = visibleRows[indexPath.row]
        selectedAssemblyRowID = row.assembly == nil ? nil : row.id
        lastOperationFeedback = []
        if let entity = row.entity {
            let document = state?.document_id
            canvas.cancelInput()
            session.selectEntity(entity.dictionary, additive: multiple) { [weak self] result in
                guard case .success = result, (row.kind == "sketch" || row.kind == "feature" || row.assembly != nil),
                      let self, self.state?.document_id == document, self.rowByID[row.id] != nil, !self.multiple else { return }
                if self.modellingEditing { return }
                if !self.compactToolControls { self.inspectorOpen = true; self.browserOpen = false }
                self.rebuildInspector(); self.relayoutPanels()
            }
        } else if row.assembly != nil {
            if !compactToolControls { inspectorOpen = true; browserOpen = false }
            rebuildInspector(); relayoutPanels(); table.reloadData()
        } else if parents.contains(row.id) { toggleGroup(row.id) }
    }
    private func browserEmptyControl() -> UIView {
        let space = UIView()
        space.isUserInteractionEnabled = false; space.isAccessibilityElement = false
        space.widthAnchor.constraint(equalToConstant: BrowserRowColumns.touch).isActive = true
        return space
    }

    func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        browserSwipeConfiguration(at: indexPath, leading: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        browserSwipeConfiguration(at: indexPath, leading: false)
    }

    private func browserDeleteTarget(_ row: WorkspaceRow) -> BrowserDeleteTarget? {
        let feature: UInt64?
        if case .number(let id)? = row.entity?.id { feature = id } else { feature = nil }
        return BrowserDeleteTarget.resolve(kind: row.kind, entityType: row.entity?.type, name: row.entity?.name,
            feature: feature, path: row.entity?.path, component: row.assembly?.component,
            joint: row.assembly?.joint, group: row.browser?.group)
    }

    private func browserSwipeConfiguration(at index: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
        guard index.section == 1, visibleRows.indices.contains(index.row), presentedViewController == nil else { return nil }
        let row = visibleRows[index.row], browser = row.browser
        let actions = leading ? BrowserSwipeActions.leading(available: browserCanChange,
            rename: browser?.rename != nil, folder: browser?.folder != nil && browser?.component != nil, item: browser?.key != nil)
            : BrowserSwipeActions.trailing(available: browserCanChange, target: browserDeleteTarget(row))
        guard !actions.isEmpty else { return nil }
        let document = state?.document_id, revision = state?.geometry_revision
        let configuration = UISwipeActionsConfiguration(actions: actions.map { intent in
            let title: String
            switch intent {
            case .delete: title = row.kind == "folder" ? BrowserText.text("remove_folder") : BrowserText.text("delete")
            case .rename: title = BrowserText.text("rename")
            case .newFolder: title = BrowserText.text("new_folder")
            case .moveToFolder: title = BrowserText.text("move_to_folder")
            }
            let action = UIContextualAction(style: intent == .delete ? .destructive : .normal, title: title) { [weak self] _, source, complete in
                guard let self, self.presentedViewController == nil,
                      let current = self.currentBrowserRow(row.id, document: document, revision: revision) else { complete(false); return }
                // Delete is only a request for confirmation here. Keep UIKit from
                // removing the row before the engine publishes the confirmed edit.
                complete(intent != .delete)
                self.table.setEditing(false, animated: true)
                self.performBrowserSwipe(intent, row: current, source: source)
            }
            if intent != .delete { action.backgroundColor = intent == .rename ? .systemBlue : .systemTeal }
            return action
        })
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    private func performBrowserSwipe(_ intent: BrowserSwipeAction, row: WorkspaceRow, source: UIView) {
        guard browserCanChange, presentedViewController == nil else { return }
        canvas.cancelInput(); view.endEditing(true)
        switch intent {
        case .delete: confirmBrowserDelete(row)
        case .rename:
            guard let rename = row.browser?.rename else { return }
            askBrowserName(title: BrowserText.text("rename"), initial: row.label, command: rename.command,
                params: rename.params.mapValues(\.value), rowID: row.id)
        case .newFolder:
            guard let browser = row.browser, let folder = browser.folder, let component = browser.component else { return }
            var params: [String: Any] = ["component": component, "folder": folder]
            if let key = browser.key { params["items"] = [key] }
            askBrowserName(title: BrowserText.text("new_folder"), initial: "", command: "browser.group", params: params, rowID: row.id)
        case .moveToFolder:
            guard let item = browserMenu(row).children.first(where: { $0.title == BrowserText.text("move_to_folder") }) else { return }
            // The swipe button disappears when editing ends; anchor to the row.
            let anchor: UIView = visibleRows.firstIndex(where: { $0.id == row.id }).flatMap { table.cellForRow(at: IndexPath(row: $0, section: 1)) } ?? source
            showBrowserActions(row, source: anchor, menu: BrowserActionMenu(title: item.title, children: item.children))
        }
    }

    private func confirmBrowserDelete(_ row: WorkspaceRow) {
        guard browserCanChange, presentedViewController == nil, let target = browserDeleteTarget(row), let context = state else { return }
        func show(_ impact: BrowserDeleteImpact?) {
            guard self.presentedViewController == nil,
                  let current = self.currentBrowserRow(row.id, document: context.document_id, revision: context.geometry_revision),
                  self.browserDeleteTarget(current) == target else { return }
            var message = BrowserText.text("delete_warning").replacingOccurrences(of: "{name}", with: self.browserName(current))
            if let impact {
                if !impact.deleted.isEmpty { message += "\n\n" + ModellingText.text("deleted_dependents") + "\n" + impact.deleted.joined(separator: "\n") }
                if !impact.would_fail.isEmpty { message += "\n\n" + ModellingText.text("failing_dependents") + "\n" + impact.would_fail.joined(separator: "\n") }
                if !impact.deleted_joints.isEmpty { message += "\n\n" + BrowserText.text("deleted_joints").replacingOccurrences(of: "{count}", with: String(impact.deleted_joints.count)) }
                if !impact.skipped.isEmpty { message += "\n\n" + impact.skipped.joined(separator: "\n") }
            }
            let title = row.kind == "folder" ? BrowserText.text("remove_folder") : BrowserText.text("delete")
            let alert = UIAlertController(title: title + ": " + self.browserName(current), message: message, preferredStyle: .alert)
            let confirm = { [weak self] in
                guard let self, let current = self.currentBrowserRow(row.id, document: context.document_id, revision: context.geometry_revision),
                      self.browserDeleteTarget(current) == target else { return }
                self.run(target.command, params: target.parameters.mapValues(\.value))
            }
#if DEBUG
            self.browserDeleteConfirmation = confirm
#endif
            alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: title, style: .destructive) { _ in confirm() })
            self.present(alert, animated: true)
        }
        if case .folder = target { show(nil) }
        else {
            session.browserDeleteImpact(target.parameters.mapValues(\.value)) { [weak self] result in
                guard let self, self.currentBrowserRow(row.id, document: context.document_id, revision: context.geometry_revision) != nil else { return }
                switch result {
                case .success(let impact): show(impact)
                case .failure(let error): self.showFailure(error)
                }
            }
        }
    }

    private func currentBrowserRow(_ id: String, document: String?, revision: UInt64?) -> WorkspaceRow? {
        guard browserCanChange, state?.document_id == document, state?.geometry_revision == revision else { return nil }
        return rowByID[id]
    }

    private func toggleGroup(_ id: String) {
        guard !browserSearching else { return }
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        updateRows()
    }

    private var browserCanChange: Bool {
        state != nil && !numericEditing && !modellingEditing && !planeChoosing && !planeConfirming && pending.isEmpty
    }

    private var historyContextAllowsNavigation: Bool {
        state != nil && !numericEditing && !modellingEditing && !planeChoosing && !planeConfirming &&
            state?.sketch == nil && planeDraft == nil && !textEntryActive
    }
    private var historyCanNavigate: Bool { historyContextAllowsNavigation && pending.isEmpty }

    private func completeHistoryPlaybackFrame() {
        guard let frame = historyPlaybackFrame, let state,
              state.document_id == frame.document, state.modelling?.activeFeatureCount == frame.position,
              canvas.documentID == frame.document, canvas.geometryRevision == state.geometry_revision,
              !canvas.displayingPreview else { return }
        historyPlaybackFrame = nil
        frame.complete(true)
    }

    private func moveHistory(to position: Int, completion: ((Result<Void, BridgeError>) -> Void)? = nil) {
        guard historyCanNavigate, let model = state?.modelling, let documentPosition = model.documentPosition(for: position) else {
            completion?(.failure(BridgeError(code: "disabled", message: "ui.ipados.workspace.finish_edit")))
            return
        }
        canvas.cancelInput(); failure = nil; selectedAssemblyRowID = nil
        session.command("timeline.roll_to", params: ["position": position == model.timeline.count ? "end" as Any : documentPosition], completion: completion)
    }

    private func selectHistoryFeature(_ id: UInt64, completion: ((Result<Void, BridgeError>) -> Void)? = nil) {
        guard browserCanChange, let state, let model = state.modelling,
              let feature = model.timeline.first(where: { $0.id == id }) else {
            completion?(.failure(BridgeError(code: "disabled", message: "ui.ipados.workspace.finish_edit")))
            return
        }
        canvas.cancelInput(); selectedAssemblyRowID = nil
        if feature.order >= model.activeFeatureCount {
            let document = state.document_id
            moveHistory(to: feature.order + 1) { [weak self] result in
                guard let self else { return }
                guard case .success = result, self.state?.document_id == document else { completion?(result); return }
                self.session.selectEntity(["type": "feature", "id": id], additive: false, completion: completion)
            }
        } else { session.selectEntity(["type": "feature", "id": id], additive: false, completion: completion) }
    }

    private func showHistoryFeatureActions(_ id: UInt64, source: UIView) {
        guard browserCanChange, state?.sketch == nil, presentedViewController == nil,
              let context = state, let feature = context.modelling?.timeline.first(where: { $0.id == id }) else { return }
        historyActivation = nil
        canvas.cancelInput(); view.endEditing(true)
        let sheet = UIAlertController(title: feature.name, message: nil, preferredStyle: .actionSheet)
        let suppress = { [weak self] in
            guard let self, self.browserCanChange, self.state?.sketch == nil,
                  self.state?.document_id == context.document_id,
                  self.state?.geometry_revision == context.geometry_revision,
                  let current = self.state?.modelling?.timeline.first(where: { $0.id == id }) else { return }
            self.run("timeline.suppress", params: ["feature": current.id, "suppressed": !current.suppressed])
        }
        let delete = { [weak self] in
            guard let self, self.browserCanChange, self.state?.document_id == context.document_id,
                  self.state?.geometry_revision == context.geometry_revision,
                  let current = self.state?.modelling?.timeline.first(where: { $0.id == id }) else { return }
            self.deleteFeature(current)
        }
#if DEBUG
        historyMenuDelete = delete
        historyMenuSuppress = suppress
#endif
        sheet.addAction(UIAlertAction(title: ModellingText.text(feature.suppressed ? "unsuppress" : "suppress"), style: .default) { _ in suppress() })
        sheet.addAction(UIAlertAction(title: ModellingText.text("delete_feature"), style: .destructive) { _ in delete() })
        sheet.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = source
        sheet.popoverPresentationController?.sourceRect = source.popoverAnchorRect
        present(sheet, animated: true)
    }

    private func activateHistoryFeature(_ id: UInt64) {
        guard historyCanNavigate, presentedViewController == nil, let document = state?.document_id else { return }
        historyActivation = (id, document)
        selectHistoryFeature(id) { [weak self] result in
            guard let self, self.historyActivation?.feature == id, self.historyActivation?.document == document else { return }
            if case .failure = result { self.historyActivation = nil }
            else { self.session.refreshWorkspace() }
        }
    }

    private func showFeatureDiagnostics(_ id: UInt64) {
        guard browserCanChange, state?.sketch == nil, presentedViewController == nil,
              let document = state?.document_id,
              state?.modelling?.attentionFeatures.contains(where: { $0.id == id }) == true else { return }
        historyActivation = nil
        featureHistory.cancelPlayback()
        historyExpanded = true; featureHistory.setExpanded(true)
        selectHistoryFeature(id) { [weak self] result in
            guard let self, case .success = result, self.state?.document_id == document else { return }
            self.inspectorOpen = true; self.browserOpen = false
            self.rebuildInspector(); self.relayoutPanels()
        }
        relayoutPanels()
    }

    private func openActivatedHistoryFeature() {
        guard let activation = historyActivation, let state else { return }
        guard state.document_id == activation.document,
              let feature = state.modelling?.timeline.first(where: { $0.id == activation.feature }) else { historyActivation = nil; return }
        guard historyCanNavigate, presentedViewController == nil,
              feature.order < (state.modelling?.activeFeatureCount ?? 0),
              state.selection.contains(where: { $0.type == "feature" && $0.id?.readout == String(activation.feature) }) else { return }
        historyActivation = nil
        if state.rows.first(where: { $0.id == "feature:" + String(feature.id) })?.kind == "sketch" {
            browserOpen = false; inspectorOpen = false
            if editSketchOnHistorySelection { run("sketch.edit", params: ["sketch": feature.id]) }
            relayoutPanels()
        } else { beginModelling(feature: feature.id) }
    }

    private var sketchHeaderAction: SketchHeaderAction? {
        let inSketch = state?.sketch != nil
        let selection = (state?.selection ?? []).map { entity -> UInt64? in
            guard entity.type == "feature", case .number(let id)? = entity.id else { return nil }
            return id
        }
        let sketches = Set((state?.rows ?? []).compactMap { row -> UInt64? in
            guard row.kind == "sketch", case .number(let id)? = row.entity?.id else { return nil }
            return id
        })
        return SketchHeaderAction.resolve(inSketch: inSketch, selection: selection, sketches: sketches,
            available: !numericEditing && !modellingEditing && sketchInput?.projection == nil &&
                !planeChoosing && planeDraft == nil && (inSketch || state?.active_tool == "select"))
    }

    private func performSketchHeaderAction() {
        guard active, pending.isEmpty, presentedViewController == nil, let action = sketchHeaderAction else { return }
        switch action {
        case .finish: run("sketch.finish")
        case .edit(let id):
            browserOpen = false; inspectorOpen = false
            run("sketch.edit", params: ["sketch": id]); relayoutPanels()
        }
    }

    private func browserName(_ row: WorkspaceRow) -> String {
        row.browser?.localised == true ? NativeText.value(row.label) : row.label
    }

    private func setBrowserVisibility(_ row: WorkspaceRow) {
        guard browserCanChange, let browser = row.browser, let visible = browser.visible,
              var params = browser.visibility?.mapValues(\.value) else { return }
        params["visible"] = !visible
        canvas.cancelInput()
        run("browser.visibility", params: params)
    }

    @objc private func browserRowHeld(_ gesture: UIGestureRecognizer) {
        guard gesture.state == .began || (gesture is UITapGestureRecognizer && gesture.state == .ended),
              let index = table.indexPathForRow(at: gesture.location(in: table)), index.section == 1,
              visibleRows.indices.contains(index.row), let cell = table.cellForRow(at: index) else { return }
        showBrowserActions(visibleRows[index.row], source: cell)
    }

    private func showBrowserActions(_ row: WorkspaceRow, source: UIView, menu: BrowserActionMenu? = nil) {
        guard browserCanChange, presentedViewController == nil, source.window != nil,
              rowByID[row.id] != nil else { return }
        let menu = menu ?? browserMenu(row)
        guard !menu.children.isEmpty else { return }
        canvas.cancelInput(); view.endEditing(true)
        let picker = BrowserActionController(menu: menu)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .popover
        navigation.overrideUserInterfaceStyle = workspaceInterfaceStyle
        navigation.preferredContentSize = picker.preferredContentSize
        if let popover = navigation.popoverPresentationController {
            popover.sourceView = source; popover.sourceRect = source.popoverAnchorRect
            popover.delegate = self
        }
        present(navigation, animated: true)
    }

    private func browserMenu(_ row: WorkspaceRow) -> BrowserActionMenu {
        guard let browser = row.browser else { return BrowserActionMenu(title: browserName(row), children: []) }
        let document = state?.document_id, revision = state?.geometry_revision
        func current(_ controller: FoundationController) -> WorkspaceRow? {
            controller.currentBrowserRow(row.id, document: document, revision: revision)
        }
        var actions: [BrowserActionMenu.Item] = []
        if let document, let revision, state?.sketch == nil,
           row.entity?.type == "body" || row.entity?.type == "occurrence" {
            let part = BrowserStepShare(rowID: row.id, documentID: document, geometryRevision: revision)
            actions.append(BrowserActionMenu.Item(title: ProjectText.text("share_step"), icon: "export") { [weak self] in
                guard let self, current(self) != nil, self.state?.sketch == nil else { return }
                self.exportProject(format: "step", share: true, browserPart: part)
            })
        }
        if let id = row.entity?.id, case .number(let sketch) = id,
           state?.modelling?.timeline.first(where: { $0.id == sketch })?.can_reattach == true, state?.sketch == nil {
            actions.append(BrowserActionMenu.Item(title: NativeText.value("ui.ipados.attachment.repair"), icon: "plane") { [weak self] in
                guard let self, current(self) != nil else { return }
                self.beginModelling(operation: "sketch.redefine", feature: sketch)
            })
        }
        if browser.rename != nil {
            actions.append(BrowserActionMenu.Item(title: BrowserText.text("rename"), icon: "rename") { [weak self] in
                guard let self, let row = current(self), let rename = row.browser?.rename else { return }
                self.askBrowserName(title: BrowserText.text("rename"), initial: row.label, command: rename.command,
                                    params: rename.params.mapValues(\.value), rowID: row.id)
            })
        }
        if browser.duplicate != nil, state?.sketch == nil {
            actions.append(BrowserActionMenu.Item(title: BrowserText.text("duplicate"), icon: "paste") { [weak self] in
                guard let self, let row = current(self), self.state?.sketch == nil, let duplicate = row.browser?.duplicate else { return }
                self.run(duplicate.command, params: duplicate.params.mapValues(\.value))
            })
        }
        if let visible = browser.visible, browser.visibility != nil {
            actions.append(BrowserActionMenu.Item(title: BrowserText.text(visible ? "hide" : "show"), icon: "eye") { [weak self] in
                guard let self, let row = current(self) else { return }
                self.setBrowserVisibility(row)
            })
        }
        if let folder = browser.folder, let component = browser.component {
            var params: [String: Any] = ["component": component, "folder": folder]
            if let key = browser.key { params["items"] = [key] }
            let groupParams = params
            actions.append(BrowserActionMenu.Item(title: BrowserText.text(browser.key == nil ? "new_folder" : "new_folder_with_item"), icon: "folder") { [weak self] in
                guard let self, current(self) != nil else { return }
                self.askBrowserName(title: BrowserText.text("new_folder"), initial: "", command: "browser.group", params: groupParams, rowID: row.id)
            })
            if let key = browser.key {
                let groups = state?.rows.filter { $0.kind == "folder" && $0.browser?.component == component && $0.browser?.folder == folder && $0.browser?.group != nil } ?? []
                var seen: Set<UInt64> = []
                var destinations: [BrowserActionMenu.Item] = [BrowserActionMenu.Item(title: BrowserText.text("outside_folders"), selected: browser.group == nil) { [weak self] in
                    guard let self, current(self) != nil else { return }
                    self.run("browser.move", params: ["component": component, "folder": folder, "items": [key]])
                }]
                for group in groups {
                    guard let id = group.browser?.group, seen.insert(id).inserted else { continue }
                    destinations.append(BrowserActionMenu.Item(title: browserName(group), selected: browser.group == id) { [weak self] in
                        guard let self, current(self) != nil, self.rowByID[group.id]?.browser?.group == id else { return }
                        self.run("browser.move", params: ["component": component, "folder": folder, "items": [key], "group": id])
                    })
                }
                actions.append(BrowserActionMenu.Item(title: BrowserText.text("move_to_folder"), icon: "folder", children: destinations))
            } else if let group = browser.group {
                actions.append(BrowserActionMenu.Item(title: BrowserText.text("remove_folder")) { [weak self] in
                    guard let self, current(self) != nil else { return }
                    self.run("browser.ungroup", params: ["group": group])
                })
            }
        }
        return BrowserActionMenu(title: browserName(row), children: actions)
    }

    private func askBrowserName(title: String, initial: String, command: String, params: [String: Any], rowID: String) {
        guard browserCanChange, presentedViewController == nil, let document = state?.document_id else { return }
        let revision = state?.geometry_revision
        browserSearchField.resignFirstResponder()
        canvas.cancelInput()
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial; field.placeholder = BrowserText.text("name")
            field.autocapitalizationType = .sentences
            field.accessibilityIdentifier = "browser-name"
        }
        func valid(_ text: String) -> Bool {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !value.isEmpty && value.utf8.count <= 128
        }
        alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
        let submit = { [weak self, weak alert] in
            guard let self, self.currentBrowserRow(rowID, document: document, revision: revision) != nil,
                  let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), valid(name) else { return }
            var values = params; values["name"] = name
            self.run(command, params: values)
        }
#if DEBUG
        browserNameSubmission = submit
#endif
        let save = UIAlertAction(title: BrowserText.text("save"), style: .default) { _ in submit() }
        save.isEnabled = valid(initial)
        alert.textFields?.first?.addAction(UIAction { [weak save] action in
            guard let field = action.sender as? UITextField else { return }
            save?.isEnabled = valid(field.text ?? "")
        }, for: .editingChanged)
        alert.addAction(save)
        present(alert, animated: true)
    }

    private func originVisible(_ item: String) -> Bool {
        viewPresentation?.originVisible(item) ?? (originVisibility[item] ?? planeChoosing)
    }

    private var referencesLocked: Bool {
        numericEditing || modellingEditing || planeConfirming || !pending.isEmpty || viewControlPending || viewPresentation == nil
    }

    private func setOriginVisibility(item: String? = nil, group: String? = nil, visible: Bool?) {
        guard !referencesLocked else { return }
        var params: [String: Any] = ["visible": NSNull()]
        if let visible { params["visible"] = visible }
        if let item { params["item"] = item }
        if let group { params["group"] = group }
        let items = group == "axes" ? Self.originAxes : (group == "planes" ? Self.originPlanes : item.map { [$0] } ?? Self.originItems)
        viewControlPending = true; rebuildViewMenu()
        canvas.cancelInput()
        session.command("view.origin", params: params) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                for item in items { self.originVisibility[item] = visible }
                NativeEnvironment.current.preferences?.set(self.originVisibility, forKey: "SolidCraft.workspace.originVisibility")
            }
            self.table.reloadData(); self.rebuildViewMenu()
        }
    }

    private func toggleOriginReferences() {
        guard let view = viewPresentation else { return }
        setOriginVisibility(visible: view.masterTarget)
    }

    private func toggleGrid() {
        guard !referencesLocked else { return }
        let visible = !(viewPresentation?.grid.visible ?? gridVisible)
        viewControlPending = true; rebuildViewMenu()
        session.command("view.grid", params: ["visible": visible]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.gridVisible = visible
                NativeEnvironment.current.preferences?.set(visible, forKey: "SolidCraft.workspace.gridVisible")
            }
            self.rebuildViewMenu()
        }
    }

    private func toggleVerticalGrid() {
        guard !referencesLocked else { return }
        let enabled = !(viewPresentation?.grid.vertical ?? verticalGrid)
        viewControlPending = true; rebuildViewMenu()
        canvas.cancelInput()
        session.command("view.grid", params: ["visible": viewPresentation?.grid.visible ?? gridVisible, "vertical": enabled]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.verticalGrid = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.verticalGrid")
            }
            self.table.reloadData(); self.rebuildViewMenu()
        }
    }

    private func toggleIntegratedGridAxes() {
        guard !referencesLocked else { return }
        let enabled = !(viewPresentation?.grid.integrated_axes ?? integratedGridAxes)
        viewControlPending = true; rebuildViewMenu()
        canvas.cancelInput()
        session.command("view.grid", params: ["visible": viewPresentation?.grid.visible ?? gridVisible, "integrated_axes": enabled]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.integratedGridAxes = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.integratedGridAxes")
            }
            self.table.reloadData(); self.rebuildViewMenu()
        }
    }

    private func toggleVibrantAxes() {
        guard !referencesLocked else { return }
        let enabled = !vibrantAxes
        viewControlPending = true; rebuildViewMenu()
        session.command("view.grid", params: ["visible": viewPresentation?.grid.visible ?? gridVisible, "vibrant_axes": enabled]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.vibrantAxes = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.vibrantAxes")
            }
            self.rebuildViewMenu()
        }
    }

    private func togglePerspective() {
        guard !numericEditing, !modellingCommitting, pending.isEmpty, !viewControlPending, state?.sketch == nil else { return }
        let enabled = !(viewPresentation.map { $0.camera.fov > 0 } ?? perspective)
        viewControlPending = true; rebuildViewMenu()
        session.command("view.perspective", params: ["enabled": enabled]) { [weak self] _ in
            guard let self else { return }
            self.viewControlPending = false; self.rebuildViewMenu()
        }
    }

    private func visibilityMenu() -> UIMenu {
        let attributes: UIMenuElement.Attributes = referencesLocked ? .disabled : []
        var actions: [UIMenuElement] = [true, false].map { visible in
            UIAction(title: SketchText.text(visible ? "show_origin" : "hide_origin"), attributes: attributes) { [weak self] _ in
                self?.setOriginVisibility(visible: visible)
            }
        }
        actions.append(UIAction(title: SketchText.text("automatic_origin"), attributes: attributes,
                                state: originVisibility.isEmpty ? .on : .off) { [weak self] _ in self?.setOriginVisibility(visible: nil) })
        func reference(_ item: String) -> UIAction {
            UIAction(title: item == "O" ? SketchText.text("origin_point") : item, attributes: attributes,
                     state: originVisible(item) ? .on : .off) { [weak self] _ in
                guard let self else { return }; self.setOriginVisibility(item: item, visible: !self.originVisible(item))
            }
        }
        func references(_ group: String, items: [String]) -> UIAction {
            let allVisible = items.allSatisfy(originVisible)
            let state: UIMenuElement.State = allVisible ? .on : (items.contains(where: originVisible) ? .mixed : .off)
            return UIAction(title: WorkspaceStyle.text("all_" + group), attributes: attributes, state: state) { [weak self] _ in
                guard let self else { return }
                self.setOriginVisibility(group: group, visible: !items.allSatisfy(self.originVisible))
            }
        }
        let browser = UIAction(title: WorkspaceStyle.text("origin_in_model"), state: originInBrowser ? .on : .off) { [weak self] _ in
            self?.toggleOriginInModel()
        }
        return UIMenu(title: ViewText.text("individual_references"), children: [
            UIMenu(options: .displayInline, children: [reference("O")]),
            UIMenu(title: WorkspaceStyle.text("axes"), options: .displayInline,
                   children: [references("axes", items: Self.originAxes)] + Self.originAxes.map(reference)),
            UIMenu(title: WorkspaceStyle.text("planes"), options: .displayInline,
                   children: [references("planes", items: Self.originPlanes)] + Self.originPlanes.map(reference)),
            UIMenu(options: .displayInline, children: actions),
            UIMenu(options: .displayInline, children: [browser])
        ])
    }

    private func showSettings(animated: Bool = true) {
        guard settingsButton.isEnabled, presentedViewController == nil else { return }
        canvas.cancelInput()
        view.endEditing(true)
        rebuildMenus()
        let panel = WorkspaceSettingsController()
        panel.overrideUserInterfaceStyle = workspaceInterfaceStyle
        panel.render(settingsSections)
        let navigation = UINavigationController(rootViewController: panel)
        navigation.modalPresentationStyle = .popover
        navigation.overrideUserInterfaceStyle = workspaceInterfaceStyle
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = WorkspaceStyle.background
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        let safe = view.safeAreaLayoutGuide.layoutFrame
        navigation.preferredContentSize = CGSize(width: min(540, max(0, safe.width - 24)), height: min(640, max(0, safe.height - 32)))
        if let popover = navigation.popoverPresentationController {
            popover.sourceView = settingsButton; popover.sourceRect = settingsButton.popoverAnchorRect
            popover.backgroundColor = WorkspaceStyle.background
            popover.permittedArrowDirections = [.down, .right]; popover.delegate = self
        }
        settingsPopover = panel
        present(navigation, animated: animated)
    }

    private func showViewControls(animated: Bool = true) {
        guard viewButton.isEnabled, presentedViewController == nil else { return }
        view.endEditing(true)
        let panel = WorkspaceViewPopover()
        panel.overrideUserInterfaceStyle = workspaceInterfaceStyle
        panel.onCommand = { [weak self] command in self?.runViewCommand(command) }
        panel.onPerspective = { [weak self] in self?.togglePerspective() }
        panel.onTwoFingerRotation = { [weak self] in self?.toggleTwoFingerRotation() }
        panel.onGrid = { [weak self] in self?.toggleGrid() }
        panel.onVerticalGrid = { [weak self] in self?.toggleVerticalGrid() }
        panel.onIntegratedAxes = { [weak self] in self?.toggleIntegratedGridAxes() }
        panel.onOrigin = { [weak self] in self?.toggleOriginReferences() }
        panel.onReference = { [weak self] item, group, visible in self?.setOriginVisibility(item: item, group: group, visible: visible) }
        panel.onLegacyPlanes = { [weak self] in self?.toggleLegacyOriginPlanes() }
        panel.onVibrantAxes = { [weak self] in self?.toggleVibrantAxes() }
        panel.onAxisLabels = { [weak self] in
            guard let self else { return }
            self.axisLabelsVisible.toggle()
            NativeEnvironment.current.preferences?.set(self.axisLabelsVisible, forKey: "SolidCraft.workspace.axisLabels")
            self.showReferenceLabels(self.latestReferenceLabels)
            self.rebuildViewMenu()
        }
        panel.onOriginInModel = { [weak self] in self?.toggleOriginInModel() }
        if let popover = panel.popoverPresentationController {
            popover.sourceView = viewButton; popover.sourceRect = viewButton.popoverAnchorRect
            popover.permittedArrowDirections = .up; popover.delegate = self
        }
        viewControlsPopover = panel
        rebuildViewMenu()
        present(panel, animated: animated)
    }

    private func toggleLegacyOriginPlanes() {
        guard !referencesLocked else { return }
        let enabled = !legacyOriginPlanes
        viewControlPending = true; rebuildViewMenu()
        session.command("view.origin_style", params: ["legacy": enabled]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.legacyOriginPlanes = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.legacyOriginPlanes")
            }
            self.rebuildViewMenu()
        }
    }

    private func toggleOriginInModel() {
        originInBrowser.toggle()
        NativeEnvironment.current.preferences?.set(originInBrowser, forKey: "SolidCraft.workspace.originInBrowser")
        updateRows(); rebuildMenus()
    }

    private var viewCameraLocked: Bool {
        numericEditing || modellingCommitting || !pending.isEmpty || viewControlPending
    }

    private func runViewCommand(_ command: String) {
        guard !viewCameraLocked else { return }
        viewControlPending = true; rebuildViewMenu()
        session.command(command) { [weak self] _ in
            guard let self else { return }
            self.viewControlPending = false; self.rebuildViewMenu()
        }
    }

    private func toggleTwoFingerRotation() {
        guard !viewCameraLocked else { return }
        let enabled = !twoFingerTwist
        canvas.cancelInput()
        viewControlPending = true; rebuildViewMenu()
        session.command("view.touch_twist", params: ["enabled": enabled]) { [weak self] result in
            guard let self else { return }
            self.viewControlPending = false
            if case .success = result {
                self.twoFingerTwist = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.twoFingerTwist")
            }
            self.rebuildMenus()
        }
    }

    private func rebuildViewMenu() {
        // Only View uses this panel. The native tool/browser menus are untouched.
        viewButton.menu = nil; viewButton.showsMenuAsPrimaryAction = false
        homeButton.availability(enabled: !viewCameraLocked && (!homeToolbar || (state?.sketch == nil && viewPresentation?.planar != true)))
        updateAdditionalQuickTools()
        rebuildNavigationMore()
        navigationMoreButton.availability(enabled: !numericEditing && !modellingCommitting && pending.isEmpty)
        viewControlsPopover?.render(viewPresentation, cameraEnabled: !viewCameraLocked,
            referencesEnabled: !referencesLocked, inSketch: state?.sketch != nil,
            automatic: originVisibility.isEmpty, originInModel: originInBrowser, legacyPlanes: legacyOriginPlanes,
            axisLabels: axisLabelsVisible, vibrantAxes: vibrantAxes, twoFingerRotation: twoFingerTwist,
            quickCommands: Set(additionalNavigationTools.keys.filter { navigationQuickAccess?.contains($0) == true })
                .union(!homeToolbar && navigationQuickAccess?.contains("navigation.home") == true ? ["view.fit"] : []),
            quickPerspective: navigationQuickAccess?.contains("navigation.projection") == true)
    }

    private func originCell(_ cell: UITableViewCell, row: Int) -> UITableViewCell {
        let item = Self.originItems.indices.contains(row - 1) ? Self.originItems[row - 1] : nil
        let visible = item.map(originVisible) ?? Self.originItems.contains(where: originVisible)
        var content = cell.defaultContentConfiguration()
        content.text = item.map { $0 == "O" ? SketchText.text("origin_point") : $0 } ?? SketchText.text("origin_references")
        content.textProperties.font = .preferredFont(forTextStyle: item == nil ? .headline : .body)
        content.textProperties.numberOfLines = 1
        content.secondaryTextProperties.color = WorkspaceStyle.secondary
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: item == nil ? 16 : 40, bottom: 10, trailing: 8)
        content.image = WorkspaceIcon.image(item == nil ? "origin" : (item == "O" ? "point" : (item?.count == 2 ? "plane" : "axis")), traits: traitCollection, size: 24)
        content.secondaryText = nil
        cell.contentConfiguration = content
        var background = UIBackgroundConfiguration.listPlainCell()
        background.backgroundColor = .clear
        cell.backgroundConfiguration = background
        let label = item == nil ? SketchText.text("origin_references") : SketchText.text(visible ? "hide_reference" : "show_reference")
        let eye = WorkspaceButton(label) { [weak self] in
            guard let self, let item else { return }; self.setOriginVisibility(item: item, visible: !self.originVisible(item))
        }
        eye.artwork("eye", compact: true); eye.active(visible)
        eye.availability(enabled: !numericEditing && !modellingEditing && !planeConfirming && pending.isEmpty)
        eye.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        eye.accessibilityIdentifier = "origin-visibility-" + (item ?? "all")
        eye.accessibilityLabel = label + (item.map { ": " + ($0 == "O" ? SketchText.text("origin_point") : $0) } ?? "")
        let visibilityReadout = SketchText.text(visible ? "reference_visible" : "reference_hidden")
        eye.accessibilityValue = visibilityReadout
        if item == nil { eye.menu = visibilityMenu(); eye.showsMenuAsPrimaryAction = true }
        cell.accessoryType = .none
        let controls = UIStackView(arrangedSubviews: [eye])
        eye.widthAnchor.constraint(equalToConstant: BrowserRowColumns.touch).isActive = true
        if item == nil {
            let expand = WorkspaceButton(WorkspaceStyle.text(originExpanded ? "close_group" : "open_group")) { [weak self] in
                guard let self, !self.browserSearching else { return }; self.originExpanded.toggle(); self.updateRows()
            }
            expand.artwork(originExpanded || browserSearching ? "chevron" : "chevron_right", compact: true)
            expand.availability(enabled: !browserSearching)
            expand.widthAnchor.constraint(equalToConstant: BrowserRowColumns.touch).isActive = true
            controls.addArrangedSubview(expand)
        } else { controls.addArrangedSubview(browserEmptyControl()) }
        controls.frame = CGRect(x: 0, y: 0, width: BrowserRowColumns.width, height: BrowserRowColumns.touch)
        cell.accessoryView = controls
        cell.accessibilityLabel = content.text; cell.accessibilityValue = visibilityReadout
        cell.accessibilityHint = item == nil ? WorkspaceStyle.text(originExpanded ? "close_group" : "open_group") : nil
        cell.accessibilityTraits = .button; cell.selectionStyle = .none
        cell.accessibilityIdentifier = "workspace-origin-" + (item ?? "group")
        return cell
    }

    private func rebuildInspector() {
        guard !numericEditing, !modellingEditing else { return }
        inspectorPanel.setTitle(WorkspaceStyle.text("inspector")); inspectorPanel.setFooter(nil)
        properties.arrangedSubviews.forEach { properties.removeArrangedSubview($0); $0.removeFromSuperview() }
        guard let state else {
            let loading = WorkspaceMessage(); loading.show(WorkspaceStyle.text("loading"), busy: true); properties.addArrangedSubview(loading); return
        }
        if edgeSelectorContext != nil { rebuildEdgeSelector(state); return }
        if let projection = sketchInput?.projection { rebuildProjectionInspector(projection); return }
        if !lastOperationFeedback.isEmpty {
            let message = WorkspaceMessage(); message.show(lastOperationFeedback.map(ModellingText.label).joined(separator: "\n")); properties.addArrangedSubview(message)
        }
        if let assembly = state.assembly,
           !compactChrome || diagnostics || !assembly.active_path.isEmpty ||
            state.selection.contains(where: { $0.type == "occurrence" }) ||
            selectedAssemblyRowID.flatMap({ rowByID[$0]?.assembly }) != nil {
            addAssemblyContext(assembly)
        }
        if let draft = planeDraft {
            properties.addArrangedSubview(WorkspacePropertyRow(label: SketchText.text("plane"), value: draft.label))
            let hint = WorkspaceStyle.label(.body, secondary: true); hint.text = SketchText.text("plane_preview"); properties.addArrangedSubview(hint)
            let confirm = WorkspaceButton(SketchText.text("confirm_plane"), prominent: true) { [weak self] in self?.confirmSketchPlane() }
            let cancel = WorkspaceButton(WorkspaceStyle.text("cancel")) { [weak self] in self?.cancelSketchPlane() }
            confirm.availability(enabled: !planeConfirming)
            cancel.availability(enabled: !planeConfirming)
            properties.addArrangedSubview(confirm)
            properties.addArrangedSubview(cancel)
            return
        }
        if planeChoosing {
            let hint = WorkspaceStyle.label(.body, secondary: true)
            hint.text = SketchText.text("tap_plane")
            properties.addArrangedSubview(hint)
            properties.addArrangedSubview(WorkspaceButton(WorkspaceStyle.text("cancel")) { [weak self] in self?.cancelSketchPlane() })
            return
        }
        let selection = state.selection
        if let sketch = state.sketch {
            rebuildSketchInspector(sketch, selection: selection)
            return
        }
        if let id = selectedAssemblyRowID, let row = state.rows.first(where: { $0.id == id }), let assembly = row.assembly {
            addAssemblyInspector(row, assembly: assembly)
            return
        }
        if selection.isEmpty {
            let hint = WorkspaceStyle.label(.body, secondary: true); hint.text = WorkspaceStyle.text("no_properties"); properties.addArrangedSubview(hint)
        } else {
            properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("selection"), value: selection.prefix(8).map(\.readout).joined(separator: "\n")))
            if selection.count > 1 { properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("selected_count"), value: String(selection.count))) }
        }
        if let radius = state.radius {
            properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("radius"), value: radius.expression + " · " + radius.units))
            let edit = WorkspaceButton(WorkspaceStyle.text("edit_radius"), prominent: true) { [weak self] in self?.beginNumeric() }
            edit.accessibilityIdentifier = "workspace-edit-radius"
            properties.addArrangedSubview(edit)
            let range = WorkspaceStyle.label(.footnote, secondary: true); range.text = WorkspaceStyle.text("numeric_range"); properties.addArrangedSubview(range)
        } else if !compactChrome || diagnostics, let reason = state.tools.first(where: { $0.id == "post_radius" })?.reason {
            let explanation = WorkspaceStyle.label(.footnote, secondary: true)
            explanation.text = NativeText.value(reason)
            properties.addArrangedSubview(explanation)
        }
        if let selected = selection.first(where: { $0.type == "feature" }),
           let row = state.rows.first(where: { $0.kind == "sketch" && $0.entity == selected }), let id = selected.id {
            properties.addArrangedSubview(WorkspaceButton(SketchText.text("reopen"), prominent: true) { [weak self] in self?.run("sketch.edit", params: ["sketch": id.value]) })
            properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("sketch"), value: row.label))
            properties.addArrangedSubview(WorkspaceButton(SketchText.text("delete_sketch")) { [weak self] in self?.confirmDeleteSketch(id: id.value) })
        }
        if let selected = selection.first(where: { $0.type == "feature" }),
           case .number(let id)? = selected.id,
           let feature = state.modelling?.timeline.first(where: { $0.id == id }) {
            addFeatureInspector(feature)
        }
        if let modelling = state.modelling, !modelling.parameters.isEmpty, !compactChrome || diagnostics || selection.isEmpty {
            let heading = WorkspaceStyle.label(.headline); heading.text = ModellingText.text("parameters"); properties.addArrangedSubview(heading)
            for parameter in modelling.parameters {
                let readout = [parameter.expression, parameter.value.map { String($0) + " " + parameter.unit }].compactMap { $0 }.joined(separator: " · ")
                properties.addArrangedSubview(WorkspacePropertyRow(label: parameter.name, value: readout))
                properties.addArrangedSubview(WorkspaceButton(ModellingText.text("edit_parameter") + ": " + parameter.name) { [weak self] in
                    self?.beginModelling(operation: "parameters.change", initialParams: ["name": .string(parameter.name), "expression": .string(parameter.expression)])
                })
            }
        }
        if state.modelling?.tools.contains(where: { $0.id == "parameters.add" }) == true, !compactChrome || diagnostics || selection.isEmpty {
            properties.addArrangedSubview(WorkspaceButton(ModellingText.text("add_parameter")) { [weak self] in self?.beginModelling(operation: "parameters.add") })
        }
        let guidance = WorkspaceStyle.label(.footnote, secondary: true)
        guidance.text = WorkspaceStyle.text(state.active_tool == "post_radius" ? "radius_hint" : "select_hint")
        properties.addArrangedSubview(guidance)
    }

    private func addFeatureInspector(_ feature: ModellingPresentation.Feature) {
        func action(_ label: String, command: String, prominent: Bool = false, perform: @escaping () -> Void) {
            let button = WorkspaceButton(label, prominent: prominent, action: perform)
            button.commandArtwork(command)
            properties.addArrangedSubview(button)
        }
        let heading = WorkspaceStyle.label(.headline); heading.text = feature.name; properties.addArrangedSubview(heading)
        properties.addArrangedSubview(WorkspacePropertyRow(label: ModellingText.text("feature_type"), value: ModellingText.label(feature.kind)))
        if let error = feature.error {
            let message = WorkspaceMessage(); message.show(error, error: true); properties.addArrangedSubview(message)
        }
        if let warning = feature.warning { let message = WorkspaceMessage(); message.show(warning, warning: true); properties.addArrangedSubview(message) }
        if feature.stale == true { let message = WorkspaceMessage(); message.show(ModellingText.text("stale_geometry"), error: true); properties.addArrangedSubview(message) }
        if feature.can_reattach == true {
            let repair = WorkspaceButton(NativeText.value("ui.ipados.attachment.repair")) { [weak self] in
                self?.beginModelling(operation: "sketch.redefine", feature: feature.id)
            }
            repair.accessibilityIdentifier = "workspace-repair-sketch-attachment"
            properties.addArrangedSubview(repair)
        }
        if state?.rows.first(where: { $0.id == "feature:" + String(feature.id) })?.kind != "sketch" {
            action(ModellingText.text("edit_feature"), command: "timeline.edit", prominent: true) { [weak self] in self?.beginModelling(feature: feature.id) }
        }
        action(ModellingText.text("rename"), command: "timeline.rename") { [weak self] in self?.renameFeature(feature) }
        action(ModellingText.text("dependencies"), command: "timeline.dependents") { [weak self] in self?.showFeatureDependencies(feature) }
        action(ModellingText.text(feature.suppressed ? "unsuppress" : "suppress"), command: "timeline.suppress") { [weak self] in
            self?.run("timeline.suppress", params: ["feature": feature.id, "suppressed": !feature.suppressed])
        }
        action(ModellingText.text("delete_feature"), command: "timeline.delete") { [weak self] in self?.deleteFeature(feature) }
    }

    private func assemblyReadout(_ assembly: AssemblyRowPresentation) -> [String] {
        var values: [String] = []
        if let type = assembly.joint_type { values.append(ModellingText.label(type)) }
        if let suppressed = assembly.suppressed { values.append(AssemblyText.text(suppressed ? "suppressed" : "enabled")) }
        if assembly.active == true { values.append(AssemblyText.text("active")) }
        if let grounded = assembly.grounded { values.append(AssemblyText.text(grounded ? "grounded" : "free")) }
        if assembly.visible == false { values.append(AssemblyText.text("hidden")) }
        if assembly.pending == true { values.append(AssemblyText.text("pending")) }
        if let diagnostic = assembly.diagnostic { values.append(ModellingText.label(diagnostic)) }
        return values
    }

    private func addAssemblyContext(_ assembly: AssemblyPresentation) {
        let name = assembly.active_name + (assembly.active_path.isEmpty ? "" : " · " + assembly.active_path.map(String.init).joined(separator: " / "))
        properties.addArrangedSubview(WorkspacePropertyRow(label: AssemblyText.text("authoring_context"), value: name))
        for diagnostic in assembly.diagnostics {
            let message = WorkspaceMessage(); message.show(ModellingText.label(diagnostic)); properties.addArrangedSubview(message)
        }
        addAssemblyActions(assembly.actions)
    }

    private func updateSubtitle() {
        defer {
            if let issue = session.currentDriveSyncIssue {
                subtitle.text = [subtitle.text, ProjectText.text("drive_paused")].compactMap { $0 }.joined(separator: " · ")
                subtitle.accessibilityHint = issue
            } else {
                subtitle.accessibilityHint = nil
            }
            subtitle.accessibilityLabel = subtitle.text
        }
        if compactChrome {
            subtitle.text = state?.sketch.map { SketchText.text("draw") + " · " + $0.name } ?? documentStatus
            return
        }
        if let assembly = state?.assembly {
            let path = assembly.active_path.isEmpty ? "" : " · " + assembly.active_path.map(String.init).joined(separator: " / ")
            subtitle.text = AssemblyText.text("authoring_context") + ": " + assembly.active_name + path + " · " + documentStatus
        } else { subtitle.text = documentStatus }
    }

    private func addAssemblyInspector(_ row: WorkspaceRow, assembly: AssemblyRowPresentation) {
        let title = WorkspaceStyle.label(.headline); title.text = row.label; properties.addArrangedSubview(title)
        let readout = assemblyReadout(assembly)
        if !readout.isEmpty { properties.addArrangedSubview(WorkspacePropertyRow(label: AssemblyText.text("state"), value: readout.joined(separator: "\n"))) }
        if let path = assembly.path { properties.addArrangedSubview(WorkspacePropertyRow(label: AssemblyText.text("placement_path"), value: path.map(String.init).joined(separator: " / "))) }
        addAssemblyActions(assembly.actions)
    }

    private func addAssemblyActions(_ actions: [AssemblyActionPresentation]) {
        for action in actions {
            let button = WorkspaceButton(ModellingText.label(action.label)) { [weak self] in self?.performAssemblyAction(action) }
            if let command = action.command ?? action.operation { button.commandArtwork(command) }
            button.availability(enabled: action.command != nil || action.operation != nil)
            properties.addArrangedSubview(button)
        }
    }

    private func performAssemblyAction(_ action: AssemblyActionPresentation) {
        guard !numericEditing, !modellingEditing, let context = state else { return }
        let perform = { [weak self] in
            guard let self, self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else { return }
            if let operation = action.operation { self.beginModelling(operation: operation, initialParams: action.params) }
            else if let command = action.command { self.run(command, params: action.params.mapValues(\.value)) }
        }
        if let confirmation = action.confirm {
            canvas.cancelInput()
            let alert = UIAlertController(title: ModellingText.label(action.label), message: ModellingText.label(confirmation), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: ModellingText.label(action.label), style: .default) { _ in perform() })
            present(alert, animated: true)
        } else { perform() }
    }

    private func renameFeature(_ feature: ModellingPresentation.Feature) {
        guard let context = state, !numericEditing, !modellingEditing else { return }
        let alert = UIAlertController(title: ModellingText.text("rename"), message: feature.name, preferredStyle: .alert)
        alert.addTextField { field in field.text = feature.name; field.autocorrectionType = .no; field.accessibilityLabel = ModellingText.text("name") }
        alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: WorkspaceStyle.text("apply"), style: .default) { [weak self, weak alert] _ in
            guard let self, self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision,
                  let name = alert?.textFields?.first?.text else { return }
            self.run("timeline.rename", params: ["feature": feature.id, "name": name])
        })
        canvas.cancelInput(); present(alert, animated: true)
    }

    private func showFeatureDependencies(_ feature: ModellingPresentation.Feature) {
        guard let context = state, !numericEditing, !modellingEditing else { return }
        session.sketchDependents(feature.id) { [weak self] result in
            guard let self, !self.numericEditing, !self.modellingEditing, self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else { return }
            switch result {
            case .failure(let error): self.showFailure(error)
            case .success(let dependencies):
                var parts: [String] = []
                if !dependencies.deleted_with_it.isEmpty { parts.append(ModellingText.text("deleted_dependents") + "\n" + dependencies.deleted_with_it.joined(separator: "\n")) }
                if !dependencies.would_fail.isEmpty { parts.append(ModellingText.text("failing_dependents") + "\n" + dependencies.would_fail.joined(separator: "\n")) }
                let alert = UIAlertController(title: feature.name + " · " + ModellingText.text("dependencies"), message: parts.isEmpty ? ModellingText.text("no_dependencies") : parts.joined(separator: "\n\n"), preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: WorkspaceStyle.text("done"), style: .default))
                self.canvas.cancelInput(); self.present(alert, animated: true)
            }
        }
    }

    private func deleteFeature(_ feature: ModellingPresentation.Feature) {
        guard let context = state, !numericEditing, !modellingEditing else { return }
        session.sketchDependents(feature.id) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showFailure(error)
            case .success(let dependencies):
                guard self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else {
                    self.showFailure(BridgeError(code: "stale_edit", message: WorkspaceStyle.text("invalidated"))); return
                }
                var message = ModellingText.text("delete_warning")
                if !dependencies.deleted_with_it.isEmpty { message += "\n\n" + ModellingText.text("deleted_dependents") + "\n" + dependencies.deleted_with_it.joined(separator: "\n") }
                if !dependencies.would_fail.isEmpty { message += "\n\n" + ModellingText.text("failing_dependents") + "\n" + dependencies.would_fail.joined(separator: "\n") }
                let alert = UIAlertController(title: ModellingText.text("delete_feature") + ": " + feature.name, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
                let confirm = { [weak self] in
                    guard let self, self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else { return }
                    self.run("timeline.delete", params: ["feature": feature.id])
                }
#if DEBUG
                self.historyDeleteConfirmation = confirm
#endif
                alert.addAction(UIAlertAction(title: ModellingText.text("delete_feature"), style: .destructive) { _ in confirm() })
                self.canvas.cancelInput(); self.present(alert, animated: true)
            }
        }
    }

    private func beginModelling(operation: String? = nil, feature: UInt64? = nil, initialParams: [String: PresentationJSON]? = nil,
                                fromSelection: AutomaticModellingSource? = nil, bodyMoveRequest: BodyMoveRequest? = nil) {
        guard !numericEditing, !modellingEditing, let context = state else { return }
        historyActivation = nil
        let automaticFace = fromSelection == .extrude && context.selection.count == 1 && context.selection.first?.type == "face"
        if bodyMoveRequest == nil && !automaticFace { canvas.cancelInput() }
        modellingGeneration &+= 1; lastOperationFeedback = []
        let expected = modellingGeneration
        edgeSelectorContext = nil
        modellingSelectionSource = fromSelection
        modellingStarting = true; modellingContext = (context.document_id, context.geometry_revision)
        updateAvailability()
        let params = ModellingFormPresentation.initialParameters(operation: operation, feature: feature,
            automatic: fromSelection != nil, legacyDepth: automaticExtrudeDepth, supplied: initialParams)
        let contextualExtrude = operation == "solid.extrude" && feature == nil &&
            (fromSelection == .extrude || context.selection.contains { extrudeSelectionSource($0) != nil }) &&
            tuckExtrudeOptions && directHandles && compactChrome && compactInspector && compactToolControls
        draftAppliesOnTapAway = applySolidOnTapAway && feature == nil && operation?.hasPrefix("solid.") == true
        session.requestModelling(action: "begin", operation: operation, feature: feature, rollback: rollbackFeatureEditing,
                                 applyOnTapAway: draftAppliesOnTapAway, automaticFaceExtrude: automaticFace, params: params, bodyMoveRequest: bodyMoveRequest) { [weak self] result in
            guard let self, self.modellingGeneration == expected else { return }
            self.modellingStarting = false
            switch result {
            case .failure(let error):
                self.clearModelling()
                if !(bodyMoveRequest != nil || automaticFace) || error.code != "stale_edit" { self.showFailure(error) }
            case .success(let model):
                guard let token = model.token else {
                    self.clearModelling(); self.showFailure(BridgeError(code: "stale_edit", message: WorkspaceStyle.text("invalidated"))); return
                }
                self.modellingToken = token
                self.modellingFeature = model.feature; self.table.reloadData()
                let form = ModellingInspector(state: model, compact: self.compactInspector, minimal: self.compactToolControls,
                                              tuckExtrudeOptions: contextualExtrude)
                self.modellingInspector = form
                self.automaticFaceParameters = automaticFace ? form.params : nil
                form.onPreferredSizeChange = { [weak self] in self?.view.setNeedsLayout() }
                self.inspectorPanel.setTitle(form.compact ? form.title : WorkspaceStyle.text("inspector"))
                if let bar = form.extrusionBar, let resultButton = form.resultButton {
                    self.extrusionRailScroll.addSubview(bar)
                    bar.translatesAutoresizingMaskIntoConstraints = false
                    let scroll = self.extrusionRailScroll
                    NSLayoutConstraint.activate([
                        bar.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                        bar.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                        bar.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                        bar.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                        bar.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
                    ])
                    resultButton.overrideUserInterfaceStyle = self.handleButtonStyle
                    resultButton.isHidden = true
                    self.workspace.insertSubview(resultButton, aboveSubview: self.modelValueButton)
                    form.onResultPicker = { [weak self] source in self?.showExtrudeResults(from: source) }
                    form.onExtrusionError = { [weak self] error in self?.showFailure(error) }
                }
                self.inspectorPanel.setFooter(form.compact && form.extrusionBar == nil ? form.footer : nil)
                self.inspectorScroll.setContentOffset(.zero, animated: false)
                self.properties.arrangedSubviews.forEach { self.properties.removeArrangedSubview($0); $0.removeFromSuperview() }
                self.properties.addArrangedSubview(form)
                form.onPreview = { [weak self] params in self?.evaluateModelling(params, submission: .preview) }
                form.onLivePreview = { [weak self] params in self?.evaluateModelling(params, submission: .preview, live: true) }
                form.onContextChange = { [weak self] params in self?.refreshModellingContext(params, submitAfter: .preview) }
                form.onInlineChoice = { [weak self] params in self?.refreshModellingContext(params, submitAfter: .preview) }
                form.onApply = { [weak self] params in
                    if self?.draftAppliesOnTapAway == true || operation == "solid.move" { self?.requestDraftApply() }
                    else { self?.evaluateModelling(params, submission: .commit) }
                }
                form.onCancel = { [weak self] in self?.cancelModelling() }
                form.onFocus = { [weak self] in self?.canvas.cancelInput(); self?.revealField(); self?.updateAvailability() }
                form.onEditValue = { [weak self] field, expression, source in
                    self?.presentModelValue(parameter: field.key, expression: expression, units: field.units ?? "",
                        name: ModellingText.label(field.label), source: source)
                }
                form.onChange = { [weak self, weak form] in
                    self?.failure = nil; self?.updateStatus(); self?.layoutModelValue()
                    self?.modellingAutomaticPreview.cancel()
                    self?.modellingPreviewQueue.discardPending()
                    if form?.minimal == true { self?.scheduleModellingPreview() }
                }
                form.onSelect = { [weak self, weak form] field in
                    guard let self, let form else { return }
                    if form.isAttachmentRepair {
                        self.selectAttachmentFace(token: token, form: form)
                        return
                    }
                    self.modellingAutomaticPreview.cancel()
                    form.beginContextRefresh()
                    self.session.requestModelling(action: "inspect", token: token, params: form.params) { [weak self, weak form] result in
                        guard let self, self.modellingToken == token else { return }
                        switch result {
                        case .failure(let error): form?.failed(error)
                        case .success(let model):
                            form?.contextRefreshed(model)
                            let selectionParams: [String: PresentationJSON] = field.map { ["field": .string($0)] } ?? [:]
                            // Explicit picking continues this draft after the adapter clears
                            // the original source selection. It is no longer an automatic popup.
                            let automatic = self.modellingSelectionSource
                            self.modellingSelectionSource = nil
                            if form?.hasBodyPicks == true { form?.beginContextRefresh() }
                            self.session.requestModelling(action: "selection", token: token, params: selectionParams) { [weak self, weak form] result in
                                guard let self, self.modellingToken == token else { return }
                                if case .failure(let error) = result {
                                    self.modellingSelectionSource = automatic
                                    if form?.hasBodyPicks == true { form?.failed(error) }
                                    self.showFailure(error); return
                                }
                                if case .success(let model) = result { form?.contextRefreshed(model) }
                                self.inspectorOpen = form?.extrusionBar == nil && (form?.minimal == true || form?.hasBodyPicks == true || form?.compact == true && (field == "edges" || field == "faces"))
                                self.browserOpen = false; self.relayoutPanels()
                            }
                        }
                    }
                }
                self.inspectorOpen = form.extrusionBar == nil; self.browserOpen = false; self.failure = nil
                self.relayoutPanels()
                if operation != "solid.move" && !ModellingFormPresentation.needsExtrusionDistance(form.params) { self.scheduleModellingPreview() }
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--auto-face-extrude-check"),
                   operation == "solid.extrude", feature == nil {
                    NSLog("Automatic face extrude check PASS: selected face opened the production Extrude form; source=%@", String(describing: model.params?["profile"]))
                    if fromSelection != nil && !self.automaticExtrudeDepth {
                        let waiting = model.params?["distance"] == .string("") && model.handle?.distance == 0 && model.valid != true
                        NSLog("Automatic extrusion user distance check %@: empty distance, source-surface handle, unvalidated draft", waiting ? "PASS" : "FAIL")
                    }
                }
#endif
            }
            self.updateAvailability(); self.updateStatus()
#if DEBUG
            let check = self.assemblyCheckBegan; self.assemblyCheckBegan = nil; check?(result)
#endif
        }
    }

    // Canvas taps are classified by Rust against the displayed scene. UIKit
    // handles taps on surrounding chrome and leaves the tool's controls interactive.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === documentHeaderHold {
            guard active, documentActionsButton.isEnabled, let target = touch.view else { return false }
            return target === top || target === titleLabel || target === subtitle ||
                target === documentActionsButton || target.isDescendant(of: documentActionsButton)
        }
        guard presentedViewController == nil, let target = touch.view else { return false }
        if compactToolControls, inspectorOpen, !numericEditing, !modellingEditing,
           !planeChoosing, planeDraft == nil, edgeSelectorContext == nil,
           sketchInput?.projection == nil, state?.active_tool == "select" {
            return ![inspectorPanel, inspectorButton].contains { target === $0 || target.isDescendant(of: $0) }
        }
        guard draftAppliesOnTapAway, modellingInspector != nil else { return false }
        let toolViews: [UIView?] = [canvas, extrusionRailScroll, modelValueButton, moveCopyButton, modellingInspector?.resultButton, inspectorPanel]
        return !toolViews.compactMap { $0 }.contains { target === $0 || target.isDescendant(of: $0) }
    }

    @objc private func applyDraftFromChrome() {
        if draftAppliesOnTapAway { requestDraftApply() }
        else { closePanels() }
    }

    private func requestDraftApply(_ submission: ModellingSubmission = .commit) {
        guard let form = modellingInspector, draftAppliesOnTapAway || form.operation == "solid.move", !modellingCommitting else { return }
        form.endEditing(true)
        pendingDraftApply = submission
        drainDraftApply()
    }

    private func drainDraftApply() {
        guard let submission = pendingDraftApply, let form = modellingInspector, !session.toolActivityInFlight,
              handleRead == nil, !modellingInspectPending, !modellingContextInspectInFlight, modellingPreviewQueue.active == nil,
              form.handleEntryEnabled else { return }
        pendingDraftApply = nil
        guard submission == .viewportTap || !ModellingFormPresentation.needsExtrusionDistance(form.params),
              !ModellingFormPresentation.needsCombineBodies(form.params) else {
            updateStatus()
            return
        }
        evaluateModelling(form.params, submission: submission)
    }

    private func scheduleModellingPreview() {
        guard modellingInspector?.automaticallyPreviews != false else { return }
        let expected = modellingGeneration
        modellingAutomaticPreview.schedule { [weak self] in
            guard let self, self.modellingGeneration == expected, let form = self.modellingInspector, form.automaticallyPreviews else { return }
            self.evaluateModelling(form.params, submission: .preview, live: true)
        }
    }

    private func evaluateModelling(_ params: [String: PresentationJSON], submission: ModellingSubmission, live: Bool = false) {
        let commit = submission != .preview
        modellingAutomaticPreview.cancel()
        guard let token = modellingToken, let form = modellingInspector, !modellingCommitting else { return }
        if !commit, form.isAttachmentRepair, params["plane"] == nil || params["plane"] == .null { return }
        if !commit && ModellingFormPresentation.needsExtrusionDistance(params) {
            // Keep a source-surface handle without evaluating an empty solid.
            // Inspection also clears any previous preview when depth is erased.
            refreshModellingContext(params)
            return
        }
        if modellingContextNeedsRefresh || modellingContextInspectInFlight {
            refreshModellingContext(params, submitAfter: submission)
            return
        }
        if commit {
            guard modellingPreviewQueue.active == nil else { return }
        } else if !modellingPreviewQueue.offer(params) {
            form.invalidatePreview()
            return
        }
        let expected = modellingGeneration
        let expectedForm = modellingFormVersion
        let valueEditor = modelValueEditor?.editor
        let valueRevision = valueEditor?.draft.revision
        valueEditor?.setBusy(true, committing: commit)
        modellingCommitting = commit
        form.setBusy(committing: commit, allowInput: live || valueEditor != nil); updateAvailability()
        session.requestModelling(action: submission.rawValue, token: token, params: params) { [weak self, weak form] result in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token else { return }
            self.modellingCommitting = false
            let queuedPreview = self.modellingPreviewQueue.complete()
            guard self.modellingFormVersion == expectedForm else {
                self.drainModellingSelection()
                return
            }
            switch result {
            case .failure(let error): form?.failed(error); self.failure = error.message
            case .success(let model):
                if commit { self.lastOperationFeedback = model.feedback ?? []; self.clearModelling(); self.rebuildInspector() }
                else {
                    form?.evaluated(model)
                    if let valueRevision, valueEditor === self.modelValueEditor?.editor {
                        valueEditor?.completePreview(revision: valueRevision,
                            valid: model.valid == true && model.params == form?.params && queuedPreview == nil)
                    }
                    self.updateModelValueChoices()
                }
                self.failure = nil
            }
            self.updateAvailability(); self.updateStatus()
            self.drainModellingSelection()
            if case .failure(let error) = result, let valueRevision, valueEditor === self.modelValueEditor?.editor {
                valueEditor?.completePreview(revision: valueRevision, error: error.message)
                self.updateModelValueChoices()
            }
            if let next = queuedPreview, !commit { self.evaluateModelling(next, submission: .preview, live: true) }
            self.drainDraftApply()
#if DEBUG
            let check = self.assemblyCheckEvaluated; self.assemblyCheckEvaluated = nil; check?(result, commit)
#endif
        }
    }

    /// The handle worker owns drag previews. Read the settled draft once on lift.
    /// A selection inspection can change inputs and start another evaluation.
    private func readHandleResult(_ token: UInt64, error: BridgeError?) {
        guard token == modellingToken, let form = modellingInspector, !modellingCommitting else { return }
        let read = UUID(), version = modellingFormVersion, params = form.params
        handleRead = read
        session.requestModelling(action: "state", token: token) { [weak self, weak form] result in
            guard let self, self.handleRead == read, token == self.modellingToken else { return }
            self.handleRead = nil
            defer { self.layoutModelValue(); self.drainDraftApply() }
            guard self.modellingFormVersion == version, let form, form.params == params else { return }
            switch result {
            case .success(let model):
                form.inspected(model)
                if let error, model.valid != true {
                    self.pendingDraftApply = nil
                    form.failed(error)
                    self.failure = error.message
                } else if model.valid == true {
                    self.failure = nil
                }
            case .failure(let failure): form.failed(failure)
            }
            self.updateStatus()
        }
    }

    private func inspectModelling() {
        if modellingInspector?.isAttachmentRepair == true || modellingInspector?.hasBodyPicks == true || modellingInspector?.isPickingMultipleInputs == true {
            modellingAutomaticPreview.cancel()
            modellingPreviewQueue.discardPending()
            modellingSelectionPending = true
            drainModellingSelection()
            return
        }
        guard let token = modellingToken, let form = modellingInspector, !modellingInspectPending, !modellingCommitting, modellingPreviewQueue.active == nil,
              !modellingContextInspectInFlight, !modellingContextNeedsRefresh else { return }
        modellingInspectPending = true; form.invalidatePreview()
        let expected = modellingGeneration
        let expectedForm = modellingFormVersion
        let expectedParams = form.params
        session.requestModelling(action: "inspect", token: token) { [weak self, weak form] result in
            guard let self, self.modellingGeneration == expected else { return }
            self.modellingInspectPending = false
            defer { self.drainDraftApply() }
            guard self.modellingFormVersion == expectedForm, form?.params == expectedParams else { return }
            switch result {
            case .success(let model): form?.inspected(model); self.scheduleModellingPreview()
            case .failure(let error): form?.failed(error)
            }
        }
    }

    private func selectAttachmentFace(token: UInt64, form: ModellingInspector) {
        guard modellingToken == token, !modellingCommitting else { return }
        canvas.cancelInput(); modellingAutomaticPreview.cancel(); modellingPreviewQueue.discardPending()
        modellingFormVersion &+= 1
        pendingModellingContext = nil; submitAfterModellingContext = nil; modellingContextNeedsRefresh = false
        modellingContextInspectInFlight = true
        form.beginContextRefresh()
        let expected = modellingGeneration
        session.requestModelling(action: "selection", token: token, params: ["field": .string("plane")]) { [weak self, weak form] result in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token else { return }
            self.modellingContextInspectInFlight = false
            switch result {
            case .success(let model):
                form?.contextRefreshed(model); self.failure = nil
                self.inspectorOpen = true; self.browserOpen = false; self.relayoutPanels()
            case .failure(let error): form?.failed(error); self.failure = error.message
            }
            self.drainModellingSelection(); self.updateAvailability(); self.updateStatus()
        }
    }

    /// A tap arriving during a preview/context refresh must be inspected after
    /// that work finishes. Coalesce to the viewport's latest real selection.
    private func drainModellingSelection() {
        guard modellingSelectionPending, let token = modellingToken, let form = modellingInspector,
              form.isAttachmentRepair || form.hasBodyPicks || form.isPickingMultipleInputs,
              !modellingInspectPending, !modellingCommitting, modellingPreviewQueue.active == nil,
              !modellingContextInspectInFlight, !modellingContextNeedsRefresh else { return }
        modellingSelectionPending = false; modellingInspectPending = true
        if form.hasBodyPicks || form.isPickingMultipleInputs { form.beginContextRefresh() } else { form.invalidatePreview() }
        let expected = modellingGeneration, expectedForm = modellingFormVersion
        session.requestModelling(action: "inspect", token: token) { [weak self, weak form] result in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token else { return }
            self.modellingInspectPending = false
            defer { self.drainDraftApply() }
            if self.modellingFormVersion == expectedForm {
                switch result {
                case .success(let model):
                    if form?.hasBodyPicks == true || form?.isPickingMultipleInputs == true { form?.contextRefreshed(model) } else { form?.inspected(model) }
                    if model.params?["plane"] != nil && model.params?["plane"] != .null {
                        self.inspectorOpen = true; self.browserOpen = false; self.relayoutPanels()
                    }
                    if !self.modellingSelectionPending { self.scheduleModellingPreview() }
                case .failure(let error):
                    if !self.modellingSelectionPending { form?.failed(error) }
                }
            }
            self.drainModellingSelection()
        }
    }

    private func refreshModellingContext(_ params: [String: PresentationJSON], submitAfter: ModellingSubmission? = nil) {
        modellingAutomaticPreview.cancel()
        guard modellingToken != nil, let form = modellingInspector, !modellingCommitting else { return }
        modellingFormVersion &+= 1
        modellingContextNeedsRefresh = true
        pendingModellingContext = params
        submitAfterModellingContext = submitAfter
        modellingPreviewQueue.discardPending()
        form.beginContextRefresh()
        modelValueEditor?.editor.setBusy(true)
        drainModellingContext()
    }

    private func drainModellingContext() {
        guard let token = modellingToken, let form = modellingInspector, let params = pendingModellingContext,
              !modellingContextInspectInFlight, !modellingCommitting else { return }
        pendingModellingContext = nil
        modellingContextInspectInFlight = true
        let expected = modellingGeneration
        let expectedForm = modellingFormVersion
        session.requestModelling(action: "inspect", token: token, params: params) { [weak self, weak form] result in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token else { return }
            self.modellingContextInspectInFlight = false
            if self.modellingFormVersion == expectedForm, form?.params == params {
                switch result {
                case .success(let model):
                    form?.contextRefreshed(model)
                    self.modellingContextNeedsRefresh = false
                    if let submission = self.submitAfterModellingContext, let current = form?.params {
                        self.submitAfterModellingContext = nil
                        self.evaluateModelling(current, submission: submission, live: submission == .preview)
                    } else {
                        self.modelValueEditor?.editor.setBusy(false)
                    }
                case .failure(let error):
                    form?.failed(error); self.submitAfterModellingContext = nil
                    self.modelValueEditor?.editor.setBusy(false)
                    self.modelValueEditor?.editor.message.show(error.message, error: true)
                }
            } else if self.pendingModellingContext == nil {
                // Text typed after the context request remains provisional. The
                // next Preview or Apply refreshes those complete current fields;
                // typing itself never sends a new engine request.
                form?.contextRefreshDiscarded(); self.submitAfterModellingContext = nil
                self.modelValueEditor?.editor.setBusy(false)
            }
            if self.pendingModellingContext != nil { self.drainModellingContext() }
            self.drainModellingSelection()
            self.drainDraftApply()
            self.updateAvailability()
        }
    }

    private func cancelModelling(alreadyDismissed: Bool = false) {
        guard !modellingCommitting || alreadyDismissed, modellingEditing else { return }
        let token = modellingToken
        clearModelling(); rebuildInspector(); updateAvailability(); updateStatus()
        session.requestModelling(action: "cancel", token: token) { [weak self] result in
            if case .failure(let error) = result, error.code != "stale_edit" { self?.showFailure(error) }
#if DEBUG
            guard let self else { return }
            let check = self.assemblyCheckCancelled; self.assemblyCheckCancelled = nil; check?(result)
#endif
        }
    }

    private func clearModelling() {
        if modellingInspector?.minimal == true { inspectorOpen = false; view.setNeedsLayout() }
        modellingAutomaticPreview.cancel()
        modellingSelectionSource = nil; automaticFaceParameters = nil
        draftAppliesOnTapAway = false; pendingDraftApply = nil
        modellingGeneration &+= 1
        if let editor = modelValueEditor { editor.dismiss(animated: false) { [weak self] in self?.updateAvailability() } }
        modelValueEditor = nil; modelValue = nil; modelValueButton.isHidden = true
        moveHandlePlacement = nil; moveHandleHeld = false; moveCopyButton.isHidden = true
        resultPicker?.dismiss(animated: false); resultPicker = nil
        modellingInspector?.resultButton?.removeFromSuperview()
        modellingInspector?.extrusionBar?.removeFromSuperview()
        extrusionRailScroll.isHidden = true; railScroll.isHidden = false
        modellingInspector?.endEditing(true); modellingInspector = nil
        inspectorPanel.setFooter(nil); inspectorPanel.setTitle(WorkspaceStyle.text("inspector"))
        previewStale = false
        modellingToken = nil; modellingFeature = nil; modellingContext = nil; modellingStarting = false
        handleRead = nil
        modellingCommitting = false; modellingInspectPending = false; modellingSelectionPending = false
        modellingPreviewQueue.clear()
        modellingFormVersion &+= 1; modellingContextInspectInFlight = false
        pendingModellingContext = nil; modellingContextNeedsRefresh = false; submitAfterModellingContext = nil
        table.reloadData()
    }

    private func layoutMoveCopy(_ move: MoveHandlePlacement?, form: ModellingInspector, bounds: CGRect, obstacles: [CGRect]) {
        guard let move, move.grips.contains(where: { bounds.intersects($0) }), case .bool(let copy) = form.params["copy"] else {
            moveCopyButton.isHidden = true; return
        }
        let fitting = moveCopyButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let size = CGSize(width: min(220, max(WorkspaceStyle.touch, fitting.width)), height: max(WorkspaceStyle.touch, fitting.height))
        let frame = move.copyFrame(size: size, bounds: bounds, obstacles: obstacles)
        if let frame {
            moveCopyButton.frame = frame
            if moveCopyButton.isSelected != copy { moveCopyButton.active(copy) }
            moveCopyButton.isEnabled = form.handleEntryEnabled && moveControlsReady
        }
        moveCopyButton.isHidden = frame == nil
    }

    private func layoutModelValue() {
        guard directHandles, active, let form = modellingInspector else {
            modelValueButton.isHidden = true; moveCopyButton.isHidden = true; modellingInspector?.resultButton?.isHidden = true
            return
        }
        let move = form.operation == "solid.move" ? moveHandlePlacement : nil
        var obstacles = [top, railScroll, extrusionRailScroll, navigationScroll, historyActions, featureHistory, browserButton, viewButton, settingsButton, status, browserPanel, inspectorPanel]
            .filter { !$0.isHidden }.map { $0.frame.insetBy(dx: -6, dy: -6) }
        let safe = workspace.convert(view.safeAreaLayoutGuide.layoutFrame, from: view)
        let bounds = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: canvas.frame, useBottomSafeArea: useBottomSafeArea)
            .intersection(canvas.frame).insetBy(dx: 8, dy: 8)
        defer { layoutMoveCopy(move, form: form, bounds: bounds, obstacles: obstacles) }
        guard let value = modelValue, value.token == modellingToken, value.position.count == 2,
              value.position.allSatisfy(\.isFinite), value.value.isFinite else {
            modelValueButton.isHidden = true; form.resultButton?.isHidden = true; return
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal; formatter.maximumFractionDigits = 4
        formatter.usesGroupingSeparator = false
        let text = (formatter.string(from: NSNumber(value: value.value)) ?? String(value.value)) + " " + value.units
        modelValueButton.updateTitle(text)
        var config = modelValueButton.configuration
        config?.titleLineBreakMode = .byTruncatingTail
        config?.baseForegroundColor = WorkspaceStyle.accent
        modelValueButton.configuration = config
        modelValueButton.accessibilityLabel = HandleText.text("edit_value")
        modelValueButton.accessibilityValue = value.expression
        modelValueButton.accessibilityHint = HandleText.text("entry_hint")
        let anchor = CGPoint(x: canvas.frame.minX + value.position[0], y: canvas.frame.minY + value.position[1])
        let fitting = modelValueButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let size = CGSize(width: min(220, max(80, fitting.width)), height: max(44, fitting.height))
        let frame: CGRect?
        if let move {
            frame = move.controlFrame(at: anchor, size: size, bounds: bounds, obstacles: obstacles)
        } else {
            frame = ModelValuePlacement.resolve(anchor: anchor, size: size, bounds: bounds, obstacles: obstacles)
        }
        if let frame {
            modelValueButton.frame = frame
            modelValueButton.isHidden = false
            modelValueButton.isEnabled = form.handleEntryEnabled && !form.hasLocalChanges && presentedViewController == nil && (move == nil || moveControlsReady)
            obstacles.append(frame.insetBy(dx: -4, dy: -4))
        } else { modelValueButton.isHidden = true }
        if let button = form.resultButton {
            let size = CGSize(width: WorkspaceStyle.touch, height: WorkspaceStyle.touch)
            let frame = bounds.contains(anchor) ? ModelValuePlacement.resolve(anchor: anchor, size: size, bounds: bounds,
                                                                               obstacles: obstacles, preferAbove: true) : nil
            if let frame { button.frame = frame }
            button.isHidden = frame == nil
        }
    }

    private func layoutEndpointActions() {
        guard active, state?.sketch != nil, state?.active_tool == "sketch.line",
              !numericEditing, !modellingEditing, !endpointActionInFlight, pending.isEmpty,
              !session.toolActivityInFlight, presentedViewController == nil,
              let position = sketchInput?.finish_chain_at, position.count == 2, position.allSatisfy(\.isFinite),
              canvas.isUserInteractionEnabled else { endpointActions.isHidden = true; return }
        let anchor = CGPoint(x: canvas.frame.minX + position[0], y: canvas.frame.minY + position[1])
        let safe = workspace.convert(view.safeAreaLayoutGuide.layoutFrame, from: view)
        let bounds = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: canvas.frame, useBottomSafeArea: useBottomSafeArea)
            .intersection(canvas.frame).insetBy(dx: 8, dy: 8)
        let obstacles = [top, railScroll, navigationScroll, historyActions, featureHistory, browserButton, viewButton,
                         settingsButton, status, browserPanel, inspectorPanel]
            .filter { !$0.isHidden }.map { $0.frame.insetBy(dx: -6, dy: -6) }
        guard bounds.contains(anchor), let frame = ModelValuePlacement.resolve(anchor: anchor,
            size: CGSize(width: 96, height: 44), bounds: bounds, obstacles: obstacles) else {
            endpointActions.isHidden = true; return
        }
        endpointActions.frame = frame
        endpointCancelButton.isEnabled = state?.can_undo == true
        endpointActions.isHidden = false
    }

    private func performEndpointAction(cancel: Bool) {
        layoutEndpointActions()
        guard !endpointActions.isHidden, !cancel || endpointCancelButton.isEnabled else { return }
        endpointActionInFlight = true; endpointActions.isHidden = true
        historyActivation = nil
        canvas.cancelInput(); failure = nil; lastOperationFeedback = []
        // Each line is already one engine history entry. Undo removes only the
        // newest segment; finishing a chain changes no committed geometry.
        session.command(cancel ? "edit.undo" : "tool.finish_chain") { [weak self] result in
            guard let self else { return }
            if case .failure = result { self.endpointActionInFlight = false; self.layoutEndpointActions() }
        }
    }

    private func showExtrudeResults(from source: UIView) {
        guard presentedViewController == nil, source.window != nil, let form = modellingInspector,
              form.handleEntryEnabled, let field = form.fields.first(where: { $0.key == "operation" }),
              field.options?.isEmpty == false else { return }
        view.endEditing(true)
        let picker = ExtrudeResultPicker(field: field, selected: form.params[field.key])
        picker.overrideUserInterfaceStyle = workspaceInterfaceStyle
        picker.loadViewIfNeeded()
        if let popover = picker.popoverPresentationController {
            popover.sourceView = source; popover.sourceRect = source.popoverAnchorRect
            let frame = source.convert(source.popoverAnchorRect, to: workspace)
            // UIKit may place an unrestricted menu directly on top of the grip.
            // Reserve room for its arrow and margins, then scroll shorter lists.
            let roomAbove = frame.minY - view.safeAreaLayoutGuide.layoutFrame.minY - 36
            if roomAbove >= picker.tableView.rowHeight {
                picker.preferredContentSize.height = min(picker.preferredContentSize.height, roomAbove)
                popover.permittedArrowDirections = .down
            } else {
                popover.permittedArrowDirections = [.left, .right]
            }
            popover.delegate = self
        }
        picker.onChoose = { [weak self, weak form, weak picker] value in
            picker?.dismiss(animated: true) {
                guard let self, let form, self.modellingInspector === form, form.handleEntryEnabled else { return }
                form.selectInlineChoice(field.key, value: value)
            }
        }
        resultPicker = picker
        present(picker, animated: true)
    }

    private func editModelValue() {
        guard let value = modelValue, value.token == modellingToken, let form = modellingInspector,
              form.handleEntryEnabled, !form.hasLocalChanges, presentedViewController == nil,
              form.operation != "solid.move" || moveControlsReady else { return }
        let name = form.fields.first(where: { $0.key == value.parameter }).map { ModellingText.label($0.label) } ?? HandleText.text("edit_value")
        presentModelValue(parameter: value.parameter, expression: value.expression, units: value.units, name: name, source: modelValueButton)
    }

    private func presentModelValue(parameter: String, expression: String, units: String, name: String, source: UIView) {
        guard let token = modellingToken, let form = modellingInspector, form.handleEntryEnabled,
              presentedViewController == nil else { return }
        canvas.cancelInput(); form.endEditing(true)
        modellingAutomaticPreview.cancel(); modellingPreviewQueue.discardPending()
        let controller = NumericValueEditorController(expression: expression, units: units, name: name,
            context: form.numericContext, parameter: parameter)
        controller.overrideUserInterfaceStyle = workspaceInterfaceStyle
        let expected = modellingGeneration
        controller.editor.onChange = { [weak self, weak controller, weak form] in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token,
                  let controller, let form else { return }
            form.editExpression(parameter, expression: controller.editor.field.text ?? "")
        }
        let submit: (String, Bool) -> Void = { [weak self, weak controller, weak form] expression, commit in
            guard let self, self.modellingGeneration == expected, self.modellingToken == token, let form else { return }
            form.editExpression(parameter, expression: expression)
            controller?.editor.setBusy(true, committing: commit)
            if commit && self.draftAppliesOnTapAway { self.requestDraftApply() }
            else { self.evaluateModelling(form.params, submission: commit ? .commit : .preview) }
        }
        controller.editor.onPreview = { submit($0, false) }
        controller.editor.onApply = { submit($0, true) }
        controller.editor.onCancel = { [weak self] in self?.cancelModelling() }
        if let popover = controller.popoverPresentationController {
            // The source field may be rebuilt as its form updates. Retain the
            // exact original on-screen anchor in the stable workspace instead.
            popover.sourceView = workspace; popover.sourceRect = source.convert(source.popoverAnchorRect, to: workspace)
            popover.permittedArrowDirections = [.up, .down, .left, .right]; popover.delegate = self
        }
        modelValueEditor = controller
        updateModelValueChoices()
        present(controller, animated: true) { [weak self] in
            self?.updateAvailability()
        }
    }

    private func updateModelValueChoices() {
        guard let controller = modelValueEditor, let form = modellingInspector else { return }
        let field = form.extrusionBar == nil ? form.fields.first { $0.kind == "inline_choice" } : nil
        let selected = field.flatMap { PresentationJSON.parameter($0.key, in: form.params) }
        controller.setInlineChoices(field, selected: selected, enabled: form.handleEntryEnabled) { [weak form, weak controller] value in
            guard let form, let controller, let field, form.handleEntryEnabled else { return }
            if let parameter = controller.parameter {
                form.editExpression(parameter, expression: controller.editor.field.text ?? "")
            }
            controller.editor.invalidatePreview()
            form.selectInlineChoice(field.key, value: value)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === viewControlsPopover {
            viewControlsPopover = nil
            return
        }
        if presentationController.presentedViewController === inlineNumericEditor {
            inlineNumericEditor = nil
            cancelNumeric()
            return
        }
        let finishedValueEntry = modelValueEditor != nil && presentationController.presentedViewController === modelValueEditor
        modelValueEditor = nil; updateAvailability(); layoutModelValue()
        if finishedValueEntry && draftAppliesOnTapAway { requestDraftApply() }
    }

    func popoverPresentationControllerDidDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) {
        presentationControllerDidDismiss(popoverPresentationController)
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        if presentationController.presentedViewController === modelValueEditor { return !modellingCommitting }
        return presentationController.presentedViewController !== inlineNumericEditor || editor?.busy != true
    }

    func popoverPresentationControllerShouldDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) -> Bool {
        presentationControllerShouldDismiss(popoverPresentationController)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        if controller.presentedViewController is NumericValueEditorController,
           traitCollection.horizontalSizeClass == .compact { return .pageSheet }
        return .none
    }

    private func localDocument(reopen: Bool) {
        guard !numericEditing, !modellingEditing else { return }
        if reopen { showProjects(); return }
        canvas.cancelInput()
        session.saveProject { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showProjectFailure(error)
            case .success: self.documentStatus = ProjectText.text("saved"); self.updateSubtitle()
            }
        }
    }

    private func projectMenuActions() -> [UIMenuElement] {
        let attributes: UIMenuElement.Attributes = numericEditing || modellingEditing || !pending.isEmpty || preparingExport || pendingExport != nil ? .disabled : []
        return [
            UIAction(title: ProjectText.text("title"), image: WorkspaceIcon.image("folder", traits: traitCollection), attributes: attributes) { [weak self] _ in self?.showProjects() },
            UIAction(title: ProjectText.text("save"), image: WorkspaceIcon.image("save", traits: traitCollection), attributes: attributes) { [weak self] _ in self?.localDocument(reopen: false) }
        ]
    }

    private func showStartupProjectsIfReady() {
        guard projectsStartupReady, !projectsStartupHandled, active, viewIfLoaded?.window != nil,
              presentedViewController == nil, pending.isEmpty else { return }
        projectsStartupHandled = true
        // Keep opt-in diagnostics on their disposable fixture and out of the library.
        guard NativeEnvironment.current.diagnosticDirectory == nil || ProcessInfo.processInfo.arguments.contains("--projects-check") || ProcessInfo.processInfo.arguments.contains("--project-drag-check"),
              ProjectLibrary.showsBrowserOnLaunch() else { return }
        if ProcessInfo.processInfo.arguments.contains("--projects-check"), session.currentProject == nil { return }
        showProjects()
    }

    @objc private func documentHeaderHeld(_ gesture: UILongPressGestureRecognizer) {
        guard active, gesture.state == .began else { return }
        exportProject(format: "step", share: true)
    }

    private func showProjects() {
        guard !numericEditing, !modellingEditing, presentedViewController == nil, pending.isEmpty,
              !preparingExport, pendingExport == nil else { return }
        view.endEditing(true)
        canvas.cancelInput(); session.command("tool.cancel")
        if planeChoosing || planeDraft != nil { cancelSketchPlane() }
        let browser = ProjectBrowserController()
        let navigation = UINavigationController(rootViewController: browser)
        navigation.overrideUserInterfaceStyle = workspaceInterfaceStyle
        navigation.modalPresentationStyle = .formSheet
        navigation.preferredContentSize = CGSize(width: 680, height: 720)
        projectsBrowser = browser
        browser.onClose = { [weak browser] in browser?.dismiss(animated: true) }
        browser.onDriveSync = { [weak self, weak browser] project, change in
            guard let self, let browser, !browser.driveActionPending else { return }
            browser.setDriveActionPending(true)
            self.session.changeDriveSync(change, for: project) { [weak browser] result in
                guard let browser else { return }
                browser.setDriveActionPending(false)
                if case .failure(let error) = result, browser.viewIfLoaded?.window != nil,
                   browser.presentedViewController == nil { browser.showError(error) }
            }
        }
        browser.onOpen = { [weak self, weak browser] project in
            guard let self, let browser else { return }; browser.setBusy(true)
            self.session.openProject(project) { [weak self, weak browser] result in
                self?.finishProjectChange(result, browser: browser, repairProject: project)
            }
        }
        browser.onCreate = { [weak self, weak browser] name, source in
            guard let self, let browser else { return }; browser.setBusy(true)
            self.session.createProject(name: name, copying: source, folder: browser.creationFolder) { [weak self, weak browser] result in self?.finishProjectChange(result, browser: browser) }
        }
        browser.onOrganise = { [weak self, weak browser] change in
            guard let self, let browser else { return }; browser.setBusy(true)
            self.session.organiseProjects(change) { [weak self, weak browser] result in
                guard let self, let browser else { return }
                switch result {
                case .failure(let error): browser.showError(error)
                case .success:
                    switch change {
                    case .folderIcon(_, let icon), .projectIcon(_, let icon): ProjectIconPreferences().recordUse(icon)
                    default: break
                    }
                    self.loadProjects(browser)
                }
            }
        }
        browser.onDelete = { [weak self, weak browser] project in
            guard let self, let browser else { return }; browser.setBusy(true)
            self.session.deleteProject(project) { [weak self, weak browser] result in
                guard let self, let browser else { return }
                switch result {
                case .failure(let error): browser.showError(error)
                case .success: self.loadProjects(browser)
                }
            }
        }
        browser.onRename = { [weak self, weak browser] project, name in
            guard let self, let browser else { return }; browser.setBusy(true)
            self.session.renameProject(project, to: name) { [weak self, weak browser] result in
                guard let self, let browser else { return }
                switch result {
                case .failure(let error): browser.showError(error)
                case .success: self.loadProjects(browser)
                }
            }
        }
        browser.onImport = { [weak self, weak browser] in
            browser?.dismiss(animated: true) { [weak self] in self?.chooseProjectImport() }
        }
        browser.onInsert = { [weak self, weak browser] project in
            browser?.dismiss(animated: true) { [weak self] in self?.performProjectImport(project.file, insert: true) }
        }
        browser.onExport = { [weak self, weak browser] format in
            browser?.dismiss(animated: true) { [weak self] in self?.exportProject(format: format) }
        }
        browser.onShare = { [weak self, weak browser] in
            browser?.dismiss(animated: true) { [weak self] in self?.exportProject(format: "step", share: true) }
        }
        if let contents = session.cachedProjectContents {
            browser.display(contents, current: session.currentProject?.id)
        } else { browser.setBusy(true) }
        present(navigation, animated: true) { [weak self, weak browser] in if let browser { self?.loadProjects(browser) } }
    }

    private func loadProjects(_ browser: ProjectBrowserController) {
        let cached = session.cachedProjectContents
        if let cached { browser.display(cached, current: session.currentProject?.id) }
        browser.setBusy(cached == nil)
        session.listProjectContents { [weak self, weak browser] result in
            guard let self, let browser else { return }; browser.setBusy(false)
            switch result {
            case .success(let projects):
                if projects != cached { browser.display(projects, current: self.session.currentProject?.id) }
            case .failure(let error): browser.showError(error)
            }
        }
    }

    private func finishProjectChange(_ result: Result<Void, BridgeError>, browser: ProjectBrowserController?, repairProject: ProjectRecord? = nil) {
        browser?.setBusy(false)
        switch result {
        case .failure(let error):
            if let browser {
                let repair: (() -> Void)? = error.code == "unresolved_reference" ? repairProject.map { project in
                    { [weak self, weak browser] in
                        guard let self, let browser else { return }
                        browser.setBusy(true)
                        self.session.openProjectForRepair(project) { [weak self, weak browser] result in
                            self?.finishProjectChange(result, browser: browser)
                        }
                    }
                } : nil
                browser.showError(error, openForRepair: repair)
            } else { showProjectFailure(error) }
        case .success:
            failure = nil; localSaveLabel = ProjectText.text("saved")
            browser?.dismiss(animated: true)
            session.command("view.fit")
        }
    }

    private func showProjectFailure(_ error: BridgeError) {
        showFailure(error)
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: ProjectText.text("error"), message: error.description, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: WorkspaceStyle.text("close"), style: .default))
        present(alert, animated: true)
    }

    private func chooseProjectImport() {
        guard !numericEditing, !modellingEditing, presentedViewController == nil, pending.isEmpty else { return }
        canvas.cancelInput(); session.command("tool.cancel")
        let alert = UIAlertController(title: ProjectText.text("import"), message: ProjectText.text("import_component_choice"), preferredStyle: .alert)
        for insert in [false, true] {
            alert.addAction(UIAlertAction(title: ProjectText.text(insert ? "insert" : "import_new"), style: .default) { [weak self] _ in self?.presentImportPicker(insert: insert) })
        }
        alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func presentImportPicker(insert: Bool) {
        importingIntoProject = insert
        let extensions = ProjectLibrary.importExtensions.sorted()
        let types = extensions.compactMap { UTType(filenameExtension: $0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.delegate = self; picker.allowsMultipleSelection = false; picker.shouldShowFileExtensions = true
        picker.isModalInPresentation = true
        present(picker, animated: true)
    }

    private func exportProject(format: String, share: Bool = false, browserPart: BrowserStepShare? = nil) {
        guard !numericEditing, !modellingEditing, presentedViewController == nil, pending.isEmpty,
              !preparingExport, pendingExport == nil else { return }
        canvas.cancelInput()
        preparingExport = true; updateAvailability()
        let expected = generation
        session.exportProject(format: format, browserPart: browserPart) { [weak self] result in
            guard let self, self.generation == expected, self.active else {
                if case .success(let file) = result { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                self?.preparingExport = false
                return
            }
            self.preparingExport = false; self.updateAvailability()
            switch result {
            case .failure(let error): self.showProjectFailure(error)
            case .success(let file):
                guard self.presentedViewController == nil else {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent()); return
                }
                self.pendingExport = file
                self.updateAvailability()
                if share { self.presentExportShare(file); return }
                let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
                picker.delegate = self; picker.shouldShowFileExtensions = true; picker.isModalInPresentation = true
                self.present(picker, animated: true)
            }
        }
    }

    private func presentExportShare(_ file: URL) {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        let expected = generation
        // The Projects sheet closes before sharing. Anchor to its workspace
        // launcher, with Tools as the compact-layout fallback.
        let source = documentActionsButton.isHidden ? toolsMoreButton : documentActionsButton
        controller.popoverPresentationController?.sourceView = source
        controller.popoverPresentationController?.sourceRect = source.popoverAnchorRect
        controller.completionWithItemsHandler = { [weak self] _, completed, _, error in
            DispatchQueue.main.async {
                // The receiving activity must finish before its file is removed.
                // Keep cleanup independent of the workspace controller lifetime.
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                guard let self, self.generation == expected, self.pendingExport == file else { return }
                self.pendingExport = nil; self.updateAvailability()
                if let error { self.showProjectFailure(BridgeError(code: "share", message: error.localizedDescription)) }
                else if completed { self.documentStatus = ProjectText.text("shared"); self.updateSubtitle() }
            }
        }
        present(controller, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if pendingExport != nil {
            clearPendingExport(); documentStatus = ProjectText.text("exported"); updateSubtitle(); return
        }
        guard let source = urls.first else { return }
        let insert = importingIntoProject
        controller.dismiss(animated: true) { [weak self] in self?.performProjectImport(source, insert: insert) }
    }

    private func performProjectImport(_ source: URL, insert: Bool) {
        session.importProject(from: source, insert: insert) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showProjectFailure(error)
            case .success(let warnings):
                self.failure = nil; self.session.command("view.fit")
                if !warnings.isEmpty {
                    let alert = UIAlertController(title: ProjectText.text("warnings"), message: warnings.joined(separator: "\n"), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: WorkspaceStyle.text("close"), style: .default))
                    self.present(alert, animated: true)
                }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { clearPendingExport() }

    private func clearPendingExport() {
        if let pendingExport { try? FileManager.default.removeItem(at: pendingExport.deletingLastPathComponent()) }
        pendingExport = nil
        updateAvailability()
    }

    private func chooseSketchPlane() {
        guard !numericEditing, !modellingEditing, state?.sketch == nil, planeDraft == nil, !planeConfirming, !planeChoosing else { return }
        if visualPlaneSelection {
            if let selected = state?.selection.first, selected.type == "plane", let name = selected.name {
                previewSketchPlane(name, label: name)
                return
            }
            planeChoosing = true
            canvas.cancelInput(); inspectorOpen = false; browserOpen = false
            session.command("view.choose_sketch_plane", params: ["reveal_hidden": revealSketchPlanes]) { [weak self] result in
                guard let self else { return }
                if case .failure = result { self.planeChoosing = false }
                self.rebuildInspector(); self.updateStatus(); self.updateAvailability()
            }
            rebuildInspector(); updateStatus(); relayoutPanels()
            return
        }
        let chooser = UIAlertController(title: SketchText.text("plane"), message: SketchText.text("choose_plane"), preferredStyle: .actionSheet)
        for name in ["XY", "XZ", "YZ"] + (state?.planes?.map(\.name) ?? []) {
            chooser.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in self?.previewSketchPlane(name, label: name) })
        }
        if let face = state?.selection.first(where: { $0.type == "face" }), let point = face.point, let body = face.body {
            var plane: [String: Any] = ["face": point, "body": body]
            if let index = face.index { plane["index"] = index }
            if let path = face.path { plane["path"] = path }
            chooser.addAction(UIAlertAction(title: SketchText.text("selected_face"), style: .default) { [weak self] _ in self?.previewSketchPlane(plane, label: SketchText.text("selected_face")) })
        }
        chooser.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
        let source = createSketchButton.window == nil ? toolsMoreButton : createSketchButton
        chooser.popoverPresentationController?.sourceView = source
        chooser.popoverPresentationController?.sourceRect = source.popoverAnchorRect
        present(chooser, animated: true)
    }

    private func previewSketchPlane(_ plane: Any, label: String) {
        canvas.cancelInput(); planeGeneration &+= 1
        let expected = planeGeneration
        planeDraft = (plane, label)
        session.previewSketchPlane(plane) { [weak self] result in
            guard let self, self.planeGeneration == expected, self.planeDraft != nil else { return }
            switch result {
            case .success:
                self.planeChoosing = false
                self.inspectorOpen = true; self.browserOpen = false
                self.rebuildInspector(); self.relayoutPanels()
            case .failure(let error):
                self.planeDraft = nil; self.showFailure(error); self.rebuildInspector()
            }
        }
    }

    private func confirmSketchPlane() {
        guard let draft = planeDraft, !numericEditing, !planeConfirming else { return }
        planeConfirming = true
        rebuildInspector(); updateAvailability()
        let expected = planeGeneration
        session.command("sketch.create", params: ["plane": draft.value]) { [weak self] result in
            guard let self, self.planeGeneration == expected else { return }
            self.planeConfirming = false
            if case .success = result {
                self.planeDraft = nil; self.inspectorOpen = false; self.browserOpen = false
                self.rebuildInspector(); self.relayoutPanels()
            } else {
                self.rebuildInspector(); self.updateAvailability()
            }
        }
    }

    private func cancelSketchPlane() {
        guard !planeConfirming else { return }
        planeGeneration &+= 1; planeDraft = nil
        planeChoosing = false
        session.cancelSketchPlane()
        rebuildInspector(); updateStatus(); updateAvailability()
    }

    private func showReferenceLabels(_ labels: [ReferenceLabelPresentation]) {
        latestReferenceLabels = labels
        let labels = labels.filter { axisLabelsVisible || !Self.originAxes.contains($0.name) }
        let retained = Set(labels.map(\.name))
        for name in Array(referenceLabels.keys) where !retained.contains(name) {
            referenceLabels.removeValue(forKey: name)?.removeFromSuperview()
        }
        for label in labels {
            guard label.position.count == 2, label.position.allSatisfy(\.isFinite) else { continue }
            let button: WorkspaceButton
            if let existing = referenceLabels[label.name] { button = existing }
            else {
                button = WorkspaceButton(label.name == "O" ? SketchText.text("origin_point") : label.name, viewportPoint: label.name == "O") { [weak self] in
                    guard let self, !self.numericEditing, !self.modellingEditing, !self.planeConfirming else { return }
                    self.canvas.cancelInput()
                    self.session.selectEntity(label.entity.dictionary, additive: false)
                }
                button.accessibilityIdentifier = "origin-reference-" + label.name
                button.accessibilityLabel = label.name == "O" ? SketchText.text("origin_point") : label.name
                workspace.insertSubview(button, aboveSubview: canvas); referenceLabels[label.name] = button
            }
            button.active(label.selected)
            let centre = CGPoint(x: canvas.frame.minX + label.position[0], y: canvas.frame.minY + label.position[1])
            button.isHidden = numericEditing || modellingEditing || planeDraft != nil || !canvas.frame.insetBy(dx: 22, dy: 22).contains(centre)
            button.frame = CGRect(x: centre.x - 22, y: centre.y - 22, width: 44, height: 44)
        }
    }

    private func sketchSolverText(_ sketch: WorkspaceSketch) -> String {
        if let oversized = sketch.report?.oversized { return SketchText.text("solve_limit") + ": " + String(oversized) }
        if let folded = sketch.report?.folded, !folded.isEmpty { return SketchText.text("orientation_failure") + ": " + folded.joined(separator: ", ") }
        guard sketch.solved else {
            return SketchText.text(sketch.failing.isEmpty ? "solve_failed" : "conflict") + (sketch.failing.isEmpty ? "" : ": " + sketch.failing.joined(separator: ", "))
        }
        return sketch.fully_constrained ? SketchText.text("fully_constrained") : SketchText.text("under_constrained") + " · " + String(sketch.dof) + " " + SketchText.text("dof")
    }

    private func showSketchAnnotations(_ annotations: [SketchAnnotationPresentation]) {
        sketchAnnotations = Dictionary(annotations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = Set(annotations.map(\.id))
        for id in Array(annotationLabels.keys) where !retained.contains(id) { annotationLabels.removeValue(forKey: id)?.removeFromSuperview() }
        let formatter = NumberFormatter()
        formatter.locale = .current; formatter.numberStyle = .decimal
        formatter.usesSignificantDigits = true; formatter.maximumSignificantDigits = 9
        for annotation in annotations where annotation.points.count == 2 && annotation.points.allSatisfy(\.isFinite) && annotation.value.isFinite {
            let label = annotationLabels[annotation.id] ?? SketchDimensionControl()
            if annotationLabels[annotation.id] == nil {
                annotationLabels[annotation.id] = label
                let id = annotation.id
                label.onEdit = { [weak self] in self?.editSketchAnnotation(id) }
                canvas.addSubview(label)
            }
            let number = formatter.string(from: NSNumber(value: annotation.value)) ?? String(annotation.value)
            let text = (annotation.driven ? "(" + number + ")" : number) + " " + annotation.units
            label.update(text: text, selected: annotation.selected, driven: annotation.driven, helper: annotation.dimension_type != nil,
                         differentiate: distinguishDimensions, editable: annotationEditable(annotation))
            label.bounds.size = label.intrinsicContentSize
            label.center = CGPoint(x: annotation.points[0], y: annotation.points[1])
            label.accessibilityIdentifier = "sketch-dimension-" + annotation.id
        }
    }

    private func annotationEditable(_ annotation: SketchAnnotationPresentation) -> Bool {
        inlineDimensions && state?.sketch != nil && state?.active_tool == "select" &&
            !numericEditing && !modellingEditing && pending.isEmpty && presentedViewController == nil
    }

    private func editSketchAnnotation(_ id: String) {
        guard let annotation = sketchAnnotations[id], annotationEditable(annotation),
              let context = state, let source = annotationLabels[id] else { return }
        canvas.cancelInput()
        // Reserve the numeric lane while selection is delivered asynchronously.
        numericStarting = true; numericGeneration &+= 1
        let expected = numericGeneration
        updateAvailability()
        session.selectEntity(annotation.entity.dictionary, additive: false) { [weak self, weak source] result in
            guard let self, self.numericGeneration == expected else { return }
            self.numericStarting = false
            guard let source, self.state?.document_id == context.document_id,
                  self.state?.geometry_revision == context.geometry_revision else { self.updateAvailability(); return }
            switch result {
            case .failure(let error): self.showFailure(error); self.updateAvailability()
            case .success:
                if annotation.driven {
                    guard let dimension = self.state?.sketch?.constraints.first(where: { $0.id == id && $0.dimension && $0.driven }) else { return }
                    self.referenceDimensionID = id
                    self.numericContext = (context.document_id, context.geometry_revision)
                    self.installEditor(expression: source.accessibilityValue ?? String(annotation.value), units: annotation.units, source: source, dimension: dimension)
                } else { self.beginNumeric(dimension: annotation.dimension_type, source: source) }
            }
        }
    }

    private func showConstraintIndicators(_ indicators: [SketchConstraintIndicator]) {
        let retained = Set(indicators.map(\.id))
        for id in Array(constraintLabels.keys) where !retained.contains(id) { constraintLabels.removeValue(forKey: id)?.removeFromSuperview() }
        let symbols = ["horizontal": "H", "vertical": "V", "parallel": "∥", "perpendicular": "⊥", "equal": "=", "tangent": "T", "coincident": "•", "concentric": "◎", "fixed": "F", "midpoint": "M"]
        for indicator in indicators where indicator.points.count == 2 && indicator.points.allSatisfy(\.isFinite) {
            let label = constraintLabels[indicator.id] ?? WorkspaceStyle.label(.caption2)
            if constraintLabels[indicator.id] == nil { constraintLabels[indicator.id] = label; label.isUserInteractionEnabled = false; label.numberOfLines = 1; canvas.addSubview(label) }
            label.text = " " + (symbols[indicator.name.lowercased()] ?? String(indicator.name.prefix(2))) + " "
            label.accessibilityLabel = indicator.name
            label.backgroundColor = indicator.selected ? WorkspaceStyle.accent : WorkspaceStyle.surface.withAlphaComponent(0.92)
            label.textColor = indicator.selected ? WorkspaceStyle.selectedForeground : WorkspaceStyle.foreground
            label.sizeToFit(); label.center = CGPoint(x: indicator.points[0], y: indicator.points[1])
        }
        // Constraint badges can share the default dimension lane. Keep the
        // editable number legible above those smaller glyphs.
        annotationLabels.values.forEach { canvas.bringSubviewToFront($0) }
    }

    private func rebuildSketchInspector(_ sketch: WorkspaceSketch, selection: [WorkspaceEntity]) {
        properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("sketch"), value: sketch.name))
        properties.addArrangedSubview(WorkspacePropertyRow(label: SketchText.text("solver"), value: sketchSolverText(sketch)))
        properties.addArrangedSubview(WorkspacePropertyRow(label: SketchText.text("profiles"), value: String(sketch.profiles.count)))
        let selectedIDs = Set(selection.compactMap { $0.id?.readout })
        if !selection.isEmpty {
            properties.addArrangedSubview(WorkspacePropertyRow(label: WorkspaceStyle.text("selection"), value: selection.prefix(8).map(\.readout).joined(separator: "\n")))
        }
        if let dimension = sketch.constraints.first(where: { selectedIDs.contains($0.id) && $0.dimension }) {
            properties.addArrangedSubview(WorkspacePropertyRow(label: SketchText.text(dimension.driven ? "reference_dimension" : "driving_dimension"), value: dimension.expression ?? dimension.name))
            if !dimension.driven {
                let edit = WorkspaceButton(SketchText.text("edit_dimension"), prominent: true) { [weak self] in self?.beginNumeric() }
                edit.commandArtwork("sketch.dimension")
                edit.accessibilityIdentifier = "workspace-edit-dimension"
                properties.addArrangedSubview(edit)
            }
            if selection.count == 1 {
                let toggle = WorkspaceButton(SketchText.text(dimension.driven ? "make_driving" : "make_reference")) { [weak self] in
                    self?.run("sketch.toggle_driven", params: ["constraint": dimension.id, "driven": !dimension.driven])
                }
                toggle.commandArtwork("sketch.toggle_driven")
                toggle.accessibilityIdentifier = "workspace-toggle-reference-dimension"
                properties.addArrangedSubview(toggle)
            }
        } else if let dimensions = sketch.eligible_dimensions, !dimensions.isEmpty {
            let dimension = WorkspaceButton(SketchText.text("dimension"), prominent: true, action: {})
            dimension.commandArtwork("sketch.dimension")
            dimension.menu = UIMenu(children: dimensions.map { type in
                UIAction(title: SketchText.text(type)) { [weak self] _ in self?.beginNumeric(dimension: type) }
            })
            dimension.showsMenuAsPrimaryAction = true
            dimension.accessibilityIdentifier = "workspace-create-dimension"
            properties.addArrangedSubview(dimension)
            let entities = selection.filter { ["sketch_curve", "sketch_point"].contains($0.type) }.compactMap { $0.id?.readout }
            let reference = WorkspaceButton(SketchText.text("create_reference_dimension"), action: {})
            reference.commandArtwork("sketch.dimension")
            reference.menu = UIMenu(children: dimensions.map { type in
                UIAction(title: SketchText.text(type)) { [weak self] _ in
                    self?.createReferenceDimension(entities: entities, type: type)
                }
            })
            reference.showsMenuAsPrimaryAction = true
            reference.accessibilityIdentifier = "workspace-create-reference-dimension"
            properties.addArrangedSubview(reference)
            let place = WorkspaceButton(SketchText.text("place_dimension"), action: {})
            place.commandArtwork("sketch.dimension")
            place.menu = UIMenu(children: dimensions.map { type in
                UIAction(title: SketchText.text(type)) { [weak self] _ in
                    guard let self else { return }
                    self.run("tool.set", params: ["tool": "sketch.dimension", "dimension_type": type])
                    self.inspectorOpen = false; self.browserOpen = false; self.relayoutPanels()
                }
            })
            place.showsMenuAsPrimaryAction = true
            properties.addArrangedSubview(place)
        }
        for action in sketch.eligible_constraints ?? [] {
            let mode = action.params["mode"]?.value as? String
            let key = mode ?? String(action.command.split(separator: ".").last ?? "")
            let button = WorkspaceButton(SketchText.text(key)) { [weak self] in self?.run(action.command, params: action.dictionary) }
            button.commandArtwork(action.command)
            button.accessibilityIdentifier = "workspace-constraint-" + key
            properties.addArrangedSubview(button)
        }
        if let fillet = sketch.fillet {
            let button = WorkspaceButton(SketchText.text("fillet")) { [weak self] in
                guard let self else { return }
                if self.edgeToolsOnSelection && fillet.params["points"] != nil { self.beginModelling(operation: "sketch.fillet") }
                else { self.beginTransform(entities: [], rotate: false, copy: false, fillet: fillet) }
            }
            button.commandArtwork("sketch.fillet")
            button.accessibilityIdentifier = "workspace-sketch-fillet"
            properties.addArrangedSubview(button)
        }
        if !selection.isEmpty {
            properties.addArrangedSubview(WorkspaceButton(SketchText.text("delete_selected")) { [weak self] in
                self?.run("sketch.delete", params: ["entities": selection.compactMap { entity -> String? in
                    guard ["sketch_curve", "sketch_point", "sketch_constraint"].contains(entity.type) else { return nil }
                    return entity.id?.readout
                }])
            })
            let curves = selection.filter { $0.type == "sketch_curve" }.compactMap { $0.id?.readout }
            if !curves.isEmpty {
                properties.addArrangedSubview(WorkspaceButton(SketchText.text("construction")) { [weak self] in self?.run("sketch.construction", params: ["curves": curves]) })
                let offset = WorkspaceButton(SketchText.text("offset")) { [weak self] in self?.beginTransform(entities: curves, rotate: false, copy: false, offset: true) }
                offset.commandArtwork("sketch.offset")
                offset.accessibilityIdentifier = "workspace-sketch-offset"
                properties.addArrangedSubview(offset)
                let linked = curves.filter { id in sketch.curves.contains { $0.id == id && $0.link != nil } }
                if !linked.isEmpty {
                    let button = WorkspaceButton(ProjectionText.text("break_link")) { [weak self] in
                        self?.run("sketch.break_link", params: ["entities": linked])
                    }
                    button.accessibilityIdentifier = "workspace-break-selected-links"
                    properties.addArrangedSubview(button)
                }
            }
            let entities = selection.filter { ["sketch_curve", "sketch_point"].contains($0.type) }.compactMap { $0.id?.readout }
            if !entities.isEmpty {
                let transform = WorkspaceButton(SketchText.text("transform"), action: {})
                transform.menu = UIMenu(children: [(false, false, "translate"), (false, true, "copy"), (true, false, "rotate"), (true, true, "rotate_copy")].map { rotate, copy, label in
                    UIAction(title: SketchText.text(label)) { [weak self] _ in self?.beginTransform(entities: entities, rotate: rotate, copy: copy) }
                })
                transform.showsMenuAsPrimaryAction = true; properties.addArrangedSubview(transform)
                let axes = sketch.curves.filter { $0.type == "line" && !entities.contains($0.id) }
                if !axes.isEmpty {
                    let mirror = WorkspaceButton(SketchText.text("mirror"), action: {})
                    mirror.menu = UIMenu(title: SketchText.text("mirror_axis"), children: axes.map { axis in
                        UIAction(title: axis.id) { [weak self] _ in self?.run("sketch.mirror", params: ["entities": entities, "line": axis.id]) }
                    })
                    mirror.showsMenuAsPrimaryAction = true; properties.addArrangedSubview(mirror)
                }
            }
        }
        let multipleButton = WorkspaceButton(WorkspaceStyle.text("multiple")) { [weak self] in
            self?.toggleMultipleSelection()
        }
        multipleButton.active(multiple); properties.addArrangedSubview(multipleButton)
        let disclosure = WorkspaceButton(SketchText.text(showAllConstraints ? "related_constraints" : "all_constraints")) { [weak self] in
            guard let self else { return }; self.showAllConstraints.toggle(); self.rebuildInspector()
        }
        properties.addArrangedSubview(disclosure)
        let constraints = sketch.constraints.filter { showAllConstraints || selectedIDs.contains($0.id) || !$0.entities.filter(selectedIDs.contains).isEmpty }
        for constraint in constraints {
            let detail = constraint.expression.map { " · " + $0 } ?? ""
            let button = WorkspaceButton(constraint.name + " " + constraint.id + detail) { [weak self] in
                self?.canvas.cancelInput()
                self?.session.selectEntity(["type": "sketch_constraint", "id": constraint.id], additive: false)
            }
            button.active(selectedIDs.contains(constraint.id))
            button.accessibilityIdentifier = "workspace-sketch-constraint-" + constraint.id
            properties.addArrangedSubview(button)
        }
        let hint = WorkspaceStyle.label(.footnote, secondary: true); hint.text = SketchText.text("select_hint"); properties.addArrangedSubview(hint)
        if selection.contains(where: { $0.type == "sketch_constraint" }) {
            let placement = WorkspaceStyle.label(.footnote, secondary: true); placement.text = SketchText.text("annotation_hint"); properties.addArrangedSubview(placement)
        }
        properties.addArrangedSubview(WorkspaceButton(SketchText.text("delete_sketch")) { [weak self] in self?.confirmDeleteSketch(id: sketch.id) })
    }

    private func createReferenceDimension(entities: [String], type: String) {
        run("sketch.dimension", params: ["entities": entities, "type": type, "driven": true])
    }

    private func confirmDeleteSketch(id: Any) {
        guard !numericEditing, let context = state else { return }
        session.sketchDependents(id) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.showFailure(error)
            case .success(let dependents):
                guard self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else { self.showFailure(BridgeError(code: "stale_edit", message: WorkspaceStyle.text("invalidated"))); return }
                var message = SketchText.text("delete_sketch_dependents")
                if !dependents.deleted_with_it.isEmpty { message += "\n\n" + SketchText.text("deleted_with_it") + ": " + dependents.deleted_with_it.joined(separator: ", ") }
                if !dependents.would_fail.isEmpty { message += "\n\n" + SketchText.text("would_fail") + ": " + dependents.would_fail.joined(separator: ", ") }
                let alert = UIAlertController(title: SketchText.text("delete_sketch"), message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: WorkspaceStyle.text("cancel"), style: .cancel))
                alert.addAction(UIAlertAction(title: SketchText.text("delete_sketch"), style: .destructive) { [weak self] _ in
                    guard let self, self.state?.document_id == context.document_id, self.state?.geometry_revision == context.geometry_revision else { return }
                    self.run("timeline.delete", params: ["feature": id])
                })
                self.present(alert, animated: true)
            }
        }
    }

    private func beginTransform(entities: [String], rotate: Bool, copy: Bool, offset: Bool = false, fillet: WorkspaceConstraintAction? = nil) {
        guard !numericEditing, let state else { return }
        canvas.cancelInput(); transformGeneration &+= 1
        transformDraft = TransformDraft(entities: entities, rotate: rotate, copy: copy, offset: offset, fillet: fillet)
        numericContext = (state.document_id, state.geometry_revision)
        properties.arrangedSubviews.forEach { properties.removeArrangedSubview($0); $0.removeFromSuperview() }
        let title = WorkspaceStyle.label(.headline)
        title.text = SketchText.text(fillet != nil ? "fillet" : (offset ? "offset" : (rotate ? (copy ? "rotate_copy" : "rotate") : (copy ? "copy" : "translate"))))
        if compactToolControls { inspectorPanel.setTitle(title.text ?? "") }
        else { properties.addArrangedSubview(title) }
        let fields = fillet != nil ? [("radius", "length", "mm", "")] : offset ? [("offset_distance", "length", "mm", "")] : rotate ? [("center_x", "length", "mm", "0 mm"), ("center_y", "length", "mm", "0 mm"), ("angle", "angle", "deg", "90 deg")] : [("delta_x", "length", "mm", "0 mm"), ("delta_y", "length", "mm", "0 mm")]
        transformEditors = fields.map { name, kind, units, expression in
            if fillet == nil && !compactToolControls {
                let heading = WorkspaceStyle.label(.body); heading.text = SketchText.text(name); properties.addArrangedSubview(heading)
            }
            let field = NumericExpressionEditor(expression: expression, units: units, showsActions: false,
                                                label: SketchText.text(name),
                                                compact: fillet != nil || compactToolControls, inlineLabel: compactToolControls)
            field.onFocus = { [weak self] in self?.updateAvailability(); DispatchQueue.main.async { [weak self] in self?.revealField() } }
            properties.addArrangedSubview(field)
            return (name, kind, field)
        }
        if offset {
            if !compactToolControls {
                let hint = WorkspaceStyle.label(.footnote, secondary: true); hint.text = SketchText.text("offset_exact_hint"); properties.addArrangedSubview(hint)
            }
            let chain = WorkspaceButton(SketchText.text("offset_chain"), action: {})
            chain.active(true)
            chain.addAction(UIAction { [weak self, weak chain] _ in
                guard let self, !self.transformBusy, var draft = self.transformDraft else { return }
                draft.chain.toggle(); self.transformDraft = draft; chain?.active(draft.chain)
            }, for: .touchUpInside)
            properties.addArrangedSubview(chain)
            let flip = WorkspaceButton(SketchText.text("offset_flip"), action: {})
            flip.addAction(UIAction { [weak self, weak flip] _ in
                guard let self, !self.transformBusy, var draft = self.transformDraft else { return }
                draft.flip.toggle(); self.transformDraft = draft; flip?.active(draft.flip)
            }, for: .touchUpInside)
            properties.addArrangedSubview(flip)
        }
        if offset || fillet != nil {
            properties.addArrangedSubview(WorkspaceButton(WorkspaceStyle.text("preview")) { [weak self] in self?.evaluateTransform(commit: false) })
        }
        let message = WorkspaceMessage(); transformMessage = message
        let apply = WorkspaceButton(WorkspaceStyle.text("apply"), prominent: true) { [weak self] in self?.evaluateTransform(commit: true) }
        let cancel = WorkspaceButton(WorkspaceStyle.text("cancel")) { [weak self] in self?.cancelTransform() }
        if compactToolControls {
            let actions = UIStackView(arrangedSubviews: [cancel, apply]); actions.distribution = .fillEqually; actions.spacing = 8
            let footer = UIStackView(arrangedSubviews: [message, actions]); footer.axis = .vertical; footer.spacing = 8
            inspectorPanel.setFooter(footer)
        } else {
            properties.addArrangedSubview(message); properties.addArrangedSubview(apply); properties.addArrangedSubview(cancel)
        }
        inspectorOpen = true; browserOpen = false; updateAvailability(); view.setNeedsLayout()
    }

    private func evaluateTransform(commit: Bool) {
        guard let draft = transformDraft else { return }
        if transformBusy {
            if commit { transformCommitPending = true; transformEditors.forEach { $0.editor.field.isEnabled = false } }
            return
        }
        transformCommitPending = false
        transformBusy = true
        if commit { transformEditors.forEach { $0.editor.field.resignFirstResponder(); $0.editor.field.isEnabled = false } }
        transformMessage?.show(NativeText.value("ui.ipados.updating"), busy: true)
        let expected = transformGeneration
        let fields = transformEditors.map { (name: $0.name, expression: $0.editor.field.text ?? "", kind: $0.kind) }
        session.evaluateTransformExpressions(fields) { [weak self] result in
            guard let self, self.transformGeneration == expected else { return }
            switch result {
            case .failure(let error): self.finishTransformEvaluation(error: error)
            case .success(let values):
                var params: [String: Any] = ["entities": draft.entities, "copy": draft.copy]
                if let fillet = draft.fillet {
                    guard let expression = fields.first(where: { $0.name == "radius" })?.expression else { self.finishTransformEvaluation(error: BridgeError(code: "numeric_validation", message: WorkspaceStyle.text("numeric_required"))); return }
                    params = fillet.dictionary
                    params["radius"] = expression
                } else if draft.offset {
                    guard let expression = fields.first(where: { $0.name == "offset_distance" })?.expression else { self.finishTransformEvaluation(error: BridgeError(code: "numeric_validation", message: WorkspaceStyle.text("numeric_required"))); return }
                    // Preserve the expression so the engine owns the driving parameter.
                    params = ["curves": draft.entities, "distance": expression, "chain": draft.chain, "flip": draft.flip]
                } else if draft.rotate {
                    guard let x = values["center_x"], let y = values["center_y"], let angle = values["angle"] else { self.finishTransformEvaluation(error: BridgeError(code: "numeric_validation", message: WorkspaceStyle.text("numeric_required"))); return }
                    params["center"] = [x, y]; params["angle"] = angle * 180 / .pi
                } else {
                    guard let x = values["delta_x"], let y = values["delta_y"] else { self.finishTransformEvaluation(error: BridgeError(code: "numeric_validation", message: WorkspaceStyle.text("numeric_required"))); return }
                    params["translate"] = [x, y]
                }
                self.session.proposeSketchTransform(command: draft.fillet?.command ?? (draft.offset ? "sketch.offset" : "sketch.move"), params: params, commit: commit) { [weak self] result in
                    guard let self, self.transformGeneration == expected else { return }
                    switch result {
                    case .failure(let error): self.finishTransformEvaluation(error: error)
                    case .success:
                        if commit { self.clearTransform(); self.rebuildInspector(); self.updateAvailability() }
                        else { self.finishTransformEvaluation(error: nil) }
                    }
                }
            }
        }
    }

    private func finishTransformEvaluation(error: BridgeError?) {
        transformBusy = false; transformEditors.forEach { $0.editor.field.isEnabled = true }
        transformMessage?.show(error?.message ?? (compactToolControls ? nil : WorkspaceStyle.text("preview_ready")), error: error != nil)
        view.setNeedsLayout()
        if transformCommitPending { evaluateTransform(commit: true) }
    }
    private func clearTransform() {
        if compactToolControls && transformDraft != nil { inspectorOpen = false; view.setNeedsLayout() }
        transformCommitPending = false
        transformGeneration &+= 1; transformDraft = nil; numericContext = nil; transformBusy = false
        transformEditors.forEach { $0.editor.field.resignFirstResponder() }; transformEditors.removeAll(); transformMessage = nil
    }
    private func cancelTransform() {
        clearTransform(); session.command("tool.cancel"); rebuildInspector(); updateAvailability()
    }

    private func beginNumeric(dimension: String? = nil, source: UIView? = nil) {
        guard !numericEditing, state?.radius != nil || state?.sketch != nil else { return }
        canvas.cancelInput()
        numericStarting = true
        numericGeneration &+= 1
        let expected = numericGeneration
        updateAvailability()
        session.requestNumeric(action: "begin", dimension: dimension) { [weak self] result in
            guard let self, self.numericGeneration == expected else { return }
            self.numericStarting = false
            switch result {
            case .failure(let error): self.showFailure(error); self.updateAvailability()
            case .success(let value):
                guard let token = value.token, let expression = value.expression else {
                    self.showFailure(BridgeError(code: "numeric", message: WorkspaceStyle.text("invalidated"))); return
                }
                self.numericToken = token
                self.numericContext = (value.workspace.document_id, value.workspace.geometry_revision)
                let selection = value.workspace.selection
                let dimensionID = selection.count == 1 && selection[0].type == "sketch_constraint" ? selection[0].id?.readout : nil
                let dimension = value.workspace.sketch?.constraints.first { $0.id == dimensionID && $0.dimension && !$0.driven }
                self.installEditor(expression: expression, units: value.units, source: source, dimension: dimension)
            }
        }
    }

    private func installEditor(expression: String, units: String, source: UIView? = nil, dimension: WorkspaceConstraint? = nil) {
        let readOnly = dimension?.driven == true
        let name = readOnly ? SketchText.text("reference_dimension") : (state?.sketch == nil ? WorkspaceStyle.text("radius") : SketchText.text("dimension"))
        let controller = NumericValueEditorController(expression: expression, units: units, name: name, readOnly: readOnly)
        controller.overrideUserInterfaceStyle = workspaceInterfaceStyle
        let editor = controller.editor
        self.editor = editor
        editor.onPreview = { [weak self] expression in self?.evaluateNumeric(expression, commit: false) }
        editor.onApply = { [weak self] expression in self?.evaluateNumeric(expression, commit: true) }
        editor.onCancel = { [weak self] in self?.cancelNumeric() }
        if let dimension {
            editor.actionFooter.mode.updateTitle(SketchText.text(dimension.driven ? "make_driving" : "make_reference"))
            editor.actionFooter.mode.commandArtwork("sketch.toggle_driven")
            editor.actionFooter.mode.isHidden = false
            editor.onToggleMode = { [weak self] in self?.togglePopoverDimension(dimension) }
        }
        if let dimension, !dimension.driven {
            editor.actionFooter.delete.updateTitle(SketchText.text("delete_dimension"))
            editor.actionFooter.delete.isHidden = false
            editor.onDelete = { [weak self] in self?.deleteNumericDimension(dimension.id) }
        }
        editor.onFocus = { [weak self] in self?.canvas.cancelInput(); self?.updateAvailability() }
        let anchor = source ?? inspectorButton
        if let popover = controller.popoverPresentationController {
            popover.sourceView = workspace; popover.sourceRect = anchor.convert(anchor.popoverAnchorRect, to: workspace)
            popover.permittedArrowDirections = [.up, .down, .left, .right]; popover.delegate = self
        }
        inlineNumericEditor = controller
        present(controller, animated: true)
        failure = nil
        updateAvailability(); updateStatus(); view.setNeedsLayout()
    }

    private func evaluateNumeric(_ expression: String, commit: Bool) {
        guard let token = numericToken, let editor, !editor.busy else { return }
        let expected = numericGeneration
        let revision = editor.draft.revision
        editor.setBusy(true, committing: commit)
        session.requestNumeric(action: commit ? "commit" : "preview", token: token, expression: expression) { [weak self, weak editor] result in
            guard let self, self.numericGeneration == expected else { return }
            switch result {
            case .failure(let error):
                editor?.completePreview(revision: revision, error: error.message)
                if editor?.draft.revision == revision { UIAccessibility.post(notification: .announcement, argument: error.message) }
            case .success(let value):
                if commit {
                    self.numericToken = nil; self.numericContext = nil
                    self.clearNumericEditor()
                    self.receive(value.workspace)
                    self.failure = nil; self.updateStatus()
                } else {
                    editor?.completePreview(revision: revision)
                }
            }
            self.updateAvailability()
        }
    }

    private func deleteNumericDimension(_ id: String) {
        guard let context = numericContext, numericToken != nil, editor?.busy == false else { return }
        // Restore the committed sketch before deletion. A pending or invalid
        // expression must never become an extra history action or change its size.
        cancelNumeric { [weak self] in
            guard let self, self.state?.document_id == context.document,
                  self.state?.geometry_revision == context.revision,
                  self.state?.sketch?.constraints.contains(where: { $0.id == id && $0.dimension && !$0.driven }) == true else { return }
            self.run("sketch.delete", params: ["entities": [id]])
        }
    }

    private func togglePopoverDimension(_ dimension: WorkspaceConstraint) {
        guard let context = numericContext, editor?.busy == false else { return }
        // Discard any numeric preview before converting the committed dimension.
        cancelNumeric { [weak self] in
            guard let self, self.state?.document_id == context.document,
                  self.state?.geometry_revision == context.revision,
                  self.state?.sketch?.constraints.contains(where: { $0.id == dimension.id && $0.dimension && $0.driven == dimension.driven }) == true else { return }
            self.run("sketch.toggle_driven", params: ["constraint": dimension.id, "driven": !dimension.driven])
        }
    }

    private func cancelNumeric(then completion: (() -> Void)? = nil) {
        guard let token = numericToken else {
            guard referenceDimensionID != nil else { return }
            numericGeneration &+= 1; numericContext = nil
            clearNumericEditor(); rebuildInspector(); updateAvailability()
            completion?()
            return
        }
        numericGeneration &+= 1
        let expected = numericGeneration
        editor?.field.resignFirstResponder(); editor?.setBusy(true, committing: true)
        session.requestNumeric(action: "cancel", token: token) { [weak self] result in
            guard let self, self.numericGeneration == expected else { return }
            switch result {
            case .failure(let error):
                if error.code == "stale_edit" {
                    self.numericToken = nil; self.numericContext = nil; self.clearNumericEditor()
                    self.failure = error.message; self.rebuildInspector(); self.updateStatus()
                    self.session.refreshWorkspace()
                } else { self.editor?.setBusy(false); self.editor?.message.show(error.message, error: true) }
            case .success(let value):
                self.numericToken = nil; self.numericContext = nil; self.clearNumericEditor()
                self.failure = nil; self.receive(value.workspace)
                completion?()
            }
            self.updateAvailability()
        }
    }

    private func clearNumericEditor() {
        if compactToolControls && editor != nil { inspectorOpen = false; view.setNeedsLayout() }
        referenceDimensionID = nil
        editor?.field.resignFirstResponder(); editor = nil
        let controller = inlineNumericEditor
        inlineNumericEditor = nil
        controller?.dismiss(animated: false) { [weak self] in self?.updateAvailability() }
    }

    private func run(_ command: String, params: [String: Any] = [:]) {
        guard WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: textEntryActive, numericEditActive: numericEditing) else { return }
        guard !modellingEditing || command.hasPrefix("view.") || command.hasPrefix("select.") else { return }
        guard sketchInput?.projection == nil || command == "tool.cancel" || command.hasPrefix("view.") || command.hasPrefix("select.") else { return }
        historyActivation = nil
        canvas.cancelInput(); failure = nil; lastOperationFeedback = []
        let parameters = command == "sketch.edit" ? ModellingFormPresentation.sketchEditParameters(params, rollback: rollbackFeatureEditing) : params
        session.command(command, params: parameters)
    }

    private func showSketchProjection() {
        guard active, !numericEditing, !modellingEditing, pending.isEmpty, presentedViewController == nil,
              state?.sketch?.projection_sources?.isEmpty == false else { return }
        canvas.cancelInput(); projectionConstruction = true; projectionLinked = true
        session.command("view.sketch_projection", params: ["action":"begin"]) { [weak self] result in
            guard let self, case .success = result else { return }
            self.browserOpen = false; self.inspectorOpen = true
            self.rebuildInspector(); self.relayoutPanels()
        }
    }
    private func projectionAction(_ action: String, filter: String? = nil) {
        guard !projectionBusy else { return }
        var params: [String: Any] = ["action":action]
        if let filter { params["filter"] = filter }
        session.command("view.sketch_projection", params: params)
    }
    private func rebuildProjectionInspector(_ picks: ProjectionPickPresentation) {
        inspectorPanel.setTitle(ProjectionText.text("title"))
        let hint = WorkspaceStyle.label(.body, secondary: true)
        hint.text = ProjectionText.text("canvas_help"); hint.numberOfLines = 0
        properties.addArrangedSubview(hint)
        properties.addArrangedSubview(WorkspacePropertyRow(label: ProjectionText.text("source"), value: picks.name ?? ProjectionText.text("tap_source")))
        properties.addArrangedSubview(WorkspacePropertyRow(label: ProjectionText.text("selected_count"), value: String(picks.selected.count)))
        let filters = UISegmentedControl(items: [ProjectionText.text("auto"), ProjectionText.text("curves"), ProjectionText.text("points")])
        filters.selectedSegmentIndex = ["auto", "curves", "points"].firstIndex(of: picks.filter) ?? 0
        filters.accessibilityIdentifier = "projection-pick-filter"; filters.isEnabled = !projectionBusy
        filters.addAction(UIAction { [weak self, weak filters] _ in
            guard let filters, [0,1,2].contains(filters.selectedSegmentIndex) else { return }
            self?.projectionAction("filter", filter: ["auto", "curves", "points"][filters.selectedSegmentIndex])
        }, for: .valueChanged)
        properties.addArrangedSubview(filters)
        let actionRows = [[("all", "all"), ("clear", "clear")], [("choose_visual", "choose"), ("next_sketch", "next")]]
        for actions in actionRows {
            let row = UIStackView(); row.axis = .horizontal; row.spacing = 6; row.distribution = .fillEqually
            for (title, action) in actions {
            let button = WorkspaceButton(ProjectionText.text(title)) { [weak self] in self?.projectionAction(action) }
            button.accessibilityIdentifier = "projection-" + action
            button.availability(enabled: !projectionBusy && (action == "choose" || action == "next" || picks.source != nil))
            row.addArrangedSubview(button)
            }
            properties.addArrangedSubview(row)
        }
        for construction in [true, false] {
            let row = UIStackView(); row.axis = .horizontal; row.spacing = 8; row.alignment = .center
            let label = WorkspaceStyle.label(.body); label.text = ProjectionText.text(construction ? "construction" : "linked"); label.numberOfLines = 0
            let toggle = UISwitch(); toggle.isOn = construction ? projectionConstruction : projectionLinked
            toggle.isEnabled = !projectionBusy; toggle.accessibilityLabel = label.text
            toggle.accessibilityIdentifier = construction ? "projection-construction" : "projection-linked"
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, let toggle else { return }
                if construction { self.projectionConstruction = toggle.isOn } else { self.projectionLinked = toggle.isOn }
            }, for: .valueChanged)
            row.addArrangedSubview(label); row.addArrangedSubview(toggle); row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            properties.addArrangedSubview(row)
        }
        let apply = WorkspaceButton(ProjectionText.text("project"), prominent: true) { [weak self] in self?.confirmProjection() }
        apply.accessibilityIdentifier = "projection-apply"
        apply.availability(enabled: !projectionBusy && !picks.selected.isEmpty)
        properties.addArrangedSubview(apply)
        let cancel = WorkspaceButton(WorkspaceStyle.text("cancel")) { [weak self] in self?.projectionAction("cancel") }
        cancel.availability(enabled: !projectionBusy); properties.addArrangedSubview(cancel)
    }
    private func confirmProjection() {
        guard !projectionBusy, let params = sketchInput?.projection?.parameters(construction: projectionConstruction, linked: projectionLinked) else { return }
        canvas.cancelInput(); projectionBusy = true; rebuildInspector()
        session.projectSketch(params) { [weak self] _ in
            guard let self else { return }; self.projectionBusy = false; self.rebuildInspector(); self.updateAvailability()
        }
    }
    private static let rectangleTools = SketchToolFamily.rectangle.tools

    private func sketchToolTitle(_ tool: String) -> String {
        tool == "sketch.line" ? SketchText.text("line") : NativeText.value("cmd." + tool.replacingOccurrences(of: ".", with: "_"))
    }

    private func activateSketchTool(_ tool: String) {
        if let family = SketchToolFamily.forButton(tool), family.contains(state?.active_tool) {
            showSketchToolChoices(family)
        } else { setTool(tool) }
    }

    private func showSketchToolChoices(_ family: SketchToolFamily) {
        guard active, !numericEditing, !modellingEditing, pending.isEmpty,
              presentedViewController == nil, let context = state, let sketch = context.sketch else { return }
        canvas.cancelInput(); view.endEditing(true)
        let menu = BrowserActionMenu(title: SketchText.text(family.labelKey), children: zip(family.tools, family.icons).map { tool, icon in
            BrowserActionMenu.Item(title: sketchToolTitle(tool),
                                  icon: icon,
                                  selected: context.active_tool == tool) { [weak self] in
                guard let self, self.active, self.state?.document_id == context.document_id,
                      self.state?.geometry_revision == context.geometry_revision,
                      self.state?.sketch?.id == sketch.id else { return }
                self.setTool(tool)
            }
        })
        let picker = BrowserActionController(menu: menu)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .popover
        navigation.overrideUserInterfaceStyle = workspaceInterfaceStyle
        navigation.preferredContentSize = picker.preferredContentSize
        if let popover = navigation.popoverPresentationController {
            let button = sketchQuickTools.first(where: { $0.0 == family.defaultTool })?.1
            let source = button.flatMap { $0.window == nil ? nil : $0 } ?? toolsMoreButton
            popover.sourceView = source; popover.sourceRect = source.popoverAnchorRect
            popover.delegate = self
        }
        present(navigation, animated: true)
    }

    private func setTool(_ tool: String) {
        guard !numericEditing, state?.tools.first(where: { $0.id == tool })?.enabled == true else { return }
        if tool == "sketch.offset", let curves = state?.selection.filter({ $0.type == "sketch_curve" }).compactMap({ $0.id?.readout }), !curves.isEmpty {
            beginTransform(entities: curves, rotate: false, copy: false, offset: true); return
        }
        if tool == "sketch.fillet", let fillet = state?.sketch?.fillet {
            if edgeToolsOnSelection && fillet.params["points"] != nil { beginModelling(operation: "sketch.fillet") }
            else { beginTransform(entities: [], rotate: false, copy: false, fillet: fillet) }
            return
        }
        run("tool.set", params: ["tool": tool])
        if tool == "post_radius" { inspectorOpen = true; browserOpen = false; view.setNeedsLayout() }
    }
    private func finishSketchChain() {
        run("tool.finish_chain")
    }
    private func toggleMultipleSelection() {
        let enabled = !multiple
        canvas.cancelInput()
        session.command("select.multiple", params: ["enabled": enabled]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.multiple = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.multipleSelection")
                self.rebuildInspector(); self.rebuildMenus()
            case .failure(let error): self.showFailure(error)
            }
        }
    }

    private func toggleBrowser() {
        guard !numericEditing, !modellingCommitting else { return }
        if edgeSelectorContext != nil { edgeSelectorContext = nil; rebuildInspector() }
        if draftAppliesOnTapAway { requestDraftApply(); return }
        if (inspectorOpen || modellingInspector?.extrusionBar != nil) && cancelToolsOnDismiss { cancelModelling() }
        modellingInspector?.endEditing(true)
        canvas.cancelInput(); browserOpen.toggle(); inspectorOpen = false
        relayoutPanels()
    }
    private func toggleInspector() {
        guard !numericEditing, !modellingCommitting else { return }
        if draftAppliesOnTapAway { requestDraftApply(); return }
        if inspectorOpen { closePanels(); return }
        modellingInspector?.endEditing(true)
        canvas.cancelInput(); inspectorOpen.toggle(); browserOpen = false
        relayoutPanels()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === navigationScroll && inspectorOpen && compactToolControls { view.setNeedsLayout() }
    }
    private func closePanels() {
        if draftAppliesOnTapAway { requestDraftApply(); return }
        if sketchInput?.projection != nil { projectionAction("cancel") }
        guard !numericEditing else { editor?.message.show(WorkspaceStyle.text("editing_lock")); return }
        guard !modellingCommitting else { return }
        if edgeSelectorContext != nil { edgeSelectorContext = nil; rebuildInspector() }
        if cancelToolsOnDismiss { cancelModelling() }
        canvas.cancelInput(); browserOpen = false; inspectorOpen = false
        relayoutPanels()
    }
    private func relayoutPanels() {
        let animateBrowser = compactChrome && leftBrowser && !UIAccessibility.isReduceMotionEnabled
        let wasOpen = !browserPanel.isHidden
        let oldFrame = browserPanel.frame
        let chrome: [UIView] = [top, status, railScroll, navigationScroll, historyActions, featureHistory, browserButton, settingsButton]
        let oldChrome = chrome.map(\.frame)
        browserAnimationGeneration &+= 1
        let animation = browserAnimationGeneration
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if animateBrowser, wasOpen != browserOpen {
            let target = browserPanel.frame
            let targetChrome = chrome.map(\.frame)
            for (control, frame) in zip(chrome, oldChrome) { control.frame = frame }
            browserPanel.isHidden = false
            if browserOpen {
                browserPanel.frame = target.offsetBy(dx: -target.width - 16, dy: 0)
            } else { browserPanel.frame = oldFrame }
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                for (control, frame) in zip(chrome, targetChrome) { control.frame = frame }
                self.browserPanel.frame = self.browserOpen ? target : oldFrame.offsetBy(dx: -oldFrame.width - 16, dy: 0)
            } completion: { [weak self] _ in
                guard let self, self.browserAnimationGeneration == animation else { return }
                self.browserPanel.isHidden = !self.browserOpen
                self.view.setNeedsLayout()
            }
        }
        updateAvailability()
        UIAccessibility.post(notification: .layoutChanged, argument: browserOpen ? browserPanel : (inspectorOpen ? inspectorPanel : browserButton))
    }

    private func configureQuickAccess() {
        for bar in [rail, navigationActions] { bar.groupsTools = true }
        rail.identify(sketchToolsButton, as: "sketch.tools")
        rail.identify(toolsMoreButton, as: "tools.more")
        navigationActions.identify(navigationMoreButton, as: "navigation.more")
        let railItems: [(String, WorkspaceButton)] = [
            ("select", selectButton), ("sketch.create", createSketchButton)
        ] + sketchQuickTools + [
            ("sketch.finish_chain", finishChainButton), ("modelling", modellingButton),
            ("modify", modifyButton), ("pattern", patternButton), ("assembly", assemblyButton),
            ("post_radius", radiusButton), ("tool.cancel", cancelToolButton)
        ]
        let navigationItems: [(String, WorkspaceButton)] = [
            ("navigation.home", homeButton), ("navigation.projection", projectionButton),
            ("navigation.inspector", inspectorButton), ("navigation.constraints", constraintsButton),
            ("navigation.dimensions", dimensionsButton), ("navigation.construction", constructionButton)
        ]
        if railQuickAccess == nil {
            railQuickAccess = QuickAccessBar(stack: rail, scroll: railScroll, container: workspace,
                preferenceKey: "SolidCraft.workspace.quickAccess.tools", defaults: railItems.map(\.0))
            navigationQuickAccess = QuickAccessBar(stack: navigationActions, scroll: navigationScroll, container: workspace,
                preferenceKey: "SolidCraft.workspace.quickAccess.navigation", defaults: navigationItems.map(\.0))
            for bar in [railQuickAccess, navigationQuickAccess].compactMap({ $0 }) {
                bar.onBegin = { [weak self] in self?.canvas.cancelInput(); self?.view.endEditing(true) }
                bar.onChange = { [weak self] in self?.rebuildMenus() }
                bar.onLayout = { [weak self] in self?.view.setNeedsLayout(); self?.view.layoutIfNeeded() }
            }
        }
        for (id, button) in railItems { railQuickAccess?.register(id, button: button) }
        for (id, button) in navigationItems { navigationQuickAccess?.register(id, button: button) }
        for bar in [railQuickAccess, navigationQuickAccess].compactMap({ $0 }) { bar.customizationEnabled = customizeToolbars }
        navigationMoreButton.systemArtwork("ellipsis", compact: true)
        navigationMoreButton.accessibilityIdentifier = "workspace-navigation-more"
        rebuildNavigationMore()
        navigationMoreButton.isHidden = !customizeToolbars
        railQuickAccess?.arrange(fixed: [sketchToolsButton, toolsMoreButton])
        navigationQuickAccess?.arrange(fixed: [navigationMoreButton])
    }

    private func rebuildNavigationMore() {
        navigationMoreButton.menu = holdInMore ? nil : navigationQuickAccess?.overflowMenu()
        navigationMoreButton.showsMenuAsPrimaryAction = !holdInMore
        navigationOverflow?.render()
    }

    private func showNavigationMore(animated: Bool = true) {
        guard customizeToolbars, holdInMore, navigationMoreButton.isEnabled,
              presentedViewController == nil, let navigationQuickAccess else { return }
        canvas.cancelInput(); view.endEditing(true)
        let panel = QuickAccessOverflowController(bar: navigationQuickAccess)
        panel.overrideUserInterfaceStyle = workspaceInterfaceStyle
        if let popover = panel.popoverPresentationController {
            popover.sourceView = navigationMoreButton; popover.sourceRect = navigationMoreButton.popoverAnchorRect
            popover.permittedArrowDirections = [.left, .right]; popover.delegate = self
        }
        navigationOverflow = panel
        present(panel, animated: animated)
    }

    private func registerAdditionalQuickTools() {
        for (name, icon) in [("fit", "fit"), ("front", "view_front"), ("back", "view_back"),
                             ("left", "view_left"), ("right", "view_right"), ("top", "view_top"),
                             ("bottom", "view_bottom"), ("isometric", "view_isometric")] {
            let id = "view." + name
            guard additionalNavigationTools[id] == nil else { continue }
            let title = name == "fit" ? WorkspaceStyle.text("fit") : NativeText.value("ui.ipados." + name)
            let button = WorkspaceButton(title) { [weak self] in self?.runViewCommand(id) }
            button.artwork(icon, compact: true); button.accessibilityIdentifier = "workspace-quick-" + id
            button.toolLabels(showToolLabels, mirrored: !railRight)
            additionalNavigationTools[id] = button; navigationQuickAccess?.register(id, button: button)
        }
        for (id, label) in [("sketch.move", "move"), ("sketch.extend", "extend"), ("sketch.project", "project")] where additionalQuickTools[id] == nil {
            let title = id == "sketch.project" ? ProjectionText.text("title") : SketchText.text(label)
            let button = WorkspaceButton(title) { [weak self] in
                if id == "sketch.project" { self?.showSketchProjection() } else { self?.setTool(id) }
            }
            button.commandArtwork(id, compact: true); button.accessibilityIdentifier = "workspace-tool-" + id
            button.toolLabels(showToolLabels)
            additionalQuickTools[id] = button; railQuickAccess?.register(id, button: button)
        }
        for tool in (state?.modelling?.tools ?? []) + (state?.assembly?.tools ?? []) where additionalQuickTools[tool.id] == nil {
            let button = WorkspaceButton(ModellingText.label(tool.label)) { [weak self] in self?.beginModelling(operation: tool.id) }
            button.commandArtwork(tool.id, compact: true); button.accessibilityIdentifier = "workspace-tool-" + tool.id
            button.toolLabels(showToolLabels)
            additionalQuickTools[tool.id] = button; railQuickAccess?.register(tool.id, button: button)
        }
        updateAdditionalQuickTools()
    }

    private func updateAdditionalQuickTools() {
        let editing = numericEditing || modellingEditing || sketchInput?.projection != nil
        let locked = editing || !pending.isEmpty
        let modelIDs = Set(((state?.modelling?.tools ?? []) + (state?.assembly?.tools ?? [])).map(\.id))
        for (id, button) in additionalNavigationTools {
            button.isHidden = id != "view.fit" && state?.sketch != nil ||
                id == "view.fit" && !homeToolbar && navigationQuickAccess?.contains("navigation.home") == true
            button.availability(enabled: !viewCameraLocked && (id == "view.fit" || viewPresentation?.planar != true))
        }
        for (id, button) in additionalQuickTools {
            if id.hasPrefix("sketch.") {
                button.isHidden = state?.sketch == nil
                let tool = state?.tools.first { $0.id == id }
                let project = id == "sketch.project" && state?.sketch?.projection_sources?.isEmpty == false
                button.availability(enabled: !locked && (project || tool?.enabled == true), reason: tool?.reason.map(NativeText.value))
                button.active(state?.active_tool == id)
            } else {
                button.isHidden = state?.sketch != nil || !modelIDs.contains(id)
                button.availability(enabled: !locked && modelIDs.contains(id))
            }
        }
        railQuickAccess?.arrange(fixed: [sketchToolsButton, toolsMoreButton])
        navigationQuickAccess?.arrange(fixed: [navigationMoreButton])
    }

    private func updateAvailability() {
        rebuildViewMenu()
        updateModelValueChoices()
        for (id, label) in annotationLabels {
            label.isHidden = sketchInput?.projection != nil
            label.editable = sketchAnnotations[id].map(annotationEditable) ?? false
        }
        browserFindButton.availability(enabled: !numericEditing && !modellingEditing && !planeConfirming && pending.isEmpty)
        browserSearchField.isEnabled = !numericEditing && !modellingEditing && !planeConfirming && pending.isEmpty
        if browserControlsEnabled != browserCanChange {
            browserControlsEnabled = browserCanChange
            table.reloadData()
        } else { table.reloadSections(IndexSet(integer: 0), with: .none) }
        let locked = numericEditing || modellingEditing || sketchInput?.projection != nil || !pending.isEmpty
        let features = state?.modelling?.timeline ?? []
        let featureIcons = Dictionary(features.map { feature in
            (feature.id, rowByID["feature:" + String(feature.id)]?.browser?.icon ?? "component")
        }, uniquingKeysWith: { first, _ in first })
        let explicitFeatures = Set((state?.selection ?? []).filter { $0.type == "feature" }.compactMap { entity in
            entity.id.flatMap { UInt64($0.readout) }
        })
        let selectedFeatures = highlightHistorySelection ? Set(state?.selection_features ?? Array(explicitFeatures)) : explicitFeatures
        let editingFeatures = highlightHistorySelection ? Set([modellingFeature, state?.sketch?.id, numericEditing ? state?.radius?.feature : nil].compactMap { $0 }) : []
        featureHistory.update(features: features, icons: featureIcons, selected: selectedFeatures, editing: editingFeatures, highlightSelection: highlightHistorySelection,
            position: state?.modelling?.activeFeatureCount ?? 0, enabled: browserCanChange && state?.sketch == nil, navigationEnabled: historyCanNavigate,
            scrubbingEnabled: historyContextAllowsNavigation && (pending.isEmpty || featureHistory.scrubInFlight),
            playbackEnabled: active && historyContextAllowsNavigation && state?.active_tool == "select" && presentedViewController == nil &&
                (pending.isEmpty || featureHistory.playbackInFlight), documentID: state?.document_id)
        undoButton.availability(enabled: !locked && state?.can_undo == true, reason: numericEditing || modellingEditing ? WorkspaceStyle.text("editing_lock") : WorkspaceStyle.text("nothing_undo"))
        redoButton.availability(enabled: !locked && state?.can_redo == true, reason: numericEditing || modellingEditing ? WorkspaceStyle.text("editing_lock") : WorkspaceStyle.text("nothing_redo"))
        for button in [browserButton, inspectorButton, viewButton, settingsButton, toolsMoreButton] { button.availability(enabled: !numericEditing && !modellingCommitting && pending.isEmpty, reason: numericEditing ? WorkspaceStyle.text("editing_lock") : nil) }
        browserButton.active(browserOpen); inspectorButton.active(inspectorOpen)
        inspectorButton.isHidden = false
        for (button, id) in [(selectButton, "select"), (radiusButton, "post_radius")] {
            let tool = state?.tools.first { $0.id == id }
            button.availability(enabled: !locked && tool?.enabled == true, reason: numericEditing ? WorkspaceStyle.text("editing_lock") : tool?.reason.map(NativeText.value))
            button.active(state?.active_tool == id)
        }
        let inSketch = state?.sketch != nil
        let headerAction = sketchHeaderAction
        let finishing = headerAction == .finish
        finishSketchButton.updateTitle(SketchText.text(finishing ? "finish" : "reopen"))
        finishSketchButton.artwork(finishing ? "finish" : "sketch")
        finishSketchButton.accessibilityIdentifier = finishing ? "workspace-finish-sketch" : "workspace-edit-sketch"
        modellingButton.isHidden = inSketch
        modellingButton.availability(enabled: !locked && state?.modelling?.tools.isEmpty == false)
        modellingButton.active(modellingEditing)
        assemblyButton.isHidden = inSketch
        assemblyButton.availability(enabled: !locked && state?.assembly?.tools.isEmpty == false)
        createSketchButton.isHidden = inSketch
        createSketchButton.availability(enabled: !locked && planeDraft == nil && !planeChoosing)
        radiusButton.isHidden = inSketch || compactChrome && !diagnostics
        sketchToolsButton.isHidden = !inSketch
        finishSketchButton.isHidden = headerAction == nil
        finishChainButton.isHidden = !inSketch || state?.active_tool != "sketch.spline.fit_point"
        for button in [sketchToolsButton, finishSketchButton, finishChainButton] { button.availability(enabled: !locked) }
        cancelToolButton.isHidden = numericEditing || inSketch || !(state?.active_tool == "post_radius" || planeChoosing || planeDraft != nil)
        let cancelTitle = planeChoosing || planeDraft != nil ? WorkspaceStyle.text("cancel") : SketchText.text("cancel_segment")
        cancelToolButton.updateTitle(cancelTitle)
        table.allowsSelection = !numericEditing && !modellingCommitting && pending.isEmpty
        let modal = layout?.compact == true && compactPanelBlocksCanvas
        let textBlocksViewport = textEntryActive && !((cancelToolsOnDismiss || draftAppliesOnTapAway) && modellingEditing)
        canvas.isUserInteractionEnabled = !numericEditing && WorkspaceFocusPolicy.viewportInputEnabled(modalPresented: modal, textEntryActive: textBlocksViewport)
        canvas.accessibilityElementsHidden = modal || numericEditing
        for button in referenceLabels.values {
            button.accessibilityElementsHidden = modal || numericEditing || modellingEditing
            button.isUserInteractionEnabled = !modal && !numericEditing && !modellingEditing && sketchInput?.projection == nil
        }
        if compactChrome {
            for (id, button) in sketchQuickTools {
                let tool = state?.tools.first { $0.id == id }
                button.isHidden = !inSketch
                let family = SketchToolFamily.forButton(id)
                button.active(family?.contains(state?.active_tool) ?? (state?.active_tool == id))
                button.availability(enabled: !locked && tool?.enabled == true, reason: tool?.reason.map(NativeText.value))
                if let family, button.isEnabled {
                    button.accessibilityHint = SketchText.text(family.labelKey + "_variants")
                    button.accessibilityValue = family.contains(state?.active_tool) ? state.map { sketchToolTitle($0.active_tool) } : nil
                }
            }
            // A draft locks commands without removing the user's toolbar.
            // Visibility follows sketch/model context, so selection and Cancel
            // cannot collapse and regrow the floating rail.
            createSketchButton.isHidden = inSketch
            modellingButton.isHidden = inSketch
            assemblyButton.isHidden = inSketch
            modifyButton.isHidden = inSketch
            patternButton.isHidden = inSketch
            for button in [modifyButton, patternButton] { button.availability(enabled: !locked && state?.modelling?.tools.isEmpty == false) }
            sketchToolsButton.isHidden = !inSketch
            finishSketchButton.isHidden = headerAction == nil
            projectionButton.availability(enabled: !numericEditing && !modellingCommitting && pending.isEmpty)
            documentActionsButton.availability(enabled: !numericEditing && !modellingEditing && pending.isEmpty && !preparingExport && pendingExport == nil)
            projectionButton.active(perspective)
            projectionButton.isHidden = inSketch
            constraintsButton.isHidden = !inSketch
            dimensionsButton.isHidden = !inSketch
            constructionButton.isHidden = !inSketch
            constraintsButton.availability(enabled: !locked, reason: WorkspaceStyle.text("constraint_selection_hint"))
            dimensionsButton.availability(enabled: !locked && state?.sketch?.eligible_dimensions?.isEmpty == false,
                                           reason: WorkspaceStyle.text("dimension_selection_hint"))
            constructionButton.active(sketchInput?.construction == true)
            constructionButton.availability(enabled: !locked)
            constructionButton.accessibilityHint = SketchText.text("construction_mode_help")
        }
        layoutModelValue()
        layoutEndpointActions()
        updateAdditionalQuickTools()
    }

    private func rebuildMenus() {
        registerAdditionalQuickTools()
        let constructionCurves = state?.selection.filter { $0.type == "sketch_curve" }.compactMap { $0.id?.readout } ?? []
        constructionButton.menu = UIMenu(children: [UIAction(title: SketchText.text("construction_selected"),
            attributes: constructionCurves.isEmpty ? .disabled : []) { [weak self] _ in
            self?.run("sketch.construction", params: ["curves": constructionCurves])
        }])
        assemblyButton.menu = UIMenu(children: (state?.assembly?.tools ?? []).filter { railQuickAccess?.contains($0.id) != true }.map { tool in
            UIAction(title: ModellingText.label(tool.label), image: WorkspaceIcon.command(tool.id, traits: traitCollection)) { [weak self] _ in self?.beginModelling(operation: tool.id) }
        })
        if let assembly = state?.assembly {
            let contextual = assembly.actions.map { action in
                UIAction(title: ModellingText.label(action.label), image: action.command.flatMap { WorkspaceIcon.command($0, traits: traitCollection) }) { [weak self] _ in self?.performAssemblyAction(action) }
            }
            assemblyButton.menu = UIMenu(children: [UIMenu(options: .displayInline, children: assemblyButton.menu?.children ?? []), UIMenu(options: .displayInline, children: contextual)])
        }
        assemblyButton.showsMenuAsPrimaryAction = true
        if let add = railQuickAccess?.addMenu(ids: (state?.assembly?.tools ?? []).map(\.id)) {
            assemblyButton.menu = UIMenu(children: (assemblyButton.menu?.children ?? []) + [add])
        }
        let tools = state?.modelling?.tools ?? []
        func modelActions(_ included: (String) -> Bool) -> [UIMenuElement] {
            let matching = tools.filter { included($0.id) }
            var actions: [UIMenuElement] = matching.filter { railQuickAccess?.contains($0.id) != true }.map { tool in
                UIAction(title: ModellingText.label(tool.label), image: WorkspaceIcon.command(tool.id, traits: traitCollection)) { [weak self] _ in self?.beginModelling(operation: tool.id) }
            }
            if let add = railQuickAccess?.addMenu(ids: matching.map(\.id)) { actions.append(add) }
            return actions
        }
        // New native-supported operations remain reachable in this overflow
        // group and inherit their registry icon without another native mapping.
        let modifyTools: Set<String> = ["solid.fillet", "solid.chamfer", "solid.shell", "solid.hole", "solid.combine", "solid.move", "solid.offset_face"]
        modellingButton.menu = UIMenu(children: modelActions {
            !compactChrome || !$0.hasPrefix("parameters.") && !$0.hasPrefix("solid.pattern.") &&
                $0 != "solid.mirror" && !modifyTools.contains($0)
        })
        modifyButton.menu = UIMenu(children: modelActions { modifyTools.contains($0) })
        patternButton.menu = UIMenu(children: modelActions { $0.hasPrefix("solid.pattern.") || $0 == "solid.mirror" })
        modifyButton.showsMenuAsPrimaryAction = true; patternButton.showsMenuAsPrimaryAction = true
        modellingButton.showsMenuAsPrimaryAction = true
        rebuildViewMenu()
        let filters = WorkspaceSelectionFilter.allCases.map { option in
            let name = option.rawValue
            return UIAction(title: NativeText.value(option == .occurrence ? "ui.ipados.assembly.occurrence" : "ui.ipados." + name), state: filter == option ? .on : .off) { [weak self] _ in
                guard let self, WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: self.textEntryActive, numericEditActive: self.numericEditing) else { return }
                self.canvas.cancelInput()
                self.session.command("select.filter", params: ["filter": name]) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .success:
                        self.filter = option
                        NativeEnvironment.current.preferences?.set(name, forKey: "SolidCraft.workspace.selectionFilter")
                        self.rebuildMenus()
                    case .failure(let error): self.showFailure(error)
                    }
                }
            }
        }
        let multiple = UIAction(title: WorkspaceStyle.text("multiple"), state: multiple ? .on : .off) { [weak self] _ in
            self?.toggleMultipleSelection()
        }
        let appearances = ["system", "light", "dark"].enumerated().map { index, key in
            UIAction(title: WorkspaceStyle.text(key), state: appearance == index ? .on : .off) { [weak self] _ in
                guard let self else { return }; self.appearance = index
                NativeEnvironment.current.preferences?.set(index, forKey: "SolidCraft.workspace.appearance")
                self.applyAppearance(); self.rebuildMenus()
            }
        }
        let toolLabels = UIAction(title: WorkspaceStyle.text("show_tool_labels"),
            subtitle: WorkspaceStyle.text("show_tool_labels_help"), state: showToolLabels ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.canvas.cancelInput(); self.showToolLabels.toggle()
            NativeEnvironment.current.preferences?.set(self.showToolLabels, forKey: ToolLabels.key)
            func refresh(_ view: UIView) {
                (view as? WorkspaceButton)?.refreshExternalToolLabelPreference()
                view.subviews.forEach(refresh)
            }
            refresh(self.workspace)
            self.configureChrome(); self.rebuildMenus()
            UIAccessibility.post(notification: .layoutChanged, argument: self.settingsPopover?.view ?? self.settingsButton)
        }
        let connectedEdges = UIAction(title: WorkspaceStyle.text("connected_edge_selection"), state: canvas.connectedEdgeSelectionEnabled ? .on : .off) { [weak self] _ in
            guard let self, WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: self.textEntryActive, numericEditActive: self.numericEditing) else { return }
            self.canvas.cancelInput()
            self.canvas.connectedEdgeSelectionEnabled.toggle()
            NativeEnvironment.current.preferences?.set(self.canvas.connectedEdgeSelectionEnabled, forKey: "SolidCraft.workspace.connectedEdgeSelection")
            self.rebuildMenus()
        }
        let bodyMove = UIAction(title: WorkspaceStyle.text("double_tap_body_move"), state: canvas.bodyMoveTapEnabled ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.canvas.cancelInput()
            self.canvas.bodyMoveTapEnabled.toggle()
            NativeEnvironment.current.preferences?.set(self.canvas.bodyMoveTapEnabled, forKey: BodyMoveRequest.preferenceKey)
            self.rebuildMenus()
        }
        let historyGestures = UIAction(title: WorkspaceStyle.text("history_gestures"), state: canvas.historyGesturesEnabled ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.canvas.cancelInput()
            self.canvas.historyGesturesEnabled.toggle()
            NativeEnvironment.current.preferences?.set(self.canvas.historyGesturesEnabled, forKey: "SolidCraft.workspace.historyGestures")
            self.rebuildMenus()
        }
        let rotationSnap = UIAction(title: WorkspaceStyle.text("sketch_rotation_snap"), attributes: numericEditing || modellingEditing ? .disabled : [], state: sketchRotationSnap ? .on : .off) { [weak self] _ in
            guard let self else { return }
            let enabled = !self.sketchRotationSnap
            self.canvas.cancelInput()
            self.session.command("view.sketch_rotation_snap", params: ["enabled": enabled]) { [weak self] result in
                guard let self, case .success = result else { return }
                self.sketchRotationSnap = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.sketchRotationSnap")
                self.rebuildMenus()
            }
        }
        let dragResolution = UIMenu(title: WorkspaceStyle.text("drag_resolution"), children: DragResolution.options.map { step in
            UIAction(title: step == 0 ? WorkspaceStyle.text("drag_continuous") : String(step) + " mm",
                     attributes: numericEditing || modellingEditing ? .disabled : [], state: dragStepMM == step ? .on : .off) { [weak self] _ in
                guard let self, !self.numericEditing, !self.modellingEditing else { return }
                self.canvas.cancelInput()
                self.session.command("view.drag_precision", params: ["step_mm": step]) { [weak self] result in
                    guard let self, case .success = result else { return }
                    self.dragStepMM = step
                    NativeEnvironment.current.preferences?.set(step, forKey: DragResolution.key)
                    self.rebuildMenus()
                }
            }
        })
        let acceptOnTap = UIAction(title: InspectorText.text("apply_on_tap_away"), subtitle: InspectorText.text("apply_on_tap_away_help"),
                                   attributes: modellingEditing ? .disabled : [], state: applySolidOnTapAway ? .on : .off) { [weak self] _ in
            guard let self, !self.modellingEditing else { return }
            self.applySolidOnTapAway.toggle()
            NativeEnvironment.current.preferences?.set(self.applySolidOnTapAway, forKey: "SolidCraft.workspace.applySolidOnTapAway")
            self.rebuildMenus()
        }
        let faceExtrude = UIAction(title: WorkspaceStyle.text("extrude_on_face_selection"), subtitle: WorkspaceStyle.text("extrude_on_face_selection_help"), state: extrudeOnFaceSelection ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.extrudeOnFaceSelection.toggle()
            NativeEnvironment.current.preferences?.set(self.extrudeOnFaceSelection, forKey: "SolidCraft.workspace.extrudeOnFaceSelection")
            self.rebuildMenus()
        }
        let edgeTools = UIAction(title: WorkspaceStyle.text("edge_tools_on_selection"), subtitle: WorkspaceStyle.text("edge_tools_on_selection_help"), state: edgeToolsOnSelection ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.edgeToolsOnSelection.toggle()
            NativeEnvironment.current.preferences?.set(self.edgeToolsOnSelection, forKey: EdgeToolSelection.key)
            if !self.edgeToolsOnSelection, self.edgeSelectorContext != nil {
                self.edgeSelectorContext = nil; self.inspectorOpen = false
                self.rebuildInspector(); self.relayoutPanels()
            }
            self.rebuildMenus()
        }
        let edgeLength = UIAction(title: WorkspaceStyle.text("edge_length_readout"), state: edgeLengthReadout ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.edgeLengthReadout.toggle()
            NativeEnvironment.current.preferences?.set(self.edgeLengthReadout, forKey: EdgeLengthReadout.key)
            self.updateStatus(); self.view.setNeedsLayout(); self.rebuildMenus()
        }
        let edgeDiameter = UIAction(title: WorkspaceStyle.text("edge_diameter_readout"), subtitle: WorkspaceStyle.text("edge_diameter_readout_help"),
            state: edgeDiameterReadout ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.edgeDiameterReadout.toggle()
            NativeEnvironment.current.preferences?.set(self.edgeDiameterReadout, forKey: EdgeLengthReadout.diameterKey)
            self.updateStatus(); self.view.setNeedsLayout(); self.rebuildMenus()
        }
        let sketchExtrude = UIAction(title: WorkspaceStyle.text("extrude_on_sketch_selection"), subtitle: WorkspaceStyle.text("extrude_on_sketch_selection_help"), state: extrudeOnSketchSelection ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.extrudeOnSketchSelection.toggle()
            NativeEnvironment.current.preferences?.set(self.extrudeOnSketchSelection, forKey: "SolidCraft.workspace.extrudeOnSketchSelection")
            self.rebuildMenus()
        }
        let automaticCut = UIAction(title: NativeText.value("ui.ipados.extrude.automatic_subtract"), attributes: modellingEditing ? .disabled : [], state: automaticSubtract ? .on : .off) { [weak self] _ in
            guard let self, !self.modellingEditing else { return }
            let enabled = !self.automaticSubtract
            self.canvas.cancelInput()
            self.session.command("view.automatic_subtract", params: ["enabled": enabled]) { [weak self] result in
                guard let self, case .success = result else { return }
                self.automaticSubtract = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.automaticSubtract")
                self.rebuildMenus()
            }
        }
        let cutterOutline = UIAction(title: WorkspaceStyle.text("extrusion_drag_outline"), subtitle: WorkspaceStyle.text("extrusion_drag_outline_help"),
            attributes: modellingEditing ? .disabled : [], state: extrusionDragOutline ? .on : .off) { [weak self] _ in
            guard let self, !self.modellingEditing else { return }
            let enabled = !self.extrusionDragOutline
            self.canvas.cancelInput()
            self.session.command("view.extrusion_drag_outline", params: ["enabled": enabled]) { [weak self] result in
                guard let self, case .success = result else { return }
                self.extrusionDragOutline = enabled
                NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.extrusionDragOutline")
                self.rebuildMenus()
            }
        }
        let automaticDepth = UIAction(title: WorkspaceStyle.text("automatic_extrude_depth"),
            subtitle: WorkspaceStyle.text("automatic_extrude_depth_help"), attributes: modellingEditing ? .disabled : [],
            state: automaticExtrudeDepth ? .on : .off) { [weak self] _ in
            guard let self, !self.modellingEditing else { return }
            self.automaticExtrudeDepth.toggle()
            NativeEnvironment.current.preferences?.set(self.automaticExtrudeDepth, forKey: ModellingFormPresentation.automaticExtrudeDepthKey)
            self.rebuildMenus()
        }
        // Settings contains ongoing user choices. View controls live in View;
        // legacy presentation fallbacks still load saved values without switches here.
        var preferences: [WorkspaceSettingsCategory: [UIMenuElement]] = [
            .appearance: [UIMenu(title: NativeText.value("ui.ipados.settings.theme"), children: appearances)],
            .workspace: [toolLabels],
            .navigation: [historyGestures, rotationSnap],
            .selection: [UIMenu(title: WorkspaceStyle.text("filter"), children: filters), multiple, bodyMove, connectedEdges, edgeLength, edgeDiameter],
            .modelling: [dragResolution, automaticCut, cutterOutline, automaticDepth, acceptOnTap, faceExtrude, sketchExtrude, edgeTools],
            .sketching: [], .projects: []
        ]
        let popupFirst = NumericEntryPreference.popupFirst(NativeEnvironment.current.preferences?.object(forKey: NumericEntryPreference.key) as? Bool)
        preferences[.workspace, default: []].append(UIAction(title: NumericText.text("popup_first"), subtitle: NumericText.text("popup_first_help"),
                                    state: popupFirst ? .on : .off) { [weak self] _ in
            NativeEnvironment.current.preferences?.set(!popupFirst, forKey: NumericEntryPreference.key)
            self?.rebuildMenus()
        })
        let restoreLastProject = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.projects.restoreLast") as? Bool ?? true
        let showProjectsOnLaunch = ProjectLibrary.showsBrowserOnLaunch()
        preferences[.projects, default: []].append(UIAction(title: ProjectText.text("show_on_launch"), state: showProjectsOnLaunch ? .on : .off) { [weak self] _ in
            NativeEnvironment.current.preferences?.set(!showProjectsOnLaunch, forKey: ProjectLibrary.showBrowserOnLaunchKey)
            self?.rebuildMenus()
        })
        preferences[.projects, default: []].append(UIAction(title: ProjectText.text("restore_last"), state: restoreLastProject ? .on : .off) { [weak self] _ in
            NativeEnvironment.current.preferences?.set(!restoreLastProject, forKey: "SolidCraft.projects.restoreLast")
            self?.rebuildMenus()
        })
        preferences[.sketching, default: []].append(UIAction(title: SketchText.text("reveal_hidden_planes"), subtitle: SketchText.text("reveal_hidden_planes_help"),
                                    state: revealSketchPlanes ? .on : .off) { [weak self] _ in
            guard let self else { return }
            self.revealSketchPlanes.toggle()
            NativeEnvironment.current.preferences?.set(self.revealSketchPlanes, forKey: "SolidCraft.workspace.revealSketchPlanes")
            if self.planeChoosing { self.cancelSketchPlane() }
            self.rebuildMenus()
        })
        preferences[.workspace, default: []].append(UIAction(title: WorkspaceStyle.text("pin_browser"), state: pinnedBrowser ? .on : .off) { [weak self] _ in
            guard let self else { return }; self.canvas.cancelInput(); self.pinnedBrowser.toggle()
            NativeEnvironment.current.preferences?.set(self.pinnedBrowser, forKey: "SolidCraft.workspace.pinnedBrowser")
            self.view.setNeedsLayout(); self.rebuildMenus()
        })
        preferences[.workspace, default: []].append(UIAction(title: BrowserText.text("show_features"), subtitle: BrowserText.text("show_features_help"),
                                    state: featuresInBrowser ? .on : .off) { [weak self] _ in
            guard let self else { return }; self.featuresInBrowser.toggle()
            NativeEnvironment.current.preferences?.set(self.featuresInBrowser, forKey: BrowserFeatureVisibility.key)
            self.updateRows(); self.rebuildMenus()
        })
        do {
            preferences[.sketching, default: []].insert(UIAction(title: SketchText.text("snapping"), attributes: state?.sketch == nil ? .disabled : [], state: sketchInput?.snapping != false ? .on : .off) { [weak self] _ in
                guard let self else { return }; self.run("tool.snapping", params: ["enabled": self.sketchInput?.snapping == false])
            }, at: 0)
            preferences[.sketching, default: []].insert(UIAction(title: SketchText.text("auto_constraints"), attributes: state?.sketch == nil ? .disabled : [], state: sketchInput?.auto_constraints != false ? .on : .off) { [weak self] _ in
                guard let self else { return }; self.run("tool.auto_constraints", params: ["enabled": self.sketchInput?.auto_constraints == false])
            }, at: 1)
            preferences[.sketching, default: []].insert(UIAction(title: SketchText.text("free_dimensions"), subtitle: SketchText.text("free_dimensions_help"),
                                        attributes: numericEditing || modellingEditing ? .disabled : [], state: freeDimensions ? .on : .off) { [weak self] _ in
                guard let self, !self.numericEditing, !self.modellingEditing else { return }
                let enabled = !self.freeDimensions
                self.canvas.cancelInput()
                self.session.command("tool.free_dimensions", params: ["enabled": enabled]) { [weak self] result in
                    guard let self, case .success = result else { return }
                    self.freeDimensions = enabled
                    NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.freeDimensions")
                    self.rebuildMenus()
                }
            }, at: 2)
            preferences[.sketching, default: []].insert(UIAction(title: SketchText.text("repeat_rectangles"), subtitle: SketchText.text("repeat_rectangles_help"),
                                        attributes: numericEditing || modellingEditing ? .disabled : [], state: repeatRectangles ? .on : .off) { [weak self] _ in
                guard let self, !self.numericEditing, !self.modellingEditing else { return }
                let enabled = !self.repeatRectangles
                self.canvas.cancelInput()
                self.session.command("tool.repeat_rectangles", params: ["enabled": enabled]) { [weak self] result in
                    guard let self, case .success = result else { return }
                    self.repeatRectangles = enabled
                    NativeEnvironment.current.preferences?.set(enabled, forKey: "SolidCraft.workspace.repeatRectangles")
                    self.rebuildMenus()
                }
            }, at: 3)
        }
        let sketchTools = [("sketch.point", "draw_point"), ("sketch.line", "line"), ("sketch.rectangle.two_point", "rectangle"), ("sketch.circle.center", "circle"), ("sketch.move", "move"),
                     ("sketch.offset", "offset"), ("sketch.fillet", "fillet"), ("sketch.delete", "delete"), ("sketch.trim", "trim"), ("sketch.extend", "extend")]
        var sketchActions: [UIMenuElement] = sketchTools.compactMap { id, label in
            guard railQuickAccess?.contains(id) != true else { return nil }
            guard let tool = state?.tools.first(where: { $0.id == id }), customizeToolbars || tool.enabled else { return nil }
            if let family = SketchToolFamily.forButton(id) {
                return UIMenu(title: SketchText.text(label), image: WorkspaceIcon.command(id, traits: traitCollection), children: family.tools.map { variant in
                    UIAction(title: sketchToolTitle(variant),
                             image: WorkspaceIcon.command(variant, traits: traitCollection),
                             attributes: tool.enabled ? [] : .disabled,
                             state: state?.active_tool == variant ? .on : .off) { [weak self] _ in self?.setTool(variant) }
                })
            }
            return UIAction(title: SketchText.text(label), image: WorkspaceIcon.command(id, traits: traitCollection),
                            attributes: tool.enabled ? [] : .disabled, state: state?.active_tool == id ? .on : .off) { [weak self] _ in self?.setTool(id) }
        }
        if let sketch = state?.sketch {
            if railQuickAccess?.contains("sketch.project") != true {
                sketchActions.append(UIAction(title: ProjectionText.text("title"), image: WorkspaceIcon.command("sketch.project", traits: traitCollection),
                                              attributes: numericEditing || modellingEditing || sketch.projection_sources?.isEmpty != false ? .disabled : []) { [weak self] _ in
                    self?.showSketchProjection()
                })
            }
            let links = sketch.projection_links ?? []
            if !links.isEmpty {
                sketchActions.append(UIMenu(title: ProjectionText.text("break_link"), children: links.map { link in
                    UIAction(title: link.label + " · " + link.id) { [weak self] _ in
                        self?.run("sketch.break_link", params: ["link": link.id])
                    }
                }))
            }
        }
        if let add = railQuickAccess?.addMenu(ids: sketchTools.map(\.0) + ["sketch.project"]) { sketchActions.append(add) }
        sketchToolsButton.menu = UIMenu(children: sketchActions)
        sketchToolsButton.showsMenuAsPrimaryAction = true
        // The menu launcher stays neutral; individual sketch tools show selection.
        constraintsButton.active(state?.active_tool.hasPrefix("sketch.constraint.") == true)
        settingsSections = WorkspaceSettingsCategory.allCases.map {
            WorkspaceSettingsSection(category: $0, items: preferences[$0] ?? [])
        }
        settingsPopover?.render(settingsSections)
        settingsButton.menu = nil
        settingsButton.showsMenuAsPrimaryAction = false
        let commands: [UIMenuElement] = [
            UIAction(title: WorkspaceStyle.text("clear")) { [weak self] _ in self?.run("select.clear") },
            UIMenu(title: ModellingText.text("parameters"), children: modelActions { $0.hasPrefix("parameters.") }),
            UIMenu(title: ProjectText.text("title"), children: projectMenuActions())
        ]
        let groupedCommands = Set(tools.map(\.id) + (state?.assembly?.tools ?? []).map(\.id) + sketchTools.map(\.0) + ["sketch.project"])
        toolsMoreButton.menu = UIMenu(children: (customizeToolbars ? [railQuickAccess?.overflowMenu(excluding: groupedCommands)].compactMap { $0 } : []) + commands)
        toolsMoreButton.showsMenuAsPrimaryAction = true
        rebuildNavigationMore()
        navigationMoreButton.availability(enabled: settingsButton.isEnabled)
    }

    private func showDimensions() {
        guard active, !numericEditing, !modellingEditing, pending.isEmpty,
              presentedViewController == nil, let context = state, let sketch = context.sketch,
              let choices = sketch.eligible_dimensions, !choices.isEmpty else { return }
        canvas.cancelInput(); view.endEditing(true)
        let picker = WorkspaceSketchPicker(kind: .dimensions, choices: choices)
        picker.overrideUserInterfaceStyle = workspaceInterfaceStyle
        picker.onChoose = { [weak self] type in
            guard let self, self.active, !self.numericEditing, !self.modellingEditing, self.pending.isEmpty,
                  self.state?.document_id == context.document_id,
                  self.state?.geometry_revision == context.geometry_revision,
                  self.state?.sketch?.id == sketch.id, self.state?.selection == context.selection,
                  self.state?.sketch?.eligible_dimensions?.contains(type) == true else { return }
            self.beginNumeric(dimension: type, source: self.dimensionsButton.window == nil ? self.navigationMoreButton : self.dimensionsButton)
        }
        if let popover = picker.popoverPresentationController {
            let source = dimensionsButton.window == nil ? navigationMoreButton : dimensionsButton
            popover.sourceView = source; popover.sourceRect = source.popoverAnchorRect
            popover.permittedArrowDirections = [.up, .down]; popover.delegate = self
        }
        present(picker, animated: true)
    }

    private static let constraintChoices = ["horizontal", "vertical", "parallel", "perpendicular", "coincident", "tangent", "equal", "concentric", "midpoint", "fix"]

    private func showConstraints() {
        guard active, !numericEditing, !modellingEditing, pending.isEmpty,
              presentedViewController == nil, let context = state, context.sketch != nil else { return }
        canvas.cancelInput(); view.endEditing(true)
        // Native UIButton menu previews can raise the software keyboard on iPad.
        // Ordinary icon buttons in a popover preserve the text-free path.
        let picker = WorkspaceSketchPicker(kind: .constraints, choices: Self.constraintChoices)
        picker.overrideUserInterfaceStyle = workspaceInterfaceStyle
        var actions: [String: () -> Void] = [:]
        for key in Self.constraintChoices {
            let apply = { [weak self] in
                guard let self, self.active, !self.numericEditing, !self.modellingEditing, self.pending.isEmpty,
                      self.state?.document_id == context.document_id,
                      self.state?.geometry_revision == context.geometry_revision,
                      self.state?.sketch?.id == context.sketch?.id, self.state?.selection == context.selection,
                      self.state?.sketch != nil else { return }
                self.run("tool.constraint", params: ["constraint": key])
            }
            actions[key] = apply
        }
        picker.onChoose = { key in actions[key]?() }
        if let popover = picker.popoverPresentationController {
            let source = constraintsButton.window == nil ? navigationMoreButton : constraintsButton
            popover.sourceView = source; popover.sourceRect = source.popoverAnchorRect
            popover.permittedArrowDirections = [.up, .down]; popover.delegate = self
        }
        present(picker, animated: true)
    }
    private var workspaceInterfaceStyle: UIUserInterfaceStyle {
        appearance == 1 ? .light : (appearance == 2 ? .dark : .unspecified)
    }
    private var handleButtonStyle: UIUserInterfaceStyle {
        handleButtonsFollowAppearance ? .unspecified : .light
    }
    private func applyAppearance() {
        overrideUserInterfaceStyle = workspaceInterfaceStyle
        // UIKit presents popovers/sheets beside the root view hierarchy. Give
        // their presentation environment the saved preference, including System.
        viewIfLoaded?.window?.overrideUserInterfaceStyle = workspaceInterfaceStyle
        modelValueButton.overrideUserInterfaceStyle = handleButtonStyle
        moveCopyButton.overrideUserInterfaceStyle = handleButtonStyle
        modellingInspector?.resultButton?.overrideUserInterfaceStyle = handleButtonStyle
        presentedViewController?.overrideUserInterfaceStyle = workspaceInterfaceStyle
        if let navigation = settingsPopover?.navigationController {
            navigation.viewControllers.forEach { $0.overrideUserInterfaceStyle = workspaceInterfaceStyle }
            navigation.popoverPresentationController?.backgroundColor = WorkspaceStyle.background
        }
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyAppearance()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showStartupProjectsIfReady()
    }

    private func updateCanvasAppearance() {
        guard canvas.traitCollection.userInterfaceStyle == .dark else {
            session.command("view.background", params: ["color": NSNull(), "constrained_green": constrainedGreen])
            return
        }
        func components(_ color: UIColor) -> ([CGFloat], CGFloat)? {
            let resolved = color.resolvedColor(with: canvas.traitCollection)
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
                  [red, green, blue, alpha].allSatisfy({ $0.isFinite }) else { return nil }
            return ([red, green, blue], min(1, max(0, alpha)))
        }
        func rgb(_ values: [CGFloat]) -> [Int] { values.map { Int((min(1, max(0, $0)) * 255).rounded()) } }
        guard let (surface, _) = components(WorkspaceStyle.surface),
              let (sketch, _) = components(WorkspaceStyle.darkSketchLine),
              let (separator, alpha) = components(WorkspaceStyle.separator) else { return }
        // Composite the semantic separator over the canvas; minor lines are subtler.
        let grid = [CGFloat(0.5), 1].map { strength in
            rgb(zip(surface, separator).map { background, line in background + (line - background) * alpha * strength })
        }
        session.command("view.background", params: ["color": rgb(surface), "grid": grid, "sketch": rgb(sketch), "constrained_green": constrainedGreen])
    }

    private func updateStatus() {
        status.diagnostic(nil)
        status.onActivate = nil; status.accessibilityHint = nil
        if let failure { status.textColor = WorkspaceStyle.error; status.text = failure; return }
        status.textColor = WorkspaceStyle.secondary
        if planeChoosing { status.text = SketchText.text("tap_plane"); return }
        if modellingEditing {
            if previewStale { status.text = ModellingText.text("preview_stale"); return }
            if let form = modellingInspector, form.extrusionBar != nil && form.selectionField == nil {
                status.text = canvas.displayingPreview ? WorkspaceStyle.text("preview_ready") : NativeText.value("ui.ipados.extrude.enter_distance")
                return
            }
            if draftAppliesOnTapAway && modellingInspector?.selectionField == nil {
                status.text = InspectorText.text("apply_on_tap_away_help")
                return
            }
            status.text = ModellingText.text("draft_hint") + "\n" + (cancelToolsOnDismiss ? WorkspaceStyle.text("tool_dismiss_hint") : ModellingText.text("navigation_hint"))
            return
        }
        if state?.sketch == nil, let model = state?.modelling,
           let feature = model.firstAttentionFeature, let severity = feature.diagnosticSeverity {
            status.diagnostic(severity)
            let count = model.attentionFeatures.count - 1
            let title = count == 0 ? FeatureDiagnosticStyle.title(feature) : HistoryText.text("feature_diagnostics_more")
                .replacingOccurrences(of: "{severity}", with: FeatureDiagnosticStyle.label(severity))
                .replacingOccurrences(of: "{count}", with: NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal))
                .replacingOccurrences(of: "{feature}", with: feature.name)
            status.text = title + "\n" + HistoryText.text("show_diagnostic")
            status.accessibilityHint = HistoryText.text("show_diagnostic")
            status.onActivate = { [weak self] in self?.showFeatureDiagnostics(feature.id) }
            return
        }
        if !lastOperationFeedback.isEmpty {
            status.text = lastOperationFeedback.map(ModellingText.label).joined(separator: "\n")
            return
        }
        if let assembly = state?.assembly, state?.sketch == nil, !assembly.diagnostics.isEmpty, !compactChrome || diagnostics {
            status.text = assembly.diagnostics.prefix(2).map(ModellingText.label).joined(separator: "\n")
            return
        }
        if !pending.isEmpty { status.text = pending; return }
        if state?.sketch == nil,
           let length = EdgeLengthReadout.text(lengthMM: state?.selection_edge_length_mm, radiusMM: state?.selection_edge_radius_mm,
                                              enabled: edgeLengthReadout, template: WorkspaceStyle.text("edge_length"),
                                              radiusTemplate: WorkspaceStyle.text("edge_radius"), diameterTemplate: WorkspaceStyle.text("edge_diameter"),
                                              showDiameter: edgeDiameterReadout) {
            status.text = length
            return
        }
        if let sketch = state?.sketch {
            let prompt: String
            if let tool = sketchInput?.tool, tool.hasPrefix("sketch.constraint."), let key = tool.split(separator: ".").last {
                let hint = key == "horizontal" || key == "vertical" || key == "fix" ? "constraint_pick_one" : (state?.selection.isEmpty == false ? "constraint_pick_second" : "constraint_pick_pair")
                prompt = SketchText.text(String(key)) + ": " + SketchText.text(hint)
            } else { prompt = sketchInput.map { SketchText.text($0.prompt) } ?? SketchText.text("select_hint") }
            let snap = sketchInput?.snap.map { SketchText.text($0.persistent ? "persistent_snap" : "temporary_snap") + ": " + SketchText.text($0.kind) } ?? ""
            var measurement = ""
            if let input = sketchInput, let feedback = input.feedback {
                let formatter = NumberFormatter(); formatter.locale = .current; formatter.numberStyle = .decimal; formatter.maximumFractionDigits = 3
                let number: (Double) -> String = { formatter.string(from: NSNumber(value: $0)) ?? String($0) }
                if Self.rectangleTools.contains(input.tool ?? "") { measurement = number(feedback.width) + " × " + number(feedback.height) + " mm" }
                else if input.tool == "sketch.circle.center" { measurement = SketchText.text("radius") + " " + number(feedback.radius) + " mm" }
                else if input.tool == "sketch.circle.two_point" { measurement = SketchText.text("diameter") + " " + number(feedback.radius) + " mm" }
                else if input.tool == "sketch.line" { measurement = number(feedback.radius) + " mm" }
            }
            if compactChrome && !diagnostics {
                let active = state?.active_tool == "select" ? WorkspaceStyle.text("select") : prompt
                status.text = sketchSolverText(sketch) + "\n" + [active, measurement, snap].filter { !$0.isEmpty }.joined(separator: " · ")
            } else { status.text = sketch.name + " · " + sketchSolverText(sketch) + "\n" + [prompt, measurement, snap].filter { !$0.isEmpty }.joined(separator: " · ") }
            return
        }
        if compactChrome && !diagnostics {
            let selection = state?.selection ?? []
            let mode = numericEditing ? WorkspaceStyle.text("editing") :
                (selection.contains(where: { $0.type == "occurrence" }) || state?.assembly?.active_path.isEmpty == false ? AssemblyText.text("tools") : ModellingText.text("tools"))
            let selected = selection.isEmpty ? NativeText.value("ui.ipados.no_selection") :
                String.localizedStringWithFormat(WorkspaceStyle.text("selection_count"), selection.count)
            status.text = mode + " · " + selected
            return
        }
        let summary = state?.selection.isEmpty == false ? state?.selection.prefix(2).map(\.readout).joined(separator: ", ") : NativeText.value("ui.ipados.no_selection")
        status.text = WorkspaceStyle.text(numericEditing ? "editing" : (state?.active_tool == "post_radius" ? "radius_hint" : "select_hint")) + "\n" + (summary ?? "")
    }
    private func showFailure(_ error: BridgeError) {
        featureHistory.cancelPlayback()
        failure = error.message; pending = ""
        if state == nil { browserMessage.text = error.message + "\n" + WorkspaceStyle.text("retry") }
        updateStatus(); updateAvailability()
        UIAccessibility.post(notification: .announcement, argument: error.message)
    }
    @objc private func retryBrowser() { session.refreshWorkspace() }

    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelKey))
        escape.wantsPriorityOverSystemBehavior = browserSearchOpen && browserOpen
        var commands = [escape]
        if WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: textEntryActive, numericEditActive: numericEditing || modellingEditing) {
            if state?.can_undo == true { commands.append(UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoKey))) }
            if state?.can_redo == true { commands.append(UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoKey))) }
        }
        return commands
    }
    @objc private func undoKey() { run("edit.undo") }
    @objc private func redoKey() { run("edit.redo") }
    @objc private func cancelKey() {
        if browserSearchOpen && browserOpen { dismissBrowserSearch() }
        else if modellingEditing { cancelModelling() }
        else if transformDraft != nil { cancelTransform() }
        else if numericEditing { cancelNumeric() }
        else if planeDraft != nil || planeChoosing { cancelSketchPlane() }
        else if state?.sketch != nil { run("tool.cancel") }
        else { canvas.cancelInput(); closePanels() }
    }

    @objc private func keyboardChanged(_ notification: Notification) {
        if inlineNumericEditor?.editor.panelKeypadVisible == true || modelValueEditor?.editor.panelKeypadVisible == true {
            keyboardTop = nil
        } else if notification.name == UIResponder.keyboardWillHideNotification { keyboardTop = nil }
        else if let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                let window = view.window {
            let local = view.convert(window.convert(frame, from: nil), from: window)
            keyboardTop = local.intersects(view.bounds) ? local.minY : nil
        }
        view.setNeedsLayout(); view.layoutIfNeeded(); revealField(); updateAvailability()
    }
    private func revealField() {
        guard inlineNumericEditor == nil else { return }
        guard let field = editor?.field ?? transformEditors.first(where: { $0.editor.field.isFirstResponder })?.editor.field ?? modellingInspector?.focusedField else { return }
        inspectorScroll.scrollRectToVisible(field.convert(field.bounds, to: inspectorScroll).insetBy(dx: 0, dy: -16), animated: false)
    }

    private var compactPanelBlocksCanvas: Bool {
        sketchInput?.projection == nil && (browserOpen || inspectorOpen && modellingInspector?.operation != "solid.move")
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        workspace.frame = view.bounds
        let safe = workspace.convert(view.safeAreaLayoutGuide.layoutFrame, from: view)
        let keyboardY = keyboardTop.map { workspace.convert(CGPoint(x: 0, y: $0), from: view).y } ?? workspace.bounds.maxY
        let viewport = CGRect(x: 0, y: 0, width: workspace.bounds.width, height: max(0, min(workspace.bounds.maxY, keyboardY)))
        let chrome = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: viewport, useBottomSafeArea: useBottomSafeArea)
        let largeText = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let compactWidth = chrome.width < (largeText ? 1120 : 1000)
        let titleHeight = ceil(titleLabel.font.lineHeight) + 2
        let subtitleHeight = 2 * ceil(subtitle.font.lineHeight) + 2
        let actionsHeight = max(44, ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 20)
        let compactHeadingHeight = max(52, titleHeight + ceil(subtitle.font.lineHeight) + 8)
        let completionHeight = finishSketchButton.isHidden ? 0 : actionsHeight + 8
        let headingHeight = compactChrome ? compactHeadingHeight + completionHeight :
            (compactWidth ? titleHeight + subtitleHeight + actionsHeight + 12 : max(titleHeight + subtitleHeight + 8, actionsHeight + 8))
        let inspectorHeight: CGFloat = largeText ? 760 : (numericEditing ? 500 :
            (modellingEditing ? (modellingInspector?.compact == true ? 620 : min(640, 240 + CGFloat(modellingInspector?.fields.count ?? 4) * 84)) : 640))
        let inspectorWidth: CGFloat = largeText || modellingInspector?.compact == true && modellingInspector?.minimal != true ? 380 : 320
        func resolve(railHeight: CGFloat, navHeight: CGFloat) -> WorkspaceLayout {
            WorkspaceLayout.resolve(size: chrome.size, browser: browserOpen, inspector: inspectorOpen,
                                               railRight: railRight, largeText: largeText,
                                               minimumHeaderHeight: headingHeight, minimumStatusHeight: 2 * ceil(status.font.lineHeight) + 8,
                                               compactChrome: compactChrome, pinnedBrowser: pinnedBrowser, railContentHeight: railHeight,
                                               inspectorContentHeight: inspectorHeight, navigationContentHeight: navHeight, leftBrowser: leftBrowser,
                                               historyExpanded: historyExpanded,
                                               inspectorPreferredWidth: inspectorWidth,
                                               historyToggleWidth: featureHistory.preferredToggleWidth,
                                               viewButtonSize: viewButton.intrinsicContentSize,
                                               toolLabels: showToolLabels)
                .placed(in: chrome, viewport: viewport)
        }
        let available = resolve(railHeight: chrome.height, navHeight: chrome.height)
        func inspectorFittingHeight(width: CGFloat) -> CGFloat {
            let visible = properties.arrangedSubviews.filter { !$0.isHidden }
            let measured = visible.reduce(CGFloat(0)) { height, child in
                height + child.systemLayoutSizeFitting(CGSize(width: max(0, width - 32), height: 0),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            } + CGFloat(max(0, visible.count - 1)) * properties.spacing + 32
            return inspectorPanel.fittingHeight(contentHeight: measured, width: width)
        }
        func contentHeight(_ stack: UIStackView, width: CGFloat) -> CGFloat {
            if let tools = stack as? WorkspaceToolStack { return tools.fittingContentHeight(width: width) }
            // The stack is constrained to the scroll view's previous frame.
            // Measure visible controls independently to avoid feeding that old
            // height (or pending hidden constraints) into the next rail frame.
            let visible = stack.arrangedSubviews.filter { !$0.isHidden }
            return visible.reduce(CGFloat(0)) {
                $0 + max(WorkspaceStyle.touch, $1.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            } + CGFloat(max(0, visible.count - 1)) * stack.spacing
        }
        var resolved = resolve(railHeight: contentHeight(rail, width: available.rail.width),
                               navHeight: contentHeight(navigationActions, width: available.navigation.width))
        if canvas.frame != resolved.canvas {
            canvas.cancelInput(); modelValue = nil; modelValueButton.isHidden = true
            moveHandlePlacement = nil; moveCopyButton.isHidden = true
            sketchInput = nil; endpointActions.isHidden = true
        }
        top.frame = resolved.topBar; status.frame = resolved.status; canvas.frame = resolved.canvas
        railScroll.frame = resolved.rail
        let contextualRail = modellingInspector?.extrusionBar
        extrusionRailScroll.isHidden = contextualRail == nil
        railScroll.isHidden = contextualRail != nil
        if let contextualRail {
            let controls = contextualRail.arrangedSubviews.filter { !$0.isHidden }
            let idealWidth = controls.map { $0.intrinsicContentSize.width }.max() ?? 0
            let width = max(44, min(180, chrome.width * 0.4, ceil(idealWidth)))
            let railLayout = resolve(railHeight: contentHeight(contextualRail, width: width), navHeight: available.navigation.height)
            var frame = railLayout.rail
            frame.size.width = width
            extrusionRailScroll.frame = frame
        }
        featureHistory.frame = resolved.featureHistory
        let compact = resolved.compact
        if resolved.floating {
            let statusSize = status.sizeThatFits(resolved.status.size)
            status.frame.size.width = min(resolved.status.width, statusSize.width)
            let titleWidth = max(0, top.bounds.width - 64)
            titleLabel.frame = CGRect(x: 12, y: 5, width: titleWidth, height: titleHeight)
            subtitle.frame = CGRect(x: 12, y: titleHeight + 5, width: titleWidth, height: ceil(subtitle.font.lineHeight) + 2)
            documentActionsButton.frame = CGRect(x: max(0, top.bounds.width - 48), y: 4, width: min(44, top.bounds.width), height: max(0, compactHeadingHeight - 8))
            finishSketchButton.frame = CGRect(x: 8, y: compactHeadingHeight, width: max(0, top.bounds.width - 16),
                height: max(0, top.bounds.height - compactHeadingHeight - 8))
            browserButton.frame = resolved.browserAccess
            navigationScroll.frame = resolved.navigation
            viewButton.frame = resolved.viewAccess
            settingsButton.frame = resolved.settingsAccess
            historyActions.frame = resolved.history
        } else {
            let titleWidth = compact ? top.bounds.width - 24 : max(140, top.bounds.width - min(520, topActions.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width) - 36)
            titleLabel.frame = CGRect(x: 12, y: 4, width: max(0, titleWidth), height: titleHeight)
            subtitle.frame = CGRect(x: 12, y: titleHeight + 4, width: max(0, titleWidth), height: subtitleHeight)
            let controlsY = titleHeight + subtitleHeight + 8
            topScroll.frame = compact ? CGRect(x: 8, y: controlsY, width: max(0, top.bounds.width - 16), height: max(44, top.bounds.height - controlsY)) : CGRect(x: titleWidth + 24, y: 4, width: max(0, top.bounds.width - titleWidth - 32), height: max(44, top.bounds.height - 8))
        }
        if resetChromeOffsets {
            // Reparenting changes scroll content dimensions. Settle the offsets
            // before converting the Properties icon into workspace coordinates.
            [topScroll, railScroll, navigationScroll].forEach { $0.setContentOffset(.zero, animated: false) }
            resetChromeOffsets = false
        }
        var inspectorPopup: InspectorPopoverLayout?
        if compactToolControls, resolved.inspector != nil {
            navigationScroll.layoutIfNeeded(); navigationActions.layoutIfNeeded()
            let iconInScroll = inspectorButton.convert(inspectorButton.popoverAnchorRect, to: navigationScroll)
            if inspectorPanel.isHidden || !navigationScroll.bounds.contains(iconInScroll) {
                navigationScroll.scrollRectToVisible(iconInScroll, animated: false)
                navigationScroll.layoutIfNeeded()
            }
            let source = inspectorButton.convert(inspectorButton.popoverAnchorRect, to: workspace)
            // The old panel reserves space for both rails. A popup can use all
            // the room beside its icon, including in a narrow labelled window.
            if let room = InspectorPopoverLayout.resolve(container: chrome, source: source,
                preferredSize: CGSize(width: inspectorWidth, height: max(44, chrome.height))) {
                inspectorPopup = InspectorPopoverLayout.resolve(container: chrome, source: source,
                    preferredSize: CGSize(width: inspectorWidth, height: inspectorFittingHeight(width: room.frame.width)))
            }
            resolved.inspector = inspectorPopup?.frame
        }
        inspectorPointer.update(inspectorPopup)
        layout = resolved
        browserPanel.isHidden = resolved.browser == nil
        if resolved.browser == nil { browserSearchField.resignFirstResponder() }
        inspectorPanel.isHidden = resolved.inspector == nil
        if let frame = resolved.browser { browserPanel.frame = frame }
        if let frame = resolved.inspector { inspectorPanel.frame = frame }
        scrim.frame = CGRect(x: 0, y: resolved.rail.minY, width: workspace.bounds.width, height: resolved.canvas.height)
        scrim.isHidden = !compact || !compactPanelBlocksCanvas || resolved.browser == nil && resolved.inspector == nil
        browserPanel.layoutIfNeeded(); inspectorPanel.layoutIfNeeded()
        let browserBounds = browserPanel.content.bounds
        let searchHeight = browserSearchOpen ? min(browserBounds.height, browserSearchBar.systemLayoutSizeFitting(
            CGSize(width: max(0, browserBounds.width - 24), height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height + 12) : 0
        browserSearchBar.frame = CGRect(x: 12, y: 0, width: max(0, browserBounds.width - 24), height: max(0, searchHeight - 12))
        table.frame = CGRect(x: 0, y: searchHeight, width: browserBounds.width, height: max(0, browserBounds.height - searchHeight))
        inspectorScroll.frame = inspectorPanel.content.bounds
        browserPanel.accessibilityViewIsModal = compact && browserOpen
        inspectorPanel.accessibilityViewIsModal = compactPanelBlocksCanvas && compact && inspectorOpen
        let modelControls: [UIView] = [modellingInspector?.resultButton, modelValueButton, moveCopyButton, endpointActions].compactMap { $0 }
        workspace.accessibilityElements = resolved.floating ? [top, browserButton, contextualRail == nil ? railScroll : extrusionRailScroll, browserPanel, navigationScroll, inspectorPanel] + modelControls + [canvas, historyActions, settingsButton, featureHistory, status] : [top, railScroll, browserPanel] + modelControls + [canvas, inspectorPanel, featureHistory, status]
        updateAvailability()
        canvas.updateDrawableSize()
    }
    func activate() { loadViewIfNeeded(); active = true; session.activate(); updateSurface() }
    func suspend() {
        guard active else { return }
        railQuickAccess?.cancelDrag(); navigationQuickAccess?.cancelDrag()
        viewControlsPopover?.dismiss(animated: false); viewControlsPopover = nil
        historyActivation = nil
        featureHistory.cancelScrub()
        featureHistory.cancelPlayback()
        edgeSelectorContext = nil
        active = false
#if DEBUG
        groupedInspectorFrameReady = false
#endif
        // Suspension synchronously invalidates the Rust token. Drop local draft
        // ownership now and ignore queued callbacks, including a pending Begin.
        numericGeneration &+= 1
        planeGeneration &+= 1; planeDraft = nil; planeConfirming = false; planeChoosing = false
        clearModelling()
        clearTransform()
        numericToken = nil; numericContext = nil; numericStarting = false
        clearNumericEditor()
        rebuildInspector(); updateAvailability()
        if sketchInput?.projection != nil { projectionAction("cancel") }
        canvas.cancelInput(); session.suspend()
    }
    func shutdown() {
        modellingAutomaticPreview.cancel()
        historyActivation = nil
        featureHistory.cancelScrub()
        featureHistory.cancelPlayback()
        generation &+= 1; numericGeneration &+= 1; active = false
        canvas.cancelInput(); session.stop()
    }
    private func updateSurface() {
        guard active, let layer = canvas.metalLayer, let size = canvas.pixelSize else { return }
        session.present(layer: layer, width: size.width, height: size.height, scale: Double(canvas.contentScaleFactor))
    }
}

#if DEBUG
/// Opt-in device evidence driver. It uses the ordinary controller forms and their
/// Preview/Apply/Cancel callbacks. It never synthesizes a hardware Pencil event.
private extension FoundationController {
    func checkBodyMoveOnDevice(rotate: Bool) {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let run = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--body-move-run=") } ?? ""
        let original = "Move block"
        let size: [Double] = [rotate ? 32 : 20, 20, 20]
        var orbitMeasurements: NativeSession.MoveOrbitMeasurements?
        var endOnFrames: [String: [String: [Double]]] = [:]
        var captures: [String] = []
        var finished = false
        var translation = ""
        var planeOffsets: [String: String] = [:]
        var draggedAngles: [String: Double] = [:]
        var firstTurn: PresentationJSON?
        var stage = "setup"
        func finish(_ problem: String? = nil) {
            guard !finished else { return }
            finished = true
            var report: [String: Any] = ["passed": problem == nil, "failure": problem ?? "", "stage": stage, "run_id": run,
                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "",
                "translation_x": translation, "dragged_angles_deg": draggedAngles, "screenshots": captures, "library_project_untouched": session.currentProject == nil]
            if !planeOffsets.isEmpty { report["xy_drag_mm"] = planeOffsets }
            if let orbitMeasurements {
                report["orbit_max_grip_error_points"] = orbitMeasurements.rotationProjectionError
                report["orbit_max_axis_radius_change_points"] = orbitMeasurements.axisRadiusChange
                report["underside_min_axis_spacing_points"] = orbitMeasurements.undersideMinTipSpacing
            }
            if !endOnFrames.isEmpty { report["end_on_capture_pixels"] = endOnFrames }
            do { try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
                .write(to: directory.appendingPathComponent("body-move-check.json"), options: .atomic) }
            catch { NSLog("Body move report failed: %@", String(describing: error)) }
            NSLog("Body move check %@", String(describing: report))
        }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            guard let png = image.pngData() else { finish("PNG encoding failed"); return }
            let file = "body-move-" + name + ".png"
            do { try png.write(to: directory.appendingPathComponent(file), options: .atomic); captures.append(file) }
            catch { finish(error.localizedDescription) }
        }
        func wait(_ label: String, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard !finished else { return }
            stage = label
            if ready() { next() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(label, until: ready, then: next) } }
        }
        func control(_ id: String, in root: UIView) -> UIControl? {
            if root.accessibilityIdentifier == id { return root as? UIControl }
            return root.subviews.lazy.compactMap { control(id, in: $0) }.first
        }
        func hittable(_ button: UIControl) -> Bool {
            guard button.isEnabled, let window = button.window else { return false }
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            return window.hitTest(point, with: nil)?.isDescendant(of: button) == true
        }
        func bodyNames() -> [String] { state?.rows.filter { $0.kind == "body" }.compactMap { $0.entity?.name } ?? [] }
        func enterValue() {
            let parameter = rotate ? "angle" : "translate_x"
            let value = rotate ? -35.0 : -12.0
            let units = rotate ? "deg" : "mm"
            capture(rotate ? "rotation" : "copy")
            modelValueButton.sendActions(for: .touchUpInside)
            wait("Handle numeric editor", until: { self.modelValueEditor?.editor.field.isFirstResponder == true }) {
                guard let popup = self.modelValueEditor, popup.parameter == parameter,
                      let apply = control("workspace-expression-apply", in: popup.view) else { finish("Missing numeric editor for " + parameter); return }
                popup.editor.field.text = "\(Int(value)) \(units)"
                popup.editor.field.sendActions(for: .editingChanged)
                wait("Signed numeric preview", until: {
                    self.modelValue?.parameter == parameter && self.modelValue?.units == units && self.modelValue?.value == value && !popup.editor.busy
                        && (!rotate || self.modellingInspector?.params["rotation_steps"] == firstTurn)
                }) {
                    capture(rotate ? "angle" : "distance")
                    apply.sendActions(for: .touchUpInside)
                    wait("Apply copied body", until: { !self.modellingEditing && bodyNames().count == 2 && bodyNames().contains(original) &&
                        self.state?.modelling?.timeline.count == 2 && !self.canvas.displayingPreview && self.presentedViewController == nil }) {
                        capture("applied")
                        self.undoButton.sendActions(for: .touchUpInside)
                        wait("Undo copied body", until: { bodyNames() == [original] && self.state?.modelling?.timeline.count == 1 }) { finish() }
                    }
                }
            }
        }
        func dragRotation(_ axis: String, form: ModellingInspector, then next: @escaping () -> Void) {
            let offsets = form.params
            session.developmentGesture(.dragRotate(axis), source: .pencil) { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("Rotation grip " + axis, until: {
                    guard let angle = self.modelValue, angle.parameter == "angle", angle.units == "deg", abs(angle.value - 20) < 0.01,
                          form.params["rotation_axis"] == .string(axis), form.params["copy"] == .bool(true),
                          ["translate_x", "translate_y", "translate_z"].allSatisfy({ form.params[$0] == offsets[$0] }),
                          form.handleEntryEnabled, !self.session.toolActivityInFlight,
                          self.canvas.displayingPreview && hittable(self.modelValueButton) else { return false }
                    if axis == "z" {
                        guard case .array(let turns) = form.params["rotation_steps"], turns.count == 1,
                              case .object(let turn) = turns[0], turn["axis"] == .string("x"), turn["angle"] == offsets["angle"] else { return false }
                        firstTurn = .array(turns)
                    }
                    draggedAngles[axis] = angle.value
                    return true
                }, then: next)
            }
        }
        func dragAxis(_ form: ModellingInspector) {
            let y = form.params["translate_y"], z = form.params["translate_z"]
            session.developmentGesture(.dragMoveX, source: .finger) { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("X handle distance", until: {
                    guard self.modelValue?.parameter == "translate_x", case .string(let x) = form.params["translate_x"],
                          form.params["translate_y"] == y, form.params["translate_z"] == z else { return false }
                    translation = x
                    return self.canvas.displayingPreview && hittable(self.modelValueButton)
                }) {
                    if rotate {
                        dragRotation("x", form: form) { dragRotation("z", form: form) { enterValue() } }
                    }
                    else { enterValue() }
                }
            }
        }
        func dragPlane(_ form: ModellingInspector) {
            guard rotate else { dragAxis(form); return }
            let before = form.params
            session.developmentGesture(.dragMoveXY, source: .finger) { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("XY plane drag", until: {
                    guard case .string(let x0) = before["translate_x"], case .string(let y0) = before["translate_y"],
                          case .string(let z0) = before["translate_z"], case .string(let x) = form.params["translate_x"],
                          case .string(let y) = form.params["translate_y"], case .string(let z) = form.params["translate_z"],
                          x != x0, y != y0, z == z0,
                          form.params["copy"] == .bool(true), form.handleEntryEnabled, self.canvas.displayingPreview,
                          !self.session.toolActivityInFlight else { return false }
                    planeOffsets = ["x_before": x0, "x_after": x, "y_before": y0, "y_after": y, "z_before": z0, "z_after": z]
                    return true
                }) { capture("plane"); dragAxis(form) }
            }
        }
        func dragCenter(_ form: ModellingInspector) {
            let axes = ["translate_x", "translate_y", "translate_z"]
            let before = form.params
            session.developmentGesture(.dragMoveCenter, source: .pencil) { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("Free Pencil drag", until: {
                    axes.filter { form.params[$0] != before[$0] }.count >= 2 && form.handleEntryEnabled &&
                        self.canvas.displayingPreview && self.modelValueButton.isHidden && !self.session.toolActivityInFlight
                }) { dragPlane(form) }
            }
        }
        func restoreIsometric(_ next: @escaping () -> Void) {
            let epoch = canvas.cameraEpoch
            session.command("view.isometric") { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("Restored isometric", until: { self.canvas.cameraEpoch != epoch &&
                    self.viewPresentation?.camera.standardView == "isometric" && hittable(self.moveCopyButton) }, then: next)
            }
        }
        func endOnOrbit(_ start: CGPoint, then next: @escaping () -> Void) {
            stage = "Presented end-on orbit"
            let prefix = "--move-orbit-poses="
            let poses: [[Double]]
            if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) {
                guard let requested = try? JSONDecoder().decode([[Double]].self, from: Data(arg.dropFirst(prefix.count).utf8)),
                      (1...64).contains(requested.count),
                      requested.allSatisfy({ $0.count == 2 && abs($0[0]) <= 360 && abs($0[1]) <= 89 }) else {
                    finish("Invalid device orbit sample list"); return
                }
                poses = requested
            } else {
                poses = [9.0, 4, 0, -4, -9].map { [-90, $0] }
            }
            session.developmentOrbitContact(.began, at: start) { result in
                switch result {
                case .failure(let error): finish(error.description)
                case .success(let initial):
                    func move(_ index: Int) {
                        let pose = poses[min(index, poses.count - 1)]
                        let yaw = pose[0] * .pi / 180, pitch = pose[1] * .pi / 180
                        let point = CGPoint(x: start.x + (yaw - initial.yaw) / 0.008,
                                            y: start.y + (pitch - initial.pitch) / 0.008)
                        let ended = index == poses.count
                        self.session.developmentOrbitContact(ended ? .ended : .moved, at: point) { result in
                            switch result {
                            case .failure(let error): finish(error.description)
                            case .success(let frame):
                                guard abs(atan2(sin(frame.yaw - yaw), cos(frame.yaw - yaw))) < 0.002, abs(frame.pitch - pitch) < 0.002 else {
                                    finish("Finger missed the requested end-on view"); return
                                }
                                if ended { restoreIsometric(next); return }
                                let name = "end-on-" + String(index)
                                let surface: UIView = self.view.window ?? self.view
                                let scale = UIGraphicsImageRendererFormat.default().scale
                                var pixels: [String: [Double]] = ["scale": [scale], "view_degrees": pose]
                                for key in ["center", "x", "y", "z", "rotate_x", "rotate_y", "rotate_z"] {
                                    guard let p = frame.handles[key], p.count == 2 else {
                                        if key.hasPrefix("rotate_") { continue }
                                        finish("Missing " + key); return
                                    }
                                    let q = self.canvas.convert(CGPoint(x: p[0], y: p[1]), to: surface)
                                    pixels[key] = [q.x * scale, q.y * scale]
                                }
                                // The bridge has submitted the Metal frame; the compositor may
                                // still display its predecessor. Hold this same finger position
                                // for several refreshes before UIKit reads the composited image.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    guard !finished else { return }
                                    capture(name)
                                    endOnFrames["body-move-" + name + ".png"] = pixels
                                    move(index + 1)
                                }
                            }
                        }
                    }
                    move(0)
                }
            }
        }
        func orbit(_ form: ModellingInspector, then next: @escaping () -> Void) {
            guard rotate else { next(); return }
            stage = "One-finger orbit"
            guard let window = canvas.window else { finish("Viewport has no window"); return }
            let initial = form.params
            let candidates = [0.16, 0.24, 0.5, 0.8, 0.9].flatMap { x in
                [0.76, 0.88, 0.2, 0.12].map { y in CGPoint(x: x * canvas.bounds.width, y: y * canvas.bounds.height) }
            }.filter { window.hitTest(canvas.convert($0, to: window), with: nil) === canvas }
            session.developmentMoveOrbit(boxSize: size, clearCanvasPoints: candidates) { result in
                switch result {
                case .failure(let error): finish(error.description)
                case .success(let deviation):
                    guard self.modellingInspector === form, form.params == initial, self.state?.selection.first?.name == original,
                          self.state?.modelling?.timeline.count == 1 else { finish("Orbit edited the selected body"); return }
                    orbitMeasurements = deviation
                    capture("orbit")
                    restoreIsometric { endOnOrbit(deviation.touchDown, then: next) }
                }
            }
        }
        func secondClick() {
            session.developmentGesture(.bodyTap([10, 10, 20], count: 2), source: .indirect) { result in
                if case .failure(let error) = result { finish(error.description); return }
                wait("Selected body and Move inspector", until: {
                    self.modellingInspector?.operation == "solid.move" && self.modellingInspector?.handleEntryEnabled == true &&
                        self.state?.selection.count == 1 && self.state?.selection.first?.name == original &&
                        control("workspace-move-copy", in: self.workspace).map(hittable) == true
                }) {
                    guard let form = self.modellingInspector, let toggle = control("workspace-move-copy", in: self.workspace),
                          !toggle.isSelected, form.params["body"] == .string(original),
                          self.modelValueButton.isHidden, self.scrim.isHidden, self.canvas.isUserInteractionEnabled else {
                        finish("Copy control, body selection or canvas access incorrect"); return
                    }
                    capture("selected")
                    orbit(form) {
                        toggle.sendActions(for: .touchUpInside)
                        wait("Create copy preview", until: { toggle.isSelected && form.params["copy"] == .bool(true) &&
                            form.handleEntryEnabled && self.canvas.displayingPreview && !self.session.toolActivityInFlight }) { dragCenter(form) }
                    }
                }
            }
        }
        func exercise() {
            session.developmentGesture(.bodyTap([10, 10, 20], count: 1), source: .indirect) { result in
                if case .failure(let error) = result { finish(error.description); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { secondClick() }
            }
        }
        guard session.currentProject == nil else { finish("Expected a disposable fixture"); return }
        canvas.bodyMoveTapEnabled = true; extrudeOnFaceSelection = true; compactInspector = true; compactToolControls = true
        let commands: [(String, [String: Any])] = [("file.new", [:]),
            ("solid.box", ["length": size[0], "width": size[1], "height": size[2], "body_name": original]),
            ("select.filter", ["filter": "auto"]), ("view.tool_handles", ["enabled": true]),
            ("view.perspective", ["enabled": false]), ("view.isometric", [:]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard index < commands.count else {
                wait("Fixture display", until: { self.canvas.geometryRevision == self.state?.geometry_revision && bodyNames() == [original] }) { exercise() }
                return
            }
            session.command(commands[index].0, params: commands[index].1) { result in
                switch result { case .success: prepare(index + 1); case .failure(let error): finish(error.description) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { if !finished { finish("Timed out during " + stage) } }
        prepare(0)
    }

    /// Production forms, numeric controls and native input mailbox on a disposable document.
    func checkSurfaceHandlesOnDevice() {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let started = Date().timeIntervalSince1970, expected = generation
        let candidate = Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"
        let run = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--surface-handles-run=") }) ?? UUID().uuidString
        let cases: [(String, String, InputSample.Source)] = [("fillet", "radius", .pencil), ("chamfer", "distance", .pencil),
            ("fillet", "radius", .finger), ("chamfer", "distance", .finger)]
        var finished = false, completed = 0
        var stages: [[String: Any]] = []
        func finish(_ problem: String? = nil) {
            guard !finished else { return }; finished = true
            let report: [String: Any] = ["passed": problem == nil && completed == cases.count, "failure": problem ?? "",
                "candidate": candidate, "run_id": run, "started_at": started, "completed_at": Date().timeIntervalSince1970,
                "cases_completed": completed, "stages": stages, "library_project_untouched": session.currentProject == nil,
                "coverage": "Physical iPad runtime; real UIKit controls, synthetic Pencil/finger samples through InputMailbox; physical contact delivery unverified"]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("surface-handles-check.json"), options: .atomic) }
            catch { NSLog("Surface handles evidence write failed: %@", String(describing: error)) }
            NSLog("Surface handles check %@", String(describing: report))
        }
        func wait(_ name: String, _ ready: @escaping () -> Bool, attempts: Int = 250, then next: @escaping () -> Void) {
            guard !finished else { return }
            guard active, generation == expected else { finish("Lifecycle changed during " + name); return }
            if ready() { next(); return }
            guard attempts > 0 else { finish("Timeout: " + name); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(name, ready, attempts: attempts - 1, then: next) }
        }
        func control(_ id: String, in root: UIView) -> UIControl? {
            if root.accessibilityIdentifier == id { return root as? UIControl }
            return root.subviews.lazy.compactMap { control(id, in: $0) }.first
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            let name = "surface-handles-" + stage + ".png"
            do {
                guard let png = image.pngData() else { finish("Cannot encode capture"); return }
                try png.write(to: directory.appendingPathComponent(name), options: .atomic)
                stages.append(["stage": stage, "screenshot": name, "geometry_revision": state?.geometry_revision ?? 0,
                               "value": modelValue?.value ?? 0, "expression": modelValue?.expression ?? ""])
            } catch { finish("Capture: " + String(describing: error)) }
        }
        func command(_ id: String, _ params: [String: Any] = [:], next: @escaping () -> Void) {
            session.command(id, params: params) { result in
                switch result { case .success: next(); case .failure(let error): finish(id + ": " + error.description) }
            }
        }
        func begin(_ operation: String, _ parameter: String, next: @escaping (ModellingInspector) -> Void) {
            func open() {
                self.beginModelling(operation: "solid." + operation)
                wait("settled " + operation + " preview", {
                    self.modellingInspector?.handleEntryEnabled == true && self.modelValue?.token == self.modellingToken &&
                        self.modelValue?.valid == true && self.modelValue?.value == 1 && self.canvas.displayingPreview
                }) {
                    guard let form = self.modellingInspector, let pick = control("workspace-model-select-edges", in: form),
                          (pick as? UIButton)?.menu == nil, control("workspace-model-field-edges", in: form) == nil,
                          control("workspace-model-field-" + parameter, in: form) != nil else {
                        finish("Surface tool lacks numeric entry or still uses edge dropdowns"); return
                    }
                    next(form)
                }
            }
            command("select.clear") {
                wait("cleared source selection", { self.state?.selection.isEmpty == true }) {
                    self.session.developmentSurfaceDrag(from: [20, 0, 10], to: [20, 0, 10], source: .pencil) { result in
                        if case .failure(let error) = result { finish(error.description); return }
                        wait("source edge pick", { self.state?.selection.count == 1 && self.state?.selection.first?.type == "edge" }) { open() }
                    }
                }
            }
        }
        func step(_ index: Int) {
            guard !finished else { return }
            if index == cases.count { finish(); return }
            let (operation, parameter, source) = cases[index]
            let prefix = operation + "-" + (source == .pencil ? "pencil" : "finger")
            let base = state?.modelling?.timeline.map(\.id) ?? []
            let revision = state?.geometry_revision
            begin(operation, parameter) { form in
                capture(prefix + "-initial")
                // Analytic 20 mm box fixture: front edge exterior bisector.
                let unit = 1 / sqrt(2.0)
                self.session.developmentSurfaceDrag(from: [20 + unit, -unit, 10], to: [20 + 3 * unit, -3 * unit, 10], source: source) { result in
                    if case .failure(let error) = result { finish(error.description); return }
                    wait("3 mm " + prefix + " handle", {
                        self.modelValue?.value == 3 && self.modelValue?.valid == true && form.handleEntryEnabled && !form.hasLocalChanges
                    }) {
                        guard self.state?.geometry_revision == revision, self.state?.modelling?.timeline.map(\.id) == base,
                              !self.modelValueButton.isHidden, self.modelValueButton.isEnabled else { finish("Drag committed history or lost the numeric badge"); return }
                        capture(prefix + "-dragged")
                        self.modelValueButton.sendActions(for: .touchUpInside)
                        wait("on-model numeric keypad", { self.modelValueEditor?.editor.field.isFirstResponder == true }) {
                            guard let popup = self.modelValueEditor, let apply = control("workspace-expression-apply", in: popup.view) else {
                                finish("Missing numeric Apply"); return
                            }
                            let editor = popup.editor
                            editor.field.text = "2 +"; editor.field.sendActions(for: .editingChanged)
                            apply.sendActions(for: .touchUpInside)
                            wait("invalid numeric rejection", { !editor.busy && form.handleEntryEnabled }) {
                                guard self.modellingToken != nil, self.state?.geometry_revision == revision,
                                      editor.field.text == "2 +", !editor.message.isHidden else { finish("Invalid numeric input was not retained/rejected"); return }
                                capture(prefix + "-invalid")
                                editor.field.text = "2 mm"; editor.field.sendActions(for: .editingChanged)
                                capture(prefix + "-numeric")
                                apply.sendActions(for: .touchUpInside)
                                wait("numeric Apply", { !self.modellingEditing && self.presentedViewController == nil && self.state?.modelling?.timeline.count == base.count + 1 && !self.canvas.displayingPreview }) {
                                    let applied = self.state?.modelling?.timeline.last?.id
                                    capture(prefix + "-applied")
                                    self.undoButton.sendActions(for: .touchUpInside)
                                    wait("single-step Undo", { self.state?.modelling?.timeline.map(\.id) == base && self.pending.isEmpty && !self.canvas.displayingPreview }) {
                                        self.redoButton.sendActions(for: .touchUpInside)
                                        wait("Redo", { self.state?.modelling?.timeline.last?.id == applied && self.pending.isEmpty }) {
                                            self.beginModelling(feature: applied)
                                            wait("reopened 2 mm feature", { self.modelValue?.token == self.modellingToken && self.modelValue?.value == 2 && self.modelValue?.valid == true }) {
                                                capture(prefix + "-reopened")
                                                self.modellingInspector?.onCancel?()
                                                wait("cancel reopened feature", { !self.modellingEditing }) {
                                                    command("edit.undo") {
                                                        wait("base restored", { self.state?.modelling?.timeline.map(\.id) == base && !self.canvas.displayingPreview }) {
                                                            let beforeCancel = self.state?.geometry_revision
                                                            begin(operation, parameter) { _ in
                                                                self.modelValueButton.sendActions(for: .touchUpInside)
                                                                wait("cancel numeric keypad", { self.modelValueEditor?.editor.field.isFirstResponder == true }) {
                                                                    guard let popup = self.modelValueEditor else { finish("Missing cancel editor"); return }
                                                                    popup.editor.field.text = "4 mm"; popup.editor.field.sendActions(for: .editingChanged)
                                                                    popup.editor.actionFooter.cancel.sendActions(for: .touchUpInside)
                                                                    wait("draft cancellation", { !self.modellingEditing && self.presentedViewController == nil && !self.canvas.displayingPreview }) {
                                                                        guard self.state?.geometry_revision == beforeCancel, self.state?.modelling?.timeline.map(\.id) == base else { finish("Cancel changed geometry/history"); return }
                                                                        capture(prefix + "-cancelled")
                                                                        completed += 1; step(index + 1)
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        guard session.currentProject == nil else { finish("Diagnostic cannot modify a library project"); return }
        compactInspector = true; directHandles = true; extrudeOnFaceSelection = false
        inspectorOpen = false; browserOpen = false; relayoutPanels()
        let setup: [(String, [String: Any])] = [("file.new", [:]),
            ("solid.box", ["length": 20, "width": 20, "height": 20, "body_name": "Handle block"]),
            ("tool.set", ["tool": "select"]), ("view.tool_handles", ["enabled": true]),
            ("select.filter", ["filter": "edge"]),
            ("view.perspective", ["enabled": false]), ("view.isometric", [:]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            if index == setup.count { wait("fixture", { self.state?.modelling?.timeline.count == 1 }) { step(0) }; return }
            command(setup[index].0, setup[index].1) { prepare(index + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 150) { if !finished { finish("Device check deadline exceeded") } }
        prepare(0)
    }

    func checkStepSharingOnDevice() {
        let expected = generation
        let checksProjects = ProcessInfo.processInfo.arguments.contains("--projects-check")
        let savedAppearance = appearance
        let defaults = NativeEnvironment.current.preferences
        let savedLaunchPreference = defaults?.object(forKey: ProjectLibrary.showBrowserOnLaunchKey)
        let savedProjectSelection = defaults?.string(forKey: "SolidCraft.projects.selected")
        let savedIconPreferences = defaults?.object(forKey: ProjectIconPreferences.key)
        if checksProjects {
            defaults?.set(true, forKey: ProjectLibrary.showBrowserOnLaunchKey)
            defaults?.removeObject(forKey: ProjectIconPreferences.key)
        }
        var finished = false
        var fixture: URL?
        var issues: [String] = []
        var captures: [String] = []
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        func report(_ problem: String? = nil) {
            guard !finished else { return }; finished = true
            if let problem { issues.append(problem) }
            if checksProjects {
                appearance = savedAppearance; applyAppearance()
                if let savedLaunchPreference { defaults?.set(savedLaunchPreference, forKey: ProjectLibrary.showBrowserOnLaunchKey) }
                else { defaults?.removeObject(forKey: ProjectLibrary.showBrowserOnLaunchKey) }
                if let savedIconPreferences { defaults?.set(savedIconPreferences, forKey: ProjectIconPreferences.key) }
                else { defaults?.removeObject(forKey: ProjectIconPreferences.key) }
                if defaults?.string(forKey: "SolidCraft.projects.selected") != savedProjectSelection { issues.append("Diagnostic changed saved project selection") }
            }
            if let fixture { session.developmentClearExportFixture(fixture) }
            do {
                guard let documents else { throw ProjectLibrary.failure("missing_documents") }
                let data = try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                    "captures": captures, "completed_at": Date().timeIntervalSince1970,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "synthetic_activity_completions": true, "external_transfer": false], options: [.prettyPrinted, .sortedKeys])
                try data.write(to: documents.appendingPathComponent("step-share-check.json"), options: .atomic)
            } catch { print("STEP share check FAIL: could not write report: \(error)"); return }
            print("STEP share check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func wait(_ ready: @escaping () -> Bool, remaining: Int = 200, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() { next(); return }
            guard remaining > 0 else { report("Timed out waiting for export presentation"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(ready, remaining: remaining - 1, then: next) }
        }
        func capture(_ name: String) {
            do {
                guard let documents else { report("Missing Documents directory"); return }
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                guard let png = image.pngData() else { report("Screenshot encoding failed"); return }
                let filename = "step-share-" + name + ".png"
                try png.write(to: documents.appendingPathComponent(filename), options: .atomic)
                captures.append(filename)
            } catch { report(error.localizedDescription) }
        }
        func run(_ index: Int) {
            guard !finished else { return }
            guard index < 4 else { report(); return }
            let browserShare = index == 3
            let share = index != 2
            let statusBefore = documentStatus
            let revision = state?.geometry_revision
            if index == 0 {
                final class HeaderHold: UILongPressGestureRecognizer {
                    var phase: UIGestureRecognizer.State = .possible
                    override var state: UIGestureRecognizer.State {
                        get { phase }
                        set { phase = newValue }
                    }
                }
                guard documentHeaderHold.view === top, documentHeaderHold.delegate === self,
                      documentHeaderHold.cancelsTouchesInView, documentHeaderHold.isEnabled,
                      !documentActionsButton.showsLargeContentViewer,
                      !documentActionsButton.interactions.contains(where: { $0 is UILargeContentViewerInteraction }) else {
                    report("Document header hold is missing or conflicts with the large content viewer"); return
                }
                let hold = HeaderHold()
                for phase: UIGestureRecognizer.State in [.possible, .changed, .ended, .cancelled, .failed] {
                    hold.phase = phase; documentHeaderHeld(hold)
                    if preparingExport || pendingExport != nil || presentedViewController != nil {
                        report("Document header shared before the hold began"); return
                    }
                }
                hold.phase = .began; documentHeaderHeld(hold)
                if !preparingExport { report("Document header did not start sharing when the hold began"); return }
                // Releasing the hold must not open Projects while export runs.
                hold.phase = .ended; documentHeaderHeld(hold)
                documentActionsButton.sendActions(for: .touchUpInside)
            } else if browserShare {
                guard let row = state?.rows.first(where: { $0.entity?.type == "body" && $0.entity?.name == "Base" }),
                      let action = browserMenu(row).children.first(where: { $0.title == ProjectText.text("share_step") })?.action else {
                    report("The Base browser row has no Share STEP action"); return
                }
                action()
            } else { exportProject(format: "step", share: share) }
            wait({ !self.preparingExport && self.pendingExport != nil && self.presentedViewController != nil }) {
                guard let file = self.pendingExport, let controller = self.presentedViewController else { report("Missing export"); return }
                do {
                    let step = try String(contentsOf: file, encoding: .utf8)
                    let filename = browserShare ? "Base.step" : "STEP Share Check.step"
                    if file.lastPathComponent != filename || !step.hasPrefix("ISO-10303-21;") {
                        issues.append("Export did not produce a named STEP file")
                    }
                    if browserShare && (step.components(separatedBy: "MANIFOLD_SOLID_BREP(").count != 2 || step.contains("'Post'")) {
                        issues.append("Browser sharing exported geometry outside the Base body")
                    }
                } catch { report(error.localizedDescription); return }
                if self.state?.geometry_revision != revision { issues.append("Export changed geometry") }
                if self.projectMenuActions().compactMap({ $0 as? UIAction }).contains(where: { !$0.attributes.contains(.disabled) }) {
                    issues.append("Project actions remained enabled during export")
                }
                if share {
                    guard let activity = controller as? UIActivityViewController,
                          let source = activity.popoverPresentationController?.sourceView,
                          source.window != nil, !source.isHidden else { report("Share sheet is missing its visible iPad anchor"); return }
                } else if !(controller is UIDocumentPickerViewController) { report("Export no longer opens Files"); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    capture(["sheet", "repeat", "files", "browser-body"][index])
                    let completion = (controller as? UIActivityViewController)?.completionWithItemsHandler
                    // UIKit reports cancellation during programmatic dismissal.
                    // Keep that real callback for the first run; isolate the
                    // simulated successful activity from it on the second run.
                    if index == 1 { (controller as? UIActivityViewController)?.completionWithItemsHandler = nil }
                    controller.dismiss(animated: false) {
                        if index == 1 { completion?(nil, true, nil, nil) }
                        else if let picker = controller as? UIDocumentPickerViewController { self.documentPickerWasCancelled(picker) }
                        wait({ self.pendingExport == nil }) {
                            if FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) { issues.append("Temporary export survived completion") }
                            if index == 0, self.documentStatus != statusBefore { issues.append("Cancelled share reported success") }
                            if index == 1, self.documentStatus != ProjectText.text("shared") { issues.append("Completed share did not report success") }
                            run(index + 1)
                        }
                    }
                }
            }
        }
        func checkIcons(_ browser: ProjectBrowserController, project: UUID, folder: UUID, then next: @escaping () -> Void) {
            guard let navigation = browser.navigationController, let car = ProjectLibraryIcon.emoji("🚗"),
                  let unicorn = ProjectLibraryIcon.emoji("🦄"),
                  let picker = browser.developmentOpenIconPicker(for: .project(project)) else { report("Missing project icon picker"); return }
            let savedStyle = navigation.overrideUserInterfaceStyle
            wait({ navigation.topViewController === picker && navigation.transitionCoordinator == nil && picker.view.window != nil }) {
                if ProjectIconPickerController.choices.count <= 45 { issues.append("Icon picker still has only a few choices") }
                if picker.presentedViewController != nil { issues.append("Opening the icon picker opened text entry") }
                if picker.developmentNormalIcons.first != .component { issues.append("Normal icons are not sorted by successful usage") }
                guard picker.developmentToggleFavorite(car), picker.developmentFavorites == [car],
                      !picker.developmentNormalIcons.contains(car) else { report("Favorite did not pin above normal icons"); return }
                if navigation.topViewController !== picker || browser.developmentIcon(for: .project(project)) != .project || ProjectIconPreferences().useCount(car) != 0 {
                    issues.append("Starring an icon selected it or changed its usage count")
                }
                guard picker.developmentToggleFavorite(car), picker.developmentFavorites.isEmpty,
                      picker.developmentToggleFavorite(car), picker.developmentFavorites == [car] else { report("Favorite toggle did not remove and restore the pin"); return }
                navigation.overrideUserInterfaceStyle = .dark
                picker.view.layoutIfNeeded(); capture("project-icons-dark")
                navigation.overrideUserInterfaceStyle = .light
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    picker.view.layoutIfNeeded(); capture("project-icons-light")
                    navigation.overrideUserInterfaceStyle = savedStyle
                    guard picker.developmentSelect(car) else { report("Project emoji is not selectable"); return }
                    wait({ navigation.topViewController === browser && navigation.transitionCoordinator == nil && browser.developmentIcon(for: .project(project)) == car }) {
                        if ProjectIconPreferences().useCount(car) != 1 { issues.append("Successful project selection was not counted once") }
                        guard let folderPicker = browser.developmentOpenIconPicker(for: .folder(folder)) else { report("Missing folder icon picker"); return }
                        wait({ navigation.topViewController === folderPicker && navigation.transitionCoordinator == nil }) {
                            folderPicker.developmentEnterEmoji()
                            wait({ folderPicker.presentedViewController is UIAlertController && folderPicker.presentedViewController?.isBeingPresented == false }) {
                                guard let alert = folderPicker.presentedViewController as? UIAlertController,
                                      let field = alert.textFields?.first, let apply = alert.actions.last else { report("Missing custom emoji entry"); return }
                                field.text = "🚗🏠"; field.sendActions(for: .editingChanged)
                                if apply.isEnabled { issues.append("Emoji entry accepted two emojis") }
                                field.text = "🦄"; field.sendActions(for: .editingChanged)
                                if !apply.isEnabled { issues.append("Emoji entry refused a custom emoji") }
                                capture("project-custom-emoji-entry")
                                folderPicker.developmentFavoriteEmoji(field.text ?? "")
                                wait({ folderPicker.presentedViewController == nil && folderPicker.developmentFavorites == [car, unicorn] }) {
                                    if navigation.topViewController !== folderPicker || browser.developmentIcon(for: .folder(folder)) != .component || ProjectIconPreferences().useCount(unicorn) != 0 {
                                        issues.append("Adding a custom favorite applied it or increased its usage")
                                    }
                                    guard folderPicker.developmentSelect(unicorn) else { report("Custom favorite could not be applied"); return }
                                wait({ navigation.topViewController === browser && navigation.transitionCoordinator == nil && browser.developmentIcon(for: .folder(folder)) == unicorn }) {
                                    if browser.developmentIcon(for: .project(project)) != car { issues.append("Folder emoji changed the project icon") }
                                    guard let resetPicker = browser.developmentOpenIconPicker(for: .project(project)) else { report("Missing default icon action"); return }
                                    wait({ navigation.topViewController === resetPicker && navigation.transitionCoordinator == nil }) {
                                        if resetPicker.developmentFavorites != [car, unicorn] { issues.append("Favorites were lost between pickers") }
                                        guard resetPicker.developmentToggleFavorite(unicorn), resetPicker.developmentNormalIcons.contains(unicorn) else { report("Used custom emoji disappeared after unpinning"); return }
                                        guard resetPicker.developmentToggleFavorite(unicorn), resetPicker.developmentFavorites == [car, unicorn] else { report("Custom emoji could not be favorited"); return }
                                        resetPicker.view.layoutIfNeeded()
                                        capture("project-icon-favorites")
                                        guard let button = resetPicker.navigationItem.rightBarButtonItems?.first, let action = button.action else { report("Missing default icon button"); return }
                                        UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
                                        wait({ navigation.topViewController === browser && navigation.transitionCoordinator == nil && browser.developmentIcon(for: .project(project)) == .project }) {
                                            browser.onOrganise?(.projectIcon(project, car))
                                            wait({ browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true && browser.developmentIcon(for: .project(project)) == car }) { next() }
                                        }
                                    }
                                }
                                }
                            }
                        }
                    }
                }
            }
        }
        func checkOrganisation(_ browser: ProjectBrowserController, then next: @escaping () -> Void) {
            guard let project = self.session.currentProject else { report("Missing organisation fixture"); return }
            let document = self.state?.document_id, undo = self.state?.can_undo, rows = self.state?.rows.count
            func back() {
                guard let button = browser.navigationItem.leftBarButtonItems?.first, let action = button.action else { report("Missing folder Back action"); return }
                UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil)
            }
            browser.onOrganise?(.createFolder("Workshop", parent: nil))
            wait({ browser.tableView.numberOfRows(inSection: 0) == 1 && browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                browser.tableView(browser.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
                guard let folder = browser.creationFolder else { report("Folder tap did not navigate"); return }
                browser.onOrganise?(.folderIcon(folder, .component))
                wait({ browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                    browser.onOrganise?(.moveProject(project.id, to: folder))
                    wait({ browser.tableView.numberOfRows(inSection: 1) == 1 && browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                        checkIcons(browser, project: project.id, folder: folder) {
                        browser.onOrganise?(.sort(.nameAscending, folder: folder, archive: false))
                        wait({ browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                            capture("projects-folder")
                            browser.onOrganise?(.archiveFolder(folder, true))
                            wait({ browser.creationFolder == nil && browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                                if browser.tableView.numberOfRows(inSection: 1) != 1 { issues.append("Archived folder lost its project") }
                                capture("projects-archive-folder")
                                browser.onOrganise?(.archiveProject(project.id, false))
                                wait({ browser.tableView.numberOfRows(inSection: 1) == 0 && browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                                    browser.onOrganise?(.archiveFolder(folder, false))
                                    wait({ browser.creationFolder == folder && browser.navigationItem.rightBarButtonItems?.last?.isEnabled == true }) {
                                        back()
                                        if browser.tableView.numberOfRows(inSection: 0) != 1 || browser.tableView.numberOfRows(inSection: 1) != 1 {
                                            issues.append("Restore did not retain the folder and return its project to Projects")
                                        }
                                        if self.state?.document_id != document || self.state?.can_undo != undo || self.state?.rows.count != rows {
                                            issues.append("Project organisation replaced the active document/history")
                                        }
                                        capture("projects-folders")
                                        if browser.developmentIcon(for: .project(project.id))?.emojiText != "🚗" || browser.developmentIcon(for: .folder(folder))?.emojiText != "🦄" {
                                            issues.append("Archiving, moving or refreshing lost custom emoji")
                                        }
                                        next()
                                    }
                                }
                            }
                        }
                        }
                    }
                }
            }
        }
        func checkBrowser(openedByButton: Bool = false) {
            if presentedViewController == nil {
                if openedByButton { documentActionsButton.sendActions(for: .touchUpInside) }
                else { projectsStartupHandled = false; showStartupProjectsIfReady() }
            }
            // Assert before yielding the main queue: neither the presentation
            // animation nor an asynchronous directory read has completed yet.
            guard let immediateBrowser = projectsBrowser,
                  immediateBrowser.tableView.numberOfRows(inSection: 1) == 1,
                  immediateBrowser.tableView.allowsSelection,
                  immediateBrowser.navigationItem.rightBarButtonItems?.first?.isEnabled == true else {
                report("Projects were not immediately populated and selectable"); return
            }
            wait({ self.projectsBrowser?.navigationController?.isBeingPresented == false }) {
                guard let browser = self.projectsBrowser, let project = self.session.currentProject else { report("Missing startup project browser"); return }
                if !openedByButton {
                    browser.dismiss(animated: false) { checkBrowser(openedByButton: true) }
                    return
                }
                if self.documentActionsButton.menu != nil || self.documentActionsButton.showsMenuAsPrimaryAction { issues.append("Top Projects button still opens a menu") }
                let oldDocument = self.state?.document_id
                let oldUndo = self.state?.can_undo
                let oldRows = self.state?.rows.count
                if browser.navigationController !== self.presentedViewController { issues.append("Startup browser was not presented") }
                if browser.navigationController?.isToolbarHidden != false { issues.append("Project transfer toolbar hidden") }
                let identifiers = Set((browser.navigationItem.rightBarButtonItems ?? []).compactMap(\.accessibilityIdentifier) + (browser.toolbarItems ?? []).compactMap(\.accessibilityIdentifier))
                if !Set(["project-import", "project-export", "project-share"]).isSubset(of: identifiers) { issues.append("Project transfer actions missing") }
                if self.projectMenuActions().count != 2 { issues.append("Transfer actions still in workspace menus") }
                browser.setBusy(true)
                if browser.toolbarItems?.contains(where: { $0.isEnabled }) == true { issues.append("Busy project transfer actions enabled") }
                browser.setBusy(false)
                self.appearance = 2; self.applyAppearance()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if browser.traitCollection.userInterfaceStyle != .dark { issues.append("Projects ignored Dark appearance") }
                    capture("projects-dark")
                    self.appearance = 1; self.applyAppearance()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        if browser.traitCollection.userInterfaceStyle != .light { issues.append("Projects ignored Light appearance") }
                        capture("projects-light")
                        self.appearance = 0; self.applyAppearance()
                        if browser.navigationController?.overrideUserInterfaceStyle != .unspecified { issues.append("Projects ignored System appearance") }
                        self.appearance = 2; self.applyAppearance()
                        guard let action = browser.tableView(browser.tableView, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 1))?.actions.first(where: { $0.title == ProjectText.text("rename") }) else { report("Missing Rename action"); return }
                        action.handler(action, browser.tableView) { _ in }
                        wait({ browser.presentedViewController is UIAlertController && browser.presentedViewController?.isBeingPresented == false }) {
                            guard let alert = browser.presentedViewController as? UIAlertController,
                                  let field = alert.textFields?.first, let submit = alert.actions.last else { report("Missing rename form"); return }
                            if field.text != project.name { issues.append("Rename did not prefill the project name") }
                            field.text = "../Invalid"; field.sendActions(for: .editingChanged)
                            if submit.isEnabled { issues.append("Rename accepted an unsafe name") }
                            field.text = "Renamed project"; field.sendActions(for: .editingChanged)
                            if !submit.isEnabled { issues.append("Rename refused a valid name") }
                            capture("projects-rename")
                            alert.dismiss(animated: false) {
                                browser.onRename?(project, "Renamed project")
                                wait({ self.session.currentProject?.name == "Renamed project" && self.canvas.geometryRevision == self.state?.geometry_revision && (browser.tableView.cellForRow(at: IndexPath(row: 0, section: 1))?.contentConfiguration as? UIListContentConfiguration)?.text == "Renamed project" }) {
                                    guard let renamed = self.session.currentProject else { report("Rename lost current project"); return }
                                    if renamed.id != project.id || FileManager.default.fileExists(atPath: project.file.path) { issues.append("Rename lost identity or left old file") }
                                    if self.state?.document_id != oldDocument || self.state?.can_undo != oldUndo || self.state?.rows.count != oldRows { issues.append("Rename replaced document/history") }
                                    capture("projects-renamed")
                                    self.session.saveProject { result in
                                        if case .failure(let error) = result { report(error.description); return }
                                        if FileManager.default.fileExists(atPath: project.file.path) { issues.append("Save resurrected old project name") }
                                        browser.onRename?(renamed, "STEP Share Check")
                                        wait({ self.session.currentProject?.name == "STEP Share Check" && (browser.tableView.cellForRow(at: IndexPath(row: 0, section: 1))?.contentConfiguration as? UIListContentConfiguration)?.text == "STEP Share Check" }) {
                                            checkOrganisation(browser) {
                                                browser.onShare?()
                                                wait({ self.pendingExport != nil && self.presentedViewController is UIActivityViewController }) {
                                                    guard let activity = self.presentedViewController as? UIActivityViewController else { report("Projects Share did not open activity controller"); return }
                                                    activity.dismiss(animated: false) {
                                                        wait({ self.pendingExport == nil }) { run(0) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { report("STEP share diagnostic timed out") }
        wait({ self.pending.isEmpty }) {
            self.session.developmentPrepareExportFixture { result in
                switch result {
                case .failure(let error): report(error.description)
                case .success(let root):
                    fixture = root
                    if checksProjects {
                        // Start a save in the same turn as a list refresh. The
                        // superseded read must retry and settle its completion.
                        self.session.listProjectContents { result in
                            switch result {
                            case .failure(let error): report(error.description)
                            case .success(let contents):
                                guard contents.projects.map(\.id) == [self.session.currentProject?.id].compactMap({ $0 }) else {
                                    report("Superseded project refresh lost the current library"); return
                                }
                                checkBrowser()
                            }
                        }
                        self.session.saveProject { result in
                            if case .failure(let error) = result { report(error.description) }
                        }
                    } else { run(0) }
                }
            }
        }
    }

    func checkLineFinishOnDevice() {
        let expected = generation
        var finished = false
        var issues: [String] = []
        func report(_ problem: String? = nil) {
            guard !finished else { return }; finished = true
            if let problem { issues.append(problem) }
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let data = try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "physical_contacts": false], options: [.prettyPrinted, .sortedKeys])
                try data.write(to: directory.appendingPathComponent("line-finish-check.json"), options: .atomic)
            } catch { print("Line finish report failed: \(error)") }
            print("Line finish check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func wait(_ ready: @escaping () -> Bool, remaining: Int = 100, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() { next(); return }
            guard remaining > 0 else { report("Timed out waiting for native line completion"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(ready, remaining: remaining - 1, then: next) }
        }
        func capture(_ name: String) {
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                guard let png = image.pngData() else { report("Screenshot encoding failed"); return }
                try png.write(to: directory.appendingPathComponent("line-finish-" + name + ".png"), options: .atomic)
            } catch { report(error.localizedDescription) }
        }
        func tap(_ point: [Double], then next: @escaping () -> Void) {
            session.developmentSketchTap(point) { result in
                if case .failure(let error) = result { report(error.description); return }
                self.session.command("view.grid", params: ["visible": self.gridVisible]) { result in
                    if case .failure(let error) = result { report(error.description); return }
                    self.gridAxesCheckAfterFrame = { DispatchQueue.main.async { next() } }
                }
            }
        }
        let commands: [(String, [String: Any])] = [("file.new", [:]), ("sketch.create", ["plane": "XY"]), ("tool.set", ["tool": "sketch.line"])]
        func step(_ index: Int) {
            guard !finished else { return }
            if index < commands.count {
                session.command(commands[index].0, params: commands[index].1) { result in
                    if case .failure(let error) = result { report(error.description); return }; step(index + 1)
                }
                return
            }
            tap([-20, -10, 0]) {
                if !self.endpointActions.isHidden { issues.append("Controls appeared before the first line") }
                tap([0, 10, 0]) {
                    tap([25, 10, 0]) {
                        wait({ !self.endpointActions.isHidden && self.pending.isEmpty && self.state?.sketch?.curves.count == 2 }) {
                            if !self.finishChainButton.isHidden { issues.append("Line still shows toolbar Finish chain") }
                            self.endpointActions.layoutIfNeeded()
                            for button in [self.endpointApplyButton, self.endpointCancelButton] {
                                let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: self.workspace)
                                if button.bounds.width < 44 || button.bounds.height < 44 || button.configuration?.image == nil {
                                    issues.append("Endpoint control lost its artwork or touch target")
                                }
                                if self.workspace.hitTest(center, with: nil) !== button { issues.append("Endpoint control cannot receive taps") }
                            }
                            if let position = self.sketchInput?.finish_chain_at {
                                let endpoint = CGPoint(x: self.canvas.frame.minX + position[0], y: self.canvas.frame.minY + position[1])
                                if self.endpointActions.frame.contains(endpoint) { issues.append("Controls cover the endpoint") }
                                if hypot(self.endpointActions.center.x - endpoint.x, self.endpointActions.center.y - endpoint.y) > 120 {
                                    issues.append("Controls too far from endpoint")
                                }
                            } else { issues.append("Missing endpoint projection") }
                            capture("ready")
                            self.endpointApplyButton.sendActions(for: .touchUpInside)
                            wait({ self.sketchInput?.finish_chain_at == nil && self.pending.isEmpty }) {
                                if !self.endpointActions.isHidden || self.state?.sketch?.curves.count != 2 || self.state?.active_tool != "sketch.line" {
                                    issues.append("Apply changed lines or left the line tool")
                                }
                                capture("applied")
                                tap([-25, 20, 0]) {
                                    tap([-10, 25, 0]) {
                                        wait({ !self.endpointActions.isHidden && self.pending.isEmpty && self.state?.sketch?.curves.count == 3 }) {
                                            self.endpointCancelButton.sendActions(for: .touchUpInside)
                                            self.endpointCancelButton.sendActions(for: .touchUpInside)
                                            wait({ self.state?.sketch?.curves.count == 2 && self.pending.isEmpty && self.sketchInput?.finish_chain_at == nil }) {
                                                if !self.endpointActions.isHidden || self.state?.active_tool != "sketch.line" {
                                                    issues.append("Cancel left controls visible or closed the line tool")
                                                }
                                                capture("cancelled")
                                                self.session.command("edit.redo") { result in
                                                    if case .failure(let error) = result { report(error.description); return }
                                                    wait({ self.state?.sketch?.curves.count == 3 && self.pending.isEmpty }) {
                                                        self.session.command("edit.undo") { result in
                                                            if case .failure(let error) = result { report(error.description); return }
                                                            wait({ self.state?.sketch?.curves.count == 2 && self.pending.isEmpty }) {
                                                                self.selectButton.sendActions(for: .touchUpInside)
                                                                wait({ self.state?.active_tool == "select" && self.pending.isEmpty }) {
                                                                    if self.state?.sketch?.curves.count != 2 || !self.endpointActions.isHidden {
                                                                        issues.append("Select changed lines or retained endpoint controls")
                                                                    }
                                                                    capture("finished"); report()
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        browserOpen = false; inspectorOpen = false; relayoutPanels()
        DispatchQueue.main.asyncAfter(deadline: .now() + 35) { report("Diagnostic timed out") }
        step(0)
    }

    func checkCompactToolControlsOnDevice() {
        let expected = generation
        let savedControls = compactToolControls, savedCompact = compactInspector, savedApply = applySolidOnTapAway
        let savedExtrude = (tuckExtrudeOptions, extrudeOnFaceSelection, automaticExtrudeDepth, directHandles)
        compactToolControls = true; compactInspector = true; applySolidOnTapAway = true
        (tuckExtrudeOptions, extrudeOnFaceSelection, automaticExtrudeDepth, directHandles) = (true, true, false, true)
        var issues: [String] = [], measurements: [[String: Any]] = []
        let presentValue = session.onModelValue
        var finished = false
        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                if let png = image.pngData() { try png.write(to: directory.appendingPathComponent("compact-tools-" + name + ".png"), options: .atomic) }
            } catch { issues.append("capture: \(error)") }
        }
        func finish(_ issue: String? = nil) {
            guard !finished else { return }; finished = true
            session.onModelValue = presentValue
            if let issue { issues.append(issue); capture("failed") }
            compactToolControls = savedControls; compactInspector = savedCompact; applySolidOnTapAway = savedApply
            (tuckExtrudeOptions, extrudeOnFaceSelection, automaticExtrudeDepth, directHandles) = savedExtrude
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["passed": issues.isEmpty, "issues": issues, "measurements": measurements,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "at": ISO8601DateFormatter().string(from: Date()),
                    "coverage": "Face selection, empty-tap dismissal before depth entry, left actions, anchored Boolean list, handle drag, Cancel, checkmark, canvas and chrome acceptance with Undo, restored card preference; compact modelling tools and numeric entry; synthetic contacts and actions"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("compact-tools-check.json"), options: .atomic)
            } catch { print("Compact controls report: \(error)") }
        }
        func wait(_ stage: String, remaining: Int = 200, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: next); return }
            guard remaining > 0 else { finish("timed out: " + stage + "; " + (modellingInspector?.message.accessibilityLabel ?? "")); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(stage, remaining: remaining - 1, until: ready, then: next) }
        }
        let face: PresentationJSON = .array([.number(10), .number(10), .number(20)])
        let edge: PresentationJSON = .array([.number(0), .number(0), .number(10)])
        let extrusion: [String: PresentationJSON] = ["profile": .object(["faces": .array([face]), "face_body": .string("Compact stock")]), "distance": .string("5 mm")]
        let tools: [(String, [String: PresentationJSON])] = [
            ("solid.extrude", extrusion),
            ("solid.fillet", ["body": .string("Compact stock"), "edges": .array([edge]), "radius": .string("2 mm")]),
            ("solid.chamfer", ["body": .string("Compact stock"), "edges": .array([edge]), "distance": .string("2 mm")]),
            ("solid.shell", ["body": .string("Compact stock"), "faces": .array([face]), "thickness": .string("2 mm")]),
            ("solid.offset_face", ["body": .string("Compact stock"), "faces": .array([face]), "distance": .string("2 mm")]),
            ("solid.pattern.rectangular", ["source_mode": .string("bodies"), "bodies": .array([.string("Compact stock")]),
                                           "features": .array([]), "count1": .string("2"), "spacing1": .string("40 mm")])
        ]
        func legacy() {
            compactToolControls = false
            beginModelling(operation: "solid.extrude", initialParams: extrusion)
            wait("previous presentation", until: { self.modellingInspector?.handleEntryEnabled == true && self.canvas.displayingPreview }) {
                self.view.layoutIfNeeded()
                guard self.modellingInspector?.minimal == false, self.inspectorPanel.frame.height > 500 else { finish("previous Properties presentation unavailable"); return }
                capture("legacy")
                self.cancelModelling()
                wait("previous presentation cancel", until: { !self.modellingEditing && self.pending.isEmpty }) { finish() }
            }
        }
        func step(_ index: Int) {
            guard index < tools.count else { legacy(); return }
            let (operation, params) = tools[index]
            beginModelling(operation: operation, initialParams: params)
            wait(operation, until: { self.modellingInspector?.handleEntryEnabled == true && self.canvas.displayingPreview && self.modellingPreviewQueue.active == nil }) {
                self.view.layoutIfNeeded()
                guard let form = self.modellingInspector, form.minimal, self.inspectorPanel.frame.height < 400,
                      self.inspectorPanel.frame.width <= 320.5 else { finish(operation + " controls occupy too much of the viewport"); return }
                if index == 0 {
                    guard let choice = find("workspace-model-choice-operation", in: form) as? UIButton,
                          choice.menu?.children.count == 4 else { finish("compact operation menu lost its choices"); return }
                }
                for id in ["workspace-model-cancel", "workspace-model-apply"] {
                    guard let action = find(id, in: self.inspectorPanel) as? UIButton else { finish(operation + " missing " + id); return }
                    let frame = action.convert(action.bounds, to: self.workspace)
                    guard action.isEnabled, frame.width >= 44, frame.height >= 44, self.inspectorPanel.frame.contains(frame),
                          !action.isDescendant(of: self.inspectorScroll) else { finish(operation + " action is clipped or scrolls"); return }
                }
                let height = self.inspectorPanel.frame.height
                measurements.append(["operation": operation, "width": self.inspectorPanel.frame.width, "height": height])
                capture(operation.replacingOccurrences(of: ".", with: "-"))
                if let options = find("workspace-model-more-options", in: form) as? UIButton {
                    let before = form.params
                    options.sendActions(for: .touchUpInside); self.view.layoutIfNeeded()
                    guard form.params == before, self.inspectorPanel.frame.height > height else { finish(operation + " options lost inputs or failed to expand"); return }
                    options.sendActions(for: .touchUpInside); self.view.layoutIfNeeded()
                    guard form.params == before, abs(self.inspectorPanel.frame.height - height) < 1 else { finish(operation + " options failed to collapse"); return }
                }
                func cancelAndContinue() {
                    guard let cancel = find("workspace-model-cancel", in: self.inspectorPanel) as? UIButton else { finish("Cancel missing"); return }
                    cancel.sendActions(for: .touchUpInside)
                    wait("cancel " + operation, until: { !self.modellingEditing && self.pending.isEmpty && !self.canvas.displayingPreview }) {
                        guard !self.inspectorOpen else { finish(operation + " reopened Properties after Cancel"); return }
                        step(index + 1)
                    }
                }
                if index == 0, let input = find("workspace-model-field-distance", in: form) as? UITextField {
                    input.becomeFirstResponder()
                    input.text = "7 mm"; input.sendActions(for: .editingChanged)
                    wait("live numeric input", until: { self.modelValue?.valid == true && abs((self.modelValue?.value ?? 0) - 7) < 0.001 && self.modellingPreviewQueue.active == nil }) {
                        guard input.isFirstResponder, input.isEnabled else { finish("live preview interrupted text entry"); return }
                        self.view.layoutIfNeeded(); capture("numeric-entry")
                        let keyboardY = self.keyboardTop.map { self.workspace.convert(CGPoint(x: 0, y: $0), from: self.view).y } ?? self.workspace.bounds.maxY
                        guard let apply = find("workspace-model-apply", in: self.inspectorPanel),
                              apply.convert(apply.bounds, to: self.workspace).maxY <= keyboardY else { finish("Apply hidden by keyboard"); return }
                        input.resignFirstResponder(); cancelAndContinue()
                    }
                } else { cancelAndContinue() }
            }
        }
        var finishMode = 0
        func selectFace(_ tucked: Bool, dismissBeforeDrag: Bool = false) {
            tuckExtrudeOptions = tucked
            session.developmentSelectionTap([10, 10, 20]) { result in
                guard case .success = result else { finish("Face tap failed"); return }
                wait("face Extrude", until: { self.modellingInspector?.handleEntryEnabled == true && !self.modelValueButton.isHidden }) {
                    guard let form = self.modellingInspector else { finish("Missing Extrude"); return }
                    if dismissBeforeDrag {
                        guard let state = self.state, !state.selection.isEmpty, let count = state.modelling?.timeline.count,
                              form.params["distance"] == .string(""), !self.canvas.displayingPreview else {
                            finish("Expected a selected face with no extrusion depth"); return
                        }
                        capture("empty-tap-before")
                        self.session.developmentSelectionTap(nil) { result in
                            if case .failure(let error) = result { finish("Empty viewport tap failed: " + error.description) }
                        }
                        wait("dismiss Extrude before depth entry", until: {
                            !self.modellingEditing && self.state?.selection.isEmpty == true && self.pending.isEmpty
                        }) {
                            guard self.state?.geometry_revision == state.geometry_revision, self.state?.modelling?.timeline.count == count,
                                  !self.canvas.displayingPreview else { finish("Empty tap changed the model"); return }
                            capture("empty-tap-after")
                            measurements.append(["empty_tap_geometry_revision": state.geometry_revision, "timeline_count": count])
                            selectFace(true)
                        }
                        return
                    }
                    if !tucked {
                        guard form.extrusionBar == nil, self.inspectorPanel.frame.height > 180 else { finish("Previous face card unavailable"); return }
                        self.cancelModelling()
                        wait("card cancel", until: { !self.modellingEditing && self.pending.isEmpty }) { step(0) }
                        return
                    }
                    guard let bar = form.extrusionBar, let button = form.resultButton, !button.isHidden,
                          let value = self.modelValue, value.position.count == 2,
                          self.inspectorPanel.isHidden, self.extrusionRailScroll.frame.maxX < self.workspace.bounds.midX,
                          button.frame.maxY < self.canvas.frame.minY + value.position[1],
                          let cancel = find("workspace-model-cancel", in: bar) as? UIButton,
                          let apply = find("workspace-model-apply", in: bar) as? UIButton, !apply.isEnabled,
                          let direction = find("workspace-extrude-direction", in: bar) as? UIButton,
                          direction.menu?.children.isEmpty == false,
                          let initialCount = self.state?.modelling?.timeline.count,
                          let source = (form.params["profile"]?.value as? [String: Any])?["faces"] as? [[Double]],
                          let origin = source.first, origin.count == 3 else { finish("Missing left actions or above-handle Boolean control"); return }
                    let buttonStyle: UIUserInterfaceStyle = self.handleButtonsFollowAppearance ? self.workspace.traitCollection.userInterfaceStyle : .light
                    guard button.traitCollection.userInterfaceStyle == buttonStyle,
                          self.modelValueButton.traitCollection.userInterfaceStyle == buttonStyle else {
                        finish("Handle button appearance"); return
                    }
                    let scroll = self.extrusionRailScroll
                    guard let column = find("workspace-rail-column", in: scroll), column.frame.height == scroll.bounds.height,
                          column.frame.width == WorkspaceStyle.touch else { finish("Missing shared icon column"); return }
                    for control in bar.arrangedSubviews where !control.isHidden {
                        guard let glyph = find("workspace-rail-glyph", in: control), let chip = find("workspace-rail-caption", in: control),
                              column.frame.contains(glyph.convert(glyph.bounds, to: scroll)),
                              column.frame.maxX + 4 <= chip.convert(chip.bounds, to: scroll).minX, !chip.bounds.isEmpty else {
                            finish("Contextual glyph or caption is outside its column"); return
                        }
                        if control.isUserInteractionEnabled, (control as? UIButton)?.isEnabled == true {
                            for part in [glyph, chip] {
                                let center = part.convert(CGPoint(x: part.bounds.midX, y: part.bounds.midY), to: self.workspace)
                                guard self.workspace.hitTest(center, with: nil) === control else { finish("Contextual action hit target missing"); return }
                            }
                        }
                    }
                    if finishMode == 0 { capture("face-selected") }
                    var lifted = false
                    var frames: [[Double]] = []
                    if finishMode == 0 {
                        let start = ProcessInfo.processInfo.systemUptime
                        self.session.onModelValue = { value in
                            presentValue?(value)
                            if let depth = value?.value, depth != frames.last?.last {
                                frames.append([ProcessInfo.processInfo.systemUptime - start, depth])
                            }
                        }
                    }
                    self.session.developmentSurfaceDrag(from: origin, to: [origin[0], origin[1], origin[2] + 5], source: .pencil,
                                                       pauseAndReverse: finishMode == 0) { drag in
                        if case .failure(let error) = drag { finish("Handle drag failed: " + error.description) }
                        lifted = true
                    }
                    wait("face handle drag", until: { lifted && self.handleRead == nil && form.handleEntryEnabled && self.modelValue?.valid == true &&
                        abs((self.modelValue?.value ?? 0) - 5) < 0.11 && self.canvas.displayingPreview && apply.isEnabled && !self.modellingInspectPending }) {
                        if finishMode == 0 {
                            self.session.onModelValue = presentValue
                            measurements.append(["face_drag_elapsed_seconds_and_depth_mm": frames])
                            guard frames.contains(where: { ($0.last ?? 0) > 6 }) else {
                                finish("The displayed handle missed the outward stroke before reversing"); return
                            }
                        }
                        func nextFace() {
                            self.session.command("select.clear") { _ in
                                wait("clear face", until: { self.state?.selection.isEmpty == true && self.pending.isEmpty }) {
                                    finishMode += 1
                                    selectFace(finishMode < 4)
                                }
                            }
                        }
                        if finishMode > 0 {
                            if finishMode == 1 { self.session.developmentSelectionTap(nil) { _ in } }
                            else if finishMode == 2 {
                                guard let chip = find("workspace-rail-caption", in: apply),
                                      self.workspace.hitTest(chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: self.workspace), with: nil) === apply
                                else { finish("Apply caption does not activate the same rail action"); return }
                                apply.sendActions(for: .touchUpInside)
                            }
                            else { self.browserButton.sendActions(for: .touchUpInside) }
                            wait("single accepted extrusion " + String(finishMode), until: {
                                !self.modellingEditing && self.state?.modelling?.timeline.count == initialCount + 1 && self.pending.isEmpty
                            }) {
                                self.session.command("edit.undo") { result in
                                    guard case .success = result else { finish("Undo rejected"); return }
                                    wait("one undo restores stock", until: { self.state?.modelling?.timeline.count == initialCount && self.pending.isEmpty }) { nextFace() }
                                }
                            }
                            return
                        }
                        func chooseResult() {
                            capture("face-preview")
                            button.sendActions(for: .touchUpInside)
                            wait("above-handle result menu", until: { self.resultPicker?.view.window != nil }) {
                                guard let picker = self.resultPicker, picker.traitCollection.userInterfaceStyle == self.workspace.traitCollection.userInterfaceStyle,
                                      picker.tableView.numberOfRows(inSection: 0) == 4,
                                      picker.view.convert(picker.view.bounds, to: self.workspace).maxY <= button.frame.midY,
                                      let options = form.fields.first(where: { $0.key == "operation" })?.options,
                                      let row = options.firstIndex(where: { $0.value == .string("cut") }) else { finish("Boolean result list misplaced or incomplete"); return }
                                capture("face-options")
                                picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
                                wait("Subtract preview", until: { form.handleEntryEnabled && form.params["operation"] == .string("cut") && self.canvas.displayingPreview }) {
                                    capture("face-subtract")
                                    cancel.sendActions(for: .touchUpInside)
                                    wait("cancel selected face", until: { !self.modellingEditing && self.pending.isEmpty && !self.canvas.displayingPreview }) {
                                        guard self.state?.modelling?.timeline.count == initialCount else { finish("Cancel changed stock"); return }
                                        nextFace()
                                    }
                                }
                            }
                        }
                        // Exercise the tightly fitted view as well as a framing
                        // with enough room for all four rows above the handle.
                        button.sendActions(for: .touchUpInside)
                        wait("result at top of viewport", until: { self.resultPicker?.view.window != nil }) {
                            guard let picker = self.resultPicker,
                                  picker.view.convert(picker.view.bounds, to: self.workspace).maxY <= button.frame.midY else {
                                finish("Near-edge result menu covered drag handle"); return
                            }
                            picker.dismiss(animated: false) {
                                self.session.command("view.navigate", params: ["motion": "zoom", "factor": 1.9]) { result in
                                    guard case .success = result else { finish("Could not reframe fixture"); return }
                                    self.session.command("view.navigate", params: ["motion": "pan", "delta": [0, 80],
                                        "viewport": [self.canvas.bounds.width, self.canvas.bounds.height]]) { result in
                                        guard case .success = result else { finish("Could not centre fixture"); return }
                                        wait("menu follows camera", until: { !button.isHidden && self.modelValue?.valid == true }) { chooseResult() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [("file.new", [:]), ("solid.box", ["body_name": "Compact stock", "length": "30 mm", "width": "25 mm", "height": "20 mm"]), ("view.tool_handles", ["enabled": true]), ("view.fit", [:])]
        func setup(_ index: Int) {
            guard index < fixture.count else { selectFace(true, dismissBeforeDrag: true); return }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                guard case .success = result else { finish("fixture failed"); return }; setup(index + 1)
            }
        }
        browserOpen = false; inspectorOpen = false; setup(0)
    }

    func startGroupedInspectorCheckIfReady() {
        guard active, groupedInspectorFrameReady, state != nil, !developmentCheckStarted,
              ProcessInfo.processInfo.arguments.contains("--grouped-inspector-check") else { return }
        developmentCheckStarted = true
        let expected = generation
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.active, self.generation == expected, self.groupedInspectorFrameReady, self.state != nil else {
                self.developmentCheckStarted = false
                return
            }
            self.checkGroupedInspectorOnDevice()
        }
    }

    /// Real evaluator warnings/errors on disposable documents, with native badges
    /// and diagnostic navigation. No library project is loaded or autosaved.
    private func checkFeatureDiagnosticsOnDevice() {
        // This driver also verifies diagnostic decoration in the optional
        // legacy feature listing. The ordinary browser driver covers hiding it.
        featuresInBrowser = true
        let started = Date().timeIntervalSince1970, expected = generation
        let savedStyle = overrideUserInterfaceStyle
        var finished = false, stages: [[String: Any]] = []
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        func finish(_ error: String? = nil) {
            guard !finished else { return }; finished = true
            gridAxesCheckAfterFrame = nil; overrideUserInterfaceStyle = savedStyle
            let report: [String: Any] = ["passed": error == nil, "error": error ?? "", "started_at": started,
                "completed_at": Date().timeIntervalSince1970, "stages": stages,
                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                "library_project_untouched": session.currentProject == nil,
                "coverage": "Real evaluator warnings/errors, production UIKit history/browser/inspector and synthetic activation on physical iPad; physical contacts unverified"]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("feature-diagnostics-check.json"), options: .atomic) }
            catch { NSLog("Feature diagnostic evidence failed: %@", String(describing: error)) }
            NSLog("Feature diagnostics check %@", error == nil ? "PASS" : "FAIL: " + (error ?? ""))
        }
        func wait(_ ready: @escaping () -> Bool, remaining: Int = 200, then next: @escaping () -> Void) {
            guard !finished else { return }
            guard active, generation == expected else { finish("Workspace lifecycle changed"); return }
            if ready() { next(); return }
            guard remaining > 0 else { finish("Native diagnostic state timed out"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(ready, remaining: remaining - 1, then: next) }
        }
        func button(_ id: String, in root: UIView? = nil) -> WorkspaceButton? {
            guard let root = root ?? view else { return nil }
            if root.accessibilityIdentifier == id { return root as? WorkspaceButton }
            return root.subviews.compactMap { button(id, in: $0) }.first
        }
        func descendant(_ id: String, in root: UIView?) -> UIView? {
            guard let root else { return nil }
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.compactMap { descendant(id, in: $0) }.first
        }
        func historyDiagnosticWidth() -> CGFloat {
            let toggle = button("workspace-feature-history-toggle")
            return descendant("workspace-tool-icon-surface", in: toggle)?.layer.borderWidth ??
                toggle?.configuration?.background.strokeWidth ?? 0
        }
        func capture(_ name: String, feature: ModellingPresentation.Feature? = nil) {
            view.layoutIfNeeded()
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do {
                guard let png = image.pngData() else { finish("Screenshot encoding failed"); return }
                let filename = "feature-diagnostics-" + name + ".png"
                try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
                stages.append(["name": name, "screenshot": filename, "status": status.text ?? "",
                    "feature": feature?.name ?? "", "severity": feature?.diagnosticSeverity?.rawValue ?? "none"])
            } catch { finish(String(describing: error)) }
        }
        func commands(_ values: [(String, [String: Any])], index: Int = 0, then next: @escaping () -> Void) {
            guard !finished else { return }
            guard index < values.count else { wait({ self.pending.isEmpty }, then: next); return }
            session.command(values[index].0, params: values[index].1) { result in
                if case .failure(let error) = result,
                   !(["sketch.delete", "sketch.finish"].contains(values[index].0) && ["evaluation", "unresolved_reference"].contains(error.code)) {
                    finish("Fixture step " + String(index) + ": " + error.description); return
                }
                commands(values, index: index + 1, then: next)
            }
        }
        func inspect(_ severity: FeatureDiagnosticSeverity, theme: UIUserInterfaceStyle, then next: @escaping () -> Void) {
            guard let feature = state?.modelling?.firstAttentionFeature, feature.diagnosticSeverity == severity else {
                finish("Evaluator did not publish the expected " + severity.rawValue); return
            }
            overrideUserInterfaceStyle = theme
            failure = nil; historyExpanded = false; featureHistory.setExpanded(false)
            browserOpen = false; inspectorOpen = false; relayoutPanels(); updateStatus()
            // Relayout updates availability/configurations after its first layout
            // pass. Measure the resulting button, not its previous title frame.
            view.layoutIfNeeded(); featureHistory.layoutIfNeeded()
            button("workspace-feature-history-toggle")?.layoutIfNeeded()
            let color = FeatureDiagnosticStyle.color(severity).resolvedColor(with: traitCollection)
            let toggle = button("workspace-feature-history-toggle")
            let caption = descendant("workspace-rail-caption", in: toggle)?.subviews.compactMap { $0 as? UILabel }.first
            guard let title = caption ?? toggle?.titleLabel else { finish("Missing History label"); return }
            let fittedWidth = title.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)).width
            guard !showToolLabels || fittedWidth <= title.bounds.width + 1 else {
                finish("History label needs " + String(describing: fittedWidth) + " points, has " + String(describing: title.bounds.width)); return
            }
            guard status.diagnosticSeverity == severity, status.text?.contains(feature.name) == true,
                  historyDiagnosticWidth() == 2 else {
                finish("Status or collapsed History lost its named severity indicator"); return
            }
            let name = severity.rawValue + (theme == .dark ? "-dark" : "-light")
            capture(name + "-collapsed", feature: feature)
            guard status.accessibilityActivate() else { finish("Diagnostic status is not actionable"); return }
            wait({ self.inspectorOpen && self.state?.selection.contains(where: { $0.type == "feature" && $0.id?.readout == String(feature.id) }) == true }) {
                self.view.layoutIfNeeded()
                guard self.modellingToken == nil, self.state?.sketch == nil,
                      let item = button("workspace-history-feature-" + String(feature.id)),
                      item.configuration?.background.strokeWidth == 2,
                      item.configuration?.background.strokeColor?.resolvedColor(with: self.traitCollection).isEqual(color) == true,
                      item.accessibilityValue?.contains(FeatureDiagnosticStyle.label(severity)) == true else {
                    finish("Affected feature was not visibly marked or details opened an editor"); return
                }
                capture(name + "-details", feature: feature)
                self.browserOpen = true; self.inspectorOpen = false; self.collapsed.removeAll(); self.updateRows(); self.relayoutPanels()
                guard let index = self.visibleRows.firstIndex(where: { $0.entity?.type == "feature" && $0.entity?.id?.readout == String(feature.id) }) else {
                    finish("Affected feature is missing from Model"); return
                }
                let path = IndexPath(row: index, section: 1)
                self.table.scrollToRow(at: path, at: .middle, animated: false); self.table.layoutIfNeeded()
                guard let cell = self.table.cellForRow(at: path), let content = cell.contentConfiguration as? UIListContentConfiguration,
                      content.secondaryText == FeatureDiagnosticStyle.label(severity), cell.backgroundConfiguration?.strokeWidth == 2 else {
                    finish("Model row lost its severity label or outline"); return
                }
                capture(name + "-model", feature: feature); next()
            }
        }
        let warningFixture: [(String, [String: Any])] = [
            ("file.new", [:]), ("sketch.create", ["plane":"XY","name":"Base outline"]),
            ("sketch.rectangle.two_point", ["p0":[0,0],"p1":[40,20]]), ("sketch.finish", [:]),
            ("solid.extrude", ["distance":"10 mm","name":"Extrude1","body_name":"Base"]),
            ("sketch.create", ["plane":["face":[10,10,10]],"name":"Stand Base","project_edges":false]),
            ("sketch.rectangle.two_point", ["p0":[2,2],"p1":[8,8]]), ("sketch.finish", [:]),
            ("sketch.edit", ["sketch":"Base outline"]), ("sketch.delete", ["entities":["l2"]]),
            ("sketch.line", ["points":[[40,0],[40,20]]]), ("sketch.finish", [:]),
            ("timeline.edit", ["feature":"Extrude1","set":["profiles":[["point":[10,10]]]]]), ("view.fit", [:])]
        let errorFixture: [(String, [String: Any])] = [
            ("file.new", [:]), ("solid.box", ["length":10,"width":10,"height":10,"body_name":"Stock"]),
            ("solid.remove", ["bodies":["Stock"]]),
            ("solid.box", ["corner":[30,0,0],"length":2,"width":3,"height":4,"body_name":"Independent","operation":"new"]),
            ("timeline.delete", ["feature":1]), ("view.fit", [:])]
        guard session.currentProject == nil else { finish("Diagnostic loaded a library project"); return }
        commands(warningFixture) {
            inspect(.warning, theme: .light) {
                inspect(.warning, theme: .dark) {
                    commands(errorFixture) {
                        inspect(.error, theme: .light) {
                            inspect(.error, theme: .dark) {
                                commands([("edit.undo", [:])]) {
                                    wait({ self.state?.modelling?.attentionFeatures.isEmpty == true }) {
                                        self.failure = nil; self.updateStatus(); self.updateAvailability()
                                        guard historyDiagnosticWidth() < 2 else {
                                            finish("Repaired model kept its History indicator"); return
                                        }
                                        capture("repaired"); finish()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { if !finished { finish("Diagnostic timed out") } }
    }

    /// Production repair controls on a disposable changed-face fixture. No library
    /// project is loaded or autosaved; software input is separate from physical Pencil.
    private func checkSketchAttachmentOnDevice() {
        let expected = generation
        var finished = false
        var stages: [String] = []
        func finish(_ failure: String? = nil) {
            guard !finished else { return }; finished = true
            gridAxesCheckAfterFrame = nil
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["passed": failure == nil, "error": failure ?? "", "stages": stages,
                    "library_project_untouched": session.currentProject == nil,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "coverage": "Production UIKit repair action, visual face picking through synthetic Pencil input, preview, Cancel, Apply, undo/redo and extrusion on physical iPad. Physical Pencil delivery unverified."]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("sketch-attachment-check.json"), options: .atomic)
            } catch { NSLog("Attachment evidence failed: %@", String(describing: error)) }
        }
        func wait(_ ready: @escaping () -> Bool, remaining: Int = 150, then action: @escaping () -> Void) {
            guard !finished, active, generation == expected else { return }
            if ready() { action(); return }
            guard remaining > 0 else { finish("Timed out waiting for attachment state"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(ready, remaining: remaining - 1, then: action) }
        }
        func control(_ id: String, in root: UIView? = nil) -> UIButton? {
            guard let root = root ?? view else { return nil }
            if root.accessibilityIdentifier == id { return root as? UIButton }
            return root.subviews.compactMap { control(id, in: $0) }.first
        }
        func capture(_ stage: String, then next: @escaping () -> Void) {
            view.layoutIfNeeded()
            gridAxesCheckAfterFrame = {
                guard !finished else { return }
                do {
                    let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let surface: UIView = self.view.window ?? self.view
                    let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                    guard let png = image.pngData() else { finish("Missing screenshot pixels"); return }
                    try png.write(to: directory.appendingPathComponent("attachment-" + stage + ".png"), options: .atomic)
                    stages.append(stage); next()
                } catch { finish(String(describing: error)) }
            }
            session.command("view.grid", params: ["visible":gridVisible])
        }
        func chooseFace(then next: @escaping () -> Void) {
            wait({ self.modellingInspector?.handleEntryEnabled == true && control("workspace-model-select-plane")?.isEnabled == true }) {
                guard let form = self.modellingInspector, form.fields.contains(where: { $0.kind == "face_pick" }),
                      let button = control("workspace-model-select-plane"), button.menu == nil else {
                    finish("Visual face picker missing or exposes a face list"); return
                }
                button.sendActions(for: .touchUpInside)
                wait({ self.modellingInspector?.handleEntryEnabled == true && self.modellingInspector?.params["plane"] == .null && !self.canvas.displayingPreview }) {
                    capture("picking-" + String(stages.count)) {
                        self.session.developmentSketchTap([10,10,10]) { result in
                            guard case .success = result else { finish("Viewport face tap failed"); return }
                            self.session.command("view.grid", params: ["visible":self.gridVisible]) { _ in
                                self.session.refreshWorkspace()
                                wait({ self.modellingInspector?.params["plane"] != .null && control("workspace-model-apply")?.isEnabled == true && self.inspectorOpen }) {
                                    if self.keyboardTop != nil || self.presentedViewController != nil { finish("Face picking opened a keyboard or list"); return }
                                    next()
                                }
                            }
                        }
                    }
                }
            }
        }
        func exercise(_ sketch: UInt64) {
            guard let row = state?.rows.first(where: { $0.id == "feature:" + String(sketch) }),
                  browserMenu(row).children.contains(where: { $0.title == NativeText.value("ui.ipados.attachment.repair") }) else {
                finish("Sketch context menu repair action missing"); return
            }
            session.selectEntity(["type":"feature", "id":sketch], additive: false) { result in
                guard case .success = result else { finish("Cannot select repair sketch"); return }
                self.inspectorOpen = true; self.browserOpen = false; self.rebuildInspector(); self.relayoutPanels()
                // selectEntity completes before publishing its workspace. Wait
                // for Properties to receive that actual selection before using it.
                wait({ self.state?.selection.contains(where: { $0.type == "feature" && $0.id?.readout == String(sketch) }) == true && control("workspace-repair-sketch-attachment") != nil }) {
                    guard let repair = control("workspace-repair-sketch-attachment") else { finish("Sketch properties repair action missing"); return }
                    repair.sendActions(for: .touchUpInside)
                    wait({ self.modellingToken != nil && self.modellingInspector != nil }) {
                        if control("workspace-model-apply")?.isEnabled != false { finish("Repair silently accepted an unselected face"); return }
                        capture("choose-face") {
                            chooseFace {
                                capture("preview") {
                                    control("workspace-model-cancel")?.sendActions(for: .touchUpInside)
                                    wait({ self.modellingToken == nil && !self.modellingStarting }) {
                                        guard let row = self.state?.rows.first(where: { $0.id == "feature:" + String(sketch) }),
                                              self.state?.modelling?.timeline.first(where: { $0.id == sketch })?.warning != nil,
                                              let repair = self.browserMenu(row).children.first(where: { $0.title == NativeText.value("ui.ipados.attachment.repair") }) else {
                                            finish("Cancel changed the original attachment"); return
                                        }
                                        repair.action?()
                                        wait({ self.modellingToken != nil && self.modellingInspector != nil }) {
                                            chooseFace {
                                                control("workspace-model-apply")?.sendActions(for: .touchUpInside)
                                                wait({ self.modellingToken == nil && self.state?.modelling?.timeline.first(where: { $0.id == sketch })?.warning == nil }) {
                                                    capture("repaired") {
                                                        self.session.command("edit.undo") { _ in
                                                            wait({ self.state?.modelling?.timeline.first(where: { $0.id == sketch })?.warning != nil }) {
                                                                self.session.command("edit.redo") { _ in
                                                                    wait({ self.state?.modelling?.timeline.first(where: { $0.id == sketch })?.warning == nil }) {
                                                                        self.session.command("solid.extrude", params: ["sketch":sketch,"distance":"18.8 mm","operation":"new"]) { result in
                                                                            guard case .success = result else { finish("Extrusion after repair failed"); return }
                                                                            wait({ self.state?.modelling?.timeline.count == 4 }) {
                                                                                capture("extruded") { finish() }
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [
            ("file.new", [:]), ("sketch.create", ["plane":"XY","name":"Base outline"]),
            ("sketch.rectangle.two_point", ["p0":[0,0],"p1":[40,20]]), ("sketch.finish", [:]),
            ("solid.extrude", ["distance":"10 mm","name":"Extrude1","body_name":"Base"]),
            ("sketch.create", ["plane":["face":[10,10,10]],"name":"Stand Base","project_edges":false]),
            ("sketch.rectangle.two_point", ["p0":[2,2],"p1":[8,8]]), ("sketch.finish", [:]),
            ("sketch.edit", ["sketch":"Base outline"]), ("sketch.delete", ["entities":["l2"]]),
            ("sketch.line", ["points":[[40,0],[40,20]]]), ("sketch.finish", [:]),
            ("timeline.edit", ["feature":"Extrude1","set":["profiles":[["point":[10,10]]]]]), ("view.isometric", [:]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard !finished else { return }
            guard index < fixture.count else {
                wait({ self.state?.modelling?.timeline.first(where: { $0.name == "Stand Base" })?.warning != nil && self.pending.isEmpty }) {
                    if let sketch = self.state?.modelling?.timeline.first(where: { $0.name == "Stand Base" })?.id { exercise(sketch) }
                    else { finish("Fixture sketch unavailable") }
                }; return
            }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                // Removing a side temporarily opens the base profile; finishing
                // the redraw exposes its old profile certificate. Both commands
                // have committed, but native scene validation reports the expected
                // evaluation failure until the following repair command.
                if case .failure(let error) = result,
                   !([9, 11].contains(index) && ["evaluation", "unresolved_reference"].contains(error.code)) {
                    finish("Fixture step " + String(index) + ": " + error.code + ": " + error.message); return
                }
                prepare(index + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 50) { if !finished { finish("Attachment diagnostic timed out") } }
        prepare(0)
    }

    /// Real UIKit sizing, scrolling and completion on a disposable native sketch.
    private func checkSketchProjectionOnDevice() {
        let expected = generation
        var issues: [String] = []
        var finished = false
        func report() {
            guard !finished else { return }; finished = true
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let data = try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                    "scope": "Main viewport source/curve/centre selection with synthetic Pencil events, deselection, All Geometry, Construction and undo/redo. No physical Pencil input.",
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"], options: [.prettyPrinted, .sortedKeys])
                try data.write(to: directory.appendingPathComponent("sketch-projection-visual-check.json"), options: .atomic)
            } catch { print("Projection report failed: \(error)") }
        }
        func wait(_ ready: @escaping () -> Bool, _ remaining: Int = 100, then action: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() { action(); return }
            guard remaining > 0 else { issues.append("Timed out waiting for projection publication"); report(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(ready, remaining - 1, then: action) }
        }
        func capture(_ name: String) {
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = self.view.window ?? self.view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                if let png = image.pngData() { try png.write(to: directory.appendingPathComponent("projection-" + name + ".png"), options: .atomic) }
            } catch { issues.append("Capture failed: \(error)") }
        }
        func tap(_ world: [Double], count: Int, then action: @escaping () -> Void) {
            session.developmentSketchTap(world) { result in
                guard case .success = result else { issues.append("Pencil reference tap failed"); report(); return }
                self.session.command("view.grid", params: ["visible": self.gridVisible]) { _ in
                    wait({ self.sketchInput?.projection?.selected.count == count }, then: action)
                }
            }
        }
        func exercise() {
            showSketchProjection()
            wait({ self.sketchInput?.projection != nil && self.canvas.isUserInteractionEnabled }) {
                if !self.scrim.isHidden { issues.append("Projection canvas is blocked by a modal scrim") }
                // Select the source and its circle directly in the production viewport.
                tap([-12,4,0], count: 1) {
                    if self.sketchInput?.projection?.name != "Mounting guides" { issues.append("Visual source selection failed") }
                    tap([-12,0,0], count: 2) {
                        self.view.layoutIfNeeded(); capture("visual-picks")
                        // Tapping the centre again removes just that point reference.
                        tap([-12,0,0], count: 1) {
                            self.projectionAction("all")
                            wait({ self.sketchInput?.projection?.selected.count == 2 }) {
                                self.view.layoutIfNeeded(); capture("visual-all")
                                self.confirmProjection()
                                wait({ self.sketchInput?.projection == nil && self.state?.sketch?.projection_links?.count == 2 }) {
                                    if self.state?.sketch?.profiles.isEmpty != true { issues.append("Construction geometry formed a profile") }
                                    self.session.command("edit.undo") { _ in
                                        wait({ self.state?.sketch?.curves.isEmpty == true }) {
                                            self.session.command("edit.redo") { _ in
                                                wait({ self.state?.sketch?.projection_links?.count == 2 }) {
                                                    capture("visual-projected"); report()
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [("file.new", [:]), ("sketch.create", ["plane":"XY", "name":"Earlier rectangle"]),
            ("sketch.rectangle.two_point", ["p0":[-25,-15], "p1":[25,15]]), ("sketch.finish", [:]),
            ("sketch.create", ["plane":"XY", "name":"Mounting guides"]),
            ("sketch.circle.center", ["center":[-12,0], "radius":4]), ("sketch.circle.center", ["center":[12,0], "radius":4]),
            ("sketch.finish", [:]), ("sketch.create", ["plane":"XY", "offset":10, "name":"New sketch"]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard index < fixture.count else { wait({ self.state?.sketch?.name == "New sketch" && self.pending.isEmpty }, then: exercise); return }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                guard case .success = result else { issues.append("Fixture failed"); report(); return }
                prepare(index + 1)
            }
        }
        prepare(0)
    }

    /// Live source selection and the shared radius handle over a disposable sketch.
    /// Software contacts do not claim physical Pencil or finger coverage.
    private func checkSketchFilletOnDevice() {
        let expected = generation
        let savedEdges = edgeToolsOnSelection, savedCompact = compactInspector, savedHandles = directHandles
        let savedControls = compactToolControls
        edgeToolsOnSelection = true; compactInspector = true; directHandles = true; compactToolControls = true
        var issues: [String] = []
        var finished = false
        func buttons(_ view: UIView) -> [WorkspaceButton] {
            (view as? WorkspaceButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
        }
        func button(_ title: String) -> WorkspaceButton? {
            guard let form = modellingInspector else { return nil }
            return buttons(form.footer).first { $0.configuration?.title == WorkspaceStyle.text(title) }
        }
        func count() -> Int {
            guard case .array(let edges) = modellingInspector?.params["edges"] else { return 0 }; return edges.count
        }
        func ready(_ edges: Int) -> Bool {
            modellingToken != nil && count() == edges && modelValue?.valid == true && canvas.displayingPreview &&
                button("apply")?.isEnabled == true && modellingPreviewQueue.active == nil && !modellingInspectPending && pending.isEmpty
        }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            if ["two-edges", "three-edges", "dragged", "preview"].contains(name),
               modellingInspector?.minimal != true || inspectorPanel.frame.height > 260 || inspectorPanel.frame.width > 320.5 {
                issues.append("Fillet controls cover too much of the sketch: \(inspectorPanel.frame)")
            }
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                if let png = image.pngData() { try png.write(to: directory.appendingPathComponent("sketch-fillet-" + name + ".png"), options: .atomic) }
            } catch { issues.append("capture: \(error)") }
        }
        func finish() {
            guard !finished else { return }; finished = true
            edgeToolsOnSelection = savedEdges; compactInspector = savedCompact; directHandles = savedHandles; compactToolControls = savedControls
            session.command("view.tool_handles", params: ["enabled": savedHandles])
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["passed": issues.isEmpty, "issues": issues,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "at": ISO8601DateFormatter().string(from: Date()),
                    "coverage": "Sketch edge selection stays in Select, explicit Fillet preview/handle, add third edge, deselect/reselect during preview, radius drag, numeric radius, Cancel, Apply, Undo/Redo and legacy preference; synthetic contacts"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("sketch-fillet-check.json"), options: .atomic)
            } catch { print("Sketch fillet report failed: \(error)") }
            print("Sketch fillet check " + (issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")))
        }
        func wait(_ stage: String, remaining: Int = 150, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: next); return }
            guard remaining > 0 else { issues.append("timed out: " + stage); capture("failed"); finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(stage, remaining: remaining - 1, until: ready, then: next) }
        }
        func tap(_ world: [Double], _ next: @escaping () -> Void) {
            session.developmentSketchTap(world) { result in
                guard case .success = result else { issues.append("source edge tap failed"); finish(); return }
                self.session.refreshWorkspace(); next()
            }
        }
        func verifySelectionOnly() -> Bool {
            guard !modellingEditing, !numericEditing, transformDraft == nil,
                  state?.active_tool == "select", !canvas.displayingPreview else {
                issues.append("sketch edge selection automatically opened Fillet")
                capture("unexpected-fillet"); finish(); return false
            }
            return true
        }
        func applyAndHistory() {
            guard let apply = button("apply") else { issues.append("Apply missing"); finish(); return }
            apply.sendActions(for: .touchUpInside)
            wait("Apply two corners", until: { self.modellingToken == nil && self.state?.sketch?.curves.count == 6 && !self.canvas.displayingPreview }) {
                if self.inspectorOpen { issues.append("Apply reopened Properties") }
                capture("applied")
                self.run("edit.undo")
                wait("Undo", until: { self.state?.sketch?.curves.count == 4 && self.pending.isEmpty }) {
                    self.edgeToolsOnSelection = false
                    tap([0,-20,0]) {
                        tap([-30,0,0]) {
                            wait("legacy selection", until: { self.state?.selection.count == 2 && self.pending.isEmpty }) {
                                if self.modellingToken != nil { issues.append("legacy preference automatically opened Fillet") }
                                self.setTool("sketch.fillet")
                                wait("legacy form", until: { self.transformDraft?.fillet != nil }) {
                                    self.cancelTransform(); self.edgeToolsOnSelection = true
                                    self.run("edit.redo")
                                    wait("Redo", until: { self.state?.sketch?.curves.count == 6 && self.pending.isEmpty }) { capture("redo"); finish() }
                                }
                            }
                        }
                    }
                }
            }
        }
        func numericRadius() {
            guard let token = modellingToken, let form = modellingInspector else { issues.append("live editor missing"); finish(); return }
            var params = form.params; params["radius"] = .string("6 mm")
            session.requestModelling(action: "inspect", token: token, params: params) { result in
                guard case .success(let model) = result else { issues.append("numeric radius failed"); finish(); return }
                form.contextRefreshed(model); self.evaluateModelling(form.params, submission: .preview)
                wait("numeric radius preview", until: { ready(3) && abs((self.modelValue?.value ?? 0) - 6) < 0.0001 }) {
                    capture("preview"); applyAndHistory()
                }
            }
        }
        func growSelection() {
            tap([0,20,0]) {
                wait("three source edges", until: { ready(3) }) {
                    capture("three-edges")
                    tap([0,20,0]) {
                        wait("edge deselection", until: { ready(2) }) {
                            tap([0,20,0]) {
                                wait("edge reselection", until: { ready(3) }) {
                                    let radius = self.modelValue?.value ?? 2
                                    let start = [-30 + radius / sqrt(2), -20 + radius / sqrt(2), 0.0]
                                    let end = [-30 + 4 / sqrt(2), -20 + 4 / sqrt(2), 0.0]
                                    self.session.developmentSurfaceDrag(from: start, to: end, source: .pencil) { result in
                                        guard case .success = result else { issues.append("radius handle drag failed"); finish(); return }
                                        wait("radius drag preview", until: { ready(3) && abs((self.modelValue?.value ?? 0) - 4) < 0.05 }) {
                                            capture("dragged"); numericRadius()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        func exercise() {
            browserOpen = false; inspectorOpen = false; relayoutPanels(); capture("before")
            tap([0,-20,0]) {
                wait("first source edge", until: { self.state?.selection.count == 1 && self.pending.isEmpty }) {
                    guard verifySelectionOnly() else { return }
                    tap([-30,0,0]) {
                        wait("two selected edges", until: { self.state?.selection.count == 2 && self.pending.isEmpty }) {
                            guard verifySelectionOnly() else { return }; capture("selected")
                            tap([0,20,0]) {
                                wait("three selected edges", until: { self.state?.selection.count == 3 && self.pending.isEmpty }) {
                                    guard verifySelectionOnly() else { return }
                                    tap([0,20,0]) {
                                        wait("deselect third edge", until: { self.state?.selection.count == 2 && self.pending.isEmpty }) {
                                            guard verifySelectionOnly() else { return }
                                            self.setTool("sketch.fillet")
                                            wait("explicit two-edge preview and handle", until: { ready(2) }) {
                                                capture("two-edges")
                                                guard let cancel = button("cancel") else { issues.append("Cancel missing"); finish(); return }
                                                cancel.sendActions(for: .touchUpInside)
                                                wait("Cancel", until: { self.modellingToken == nil && !self.canvas.displayingPreview }) {
                                                    if self.inspectorOpen { issues.append("Cancel reopened Properties") }
                                                    if self.state?.sketch?.curves.count != 4 { issues.append("Cancel authored geometry") }
                                                    guard verifySelectionOnly() else { return }
                                                    self.setTool("sketch.fillet")
                                                    wait("reopen explicit Fillet", until: { ready(2) }, then: growSelection)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [("file.new", [:]), ("view.tool_handles", ["enabled":true]),
            ("sketch.create", ["plane":"XY"]), ("sketch.rectangle.two_point", ["p0":[-30,-20], "p1":[30,20], "connect":false]),
            ("tool.set", ["tool":"select"]), ("select.multiple", ["enabled":true]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard index < fixture.count else {
                wait("fixture", until: { self.state?.sketch?.curves.count == 4 && self.pending.isEmpty }, then: exercise); return
            }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                guard case .success = result else { issues.append("fixture failed"); finish(); return }; prepare(index + 1)
            }
        }
        prepare(0)
    }

    func checkToolMenusOnDevice() {
        var issues: [String] = []
        func titles(_ menu: UIMenu) -> [String] {
            guard menu.title != QuickAccessText.text("add") else { return [] }
            return menu.children.flatMap { child -> [String] in
                if let submenu = child as? UIMenu { return titles(submenu) }
                return [child.title]
            }
        }
        func ready(_ remaining: Int = 100) {
            guard projectsStartupReady, pending.isEmpty, state?.assembly?.tools.isEmpty == false else {
                guard remaining > 0 else { print("Tool menus check FAIL: startup timeout"); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { ready(remaining - 1) }; return
            }
            rebuildMenus(); view.layoutIfNeeded()
            let controls = rail.arrangedSubviews.compactMap { $0 as? WorkspaceButton }.filter { !$0.isHidden }
            let actual = controls.flatMap { button in button.menu.map(titles) ?? [button.accessibilityLabel ?? ""] }
            let tools = (state?.modelling?.tools ?? []) + (state?.assembly?.tools ?? [])
            let expected = Dictionary(grouping: tools, by: { ModellingText.label($0.label) })
            for (title, entries) in expected where actual.filter({ $0 == title }).count != entries.count {
                issues.append(title + ": expected \(entries.count), found \(actual.filter { $0 == title }.count)")
            }
            let menus = controls.compactMap { button -> [String: Any]? in
                guard let menu = button.menu else { return nil }
                return ["title": button.accessibilityLabel ?? "", "commands": titles(menu)]
            }
            guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let captures = [("assemble", assemblyButton), ("modify", modifyButton), ("pattern", patternButton), ("create", modellingButton), ("overflow", toolsMoreButton)]
                .filter { controls.contains($0.1) }
            let browserWasOpen = browserOpen
            let query = "menu focus check"
            func fromFind(_ activate: @escaping () -> Void) {
                if !browserOpen { toggleBrowser() }
                if browserSearchOpen { browserSearchField.becomeFirstResponder() } else { toggleBrowserSearch() }
                browserSearchField.text = query
                browserSearchField.sendActions(for: .editingChanged)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if !self.browserSearchField.isFirstResponder { issues.append("Find did not accept intentional text entry") }
                    activate()
                }
            }
            func checkKeyboard(_ step: String) {
                if self.keyboardTop != nil || self.textEntryActive { issues.append(step + ": keyboard or field stayed active") }
                if self.browserSearchOpen && self.browserSearchField.text != query { issues.append(step + ": lost Find query") }
            }
            func finish() {
                self.dismissBrowserSearch()
                if !browserWasOpen { self.toggleBrowser() }
                do {
                    try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues, "menus": menus,
                        "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                        "screenshots": captures.map { "tool-menus-" + $0.0 + ".png" },
                        "coverage": "UIKit tool menus and View from idle and focused Find; synthetic activation"], options: [.prettyPrinted, .sortedKeys])
                        .write(to: directory.appendingPathComponent("tool-menus-check.json"), options: .atomic)
                } catch { issues.append("Report: \(error)") }
                print("Tool menus check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
            }
            func checkView() {
                self.showViewControls(animated: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard let panel = self.viewControlsPopover else { issues.append("View did not present"); finish(); return }
                    checkKeyboard("View")
                    panel.dismiss(animated: false) { checkKeyboard("View dismissed"); finish() }
                }
            }
            func checkMenu(_ name: String, _ button: WorkspaceButton, next: @escaping () -> Void) {
                if #available(iOS 17.4, *) { button.performPrimaryAction() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if !button.isHeld { issues.append(name + ": menu did not present") }
                    checkKeyboard(name)
                    let surface: UIView = self.view.window ?? self.view
                    let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                    do { try image.pngData()?.write(to: directory.appendingPathComponent("tool-menus-" + name + ".png"), options: .atomic) }
                    catch { issues.append("Capture: \(error)") }
                    button.contextMenuInteraction?.dismissMenu()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        checkKeyboard(name + " dismissed")
                        next()
                    }
                }
            }
            func capture(_ index: Int) {
                guard captures.indices.contains(index) else { fromFind(checkView); return }
                let (name, button) = captures[index]
                let activate = { checkMenu(name, button) { capture(index + 1) } }
                if button === toolsMoreButton { fromFind(activate) } else { activate() }
            }
            capture(0)
        }
        ready()
    }

    func checkQuickAccessOnDevice() {
        guard let railQuickAccess, let navigationQuickAccess,
              let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        var issues: [String] = []
        func capture(_ name: String) {
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do {
                try image.pngData()?.write(to: directory.appendingPathComponent("quick-access-" + name + ".png"), options: .atomic)
            } catch { issues.append("Capture: \(error)") }
        }
        railQuickAccess.developmentCheck(capture: { capture("tools-" + $0) }) { left in
            issues += left.map { "Tools: " + $0 }
            navigationQuickAccess.developmentCheck(capture: { capture("navigation-" + $0) }) { right in
                issues += right.map { "Navigation: " + $0 }
                let savedHoldInMore = self.holdInMore
                let restore = navigationQuickAccess.developmentPreserveLayout(overflowID: "view.top")
                self.holdInMore = false; self.rebuildNavigationMore()
                if self.navigationMoreButton.menu == nil || !self.navigationMoreButton.showsMenuAsPrimaryAction {
                    issues.append("More: legacy menu preference did not restore the previous menu")
                }
                self.holdInMore = true; self.rebuildNavigationMore()
                self.showNavigationMore(animated: false)
                guard let popup = self.navigationOverflow else {
                    restore(); self.holdInMore = savedHoldInMore; self.rebuildNavigationMore()
                    print("Quick access FAIL: More did not open"); return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    popup.developmentCheck(capture: capture) { overflow in
                        issues += overflow.map { "More: " + $0 }
                        popup.dismiss(animated: false)
                        restore(); self.holdInMore = savedHoldInMore; self.rebuildNavigationMore()
                        do {
                            try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                                "coverage": "Synthetic production drag and More context-menu/add paths on physical iPad; no physical contacts"])
                                .write(to: directory.appendingPathComponent("quick-access-check.json"), options: .atomic)
                        } catch { print("Quick access report failed: \(error)") }
                        print("Quick access check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
                    }
                }
            }
        }
    }

    func checkSketchToolbarOnDevice() {
        let expected = generation
        let savedAppearance = appearance
        let variants = [(2, "select"), (2, "sketch.line"),
                        (1, "sketch.spline.fit_point"), (1, "sketch.delete"), (2, "sketch.delete"), (1, "select"), (2, "select")]
        var issues: [String] = []
        var finished = false
        func report() {
            guard !finished else { return }; finished = true
            appearance = savedAppearance
            applyAppearance(); configureChrome(); updateAvailability(); view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let data = try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues, "variants": variants.count,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"], options: [.prettyPrinted, .sortedKeys])
                try data.write(to: directory.appendingPathComponent("sketch-toolbar-check.json"), options: .atomic)
            } catch { print("Sketch toolbar report failed: \(error)") }
            print("Sketch toolbar check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func waitForFinish(_ remaining: Int = 100) {
            guard active, generation == expected, !finished else { return }
            if state?.sketch == nil && pending.isEmpty { report(); return }
            guard remaining > 0 else { issues.append("Finish sketch button did not exit the sketch"); report(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForFinish(remaining - 1) }
        }
        func waitForTool(_ tool: String, remaining: Int = 100, then action: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if state?.sketch != nil && state?.active_tool == tool && pending.isEmpty && presentedViewController == nil { action(); return }
            guard remaining > 0 else { issues.append("workspace did not publish tool: \(tool)"); report(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForTool(tool, remaining: remaining - 1, then: action) }
        }
        func check(_ index: Int) {
            guard active, generation == expected, !finished else { return }
            guard index < variants.count else {
                finishSketchButton.sendActions(for: .touchUpInside); waitForFinish(); return
            }
            let (style, tool) = variants[index]
            appearance = style
            applyAppearance(); configureChrome()
            session.command("tool.set", params: ["tool": tool]) { result in
                guard case .success = result else { issues.append("tool selection failed: \(tool)"); report(); return }
                waitForTool(tool) {
                    self.updateAvailability(); self.view.setNeedsLayout(); self.view.layoutIfNeeded()
                    self.railScroll.layoutIfNeeded()
                    issues += self.rail.developmentIssues()
                    issues += self.navigationActions.developmentIssues()
                    issues += self.historyActions.developmentIssues()
                    if self.finishSketchButton.isHidden || !self.finishSketchButton.isEnabled {
                        issues.append("completion unavailable: \(index)")
                    }
                    if self.compactChrome {
                        self.railScroll.setContentOffset(CGPoint(x: 0, y: max(0, self.railScroll.contentSize.height - self.railScroll.bounds.height)), animated: false)
                        let frame = self.finishSketchButton.convert(self.finishSketchButton.bounds, to: self.top)
                        if !self.top.bounds.contains(frame) || frame.height < 44 || self.finishSketchButton.accessibilityLabel != SketchText.text("finish") {
                            issues.append("labelled completion is outside header: \(index)")
                        }
                        for button in self.rail.arrangedSubviews.compactMap({ $0 as? WorkspaceButton }) where !button.isHidden {
                            if button.configuration?.image == nil || button.configuration?.title != nil || button.bounds.height < 44 || button.bounds.height > 52 {
                                issues.append("icon rail has a missing icon or wrapped title: \(button.accessibilityLabel ?? "")")
                            }
                        }
                        let point = self.finishSketchButton.convert(CGPoint(x: self.finishSketchButton.bounds.midX, y: self.finishSketchButton.bounds.midY), to: self.workspace)
                        if self.workspace.hitTest(point, with: nil) !== self.finishSketchButton { issues.append("completion cannot be tapped: \(index)") }
                    }
                    do {
                        let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        let surface: UIView = self.view.window ?? self.view
                        let capture = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                        if let png = capture.pngData() { try png.write(to: directory.appendingPathComponent("sketch-toolbar-\(index).png"), options: .atomic) }
                    } catch { issues.append("capture failed: \(error)") }
                    check(index + 1)
                }
            }
        }
        func checkCircleDrawing() {
            let drawings: [(String, [[Double]])] = [
                ("sketch.circle.two_point", [[2, 4, 0], [8, 4, 0]]),
                ("sketch.circle.three_point", [[12, 12, 0], [18, 12, 0], [15, 15, 0]])
            ]
            func waitForCurves(_ count: Int, remaining: Int = 100, then action: @escaping () -> Void) {
                guard active, generation == expected, !finished else { return }
                if state?.sketch?.curves.count == count && pending.isEmpty { action(); return }
                guard remaining > 0 else { issues.append("circle drawing/history did not publish \(count) curves"); report(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForCurves(count, remaining: remaining - 1, then: action) }
            }
            func tap(_ points: [[Double]], index: Int = 0, then action: @escaping () -> Void) {
                guard index < points.count else { action(); return }
                session.developmentSketchTap(points[index]) { result in
                    guard case .success = result else { issues.append("circle Pencil placement failed: \(result)"); report(); return }
                    self.session.command("view.grid", params: ["visible": self.gridVisible]) { result in
                        guard case .success = result else { issues.append("circle publication failed"); report(); return }
                        tap(points, index: index + 1, then: action)
                    }
                }
            }
            func draw(_ index: Int) {
                guard index < drawings.count else { check(0); return }
                let (tool, points) = drawings[index]
                let before = state?.sketch?.curves.count ?? 0
                setTool(tool)
                waitForTool(tool) {
                    tap(points) {
                        waitForCurves(before + 1) {
                            if self.state?.sketch?.curves.last?.type != "circle" || self.state?.sketch?.solved != true {
                                issues.append("circle variant did not create a solved native circle")
                            }
                            do {
                                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                                let surface: UIView = self.view.window ?? self.view
                                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                                try image.pngData()?.write(to: directory.appendingPathComponent("sketch-toolbar-circle-drawn-\(index).png"), options: .atomic)
                            } catch { issues.append("circle drawing capture: \(error)") }
                            self.session.command("edit.undo") { result in
                                guard case .success = result else { issues.append("circle undo failed"); report(); return }
                                waitForCurves(before) {
                                    self.session.command("edit.redo") { result in
                                        guard case .success = result else { issues.append("circle redo failed"); report(); return }
                                        waitForCurves(before + 1) { draw(index + 1) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            draw(0)
        }
        func checkToolFamily(_ family: SketchToolFamily, then next: @escaping () -> Void) {
            let name = SketchText.text(family.labelKey)
            guard let button = sketchQuickTools.first(where: { $0.0 == family.defaultTool })?.1 else {
                issues.append("missing \(name) button"); report(); return
            }
            func waitForMenu(_ remaining: Int = 100, then action: @escaping (BrowserActionController) -> Void) {
                guard active, generation == expected, !finished else { return }
                if let navigation = presentedViewController as? UINavigationController,
                   let picker = navigation.viewControllers.first as? BrowserActionController,
                   !navigation.isBeingPresented { action(picker); return }
                guard remaining > 0 else { issues.append("second \(name) press did not open choices"); report(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForMenu(remaining - 1, then: action) }
            }
            func choose(_ index: Int) {
                guard index < family.tools.count else {
                    setTool("select")
                    waitForTool("select") {
                        button.sendActions(for: .touchUpInside)
                        waitForTool(family.defaultTool) {
                            if self.presentedViewController != nil { issues.append("returning to \(name) opened choices instead of its default") }
                            next()
                        }
                    }
                    return
                }
                let revision = state?.geometry_revision
                button.sendActions(for: .touchUpInside)
                waitForMenu { picker in
                    if picker.menu.children.map(\.icon) != family.icons || picker.menu.children.count != family.tools.count {
                        issues.append("\(name) choices or canonical icons missing")
                        picker.dismiss(animated: false) { report() }; return
                    }
                    if picker.menu.children.contains(where: { $0.title.hasPrefix("cmd.") }) {
                        issues.append("\(name) choices contain an untranslated command ID")
                    }
                    if family.icons.contains(where: { WorkspaceIcon.image($0, traits: self.traitCollection) == nil }) {
                        issues.append("\(name) choices contain a missing icon asset")
                    }
                    let selected = family.tools.firstIndex(of: self.state?.active_tool ?? "")
                    if picker.menu.children.enumerated().contains(where: { $0.element.selected != ($0.offset == selected) }) {
                        issues.append("\(name) choices lost the selected tool")
                    }
                    if self.state?.geometry_revision != revision || self.keyboardTop != nil || self.textEntryActive {
                        issues.append("\(name) choices changed geometry or raised the keyboard")
                    }
                    do {
                        let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        let surface: UIView = self.view.window ?? self.view
                        let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                        try image.pngData()?.write(to: directory.appendingPathComponent("sketch-toolbar-\(family.labelKey)-menu-\(index).png"), options: .atomic)
                    } catch { issues.append("\(name) menu capture: \(error)") }
                    picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: index, section: 0))
                    waitForTool(family.tools[index]) {
                        if !button.isSelected { issues.append("\(name) variant lost its parent highlight") }
                        if self.finishChainButton.isHidden != (family.tools[index] != "sketch.spline.fit_point") {
                            issues.append("Finish chain is not limited to Spline")
                        }
                        choose(index + 1)
                    }
                }
            }
            setTool("select")
            waitForTool("select") {
                button.sendActions(for: .touchUpInside)
                waitForTool(family.defaultTool) {
                    if self.presentedViewController != nil { issues.append("first \(name) press opened choices") }
                    if button.accessibilityLabel != name { issues.append("\(name) has the wrong label") }
                    if self.sketchQuickTools.contains(where: { family.tools.dropFirst().contains($0.0) }) {
                        issues.append("\(name) variants are still separate default buttons")
                    }
                    if !button.subviews.contains(where: { $0.accessibilityIdentifier == "workspace-tool-variants" && !$0.isHidden }) {
                        issues.append("\(name) variants arrow missing")
                    }
                    choose(0)
                }
            }
        }
        func checkRectangleButton() {
            guard let button = sketchQuickTools.first(where: { $0.0 == "sketch.rectangle.two_point" })?.1 else {
                issues.append("missing rectangle button"); report(); return
            }
            func waitForMenu(_ remaining: Int = 100, then action: @escaping (BrowserActionController) -> Void) {
                guard active, generation == expected, !finished else { return }
                if let navigation = presentedViewController as? UINavigationController,
                   let picker = navigation.viewControllers.first as? BrowserActionController,
                   !navigation.isBeingPresented { action(picker); return }
                guard remaining > 0 else { issues.append("second rectangle press did not open choices"); report(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForMenu(remaining - 1, then: action) }
            }
            setTool("select")
            waitForTool("select") {
                button.sendActions(for: .touchUpInside)
                waitForTool("sketch.rectangle.two_point") {
                    if self.presentedViewController != nil { issues.append("first rectangle press opened choices") }
                    let revision = self.state?.geometry_revision
                    button.sendActions(for: .touchUpInside)
                    waitForMenu { picker in
                        if picker.menu.children.count != 2 || picker.menu.children.map(\.icon) != ["rect", "rect_center"] {
                            issues.append("rectangle choices or canonical icons missing")
                        }
                        if self.state?.geometry_revision != revision || self.keyboardTop != nil || self.textEntryActive {
                            issues.append("rectangle choices changed geometry or raised the keyboard")
                        }
                        self.view.layoutIfNeeded(); button.layoutIfNeeded()
                        if let arrow = button.subviews.first(where: { $0.accessibilityIdentifier == "workspace-tool-variants" }),
                           !arrow.isHidden, button.bounds.contains(arrow.frame) {
                            if arrow.frame.midY <= button.bounds.midY { issues.append("rectangle arrow is not in the bottom corner") }
                        } else { issues.append("rectangle variants arrow missing") }
                        for choice in [self.constraintsButton, self.dimensionsButton, self.constructionButton, self.sketchToolsButton] {
                            if !choice.subviews.contains(where: { $0.accessibilityIdentifier == "workspace-tool-variants" && !$0.isHidden }) {
                                issues.append("choice button triangle missing: " + (choice.accessibilityLabel ?? "unknown"))
                            }
                        }
                        for excluded in [self.undoButton, self.redoButton, self.viewButton, self.settingsButton, self.toolsMoreButton, self.navigationMoreButton] {
                            if excluded.subviews.contains(where: { $0.accessibilityIdentifier == "workspace-tool-variants" && !$0.isHidden }) {
                                issues.append("button has an unwanted triangle: " + (excluded.accessibilityLabel ?? "unknown"))
                            }
                        }
                        do {
                            let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                            let surface: UIView = self.view.window ?? self.view
                            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                            try image.pngData()?.write(to: directory.appendingPathComponent("sketch-toolbar-rectangle-menu.png"), options: .atomic)
                        } catch { issues.append("rectangle menu capture: \(error)") }
                        picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
                        waitForTool("sketch.rectangle.center") {
                            if !button.isSelected { issues.append("center rectangle lost its parent button highlight") }
                            button.sendActions(for: .touchUpInside)
                            waitForMenu { picker in
                                if picker.menu.children.last?.selected != true { issues.append("center rectangle choice is not selected") }
                                picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
                                waitForTool("sketch.rectangle.two_point") {
                                    checkToolFamily(.line) { checkToolFamily(.circle) { checkCircleDrawing() } }
                                }
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [("file.new", [:]), ("sketch.create", ["plane": "XY"]),
            ("sketch.rectangle.two_point", ["p0": [0, 0], "p1": [20, 20]]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard active, generation == expected else { return }
            guard index < fixture.count else { browserOpen = false; inspectorOpen = false; checkRectangleButton(); return }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                guard case .success = result else { issues.append("fixture failed"); report(); return }
                prepare(index + 1)
            }
        }
        prepare(0)
    }

    /// Disposable real-engine fixture and production UIKit constraint actions.
    /// Actual Pencil contact is separate from these synthetic selections.
    private func checkConstraintsMenuOnDevice() {
        let expected = generation
        var issues: [String] = []
        var finished = false
        func check(_ value: Bool, _ message: String) { if !value { issues.append(message) } }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                if let png = image.pngData() { try png.write(to: directory.appendingPathComponent("constraints-menu-" + name + ".png"), options: .atomic) }
            } catch { issues.append("capture: \(error)") }
        }
        func finish() {
            guard !finished else { return }; finished = true
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let receipt: [String: Any] = ["passed": issues.isEmpty, "issues": issues,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "at": ISO8601DateFormatter().string(from: Date())]
                try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("constraints-menu-check.json"), options: .atomic)
            } catch { print("Constraints menu report failed: \(error)") }
            print("Constraints menu check " + (issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")))
        }
        func wait(_ stage: String, remaining: Int = 100, until condition: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if condition() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: next); return }
            guard remaining > 0 else { issues.append("timed out: " + stage); finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(stage, remaining: remaining - 1, until: condition, then: next) }
        }
        func verifyDimensions() {
            guard let sketch = self.state?.sketch, let curve = sketch.curves.first else {
                issues.append("missing dimension fixture"); finish(); return
            }
            self.session.selectEntity(["type": "sketch_curve", "id": curve.id, "sketch": sketch.id], additive: false) { result in
                guard case .success = result else { issues.append("dimension selection failed"); finish(); return }
                wait("dimension selection", until: { self.state?.selection.count == 1 && self.pending.isEmpty }) {
                    guard let original = self.state, let choices = original.sketch?.eligible_dimensions, !choices.isEmpty else {
                        issues.append("missing eligible dimensions"); finish(); return
                    }
                    let frame = self.canvas.frame
                    func unchanged() {
                        check(self.state?.selection == original.selection && self.state?.revision == original.revision &&
                              self.state?.can_undo == original.can_undo && self.state?.can_redo == original.can_redo,
                              "dimension picker changed selection, document or history")
                        check(self.canvas.frame == frame && self.keyboardTop == nil && !self.textEntryActive && !self.numericEditing,
                              "dimension picker changed viewport or raised text input")
                    }
                    func open(_ style: UIUserInterfaceStyle, _ next: @escaping (WorkspaceSketchPicker) -> Void) {
                        self.dimensionsButton.sendActions(for: .primaryActionTriggered)
                        wait("dimension picker", until: { self.presentedViewController is WorkspaceSketchPicker && self.presentedViewController?.isBeingPresented == false }) {
                            guard let picker = self.presentedViewController as? WorkspaceSketchPicker else { return }
                            picker.overrideUserInterfaceStyle = style; picker.view.layoutIfNeeded()
                            check(picker.view.accessibilityIdentifier == "workspace-dimension-picker", "wrong dimension picker")
                            check(picker.modalPresentationStyle == .popover && picker.popoverPresentationController?.sourceView === self.dimensionsButton,
                                  "dimension picker lost its toolbar anchor")
                            check(self.dimensionsButton.menu == nil && !self.dimensionsButton.showsMenuAsPrimaryAction, "dimension system menu remains installed")
                            check(Set(picker.buttons.keys) == Set(choices), "dimension choices changed")
                            check(picker.view.bounds.contains(picker.cancelButton.frame), "dimension Cancel escaped the picker")
                            for button in picker.buttons.values {
                                check(button.configuration?.image != nil && button.bounds.height >= WorkspaceStyle.touch, "dimension icon or touch target missing")
                            }
                            unchanged(); next(picker)
                        }
                    }
                    open(.light) { picker in
                        capture("dimensions-light")
                        picker.cancelButton.sendActions(for: .primaryActionTriggered)
                        wait("dimension Cancel", until: { self.presentedViewController == nil }) {
                            unchanged()
                            open(.dark) { reopened in
                                capture("dimensions-dark")
                                guard let type = choices.first, let button = reopened.buttons[type] else { issues.append("dimension choice missing"); finish(); return }
                                button.sendActions(for: .primaryActionTriggered)
                                wait("dimension editor", until: { self.inlineNumericEditor?.isBeingPresented == false && self.numericToken != nil }) {
                                    check(self.state?.revision == original.revision, "opening dimension editor changed the document")
                                    capture("dimensions-editor")
                                    self.cancelNumeric {
                                        wait("dimension editor cancelled", until: { self.presentedViewController == nil && self.pending.isEmpty }) {
                                            unchanged(); finish()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        func verifyConstraintFirst() {
            self.run("tool.set", params: ["tool": "select"])
            self.session.command("select.clear") { result in
                guard case .success = result else { issues.append("clear selection failed"); finish(); return }
                wait("empty selection", until: { self.state?.selection.isEmpty == true && self.pending.isEmpty }) {
                    guard let original = self.state, let sketch = original.sketch, sketch.curves.count == 2 else {
                        issues.append("missing constraint-first fixture"); finish(); return
                    }
                    self.constraintsButton.sendActions(for: .primaryActionTriggered)
                    wait("empty selection sheet", until: { self.presentedViewController is WorkspaceSketchPicker && self.presentedViewController?.isBeingPresented == false }) {
                        guard let sheet = self.presentedViewController as? WorkspaceSketchPicker,
                              let button = sheet.buttons["parallel"] else { issues.append("constraint-first menu missing"); finish(); return }
                        check(sheet.buttons.values.allSatisfy(\.isEnabled), "empty selection disabled constraint choices")
                        capture("empty-selection")
                        button.sendActions(for: .primaryActionTriggered)
                        wait("armed constraint", until: { self.state?.active_tool == "sketch.constraint.parallel" && self.pending.isEmpty }) {
                            check(self.state?.revision == original.revision && self.state?.sketch?.constraints.count == sketch.constraints.count, "arming changed the document")
                            capture("armed")
                            self.session.selectEntity(["type": "sketch_curve", "id": sketch.curves[0].id, "sketch": sketch.id], additive: false) { result in
                                guard case .success = result else { issues.append("constraint-first first pick failed"); finish(); return }
                                wait("first constraint pick", until: { self.state?.selection.count == 1 && self.pending.isEmpty }) {
                                    check(self.state?.sketch?.constraints.count == sketch.constraints.count, "first pick applied a two-entity constraint")
                                    capture("first-pick")
                                    self.session.selectEntity(["type": "sketch_curve", "id": sketch.curves[1].id, "sketch": sketch.id], additive: false) { result in
                                        guard case .success = result else { issues.append("constraint-first second pick failed"); finish(); return }
                                        wait("constraint-first applied", until: { self.pending.isEmpty && self.state?.sketch?.constraints.count == sketch.constraints.count + 1 }) {
                                            check(self.state?.selection.isEmpty == true && self.state?.active_tool == "sketch.constraint.parallel", "constraint did not remain armed for repeat use")
                                            check(self.keyboardTop == nil && !self.textEntryActive, "constraint-first raised text input")
                                            capture("constraint-first-applied")
                                            self.run("edit.undo")
                                            wait("constraint-first undo", until: { self.pending.isEmpty && self.state?.sketch?.constraints.map(\.id) == sketch.constraints.map(\.id) }) {
                                                self.setTool("select")
                                                wait("select exits constraint", until: { self.state?.active_tool == "select" }) { capture("constraint-first-undo"); verifyDimensions() }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        func verify() {
            guard let original = state else { issues.append("missing workspace"); finish(); return }
            let frame = canvas.frame
            let constraintIDs = original.sketch?.constraints.map(\.id)
            func unchanged() {
                check(self.state?.document_id == original.document_id && self.state?.revision == original.revision &&
                      self.state?.geometry_revision == original.geometry_revision && self.state?.selection == original.selection &&
                      self.state?.can_undo == original.can_undo && self.state?.can_redo == original.can_redo,
                      "opening/dismissing changed document, history or selection")
                check(self.canvas.frame == frame && self.keyboardTop == nil && !self.textEntryActive && !self.numericEditing,
                      "opening/dismissing changed viewport or raised text input")
            }
            func open(_ next: @escaping (WorkspaceSketchPicker) -> Void) {
                self.constraintsButton.sendActions(for: .primaryActionTriggered)
                wait("constraint sheet", until: { self.presentedViewController is WorkspaceSketchPicker && self.presentedViewController?.isBeingPresented == false }) {
                    guard let sheet = self.presentedViewController as? WorkspaceSketchPicker else { return }
                    check(sheet.modalPresentationStyle == .popover, "constraint choices lost their anchored presentation")
                    check(self.constraintsButton.menu == nil && !self.constraintsButton.showsMenuAsPrimaryAction, "native menu preview remains installed")
                    check(sheet.buttons.count == Self.constraintChoices.count, "missing constraint choices")
                    func hasTextInput(_ view: UIView) -> Bool {
                        view is UIKeyInput || view.subviews.contains(where: hasTextInput)
                    }
                    check(!hasTextInput(sheet.view), "constraint picker contains text input")
                    check(sheet.view.bounds.contains(sheet.cancelButton.frame), "Cancel escaped the picker")
                    for key in Self.constraintChoices {
                        let button = sheet.buttons[key]
                        check(button?.isEnabled == true, "constraint cannot be armed: " + key)
                        check(button?.configuration?.image != nil, "missing SolidCraft icon: " + key)
                        check((button?.bounds.height ?? 0) >= WorkspaceStyle.touch, "constraint touch target too small: " + key)
                    }
                    unchanged(); next(sheet)
                }
            }
            capture("selected")
            open { sheet in
                capture("opened")
                sheet.cancelButton.sendActions(for: .primaryActionTriggered)
                wait("Cancel dismisses picker", until: { self.presentedViewController == nil }) {
                    unchanged()
                    open { reopened in
                        capture("reopened")
                        guard let button = reopened.buttons["parallel"], button.isEnabled else { issues.append("Parallel unavailable for two edges"); finish(); return }
                        button.sendActions(for: .primaryActionTriggered)
                        wait("parallel applied", until: { self.pending.isEmpty && self.state?.sketch?.constraints.count == (constraintIDs?.count ?? 0) + 1 }) {
                            check(self.state?.sketch?.constraints.contains(where: { $0.name.lowercased() == "parallel" }) == true, "wrong constraint applied")
                            check(self.keyboardTop == nil && !self.textEntryActive, "applying Parallel raised text input")
                            capture("applied")
                            self.run("edit.undo")
                            wait("undo", until: { self.pending.isEmpty && self.state?.sketch?.constraints.map(\.id) == constraintIDs }) {
                                capture("undo"); verifyConstraintFirst()
                            }
                        }
                    }
                }
            }
        }
        let fixture: [(String, [String: Any])] = [("file.new", [:]), ("sketch.create", ["plane": "XY"]),
            ("sketch.line", ["points": [[-20, -10], [15, -8]], "infer": false, "connect": false]),
            ("sketch.line", ["points": [[-18, 10], [20, 15]], "infer": false, "connect": false]),
            ("tool.set", ["tool": "select"]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            guard active, generation == expected, !finished else { return }
            guard index < fixture.count else {
                wait("fixture edges", until: { self.state?.sketch?.curves.count == 2 && self.pending.isEmpty }) {
                    guard let sketch = self.state?.sketch else { return }
                    self.browserOpen = false; self.inspectorOpen = false; self.relayoutPanels()
                    self.session.selectEntity(["type": "sketch_curve", "id": sketch.curves[0].id, "sketch": sketch.id], additive: false) { result in
                        guard case .success = result else { issues.append("first edge selection failed"); finish(); return }
                        self.session.selectEntity(["type": "sketch_curve", "id": sketch.curves[1].id, "sketch": sketch.id], additive: true) { result in
                            guard case .success = result else { issues.append("second edge selection failed"); finish(); return }
                            wait("two selected edges", until: { self.state?.selection.count == 2 && self.pending.isEmpty }, then: verify)
                        }
                    }
                }
                return
            }
            session.command(fixture[index].0, params: fixture[index].1) { result in
                if case .failure(let error) = result {
                    issues.append("fixture command failed: " + fixture[index].0 + ": " + error.description); finish(); return
                }
                prepare(index + 1)
            }
        }
        prepare(0)
    }

    /// Uses production joint forms and dismissal handlers on a disposable launch
    /// fixture. Input is synthetic; this does not verify physical Pencil hardware.
    /// Actual compact UIKit controls with synthetic fields; no engine command or library mutation.
    func checkGroupedInspectorOnDevice() {
        let prefix = "--grouped-inspector-run="
        let runID = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) } ?? "missing"
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            NSLog("Grouped inspector RUN %@ FAIL: evidence directory unavailable", runID); return
        }
        var report = ["RUN " + runID, "START compact UIKit fixture; synthetic actions, no engine/Pencil/VoiceOver claim"]
        func saveReport() {
            let text = report.joined(separator: "\n") + "\n"; NSLog("%@", text)
            do { try text.write(to: directory.appendingPathComponent("grouped-inspector-check.log"), atomically: true, encoding: .utf8) }
            catch { NSLog("Grouped inspector evidence write failed: %@", error.localizedDescription) }
        }
        saveReport()
        guard let workspace = state, UUID(uuidString: runID) != nil else {
            report.append("FAIL missing workspace or valid --grouped-inspector-run UUID"); saveReport(); return
        }
        func require(_ condition: Bool, _ message: String) throws {
            if !condition { throw NSError(domain: "GroupedInspectorCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func descendants(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(descendants) }
        func find<T: UIView>(_ id: String, in root: UIView, as type: T.Type) throws -> T {
            guard let value = descendants(root).first(where: { $0.accessibilityIdentifier == id }) as? T else {
                throw NSError(domain: "GroupedInspectorCheck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing " + id])
            }; return value
        }
        func actions(_ elements: [UIMenuElement]) -> [UIAction] {
            elements.flatMap { element in
                if let action = element as? UIAction { return [action] }
                if let menu = element as? UIMenu { return actions(menu.children) }
                return []
            }
        }
        func menuAction(_ title: String, from button: UIButton) throws -> UIAction {
            guard let action = actions(button.menu?.children ?? []).first(where: { $0.title == title }) else {
                throw NSError(domain: "GroupedInspectorCheck", code: 3, userInfo: [NSLocalizedDescriptionKey: "Missing action " + title])
            }; return action
        }
        func field(_ key: String, kind: String, options: [ModellingState.Field.Option], units: String? = nil) -> ModellingState.Field {
            .init(key: key, label: "ui.ipados.modelling.field." + key, kind: kind, options: options, units: units, min: nil, max: nil, value: nil)
        }
        let profile = PresentationJSON.object(["face_body": .string("Body1"), "faces": .array([.array([.integer(0), .integer(0), .integer(20)])])])
        let fields = [
            field("profile", kind: "reference", options: [.init(label: "Body1", value: profile)]),
            field("distance", kind: "expression", options: [], units: "mm"),
            field("operation", kind: "inline_choice", options: [("new", "new_body"), ("join", "union"), ("intersect", "intersect"), ("cut", "subtract")].map {
                .init(label: "ui.ipados.face_extrude." + $0.1, value: .string($0.0)) }),
            field("direction", kind: "choice", options: ["positive", "negative", "symmetric"].map { .init(label: $0, value: .string($0)) }),
            field("through_all", kind: "choice", options: [.init(label: "false", value: .bool(false)), .init(label: "true", value: .bool(true))]),
            field("targets", kind: "references", options: ["Body1", "Body2", "Body3"].map { .init(label: $0, value: .string($0)) })
        ]
        func model(_ params: [String: PresentationJSON]) -> ModellingState {
            .init(token: 9001, operation: "solid.extrude", feature: nil, params: params, fields: fields, selection_field: nil, valid: true,
                  feedback: [], reply: nil, handle: nil, workspace: workspace)
        }
        do {
            let initial: [String: PresentationJSON] = ["profile": profile, "distance": .string("5 mm"), "operation": .string("new"),
                "direction": .string("positive"), "through_all": .bool(false), "targets": .array([.string("Body1"), .string("Body2")])]
            let form = ModellingInspector(state: model(initial), compact: true); form.evaluated(model(initial))
            let more = try find("workspace-model-more-options", in: form, as: UIButton.self); more.sendActions(for: .touchUpInside)
            let apply = try find("workspace-model-apply", in: form.footer, as: UIButton.self)
            let oldRemove = try find("workspace-model-reference-targets-0-remove", in: form, as: UIButton.self)
            let oldDirection = try find("workspace-model-field-direction", in: form, as: UIButton.self)
            let oldChoice = try menuAction(ModellingFormText.text("negative"), from: oldDirection)
            try require(apply.isEnabled, "validated fixture did not enable Apply")
            let toggle = try find("workspace-model-field-through_all", in: form, as: UISwitch.self)
            toggle.setOn(true, animated: false); toggle.sendActions(for: .valueChanged)
            try require(form.params["through_all"] == .bool(true) && !apply.isEnabled, "switch lost Boolean payload or reused validated Apply")
            oldRemove.sendActions(for: .primaryActionTriggered); oldChoice.performWithSender(oldDirection, target: nil)
            try require(form.params["targets"] == initial["targets"] && form.params["direction"] == initial["direction"], "stale controls changed a rebuilt form")
            form.setBusy(committing: false, allowInput: true)
            let busyToggle = try find("workspace-model-field-through_all", in: form, as: UISwitch.self)
            try require(!busyToggle.isEnabled, "busy switch remains enabled for accessibility")
            busyToggle.setOn(false, animated: false); busyToggle.sendActions(for: .valueChanged)
            try require(busyToggle.isOn && form.params["through_all"] == .bool(true), "busy switch disagreed with its draft value")
            form.evaluated(model(form.params))
            let restoredToggle = try find("workspace-model-field-through_all", in: form, as: UISwitch.self)
            try require(restoredToggle.isEnabled && restoredToggle.isOn, "completed preview did not restore switch availability/value")
            let direction = try find("workspace-model-field-direction", in: form, as: UIButton.self)
            try menuAction(ModellingFormText.text("negative"), from: direction).performWithSender(direction, target: nil)
            try require(form.params["direction"] == .string("negative") && !apply.isEnabled, "choice changed the engine value or reused Apply")
            let reorder = try find("workspace-model-reference-targets-0-reorder", in: form, as: UIButton.self)
            try menuAction(ModellingText.text("move_down"), from: reorder).performWithSender(reorder, target: nil)
            try require(form.params["targets"] == .array([.string("Body2"), .string("Body1")]), "Move down did not preserve target order")
            try find("workspace-model-reference-targets-0-remove", in: form, as: UIButton.self).sendActions(for: .primaryActionTriggered)
            try require(form.params["targets"] == .array([.string("Body1")]), "Remove changed the wrong target")
            try require(!descendants(form).contains { $0.accessibilityIdentifier == "workspace-model-reference-targets-0-reorder" }, "singleton still displays reorder")
            let add = try find("workspace-model-field-targets", in: form, as: UIButton.self)
            let addThird = try menuAction("Body3", from: add)
            addThird.performWithSender(add, target: nil); addThird.performWithSender(add, target: nil)
            try require(form.params["targets"] == .array([.string("Body1"), .string("Body3")]), "Add duplicated a reference or changed its order")
            let refreshedAdd = try find("workspace-model-field-targets", in: form, as: UIButton.self)
            let names = actions(refreshedAdd.menu?.children ?? []).map(\.title)
            try require(names.contains("Body2") && !names.contains("Body1") && !names.contains("Body3"), "selected references remain in the nested add menu")
            var selectedField: String?; form.onSelect = { selectedField = $0 }
            let beforeSelection = form.params
            try menuAction(ModellingFormText.text("select_in_model"), from: refreshedAdd).performWithSender(refreshedAdd, target: nil)
            try require(selectedField == "targets" && form.params == beforeSelection, "viewport action lost its target field or changed the draft")
            let disabledButton = ModellingFormButton(title: "Empty", symbol: "plus", label: "Empty", identifier: "grouped-check-empty")
            disabledButton.isEnabled = false; let disabledGroup = ModellingFormGroup(); disabledGroup.append(disabledButton)
            disabledGroup.setEditingEnabled(false); disabledGroup.setEditingEnabled(true)
            try require(!disabledButton.isEnabled, "busy recovery enabled an unavailable menu")
            report.append("PASS typed values, Apply, busy restoration, stale actions, ordered references, duplicates and target viewport callback"); saveReport()
            let variants: [(CGFloat, UIContentSizeCategory, UIUserInterfaceStyle, String)] = [
                (320, .large, .light, "320-light"), (380, .large, .dark, "380-dark"),
                (320, .accessibilityExtraExtraExtraLarge, .dark, "320-xxxl-dark"), (380, .accessibilityExtraExtraExtraLarge, .light, "380-xxxl-light")]
            for (width, category, style, name) in variants {
                let host = UIViewController(); host.loadViewIfNeeded(); host.overrideUserInterfaceStyle = style
                host.traitOverrides.preferredContentSizeCategory = category
                addChild(host); view.addSubview(host.view); host.didMove(toParent: self)
                defer { host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent() }
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: min(900, max(600, view.bounds.height - 24)))
                let specimen = ModellingInspector(state: model(form.params), compact: true)
                let panel = WorkspacePanel(title: specimen.title, onClose: {}); panel.frame = host.view.bounds
                host.view.addSubview(panel); panel.setFooter(specimen.footer)
                let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; panel.content.addSubview(scroll)
                specimen.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(specimen)
                NSLayoutConstraint.activate([
                    scroll.leadingAnchor.constraint(equalTo: panel.content.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: panel.content.trailingAnchor),
                    scroll.topAnchor.constraint(equalTo: panel.content.topAnchor), scroll.bottomAnchor.constraint(equalTo: panel.content.bottomAnchor),
                    specimen.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
                    specimen.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
                    specimen.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
                    specimen.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
                    specimen.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)])
                let disclosure = try find("workspace-model-more-options", in: specimen, as: UIButton.self)
                disclosure.sendActions(for: .touchUpInside); host.view.layoutIfNeeded()
                for control in descendants(specimen).compactMap({ $0 as? UIControl }).filter({ $0 is ModellingFormButton || $0 is ModellingFormSwitch }) {
                    let frame = control.convert(control.bounds, to: specimen)
                    try require(specimen.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), name + ": grouped control escaped content bounds")
                    let touchHeight = control is UISwitch ? control.point(inside: CGPoint(x: control.bounds.midX, y: control.bounds.midY + 21), with: nil) : frame.height >= 44
                    try require(frame.width >= 44 && touchHeight, name + ": grouped control lost its touch target")
                }
                for id in ["workspace-model-cancel", "workspace-model-apply"] {
                    let action = try find(id, in: panel, as: UIButton.self), frame = action.convert(action.bounds, to: panel)
                    try require(!action.isDescendant(of: scroll) && panel.bounds.contains(frame) && frame.width >= 44 && frame.height >= 44, name + ": persistent action clipped")
                    if let label = action.titleLabel {
                        let unwrapped = label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
                        try require(label.bounds.width + 0.5 >= unwrapped.width, name + ": action title wrapped into narrow columns")
                    }
                }
                let offset = disclosure.convert(disclosure.bounds, to: scroll).minY - 12
                scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, offset), max(0, scroll.contentSize.height - scroll.bounds.height))), animated: false)
                host.view.layoutIfNeeded()
                let capture = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true) }
                guard let png = capture.pngData() else { throw NSError(domain: "GroupedInspectorCheck", code: 4) }
                try png.write(to: directory.appendingPathComponent("grouped-inspector-" + name + ".png"), options: .atomic)
                report.append("PASS " + name + ": compact panel, expanded options, 44pt controls, persistent footer and actual UIKit capture"); saveReport()
            }
            report.append("PASS complete; library projects and saved preferences unchanged")
        } catch { report.append("FAIL " + error.localizedDescription) }
        saveReport()
    }

    /// Real body-edge picks and production chooser buttons on a disposable box.
    private func checkEdgeToolsOnDevice() {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              session.currentProject == nil else { return }
        let expected = generation, started = Date().timeIntervalSince1970
        var finished = false, stages: [String] = []
        func finish(_ error: String? = nil) {
            guard !finished else { return }; finished = true
            assemblyCheckWorkspace = nil
            let report: [String: Any] = ["passed": error == nil, "failure": error ?? "", "stages": stages,
                "started_at": started, "completed_at": Date().timeIntervalSince1970,
                "library_project_untouched": session.currentProject == nil,
                "coverage": "Physical iPad runtime; production UIKit buttons and synthetic Pencil input; physical Pencil unverified"]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("edge-tools-check.json"), options: .atomic) }
            catch { NSLog("Edge tools evidence write failed: %@", error.localizedDescription) }
            NSLog("Edge tools check %@", String(describing: report))
        }
        func wait(_ name: String, _ ready: @escaping () -> Bool, attempts: Int = 200, then next: @escaping () -> Void) {
            guard !finished else { return }
            guard active, generation == expected else { finish("Lifecycle changed during " + name); return }
            if ready() { next(); return }
            guard attempts > 0 else { finish("Timeout: " + name); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(name, ready, attempts: attempts - 1, then: next) }
        }
        func control(_ id: String, in root: UIView) -> UIControl? {
            if root.accessibilityIdentifier == id { return root as? UIControl }
            return root.subviews.lazy.compactMap { control(id, in: $0) }.first
        }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            let surface: UIView = view.window ?? view
            let capture = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do {
                guard let png = capture.pngData() else { finish("Missing screenshot pixels"); return }
                try png.write(to: directory.appendingPathComponent("edge-tools-" + name + ".png"), options: .atomic)
                stages.append(name)
            } catch { finish(error.localizedDescription) }
        }
        func command(_ id: String, _ params: [String: Any] = [:], next: @escaping () -> Void) {
            session.command(id, params: params) { result in
                switch result { case .success: next(); case .failure(let error): finish(error.description) }
            }
        }
        func pick(_ next: @escaping () -> Void) {
            command("select.clear") {
                wait("empty selection", { self.state?.selection.isEmpty == true && self.pending.isEmpty }) {
                    self.session.developmentSurfaceDrag(from: [20, 0, 10], to: [20, 0, 10], source: .pencil) { result in
                        if case .failure(let error) = result { finish(error.description); return }
                        wait("edge selection", { self.state?.selection.count == 1 && self.state?.selection.first?.type == "edge" }) { next() }
                    }
                }
            }
        }
        func verifyManualPreference() {
            edgeToolsOnSelection = false
            pick {
                guard self.edgeSelectorContext == nil, !self.modellingEditing else { finish("Manual preference opened edge tools"); return }
                stages.append("manual-preference")
                self.edgeToolsOnSelection = true
                pick {
                    wait("final selector", { self.edgeSelectorContext != nil && self.inspectorOpen }) {
                        capture("selector"); finish()
                    }
                }
            }
        }
        func operation(_ index: Int) {
            if index == EdgeToolSelection.operations.count { verifyManualPreference(); return }
            pick {
                wait("selector", { self.edgeSelectorContext != nil && self.inspectorOpen && self.pending.isEmpty }) {
                    let id = EdgeToolSelection.operations[index]
                    guard let button = control("workspace-edge-" + id, in: self.properties),
                          button.bounds.height >= 44, button.bounds.width >= 44,
                          (button as? UIButton)?.configuration?.image != nil,
                          !self.textEntryActive, self.modellingToken == nil else { finish("Chooser lost its icon, touch target or idle state"); return }
                    let revision = self.state?.geometry_revision
                    let selection = self.state?.selection
                    button.sendActions(for: .touchUpInside)
                    wait("operation form", { self.modellingInspector?.handleEntryEnabled == true && self.modelValue?.valid == true }) {
                        guard let form = self.modellingInspector, form.params["edges"] != nil,
                              form.fields.contains(where: { $0.key == (index == 0 ? "radius" : "distance") }),
                              self.state?.geometry_revision == revision, self.state?.selection == selection,
                              self.edgeSelectorContext == nil else { finish("Choice changed the document or lost selected edges"); return }
                        capture(index == 0 ? "fillet" : "chamfer")
                        command("select.clear") {
                            wait("automatic draft dismissal", { !self.modellingEditing && !self.inspectorOpen }) {
                                stages.append("deselected-" + id); operation(index + 1)
                            }
                        }
                    }
                }
            }
        }
        guard session.currentProject == nil else { finish("Diagnostic requires a disposable document"); return }
        edgeToolsOnSelection = true; compactInspector = true; directHandles = true
        browserOpen = false; inspectorOpen = false; relayoutPanels()
        let setup: [(String, [String: Any])] = [("file.new", [:]),
            ("solid.box", ["length": 20, "width": 20, "height": 20, "body_name": "Edge block"]),
            ("tool.set", ["tool": "select"]), ("select.filter", ["filter": "edge"]),
            ("select.multiple", ["enabled": true]), ("view.tool_handles", ["enabled": true]),
            ("view.perspective", ["enabled": false]), ("view.isometric", [:]), ("view.fit", [:])]
        func prepare(_ index: Int) {
            if index == setup.count { operation(0); return }
            command(setup[index].0, setup[index].1) { prepare(index + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { if !finished { finish("Device check deadline exceeded") } }
        prepare(0)
    }

    private func checkEdgeLengthOnDevice() {
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true),
              session.currentProject == nil else { return }
        let savedReadout = edgeLengthReadout
        let savedDiameter = edgeDiameterReadout
        let expectedGeneration = generation
        let started = Date().timeIntervalSince1970
        let run = UUID().uuidString
        let cases: [(String, [Double]?, Double?, Double?)] = [
            ("length-40", [0, -15, 10], 40, nil), ("length-30", [-20, 0, 10], 30, nil),
            ("cylinder-rim", [17, 4, 35], 2 * .pi * 7, 7), ("half-circle", [70, 7, 15], .pi * 7, 7),
            ("cleared", nil, nil, nil)]
        func matches(_ actual: Double?, _ expected: Double?) -> Bool {
            if actual == nil || expected == nil { return actual == expected }
            guard let actual, let expected else { return false }
            return abs(actual - expected) < 0.000001
        }
        var stages: [[String: Any]] = []
        var finished = false
        func finish(_ error: String? = nil) {
            guard !finished else { return }; finished = true
            assemblyCheckWorkspace = nil; session.endDevelopmentSelectionTapsCheck()
            edgeLengthReadout = savedReadout; edgeDiameterReadout = savedDiameter; updateStatus()
            let report: [String: Any] = ["passed": error == nil && stages.count == cases.count, "error": error ?? "",
                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                "run_id": run, "started_at": started, "completed_at": Date().timeIntervalSince1970,
                "coverage": "Physical iPad runtime; synthetic Pencil input; physical Pencil unverified", "stages": stages]
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("edge-length-check.json"), options: .atomic)
            } catch { NSLog("Edge length evidence write failed: %@", error.localizedDescription) }
        }
        func step(_ index: Int) {
            guard !finished else { return }
            guard active, generation == expectedGeneration else { finish("Workspace lifecycle changed"); return }
            if index == cases.count { finish(); return }
            let (name, point, expectedLength, expectedRadius) = cases[index]
            session.developmentSelectionTap(point) { [weak self] result in
                guard let self, !finished else { return }
                switch result {
                case .failure(let error): finish(error.description)
                case .success(let selected):
                    self.assemblyCheckWorkspace = { [weak self] workspace in
                        guard let self, !finished, workspace.selection == selected else { return }
                        self.assemblyCheckWorkspace = nil
                        guard matches(workspace.selection_edge_length_mm, expectedLength),
                              matches(workspace.selection_edge_radius_mm, expectedRadius),
                              expectedLength == nil ? selected.isEmpty : selected.last?.type == "edge" else {
                            finish("Incorrect selection, length or radius at " + name); return
                        }
                        let readout = EdgeLengthReadout.text(lengthMM: expectedLength, radiusMM: expectedRadius, enabled: true,
                            template: WorkspaceStyle.text("edge_length"), radiusTemplate: WorkspaceStyle.text("edge_radius"),
                            diameterTemplate: WorkspaceStyle.text("edge_diameter"))
                        if let readout {
                            guard self.status.text == readout else { finish("Status did not display " + readout); return }
                            self.edgeDiameterReadout = false; self.updateStatus()
                            let radiusReadout = EdgeLengthReadout.text(lengthMM: expectedLength, radiusMM: expectedRadius, enabled: true,
                                template: WorkspaceStyle.text("edge_length"), radiusTemplate: WorkspaceStyle.text("edge_radius"),
                                diameterTemplate: WorkspaceStyle.text("edge_diameter"), showDiameter: false)
                            guard self.status.text == radiusReadout else { finish("Preference did not restore radius"); return }
                            self.edgeDiameterReadout = true; self.updateStatus()
                            guard self.status.text == readout else { finish("Preference did not restore diameter"); return }
                            self.edgeLengthReadout = false; self.updateStatus()
                            guard self.status.text != readout else { finish("Preference did not hide length"); return }
                            self.edgeLengthReadout = true; self.updateStatus()
                        }
                        self.view.layoutIfNeeded()
                        let surface: UIView = self.view.window ?? self.view
                        let capture = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in
                            surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true)
                        }
                        do {
                            guard let png = capture.pngData() else { finish("Screenshot encoding failed"); return }
                            let filename = "edge-length-" + name + ".png"
                            try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
                            stages.append(["name": name, "status": self.status.text ?? "", "screenshot": filename])
                            step(index + 1)
                        } catch { finish(error.localizedDescription) }
                    }
                    self.session.refreshWorkspace()
                }
            }
        }
        let setup: [(String, [String: Any])] = [
            ("sketch.create", ["plane": "XY"]),
            ("sketch.arc.center_point", ["center": [70, 0], "start": [77, 0], "sweep": 180, "infer": false]),
            ("sketch.line", ["points": [[63, 0], [77, 0]], "infer": false]), ("sketch.finish", [:]),
            ("solid.extrude", ["distance": 15, "operation": "new", "body_name": "Half"]),
            ("tool.set", ["tool": "select"]), ("select.filter", ["filter": "edge"]),
            ("select.multiple", ["enabled": true]), ("view.perspective", ["enabled": false]), ("view.top", [:]), ("view.fit", [:]), ("select.clear", [:])]
        func prepare(_ index: Int) {
            guard !finished else { return }
            if index == setup.count { step(0); return }
            session.command(setup[index].0, params: setup[index].1) { result in
                switch result { case .success: prepare(index + 1); case .failure(let error): finish(error.description) }
            }
        }
        edgeLengthReadout = true; edgeDiameterReadout = true; extrudeOnFaceSelection = false
        browserOpen = false; inspectorOpen = false; relayoutPanels()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if !finished { finish("Edge length diagnostic timed out") } }
        prepare(0)
    }

    /// Disposable fixture and synthetic Pencil samples through the native mailbox.
    /// Captures follow matching presented frames; physical Pencil remains separate.
    private func checkSelectionTapsOnDevice() {
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            NSLog("Selection taps check FAIL: evidence directory unavailable"); return
        }
        let started = Date().timeIntervalSince1970
        let run = UUID().uuidString
        let candidate = Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"
        let expected = generation
        let cases = ["face", "empty", "face-again", "same-face-toggle"]
        var stages: [[String: Any]] = []
        var firstFace: WorkspaceEntity?
        var finished = false
        func save(status: String, failure: String = "") {
            let report: [String: Any] = ["status": status, "passed": status == "passed", "error": failure,
                "run_id": run, "candidate": candidate, "started_at": started,
                "completed_at": status == "running" ? 0 : Date().timeIntervalSince1970,
                "coverage": "Physical runtime; synthetic Pencil samples through InputMailbox; physical Pencil unverified",
                "library_project_untouched": session.currentProject == nil, "stages": stages]
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("selection-taps-check.json"), options: .atomic)
            } catch { NSLog("Selection taps evidence write FAIL: %@", error.localizedDescription) }
            NSLog("SolidCraft selection taps check %@", String(describing: report))
        }
        func finish(_ failure: String? = nil) {
            guard !finished else { return }; finished = true
            session.endDevelopmentSelectionTapsCheck()
            save(status: failure == nil && stages.count == cases.count ? "passed" : "failed", failure: failure ?? "")
        }
        func step(_ index: Int) {
            guard !finished else { return }
            guard active, generation == expected else { finish("Workspace lifecycle changed"); return }
            if index == cases.count { finish(); return }
            let name = cases[index]
            session.developmentSelectionTap(index == 1 ? nil : [-8, 0, 10]) { [weak self] result in
                guard let self, !finished else { return }
                do {
                    let selected = try result.get()
                    let selectedFace = index == 0 || index == 2
                    guard selectedFace ? selected.count == 1 && selected.first?.type == "face" : selected.isEmpty else {
                        throw BridgeError(code: "selection_taps_check", message: "Unexpected selection after " + name + ": " + selected.map(\.readout).joined(separator: ", "))
                    }
                    if index == 0 { firstFace = selected.first }
                    if index == 2, selected.first != firstFace {
                        throw BridgeError(code: "selection_taps_check", message: "Face target changed after clearing empty space")
                    }
                    self.view.layoutIfNeeded()
                    let surface: UIView = self.view.window ?? self.view
                    let capture = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in
                        surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true)
                    }
                    guard let png = capture.pngData() else { throw BridgeError(code: "selection_taps_check", message: "Screenshot encoding failed") }
                    let filename = "selection-taps-" + name + ".png"
                    try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
                    stages.append(["name": name, "passed": true, "selection": selected.map(\.readout),
                                   "move_points": 6, "lift_points": 8, "screenshot": filename])
                    save(status: "running"); step(index + 1)
                } catch { finish(String(describing: error)) }
            }
        }
        let setup: [(String, [String: Any])] = [
            ("tool.set", ["tool": "select"]), ("select.filter", ["filter": "face"]),
            ("select.multiple", ["enabled": true]), ("view.perspective", ["enabled": false]),
            ("view.top", [:]), ("view.fit", [:]), ("select.clear", [:])
        ]
        func prepare(_ index: Int) {
            guard !finished else { return }
            if index == setup.count { step(0); return }
            session.command(setup[index].0, params: setup[index].1) { result in
                switch result { case .success: prepare(index + 1); case .failure(let error): finish(error.description) }
            }
        }
        save(status: "running")
        guard session.currentProject == nil else { finish("Diagnostic must use the disposable launch fixture"); return }
        // Late workspace reads may still contain an earlier selected face.
        // Keep this disposable session quiet; the saved preference is untouched.
        extrudeOnFaceSelection = false
        browserOpen = false; inspectorOpen = false; relayoutPanels()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if !finished { finish("Diagnostic timed out waiting for a matching presented frame") } }
        prepare(0)
    }

    /// Real UIKit layout through automatic face extrusion, Cancel and an empty
    /// viewport tap. Uses the disposable launch fixture and synthetic contacts.
    private func checkToolbarSelectionOnDevice() {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              session.currentProject == nil else { return }
        let expected = generation
        let savedCustomization = customizeToolbars
        let savedExtrude = extrudeOnFaceSelection
        let savedTools = NativeEnvironment.current.preferences?.data(forKey: "SolidCraft.workspace.quickAccess.tools")
        let variants = [false, true]
        var issues: [String] = []
        var stages: [[String: Any]] = []
        var finished = false
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func finish() {
            guard !finished else { return }; finished = true
            session.endDevelopmentSelectionTapsCheck()
            customizeToolbars = savedCustomization; extrudeOnFaceSelection = savedExtrude
            NativeEnvironment.current.preferences?.set(savedTools, forKey: "SolidCraft.workspace.quickAccess.tools")
            do {
                let report: [String: Any] = [
                    "passed": issues.isEmpty, "issues": issues, "stages": stages,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "coverage": "Physical iPad UIKit; synthetic face/empty taps, production Cancel, repeated layouts and customization with the fixed left toolbar. Physical Pencil unverified."
                ]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("toolbar-selection-check.json"), options: .atomic)
            } catch { print("Toolbar selection report failed: \(error)") }
            print("Toolbar selection check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func wait(_ stage: String, _ remaining: Int = 100, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard active, generation == expected, !finished else { return }
            if ready() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: next)
                return
            }
            guard remaining > 0 else { issues.append("Timed out: " + stage); finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(stage, remaining - 1, until: ready, then: next) }
        }
        func visible() -> [UIView] { rail.arrangedSubviews.filter { !$0.isHidden } }
        func inspect(_ name: String, baseline: [UIView], frame: CGRect, locked: Bool) {
            for _ in 0..<12 {
                updateAvailability(); view.setNeedsLayout(); view.layoutIfNeeded()
                railScroll.layoutIfNeeded()
                check(visible() == baseline, name + ": toolbar tools disappeared or changed order")
                issues += rail.developmentIssues().map { name + ": " + $0 }
                check(railScroll.frame == frame, name + ": toolbar frame changed")
                for button in baseline.compactMap({ $0 as? WorkspaceButton }) {
                    check(button.bounds.height >= 44 && button.bounds.height <= 52 && button.bounds.width >= 44,
                          name + ": incorrect button size: " + (button.accessibilityLabel ?? ""))
                    check(button.configuration?.image != nil && button.configuration?.title == nil,
                          name + ": missing toolbar artwork")
                    if locked && button !== settingsButton {
                        check(!button.isEnabled, name + ": command enabled during extrusion")
                    }
                }
                let content = rail.visibleContentHeight
                check(abs(railScroll.contentSize.height - content) < 1, name + ": stale toolbar content height")
            }
            let surface: UIView = view.window ?? view
            let capture = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do {
                guard let png = capture.pngData() else { issues.append(name + ": screenshot encoding failed"); return }
                try png.write(to: directory.appendingPathComponent("toolbar-" + name + ".png"), options: .atomic)
                stages.append(["name": name, "icons": baseline.count,
                               "rail": [frame.minX, frame.minY, frame.width, frame.height]])
            } catch { issues.append(name + ": capture failed: \(error)") }
        }
        func tap(_ world: [Double]?, then next: @escaping () -> Void) {
            session.developmentSelectionTap(world) { result in
                guard !finished else { return }
                guard case .success = result else { issues.append("Viewport tap failed: \(result)"); finish(); return }
                next()
            }
        }
        func variant(_ index: Int) {
            guard index < variants.count else { finish(); return }
            customizeToolbars = variants[index]
            configureChrome(); rebuildMenus()
            if customizeToolbars { railQuickAccess?.add("solid.extrude") }
            view.setNeedsLayout(); view.layoutIfNeeded(); railScroll.layoutIfNeeded()
            let baseline = visible(), frame = railScroll.frame
            check(baseline.count >= 7, "Baseline toolbar is missing tools")
            inspect("\(index)-idle", baseline: baseline, frame: frame, locked: false)
            let revision = state?.geometry_revision
            tap([-8, 0, 10]) {
                wait("automatic Extrude", until: { self.modellingInspector != nil && self.pending.isEmpty }) {
                    inspect("\(index)-extrude", baseline: baseline, frame: frame, locked: true)
                    self.modellingInspector?.onCancel?()
                    wait("Cancel", until: { !self.modellingEditing && self.pending.isEmpty }) {
                        inspect("\(index)-cancel", baseline: baseline, frame: frame, locked: false)
                        self.session.command("select.clear") { result in
                            guard case .success = result else { issues.append("Clear selection failed"); finish(); return }
                            wait("cleared selection", until: { self.state?.selection.isEmpty == true }) {
                                tap([-8, 0, 10]) {
                                    wait("second Extrude", until: { self.modellingInspector != nil && self.pending.isEmpty }) {
                                        tap(nil) {
                                            wait("empty-space deselection", until: {
                                                !self.modellingEditing && self.state?.selection.isEmpty == true && self.pending.isEmpty
                                            }) {
                                                inspect("\(index)-deselect", baseline: baseline, frame: frame, locked: false)
                                                check(self.state?.geometry_revision == revision, "Cancelled extrusion changed geometry")
                                                variant(index + 1)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        extrudeOnFaceSelection = true
        browserOpen = false; inspectorOpen = false; relayoutPanels()
        let setup: [(String, [String: Any])] = [
            ("tool.set", ["tool": "select"]), ("select.filter", ["filter": "face"]),
            ("select.multiple", ["enabled": true]), ("view.perspective", ["enabled": false]),
            ("view.top", [:]), ("view.fit", [:]), ("select.clear", [:])
        ]
        func prepare(_ index: Int) {
            guard index < setup.count else {
                wait("fixture", until: { self.state?.selection.isEmpty == true && self.pending.isEmpty }) { variant(0) }
                return
            }
            session.command(setup[index].0, params: setup[index].1) { result in
                guard case .success = result else { issues.append("Fixture failed"); finish(); return }
                prepare(index + 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { if !finished { issues.append("Diagnostic timed out"); finish() } }
        prepare(0)
    }

    func checkToolDismissalOnDevice() {
        guard state != nil else {
            assemblyCheckWorkspace = { [weak self] _ in
                self?.assemblyCheckWorkspace = nil; self?.checkToolDismissalOnDevice()
            }
            session.refreshWorkspace()
            return
        }
        let savedPreference = cancelToolsOnDismiss
        let expected = generation
        let cases = ["legacy", "close", "toggle", "browser", "empty"]
        var results: [String] = []
        var finished = false
        func finish(_ failure: String? = nil) {
            guard !finished else { return }; finished = true
            cancelToolsOnDismiss = savedPreference
            session.command("view.tool_dismissal", params: ["cancel_on_dismiss": savedPreference])
            let report: [String: Any] = ["passed": failure == nil && results.count == cases.count,
                                         "cases": results, "failure": failure ?? ""]
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("tool-dismissal-check.json"), options: .atomic)
            } catch { NSLog("Tool dismissal report failed: %@", String(describing: error)) }
            NSLog("SolidCraft tool dismissal check %@", String(describing: report))
        }
        func step(_ index: Int) {
            guard active, generation == expected, !finished else { return }
            if index == cases.count { finish(); return }
            let name = cases[index]
            NSLog("SolidCraft tool dismissal case %@", name)
            cancelToolsOnDismiss = name != "legacy"
            session.command("view.tool_dismissal", params: ["cancel_on_dismiss": cancelToolsOnDismiss]) { [weak self] result in
                guard let self, case .success = result else { finish("preference setup failed"); return }
                self.assemblyCheckBegan = { [weak self] result in
                    guard let self, case .success(let model) = result, let form = self.modellingInspector,
                          let token = model.token, self.inspectorOpen else { finish("joint form did not open: \(name)"); return }
                    self.assemblyCheckCancelled = { [weak self] result in
                        guard let self else { return }
                        if case .failure(let error) = result, error.code != "stale_edit" { finish(error.description); return }
                        self.view.layoutIfNeeded()
                        guard !self.modellingEditing, !self.inspectorOpen,
                              !self.modellingButton.isHidden, !self.assemblyButton.isHidden,
                              self.modellingButton.isEnabled, self.assemblyButton.isEnabled else {
                            finish("dismissal did not restore the normal tool rail: \(name)"); return
                        }
                        results.append(name); step(index + 1)
                    }
                    switch name {
                    case "legacy":
                        self.closePanels(); self.toggleInspector()
                        guard self.modellingToken == token, self.modellingInspector === form, self.inspectorOpen,
                              self.modellingInspector?.params == form.params else { finish("legacy draft did not reopen intact"); return }
                        self.cancelModelling(); self.closePanels()
                    case "toggle": self.toggleInspector()
                    case "browser": self.toggleBrowser()
                    case "empty":
                        let scale = Double(self.canvas.contentScaleFactor)
                        for phase in [InputSample.Phase.began, .ended] {
                            var sample = InputSample(source: .finger, phase: phase, id: 900,
                                x_points: 180, y_points: 140, x_pixels: 180 * scale, y_pixels: 140 * scale,
                                scale: scale, timestamp: ProcessInfo.processInfo.systemUptime,
                                pressure: nil, altitude: nil, geometry_revision: self.canvas.geometryRevision,
                                consumed: false, shift: false, button: 0, scroll: 0)
                            sample.viewport_epoch = self.canvas.viewportEpoch; sample.camera_epoch = self.canvas.cameraEpoch
                            sample.document_id = self.canvas.documentID
                            self.session.record(sample)
                        }
                    default: self.closePanels()
                    }
                }
                self.beginModelling(operation: "joint.create")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { if !finished { finish("diagnostic timed out") } }
        step(0)
    }

    /// Disposable launch fixture only. Exercise the real browser button and eye
    /// controls, inspect the long-press menu and capture the actual UIKit views.
    /// Disposable real-engine sketch for physical tap/keyboard/drag verification.
    /// NativeSession's diagnostic launch path never opens or autosaves a project.
    /// Disposable fixture; invokes the production control handlers, then restores
    /// every saved visibility override. It never opens/autosaves a library design.
    private func checkViewControlsOnDevice() {
        let expected = generation
        let savedOrigin = originVisibility, savedGrid = gridVisible, savedIntegratedAxes = integratedGridAxes
        let defaults = NativeEnvironment.current.preferences
        let savedOriginDefault = defaults?.object(forKey: "SolidCraft.workspace.originVisibility")
        let savedGridDefault = defaults?.object(forKey: "SolidCraft.workspace.gridVisible")
        var original: WorkspaceState?
        var issues: [String] = []
        func check(_ value: Bool, _ message: String) { if !value { issues.append(message) } }
        func control(_ id: String, in parent: UIView? = nil) -> UIControl? {
            guard let parent = parent ?? viewControlsPopover?.view else { return nil }
            if parent.accessibilityIdentifier == "workspace-view-" + id { return parent as? UIControl }
            for child in parent.subviews { if let found = control(id, in: child) { return found } }
            return nil
        }
        func master() -> UISwitch? { control("origin") as? UISwitch }
        func capture(_ name: String) {
            view.layoutIfNeeded()
            do {
                let folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                if let png = image.pngData() { try png.write(to: folder.appendingPathComponent("view-controls-" + name + ".png"), options: .atomic) }
            } catch { issues.append("capture: \(error)") }
        }
        func finish() {
            originVisibility = savedOrigin; gridVisible = savedGrid
            defaults?.set(savedOriginDefault, forKey: "SolidCraft.workspace.originVisibility")
            defaults?.set(savedGridDefault, forKey: "SolidCraft.workspace.gridVisible")
            session.command("view.origin", params: ["visible": NSNull()])
            for (item, visible) in savedOrigin { session.command("view.origin", params: ["item": item, "visible": visible]) }
            session.command("view.grid", params: ["visible": savedGrid, "integrated_axes": savedIntegratedAxes])
            failure = nil; updateStatus(); rebuildViewMenu()
            viewControlsPopover?.dismiss(animated: false); viewControlsPopover = nil
            do {
                let folder = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"])
                    .write(to: folder.appendingPathComponent("view-controls-check.json"), options: .atomic)
            } catch { issues.append("View controls report: \(error)") }
            print("View controls check " + (issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")))
        }
        func wait(_ condition: @escaping () -> Bool, remaining: Int = 100, then next: @escaping () -> Void) {
            guard active, generation == expected else { return }
            if condition() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: next); return }
            guard remaining > 0 else { issues.append("state update timed out"); finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(condition, remaining: remaining - 1, then: next) }
        }
        func unchanged() {
            check(state?.document_id == original?.document_id && state?.geometry_revision == original?.geometry_revision &&
                  state?.can_undo == original?.can_undo && state?.selection == original?.selection, "visibility mutated document/history/selection")
        }
        let steps: [(() -> Void, () -> Bool, () -> Void)] = [
            ({ self.setOriginVisibility(visible: false) }, { self.viewPresentation?.visibility == ViewControlsPresentation.Visibility.none }, {
                check(master()?.isOn == false, "none master indicator"); capture("none")
            }),
            ({ control("origin")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.visibility == .all }, {
                check(master()?.isOn == true, "all master indicator"); capture("all")
            }),
            ({ control("origin")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.visibility == ViewControlsPresentation.Visibility.none }, {}),
            ({
                control("individual-references")?.sendActions(for: .primaryActionTriggered)
                control("reference-X")?.sendActions(for: .valueChanged)
            }, { self.viewPresentation?.visibility == .some }, {
                control("back")?.sendActions(for: .primaryActionTriggered)
                check(master()?.isOn == true && master()?.accessibilityValue == ViewText.text("some_visible"), "mixed master indicator/subtitle")
                capture("mixed")
            }),
            ({ control("origin")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.visibility == .all }, {
                let origin = self.viewPresentation?.origin
                self.viewControlPending = true; self.rebuildViewMenu()
                check(master()?.isEnabled == false, "busy master remains enabled")
                self.setOriginVisibility(visible: false)
                self.viewControlPending = false; self.rebuildViewMenu()
                check(self.viewPresentation?.origin == origin, "busy command changed visibility")
            }),
            ({ control("grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.visible != savedGrid }, {
                check(self.viewPresentation?.visibility == .all, "Grid changed references")
            }),
            ({ self.setOriginVisibility(visible: nil) }, { self.viewPresentation?.visibility == ViewControlsPresentation.Visibility.none }, {
                check(self.originVisibility.isEmpty, "Automatic retained overrides")
                check(self.viewPresentation?.grid.visible != savedGrid, "references changed Grid")
            }),
            ({ self.session.command("view.choose_sketch_plane") }, { self.viewPresentation?.origin.choosing == true }, {
                check(self.viewPresentation?.visibility == .all && master()?.isOn == true, "Automatic effective state")
            }),
            ({ self.session.command("view.cancel_plane") }, { self.viewPresentation?.origin.choosing == false }, {
                check(self.viewPresentation?.visibility == ViewControlsPresentation.Visibility.none, "Automatic cancellation state")
            })
        ]
        func step(_ index: Int) {
            guard index < steps.count else {
                let beforeFailure = viewPresentation
                session.command("view.origin", params: ["visible": "invalid"]) { result in
                    if case .success = result { issues.append("invalid command succeeded") }
                    check(self.viewPresentation == beforeFailure && self.originVisibility.isEmpty, "failed command changed state/preferences")
                    unchanged()
                    self.failure = nil; self.updateStatus()
                    control("front")?.sendActions(for: .primaryActionTriggered)
                    wait({ !self.viewControlPending && self.viewPresentation?.camera.standardView == "front" }) {
                        check((control("front") as? UIButton)?.isSelected == true && (control("isometric") as? UIButton)?.isSelected == false, "standard-view selection is not camera-derived")
                        control("isometric")?.sendActions(for: .primaryActionTriggered)
                        wait({ !self.viewControlPending && self.viewPresentation?.camera.standardView == "isometric" }) {
                            control("perspective")?.sendActions(for: .valueChanged)
                            wait({ !self.viewControlPending && (self.viewPresentation?.camera.fov ?? 0) > 0 }) {
                                check((control("perspective") as? UISwitch)?.isOn == true, "Perspective switch is stale")
                                control("perspective")?.sendActions(for: .valueChanged)
                                wait({ !self.viewControlPending && self.viewPresentation?.camera.fov == 0 }) {
                                    check(self.keyboardTop == nil, "View popup opened a keyboard")
                                    unchanged(); capture("panel"); finish()
                                }
                            }
                        }
                    }
                }
                return
            }
            let (run, ready, verify) = steps[index]
            run()
            wait({ !self.viewControlPending && ready() }) { verify(); unchanged(); step(index + 1) }
        }
        wait({ self.viewPresentation != nil && self.state != nil && self.pending.isEmpty }) {
            original = self.state
            let openingState = self.viewPresentation, openingFrame = self.canvas.frame
            self.showViewControls()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                check(self.viewControlsPopover != nil, "View popup did not open")
                if let popover = self.viewControlsPopover?.popoverPresentationController {
                    check(popover.sourceView === self.viewButton && popover.sourceRect.width == WorkspaceStyle.touch,
                          "View popup includes its caption in the anchor")
                    check(abs(popover.sourceRect.midX - self.viewButton.toolIconFrame.midX) < 0.5,
                          "View popup points between the caption and icon")
                } else { issues.append("View popup has no anchor") }
                check(self.viewButton.configuration?.image != nil, "View cube icon is missing")
                check(self.viewPresentation == openingState && self.canvas.frame == openingFrame, "opening View changed the camera or viewport")
                check(self.keyboardTop == nil, "opening View raised a keyboard")
                capture("opened")
                self.session.command("view.grid", params: ["visible": self.gridVisible, "integrated_axes": false]) { _ in
                    step(0)
                }
            }
        }
    }

    /// Opt-in acceptance for the three deferred changes, on a disposable fixture.
    private func checkDeferredChangesOnDevice() {
        let expected = generation, started = Date().timeIntervalSince1970
        let savedStyle = overrideUserInterfaceStyle, savedLegacy = legacyOriginPlanes
        let savedOrigin = originVisibility
        let keys = ["SolidCraft.workspace.legacyOriginPlanes", "SolidCraft.workspace.originVisibility"]
        let defaults = NativeEnvironment.current.preferences, savedDefaults = keys.map { NativeEnvironment.current.preferences?.object(forKey: $0) }
        let candidate = Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else { return }
        var stages: [[String: Any]] = [], issues: [String] = [], finished = false
        func require(_ value: Bool, _ message: String) { if !value { issues.append(message) } }
        func descendants(_ parent: UIView) -> [UIView] { [parent] + parent.subviews.flatMap(descendants) }
        func control(_ id: String) -> UIControl? {
            guard let root = viewControlsPopover?.view else { return nil }
            return descendants(root).first { $0.accessibilityIdentifier == "workspace-view-" + id } as? UIControl
        }
        func report(_ status: String) {
            let value: [String: Any] = ["candidate": candidate, "started_at": started,
                "completed_at": status == "running" ? 0 : Date().timeIntervalSince1970,
                "status": status, "passed": status == "passed", "issues": issues, "stages": stages,
                "library_project_untouched": session.currentProject == nil,
                "coverage": "Physical iPad runtime, production UIKit controls, synthetic finger bridge events, matching presented Metal frames; physical finger/Pencil unverified"]
            do { try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appendingPathComponent("deferred-changes-check.json"), options: .atomic) }
            catch { NSLog("Deferred changes report error: %@", String(describing: error)) }
        }
        func finish(_ error: String? = nil) {
            guard !finished else { return }; finished = true
            if let error { issues.append(error) }
            gridAxesCheckAfterFrame = nil; session.endDevelopmentSelectionTapsCheck()
            viewControlsPopover?.dismiss(animated: false); viewControlsPopover = nil
            overrideUserInterfaceStyle = savedStyle; legacyOriginPlanes = savedLegacy; originVisibility = savedOrigin
            for (key, value) in zip(keys, savedDefaults) { defaults?.set(value, forKey: key) }
            session.command("view.origin_style", params: ["legacy": savedLegacy])
            session.command("view.touch_twist", params: ["enabled": twoFingerTwist])
            session.command("view.origin", params: ["visible": NSNull()])
            for (item, visible) in savedOrigin { session.command("view.origin", params: ["item": item, "visible": visible]) }
            report(issues.isEmpty ? "passed" : "failed")
            NSLog("Deferred changes check %@", issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; "))
        }
        func capture(_ name: String, details: [String: Any] = [:]) {
            let surface: UIView = view.window ?? view
            surface.layoutIfNeeded()
            viewControlsPopover?.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do {
                guard let png = image.pngData() else { throw BridgeError(code: "deferred_check", message: "PNG encoding failed") }
                let filename = "deferred-" + name + ".png"
                try png.write(to: directory.appendingPathComponent(filename), options: .atomic)
                var stage = details; stage["name"] = name; stage["screenshot"] = filename; stages.append(stage); report("running")
            } catch { issues.append(String(describing: error)) }
        }
        func commands(_ values: [(String, [String: Any])], _ done: @escaping () -> Void) {
            guard !finished else { return }
            guard let first = values.first else { done(); return }
            session.command(first.0, params: first.1) { result in
                switch result { case .success: commands(Array(values.dropFirst()), done); case .failure(let error): finish(error.description) }
            }
        }
        func frame(_ name: String, _ done: @escaping () -> Void) {
            commands([("view.grid", ["visible": true])]) {
                self.gridAxesCheckAfterFrame = {
                    // Trait/font changes need their UIKit layout transaction to
                    // settle as well as a matching Metal frame.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        guard !finished else { return }
                        self.viewControlsPopover?.view.setNeedsLayout()
                        capture(name); done()
                    }
                }
            }
        }
        func wait(_ ready: @escaping () -> Bool, remaining: Int = 100, _ done: @escaping () -> Void) {
            guard !finished else { return }
            guard active, generation == expected else { finish("Workspace lifecycle changed"); return }
            if ready() { done(); return }
            guard remaining > 0 else { finish("Native state timed out"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(ready, remaining: remaining - 1, done) }
        }
        func inspectIcons() {
            guard let root = viewControlsPopover?.view else { issues.append("View popup missing"); return }
            let nodes = descendants(root)
            let buttons = nodes.compactMap { $0 as? UIButton }.filter { $0.accessibilityIdentifier?.hasPrefix("workspace-view-") == true && $0.configuration != nil }
            let mainPage = control("fit") != nil
            require(buttons.count >= (mainPage ? 9 : 4) && buttons.allSatisfy { $0.configuration?.image != nil }, "View option icon missing")
            let icons = nodes.compactMap { $0 as? UIImageView }.filter { $0.accessibilityIdentifier?.hasPrefix("workspace-view-icon-") == true }
            require(icons.count >= (mainPage ? 4 : 11) && icons.allSatisfy { $0.image != nil }, "View reference/switch icon missing")
            require(self.keyboardTop == nil, "View popup opened the keyboard")
            require(root.backgroundColor == .clear, "Opaque View background leaked outside native corners")
            require((self.viewControlsPopover?.preferredContentSize.height ?? .infinity) <= 560, "View popup exceeded its scrolling content height limit")
            if let window = root.window {
                let panelFrame = root.convert(root.bounds, to: window)
                let historyFrame = self.featureHistory.convert(self.featureHistory.bounds, to: window)
                require(panelFrame.maxY + 8 <= historyFrame.minY, "View popup covered History")
            }
            for button in buttons {
                button.layoutIfNeeded()
                guard let label = button.titleLabel, let icon = button.imageView else { continue }
                let titleFrame = label.convert(label.bounds, to: button)
                let iconFrame = icon.convert(icon.bounds, to: button)
                require(abs(titleFrame.minX - iconFrame.maxX - 8) < 2, "View title separated from its icon: " + (button.accessibilityIdentifier ?? "unknown"))
                require(button.bounds.height >= WorkspaceStyle.touch, "View action lost its touch target")
                let fitted = label.sizeThatFits(CGSize(width: titleFrame.width, height: .greatestFiniteMagnitude))
                require(fitted.height <= titleFrame.height + 1 && fitted.width <= titleFrame.width + 1,
                        "View title clipped: " + (button.accessibilityIdentifier ?? "unknown"))
            }
        }
        func twists(_ index: Int) {
            let cases: [(Bool, Double, String)] = [(false, 0.4, "twist-disabled"), (true, 0.4, "twist-clockwise"), (true, -0.4, "twist-counterclockwise")]
            guard index < cases.count else { finish(); return }
            let (enabled, angle, name) = cases[index]
            commands([("view.top", [:]), ("view.touch_twist", ["enabled": enabled])]) {
                self.session.developmentTwist(angle, enabled: enabled) { result in
                    switch result {
                    case .success(let delta):
                        capture(name, details: ["enabled": enabled, "expected_radians": enabled ? angle : 0, "actual_radians": delta])
                        twists(index + 1)
                    case .failure(let error): finish(error.description)
                    }
                }
            }
        }
        func planes() {
            self.overrideUserInterfaceStyle = .light
            control("legacy-planes")?.sendActions(for: .valueChanged)
            wait({ !self.viewControlPending && self.legacyOriginPlanes }) {
                require((defaults?.bool(forKey: keys[0]) ?? false), "Legacy plane preference did not persist")
                frame("planes-legacy-light") {
                    control("legacy-planes")?.sendActions(for: .valueChanged)
                    wait({ !self.viewControlPending && !self.legacyOriginPlanes }) {
                        require(!(defaults?.bool(forKey: keys[0]) ?? false), "Neutral plane preference did not persist")
                        self.viewControlsPopover?.dismiss(animated: false); self.viewControlsPopover = nil
                        self.overrideUserInterfaceStyle = .dark
                        frame("planes-neutral-dark") { twists(0) }
                    }
                }
            }
        }
        report("running")
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if !finished { finish("Diagnostic timed out") } }
        wait({ self.state != nil && self.viewPresentation != nil && self.pending.isEmpty }) {
            require(self.session.currentProject == nil, "Diagnostic loaded a library project")
            self.overrideUserInterfaceStyle = .light; self.legacyOriginPlanes = false
            self.browserOpen = false; self.inspectorOpen = false; self.relayoutPanels()
            commands([("view.isometric", [:]), ("view.fit", [:]), ("view.origin_style", ["legacy": false]),
                      ("view.origin", ["group": "planes", "visible": true])]) {
                frame("planes-neutral-light") {
                    self.updateAvailability()
                    self.showViewControls(animated: false)
                    self.viewControlsPopover?.overrideUserInterfaceStyle = .light
                    wait({ self.viewControlsPopover?.view.window != nil && self.viewControlsPopover?.isBeingPresented == false }) {
                        frame("menu-light") {
                            inspectIcons()
                            self.viewControlsPopover?.overrideUserInterfaceStyle = .dark
                            frame("menu-dark") {
                                inspectIcons()
                                let category = self.viewControlsPopover?.traitCollection.preferredContentSizeCategory ?? .large
                                self.viewControlsPopover?.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
                                frame("menu-large-text") {
                                    inspectIcons()
                                    let scroll = self.viewControlsPopover?.view.subviews.compactMap { $0 as? UIScrollView }.first
                                    require((scroll?.contentSize.height ?? 0) > (scroll?.bounds.height ?? 0), "Large View page did not scroll")
                                    if let scroll { scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false) }
                                    frame("menu-large-text-scrolled") {
                                        inspectIcons()
                                        if let button = control("individual-references"), let scroll {
                                            require(scroll.bounds.contains(button.convert(button.bounds, to: scroll)), "Last View option was unreachable")
                                        }
                                        self.viewControlsPopover?.traitOverrides.preferredContentSizeCategory = category
                                        control("individual-references")?.sendActions(for: .primaryActionTriggered)
                                        self.overrideUserInterfaceStyle = .dark
                                        frame("references-dark") { inspectIcons(); planes() }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Disposable native fixture; real View controls and Rust presentation state.
    /// A fresh presented frame precedes every capture. No project is loaded/saved.
    private func checkGridAxesOnDevice() {
        let expected = generation
        let savedOrigin = originVisibility, savedGrid = gridVisible, savedAxes = integratedGridAxes, savedVertical = verticalGrid
        let savedAxisLabels = axisLabelsVisible
        let savedVisualPlanes = visualPlaneSelection, savedRevealPlanes = revealSketchPlanes
        let defaults = NativeEnvironment.current.preferences
        let keys = ["SolidCraft.workspace.originVisibility", "SolidCraft.workspace.gridVisible", "SolidCraft.workspace.integratedGridAxes", "SolidCraft.workspace.axisLabels", "SolidCraft.workspace.verticalGrid"]
        let savedDefaults = keys.map { defaults?.object(forKey: $0) }
        let started = Date().timeIntervalSince1970
        let runID = UUID().uuidString
        let candidate = Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"
        var original: WorkspaceState?
        var issues: [String] = []
        var stages: [[String: Any]] = []
        var finished = false
        guard let directory = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            NSLog("Grid axes check FAIL: evidence directory unavailable"); return
        }
        func check(_ value: Bool, _ message: String) { if !value { issues.append(message) } }
        func control(_ id: String, in parent: UIView? = nil) -> UIControl? {
            guard let parent = parent ?? viewControlsPopover?.view else { return nil }
            if parent.accessibilityIdentifier == "workspace-view-" + id { return parent as? UIControl }
            for child in parent.subviews { if let found = control(id, in: child) { return found } }
            return nil
        }
        func axes(_ expected: [String]) -> Bool {
            guard let presentation = viewPresentation else { return false }
            return Self.originItems.allSatisfy { presentation.originVisible($0) == expected.contains($0) }
        }
        func save(_ status: String) {
            let report: [String: Any] = ["status": status, "passed": status == "passed", "candidate": candidate,
                "run_id": runID, "started_at": started, "completed_at": status == "running" ? 0 : Date().timeIntervalSince1970,
                "coverage": "Physical native runtime; programmatic View controls and rendered captures; physical touch/Pencil unverified",
                "library_project_untouched": session.currentProject == nil, "issues": issues, "stages": stages]
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("grid-axes-check.json"), options: .atomic)
            } catch { NSLog("Grid axes evidence write FAIL: %@", error.localizedDescription) }
        }
        func finish(_ error: String? = nil) {
            guard !finished else { return }; finished = true
            if let error { issues.append(error) }
            gridAxesCheckAfterFrame = nil
            if planeChoosing || planeDraft != nil { cancelSketchPlane() }
            visualPlaneSelection = savedVisualPlanes; revealSketchPlanes = savedRevealPlanes
            originVisibility = savedOrigin; gridVisible = savedGrid; integratedGridAxes = savedAxes; verticalGrid = savedVertical
            axisLabelsVisible = savedAxisLabels; showReferenceLabels(latestReferenceLabels)
            for (key, value) in zip(keys, savedDefaults) { defaults?.set(value, forKey: key) }
            session.command("view.origin", params: ["visible": NSNull()])
            for (item, visible) in savedOrigin { session.command("view.origin", params: ["item": item, "visible": visible]) }
            session.command("view.grid", params: ["visible": savedGrid, "vertical": savedVertical, "integrated_axes": savedAxes])
            viewControlsPopover?.dismiss(animated: false); viewControlsPopover = nil
            failure = nil; updateStatus(); rebuildViewMenu()
            save(issues.isEmpty ? "passed" : "failed")
            NSLog("Grid axes check %@", issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; "))
        }
        func unchanged() {
            check(state?.document_id == original?.document_id && state?.geometry_revision == original?.geometry_revision &&
                  state?.can_undo == original?.can_undo && state?.selection == original?.selection, "grid axes changed document/history/selection")
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            let filename = "grid-axes-" + stage + ".png"
            do {
                guard let data = image.pngData() else { throw NSError(domain: "GridAxesCheck", code: 1) }
                try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
                stages.append(["stage": stage, "screenshot": filename,
                    "visible": Self.originItems.filter { viewPresentation?.originVisible($0) == true },
                    "integrated_axes": viewPresentation?.grid.integrated_axes == true,
                    "grid_visible": viewPresentation?.grid.visible == true])
                save("running")
            } catch { issues.append("capture " + stage + ": " + String(describing: error)) }
        }
        func wait(_ condition: @escaping () -> Bool, remaining: Int = 100, then next: @escaping () -> Void) {
            guard !finished else { return }
            guard active, generation == expected else { finish("workspace lifecycle changed"); return }
            if condition() { next(); return }
            guard remaining > 0 else { finish("state update timed out"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(condition, remaining: remaining - 1, then: next) }
        }
        let steps: [(String, () -> Void, () -> Bool, () -> Void)] = [
            ("top", { control("top")?.sendActions(for: .primaryActionTriggered) }, { self.viewPresentation?.camera.standardView == "top" && axes(["X", "Y"]) }, {
                check((control("integrated-axes") as? UISwitch)?.isOn == true, "grid axes switch did not follow renderer")
            }),
            ("explicit-z", {
                control("individual-references")?.sendActions(for: .primaryActionTriggered)
                control("reference-Z")?.sendActions(for: .valueChanged)
            }, { axes(["X", "Y", "Z"]) }, {}),
            ("z-hidden", { control("reference-Z")?.sendActions(for: .valueChanged) }, { axes(["X", "Y"]) }, {}),
            ("automatic", {
                control("automatic")?.sendActions(for: .primaryActionTriggered)
                control("back")?.sendActions(for: .primaryActionTriggered)
            }, { self.originVisibility.isEmpty && axes(["X", "Y"]) }, {}),
            ("grid-hidden", { control("grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.visible == false && axes([]) }, {}),
            ("grid-restored", { control("grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.visible == true && axes(["X", "Y"]) }, {}),
            ("legacy", { control("integrated-axes")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.integrated_axes == false && axes([]) }, {
                check(defaults?.object(forKey: "SolidCraft.workspace.integratedGridAxes") as? Bool == false, "legacy preference did not persist")
            }),
            ("integrated", { control("integrated-axes")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.integrated_axes == true && axes(["X", "Y"]) }, {
                check(defaults?.object(forKey: "SolidCraft.workspace.integratedGridAxes") as? Bool == true, "integrated preference did not persist")
                self.viewControlPending = true; self.rebuildViewMenu()
                check(control("integrated-axes")?.isEnabled == false, "busy grid-axis switch remained enabled")
                self.toggleIntegratedGridAxes()
                self.viewControlPending = false; self.rebuildViewMenu()
                check(self.integratedGridAxes, "busy grid-axis switch changed preference")
            }),
            ("front", { control("front")?.sendActions(for: .primaryActionTriggered) }, { self.viewPresentation?.camera.standardView == "front" && axes(["X", "Y"]) }, {}),
            ("vertical-enabled", { control("vertical-grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.vertical == true && axes(["X", "Y", "Z"]) }, {
                check((defaults?.bool(forKey: "SolidCraft.workspace.verticalGrid") ?? false), "vertical grid preference did not persist")
            }),
            ("right-vertical", { control("right")?.sendActions(for: .primaryActionTriggered) }, { self.viewPresentation?.camera.standardView == "right" && axes(["X", "Y", "Z"]) }, {}),
            ("vertical-disabled", { control("vertical-grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.vertical == false && axes(["X", "Y"]) }, {
                check(!(defaults?.bool(forKey: "SolidCraft.workspace.verticalGrid") ?? false), "disabled vertical grid preference did not persist")
            }),
            ("isometric", { control("isometric")?.sendActions(for: .primaryActionTriggered) }, { self.viewPresentation?.camera.standardView == "isometric" && axes(["X", "Y"]) }, {}),
            ("isometric-z", {
                control("individual-references")?.sendActions(for: .primaryActionTriggered)
                control("reference-Z")?.sendActions(for: .valueChanged)
            }, { axes(["X", "Y", "Z"]) }, {
                check(Self.originAxes.allSatisfy { self.referenceLabels[$0] == nil }, "axis labels visible by default")
            }),
            ("axis-labels-shown", { control("axis-labels")?.sendActions(for: .valueChanged) }, { self.axisLabelsVisible }, {
                check(self.referenceLabels["Z"] != nil, "axis labels preference did not restore the visible Z label")
                check((defaults?.bool(forKey: "SolidCraft.workspace.axisLabels") ?? false), "axis labels preference did not persist")
            }),
            ("axis-labels-hidden", { control("axis-labels")?.sendActions(for: .valueChanged) }, { !self.axisLabelsVisible }, {
                check(Self.originAxes.allSatisfy { self.referenceLabels[$0] == nil }, "axis labels preference left visible labels")
                check(!(defaults?.bool(forKey: "SolidCraft.workspace.axisLabels") ?? false), "hidden axis labels preference did not persist")
            }),
            ("grid-hidden-explicit", {
                control("back")?.sendActions(for: .primaryActionTriggered)
                control("grid")?.sendActions(for: .valueChanged)
            }, { self.viewPresentation?.grid.visible == false && axes(["Z"]) }, {}),
            ("grid-restored-explicit", { control("grid")?.sendActions(for: .valueChanged) }, { self.viewPresentation?.grid.visible == true && axes(["X", "Y", "Z"]) }, {}),
            ("sketch-planes-hidden", { self.setOriginVisibility(visible: false) }, { axes([]) }, {}),
            ("sketch-planes-revealed", {
                self.viewControlsPopover?.dismiss(animated: false); self.viewControlsPopover = nil
                self.visualPlaneSelection = true; self.revealSketchPlanes = true
                self.createSketchButton.sendActions(for: .touchUpInside)
            }, { self.planeChoosing && self.viewPresentation?.origin.choosing == true && axes(["XY", "XZ", "YZ"]) }, {
                check(Self.originItems.allSatisfy { self.originVisibility[$0] == false }, "plane picker changed saved Hide all")
            }),
            ("sketch-planes-cancelled", { self.cancelSketchPlane() }, { self.viewPresentation?.origin.choosing == false && axes([]) }, {}),
            ("sketch-planes-legacy", {
                self.revealSketchPlanes = false
                self.createSketchButton.sendActions(for: .touchUpInside)
            }, { self.planeChoosing && self.viewPresentation?.origin.choosing == true && axes([]) }, {}),
            ("sketch-planes-legacy-cancelled", { self.cancelSketchPlane() }, { self.viewPresentation?.origin.choosing == false && axes([]) }, {})
        ]
        func step(_ index: Int) {
            guard !finished else { return }
            guard index < steps.count else { unchanged(); finish(); return }
            let (name, action, ready, verify) = steps[index]
            action()
            wait({ !self.viewControlPending && ready() }) {
                verify(); unchanged()
                // A no-op viewport command schedules a fresh frame after its
                // completion; capture only after that frame has been presented.
                self.session.command("view.grid", params: ["visible": self.viewPresentation?.grid.visible ?? true]) { result in
                    if case .failure(let error) = result { finish(error.description); return }
                    self.gridAxesCheckAfterFrame = {
                        DispatchQueue.main.async {
                            guard !finished else { return }
                            capture(name); step(index + 1)
                        }
                    }
                }
            }
        }
        save("running")
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { if !finished { finish("diagnostic timed out") } }
        wait({ self.viewPresentation != nil && self.state != nil && self.pending.isEmpty }) {
            original = self.state
            self.session.command("view.origin", params: ["visible": NSNull()]) { result in
                if case .failure(let error) = result { finish(error.description); return }
                self.originVisibility = [:]
                self.session.command("view.grid", params: ["visible": true, "vertical": false, "integrated_axes": true]) { result in
                    if case .failure(let error) = result { finish(error.description); return }
                    self.gridVisible = true; self.integratedGridAxes = true; self.verticalGrid = false
                    self.axisLabelsVisible = false; self.showReferenceLabels(self.latestReferenceLabels)
                    self.showViewControls()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        guard self.viewControlsPopover != nil else { finish("View panel did not open"); return }
                        step(0)
                    }
                }
            }
        }
    }

    /// Synthetic UIKit acceptance with real native commands; never opens a library project.
    private func checkReferenceDimensionsOnDevice() {
        let expected = generation
        var log = "Reference dimension candidate: " + (Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped") + "\n"
        func record(_ message: String) {
            log += message + "\n"; print(message)
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                try Data(log.utf8).write(to: directory.appendingPathComponent("reference-dimension-check.log"), options: .atomic)
            } catch { print("Reference dimension check FAIL: \(error)") }
        }
        func wait(_ stage: String, remaining: Int = 100, until condition: @escaping () -> Bool, then action: @escaping () -> Void) {
            guard active, generation == expected else { return }
            if condition() { record(stage); action(); return }
            guard remaining > 0 else { record("Reference dimension check FAIL: " + stage); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                wait(stage, remaining: remaining - 1, until: condition, then: action)
            }
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                guard let data = image.pngData() else { record("Reference dimension check FAIL: image encoding"); return }
                try data.write(to: directory.appendingPathComponent("reference-dimension-" + stage + ".png"), options: .atomic)
            } catch { record("Reference dimension check FAIL: \(error)") }
        }
        func button(_ id: String) -> WorkspaceButton? {
            properties.arrangedSubviews.compactMap { $0 as? WorkspaceButton }.first { $0.accessibilityIdentifier == id }
        }
        func hasDimension(driven: Bool) -> Bool {
            let dimensions = state?.sketch?.constraints.filter(\.dimension) ?? []
            return dimensions.count == 1 && dimensions.first?.driven == driven &&
                sketchAnnotations.values.contains { $0.driven == driven && $0.dimension_type == nil && abs($0.value - 50) < 0.001 }
        }
        func selectDimension(_ next: @escaping () -> Void) {
            guard let dimension = state?.sketch?.constraints.first(where: \.dimension) else { record("Reference dimension check FAIL: missing dimension"); return }
            session.selectEntity(["type": "sketch_constraint", "id": dimension.id], additive: false) { result in
                switch result {
                case .failure(let error): record("Reference dimension check FAIL: \(error)")
                case .success:
                    wait("dimension selected", until: { button("workspace-toggle-reference-dimension") != nil }, then: next)
                }
            }
        }
        func toggle(to driven: Bool, _ next: @escaping () -> Void) {
            wait("dimension ready to tap", until: {
                self.sketchAnnotations.values.contains { $0.dimension_type == nil && self.annotationEditable($0) }
            }) {
                guard let annotation = self.sketchAnnotations.values.first(where: { $0.dimension_type == nil }) else { return }
                self.canvas.onDimensionTap?(annotation.id)
                wait("tapped dimension popover", until: {
                    self.inlineNumericEditor?.view.window != nil && self.inlineNumericEditor?.isBeingPresented == false && self.editor?.busy == false
                }) {
                    guard let editor = self.editor,
                          editor.readOnly == !driven,
                          editor.actionFooter.apply.isHidden == !driven,
                          editor.field.isEnabled == driven,
                          !editor.actionFooter.mode.isHidden,
                          editor.actionFooter.mode.accessibilityLabel == SketchText.text(driven ? "make_reference" : "make_driving"),
                          driven || (!editor.field.isFirstResponder && !editor.panelKeypadVisible && self.numericToken == nil) else {
                        record("Reference dimension check FAIL: incorrect popover mode"); return
                    }
                    capture(driven ? "driving-selected" : "reference-selected")
                    func convert() {
                        editor.actionFooter.mode.sendActions(for: .touchUpInside)
                        wait(driven ? "made reference" : "made driving", until: {
                            hasDimension(driven: driven) && !self.numericEditing && self.pending.isEmpty && self.presentedViewController == nil
                        }, then: next)
                    }
                    if driven {
                        editor.field.text = "100 mm"; editor.field.sendActions(for: .editingChanged)
                        editor.onPreview?("100 mm")
                        wait("uncommitted driving preview", until: {
                            !editor.busy && self.sketchAnnotations.values.contains { $0.dimension_type == nil && abs($0.value - 100) < 0.001 }
                        }) {
                            editor.field.text = "1 / 0"; editor.field.sendActions(for: .editingChanged)
                            let revision = editor.draft.revision
                            wait("invalid expression still permits conversion", until: {
                                !editor.busy && editor.completedPreviewRevision == revision && !editor.draft.isValidated && editor.actionFooter.mode.isEnabled
                            }, then: convert)
                        }
                    } else { convert() }
                }
            }
        }
        let commands: [(String, [String: Any])] = [
            ("file.new", [:]), ("sketch.create", ["plane": "XY"]),
            ("sketch.line", ["points": [[0, 0], [30, 40]], "ids": ["reference-check"], "infer": false, "connect": false]),
            ("tool.set", ["tool": "select"]), ("view.fit", [:])
        ]
        func setup(_ index: Int) {
            guard active, generation == expected else { return }
            guard index < commands.count else {
                inspectorOpen = true; browserOpen = false; rebuildInspector(); relayoutPanels()
                session.selectEntity(["type": "sketch_curve", "id": "reference-check"], additive: false) { result in
                    switch result {
                    case .failure(let error): record("Reference dimension check FAIL: \(error)")
                    case .success:
                        wait("reference type menu available", until: {
                            button("workspace-create-reference-dimension")?.menu?.children.contains { $0.title == SketchText.text("length") } == true
                        }) {
                            capture("create")
                            guard let reference = button("workspace-create-reference-dimension"),
                                  let action = reference.menu?.children.compactMap({ $0 as? UIAction }).first(where: { $0.title == SketchText.text("length") }) else { return }
                            action.performWithSender(reference, target: nil)
                            wait("reference created without numeric editor", until: { hasDimension(driven: true) && !self.numericEditing && self.pending.isEmpty }) {
                                toggle(to: false) {
                                    toggle(to: true) {
                                        self.run("edit.undo")
                                        wait("undo restores driving", until: { hasDimension(driven: false) && self.pending.isEmpty }) {
                                            self.run("edit.redo")
                                            wait("redo restores reference", until: { hasDimension(driven: true) && self.pending.isEmpty }) {
                                                selectDimension {
                                                    guard button("workspace-edit-dimension") == nil else { record("Reference dimension check FAIL: reference is editable"); return }
                                                    capture("reference-final")
                                                    guard let annotation = self.sketchAnnotations.values.first(where: { $0.dimension_type == nil }) else { return }
                                                    self.canvas.onDimensionTap?(annotation.id)
                                                    wait("reference reopened after conversion", until: { self.editor?.readOnly == true && self.inlineNumericEditor?.isBeingPresented == false }) {
                                                        self.editor?.actionFooter.cancel.sendActions(for: .touchUpInside)
                                                        wait("reference Close releases editing context", until: { !self.numericEditing && self.numericContext == nil && self.presentedViewController == nil }) {
                                                            record("Reference dimension check PASS")
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                return
            }
            let (command, params) = commands[index]
            session.command(command, params: params) { result in
                switch result {
                case .failure(let error): record("Reference dimension check FAIL: \(error)")
                case .success: setup(index + 1)
                }
            }
        }
        record("Reference dimension check started"); setup(0)
    }

    func checkInlineDimensionsOnDevice() {
        print("Inline dimension candidate: " + (Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped"))
        let expected = generation
        freeDimensions = true; repeatRectangles = false; inlineDimensions = true
        let commands: [(String, [String: Any])] = [
            ("file.new", [:]),
            ("sketch.create", ["plane": "XY"]),
            ("tool.free_dimensions", ["enabled": true]),
            ("tool.repeat_rectangles", ["enabled": false]),
            ("tool.set", ["tool": "sketch.rectangle.two_point"])
        ]
        func step(_ index: Int) {
            guard active, generation == expected else { return }
            guard index < commands.count else {
                session.proposeSketchTransform(command: "sketch.rectangle.two_point", params: ["p0": [-30, -20], "p1": [30, 20], "connect": false], commit: true) { result in
                    guard self.active, self.generation == expected else { return }
                    switch result {
                    case .failure(let error): self.showFailure(error)
                    case .success:
                        self.session.command("view.fit") { result in
                            guard self.active, self.generation == expected else { return }
                            switch result {
                            case .failure(let error): self.showFailure(error)
                            case .success:
                                self.browserOpen = false; self.inspectorOpen = false; self.relayoutPanels()
                                print("Inline dimension fixture READY: tap an unselected edge's size helper")
                                if ProcessInfo.processInfo.arguments.contains("--inline-dimension-check-run") { self.verifyInlineDimensionsOnDevice() }
                            }
                        }
                    }
                }
                return
            }
            let (command, params) = commands[index]
            session.command(command, params: params) { result in
                switch result {
                case .failure(let error): self.showFailure(error)
                case .success: step(index + 1)
                }
            }
        }
        step(0)
    }

    /// Exercises the actual UIKit editor and native transactions; contact grammar
    /// is checked separately by the deterministic tracker/viewport tests.
    private func verifyInlineDimensionsOnDevice() {
        let expected = generation
        let started = Date().timeIntervalSince1970
        var appearanceFailures: [String] = []
        func wait(_ stage: String, remaining: Int = 100, until condition: @escaping () -> Bool, then action: @escaping () -> Void) {
            guard active, generation == expected else { return }
            if condition() { action(); return }
            guard remaining > 0 else { print("Inline dimension check FAIL: " + stage); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                wait(stage, remaining: remaining - 1, until: condition, then: action)
            }
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            for annotation in sketchAnnotations.values {
                guard let control = annotationLabels[annotation.id],
                      let caption = control.subviews.compactMap({ $0 as? UILabel }).first,
                      let outline = caption.layer.sublayers?.compactMap({ $0 as? CAShapeLayer }).first else {
                    appearanceFailures.append(stage + ": missing dimension caption"); continue
                }
                let helper = annotation.dimension_type != nil
                let bold = caption.font.fontDescriptor.symbolicTraits.contains(.traitBold)
                if bold != (distinguishDimensions && !helper && !annotation.driven) ||
                    outline.isHidden != (!distinguishDimensions || annotation.driven) ||
                    outline.lineWidth != (distinguishDimensions && !annotation.driven ? 1 : 0) ||
                    (outline.lineDashPattern != nil) != (distinguishDimensions && helper) ||
                    control.bounds.width < 44 || control.bounds.height < 44 {
                    appearanceFailures.append(stage + ": incorrect dimension appearance for " + annotation.id)
                }
                if helper && control.accessibilityLabel != SketchText.text("unapplied_dimension") {
                    appearanceFailures.append(stage + ": helper announced as an applied dimension")
                }
            }
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                guard let data = image.pngData() else { print("Inline dimension check FAIL: image encoding"); return }
                try data.write(to: directory.appendingPathComponent("inline-dimension-" + stage + ".png"), options: .atomic)
            } catch { print("Inline dimension check FAIL: \(error)") }
        }
        var helperEntity: SketchAnnotationPresentation?
        func selectEdge(_ next: @escaping () -> Void) {
            guard let entity = helperEntity else { print("Inline dimension check FAIL: missing edge"); return }
            session.selectEntity(entity.entity.dictionary, additive: false) { result in
                switch result {
                case .failure(let error): print("Inline dimension check FAIL: \(error)")
                case .success:
                    wait("edge annotation", until: { self.sketchAnnotations.values.contains { $0.selected && !$0.driven } }, then: next)
                }
            }
        }
        func openEditor(selectedOnly: Bool = true, _ next: @escaping () -> Void) {
            func eligible(_ annotation: SketchAnnotationPresentation) -> Bool {
                self.annotationEditable(annotation) && (selectedOnly ? annotation.selected : annotation.id == helperEntity?.id)
            }
            wait("available dimension value", until: { self.sketchAnnotations.values.contains(where: eligible) }) {
                guard let annotation = self.sketchAnnotations.values.first(where: eligible) else { return }
                self.canvas.onDimensionTap?(annotation.id)
                wait("focused popover", until: { self.inlineNumericEditor != nil && self.editor?.field.isFirstResponder == true }, then: next)
            }
        }
        func hasDimension(_ expression: String) -> Bool {
            state?.sketch?.constraints.filter(\.dimension).count == 1 &&
                state?.sketch?.constraints.contains { $0.dimension && $0.expression == expression } == true
        }
        func checkDeletion() {
            guard let editor = self.editor, !editor.actionFooter.delete.isHidden else {
                print("Inline dimension check FAIL: existing dimension has no Delete action"); return
            }
            capture("delete-editor")
            editor.field.insertText("110 mm"); editor.onPreview?(editor.field.text ?? "")
            wait("preview before deletion", until: { !editor.busy && self.sketchAnnotations.values.contains { abs($0.value - 110) < 0.001 } }) {
                // An invalid replacement expression must not prevent deletion or
                // commit the preceding good preview into the document.
                editor.field.text = "1 / 0"
                editor.field.sendActions(for: .editingChanged)
                let invalidRevision = editor.draft.revision
                wait("invalid expression before deletion", until: { !editor.busy && editor.completedPreviewRevision == invalidRevision && !editor.draft.isValidated }) {
                    guard editor.actionFooter.delete.isEnabled else {
                        print("Inline dimension check FAIL: invalid expression disabled deletion"); return
                    }
                    capture("delete-invalid")
                    editor.actionFooter.delete.sendActions(for: .touchUpInside)
                    wait("dimension deleted with geometry retained", until: {
                        !self.numericEditing && self.pending.isEmpty && self.state?.sketch?.curves.count == 4 &&
                        self.state?.sketch?.constraints.contains(where: \.dimension) == false &&
                        self.sketchAnnotations.values.contains { $0.dimension_type != nil && abs($0.value - 80) < 0.001 }
                    }) {
                        capture("deleted")
                        self.run("edit.undo")
                        wait("single undo restores original dimension", until: { hasDimension("80 mm") && self.state?.sketch?.curves.count == 4 }) {
                            capture("delete-undone")
                            self.run("edit.redo")
                            wait("redo deletes dimension again", until: { self.pending.isEmpty && self.state?.sketch?.constraints.contains(where: \.dimension) == false && self.state?.sketch?.curves.count == 4 }) {
                                capture("delete-redone")
                                self.run("edit.undo")
                                wait("settled applied dimension", until: { hasDimension("80 mm") && self.pending.isEmpty && self.presentedViewController == nil }) {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                        capture("styles")
                                        do {
                                            let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                                            let report: [String: Any] = ["passed": appearanceFailures.isEmpty, "started_at": started,
                                                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                                                "appearance_failures": appearanceFailures,
                                                "coverage": "Real UIKit dimension styles, legacy appearance preference, Apply, preview/cancel, deletion, single Undo/Redo; physical contacts unverified"]
                                            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                                                .write(to: directory.appendingPathComponent("dimension-delete-check.json"), options: .atomic)
                                        } catch { print("Inline dimension check FAIL: \(error)"); return }
                                        guard appearanceFailures.isEmpty else { print("Inline dimension check FAIL: \(appearanceFailures)"); return }
                                        print("Inline dimension check PASS: helpers, Apply, repeat edit, Preview/Cancel, Undo/Redo, Delete dimension after invalid expression, geometry retained, single deletion Undo/Redo; physical contacts unverified")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        func checkUndoRedo() {
            run("edit.undo")
            wait("undo", until: { self.state?.sketch?.constraints.contains(where: \.dimension) == false }) {
                self.run("edit.redo")
                wait("redo", until: { hasDimension("80 mm") }) {
                    selectEdge {
                        openEditor {
                            capture("editor")
                            checkDeletion()
                        }
                    }
                }
            }
        }
        wait("rectangle fixture and free helpers", until: { self.state?.sketch?.curves.count == 4 && self.state?.active_tool == "select" && self.sketchAnnotations.values.filter { $0.dimension_type != nil }.count == 2 }) {
            guard self.state?.active_tool == "select", self.state?.selection.isEmpty == true,
                  self.sketchAnnotations.values.allSatisfy({ !$0.selected }), !self.numericEditing,
                  self.inlineNumericEditor == nil else {
                print("Inline dimension check FAIL: rectangle did not return to unselected helpers without an automatic editor"); return
            }
            helperEntity = self.sketchAnnotations.values.filter { $0.dimension_type != nil }.min { $0.points[1] < $1.points[1] }
            capture("helpers")
            for stage in ["appearance-toggled", "appearance-restored"] {
                self.distinguishDimensions.toggle()
                NativeEnvironment.current.preferences?.set(self.distinguishDimensions, forKey: "SolidCraft.workspace.distinguishDimensions")
                self.showSketchAnnotations(Array(self.sketchAnnotations.values))
                if (NativeEnvironment.current.preferences?.bool(forKey: "SolidCraft.workspace.distinguishDimensions") ?? false) != self.distinguishDimensions {
                    appearanceFailures.append("dimension appearance preference did not persist")
                }
                capture(stage)
            }
            openEditor(selectedOnly: false) {
                guard let editor = self.editor, let range = editor.field.selectedTextRange,
                      editor.field.offset(from: range.start, to: range.end) == (editor.field.text ?? "").utf16.count else {
                    print("Inline dimension check FAIL: expression was not selected"); return
                }
                guard editor.actionFooter.delete.isHidden && editor.actionFooter.mode.isHidden else {
                    print("Inline dimension check FAIL: free helper has a saved-dimension action"); return
                }
                capture("initial-editor")
                editor.field.insertText("80 mm"); editor.onApply?(editor.field.text ?? "")
                wait("apply and opposite helper suppression", until: { !self.numericEditing && hasDimension("80 mm") && self.sketchAnnotations.values.contains { abs($0.value - 80) < 0.001 } && self.sketchAnnotations.values.filter { $0.dimension_type != nil }.count == 1 }) {
                    capture("applied")
                    selectEdge {
                        openEditor {
                            guard let editor = self.editor else { return }
                            editor.field.insertText("100 mm"); editor.onPreview?(editor.field.text ?? "")
                            wait("preview", until: { !editor.busy && self.sketchAnnotations.values.contains { abs($0.value - 100) < 0.001 } }) {
                                editor.onCancel?()
                                wait("cancel", until: { !self.numericEditing && hasDimension("80 mm") }) { checkUndoRedo() }
                            }
                        }
                    }
                }
            }
        }
    }

    func checkBrowserOnDevice() {
        appearance = 2
        featuresInBrowser = false
        originExpanded = false
        configureChrome(); applyAppearance()
        func capture(_ name: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                guard let data = image.pngData() else { print("Browser check FAIL: image encoding"); return }
                try data.write(to: directory.appendingPathComponent("browser-check-" + name + ".png"), options: .atomic)
                print("Browser check CAPTURE \(name)")
            } catch { print("Browser check FAIL: \(error)") }
        }
        func eye(_ row: WorkspaceRow) -> WorkspaceButton? {
            guard let index = visibleRows.firstIndex(where: { $0.id == row.id }),
                  let cell = table.cellForRow(at: IndexPath(row: index, section: 1)),
                  let controls = cell.accessoryView as? UIStackView else { return nil }
            return controls.arrangedSubviews.compactMap { $0 as? WorkspaceButton }.first
        }
        browserCheckWorkspace = { [weak self] value in
            guard let self, value.rows.contains(where: { $0.label == "Frame" }) else { return }
            self.browserCheckWorkspace = nil
            self.browserButton.sendActions(for: .touchUpInside)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.active, let frame = self.layout?.browser,
                      let row = self.visibleRows.first(where: { $0.id == "body:Post" }), let button = eye(row) else {
                    print("Browser check FAIL: browser or eye unavailable"); return
                }
                if ProcessInfo.processInfo.arguments.contains("--browser-swipes-check") {
                    self.checkBrowserSwipesOnDevice(capture: capture)
                    return
                }
                if ProcessInfo.processInfo.arguments.contains("--browser-actions-check") {
                    self.checkBrowserActionsOnDevice(row, source: self.table.cellForRow(at: IndexPath(row: self.visibleRows.firstIndex(where: { $0.id == row.id }) ?? 0, section: 1)), capture: capture)
                    return
                }
                var issues: [String] = []
                if self.visibleRows.contains(where: { $0.kind == "feature" && $0.browser?.folder != "construction" }) {
                    issues.append("history operations leaked into the default browser")
                }
                for cell in self.table.visibleCells where cell.accessibilityIdentifier?.hasPrefix("workspace-row-") == true {
                    guard let content = cell.contentConfiguration as? UIListContentConfiguration else { issues.append("missing content"); continue }
                    if content.image == nil || content.secondaryText != nil { issues.append("missing icon or extra subtitle") }
                }
                for control in [self.top, self.railScroll, self.browserButton, self.historyActions, self.featureHistory] where control.frame.intersects(frame) {
                    issues.append("overlapping chrome")
                }
                let menu = self.browserMenu(row)
                if !menu.children.contains(where: { $0.title == BrowserText.text("rename") }) { issues.append("missing long-press Rename") }
                if !menu.children.contains(where: { $0.title == BrowserText.text("move_to_folder") }) { issues.append("missing folder move") }
                print("Browser check ROWS \(issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; "))")
                capture("dark")
                self.browserCheckWorkspace = { [weak self] value in
                    guard let self, let hidden = value.rows.first(where: { $0.id == row.id }), hidden.browser?.visible == false else { return }
                    self.browserCheckWorkspace = nil
                    print("Browser check HIDE PASS")
                    capture("hidden")
                    self.browserCheckWorkspace = { [weak self] value in
                        guard let self, value.rows.first(where: { $0.id == row.id })?.browser?.visible == true else { return }
                        self.browserCheckWorkspace = nil
                        self.appearance = 1; self.applyAppearance(); self.table.reloadData()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            capture("light")
                            self.appearance = 2; self.applyAppearance(); self.table.reloadData()
                            print("Browser check SHOW PASS")
                            self.checkBrowserSearchOnDevice(capture: capture)
                        }
                    }
                    eye(hidden)?.sendActions(for: .touchUpInside)
                }
                button.sendActions(for: .touchUpInside)
            }
        }
        session.command("browser.group", params: ["folder": "bodies", "name": "Frame", "items": ["Base"]])
    }

    /// Actual delegate configurations and public UIKit handlers on a disposable
    /// fixture. Physical finger swipes remain separate from these handler calls.
    private func checkBrowserSwipesOnDevice(capture: @escaping (String) -> Void) {
        let started = Date().timeIntervalSince1970
        var issues: [String] = [], screenshots: [String] = []
        var finished = false
        rebuildMenus()
        func check(_ value: Bool, _ message: String) { if !value { issues.append(message) } }
        func shot(_ name: String) {
            capture("swipes-" + name)
            screenshots.append("browser-check-swipes-" + name + ".png")
        }
        func finish() {
            guard !finished else { return }; finished = true
            self.browserDeleteConfirmation = nil; self.browserNameSubmission = nil
            self.rebuildMenus()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["passed": issues.isEmpty, "issues": issues, "started_at": started,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "screenshots": screenshots, "input": "real swipe delegate configurations and UIContextualAction handlers; physical finger swipes unverified"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("browser-swipes-check.json"), options: .atomic)
            } catch { print("Browser swipes check FAIL: \(error)"); return }
            print("Browser swipes check \(issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")); complete")
        }
        func wait(_ label: String, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            let deadline = Date().addingTimeInterval(30)
            func poll() {
                guard !finished else { return }
                if ready() { self.view.layoutIfNeeded(); next(); return }
                if Date() >= deadline { issues.append("timeout: " + label); finish(); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: poll)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: poll)
        }
        func invoke(_ id: String, leading: Bool, title: String) -> UIContextualAction? {
            guard let index = self.visibleRows.firstIndex(where: { $0.id == id }) else { issues.append("missing row: " + id); finish(); return nil }
            let path = IndexPath(row: index, section: 1)
            self.table.scrollToRow(at: path, at: .middle, animated: false); self.table.layoutIfNeeded()
            let config = leading ? self.tableView(self.table, leadingSwipeActionsConfigurationForRowAt: path)
                : self.tableView(self.table, trailingSwipeActionsConfigurationForRowAt: path)
            guard let config, let action = config.actions.first(where: { $0.title == title }), let cell = self.table.cellForRow(at: path) else {
                issues.append("missing swipe: " + title); finish(); return nil
            }
            check(!config.performsFirstActionWithFullSwipe, "full swipe bypassed deliberate action choice")
            var completed: Bool?
            action.handler(action, cell) { completed = $0 }
            check(completed == (action.style != .destructive), "swipe completion prematurely removed a row")
            return action
        }
        func alertReady() -> Bool {
            guard let alert = self.presentedViewController as? UIAlertController else { return false }
            return !alert.isBeingPresented && alert.viewIfLoaded?.window != nil
        }
        func submitName(_ value: String, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            wait("name form", until: alertReady) {
                guard let alert = self.presentedViewController as? UIAlertController, let field = alert.textFields?.first,
                      let submit = self.browserNameSubmission else { issues.append("missing name submission"); finish(); return }
                field.text = " "; field.sendActions(for: .editingChanged)
                check(alert.actions.last?.isEnabled == false, "blank name could be saved")
                field.text = value; field.sendActions(for: .editingChanged)
                check(alert.actions.last?.isEnabled == true, "valid name could not be saved")
                shot(value == "Swipe Post" ? "rename" : "new-folder")
                alert.dismiss(animated: false) { [alert] in
                    check(alert.textFields?.first?.text == value, "name form lost input")
                    submit()
                    wait("saved name", until: { self.pending.isEmpty && ready() }, then: next)
                }
            }
        }
        func confirmDelete(then next: @escaping () -> Void) {
            wait("delete confirmation", until: { alertReady() && self.browserDeleteConfirmation != nil }) {
                guard let alert = self.presentedViewController as? UIAlertController,
                      let confirm = self.browserDeleteConfirmation else { issues.append("missing delete confirmation"); finish(); return }
                check(alert.actions.contains { $0.style == .destructive }, "deletion lost its destructive confirmation")
                self.browserDeleteConfirmation = nil
                alert.dismiss(animated: false) { confirm(); next() }
            }
        }
        func undo(until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            self.run("edit.undo"); wait("undo", until: { self.pending.isEmpty && ready() }, then: next)
        }
        let deleteTitle = BrowserText.text("delete"), postID = "body:Swipe Post"
        check(!deleteTitle.hasPrefix("ui."), "Delete label was missing from the bundled native catalogue")
        func checkSketchDeletion() {
            guard let sketch = self.state?.rows.first(where: { $0.kind == "sketch" }) else { issues.append("missing sketch"); finish(); return }
            let bodyIDs = Set((self.state?.rows ?? []).filter { $0.kind == "body" }.map(\.id))
            guard invoke(sketch.id, leading: false, title: deleteTitle) != nil else { return }
            wait("sketch dependency warning", until: alertReady) {
                guard let alert = self.presentedViewController as? UIAlertController else { finish(); return }
                check(alert.message?.contains(ModellingText.text("deleted_dependents")) == true, "sketch deletion omitted dependent features")
                shot("sketch-warning")
                confirmDelete {
                    wait("sketch deleted", until: { self.pending.isEmpty && self.rowByID[sketch.id] == nil }) {
                        undo(until: { self.rowByID[sketch.id] != nil && Set((self.state?.rows ?? []).filter { $0.kind == "body" }.map(\.id)) == bodyIDs }) {
                            shot("sketch-restored"); finish()
                        }
                    }
                }
            }
        }
        func checkBodyDeletion() {
            self.session.selectEntity(["type": "body", "name": "Base"], additive: false) { result in
                guard case .success = result else { issues.append("could not select unrelated body"); finish(); return }
                let revision = self.state?.geometry_revision
                guard invoke(postID, leading: false, title: deleteTitle) != nil else { return }
                wait("body warning", until: alertReady) {
                    check(self.rowByID[postID] != nil && self.state?.geometry_revision == revision, "dry run deleted or changed the body")
                    shot("delete-cancel")
                    self.presentedViewController?.dismiss(animated: false) {
                        check(self.rowByID[postID] != nil, "Cancel deleted the body")
                        guard invoke(postID, leading: false, title: deleteTitle) != nil else { return }
                        confirmDelete {
                            wait("body deleted", until: { self.pending.isEmpty && self.rowByID[postID] == nil }) {
                                check(self.rowByID["body:Base"] != nil, "deletion removed the unrelated selected body")
                                shot("deleted")
                                undo(until: { self.rowByID[postID] != nil }) {
                                    self.run("edit.redo")
                                    wait("redo body deletion", until: { self.pending.isEmpty && self.rowByID[postID] == nil }) {
                                        undo(until: { self.rowByID[postID] != nil }, then: checkSketchDeletion)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        func checkFolderRemoval() {
            guard let folder = self.state?.rows.first(where: { $0.kind == "folder" && $0.label == "Frame" }),
                  invoke(folder.id, leading: false, title: BrowserText.text("remove_folder")) != nil else { issues.append("missing custom folder"); finish(); return }
            confirmDelete {
                wait("folder removed", until: { self.pending.isEmpty && self.rowByID[folder.id] == nil }) {
                    check(self.rowByID[postID] != nil && self.rowByID["body:Base"] != nil, "folder removal deleted items")
                    undo(until: { self.rowByID[folder.id] != nil }) {
                        shot("folder-restored"); checkBodyDeletion()
                    }
                }
            }
        }
        func moveToFrame() {
            guard invoke(postID, leading: true, title: BrowserText.text("move_to_folder")) != nil else { return }
            wait("folder picker", until: { self.presentedViewController is UINavigationController && self.presentedViewController?.isBeingPresented == false && self.presentedViewController?.viewIfLoaded?.window != nil }) {
                guard let navigation = self.presentedViewController as? UINavigationController,
                      let picker = navigation.topViewController as? BrowserActionController,
                      let index = picker.menu.children.firstIndex(where: { $0.title == "Frame" }),
                      let folder = self.state?.rows.first(where: { $0.kind == "folder" && $0.label == "Frame" }) else {
                    issues.append("missing existing folder destination"); finish(); return
                }
                check(self.keyboardTop == nil && !self.textEntryActive, "folder picker summoned keyboard")
                shot("move")
                picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: index, section: 0))
                wait("item moved", until: { self.pending.isEmpty && self.rowByID[postID]?.parent_id == folder.id && self.presentedViewController == nil }) {
                    shot("moved"); checkFolderRemoval()
                }
            }
        }
        guard let index = visibleRows.firstIndex(where: { $0.id == "body:Post" }) else { issues.append("missing Post fixture"); finish(); return }
        let path = IndexPath(row: index, section: 1)
        guard let leading = tableView(table, leadingSwipeActionsConfigurationForRowAt: path),
              let stale = tableView(table, trailingSwipeActionsConfigurationForRowAt: path)?.actions.first else { issues.append("missing swipe configurations"); finish(); return }
        check(leading.actions.map(\.title) == [BrowserText.text("rename"), BrowserText.text("new_folder"), BrowserText.text("move_to_folder")], "unexpected right swipe actions")
        check(stale.style == .destructive, "Delete was not destructive")
        check(tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 0, section: 0)) == nil, "origin offered Delete")
        guard invoke("body:Post", leading: true, title: BrowserText.text("rename")) != nil else { return }
        submitName("Swipe Post", until: { self.rowByID[postID] != nil && self.rowByID["body:Post"] == nil }) {
            stale.handler(stale, self.table) { check(!$0, "stale action accepted a changed model") }
            check(self.presentedViewController == nil && self.rowByID[postID] != nil, "stale action opened a dialog or deleted an item")
            guard invoke(postID, leading: true, title: BrowserText.text("new_folder")) != nil else { return }
            submitName("Swipe folder", until: {
                guard let folder = self.state?.rows.first(where: { $0.kind == "folder" && $0.label == "Swipe folder" }) else { return false }
                return self.rowByID[postID]?.parent_id == folder.id
            }) { shot("grouped"); moveToFrame() }
        }
    }

    /// Production menu presentation on a disposable fixture. Physical holds remain
    /// a separate check; this driver exercises the same presenter and choices.
    private func checkBrowserActionsOnDevice(_ row: WorkspaceRow, source: UIView?, capture: @escaping (String) -> Void) {
        var issues: [String] = []
        let original = state
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func finish() {
            check(self.state?.selection == original?.selection && self.state?.geometry_revision == original?.geometry_revision && self.state?.can_undo == original?.can_undo,
                  "opening or cancelling actions changed the design")
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let receipt: [String: Any] = ["pass": issues.isEmpty, "issues": issues, "timestamp": Date().timeIntervalSince1970,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                    "input": "synthetic production menu presentation; no physical hold"]
                try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("browser-actions-check.json"), options: .atomic)
            } catch { issues.append("receipt: \(error)") }
            print("Browser actions check \(issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")); complete")
        }
        func settled(_ next: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self, self.active else { return }
                self.view.layoutIfNeeded(); next()
            }
        }
        guard let source else { issues.append("missing browser cell"); finish(); return }
        check(!responds(to: #selector(UITableViewDelegate.tableView(_:contextMenuConfigurationForRowAt:point:))), "system context menu remains installed")
        check(table.gestureRecognizers?.contains { $0 is UILongPressGestureRecognizer && $0.cancelsTouchesInView } == true, "missing cancelling hold")
        let frame = canvas.frame
        func open(_ next: @escaping (UINavigationController, BrowserActionController) -> Void) {
            self.showBrowserActions(row, source: source)
            settled {
                guard let navigation = self.presentedViewController as? UINavigationController,
                      let picker = navigation.topViewController as? BrowserActionController else {
                    issues.append("missing action popover"); finish(); return
                }
                check(self.keyboardTop == nil && !self.textEntryActive, "opening actions raised keyboard or text focus")
                check(self.canvas.frame == frame, "opening actions resized canvas")
                check(picker.menu.children.contains { $0.title == BrowserText.text("rename") }, "missing Rename")
                check(picker.menu.children.contains { $0.title == BrowserText.text("duplicate") }, "missing Duplicate")
                check(picker.menu.children.contains { $0.title == BrowserText.text("hide") }, "missing visibility")
                next(navigation, picker)
            }
        }
        open { navigation, picker in
            capture("actions-dark")
            guard let index = picker.menu.children.firstIndex(where: { $0.title == BrowserText.text("move_to_folder") }) else {
                issues.append("missing folder choices"); finish(); return
            }
            picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: index, section: 0))
            settled {
                guard let folders = navigation.topViewController as? BrowserActionController, folders !== picker else {
                    issues.append("folder navigation failed"); finish(); return
                }
                check(folders.menu.children.contains { $0.title == "Frame" }, "missing destination folder")
                check(folders.menu.children.contains { $0.selected }, "missing current folder state")
                check(self.keyboardTop == nil && !self.textEntryActive, "folder choices raised keyboard")
                capture("actions-folders")
                navigation.dismiss(animated: true) {
                    // Search deliberately owns the keyboard before this menu opens.
                    self.toggleBrowserSearch()
                    check(self.browserSearchField.isFirstResponder, "Find stopped accepting text")
                    self.browserSearchField.text = "post"; self.browserSearchField.sendActions(for: .editingChanged)
                    settled {
                        self.appearance = 1; self.applyAppearance()
                        guard let index = self.visibleRows.firstIndex(where: { $0.id == row.id }),
                              let filteredCell = self.table.cellForRow(at: IndexPath(row: index, section: 1)) else {
                            issues.append("missing filtered row"); finish(); return
                        }
                        self.showBrowserActions(row, source: filteredCell)
                        settled {
                            guard let filteredNavigation = self.presentedViewController as? UINavigationController,
                                  let filtered = filteredNavigation.topViewController as? BrowserActionController,
                                  let rename = filtered.menu.children.firstIndex(where: { $0.title == BrowserText.text("rename") }) else {
                                issues.append("missing filtered actions"); finish(); return
                            }
                            check(self.keyboardTop == nil && !self.textEntryActive, "filtered actions kept or raised keyboard")
                            capture("actions-light")
                            filtered.tableView(filtered.tableView, didSelectRowAt: IndexPath(row: rename, section: 0))
                            settled {
                                guard let alert = self.presentedViewController as? UIAlertController, let field = alert.textFields?.first else {
                                    issues.append("Rename failed to open text form"); finish(); return
                                }
                                check(field.isFirstResponder && self.keyboardTop != nil, "Rename lost intentional keyboard entry")
                                capture("actions-rename")
                                alert.dismiss(animated: true) {
                                    self.dismissBrowserSearch()
                                    settled {
                                        check(self.keyboardTop == nil && !self.textEntryActive, "cancelling Rename left keyboard open")
                                        finish()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Extends the existing disposable browser driver through production search,
    /// table selection and eye controls. Never loads or saves a library design.
    private func checkBrowserSearchOnDevice(capture: @escaping (String) -> Void) {
        var issues: [String] = []
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func query(_ text: String) {
            browserSearchField.text = text; browserSearchField.sendActions(for: .editingChanged)
            view.layoutIfNeeded(); table.layoutIfNeeded()
        }
        func columns() {
            var eyeX: CGFloat?
            for cell in table.visibleCells {
                guard let controls = cell.accessoryView as? UIStackView else { continue }
                controls.layoutIfNeeded()
                check(controls.bounds.width == BrowserRowColumns.width, "missing reserved columns")
                check(controls.arrangedSubviews.count == 2, "missing trailing slot")
                guard let eye = controls.arrangedSubviews.first as? WorkspaceButton else { continue }
                let frame = eye.convert(eye.bounds, to: table)
                if let x = eyeX { check(abs(frame.minX - x) < 1, "eye column drifts") } else { eyeX = frame.minX }
                check(frame.width >= 44 && frame.height >= 44, "small eye target")
                if let disclosure = controls.arrangedSubviews.last {
                    check(!frame.intersects(disclosure.convert(disclosure.bounds, to: table)), "overlapping targets")
                }
            }
        }
        guard let original = state, let folder = original.rows.first(where: { $0.label == "Frame" }) else {
            print("Browser search check FAIL: missing fixture"); return
        }
        let oldCategory = traitCollection.preferredContentSizeCategory
        var savedCollapsed: Set<String> = []
        var savedOffset: CGFloat = 0
        func afterLayout(_ action: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self = self] in
                guard let self, self.active else { return }
                self.view.layoutIfNeeded(); self.table.layoutIfNeeded(); action()
            }
        }
        func finishSelection(_ value: WorkspaceState) {
            let selection = value.selection
            cancelKey()
            check(!browserSearchOpen && !textEntryActive, "Escape did not dismiss search")
            check(collapsed == savedCollapsed && state?.selection == selection, "dismiss changed explicit selection or expansion")
            check(currentBrowserRow("body:Post", document: "stale", revision: value.geometry_revision) == nil, "stale document accepted")
            check(currentBrowserRow("body:Post", document: value.document_id, revision: value.geometry_revision &+ 1) == nil, "stale revision accepted")
            pending = "test"
            check(currentBrowserRow("body:Post", document: value.document_id, revision: value.geometry_revision) == nil, "busy browser accepted action")
            pending = ""
            traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            afterLayout {
                let originalFrame = self.table.frame
                for width: CGFloat in [260, 320] {
                    self.table.frame.size.width = width; self.table.reloadData(); self.table.layoutIfNeeded(); columns()
                }
                self.table.frame = originalFrame; self.table.reloadData()
                afterLayout {
                    columns(); capture("large-text")
                    self.traitOverrides.preferredContentSizeCategory = oldCategory
                    self.rebuildMenus(); self.view.setNeedsLayout(); self.table.reloadData()
                    afterLayout {
                        self.appearance = 1; self.applyAppearance(); self.table.reloadData()
                        self.browserFindButton.sendActions(for: .touchUpInside); query("post")
                        self.browserSearchField.resignFirstResponder()
                        afterLayout {
                            capture("search-light")
                            print("Browser search check \(issues.isEmpty ? "PASS" : "FAIL: " + issues.joined(separator: "; ")); complete")
                        }
                    }
                }
            }
        }
        // Include references and allow real UIKit reuse/trait/layout passes to
        // settle before capturing; rapid same-turn snapshots include old cells.
        originInBrowser = true; originExpanded = true; updateRows(); view.setNeedsLayout()
        afterLayout {
            columns(); capture("aligned")
            self.collapsed.insert(folder.id); self.updateRows()
            savedCollapsed = self.collapsed; savedOffset = self.table.contentOffset.y
            self.browserFindButton.sendActions(for: .touchUpInside)
            check(self.browserSearchField.isFirstResponder && self.textEntryActive, "search has no text ownership")
            check(!WorkspaceFocusPolicy.documentShortcutsEnabled(textEntryActive: self.textEntryActive, numericEditActive: false), "search permits document shortcuts")
            query("BASE")
            check(self.visibleRows.contains(where: { $0.id == "body:Base" }) && self.visibleRows.contains(where: { $0.id == folder.id }), "collapsed ancestor not revealed")
            check(!self.visibleRows.contains(where: { $0.id == "body:Post" }), "unrelated result remains")
            check(self.collapsed == savedCollapsed && self.state?.selection == original.selection, "typing changed selection or expansion")
            check(self.state?.geometry_revision == original.geometry_revision && self.state?.can_undo == original.can_undo, "search changed document")
            self.browserSearchField.resignFirstResponder()
            afterLayout {
                columns(); capture("search"); query("not-present-in-fixture")
                check(self.visibleRows.isEmpty && self.visibleOriginRows.isEmpty && self.browserMessage.text == BrowserText.text("no_matches"), "no-results state missing")
                afterLayout {
                    capture("no-results"); query("")
                    check(self.collapsed == savedCollapsed && !self.visibleRows.contains(where: { $0.id == "body:Base" }), "clear failed to restore collapse")
                    check(abs(self.table.contentOffset.y - savedOffset) < 1, "clear failed to restore scroll")
                    query("post")
                    check(self.visibleRows.filter { self.browserName($0).localizedCaseInsensitiveContains("post") }.count == (self.featuresInBrowser ? 2 : 1), "match count ignores the browser feature preference")
                    afterLayout {
                        columns(); capture("search-post")
                        guard let index = self.visibleRows.firstIndex(where: { $0.id == "body:Post" }) else { print("Browser search check FAIL: missing result"); return }
                        func selectPost() {
                            guard let row = self.visibleRows.firstIndex(where: { $0.id == "body:Post" }) else { return }
                            self.browserCheckWorkspace = { [weak self = self] value in
                                guard let self, value.selection.contains(where: { $0.type == "body" && $0.name == "Post" }) else { return }
                                self.browserCheckWorkspace = nil; afterLayout { finishSelection(value) }
                            }
                            self.tableView(self.table, didSelectRowAt: IndexPath(row: row, section: 1))
                        }
                        func tapEye() {
                            guard let row = self.visibleRows.firstIndex(where: { $0.id == "body:Post" }),
                                  let controls = self.table.cellForRow(at: IndexPath(row: row, section: 1))?.accessoryView as? UIStackView,
                                  let button = controls.arrangedSubviews.first as? WorkspaceButton else {
                                issues.append("filtered eye missing"); return
                            }
                            button.sendActions(for: .touchUpInside)
                        }
                        self.browserCheckWorkspace = { [weak self = self] hidden in
                            guard let self, hidden.rows.first(where: { $0.id == "body:Post" })?.browser?.visible == false else { return }
                            self.browserCheckWorkspace = nil
                            check(hidden.rows.first(where: { $0.id == "body:Base" })?.browser?.visible == true, "filtered eye changed another body")
                            check(self.visibleRows.contains(where: { $0.id == "body:Post" }), "visibility removed search result")
                            self.browserCheckWorkspace = { [weak self = self] shown in
                                guard let self, let row = shown.rows.first(where: { $0.id == "body:Post" }), row.browser?.visible == true,
                                      let rename = row.browser?.rename else { return }
                                self.browserCheckWorkspace = nil
                                self.browserCheckWorkspace = { [weak self = self] renamed in
                                    guard let self, renamed.rows.contains(where: { $0.kind == "body" && $0.label == "Rail" }) else { return }
                                    self.browserCheckWorkspace = nil
                                    check(!self.visibleRows.contains(where: { $0.id == row.id }), "rename left stale search result")
                                    self.browserCheckWorkspace = { [weak self = self] restored in
                                        guard let self, restored.rows.first(where: { $0.id == row.id })?.label == "Post" else { return }
                                        self.browserCheckWorkspace = nil
                                        check(self.visibleRows.contains(where: { $0.id == row.id }), "undo failed to restore search identity")
                                        afterLayout { selectPost() }
                                    }
                                    self.session.command("edit.undo")
                                }
                                var params = rename.params.mapValues(\.value); params["name"] = "Rail"
                                self.session.command(rename.command, params: params)
                            }
                            afterLayout { tapEye() }
                        }
                        // The filtered index differs from the original tree row.
                        check(index != original.rows.firstIndex(where: { $0.id == "body:Post" }), "fixture did not exercise filtered indexing")
                        tapEye()
                    }
                }
            }
        }
    }

    /// Production transport, evaluated stages and matching presented Metal frames
    /// on a disposable fixture. Does not simulate or certify physical touch.
    func checkHistoryPlaybackOnDevice() {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        // The initial Metal frame can precede the engine's fixture projection.
        guard let original = state, let count = original.modelling?.timeline.count, count > 1 else {
            historyCheckWorkspace = { [weak self] value in
                guard let self, (value.modelling?.timeline.count ?? 0) > 1 else { return }
                self.historyCheckWorkspace = nil; self.checkHistoryPlaybackOnDevice()
            }
            session.refreshWorkspace()
            return
        }
        let started = Date().timeIntervalSince1970, expected = generation
        var finished = false, stages: [Int] = [], captures: [String] = []
        func finish(_ problem: String? = nil) {
            guard !finished else { return }; finished = true
            featureHistory.cancelPlayback()
            let report: [String: Any] = ["passed": problem == nil, "failure": problem ?? "", "stages": stages,
                "captures": captures, "started": started, "finished": Date().timeIntervalSince1970,
                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unstamped",
                "coverage": "Production UIKit transport and matching Metal frames on physical iPad; physical touch unverified"]
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("history-playback-check.json"), options: .atomic)
            } catch { print("History playback FAIL: report \(error)"); return }
            print(problem.map { "History playback FAIL: " + $0 } ?? "History playback PASS: all stages, pause/resume, restart, collapse, undo/redo preservation")
        }
        func wait(_ ready: @escaping () -> Bool, _ next: @escaping () -> Void) {
            guard !finished, active, generation == expected else { return }
            if ready() { next(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(ready, next) }
        }
        func button(_ id: String) -> UIButton? {
            func find(_ view: UIView) -> UIButton? {
                if view.accessibilityIdentifier == id { return view as? UIButton }
                return view.subviews.lazy.compactMap(find).first
            }
            return find(featureHistory)
        }
        func tapPlay() {
            guard let play = button("workspace-history-play"), play.isEnabled else { finish("playback control unavailable"); return }
            play.sendActions(for: .touchUpInside)
        }
        func presented(_ position: Int) -> Bool {
            state?.document_id == original.document_id && state?.modelling?.activeFeatureCount == position &&
                canvas.documentID == original.document_id && canvas.geometryRevision == state?.geometry_revision && !canvas.displayingPreview
        }
        func capture(_ stage: String) {
            guard let window = view.window else { finish("missing window"); return }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let name = "history-playback-" + stage + ".png"
            do {
                guard let data = image.pngData() else { finish("image encoding"); return }
                try data.write(to: directory.appendingPathComponent(name), options: .atomic); captures.append(name)
            } catch { finish("capture \(error)") }
        }
        func verifyCollapse() {
            tapPlay()
            wait({ presented(0) && self.featureHistory.isPlaying && !self.featureHistory.playbackInFlight }) {
                button("workspace-feature-history-toggle")?.sendActions(for: .touchUpInside)
                guard !self.featureHistory.isPlaying, !self.featureHistory.expanded else { finish("collapse left playback running"); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    guard presented(0), self.state?.can_undo == original.can_undo, self.state?.can_redo == original.can_redo else {
                        finish("collapse advanced history or playback changed undo/redo"); return
                    }
                    finish()
                }
            }
        }
        func observeFullRun() {
            guard !finished else { return }
            if let position = state?.modelling?.activeFeatureCount, presented(position), stages.last != position {
                let next = stages.last.map { $0 + 1 } ?? 0
                guard position == next else { finish("skipped stage \(next), displayed \(position)"); return }
                stages.append(position); capture(String(position))
            }
            if !featureHistory.isPlaying && stages == Array(0...count) { verifyCollapse(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { observeFullRun() }
        }
        wait({ presented(count) }) {
            self.historyExpanded = true; self.featureHistory.setExpanded(true); self.relayoutPanels()
            guard let play = button("workspace-history-play"), play.bounds.width >= 44, play.bounds.height >= 44,
                  play.configuration?.title == nil else { finish("playback layout or icon"); return }
            capture("before")
            tapPlay()
            wait({ presented(0) && self.featureHistory.isPlaying && !self.featureHistory.playbackInFlight }) {
                tapPlay(); capture("paused")
                guard !self.featureHistory.isPlaying else { finish("pause left playback running"); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    guard presented(0), !self.featureHistory.isPlaying else { finish("paused playback advanced"); return }
                    stages = [0]; tapPlay(); observeFullRun()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { if !finished { finish("timed out waiting for playback/presentation") } }
    }

    /// Opt-in disposable fixture: actual UIKit buttons and engine selection,
    /// with native chrome captures. Adapter/GPU tests check model highlights.
    func checkHistoryOnDevice() {
        let expected = generation
        var finished = false
        var historyFeature: UInt64?
        var originalName = ""
        let editedName = "History navigation verification"
        func fail(_ reason: String) {
            finished = true; historyCheckWorkspace = nil
            print("History check FAIL: " + reason)
        }
        func wait(_ condition: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard !finished, active, generation == expected else { return }
            if condition() { next(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(condition, then: next) }
        }
        func featureName() -> String? { state?.modelling?.timeline.first(where: { $0.id == historyFeature })?.name }
        func rename(_ next: @escaping () -> Void) {
            guard let historyFeature else { fail("missing history verification feature"); return }
            session.command("timeline.rename", params: ["feature": historyFeature, "name": editedName]) { result in
                guard case .success = result else { fail("rename failed"); return }
                wait({ featureName() == editedName && self.pending.isEmpty }, then: next)
            }
        }
        func verifyHistoryEdits() {
            guard state?.can_redo == true, redoButton.isEnabled else { fail("navigation discarded redo"); return }
            redoButton.sendActions(for: .touchUpInside)
            wait({ featureName() == editedName && self.pending.isEmpty }) {
                self.undoButton.sendActions(for: .touchUpInside)
                wait({ featureName() == originalName && self.state?.can_redo == true && self.pending.isEmpty }) {
                    rename {
                        guard self.state?.can_redo == false else { fail("real edit retained obsolete redo"); return }
                        capture("undo-redo-verified")
                        finished = true
                        print("History check PASS: icon-only, toggle, selection, arrows, scrub routing, reverse drag, empty stage, final lift, navigation preserves redo, Undo reverses the actual edit, Redo restores it, and new edits clear redo")
                    }
                }
            }
        }
        func prepareHistoryEdits() {
            guard let feature = state?.modelling?.timeline.first else { fail("missing fixture feature"); return }
            historyFeature = feature.id; originalName = feature.name
            rename {
                self.undoButton.sendActions(for: .touchUpInside)
                wait({ featureName() == originalName && self.state?.can_redo == true && self.pending.isEmpty }) { navigate() }
            }
        }
        func button(_ id: String, in parent: UIView) -> UIControl? {
            if parent.accessibilityIdentifier == id { return parent as? UIControl }
            return parent.subviews.compactMap { button(id, in: $0) }.first
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
                guard let data = image.pngData() else { print("History check FAIL: image encoding"); return }
                try data.write(to: directory.appendingPathComponent("history-check-" + stage + ".png"), options: .atomic)
                print("History check CAPTURE \(stage)")
            } catch { print("History check FAIL: \(error)") }
        }
        func scrubHistory(_ index: Int = 0) {
            let paths = [[2, 1], [2, 0, 1], [0, 2, 3], [2, 0], [1, 3]]
            guard index < paths.count else {
                verifyHistoryEdits()
                return
            }
            let path = paths[index]
            guard let position = path.last else { return }
            historyCheckWorkspace = { [weak self] value in
                guard let self, self.active, self.generation == expected,
                      value.modelling?.activeFeatureCount == position, !self.featureHistory.isScrubbing else { return }
                self.historyCheckWorkspace = nil
                let bodies = position == 0 ? 0 : (position == 1 ? 1 : 2)
                guard value.can_redo, featureName() == originalName else { fail("scrubbing changed edit history"); return }
                guard value.rows.filter({ $0.kind == "body" }).count == bodies else {
                    finished = true; print("History check FAIL: scrub geometry at stage \(position)"); return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    capture("scrub-" + String(index) + "-stage-" + String(position))
                    scrubHistory(index + 1)
                }
            }
            guard featureHistory.developmentScrub(path) else {
                finished = true; historyCheckWorkspace = nil; print("History check FAIL: scrub route unavailable"); return
            }
        }
        func navigate(_ index: Int = 0) {
            let steps = [("back", 2, 2), ("back", 1, 1), ("forward", 2, 2), ("forward", 3, 2)]
            guard index < steps.count else {
                scrubHistory()
                return
            }
            let (direction, position, bodies) = steps[index]
            guard let control = button("workspace-history-" + direction, in: featureHistory), control.isEnabled else {
                finished = true; print("History check FAIL: unavailable transport \(direction)"); return
            }
            historyCheckWorkspace = { [weak self] value in
                guard let self, self.active, self.generation == expected, value.modelling?.activeFeatureCount == position else { return }
                self.historyCheckWorkspace = nil
                guard value.can_redo, featureName() == originalName else { fail("history arrows changed edit history"); return }
                guard value.rows.filter({ $0.kind == "body" }).count == bodies else {
                    finished = true; print("History check FAIL: incorrect geometry at stage \(position)"); return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    capture("stage-" + String(position)); navigate(index + 1)
                }
            }
            control.sendActions(for: .touchUpInside)
        }
        func start(_ value: WorkspaceState) {
            guard let feature = value.modelling?.timeline.first,
                  let toggle = button("workspace-feature-history-toggle", in: featureHistory) else {
                print("History check FAIL: history controls unavailable"); return
            }
            guard !historyExpanded && !featureHistory.expanded else { print("History check FAIL: must start collapsed"); return }
            capture("collapsed")
            toggle.sendActions(for: .touchUpInside); view.layoutIfNeeded()
            guard historyExpanded, featureHistory.expanded,
                  let item = button("workspace-history-feature-" + String(feature.id), in: featureHistory) else {
                print("History check FAIL: feature strip did not expand"); return
            }
            guard (item as? UIButton)?.configuration?.title == nil else { print("History check FAIL: visible feature name"); return }
            guard toggle.frame.maxX >= featureHistory.bounds.width - 8 else { print("History check FAIL: toggle left the right edge"); return }
            assemblyCheckBegan = { [weak self] result in
                guard let self, self.active, self.generation == expected, case .success = result,
                      self.modellingFeature == feature.id else { print("History check FAIL: feature editor did not open"); return }
                capture("selected")
                self.assemblyCheckCancelled = { [weak self] _ in
                    guard let self, self.active, self.generation == expected else { return }
                    toggle.sendActions(for: .touchUpInside)
                    guard !self.historyExpanded else { print("History check FAIL: did not collapse"); return }
                    toggle.sendActions(for: .touchUpInside)
                    self.browserButton.sendActions(for: .touchUpInside)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self, self.active, self.generation == expected else { return }
                        capture("browser")
                        prepareHistoryEdits()
                    }
                }
                self.closePanels()
            }
            item.sendActions(for: .primaryActionTriggered)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard !finished else { return }
            self?.historyCheckWorkspace = nil
            fail("timed out")
        }
        if let state { start(state) }
        else {
            historyCheckWorkspace = { [weak self] value in
                self?.historyCheckWorkspace = nil; start(value)
            }
            session.refreshWorkspace()
        }
    }

    /// Disposable native workflow: real history buttons, UIMenu actions and the
    /// same revision-checked confirmation closure used by the destructive alert.
    func checkHistoryActionsOnDevice() {
        let expected = generation
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        let started = Date().timeIntervalSince1970
        let savedImmediateEditing = editSketchOnHistorySelection
        let savedPreference = NativeEnvironment.current.preferences?.object(forKey: SketchHeaderAction.immediateEditingKey)
        let savedHighlight = highlightHistorySelection
        let savedHighlightPreference = NativeEnvironment.current.preferences?.object(forKey: HistoryFeatureEmphasis.preferenceKey)
        editSketchOnHistorySelection = false
        highlightHistorySelection = true
        var finished = false
        var screenshots: [String] = []
        func report(_ error: String? = nil) {
            finished = true; historyDeleteConfirmation = nil; historyMenuSuppress = nil
            editSketchOnHistorySelection = savedImmediateEditing
            NativeEnvironment.current.preferences?.set(savedPreference, forKey: SketchHeaderAction.immediateEditingKey)
            highlightHistorySelection = savedHighlight
            NativeEnvironment.current.preferences?.set(savedHighlightPreference, forKey: HistoryFeatureEmphasis.preferenceKey)
            updateAvailability()
            rebuildMenus()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let result: [String: Any] = ["passed": error == nil, "error": error ?? "", "started_at": started,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "",
                    "screenshots": screenshots,
                    "coverage": "Real UIKit selection/edit history fills, geometry selection, deselection, legacy highlighting preference, hold-menu actions, Undo/Redo and explicit Edit/Finish sketch; physical contacts unverified"]
                try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("history-actions-check.json"), options: .atomic)
            } catch { print("History actions report FAIL: \(error)") }
        }
        func fail(_ message: String) { report(message); print("History actions FAIL: \(message)") }
        func wait(_ name: String, until ready: @escaping () -> Bool, then next: @escaping () -> Void) {
            guard !finished, active, generation == expected else { return }
            if ready() { next(); return }
            guard ProcessInfo.processInfo.systemUptime < deadline else { fail("timeout: " + name); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { wait(name, until: ready, then: next) }
        }
        func item(_ id: UInt64) -> UIButton? {
            func find(_ view: UIView) -> UIButton? {
                if view.accessibilityIdentifier == "workspace-history-feature-" + String(id) { return view as? UIButton }
                return view.subviews.compactMap(find).first
            }
            return find(featureHistory)
        }
        func capture(_ stage: String) {
            view.layoutIfNeeded()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let target: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: target.bounds).image { _ in target.drawHierarchy(in: target.bounds, afterScreenUpdates: true) }
                guard let data = image.pngData() else { fail("image encoding"); return }
                let name = "history-actions-" + stage + ".png"
                try data.write(to: directory.appendingPathComponent(name), options: .atomic)
                screenshots.append(name)
            } catch { fail(String(describing: error)) }
        }
        wait("fixture", until: { self.state?.modelling?.timeline.count == 3 }) {
            guard let features = self.state?.modelling?.timeline, features.count == 3 else { fail("fixture timeline"); return }
            let base = features[0].id, post = features[1].id, sketch = features[2].id
            func editSketch() {
                item(sketch)?.sendActions(for: .primaryActionTriggered)
                wait("selected sketch", until: { self.sketchHeaderAction == .edit(sketch) && self.historyActivation == nil && self.pending.isEmpty }) {
                    guard self.state?.sketch == nil, !self.modellingEditing, !self.finishSketchButton.isHidden,
                          self.finishSketchButton.isEnabled, self.finishSketchButton.configuration?.title == SketchText.text("reopen"),
                          self.finishSketchButton.accessibilityIdentifier == "workspace-edit-sketch" else { fail("selection started editing or did not offer Edit sketch"); return }
                    guard item(sketch)?.isSelected == true,
                          item(sketch)?.configuration?.background.backgroundColor == WorkspaceStyle.accent.withAlphaComponent(0.10) else { fail("sketch selection history fill"); return }
                    capture("selected-sketch")
                    let frame = self.finishSketchButton.convert(self.finishSketchButton.bounds, to: self.top)
                    let point = self.finishSketchButton.convert(CGPoint(x: self.finishSketchButton.bounds.midX, y: self.finishSketchButton.bounds.midY), to: self.workspace)
                    guard self.top.bounds.contains(frame), frame.height >= 44,
                          self.workspace.hitTest(point, with: nil) === self.finishSketchButton else { fail("Edit sketch is outside the completion area or cannot be tapped"); return }
                    self.finishSketchButton.sendActions(for: .touchUpInside)
                    wait("sketch editor", until: { self.state?.sketch?.id == sketch && self.pending.isEmpty }) {
                        guard self.finishSketchButton.configuration?.title == SketchText.text("finish"),
                              self.finishSketchButton.accessibilityIdentifier == "workspace-finish-sketch" else { fail("Edit sketch did not become Finish sketch"); return }
                        guard item(sketch)?.configuration?.background.backgroundColor == WorkspaceStyle.selectionFill else { fail("sketch editing reused selection fill"); return }
                        capture("edit-sketch")
                        self.finishSketchButton.sendActions(for: .touchUpInside)
                        wait("finish sketch", until: { self.state?.sketch == nil && self.pending.isEmpty }) {
                            self.run("select.clear")
                            wait("deselect sketch", until: { self.state?.selection.isEmpty == true && self.pending.isEmpty }) {
                                guard self.finishSketchButton.isHidden else { fail("deselection retained Edit sketch"); return }
                                self.editSketchOnHistorySelection = true
                                NativeEnvironment.current.preferences?.set(true, forKey: SketchHeaderAction.immediateEditingKey)
                                self.rebuildMenus()
                                guard self.editSketchOnHistorySelection,
                                      (NativeEnvironment.current.preferences?.bool(forKey: SketchHeaderAction.immediateEditingKey) ?? false) else { fail("legacy preference did not persist"); return }
                                item(sketch)?.sendActions(for: .primaryActionTriggered)
                                wait("legacy immediate sketch edit", until: { self.state?.sketch?.id == sketch && self.pending.isEmpty }) {
                                    self.finishSketchButton.sendActions(for: .touchUpInside)
                                    wait("finish legacy sketch edit", until: { self.state?.sketch == nil && self.pending.isEmpty }) {
                                        report()
                                        print("History actions PASS: feature editing, Suppress/Unsuppress, stale action rejection, Undo/Redo, Delete/Undo, sketch selection, explicit Edit/Finish, deselection and legacy preference")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            func setPostSuppressed(_ suppressed: Bool, then next: @escaping () -> Void) {
                guard let control = item(post), self.featureHistory.showActions(for: post, source: control) else { fail("missing suppression actions"); return }
                wait("suppression menu", until: {
                    guard let sheet = self.presentedViewController as? UIAlertController else { return false }
                    return sheet.preferredStyle == .actionSheet && !sheet.isBeingPresented && sheet.viewIfLoaded?.window != nil
                }) {
                    let label = ModellingText.text(suppressed ? "suppress" : "unsuppress")
                    guard let sheet = self.presentedViewController as? UIAlertController, let action = self.historyMenuSuppress,
                          sheet.actions.contains(where: { $0.style == .default && $0.title == label }),
                          sheet.actions.contains(where: { $0.style == .destructive && $0.title == ModellingText.text("delete_feature") }),
                          control.accessibilityCustomActions?.contains(where: { $0.name == label }) == true,
                          !self.modellingEditing, self.historyActivation == nil, self.keyboardTop == nil,
                          item(post) === control, control.configuration?.image != nil else { fail("suppression sheet, accessibility or focus"); return }
                    capture(suppressed ? "suppress-menu" : "unsuppress-menu")
                    self.historyMenuSuppress = nil
                    sheet.dismiss(animated: false) { action() }
                    wait("suppression result", until: {
                        self.state?.modelling?.timeline.first(where: { $0.id == post })?.suppressed == suppressed && self.pending.isEmpty
                    }) {
                        capture(suppressed ? "suppressed" : "unsuppressed")
                        let ids = self.state?.modelling?.timeline.map(\.id) ?? []
                        guard ids == features.map(\.id) else { fail("suppression changed feature IDs: \(ids)"); return }
                        let bodies = self.state?.rows.filter({ $0.kind == "body" }).count ?? -1
                        guard bodies == (suppressed ? 1 : 2) else { fail("suppression body count: \(bodies)"); return }
                        let alpha = item(post)?.alpha ?? -1
                        let expectedAlpha: CGFloat = suppressed ? 0.55 : 1
                        // UIKit may retain opacity at Float precision.
                        guard abs(alpha - expectedAlpha) < 0.001 else { fail("suppression icon opacity: \(alpha)"); return }
                        // Reusing the previous sheet must not toggle the new state.
                        action()
                        next()
                    }
                }
            }
            func suppressPost() {
                setPostSuppressed(true) {
                    self.run("edit.undo")
                    wait("undo suppress", until: { self.state?.modelling?.timeline.first(where: { $0.id == post })?.suppressed == false && self.pending.isEmpty }) {
                        guard self.state?.rows.filter({ $0.kind == "body" }).count == 2 else { fail("undo suppression geometry"); return }
                        self.run("edit.redo")
                        wait("redo suppress", until: { self.state?.modelling?.timeline.first(where: { $0.id == post })?.suppressed == true && self.pending.isEmpty }) {
                            guard self.state?.rows.filter({ $0.kind == "body" }).count == 1 else { fail("redo suppression geometry"); return }
                            setPostSuppressed(false) { deletePost() }
                        }
                    }
                }
            }
            func deletePost() {
                guard let control = item(post), self.featureHistory.showActions(for: post, source: control) else { fail("missing held-feature actions"); return }
                wait("delete menu", until: {
                    guard let sheet = self.presentedViewController as? UIAlertController else { return false }
                    return sheet.preferredStyle == .actionSheet && !sheet.isBeingPresented && sheet.viewIfLoaded?.window != nil
                }) {
                    guard let sheet = self.presentedViewController as? UIAlertController, let delete = self.historyMenuDelete,
                          sheet.actions.contains(where: { $0.style == .destructive && $0.title == ModellingText.text("delete_feature") }),
                          !self.modellingEditing, self.historyActivation == nil, self.keyboardTop == nil,
                          item(post) === control, control.configuration?.image != nil else { fail("Delete sheet, icon or focus"); return }
                    capture("delete-menu")
                    self.historyMenuDelete = nil
                    sheet.dismiss(animated: false) { delete() }
                    confirmDelete()
                }
            }
            func confirmDelete() {
                wait("delete confirmation", until: {
                    guard let alert = self.presentedViewController as? UIAlertController else { return false }
                    return self.historyDeleteConfirmation != nil && !alert.isBeingPresented && alert.viewIfLoaded?.window != nil
                }) {
                    guard let alert = self.presentedViewController as? UIAlertController,
                          alert.actions.contains(where: { $0.style == .destructive }), let confirm = self.historyDeleteConfirmation else { fail("confirmation action"); return }
                    capture("delete-confirmation")
                    self.historyDeleteConfirmation = nil
                    alert.dismiss(animated: false) { confirm() }
                    wait("delete feature", until: { self.state?.modelling?.timeline.contains(where: { $0.id == post }) == false && self.pending.isEmpty }) {
                        guard self.state?.rows.filter({ $0.kind == "body" }).count == 1 else { fail("deleted body still visible"); return }
                        capture("deleted")
                        self.run("edit.undo")
                        wait("undo delete", until: { self.state?.modelling?.timeline.contains(where: { $0.id == post }) == true && self.pending.isEmpty }) {
                            guard self.state?.rows.filter({ $0.kind == "body" }).count == 2 else { fail("undo did not restore geometry"); return }
                            editSketch()
                        }
                    }
                }
            }
            func editFuture() {
                self.moveHistory(to: 1)
                wait("rollback", until: { self.state?.modelling?.activeFeatureCount == 1 && self.pending.isEmpty }) {
                    item(post)?.sendActions(for: .primaryActionTriggered)
                    wait("future feature editor", until: { self.modellingFeature == post && self.modellingInspector != nil }) {
                        guard self.state?.modelling?.activeFeatureCount == 2 else { fail("future feature was not rolled forward"); return }
                        capture("edit-future")
                        self.closePanels()
                        wait("cancel future edit", until: { !self.modellingEditing && self.pending.isEmpty }) { suppressPost() }
                    }
                }
            }
            self.historyExpanded = true; self.featureHistory.setExpanded(true); self.relayoutPanels()
            guard let control = item(base), control.configuration?.image != nil,
                  !control.showsLargeContentViewer,
                  !control.interactions.contains(where: { $0 is UILargeContentViewerInteraction }),
                  control.menu == nil, !control.isContextMenuInteractionEnabled,
                  control.gestureRecognizers?.contains(where: { $0 is UILongPressGestureRecognizer && $0.cancelsTouchesInView }) == true else {
                fail("history icon/menu gesture configuration"); return
            }
            func editBox() {
                control.sendActions(for: .primaryActionTriggered)
                wait("feature editor", until: { self.modellingFeature == base && self.modellingInspector != nil }) {
                    guard let form = self.modellingInspector, form.params["height"] != nil, let revision = self.state?.geometry_revision else { fail("original box inputs"); return }
                    guard control.configuration?.background.backgroundColor == WorkspaceStyle.selectionFill else { fail("feature editing reused selection fill"); return }
                    capture("edit-box")
                    var params = form.params; params["height"] = .string("14 mm")
                    form.onApply?(params)
                    wait("apply feature", until: { self.state?.geometry_revision != revision && !self.modellingEditing && self.pending.isEmpty }) {
                        guard self.state?.modelling?.timeline.map(\.id) == features.map(\.id) else { fail("editing replaced feature IDs"); return }
                        capture("edited")
                        editFuture()
                    }
                }
            }
            guard let body = self.state?.rows.first(where: { $0.kind == "body" && $0.entity?.name == "Base" })?.entity,
                  let original = self.state else { fail("body selection fixture"); return }
            self.session.selectEntity(body.dictionary, additive: false)
            wait("body history selection", until: { self.state?.selection_features?.contains(base) == true && control.isSelected && self.pending.isEmpty }) {
                guard !self.modellingEditing, self.state?.sketch == nil,
                      self.state?.geometry_revision == original.geometry_revision,
                      self.state?.modelling?.activeFeatureCount == original.modelling?.activeFeatureCount,
                      self.state?.can_undo == original.can_undo, self.state?.can_redo == original.can_redo,
                      control.configuration?.background.backgroundColor == WorkspaceStyle.accent.withAlphaComponent(0.10) else { fail("selection opened an editor, moved history or lost its subtle fill"); return }
                capture("selected-body")
                self.highlightHistorySelection.toggle()
                NativeEnvironment.current.preferences?.set(self.highlightHistorySelection, forKey: HistoryFeatureEmphasis.preferenceKey)
                self.updateAvailability(); self.rebuildMenus()
                guard !self.highlightHistorySelection, !control.isSelected,
                      !(NativeEnvironment.current.preferences?.bool(forKey: HistoryFeatureEmphasis.preferenceKey) ?? false) else { fail("legacy history highlighting preference"); return }
                capture("legacy-body-selection")
                self.highlightHistorySelection.toggle()
                NativeEnvironment.current.preferences?.set(self.highlightHistorySelection, forKey: HistoryFeatureEmphasis.preferenceKey)
                self.updateAvailability(); self.rebuildMenus()
                guard self.highlightHistorySelection, control.isSelected else { fail("reenabling history highlighting"); return }
                self.run("select.clear")
                wait("body deselection", until: { self.state?.selection.isEmpty == true && !control.isSelected && self.pending.isEmpty }) { editBox() }
            }
        }
    }

    /// Disposable engine fixture plus actual UIKit input/preview callbacks.
    /// Layout variants below are synthetic UIKit sizes, not hardware gestures.
    func checkNumericEntryOnDevice() {
        let savedAppearance = appearance, savedCompact = compactInspector
        let savedToolControls = compactToolControls
        let savedTuckOptions = tuckExtrudeOptions
        let savedPopupPreference = NativeEnvironment.current.preferences?.object(forKey: NumericEntryPreference.key)
        NativeEnvironment.current.preferences?.set(true, forKey: NumericEntryPreference.key)
        compactInspector = true
        var issues: [String] = []
        var finished = false
        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func finish() {
            guard !finished else { return }; finished = true
            compactToolControls = savedToolControls
            tuckExtrudeOptions = savedTuckOptions
            NativeEnvironment.current.preferences?.set(savedPopupPreference, forKey: NumericEntryPreference.key)
            appearance = savedAppearance; compactInspector = savedCompact; applyAppearance()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["issues": issues, "passed": issues.isEmpty,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unknown",
                    "completedAt": ISO8601DateFormatter().string(from: Date()),
                    "coverage": "Real UIKit/engine; synthetic text, layout and Return; no physical Pencil/VoiceOver claim"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("numeric-entry-check.json"), options: .atomic)
            } catch { issues.append("report: \(error)") }
            print("Numeric entry check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func wait(_ name: String, _ ready: @escaping () -> Bool, attempts: Int = 100, then: @escaping () -> Void) {
            guard !finished else { return }
            if ready() { then(); return }
            guard attempts > 0 else { issues.append("timeout: " + name); self.cancelNumeric(); finish(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { wait(name, ready, attempts: attempts - 1, then: then) }
        }
        func capture(_ name: String) {
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let surface: UIView = view.window ?? view
                let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
                try image.pngData()?.write(to: directory.appendingPathComponent("numeric-entry-" + name + ".png"), options: .atomic)
            } catch { issues.append("capture: \(error)") }
        }
        func layoutVariants() {
            for size in [CGSize(width: 320, height: 300), CGSize(width: 380, height: 500), CGSize(width: 744, height: 1000)] {
                for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let controller = NumericValueEditorController(expression: "-2 mm + 10 mm", units: "mm", name: WorkspaceStyle.text("radius"))
                    controller.traitOverrides.preferredContentSizeCategory = category
                    controller.loadViewIfNeeded(); controller.view.frame = CGRect(origin: .zero, size: size)
                    controller.view.setNeedsLayout(); controller.view.layoutIfNeeded()
                    controller.editor.actionFooter.layoutIfNeeded()
                    for button in [controller.editor.actionFooter.apply, controller.editor.actionFooter.cancel] {
                        let frame = button.convert(button.bounds, to: controller.view)
                        check(frame.width >= 44 && frame.height >= 44 && controller.view.bounds.contains(frame), "unreachable action at \(size)/\(category.rawValue): \(frame)")
                    }
                    check(controller.editor.field.bounds.height >= 44, "compressed numeric field")
                }
            }
        }
        func directModellingApply(inPopup: Bool) {
            let revision = self.state?.geometry_revision
            let features = self.state?.modelling?.timeline.map(\.id) ?? []
            self.beginModelling(operation: "solid.extrude", initialParams: [
                "profile": .object(["faces": .array([.array([.number(10), .number(4), .number(35)])]), "face_body": .string("Post")]),
                "distance": .string("6 mm")
            ])
            wait("direct extrude form", { self.modellingInspector != nil }) {
                guard let form = self.modellingInspector,
                      let apply = find("workspace-model-apply", in: form.footer) as? UIButton else {
                    issues.append("missing direct extrude Apply"); finish(); return
                }
                check(apply.isEnabled, "modelling Apply required Preview")
                func exercise(_ popup: NumericValueEditorController?) {
                    let numeric = popup?.editor
                    check(popup == nil || find("workspace-numeric-preview", in: popup?.view ?? self.view) == nil, "extrude popup retained Preview")
                    let token = self.modellingToken
                    func enter(_ expression: String) {
                        if let numeric {
                            numeric.field.text = expression; numeric.field.sendActions(for: .editingChanged)
                        } else { form.editExpression("distance", expression: expression) }
                    }
                    let submit = popup.flatMap { find("workspace-expression-apply", in: $0.view) as? UIButton } ?? apply
                    enter("2 +")
                    check(submit.isEnabled, "unpreviewed extrude expression disabled Apply")
                    submit.sendActions(for: .touchUpInside)
                    wait("invalid direct extrude", { form.handleEntryEnabled && numeric?.busy != true }) {
                        check(self.modellingToken == token && self.state?.geometry_revision == revision,
                              "invalid extrude Apply changed geometry or closed the draft")
                        check(form.params["distance"] == .string("2 +") && !(numeric?.message ?? form.message).isHidden,
                              "invalid extrude Apply lost its expression or error")
                        capture(inPopup ? "extrude-popup-invalid" : "extrude-inspector-invalid")
                        enter("6 mm")
                        check(submit.isEnabled, "corrected extrude expression required Preview")
                        capture(inPopup ? "extrude-popup-ready" : "extrude-inspector-ready")
                        submit.sendActions(for: .touchUpInside)
                        wait("direct extrude committed", { !self.modellingEditing && self.presentedViewController == nil && self.state?.geometry_revision != revision }) {
                            // The supporting face sketch is internal; the visible
                            // timeline adds one Extrude in the same undo transaction.
                            let timeline = self.state?.modelling?.timeline ?? []
                            check(timeline.count == features.count + 1 && timeline.dropLast().map(\.id) == features && timeline.last?.kind == "ExtrudeFeature",
                                  "direct face extrusion did not add one visible Extrude")
                            capture(inPopup ? "extrude-popup-applied" : "extrude-inspector-applied")
                            self.run("edit.undo")
                            wait("direct extrude single undo", { self.pending.isEmpty && self.state?.modelling?.timeline.map(\.id) == features }) {
                                if inPopup { applyTransform(rotate: false) }
                                else { directModellingApply(inPopup: true) }
                            }
                        }
                    }
                }
                if inPopup {
                    self.presentModelValue(parameter: "distance", expression: "6 mm", units: "mm", name: "Distance", source: self.inspectorButton)
                    wait("direct extrude popup", { self.modelValueEditor?.editor.field.isFirstResponder == true }) { exercise(self.modelValueEditor) }
                } else {
                    // An edit made while native references refresh discards that
                    // response. Apply must refresh the latest draft and commit it.
                    self.refreshModellingContext(form.params)
                    form.editExpression("distance", expression: "7 mm")
                    wait("discarded extrude context", { !self.modellingContextInspectInFlight && form.handleEntryEnabled }) {
                        check(self.modellingContextNeedsRefresh, "edited context did not require a fresh native inspection")
                        exercise(nil)
                    }
                }
            }
        }
        func applyTransform(rotate: Bool) {
            compactToolControls = !rotate
            let commands: [(String, [String: Any])] = [("file.new", [:]), ("sketch.create", ["plane": "XY"]),
                ("sketch.line", ["points": [[0, 0], [20, 0]], "infer": false, "connect": false]), ("tool.set", ["tool": "select"])]
            func prepare(_ index: Int) {
                guard index < commands.count else {
                    wait("transform fixture", { self.state?.sketch?.curves.count == 1 && self.pending.isEmpty }) {
                        guard let curve = self.state?.sketch?.curves.first else { issues.append("missing transform curve"); finish(); return }
                        let revision = self.state?.geometry_revision
                        self.beginTransform(entities: [curve.id], rotate: rotate, copy: false)
                        guard let input = self.transformEditors.first(where: { $0.name == (rotate ? "angle" : "delta_x") })?.editor.field else {
                            issues.append("missing transform expression"); finish(); return
                        }
                        func acceptValue() {
                            _ = input.becomeFirstResponder()
                            wait("transform numeric popup", { (self.presentedViewController as? NumericValueEditorController)?.editor.field.isFirstResponder == true }) {
                                guard let popup = self.presentedViewController as? NumericValueEditorController else { issues.append("missing transform popup"); finish(); return }
                                check(popup.editor.panelKeypadVisible && !input.isFirstResponder, "transform opened the native keyboard first")
                                check(popup.editor.field.inputView != nil && popup.editor.field.inputAccessoryView == nil, "transform popup opened a software keyboard")
                                capture(rotate ? "rotate-numeric-popup" : "move-numeric-popup")
                                popup.editor.field.text = rotate ? "30 deg" : "5 mm"
                                popup.editor.actionFooter.apply.sendActions(for: .touchUpInside)
                                wait("transform value accepted", { self.presentedViewController == nil }) {
                                    check(input.text == (rotate ? "30 deg" : "5 mm"), "popup did not update its transform field")
                                    finishValue()
                                }
                            }
                        }
                        func finishValue() {
                            check(!self.transformBusy && !self.canvas.displayingPreview && self.state?.geometry_revision == revision,
                                  "typing a transform evaluated geometry before Apply")
                            input.text = rotate ? "60 deg" : "7 mm"; input.sendActions(for: .editingChanged)
                            self.evaluateTransform(commit: true)
                            wait("transform Apply", { self.transformDraft == nil && self.state?.geometry_revision != revision }) {
                                capture(rotate ? "applied-rotate" : "applied-move")
                                if rotate { layoutVariants(); finish() } else { applyTransform(rotate: true) }
                            }
                        }
                        let original = input.text
                        _ = input.becomeFirstResponder()
                        wait("transform popup to cancel", { (self.presentedViewController as? NumericValueEditorController)?.editor.field.isFirstResponder == true }) {
                            guard let popup = self.presentedViewController as? NumericValueEditorController else { issues.append("missing cancellable transform popup"); finish(); return }
                            popup.editor.field.text = "999"
                            popup.editor.actionFooter.cancel.sendActions(for: .touchUpInside)
                            wait("transform value cancelled", { self.presentedViewController == nil }) {
                                check(input.text == original && self.state?.geometry_revision == revision, "cancelling a value changed its transform")
                                NativeEnvironment.current.preferences?.set(false, forKey: NumericEntryPreference.key)
                                check(input.becomeFirstResponder() && input.inputView == nil, "legacy native keyboard preference did not focus the inline field")
                                input.resignFirstResponder()
                                NativeEnvironment.current.preferences?.set(true, forKey: NumericEntryPreference.key)
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { acceptValue() }
                            }
                        }
                    }
                    return
                }
                self.session.command(commands[index].0, params: commands[index].1) { result in
                    guard case .success = result else { issues.append("transform fixture failed"); finish(); return }
                    prepare(index + 1)
                }
            }
            prepare(0)
        }
        func inspectorEntry(_ variant: Int = 0) {
            guard variant < 3 else { directModellingApply(inPopup: false); return }
            // Cover full compact, minimal and expanded inspector value rows.
            compactInspector = variant != 2; compactToolControls = variant == 1; tuckExtrudeOptions = false
            let revision = self.state?.geometry_revision
            self.beginModelling(operation: "solid.extrude", initialParams: [
                "profile": .object(["faces": .array([.array([.number(10), .number(4), .number(35)])]), "face_body": .string("Post")]),
                "distance": .string("10 mm")
            ])
            wait("modelling form", { self.modellingInspector?.handleEntryEnabled == true }) {
                guard let form = self.modellingInspector,
                      let descriptor = form.fields.first(where: { $0.kind == "expression" && InspectorPresentation.isDistance($0.key) }),
                      let field = find("workspace-model-field-" + descriptor.key, in: form) as? UITextField else {
                    issues.append("missing inspector expression field"); finish(); return
                }
                let raw = field.text
                _ = field.becomeFirstResponder()
                wait("inspector numeric popup", { self.modelValueEditor?.editor.panelKeypadVisible == true && self.modelValueEditor?.editor.field.isFirstResponder == true }) {
                    guard let popup = self.modelValueEditor else { issues.append("missing inspector popup"); finish(); return }
                    check(popup.traitCollection.userInterfaceStyle == self.workspace.traitCollection.userInterfaceStyle, "modelling popup appearance")
                    check(popup.parameter == descriptor.key && popup.editor.field.text == raw, "inspector opened the wrong raw expression")
                    let choiceID = "workspace-model-inline-operation-0"
                    let originalChoice = find(choiceID, in: popup.view)
                    check(originalChoice != nil, "missing extrude operation choices")
                    for _ in 0..<20 {
                        self.view.setNeedsLayout(); self.view.layoutIfNeeded()
                        self.updateAvailability()
                        check(find(choiceID, in: popup.view) === originalChoice, "workspace layout rebuilt the numeric popup choices")
                    }
                    check(field.inputView == nil && !field.isFirstResponder && popup.editor.field.inputView != nil, "inspector raised native input before its popup")
                    capture("inspector-entry-\(variant)")
                    check(find("workspace-numeric-preview", in: popup.view) == nil && find("workspace-model-preview", in: self.inspectorPanel) == nil, "manual Preview button remains visible")
                    wait("inspector ready", { !popup.editor.busy }) {
                        check(popup.editor.actionFooter.apply.isEnabled, "inspector Apply unavailable")
                        popup.editor.field.text = "12 mm"; popup.editor.field.sendActions(for: .editingChanged)
                        popup.editor.field.text = "15 mm"; popup.editor.field.sendActions(for: .editingChanged)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            check(!popup.editor.busy && (form.minimal || !popup.editor.draft.isValidated), "typed extrusion did not follow its form's preview policy")
                            check(form.params["distance"] == .string("15 mm") && self.state?.geometry_revision == revision,
                                  "extrusion draft lost current text or committed geometry")
                            capture("provisional-extrude")
                            popup.editor.actionFooter.cancel.sendActions(for: .touchUpInside)
                            wait("inspector cancel", { !self.modellingEditing && self.presentedViewController == nil }) {
                                check(self.state?.geometry_revision == revision, "cancelling inspector entry changed geometry")
                                inspectorEntry(variant + 1)
                            }
                        }
                    }
                }
            }
        }
        func runStyle(_ style: Int) {
            guard style < 3 else { inspectorEntry(); return }
            appearance = style; applyAppearance()
            let originalCanvas = self.canvas.frame
            beginNumeric(source: browserButton)
            wait("editor and embedded number pad", {
                self.inlineNumericEditor?.editor.field.isFirstResponder == true &&
                self.inlineNumericEditor?.editor.panelKeypadVisible == true &&
                self.inlineNumericEditor?.viewIfLoaded?.window != nil
            }) {
                guard let controller = self.inlineNumericEditor else { issues.append("missing editor"); finish(); return }
                let editor = controller.editor, field = editor.field
                let revision = self.state?.geometry_revision
                let expectedStyle = self.workspace.traitCollection.userInterfaceStyle
                check(controller.traitCollection.userInterfaceStyle == expectedStyle, "popover appearance \(style)")
                check(find("workspace-embedded-keypad", in: controller.view)?.traitCollection.userInterfaceStyle == expectedStyle, "embedded pad appearance \(style)")
                check((field.inputView?.bounds.height ?? 0) == 0 && field.inputAccessoryView == nil, "numeric entry opened a separate keyboard")
                for key in ["7", "8", "9", "⌫", "4", "5", "6", "−", "1", "2", "3", "+", "±", "0", "."] {
                    guard let button = find("workspace-keypad-" + key, in: controller.view) else { issues.append("missing embedded key " + key); continue }
                    check(button.bounds.width >= 44 && button.bounds.height >= 44, "compressed embedded key " + key)
                }
                check(editor.actionFooter.apply.isEnabled, "dimension Apply required Preview")
                check(self.canvas.frame == originalCanvas, "embedded pad resized the Metal viewport")
                func enter(_ text: String) { field.text = text; field.sendActions(for: .editingChanged) }
                func selectedOffsets() -> [Int] {
                    guard let range = field.selectedTextRange else { return [] }
                    return [field.offset(from: field.beginningOfDocument, to: range.start), field.offset(from: field.beginningOfDocument, to: range.end)]
                }
                enter("6 + 6")
                if let sign = find("workspace-keypad-±", in: controller.view) as? UIControl {
                    sign.sendActions(for: .touchUpInside)
                    check(field.text == "-(6 + 6)", "sign key did not negate the whole draft")
                    sign.sendActions(for: .touchUpInside)
                    check(field.text == "6 + 6", "sign key did not restore the raw draft")
                }
                enter("2 +")
                if let start = field.position(from: field.beginningOfDocument, offset: 1),
                   let end = field.position(from: field.beginningOfDocument, offset: 3) { field.selectedTextRange = field.textRange(from: start, to: end) }
                let selection = selectedOffsets()
                let fieldFrame = field.frame
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                    check(!editor.busy && editor.completedPreviewRevision == nil && editor.message.isHidden, "typing evaluated or displayed numeric feedback before Apply")
                    check(field.frame == fieldFrame && find("workspace-numeric-evaluation", in: controller.view) == nil, "typing changed numeric layout or retained resolved text")
                    check(field.text == "2 +" && field.isFirstResponder && selectedOffsets() == selection, "preview lost draft/caret/focus")
                    check(!editor.draft.isValidated && editor.actionFooter.apply.isEnabled, "stale preview changed Apply eligibility")
                    capture("stale-\(style)")
                    wait("invalid expression", { !editor.busy }) {
                        check(field.text == "2 +" && !editor.draft.isValidated && editor.message.isHidden, "unsubmitted expression displayed validation text")
                        capture("invalid-\(style)")
                        enter("-2 mm + 10 mm")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            check(!editor.busy && !editor.draft.isValidated && editor.actionFooter.apply.isEnabled && editor.message.isHidden, "valid text evaluated before Apply")
                            check(field.text == "-2 mm + 10 mm" && field.isFirstResponder, "valid preview changed expression/focus")
                            let frame = editor.actionFooter.convert(editor.actionFooter.bounds, to: controller.view)
                            check(controller.view.bounds.contains(frame), "keyboard covered numeric actions")
                            capture("valid-\(style)")
                            if ProcessInfo.processInfo.arguments.contains("--numeric-entry-hold-\(style)") {
                                print("Numeric entry READY for physical display inspection: style \(style), disposable preview, no library design")
                                return
                            }
                            if let mode = find("workspace-expression-keyboard", in: controller.view) as? UIControl {
                                let text = field.text, selection = selectedOffsets()
                                mode.sendActions(for: .touchUpInside)
                                check(field.inputView == nil && field.text == text && field.isFirstResponder && selectedOffsets() == selection, "ABC switch lost text/caret/focus")
                                if let accessory = field.inputAccessoryView,
                                   let numeric = find("workspace-expression-keyboard", in: accessory) as? UIControl { numeric.sendActions(for: .touchUpInside) }
                                check(editor.panelKeypadVisible && field.inputView != nil && field.text == text && selectedOffsets() == selection, "123 switch lost text/caret")
                            } else { issues.append("missing keyboard switch") }
                            check(find("workspace-expression-done", in: controller.view) == nil, "numeric pad still requires Done before Apply")
                            check(find("workspace-expression-apply", in: controller.view) is UIControl, "missing one-step keypad Apply")
                            editor.actionFooter.cancel.sendActions(for: .touchUpInside)
                            wait("cancel", { self.numericToken == nil && self.inlineNumericEditor == nil && self.presentedViewController == nil }) {
                                check(self.state?.geometry_revision == revision, "Cancel changed authoritative geometry")
                                runStyle(style + 1)
                            }
                        }
                    }
                }
            }
        }
        func directApply(_ confirmation: Int = 0) {
            let before = self.state?.radius?.value
            let revision = self.state?.geometry_revision
            self.beginNumeric(source: self.browserButton)
            wait("direct Apply editor", { self.inlineNumericEditor?.editor.field.isFirstResponder == true }) {
                guard let editor = self.editor else { issues.append("missing direct Apply editor"); finish(); return }
                let token = self.numericToken
                func confirm() {
                    check(editor.field.isFirstResponder, "confirmation required dismissing input first")
                    if confirmation == 1 { _ = editor.textFieldShouldReturn(editor.field) }
                    else {
                        let root: UIView = confirmation == 2 ? editor.field.inputAccessoryView ?? self.view : self.inlineNumericEditor?.view ?? self.view
                        let id = confirmation == 2 ? "workspace-expression-confirm" : "workspace-expression-apply"
                        guard let button = find(id, in: root) as? UIControl else { issues.append("missing confirmation " + id); finish(); return }
                        button.sendActions(for: .touchUpInside)
                    }
                }
                if confirmation == 2, let popup = self.inlineNumericEditor,
                   let mode = find("workspace-expression-keyboard", in: popup.view) as? UIControl {
                    mode.sendActions(for: .touchUpInside)
                }
                editor.field.text = "2 +"; editor.field.sendActions(for: .editingChanged)
                check(editor.actionFooter.apply.isEnabled && !editor.draft.isValidated, "direct Apply required a preview")
                confirm()
                wait("direct Apply rejects invalid expression", { !editor.busy }) {
                    check(self.numericToken == token && self.state?.geometry_revision == revision && self.state?.radius?.value == before,
                          "invalid direct Apply changed the document or closed the editor")
                    check(editor.field.text == "2 +" && !editor.message.isHidden && !editor.draft.isValidated,
                          "invalid direct Apply lost its expression or error")
                    capture("direct-apply-invalid-\(confirmation)")
                    editor.field.becomeFirstResponder()
                    editor.field.text = "9 mm"; editor.field.sendActions(for: .editingChanged)
                    check(!editor.draft.isValidated && editor.actionFooter.apply.isEnabled, "corrected direct Apply required Preview")
                    capture("direct-apply-ready-\(confirmation)")
                    confirm()
                    wait("direct Apply committed", { self.inlineNumericEditor == nil && self.presentedViewController == nil && self.state?.geometry_revision != revision }) {
                        check(self.numericToken == nil, "direct Apply did not finish its transaction")
                        capture("direct-apply-committed-\(confirmation)")
                        // Successful commits clear selection. Reselect before
                        // reading the radius; Undo also replaces the scene.
                        self.session.command("select.entity", params: ["entity": ["type": "body", "name": "Post"]]) { _ in
                            wait("direct Apply radius", { self.state?.radius?.value == 9 }) {
                                let committedRevision = self.state?.geometry_revision
                                self.run("edit.undo")
                                wait("direct Apply single undo", { self.pending.isEmpty && self.state?.geometry_revision != committedRevision }) {
                                    self.session.command("select.entity", params: ["entity": ["type": "body", "name": "Post"]]) { _ in
                                        wait("restored radius", { self.state?.radius?.value == before }) {
                                            if confirmation < 2 { directApply(confirmation + 1) } else { runStyle(0) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        session.command("select.entity", params: ["entity": ["type": "body", "name": "Post"]]) { result in
            guard case .success = result else { issues.append("fixture selection failed"); finish(); return }
            wait("radius selection", { self.state?.radius != nil }) { directApply() }
        }
    }

    /// Actual UIKit regression for floating controls across appearance and safe-area
    /// settings. Foundation rectangle tests cannot observe retained scroll state.
    func checkSettingsOnDevice(attempt: Int = 0) {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        guard state != nil, viewPresentation != nil, pending.isEmpty else {
            if attempt < 100 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.checkSettingsOnDevice(attempt: attempt + 1) }
            } else {
                let report: [String: Any] = ["passed": false, "issues": ["Document startup did not finish"],
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unknown"]
                do { try JSONSerialization.data(withJSONObject: report).write(to: directory.appendingPathComponent("settings-check.json"), options: .atomic) }
                catch { print("Settings report failed: \(error)") }
            }
            return
        }
        let savedLabels = NativeEnvironment.current.preferences?.object(forKey: ToolLabels.key)
        let originalLabels = showToolLabels
        let originalAppearance = appearance
        let savedAppearance = NativeEnvironment.current.preferences?.object(forKey: "SolidCraft.workspace.appearance")
        let document = state?.document_id, revision = state?.geometry_revision
        let undo = state?.can_undo
        var issues: [String] = []
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func capture(_ name: String) {
            let surface: UIView = view.window ?? view
            let image = UIGraphicsImageRenderer(bounds: surface.bounds).image { _ in surface.drawHierarchy(in: surface.bounds, afterScreenUpdates: true) }
            do { try image.pngData()?.write(to: directory.appendingPathComponent("settings-" + name + ".png"), options: .atomic) }
            catch { issues.append("Capture: \(error)") }
        }
        func descendants(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(descendants) }
        func finish() {
            showToolLabels = originalLabels; appearance = originalAppearance
            NativeEnvironment.current.preferences?.set(savedLabels, forKey: ToolLabels.key)
            NativeEnvironment.current.preferences?.set(savedAppearance, forKey: "SolidCraft.workspace.appearance")
            applyAppearance(); configureChrome(); rebuildMenus(); view.layoutIfNeeded()
            check(state?.document_id == document && state?.geometry_revision == revision && state?.can_undo == undo,
                  "Settings changed the design or its undo history: \(String(describing: document))/\(String(describing: revision))/\(String(describing: undo)) -> \(String(describing: state?.document_id))/\(String(describing: state?.geometry_revision))/\(String(describing: state?.can_undo))")
            for caption in descendants(workspace).filter({ $0.accessibilityIdentifier == "workspace-rail-caption" }) {
                for label in caption.subviews.compactMap({ $0 as? UILabel }) {
                    check(label.numberOfLines == 1 && label.lineBreakMode == .byTruncatingTail, "Toolbar caption can wrap")
                }
            }
            capture("workspace")
            do {
                try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unknown",
                    "categories": settingsSections.count, "preferences": settingsActions.count,
                    "coverage": "Physical iPad popup, native switches and choices, persistence and single-line labels; synthetic UIKit actions"])
                    .write(to: directory.appendingPathComponent("settings-check.json"), options: .atomic)
            } catch { print("Settings report failed: \(error)") }
            print("Settings check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        showSettings(animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            guard let panel = self.settingsPopover, let navigation = panel.navigationController else {
                issues.append("Gear did not present Settings"); finish(); return
            }
            check(panel.tableView.backgroundView?.backgroundColor?.resolvedColor(with: panel.traitCollection).cgColor.alpha == 1,
                  "Settings background is translucent")
            check(self.settingsButton.menu == nil, "Gear still opens a command menu")
            check(self.settingsSections.count == WorkspaceSettingsCategory.allCases.count, "Missing settings categories")
            check(self.settingsSections.allSatisfy { !$0.items.isEmpty }, "Settings contains an empty category")
            let titles = self.settingsSections.flatMap(\.items).map(\.title)
            check(Set(titles).count == titles.count, "Settings contains duplicate rows")
            let removedTitles = [NativeText.value("ui.ipados.perspective"), ViewText.text("grid"),
                WorkspaceStyle.text("two_finger_twist"), WorkspaceStyle.text("diagnostics"),
                WorkspaceStyle.text("home_toolbar"), WorkspaceStyle.text("use_bottom_safe_area"),
                InspectorText.text("compact_inspector"), InspectorText.text("compact_tool_controls"),
                InspectorText.text("tuck_extrude_options"), QuickAccessText.text("enabled"),
                QuickAccessText.text("hold_in_more"), HandleText.text("direct_handles"),
                HandleText.text("follow_appearance"), SketchText.text("inline_dimensions"),
                SketchText.text("distinguish_dimensions"), SketchText.text("construction_dashes"),
                SketchText.text("constrained_green"), SketchText.text("visual_plane_selection"),
                HistoryText.text("highlight_selection"), WorkspaceStyle.text("edit_sketch_on_history_selection"),
                WorkspaceStyle.text("rollback_feature_editing"), WorkspaceStyle.text("viewpoint_orbit"),
                WorkspaceStyle.text("cancel_tools_on_dismiss"), NativeText.value("ui.ipados.settings.toolbar_right"),
                WorkspaceStyle.text("group_related_tools"), BrowserText.text("swipe_actions"),
                BrowserText.text("left_browser")]
            check(Set(titles).isDisjoint(with: removedTitles), "A duplicate or legacy switch returned to Settings")
            check(self.toolsMoreButton.menu != nil && self.rail.arrangedSubviews.contains(self.toolsMoreButton), "Left tool menu is missing")
            let commands = (self.state?.modelling?.tools ?? []) + (self.state?.assembly?.tools ?? [])
            let commandTitles = Set(commands.filter { $0.id.hasPrefix("joint.") || $0.id.hasPrefix("parameters.") }.map { ModellingText.label($0.label) })
            check(!self.settingsActions.contains { commandTitles.contains($0.title) }, "CAD command leaked into Settings")
            panel.view.layoutIfNeeded(); capture("popup")
            if let section = self.settingsSections.firstIndex(where: { $0.category == .workspace }),
               let row = self.settingsSections[section].items.firstIndex(where: { $0.title == WorkspaceStyle.text("show_tool_labels") }) {
                let path = IndexPath(row: row, section: section)
                panel.tableView.scrollToRow(at: path, at: .middle, animated: false); panel.tableView.layoutIfNeeded()
                if let toggle = panel.tableView.cellForRow(at: path)?.accessoryView as? UISwitch {
                    toggle.setOn(!originalLabels, animated: false); toggle.sendActions(for: .valueChanged)
                    check(self.showToolLabels == !originalLabels && ToolLabels.current == !originalLabels, "Settings switch did not apply and persist")
                    check(self.presentedViewController === navigation, "Changing a setting closed the popup")
                } else { issues.append("Settings row has no native switch") }
            } else { issues.append("Tool label setting is missing") }
            panel.tableView.scrollToRow(at: IndexPath(row: 0, section: 0), at: .top, animated: false)
            panel.tableView.delegate?.tableView?(panel.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if let choices = navigation.topViewController as? UITableViewController, choices !== panel {
                    choices.tableView.delegate?.tableView?(choices.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
                    check(self.appearance == 1 && navigation.overrideUserInterfaceStyle == .light, "Theme choice did not update the popup")
                    check(choices.traitCollection.userInterfaceStyle == .light &&
                          choices.tableView.backgroundView?.backgroundColor?.resolvedColor(with: choices.traitCollection).cgColor.alpha == 1,
                          "Theme choices have an unreadable background or stale appearance")
                    choices.view.layoutIfNeeded(); capture("theme")
                } else { issues.append("Theme row did not open its choices") }
                for controller in navigation.viewControllers.compactMap({ $0 as? UITableViewController }) {
                    for cell in controller.tableView.visibleCells {
                        if let content = cell.contentConfiguration as? UIListContentConfiguration {
                            check(content.textProperties.numberOfLines == 1, "Settings title can wrap")
                            check(content.secondaryText == nil || content.secondaryTextProperties.numberOfLines == 1, "Settings value can wrap")
                        }
                    }
                }
                navigation.dismiss(animated: false, completion: finish)
            }
        }
    }

    func checkToolLabelsOnDevice() {
        guard let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let saved = NativeEnvironment.current.preferences?.object(forKey: ToolLabels.key)
        let original = showToolLabels
        var issues: [String] = []
        let controls = [viewButton, browserButton, settingsButton]
            + Array(railQuickAccess?.buttons.values ?? Dictionary<String, WorkspaceButton>().values)
            + Array(navigationQuickAccess?.buttons.values ?? Dictionary<String, WorkspaceButton>().values)
            + Array(additionalQuickTools.values) + Array(additionalNavigationTools.values)
        func capture(_ name: String) {
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
            do { try image.pngData()?.write(to: directory.appendingPathComponent("tool-labels-" + name + ".png"), options: .atomic) }
            catch { issues.append("Capture: \(error)") }
        }
        func toggle() {
            guard let action = settingsActions.first(where: {
                $0.title == WorkspaceStyle.text("show_tool_labels")
            }) else { issues.append("Show tool labels is missing from Tools"); return }
            action.performWithSender(settingsButton, target: nil)
            view.layoutIfNeeded()
        }
        func descendants(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(descendants) }
        func caption(_ button: WorkspaceButton) -> UIView? {
            descendants(button).first { $0.accessibilityIdentifier == "workspace-rail-caption" }
        }
        func verify(_ visible: Bool) {
            if ToolLabels.current != visible { issues.append("Saved visibility does not survive restoration") }
            if settingsButton.superview !== workspace || rail.arrangedSubviews.contains(settingsButton) || navigationActions.arrangedSubviews.contains(settingsButton) {
                issues.append("Settings is still inside a side toolbar")
            }
            if settingsButton.frame != layout?.settingsAccess || settingsButton.bounds.width < WorkspaceStyle.touch || settingsButton.bounds.height < WorkspaceStyle.touch {
                issues.append("Settings lost its standalone touch target")
            }
            let point = settingsButton.convert(CGPoint(x: settingsButton.bounds.midX, y: settingsButton.bounds.midY), to: workspace)
            if workspace.hitTest(point, with: nil) !== settingsButton { issues.append("Settings cannot be tapped") }
            for button in controls {
                if button.configuration?.title != nil { issues.append("Title remains inside " + (button.accessibilityLabel ?? "button")) }
                if button.accessibilityLabel?.isEmpty != false { issues.append("Missing accessibility name") }
                let label = caption(button)
                if label?.isHidden != !visible { issues.append("Caption visibility: " + (button.accessibilityLabel ?? "button")) }
                if visible, button.window != nil, !button.isHidden, let caption = label, let icon = caption.superview?.subviews.first(where: {
                    $0.accessibilityIdentifier == "workspace-tool-icon-surface"
                }), caption.frame.intersects(icon.frame) {
                    issues.append("Caption overlaps its icon surface: " + (button.accessibilityLabel ?? "button"))
                }
            }
            let historyButtons = descendants(featureHistory).compactMap { $0 as? WorkspaceButton }
            let transport = historyButtons.filter {
                ["workspace-history-back", "workspace-history-play", "workspace-history-forward"].contains($0.accessibilityIdentifier ?? "")
            }
            if transport.count != 3 { issues.append("Missing history transport controls") }
            for button in [documentActionsButton, undoButton, redoButton] + transport {
                if button.configuration?.title != nil || caption(button)?.isHidden == false {
                    issues.append("Unexpected caption: " + (button.accessibilityLabel ?? "button"))
                }
                if button.accessibilityLabel?.isEmpty != false { issues.append("Icon-only control lost its accessible name") }
            }
            if documentActionsButton.frame.minX < titleLabel.frame.maxX ||
                documentActionsButton.frame.minY > titleLabel.frame.maxY || documentActionsButton.frame.maxY < titleLabel.frame.minY {
                issues.append("Projects is not inline with the project title")
            }
            if let historyToggle = historyButtons.first(where: { $0.accessibilityIdentifier == "workspace-feature-history-toggle" }) {
                for button in [settingsButton, historyToggle] {
                    button.layoutIfNeeded()
                    guard let icon = descendants(button).first(where: { $0.accessibilityIdentifier == "workspace-tool-icon-surface" }),
                          let layout else { issues.append("Missing right-side icon surface"); continue }
                    let frame = icon.convert(icon.bounds, to: workspace)
                    let rightRail = railRight ? layout.rail : layout.navigation
                    if abs(frame.maxX - rightRail.maxX) > 0.5 || frame.size != CGSize(width: WorkspaceStyle.touch, height: WorkspaceStyle.touch) {
                        issues.append("Icon is not aligned with the right toolbar: " + (button.accessibilityLabel ?? "button"))
                    }
                }
                if caption(historyToggle)?.isHidden != (!visible || historyExpanded) {
                    issues.append("History caption did not follow expansion and label visibility")
                }
                if historyExpanded && featureHistory.preferredToggleWidth > 52 { issues.append("Expanded History kept its caption width") }
            } else { issues.append("Missing History toggle") }
        }
        // The two custom surfaces must stay opaque while the gap between them
        // stays clear, including UIKit's selected and highlighted configurations.
        func verifyButtonSurfaces() {
            for appearance in [UIUserInterfaceStyle.light, .dark] {
                let samples = UIView(frame: CGRect(x: 0, y: 0, width: 560, height: 240))
                samples.overrideUserInterfaceStyle = appearance
                samples.backgroundColor = WorkspaceStyle.background
                view.addSubview(samples)
                defer { samples.removeFromSuperview() }
                var checks: [(button: WorkspaceButton, enabled: Bool, name: String)] = []
                for (row, state) in [(false, false, true), (true, false, true),
                                     (true, true, true), (true, false, false)].enumerated() {
                    for (column, presentation) in [(true, false), (true, true), (false, false), (false, true)].enumerated() {
                        let button = WorkspaceButton(WorkspaceStyle.text("select")) {}
                        button.artwork("select", compact: true)
                        button.toolLabels(presentation.0, mirrored: presentation.1)
                        samples.addSubview(button)
                        let x: CGFloat = column < 2 ? CGFloat(column) * 210 : 420 + CGFloat(column - 2) * 60
                        button.frame = CGRect(x: x, y: CGFloat(row) * 58, width: column < 2 ? 200 : 44, height: 44)
                        button.active(state.0); button.isHighlighted = state.1
                        button.availability(enabled: state.2)
                        button.setNeedsUpdateConfiguration(); button.layoutIfNeeded()
                        let name = "\(appearance.rawValue)/\(row)/\(column)"
                        checks.append((button, state.2, name))
                    }
                }
                samples.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: samples.bounds).image { _ in
                    samples.drawHierarchy(in: samples.bounds, afterScreenUpdates: true)
                }
                // Rendering flushes UIKit's deferred state updates. Inspect the
                // displayed configuration, not an automatic style we disabled.
                for (button, enabled, name) in checks {
                    if let icon = descendants(button).first(where: { $0.accessibilityIdentifier == "workspace-tool-icon-surface" }) {
                        let iconFrame = icon.convert(icon.bounds, to: button)
                        if button.popoverAnchorRect != iconFrame { issues.append("Popover anchor includes a caption: " + name) }
                        let menu = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(children: []) }
                        let point = button.menuAttachmentPoint(for: menu)
                        if point.x < iconFrame.minX || point.x > iconFrame.maxX || point.y < iconFrame.minY || point.y > iconFrame.maxY {
                            issues.append("System menu opens outside the icon surface: " + name)
                        }
                    } else { issues.append("Missing menu anchor surface: " + name) }
                    guard let configuration = button.configuration else { issues.append("Missing configuration: " + name); continue }
                    if configuration.background.resolvedBackgroundColor(for: button.tintColor).cgColor.alpha != 0 {
                        issues.append("Background spans icon and caption: " + name)
                    }
                    for surface in descendants(button).filter({ ["workspace-tool-icon-surface", "workspace-rail-caption"].contains($0.accessibilityIdentifier ?? "") }) {
                        if surface.backgroundColor?.resolvedColor(with: button.traitCollection).cgColor.alpha != 1 {
                            issues.append("Translucent tool surface: " + name)
                        }
                        var ancestor: UIView? = surface
                        while let current = ancestor, current !== button {
                            if current.alpha != 1 { issues.append("Faded tool surface: " + name); break }
                            ancestor = current.superview
                        }
                    }
                    if let glyph = descendants(button).first(where: { $0.accessibilityIdentifier == "workspace-rail-glyph" }) {
                        let visible = enabled ? glyph.alpha > 0.99 : glyph.alpha > 0 && glyph.alpha < 0.99
                        if !visible { issues.append("Incorrect glyph availability: " + name + " alpha=\(glyph.alpha)") }
                    }
                }
                do { try image.pngData()?.write(to: directory.appendingPathComponent("tool-labels-surfaces-\(appearance.rawValue).png"), options: .atomic) }
                catch { issues.append("Surface capture: \(error)") }
            }
        }
        verifyButtonSurfaces()
        if !showToolLabels { toggle() }
        verify(true); capture("shown")
        let wasExpanded = historyExpanded
        if !wasExpanded { featureHistory.onToggle?(); view.layoutIfNeeded() }
        verify(true); capture("history-expanded")
        toggle(); verify(false); capture("history-expanded-hidden")
        toggle(); verify(true)
        if !wasExpanded { featureHistory.onToggle?(); view.layoutIfNeeded() }
        toggle(); verify(false); capture("hidden")
        toggle(); verify(true); capture("restored")
        showToolLabels = original
        NativeEnvironment.current.preferences?.set(saved, forKey: ToolLabels.key)
        configureChrome(); rebuildMenus(); view.layoutIfNeeded()
        do {
            try JSONSerialization.data(withJSONObject: ["passed": issues.isEmpty, "issues": issues,
                "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unknown",
                "coverage": "UIKit captions and production menu toggle on physical iPad; synthetic actions"])
                .write(to: directory.appendingPathComponent("tool-labels-check.json"), options: .atomic)
        } catch { print("Tool labels report failed: \(error)") }
        print("Tool labels check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
    }

    private func checkPropertiesPopupOnDevice() {
        let savedLabels = showToolLabels, savedAppearance = appearance, savedControls = compactToolControls
        let savedInspector = inspectorOpen, savedBrowser = browserOpen
        let expected = generation
        let variants = [(1, false), (1, true), (2, false), (2, true)]
        var issues: [String] = [], frames: [[String: Any]] = []
        func check(_ condition: Bool, _ message: String) { if !condition { issues.append(message) } }
        func finish() {
            showToolLabels = savedLabels; appearance = savedAppearance; compactToolControls = savedControls
            inspectorOpen = savedInspector; browserOpen = savedBrowser
            applyAppearance(); configureChrome(); rebuildInspector(); relayoutPanels()
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let report: [String: Any] = ["passed": issues.isEmpty, "issues": issues, "frames": frames,
                    "candidate": Bundle.main.object(forInfoDictionaryKey: "SolidCraftCandidate") as? String ?? "unknown",
                    "coverage": "Physical iPad UIKit layout and captures; synthetic activation; no physical touch claim"]
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("properties-popup-check.json"), options: .atomic)
            } catch { print("Properties popup report failed: \(error)") }
            print("Properties popup check \(issues.isEmpty ? "PASS" : "FAIL"): \(issues)")
        }
        func step(_ index: Int) {
            guard active, generation == expected else { return }
            guard index < variants.count else { finish(); return }
            appearance = variants[index].0; showToolLabels = variants[index].1
            compactToolControls = true; inspectorOpen = false; browserOpen = false
            applyAppearance(); configureChrome(); rebuildInspector(); relayoutPanels()
            let canvasFrame = canvas.frame, camera = viewPresentation
            inspectorButton.sendActions(for: .touchUpInside)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard self.active, self.generation == expected else { return }
                self.view.layoutIfNeeded()
                let source = self.inspectorButton.convert(self.inspectorButton.popoverAnchorRect, to: self.workspace)
                let panel = self.inspectorPanel.frame
                check(self.inspectorOpen && !self.inspectorPanel.isHidden && !self.inspectorPointer.isHidden,
                      "Properties popup did not open in variant \(index)")
                check(panel.maxX < source.minX || panel.minX > source.maxX, "Properties covers its icon")
                check(abs(self.inspectorPointer.frame.midY - source.midY) < 1, "Properties pointer missed its icon")
                check(self.workspace.bounds.contains(panel), "Properties escaped the window")
                check(self.canvas.frame == canvasFrame && self.viewPresentation == camera, "Properties changed the viewport or camera")
                check(self.keyboardTop == nil && !self.textEntryActive, "Properties opened text entry")
                check(self.presentedViewController == nil, "Properties blocked nested tool popups")
                frames.append(["appearance": self.appearance, "labels": self.showToolLabels,
                    "source": [source.minX, source.minY, source.width, source.height].map(Double.init),
                    "panel": [panel.minX, panel.minY, panel.width, panel.height].map(Double.init)])
                do {
                    let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let image = UIGraphicsImageRenderer(bounds: self.workspace.bounds).image { _ in
                        self.view.drawHierarchy(in: self.view.bounds, afterScreenUpdates: true)
                    }
                    if let png = image.pngData() {
                        try png.write(to: directory.appendingPathComponent("properties-popup-\(index).png"), options: .atomic)
                    } else { issues.append("Properties capture failed") }
                } catch { issues.append("Properties capture: \(error)") }
                self.inspectorButton.sendActions(for: .touchUpInside)
                check(!self.inspectorOpen && self.inspectorPointer.isHidden, "Properties button did not dismiss its popup")
                self.inspectorButton.sendActions(for: .touchUpInside)
                self.applyDraftFromChrome()
                check(!self.inspectorOpen && self.inspectorPointer.isHidden, "Outside tap did not dismiss idle Properties")
                self.inspectorButton.sendActions(for: .touchUpInside)
                self.closePanels()
                check(!self.inspectorOpen && self.inspectorPointer.isHidden, "Close did not dismiss Properties")
                self.compactToolControls = false
                self.inspectorButton.sendActions(for: .touchUpInside)
                check(self.inspectorOpen && !self.inspectorPanel.isHidden && self.inspectorPointer.isHidden,
                      "Previous Properties presentation unavailable")
                self.closePanels()
                step(index + 1)
            }
        }
        step(0)
    }

    func checkChromeOnDevice() {
        struct Report: Encodable {
            let compact: Bool
            let appearance: Int
            let useBottomSafeArea: Bool
            let issues: [String]
            let frames: [String: [Double]]
        }
        let savedAppearance = appearance
        let savedBottomSafeArea = useBottomSafeArea
        let expected = generation
        let variants = [false, true].flatMap { bottom in
            [(1, bottom), (2, bottom)]
        }
        var reports: [Report] = []
        func step(_ index: Int) {
            guard active, generation == expected else { return }
            if index == variants.count {
                let restoreDark = ProcessInfo.processInfo.arguments.contains("--chrome-check-restore-dark")
                appearance = restoreDark ? 2 : savedAppearance
                useBottomSafeArea = savedBottomSafeArea
                if restoreDark {
                    NativeEnvironment.current.preferences?.set(2, forKey: "SolidCraft.workspace.appearance")
                }
                applyAppearance(); configureChrome(); updateSubtitle(); updateAvailability(); rebuildMenus()
                view.layoutIfNeeded()
                do {
                    let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(reports).write(to: directory.appendingPathComponent("workspace-chrome-check.json"), options: .atomic)
                } catch { print("SolidCraft native chrome check could not save its report: \(error)") }
                print("SolidCraft native chrome check \(reports.allSatisfy { $0.issues.isEmpty } ? "PASS" : "FAIL")")
                return
            }
            canvas.cancelInput()
            appearance = variants[index].0; useBottomSafeArea = variants[index].1
            applyAppearance(); configureChrome(); updateSubtitle(); updateAvailability(); rebuildMenus()
            view.layoutIfNeeded()
            // Check after UIKit completes the reparenting/layout turn, rather
            // than inspecting only the requested policy rectangles.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active, self.generation == expected else { return }
                self.view.layoutIfNeeded()
                var issues: [String] = []
                var frames: [String: [Double]] = [:]
                let bounds = self.workspace.bounds
                let safe = self.workspace.convert(self.view.safeAreaLayoutGuide.layoutFrame, from: self.view)
                let chrome = WorkspaceLayout.chromeBounds(safeArea: safe, viewport: bounds, useBottomSafeArea: self.useBottomSafeArea)
                for (name, frame) in [("safeArea", safe), ("chrome", chrome), ("header", self.top.frame), ("status", self.status.frame), ("history", self.featureHistory.frame)] {
                    frames[name] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
                }
                if abs(self.featureHistory.frame.maxY - (chrome.maxY - 8)) > 0.5 {
                    issues.append("history does not use the available bottom space")
                }
                if self.compactChrome {
                    let canvas = self.canvas.frame
                    frames["canvas"] = [canvas.minX, canvas.minY, canvas.width, canvas.height].map(Double.init)
                    frames["workspace"] = [bounds.minX, bounds.minY, bounds.width, bounds.height].map(Double.init)
                    if canvas.minY != bounds.minY || canvas.maxY != bounds.maxY {
                        issues.append("viewport does not fill top/bottom system-indicator space")
                    }
                    if !safe.contains(self.top.frame) || !chrome.contains(self.status.frame) {
                        issues.append("floating chrome escaped its available bounds")
                    }
                    if self.top.frame != self.layout?.topBar {
                        issues.append("document header does not match its resolved placement")
                    }
                    for y in [bounds.minY + 1, bounds.maxY - 1] {
                        if self.workspace.hitTest(CGPoint(x: bounds.midX, y: y), with: nil) !== self.canvas {
                            issues.append("viewport edge lost its native input surface")
                        }
                    }
                    for (name, button, host) in [("document", self.documentActionsButton, self.top),
                                                  ("view", self.viewButton, self.navigationScroll),
                                                  (self.homeToolbar ? "home" : "fit", self.homeButton, self.navigationScroll),
                                                  ("projection", self.projectionButton, self.navigationScroll),
                                                  ("properties", self.inspectorButton, self.navigationScroll)] {
                        let frame = button.convert(button.bounds, to: host)
                        let visible = frame.intersection(host.bounds)
                        frames[name] = [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
                        if visible.width < 43 || visible.height < 43 || button.configuration?.image == nil {
                            issues.append(name + " lost its visible icon/touch region")
                        }
                        if button.isEnabled {
                            for x in [button.bounds.minX + 2, button.bounds.midX, button.bounds.maxX - 2] {
                                for y in [button.bounds.minY + 2, button.bounds.midY, button.bounds.maxY - 2] {
                                    let point = button.convert(CGPoint(x: x, y: y), to: self.view.window)
                                    let hit = self.view.window?.hitTest(point, with: nil)
                                    if hit !== button && hit?.isDescendant(of: button) != true {
                                        issues.append(name + " has an obstructed touch region")
                                    }
                                }
                            }
                        }
                    }
                    if self.browserButton.frame != self.layout?.browserAccess { issues.append("floating browser frame was changed by Auto Layout") }
                    do {
                        let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        let capture = UIGraphicsImageRenderer(bounds: bounds).image { _ in
                            self.view.drawHierarchy(in: self.view.bounds, afterScreenUpdates: true)
                        }
                        if let png = capture.pngData() { try png.write(to: directory.appendingPathComponent("workspace-chrome-\(index).png"), options: .atomic) }
                    } catch { issues.append("chrome capture failed: \(error)") }
                }
                reports.append(Report(compact: self.compactChrome, appearance: self.appearance, useBottomSafeArea: self.useBottomSafeArea, issues: issues, frames: frames))
                step(index + 1)
            }
        }
        step(0)
    }

    func startAssemblyCheck() {
        guard !assemblyCheckRunning else { return }
        assemblyCheckRunning = true
        do {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            assemblyCheckLog = documents.appendingPathComponent("step8-assembly-check.log")
            assemblyCheckFile = documents.appendingPathComponent("Step8-Assembly-Runtime-\(UUID().uuidString).solidcraft")
            try Data().write(to: documents.appendingPathComponent("step8-assembly-check.log"), options: .atomic)
        } catch { assemblyCheckFail("Cannot create dedicated runtime evidence files: \(error)"); return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, self.assemblyCheckRunning, let next = self.assemblyCheckContinue else { return }
            self.assemblyCheckContinue = nil
            self.assemblyCheckWrite("CONTINUE SIGUSR1")
            self.assemblyCheckArmWatchdog(); next()
        }
        assemblyCheckSignal = source; source.resume()
        assemblyCheckWrite("START actual UIKit controller / native CAD / Metal; synthetic controller actions, no physical Pencil claim")
        assemblyCheckWrite("LOG \(assemblyCheckLog?.path ?? "unavailable")")
        assemblyCheckArmWatchdog()
        if ProcessInfo.processInfo.arguments.contains("--compact-inspector-check") {
            checkCompactInspectorOnDevice()
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--face-extrude-check") {
            checkFaceExtrusionOnDevice()
            return
        }
        // Only an explicit DEBUG launch flag replaces the disposable launch
        // fixture. The save path is unique and cannot overwrite a user's design.
        let commands: [(String, [String: Any])] = [
            ("file.new", ["name": "Step 8 native assembly runtime"]),
            ("component.create", ["name": "Runtime frame", "parent": 0, "activate": true, "grounded": true]),
            ("solid.box", ["length": 20, "width": 20, "height": 4, "corner": [-10, -10, -4], "body_name": "Frame plate"]),
            ("component.activate", ["component": 0]),
            ("component.create", ["name": "Runtime arm", "parent": 0, "activate": true, "grounded": false]),
            ("solid.box", ["length": 100, "width": 6, "height": 4, "corner": [0, -3, 0], "body_name": "Hinge arm"]),
            ("component.activate", ["component": 0]),
            ("component.create", ["name": "Runtime slider", "parent": 0, "activate": true, "grounded": false]),
            ("solid.box", ["length": 12, "width": 10, "height": 8, "corner": [0, -35, 0], "body_name": "Slide block"]),
            ("component.activate", ["component": 0]),
            ("solid.box", ["length": 110, "width": 4, "height": 3, "corner": [-5, -32, -3], "body_name": "Fixed guide"])
        ]
        assemblyCheckCommands(commands, index: 0) { [weak self] in self?.assemblyCheckStep(0) }
    }

    /// Disposable engine fixture, actual UIKit layout/actions and native captures.
    /// No project-library design or saved preference is changed by this driver.
    func checkCompactInspectorOnDevice() {
        let savedCompact = compactInspector, savedAppearance = appearance
        let savedControls = compactToolControls
        compactToolControls = false
        let fixture: [String: Any] = ["profile": ["faces": [[10, 10, 20]], "face_body": "Inspector stock"], "distance": "5 mm"]
        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        func capture(_ name: String) {
            do {
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
                if let data = image.pngData() { try data.write(to: directory.appendingPathComponent("compact-inspector-" + name + ".png"), options: .atomic) }
            } catch { assemblyCheckFail("inspector capture: \(error)") }
        }
        func verifyFooter(_ stage: String) -> Bool {
            view.layoutIfNeeded()
            for id in ["workspace-model-cancel", "workspace-model-apply"] {
                guard let button = find(id, in: inspectorPanel), !button.isDescendant(of: inspectorScroll) else {
                    assemblyCheckFail("\(stage): action still scrolls"); return false
                }
                let frame = button.convert(button.bounds, to: workspace)
                guard inspectorPanel.frame.contains(frame), frame.width >= 44, frame.height >= 44,
                      frame.maxY <= (keyboardTop.map { workspace.convert(CGPoint(x: 0, y: $0), from: view).y } ?? workspace.bounds.maxY) else {
                    assemblyCheckFail("\(stage): action clipped or below keyboard: \(frame)"); return false
                }
            }
            assemblyCheckWrite("PASS \(stage): persistent 44pt actions inside panel and above keyboard")
            return true
        }
        func largeTextLayouts(_ model: ModellingState) -> Bool {
            for width: CGFloat in [320, 380] {
                let host = UIViewController()
                host.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
                host.loadViewIfNeeded(); host.view.frame = CGRect(x: 0, y: 0, width: width, height: 600)
                let panel = WorkspacePanel(title: "Extrude", onClose: {})
                let form = ModellingInspector(state: model)
                panel.frame = host.view.bounds; host.view.addSubview(panel)
                panel.setFooter(form.footer)
                let scroll = UIScrollView(); panel.content.addSubview(scroll); scroll.addSubview(form)
                form.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    form.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
                    form.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
                    form.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
                    form.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
                    form.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
                ])
                host.view.layoutIfNeeded(); scroll.frame = panel.content.bounds
                panel.setNeedsLayout(); panel.layoutIfNeeded(); form.footer.layoutIfNeeded()
                for id in ["workspace-model-cancel", "workspace-model-apply"] {
                    guard let action = find(id, in: panel) else { assemblyCheckFail("large-text action missing"); return false }
                    let frame = action.convert(action.bounds, to: panel)
                    guard panel.bounds.contains(frame), frame.width >= 44, frame.height >= 44 else {
                        assemblyCheckFail("large-text footer clipped at width \(width): \(frame)"); return false
                    }
                }
            }
            assemblyCheckWrite("PASS synthetic UIKit inspector layouts at widths 320/380 and accessibility XXXL; actions retained")
            return true
        }
        func legacy() {
            assemblyCheckCancelled = { [weak self] _ in
                guard let self else { return }
                self.compactInspector = false
                self.assemblyCheckBegin("solid.extrude", params: fixture) { _ in
                    guard let form = self.modellingInspector, !form.compact, form.footer.isDescendant(of: self.inspectorScroll) else {
                        self.assemblyCheckFail("previous inspector preference"); return
                    }
                    self.view.layoutIfNeeded(); capture("legacy")
                    self.assemblyCheckWrite("PASS previous inspector: scrolling footer and original field order retained")
                    self.assemblyCheckCancelled = { _ in
                        self.compactInspector = savedCompact; self.compactToolControls = savedControls; self.appearance = savedAppearance; self.applyAppearance()
                        self.assemblyCheckWrite("PASS complete; no library project changed; hardware Pencil/VoiceOver unverified")
                        self.assemblyCheckRunning = false; self.assemblyCheckTicket &+= 1
                        self.assemblyCheckSignal?.cancel(); self.assemblyCheckSignal = nil
                    }
                    self.cancelModelling()
                }
            }
            cancelModelling()
        }
        compactInspector = true; appearance = 2; applyAppearance()
        let commands: [(String, [String: Any])] = [
            ("file.new", ["name": "Compact inspector runtime"]),
            ("solid.box", ["length": 40, "width": 30, "height": 20, "body_name": "Inspector stock"]),
            ("view.isometric", [:]), ("view.fit", [:])
        ]
        assemblyCheckCommands(commands, index: 0) { [weak self] in
            guard let self else { return }
            self.view.layoutIfNeeded()
            let canvasFrame = self.canvas.frame
            self.assemblyCheckBegin("solid.extrude", params: fixture) { _ in
                guard let form = self.modellingInspector,
                      let apply = find("workspace-model-apply", in: self.inspectorPanel) as? UIButton,
                      apply.isEnabled, verifyFooter("initial") else { self.assemblyCheckFail("direct Apply disabled"); return }
                self.view.layoutIfNeeded()
                guard self.canvas.frame == canvasFrame else { self.assemblyCheckFail("opening inspector resized Metal canvas"); return }
                for id in ["workspace-model-field-profile", "workspace-model-field-distance", "workspace-model-inline-operation-0", "workspace-model-inline-operation-3"] {
                    guard let input = find(id, in: self.inspectorPanel), self.inspectorScroll.bounds.contains(input.convert(input.bounds, to: self.inspectorScroll)) else {
                        self.assemblyCheckFail("primary input requires scrolling: \(id)"); return
                    }
                }
                self.assemblyCheckWrite("PASS primary source, distance and boolean choices visible without scrolling; canvas unchanged")
                guard let summary = find("workspace-model-summary-profile", in: form) as? UILabel, summary.text == "Inspector stock" else {
                    self.assemblyCheckFail("reference summary exposed command JSON or invented a face label"); return
                }
                self.assemblyCheckEvaluate(commit: false) { model in
                    guard apply.isEnabled else { self.assemblyCheckFail("matching preview did not enable Apply"); return }
                    self.assemblyCheckWaitForFrame(model, preview: true, stage: "compact-inspector") {
                        capture("dark")
                        self.appearance = 1; self.applyAppearance(); self.view.layoutIfNeeded(); capture("light")
                        for id in ["workspace-model-cancel", "workspace-model-apply"] {
                            guard let button = find(id, in: self.inspectorPanel) as? UIButton, button.configuration?.image == nil else {
                                self.assemblyCheckFail("appearance refresh restored footer artwork/wrapping"); return
                            }
                        }
                        self.appearance = 2; self.applyAppearance()
                        guard let distance = find("workspace-model-field-distance", in: form) as? UITextField else { self.assemblyCheckFail("distance field"); return }
                        distance.text = "5 mm +"; distance.sendActions(for: .editingChanged)
                        guard apply.isEnabled, form.params["distance"] == .string("5 mm +") else { self.assemblyCheckFail("edited raw expression blocked direct Apply"); return }
                        form.beginContextRefresh()
                        guard !apply.isEnabled else { self.assemblyCheckFail("reference refresh reused preview"); return }
                        form.contextRefreshDiscarded()
                        self.assemblyCheckWrite("PASS raw edit/reference refresh invalidate Apply")
                        let popupPreference = NativeEnvironment.current.preferences?.object(forKey: NumericEntryPreference.key)
                        NativeEnvironment.current.preferences?.set(false, forKey: NumericEntryPreference.key)
                        let focused = distance.becomeFirstResponder()
                        NativeEnvironment.current.preferences?.set(popupPreference, forKey: NumericEntryPreference.key)
                        guard focused else { self.assemblyCheckFail("distance did not accept keyboard focus"); return }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            guard form.textEntryActive, let keyboard = self.keyboardTop else {
                                self.assemblyCheckFail("keyboard focus or frame notification missing"); return
                            }
                            self.assemblyCheckWrite("PASS actual field focus; observed keyboard boundary y=\(keyboard)")
                            guard verifyFooter("keyboard") else { return }
                            capture("keyboard"); form.endEditing(true)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                form.editExpression("distance", expression: "5 mm")
                                guard let subtract = find("workspace-model-inline-operation-3", in: form) as? UIButton else {
                                    self.assemblyCheckFail("Subtract button missing"); return
                                }
                                self.assemblyCheckEvaluated = { result, commit in
                                    guard !commit, case .success(let next) = result, next.valid == true,
                                          next.params?["operation"] == .string("cut"), apply.isEnabled else {
                                        self.assemblyCheckFail("operation change did not validate the current Subtract draft"); return
                                    }
                                    self.assemblyCheckWaitForFrame(next, preview: true, stage: "compact-inspector-subtract") {
                                        capture("subtract")
                                        self.assemblyCheckWrite("PASS real Subtract action previews with engine-owned direction and explicit override")
                                        guard largeTextLayouts(next) else { return }
                                        legacy()
                                    }
                                }
                                subtract.sendActions(for: .touchUpInside)
                                guard form.params["_auto_subtract"] == .bool(false) else {
                                    self.assemblyCheckFail("operation change reused validation or dropped explicit override"); return
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func checkFaceExtrusionOnDevice() {
        let commands: [(String, [String: Any])] = [
            ("file.new", ["name": "Face extrusion inline runtime"]),
            ("solid.box", ["length": 40, "width": 30, "height": 20, "body_name": "Inline stock"]),
            ("view.isometric", [:]), ("view.fit", [:])
        ]
        assemblyCheckCommands(commands, index: 0) { [weak self] in
            self?.assemblyCheckBegin("solid.extrude", params: ["profile": ["faces": [[10, 10, 20]], "face_body": "Inline stock"], "distance": "5 mm"]) { [weak self] _ in
                self?.assemblyCheckEvaluate(commit: false) { [weak self] model in
                    self?.assemblyCheckWaitForFrame(model, preview: true, stage: "face-inline-new") { [weak self] in self?.checkFaceSubtractButton() }
                }
            }
        }
    }

    func checkFaceSubtractButton() {
        func button(in view: UIView) -> UIButton? {
            if view.accessibilityIdentifier == "workspace-model-inline-operation-3" { return view as? UIButton }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        guard let form = modellingInspector, let subtract = button(in: form), subtract.menu == nil, subtract.isEnabled else {
            assemblyCheckFail("Subtract is not an inline button"); return
        }
        assemblyCheckEvaluated = { [weak self] result, commit in
            guard let self else { return }
            guard case .success(let model) = result, !commit, model.valid == true,
                  model.params?["operation"] == .string("cut"), model.params?["direction"] == .string("negative") else {
                self.assemblyCheckFail("Tapping Subtract did not automatically preview an inward cut"); return
            }
            self.assemblyCheckWrite("PASS inline Subtract button automatically previewed a negative 5 mm cut")
            self.assemblyCheckWaitForFrame(model, preview: true, stage: "face-inline-subtract") { [weak self] in
                guard let self else { return }
                self.inspectorOpen = false; self.relayoutPanels(); self.editModelValue()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, let editor = self.modelValueEditor, button(in: editor.view) != nil else {
                        self?.assemblyCheckFail("On-model distance editor has no inline Subtract button"); return
                    }
                    self.assemblyCheckWaitForFrame(model, preview: true, stage: "face-inline-distance-editor") { [weak self, weak editor] in
                        guard let self, let editor else { self?.assemblyCheckFail("Inline editor closed before Apply"); return }
                        self.assemblyCheckEvaluated = { [weak self] result, commit in
                            guard let self else { return }
                            guard case .success(let model) = result, commit else { self.assemblyCheckFail("Inline Subtract Apply failed"); return }
                            guard model.workspace.rows.allSatisfy({ $0.kind != "sketch" }),
                                  model.workspace.modelling?.timeline.count == 2 else {
                                self.assemblyCheckFail("Face extrusion exposed a generated sketch in the browser or timeline"); return
                            }
                            self.receive(model.workspace); self.inspectorOpen = false; self.browserOpen = true; self.relayoutPanels()
                            self.assemblyCheckWaitForFrame(model, preview: false, stage: "face-inline-committed") { [weak self] in
                                guard let self else { return }
                                do {
                                    let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                                    let image = UIGraphicsImageRenderer(bounds: self.view.bounds).image { _ in
                                        self.view.drawHierarchy(in: self.view.bounds, afterScreenUpdates: true)
                                    }
                                    guard let data = image.pngData() else { self.assemblyCheckFail("Cannot encode face extrusion capture"); return }
                                    try data.write(to: directory.appendingPathComponent("face-extrusion-committed.png"), options: .atomic)
                                } catch { self.assemblyCheckFail("Face extrusion capture: \(error)"); return }
                                self.assemblyCheckWrite("PASS inline face Subtract Apply; only Box and Extrude in native workspace; capture face-extrusion-committed.png")
                                self.assemblyCheckRunning = false; self.assemblyCheckTicket &+= 1
                                self.assemblyCheckSignal?.cancel(); self.assemblyCheckSignal = nil
                            }
                        }
                        editor.editor.onApply?(editor.editor.field.text ?? "")
                    }
                }
            }
        }
        subtract.sendActions(for: .touchUpInside)
    }

    func assemblyCheckWrite(_ message: String) {
        let line = "SolidCraft Step 8 assembly check \(message)"
        NSLog("%@", line)
        guard let url = assemblyCheckLog, let bytes = (line + "\n").data(using: .utf8) else { return }
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.seekToEnd(); try file.write(contentsOf: bytes)
        } catch { NSLog("SolidCraft Step 8 evidence log error: %@", String(describing: error)) }
    }

    func assemblyCheckArmWatchdog() {
        assemblyCheckTicket &+= 1
        let ticket = assemblyCheckTicket
        // A failure deadline, never a sequencing delay. CAD callbacks and exact
        // presented-frame revisions advance every stage. Pauses disable it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.assemblyCheckRunning, self.assemblyCheckTicket == ticket,
                  self.assemblyCheckContinue == nil else { return }
            self.assemblyCheckFail("Timed out waiting for a native callback or matching presented frame")
        }
    }

    func assemblyCheckFail(_ message: String) {
        assemblyCheckWrite("FAIL \(message)")
        assemblyCheckRunning = false; assemblyCheckTicket &+= 1
        assemblyCheckWorkspace = nil; assemblyCheckBegan = nil; assemblyCheckEvaluated = nil
        assemblyCheckCancelled = nil; assemblyCheckFrame = nil; assemblyCheckContinue = nil
        assemblyCheckSignal?.cancel(); assemblyCheckSignal = nil
        showFailure(BridgeError(code: "assembly_check", message: message))
    }

    func assemblyCheckCommands(_ commands: [(String, [String: Any])], index: Int, next: @escaping () -> Void) {
        guard assemblyCheckRunning else { return }
        guard index < commands.count else { next(); return }
        let (command, params) = commands[index]
        assemblyCheckCommand(command, params: params) { [weak self] in self?.assemblyCheckCommands(commands, index: index + 1, next: next) }
    }

    func assemblyCheckCommand(_ command: String, params: [String: Any] = [:], next: @escaping () -> Void) {
        guard assemblyCheckRunning else { return }
        assemblyCheckArmWatchdog()
        // command() refreshes the authoritative workspace. Wait for that report
        // as well as command completion before beginning the next UI operation.
        var completed = false
        assemblyCheckWorkspace = { [weak self] _ in
            guard let self, completed, self.assemblyCheckRunning else { return }
            self.assemblyCheckWorkspace = nil; self.assemblyCheckWrite("PASS command \(command)"); next()
        }
        session.command(command, params: params) { [weak self] result in
            guard let self, self.assemblyCheckRunning else { return }
            switch result {
            case .failure(let error): self.assemblyCheckFail("\(command): \(error)")
            case .success: completed = true
            }
        }
    }

    func assemblyCheckBegin(_ operation: String, params: [String: Any], next: @escaping (ModellingState) -> Void) {
        guard assemblyCheckRunning else { return }
        assemblyCheckArmWatchdog()
        do {
            let data = try JSONSerialization.data(withJSONObject: params)
            let typed = try JSONDecoder().decode([String: PresentationJSON].self, from: data)
            assemblyCheckBegan = { [weak self] result in
                guard let self, self.assemblyCheckRunning else { return }
                switch result {
                case .failure(let error): self.assemblyCheckFail("begin \(operation): \(error)")
                case .success(let model):
                    self.receive(model.workspace)
                    guard self.modellingInspector != nil, model.token != nil else { self.assemblyCheckFail("No production modelling form/token for \(operation)"); return }
                    self.assemblyCheckWrite("PASS production form \(operation) token=\(model.token ?? 0)"); next(model)
                }
            }
            beginModelling(operation: operation, initialParams: typed)
        } catch { assemblyCheckFail("Invalid runtime fixture JSON: \(error)") }
    }

    func assemblyCheckEvaluate(commit: Bool, next: @escaping (ModellingState) -> Void) {
        guard assemblyCheckRunning, let form = modellingInspector else { assemblyCheckFail("Missing production form before evaluation"); return }
        assemblyCheckArmWatchdog()
        assemblyCheckEvaluated = { [weak self] result, actualCommit in
            guard let self, self.assemblyCheckRunning else { return }
            guard actualCommit == commit else { self.assemblyCheckFail("Unexpected evaluation callback"); return }
            switch result {
            case .failure(let error): self.assemblyCheckFail("\(commit ? "Apply" : "Preview"): \(error)")
            case .success(let model):
                self.receive(model.workspace)
                if !commit && model.valid != true { self.assemblyCheckFail("Preview was not validated by engine"); return }
                self.assemblyCheckWrite("PASS production \(commit ? "Apply" : "Preview") revision=\(model.workspace.geometry_revision) feedback=\(model.feedback ?? [])")
                next(model)
            }
        }
        // Invoke the same closures used by the native buttons. The form retains
        // expressions and the shared Rust session owns all speculative geometry.
        if commit { form.onApply?(form.params) } else { form.onPreview?(form.params) }
    }

    func assemblyCheckModel(_ operation: String, params: [String: Any], next: @escaping (ModellingState) -> Void) {
        assemblyCheckBegin(operation, params: params) { [weak self] _ in
            self?.assemblyCheckEvaluate(commit: false) { [weak self] _ in self?.assemblyCheckEvaluate(commit: true, next: next) }
        }
    }

    func assemblyCheckWaitForFrame(_ model: ModellingState, preview: Bool, stage: String, next: @escaping () -> Void) {
        assemblyCheckArmWatchdog()
        assemblyCheckFrame = (model.workspace.document_id, model.workspace.geometry_revision, preview, stage, next)
        view.setNeedsLayout(); view.layoutIfNeeded(); updateSurface()
    }

    func assemblyCheckPresented(document: String?, revision: UInt64?, preview: Bool) {
        guard assemblyCheckRunning, let waiting = assemblyCheckFrame,
              document == waiting.document, revision == waiting.revision, preview == waiting.preview else { return }
        assemblyCheckFrame = nil
        assemblyCheckWrite("READY \(waiting.stage) document=\(waiting.document) geometry_revision=\(waiting.revision) preview=\(preview) pixels=\(String(describing: canvas.pixelSize))")
        assemblyCheckWrite("LAYOUT window.frame=\(String(describing: view.window?.frame)) window.bounds=\(String(describing: view.window?.bounds)) window.transform=\(String(describing: view.window?.transform)) scene=\(String(describing: view.window?.windowScene?.coordinateSpace.bounds)) view.frame=\(view.frame) view.bounds=\(view.bounds) workspace=\(workspace.bounds) safeArea=\(view.safeAreaInsets) canvas=\(canvas.frame) scale=\(canvas.contentScaleFactor) nativeScale=\(String(describing: view.window?.screen.nativeScale)) orientation=\(String(describing: view.window?.windowScene?.interfaceOrientation))")
        if ProcessInfo.processInfo.arguments.contains("--assembly-check-pause") {
            assemblyCheckTicket &+= 1; assemblyCheckContinue = waiting.next
            assemblyCheckWrite("PAUSED \(waiting.stage); capture genuine device framebuffer, then send SIGUSR1 to pid \(ProcessInfo.processInfo.processIdentifier)")
        } else { waiting.next() }
    }

    func assemblyCheckAssertValue(_ model: ModellingState, expected: Double, units: String, moved: Bool? = nil) -> Bool {
        guard case .object(let reply) = model.reply, case .array(let values) = reply["values"],
              let first = values.first, case .object(let value) = first,
              let actual = value["value"]?.value as? NSNumber, value["unit"] == .string(units),
              abs(actual.doubleValue - expected) < 1e-8,
              moved == nil || reply["moved"] == .bool(moved ?? false) else {
            assemblyCheckFail("Native drive value/moved mismatch; expected \(expected) \(units), reply=\(String(describing: model.reply))"); return false
        }
        assemblyCheckWrite("PASS native actual=\(actual) \(units) expected=\(expected) moved=\(String(describing: reply["moved"])) limits=\(String(describing: value["limits"]))")
        return true
    }

    func assemblyCheckStep(_ step: Int) {
        guard assemblyCheckRunning else { return }
        assemblyCheckArmWatchdog()
        let advance: () -> Void = { [weak self] in self?.assemblyCheckStep(step + 1) }
        switch step {
        case 0:
            guard let rows = state?.rows,
                  let frame = rows.first(where: { $0.kind == "occurrence" && $0.label == "Runtime frame:1" })?.assembly?.path,
                  let arm = rows.first(where: { $0.kind == "occurrence" && $0.label == "Runtime arm:1" })?.assembly?.path,
                  let slide = rows.first(where: { $0.kind == "occurrence" && $0.label == "Runtime slider:1" })?.assembly?.path,
                  frame.count == 1, arm.count == 1, slide.count == 1,
                  let frameID = frame.first, let armID = arm.first, let slideID = slide.first else { assemblyCheckFail("Missing exact fixture occurrence paths"); return }
            assemblyCheckFrameID = frameID; assemblyCheckArmID = armID; assemblyCheckSlideID = slideID
            assemblyCheckWrite("PASS exact native paths frame=\(frame) arm=\(arm) slider=\(slide)")
            assemblyCheckCommand("select.entity", params: ["entity": ["type": "occurrence", "path": arm], "additive": false], next: advance)
        case 1, 2:
            let slider = step == 2
            let axis = slider ? [1, 0, 0] : [0, 0, 1]
            var params: [String: Any] = [
                "type": slider ? "slider" : "revolute", "name": slider ? "Runtime slide" : "Runtime hinge", "flip": true,
                "a_mode": "frame", "a_placement": ["occurrence": assemblyCheckFrameID, "path": [assemblyCheckFrameID]],
                "b_mode": "frame", "b_placement": ["occurrence": slider ? assemblyCheckSlideID : assemblyCheckArmID, "path": [slider ? assemblyCheckSlideID : assemblyCheckArmID]],
                "a_point_x": "0 mm", "a_point_y": slider ? "-30 mm" : "0 mm", "a_point_z": "0 mm", "a_z": axis,
                "b_point_x": "0 mm", "b_point_y": slider ? "-30 mm" : "0 mm", "b_point_z": "0 mm", "b_z": axis
            ]
            if slider { params["limits_enabled"] = true; params["lo_0"] = "0 mm"; params["hi_0"] = "50 mm" }
            assemblyCheckModel("joint.create", params: params) { [weak self] model in
                guard let self, case .object(let reply) = model.reply, let number = reply["joint"]?.value as? NSNumber else { self?.assemblyCheckFail("Created joint has no native identity"); return }
                if slider { self.assemblyCheckSliderID = number.uint64Value } else { self.assemblyCheckHingeID = number.uint64Value }
                self.assemblyCheckWrite("PASS created native joint id=\(number) type=\(slider ? "slider" : "revolute")"); advance()
            }
        case 3:
            session.command("view.top") { [weak self] result in
                switch result { case .failure(let error): self?.assemblyCheckFail(error.description)
                case .success: self?.session.command("view.fit") { result in
                    switch result { case .failure(let error): self?.assemblyCheckFail(error.description); case .success: advance() }
                } }
            }
        case 4:
            // Joint creation can clear native selection. Select the exact path
            // at this interaction boundary, as an ordinary browser row does.
            assemblyCheckCommand("select.entity", params: ["entity": ["type": "occurrence", "path": [assemblyCheckArmID]], "additive": false]) { [weak self] in
                guard let self else { return }
                self.assemblyCheckBegin("joint.drive", params: ["joint": self.assemblyCheckHingeID, "value": "90 deg"]) { [weak self] model in
                    guard let self, model.workspace.selection.contains(where: { $0.type == "occurrence" && $0.path == [self.assemblyCheckArmID] }) else { self?.assemblyCheckFail("Exact occurrence selection was lost"); return }
                    self.assemblyCheckEvaluate(commit: false) { [weak self] preview in
                        guard let self, self.assemblyCheckAssertValue(preview, expected: 90, units: "deg", moved: true) else { return }
                        self.assemblyCheckWaitForFrame(preview, preview: true, stage: "hinge-preview-90", next: advance)
                    }
                }
            }
        case 5:
            assemblyCheckCancelled = { [weak self] result in
                guard let self else { return }
                switch result {
                case .failure(let error): self.assemblyCheckFail("Cancel: \(error)")
                case .success(let model):
                    self.receive(model.workspace)
                    self.assemblyCheckBegin("joint.drive", params: ["joint": self.assemblyCheckHingeID]) { [weak self] inspected in
                        guard let self, let value = inspected.fields?.first(where: { $0.key == "value" })?.value, abs(value) < 1e-8 else { self?.assemblyCheckFail("Cancel changed the authoritative hinge value"); return }
                        self.assemblyCheckWrite("PASS production Cancel restored authoritative hinge value=\(value) deg")
                        self.assemblyCheckCancelled = { [weak self] result in
                            guard let self else { return }
                            switch result {
                            case .failure(let error): self.assemblyCheckFail(error.description)
                            case .success(let cancelled):
                                self.receive(cancelled.workspace)
                                self.assemblyCheckWaitForFrame(cancelled, preview: false, stage: "hinge-cancelled-zero", next: advance)
                            }
                        }
                        self.modellingInspector?.onCancel?()
                    }
                }
            }
            modellingInspector?.onCancel?()
        case 6, 7:
            let angle = step == 6 ? 90.0 : 30.0
            assemblyCheckModel("joint.drive", params: ["joint": assemblyCheckHingeID, "value": "\(angle) deg"]) { [weak self] model in
                guard let self, self.assemblyCheckAssertValue(model, expected: angle, units: "deg", moved: true) else { return }
                self.assemblyCheckWaitForFrame(model, preview: false, stage: "hinge-committed-\(Int(angle))", next: advance)
            }
        case 8:
            assemblyCheckCommand("edit.undo") { [weak self] in
                guard let self else { return }
                self.assemblyCheckBegin("joint.drive", params: ["joint": self.assemblyCheckHingeID]) { [weak self] model in
                    guard let self, let value = model.fields?.first(where: { $0.key == "value" })?.value, abs(value - 90) < 1e-8 else { self?.assemblyCheckFail("Undo did not restore authoritative hinge90"); return }
                    self.assemblyCheckWrite("PASS Undo restored authoritative hinge=\(value) deg")
                    self.assemblyCheckCancelled = { [weak self] result in
                        switch result { case .failure(let error): self?.assemblyCheckFail(error.description); case .success: advance() }
                    }
                    self.modellingInspector?.onCancel?()
                }
            }
        case 9: assemblyCheckCommand("edit.redo", next: advance)
        case 10:
            assemblyCheckBegin("joint.drive", params: ["joint": assemblyCheckHingeID]) { [weak self] model in
                guard let self, let field = model.fields?.first(where: { $0.key == "value" }), field.units == "deg", let value = field.value, abs(value - 30) < 1e-8 else { self?.assemblyCheckFail("Undo/redo did not restore hinge30 in production inspector"); return }
                self.assemblyCheckWrite("PASS undo/redo restored native hinge identity=\(self.assemblyCheckHingeID) value=\(value) deg")
                self.assemblyCheckCancelled = { [weak self] result in
                    switch result { case .failure(let error): self?.assemblyCheckFail(error.description); case .success: advance() }
                }
                self.modellingInspector?.onCancel?()
            }
        case 11:
            assemblyCheckModel("joint.drive", params: ["joint": assemblyCheckSliderID, "value": "75 mm"]) { [weak self] model in
                guard let self, self.assemblyCheckAssertValue(model, expected: 50, units: "mm", moved: true) else { return }
                self.assemblyCheckWaitForFrame(model, preview: false, stage: "slider-request75-actual50", next: advance)
            }
        case 12:
            guard let file = assemblyCheckFile else { assemblyCheckFail("Missing dedicated native file path"); return }
            assemblyCheckWrite("NATIVE_FILE \(file.path)")
            assemblyCheckCommand("file.save_as", params: ["path": file.path], next: advance)
        case 13:
            assemblyCheckModel("joint.drive", params: ["joint": assemblyCheckSliderID, "value": "20 mm"]) { [weak self] model in
                guard let self, self.assemblyCheckAssertValue(model, expected: 20, units: "mm", moved: true) else { return }; advance()
            }
        case 14:
            guard let file = assemblyCheckFile else { assemblyCheckFail("Missing dedicated native file path"); return }
            assemblyCheckCommand("doc.open", params: ["path": file.path], next: advance)
        case 15:
            assemblyCheckBegin("joint.drive", params: ["joint": assemblyCheckSliderID]) { [weak self] model in
                guard let self, let field = model.fields?.first(where: { $0.key == "value" }), field.units == "mm", let value = field.value, abs(value - 50) < 1e-8,
                      model.workspace.rows.filter({ $0.kind == "joint" }).count == 2,
                      model.workspace.rows.contains(where: { $0.assembly?.joint == self.assemblyCheckHingeID }),
                      model.workspace.rows.contains(where: { $0.assembly?.joint == self.assemblyCheckSliderID }),
                      model.workspace.rows.contains(where: { $0.assembly?.path == [self.assemblyCheckArmID] }) else { self?.assemblyCheckFail("Native reopen lost joint values, IDs or occurrence paths"); return }
                self.assemblyCheckWrite("PASS native file.save_as/doc.open restored slider50 after mutation20; hinge=\(self.assemblyCheckHingeID) slider=\(self.assemblyCheckSliderID)")
                self.assemblyCheckCancelled = { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .failure(let error): self.assemblyCheckFail(error.description)
                    case .success(let model):
                        self.receive(model.workspace); self.inspectorOpen = false; self.browserOpen = true; self.relayoutPanels()
                        self.assemblyCheckWaitForFrame(model, preview: false, stage: "reopened-history-final", next: advance)
                    }
                }
                self.modellingInspector?.onCancel?()
            }
        case 16 where ProcessInfo.processInfo.arguments.contains("--assembly-pencil-check"):
            assemblyCheckBegin("joint.drive", params: ["joint": assemblyCheckHingeID, "value": "30 deg"]) { [weak self] _ in
                self?.assemblyCheckEvaluate(commit: false) { [weak self] model in
                    guard let self, self.assemblyCheckAssertValue(model, expected: 30, units: "deg", moved: false) else { return }
                    self.inspectorOpen = false; self.browserOpen = false; self.relayoutPanels()
                    self.assemblyCheckWrite("HUMAN PENCIL READY: production hinge drive preview only; drag the ring, then open Properties to Apply or Cancel")
                    self.assemblyCheckWaitForFrame(model, preview: true, stage: "pencil-ready", next: advance)
                }
            }
        default:
            assemblyCheckWrite("PASS COMPLETE production forms, actual engine previews, cancel, Apply, limits, undo/redo, native persistence and matching Metal frames; physical hand input remains separate")
            assemblyCheckRunning = false; assemblyCheckTicket &+= 1
            assemblyCheckSignal?.cancel(); assemblyCheckSignal = nil
        }
    }
}
#endif

enum SketchText {
    static func text(_ key: String) -> String { NativeText.value("ui.ipados.sketch." + key) }
}

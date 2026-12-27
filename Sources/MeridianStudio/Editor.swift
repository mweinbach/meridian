#if os(macOS)
import AppKit
import Meridian
import SwiftUI

enum Selection: Hashable {
    case world, entity(String), light(Int)
}

enum PhysicsMonitor: String, CaseIterable {
    case mix = "Mix", water = "Water", receiver = "Surface", shore = "Shore"
}

enum Tool: String, CaseIterable {
    case select = "Select", move = "Move", rotate = "Rotate", scale = "Scale"
    case sculpt = "Sculpt"

    var icon: String {
        switch self {
        case .select: "cursorarrow"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: "rotate.3d"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .sculpt: "mountain.2.fill"
        }
    }
}

enum StudioError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

/// Game stays on the main thread. Editing never steps the simulation. Play borrows the
/// existing asset library and restores the whole pre-play scene, including its clock.
@MainActor final class Editor: ObservableObject {
    /// The pre-edit image of the current edit or gesture. It is diffed into a compact
    /// history record when the gesture ends and is never itself retained.
    struct Baseline {
        let image: Checkpoint
        let entities: [String: Entity]
    }

    private(set) var history = History()
    /// Still geometry for element snapping, gathered once per transform.
    var snapCache: SnapScene?
    var pending: Baseline?
    private(set) var beforePlay: Checkpoint?
    private(set) var physicsOrigin: (game: Game, mode: ViewMode)?
    private var previousImpact: ContactSoundEvent?
    private var previousLoad: (tick: Int, load: LiquidResonance)?
    @Published var soloSelected = false
    @Published var physicsMonitor: PhysicsMonitor = .mix
    var monitoredSource: String? { testingPhysics && soloSelected ? entity?.id : nil }
    var monitoredShore: Set<String>? {
        guard testingPhysics, physicsMonitor == .shore else { return nil }
        if let monitoredSource { return [monitoredSource] }
        return Set(game.oceanMembers)
    }
    private(set) var sequenceClock: SequenceSimulation?
    private(set) var sequenceSeek: Task<Void,Never>?
    /// Nil while idle. During a seek, Play/Pause selects how to continue.
    @Published private(set) var resumeAfterSeek: Bool?
    var token = UUID()
    private var savedToken: UUID
    var recovery: SceneRecovery?
    private(set) var game: Game
    let audioEnabled: Bool
    private(set) var document: URL?
    private(set) var documentBytes: Data?
    private(set) var root: URL
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    weak var viewport: StageView?
    weak var window: NSWindow?
    /// Every selected element. `selection` is the active one and is always a member.
    @Published var picked = Set<Selection>() { didSet { invalidate() } }
    /// Session-only. Locked objects cannot be picked in the viewport or transformed.
    @Published var locked = Set<String>() { didSet { invalidate() } }
    @Published var pivot: PivotMode = .median { didSet { invalidate() } }
    @Published var orientation: TransformOrientation = .world { didSet { invalidate() } }
    @Published var snapping = SnapSettings() { didSet { invalidate() } }
    @Published var cursor3D = D3.zero { didSet { invalidate() } }
    @Published var transform: TransformSession? { didSet { invalidate() } }
    /// How the selected object is shaded while modeling. Kept with the workspace, never in the scene.
    @Published var modelingView = ModelingView() { didSet { if modelingView != oldValue { modelingViewChanged() } } }
    private var lastViewportRender = ViewportRenderSettings()
    /// Session-only viewport rendering mode and path-trace settings. Never saved in the scene.
    @Published var viewportRender = ViewportRenderSettings() {
        didSet {
            let clamped = viewportRender.clamped()
            if viewportRender != clamped { viewportRender = clamped; return }
            if viewportRender != lastViewportRender {
                let previous = lastViewportRender
                lastViewportRender = viewportRender
                viewportRenderChanged(from: previous)
            }
        }
    }
    /// Progressive path-trace progress, observed only by the compact readout pill.
    let pathTraceStatus = ViewportPathTraceStatus()
    /// Polygon edit mode for the selected object's shape. Never part of the saved scene.
    @Published var meshEdit: MeshEdit? {
        didSet {
            if meshEdit != nil && boneEdit != nil { leaveBoneEdit() }
            if meshEdit == nil, let draft = shapeKeyDraft, oldValue?.entity == draft.draftEntity { cancelShapeKeyFromMeshEditCage() }
            invalidate()
        }
    }
    @Published var physicsTools = PhysicsTools() { didSet { invalidate() } }
    @Published var snapIndicator: SnapHit? { didSet { viewport?.refreshGuides() } }
    @Published var selection: Selection = .world {
        didSet {
            if oldValue != selection {
                destination = nil
                pickingDestination = false
                basinProbe = V2(0.25, 0.5)
                soloSelected = false
                previousImpact = nil
                previousLoad = nil
            }
            invalidate()
        }
    }
    @Published var pickingDestination = false { didSet { viewport?.refreshGuides() } }
    @Published var agentGuides = false { didSet { viewport?.refreshGuides() } }
    @Published var destination: D3? { didSet { viewport?.refreshGuides() } }
    @Published var basinProbe = V2(0.25, 0.5) { didSet { viewport?.refreshGuides() } }
    @Published var tool: Tool = .move { didSet { invalidate() } }
    @Published var brush = TerrainBrush() { didSet { viewport?.refreshGuides() } }
    @Published var gradeDraft = GradeDraft() {
        didSet { if tool == .sculpt && brush.action == .path { viewport?.refreshGuides() } }
    }
    private var stroke: TerrainStroke?
    @Published var impactRadius = 1.12
    @Published var impactEnergy: Float = 2.5
    @Published var showingMission = false {
        didSet {
            if showingMission && tool == .sculpt { tool = .move }
            invalidate()
        }
    }
    @Published var missionStep = 0 { didSet { invalidate() } }
    @Published var showingDirector = false
    @Published var showingDrivers = false
    @Published var showingCompositor = false
    @Published var gradeScope: GradeScope = .scene
    @Published var showingHistory = false
    /// Non-nil when older sculpt undo steps were dropped to stay under the sculpt undo budget.
    @Published var historyNotice: String?
    @Published var showingMaterials = false
    /// Material swatches and USD transfers; see MaterialStudio.swift.
    let materialStudio = MaterialStudio()
    /// Cached background thumbnails for the bottom-dock Asset Browser.
    let assetBrowserThumbnails = AssetBrowserThumbnails()
    /// Floating visual node editor for `TextureGraph` assets; see TextureGraphEditorPanel.swift.
    let textureGraphWindow = TextureGraphWindow()
    let geometryGraphWindow = GeometryGraphWindow()
    @Published var sequenceName = "" { didSet { invalidate() } }
    @Published var sequenceTick = 0 { didSet { invalidate() } }
    @Published var showingTimeline = false { didSet { invalidate() } }
    @Published var showingAssetBrowser = false
    @Published var assetBrowserHeight: Double = 240
    /// Session-only Studio UX state (never saved with the scene).
    @Published var showingCommandPalette = false
    var recentCommandIDs: [String] = []
    @Published var activeWorkspacePreset: WorkspacePreset = .layout
    @Published var showingOutliner = true
    @Published var showingInspector = true
    @Published var quadView: Bool = false { didSet { invalidate() } }
    @Published var activeQuadPane: QuadViewPane = .perspective { didSet { invalidate() } }
    var quadViewState = QuadViewState()
    /// Session-only soloed collection name. Never saved in the scene.
    @Published var soloCollection: String? { didSet { invalidate() } }
    @Published var collapsedCollections = Set<String>()
    @Published var showingMoveToCollection = false
    /// Brief non-blocking notice shown in the bottom status bar.
    @Published var statusNotice: String?
    var statusNoticeTask: Task<Void, Never>?
    @Published var showingRenders = false
    @Published var renderDraft: RenderDraft?
    @Published var timeline = TimelineState() { didSet { invalidate() } }
    /// Session-only viewport motion-path and onion-skin display toggles. Never saved.
    @Published var motionPath = MotionPathSettings() { didSet { viewport?.refreshGuides(); invalidate() } }
    /// Cached sampled motion path and onion-skin frames, invalidated by revision/tick/selection/settings.
    var motionPathCache: MotionPathCache?
    /// The scene posed at the playhead for the viewport, rebuilt after each committed edit.
    var stage: PoseStage?
    /// Bone posing on a rigged object; see PoseMode.swift.
    @Published var poseMode: PoseMode? {
        didSet {
            if poseMode != nil && boneEdit != nil { leaveBoneEdit() }
            invalidate()
        }
    }
    /// Rest-pose skeleton editing on a bound object; see BoneEditMode.swift.
    @Published var boneEdit: BoneEditMode? { didSet { viewport?.refreshGuides(); invalidate() } }
    /// Weight painting on a bound object; see WeightPaint.swift.
    @Published var weightPaint: WeightPaint? {
        didSet {
            if weightPaint != nil && boneEdit != nil { leaveBoneEdit() }
            if weightPaint == nil, let bench = weightBench { bench.clearPresented(); weightBench = nil }
            viewport?.refreshGuides()
            invalidate()
        }
    }
    /// Off-state weight paint workspace holding the `WeightPaintSession` and `LiveMesh`.
    var weightBench: WeightPaintBench?
    /// Active mesh-edit cage draft when creating a new shape key from a bound object.
    @Published var shapeKeyDraft: ShapeKeyDraft?
    /// Soloed/pinned shape key per entity ID, for previewing one key at a time.
    @Published var soloShapeKeys: [String: ShapeKeySolo] = [:]
    /// Sculpt mode on one object and the surface it shows; see SculptMode.swift and SculptBench.swift.
    @Published var sculptMode: SculptMode? {
        didSet {
            if sculptMode != nil && boneEdit != nil { leaveBoneEdit() }
            viewport?.refreshGuides()
        }
    }
    var sculptBench: SculptBench?
    /// Curve edit mode on a curve, text or loft shape; see CurveEditMode.swift.
    @Published var curveEdit: CurveEditing? {
        didSet {
            if curveEdit != nil && boneEdit != nil { leaveBoneEdit() }
            viewport?.refreshGuides()
        }
    }
    /// Surface painting on one object, and the documents it has open; see PaintMode.swift.
    @Published var paintMode: PaintMode? {
        didSet {
            if paintMode != nil && boneEdit != nil { leaveBoneEdit() }
            invalidate()
        }
    }
    let paintBook = PaintBook()
    /// Hair grooming on one groom entity; see GroomMode.swift.
    @Published var groomMode: GroomMode? {
        didSet {
            if groomMode != nil && boneEdit != nil { leaveBoneEdit() }
            invalidate()
        }
    }
    var groomBench: GroomBench?
    /// The Bake panel for one low object; see DetailBakeSession.swift.
    @Published var detailBake: DetailBakeSession? { didSet { viewport?.refreshGuides() } }
    var posePreview: PosePreview?
    var retopologyShown: RetopologyStage?
    /// The document and key selection a timeline drag or keyed transform started from.
    var timelineOrigin: (doc: Cutscene, selection: Set<KeyRef>)?
    var keyClipboard: KeyClipboard?
    let renders = RenderQueue()
    let caches = CacheSession()
    @Published var shots = ShotSession() { didSet { invalidate() } }
    let shotCache = ShotCache()
    var opening: CutscenePlayback?
    @Published var exportProgress: Double?
    var exportTask: Task<Void, Never>?
    @Published var loadingScene: String?
    var loadTask: Task<Void, Never>?
    var snap: Bool {
        get { snapping.increments }
        set { snapping.increments = newValue }
    }
    @Published var exposure: Float = 0 { didSet { invalidate() } }
    @Published var renderScale: Float = 1 { didSet { invalidate() } }
    @Published var mode: ViewMode = .thirdPerson {
        didSet {
            if playing {
                if game.viewMode != mode { game.setView(mode) }
                focusViewport()
            }
        }
    }
    @Published var collapsed = Set<String>()
    @Published var stats = ""
    @Published var textureUsage: TextureResidency?
    @Published var worldFrame: WorldFrame?
    @Published var message: String?
    @Published private(set) var sceneName: String
    var testingPhysics: Bool { physicsOrigin != nil }
    var playing: Bool { beforePlay != nil || testingPhysics }
    var dirty: Bool { token != savedToken }
    var canUndo: Bool { !playing && !history.undo.isEmpty }
    var canRedo: Bool { !playing && !history.redo.isEmpty }

    init(url: URL?, audioEnabled: Bool = true) throws {
        self.audioEnabled = audioEnabled
        root = staging
        savedToken = token
        game = Game(terrain: false)
        sceneName = "North Point"
        if let url { try open(url) } else { try newScene(.headland) }
    }

    deinit {
        sequenceSeek?.cancel()
        statusNoticeTask?.cancel()
    }

    var entity: Entity? {
        guard case .entity(let id) = selection else { return nil }
        return game.entities[id]
    }

    var light: PointLight? {
        guard case .light(let index) = selection, game.environment.lights.indices.contains(index) else { return nil }
        return game.environment.lights[index]
    }

    var worldPosition: D3? {
        if let entity { return game.worldEntity(entity.id)?.position }
        return light?.position
    }

    func install(_ next: Game, url: URL?, root: URL, name: String, selection: Selection) {
        cancelSceneLoad()
        cancelSequenceSeek()
        if testingPhysics { stopPhysicsPreview(apply: false) }
        if playing { beforePlay = nil; viewport?.setPlaying(false) }
        finishGesture()
        game = next
        gradeDraft = GradeDraft()
        destination = nil
        pickingDestination = false
        opening = next.playback
        next.stopCutscene()
        showingDirector = false
        showingDrivers = false
        showingCompositor = false
        gradeScope = .scene
        sequenceName = opening?.name ?? next.cutscenes.keys.sorted().first ?? ""
        sequenceTick = opening?.tick ?? 0
        timeline.reset()
        stage = nil
        poseMode = nil
        boneEdit = nil
        weightPaint = nil
        weightBench?.clearPresented()
        weightBench = nil
        shapeKeyDraft = nil
        soloShapeKeys = [:]
        sculptMode = nil
        sculptBench = nil
        curveEdit = nil
        paintMode = nil
        paintBook.clear()
        groomMode = nil
        groomBench = nil
        closeDetailBake()
        posePreview = nil
        if tool == .sculpt { tool = .move }
        if next.viewMode != .fly { mode = next.viewMode }
        else if next.mission != nil { mode = .thirdPerson }
        showingMission = url != nil && next.mission != nil
        missionStep = next.mission?.displayIndex ?? 0
        document = url
        documentBytes = url.flatMap { try? Data(contentsOf: $0) }
        self.root = root
        modelingView = ModelingViewFile.read(in: root) ?? ModelingView()
        if viewportRender.mode == .pathTrace {
            viewport?.resetPathTracer()
            pathTraceStatus.update(completed: 0, target: viewportRender.samples)
        }
        sceneName = name
        history.clear()
        historyNotice = nil
        soloCollection = nil
        collapsedCollections = []
        showingMoveToCollection = false
        showingCommandPalette = false
        quadView = false
        activeQuadPane = .perspective
        quadViewState = QuadViewState()
        statusNoticeTask?.cancel()
        statusNotice = nil
        transform = nil
        meshEdit = nil
        snapIndicator = nil
        savedToken = token
        collapsed = Set(next.entities.values.compactMap(\.parent)).union(next.ragdolls.keys)
        if showingMission, let mission = next.mission { choose(.entity(mission.steps[missionStep].target)) }
        else { choose(selection) }
        changed()
    }

    func didSave(_ url: URL, root: URL) {
        document = url
        documentBytes = try? Data(contentsOf: url)
        self.root = root
        modelingViewChanged()
        sceneName = url.deletingPathExtension().lastPathComponent
        savedToken = token
        changed()
    }

    /// Keep the document's original save guard across a restart.
    func markRecovered(original: Data?) {
        documentBytes = original
        token = UUID()
        changed()
    }

    func invalidate() { viewport?.needsFrame = true }
    func focusViewport() {
        if let viewport { window?.makeFirstResponder(viewport) }
    }

    private func changed() {
        recovery?.changed(self)
        window?.isDocumentEdited = dirty
        window?.title = "\(sceneName) — Meridian Studio"
        objectWillChange.send()
        invalidate()
    }

    func choose(_ target: Selection) {
        if case .entity(let name) = target {
            for id in OutlineTree.ancestors(of: name, in: game) { collapsed.remove(id) }
        }
        picked = target == .world ? [] : [target]
        selection = target
        if tool == .sculpt && target != .world { tool = .move }
        if tool == .scale && entity?.isFluid == true { tool = .move }
        if case .light = target { tool = .move }
    }

    func activate(_ next: Tool) {
        guard !playing else { return }
        if next == .scale && entity?.isFluid == true { return }
        pickingDestination = false
        focusViewport()
        finishGesture()
        if next == .sculpt {
            guard game.terrainEnabled else { return }
            showingMission = false
            choose(.world)
        } else if selectedIDs.isEmpty && light != nil && (next == .scale || next == .rotate) { return }
        tool = next
    }

    func report(_ error: Error) {
        message = DeformableRules.explain(error, in: game)
            ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    var editorState: EditorState {
        EditorState(selection: selection, picked: picked, step: missionStep, token: token, opening: opening)
    }

    func checkpoint() throws -> Checkpoint {
        try Checkpoint(data: game.save(), files: game.meridianAssets, root: root, state: editorState,
                       sculpts: game.sculpts, multires: game.multiresSculpts)
    }

    /// Load a full scene image. The free camera is a view, not document state, so it stays.
    func restore(_ image: Checkpoint, keepingCamera: Bool = true, reloadFiles: Bool = false) throws {
        let camera = game.camera
        // Reuse decoded models and textures. Only crossing an import boundary needs disk I/O.
        Game.keep(sculpts: image.sculpts)
        Game.keep(multires: image.multires)
        if !reloadFiles && image.files == game.meridianAssets { try game.load(image.data) }
        else {
            let unsaved = try unsavedSculpts(of: image)
            defer { if let unsaved { try? FileManager.default.removeItem(at: unsaved) } }
            try game.load(image.data, assetRoot: image.root, overlay: unsaved)
            root = image.root
        }
        // A load can find an equal copy of a sculpt, from its file or from another
        // sculpt with the same surface. Keep this image's own copy: its pages are
        // the ones the sculpt undo steps name.
        for name in image.multires.keys.sorted() where game.sculpt(name) != nil {
            try game.setMultires(image.multires[name]!, named: name)
        }
        for name in image.sculpts.keys.sorted() where image.multires[name] == nil && game.sculpt(name) != nil {
            try game.setSculpt(image.sculpts[name]!, named: name)
        }
        if keepingCamera && camera.isValid { game.camera = camera }
        apply(image.state)
    }

    func apply(_ state: EditorState) {
        token = state.token
        opening = state.opening
        syncSequenceSelection()
        missionStep = state.step
        choose(state.selection)
        picked = state.picked.filter(exists).union(state.selection == .world || !exists(state.selection) ? [] : [state.selection])
        if !exists(selection) { choose(picked.sorted(by: Selection.order).first ?? .world) }
        if let solo = soloCollection, game.collections?.contains(where: { $0.name == solo }) != true {
            soloCollection = nil
        }
        changed()
    }

    func undo() { travel(backwards: true) }
    func redo() { travel(backwards: false) }

    /// Apply the next record, then move it to the opposite stack.
    private func travel(backwards: Bool) {
        guard !playing else { return }
        focusViewport()
        finishGesture()
        guard var record = backwards ? history.popUndo() : history.popRedo() else { return }
        let loops = game.animations
        defer { followLoop(from: loops) }
        do {
            switch record.change {
            case .entities(let deltas, let residual):
                let safety = try game.save()
                do {
                    try game.apply(deltas.map { ($0.id, backwards ? $0.before : $0.after) })
                    guard SceneBytes.residualHash(try game.save()) == residual else {
                        throw StudioError.message("The scene no longer matches “\(record.label)”. Nothing was changed.")
                    }
                } catch {
                    let camera = game.camera
                    try game.load(safety)
                    game.camera = camera
                    throw error
                }
                apply(backwards ? record.before : record.after)
            case .scene(let image):
                let current = try checkpoint()
                try restore(image)
                if backwards { apply(record.before) } else { apply(record.after) }
                record.change = .scene(current)
            case .bake(let image, let files):
                let current = try checkpoint()
                try files.apply(at: image.root, backwards ? .undo : .redo) {
                    try restore(image, reloadFiles: true)
                }
                apply(backwards ? record.before : record.after)
                record.change = .bake(current, files)
            case .paint(let step):
                try travelPaint(step, backwards: backwards)
            case .groom(let step):
                try travelGroom(step, backwards: backwards)
            case .sculpt(let step):
                try travelSculpt(step, backwards: backwards)
                apply(backwards ? record.before : record.after)
            case .shape(let step):
                guard let current = game.shapes[step.key], current == (backwards ? step.after : step.before) else {
                    throw StudioError.message("The scene no longer matches “\(record.label)”. Nothing was changed.")
                }
                try game.modelShape(backwards ? step.before : step.after, as: step.key)
                apply(backwards ? record.before : record.after)
            }
            if backwards { history.pushRedo(record) } else { history.pushUndo(record) }
            recovery?.changed(self)
        } catch {
            if backwards { history.pushUndo(record) } else { history.pushRedo(record) }
            report(error)
        }
    }

    /// Step through the history list to make `count` records the applied prefix.
    func jump(toUndoCount count: Int) {
        while history.undo.count > count, canUndo {
            let before = history.undo.count
            undo()
            if history.undo.count == before { return }
        }
        while history.undo.count < count, canRedo {
            let before = history.undo.count
            redo()
            if history.undo.count == before { return }
        }
    }

    private func pushHistory(_ record: HistoryRecord) {
        let dropped = history.push(record)
        guard dropped > 0 else { return }
        let total = history.droppedSculptSteps
        let limit = ByteCountFormatter.string(fromByteCount: Int64(history.sculptBudget), countStyle: .memory)
        let noun = total == 1 ? "sculpt undo step" : "sculpt undo steps"
        historyNotice = "Dropped \(total) oldest \(noun) to stay under the \(limit) limit"
    }

    /// Keep a step made outside the scene, such as a paint stroke.
    func record(_ step: HistoryRecord) { pushHistory(step); changed() }
    /// Update session-only history metadata such as sculpt checkpoints.
    func updateHistory(_ body: (inout History) -> Void) { body(&history); objectWillChange.send() }

    func beginGesture() {
        guard !playing, pending == nil else { return }
        do { pending = try baseline() } catch { report(error) }
    }

    private func baseline() throws -> Baseline { Baseline(image: try checkpoint(), entities: game.entities) }

    func finishGesture(cancel: Bool = false, label: String? = nil) {
        stroke = nil
        timelineOrigin = nil
        snapIndicator = nil
        guard let old = pending else { return }
        pending = nil
        do {
            if cancel { try revert(to: old) }
            else { try commit(old, label: label) }
        } catch { report(error) }
    }

    /// Return to a baseline in place when only entities changed, otherwise reload it.
    private func revert(to old: Baseline) throws {
        if SceneBytes.residualEqual(old.image.data, try game.save()), old.image.files == game.meridianAssets {
            try game.apply(EntityDelta.diff(old.entities, game.entities).map { ($0.id, $0.before) })
            apply(old.image.state)
        } else { try restore(old.image) }
    }

    /// Record a step made in place outside `edit`, such as a sculpt stroke, as one undo step.
    func record(_ label: String, _ change: HistoryRecord.Change, before: EditorState) {
        token = UUID()
        pushHistory(HistoryRecord(label: label, change: change, before: before, after: editorState, coalesce: nil, time: Date()))
        changed()
    }

    /// Record the difference since `old` as one step. Nothing is recorded for a no-op.
    private func commit(_ old: Baseline, label: String?, coalesce: String? = nil) throws {
        let after = try game.save()
        let deltas = EntityDelta.diff(old.entities, game.entities)
        let local = old.image.files == game.meridianAssets && old.image.root == root
            && SceneBytes.residualEqual(old.image.data, after)
        if local && deltas.isEmpty && opening == old.image.state.opening { return }
        token = UUID()
        let change: HistoryRecord.Change = local ? .entities(deltas, residual: SceneBytes.residualHash(after)) : .scene(old.image)
        pushHistory(HistoryRecord(label: label ?? describe(deltas, local: local), change: change,
                                   before: old.image.state, after: editorState, coalesce: coalesce, time: Date()))
        changed()
    }

    private func describe(_ deltas: [EntityDelta], local: Bool) -> String {
        guard local, let first = deltas.first else { return local ? "Edit scene" : "Edit scene settings" }
        let added = deltas.filter { $0.before == nil }, removed = deltas.filter { $0.after == nil }
        if added.count == deltas.count { return added.count == 1 ? "Add \(first.id)" : "Add \(added.count) objects" }
        if removed.count == deltas.count { return removed.count == 1 ? "Delete \(first.id)" : "Delete \(removed.count) objects" }
        return deltas.count == 1 ? "Edit \(first.id)" : "Edit \(deltas.count) objects"
    }

    func beginStroke() {
        guard tool == .sculpt, game.terrainEnabled, !playing, pending == nil else { return }
        beginGesture()
        if pending != nil { stroke = TerrainStroke(brush: brush) }
    }

    func paint(at point: D3?, shift: Bool) {
        guard var current = stroke else { return }
        do {
            let before = game.terrainEdits.count
            try current.sample(point, shift: shift, apply: game.sculpt)
            stroke = current
            if game.terrainEdits.count != before { changed() }
        } catch {
            // Capacity or validation can fail halfway through an interpolated segment.
            finishGesture(cancel: true)
            report(error)
        }
    }

    func impact(uv: V2, aspect: Float) -> DamageReport? {
        guard pending == nil else { return nil }
        if !playing {
            beginGesture()
            guard pending != nil else { return nil }
        }
        do {
            let hit = try game.impact(uv: uv, aspect: aspect, radius: impactRadius, energy: impactEnergy)
            if !playing {
                if hit.affected.isEmpty { pending = nil }
                else { finishGesture(label: "Impact") }
            }
            return hit
        } catch {
            finishGesture(cancel: true)
            report(error)
            return nil
        }
    }

    /// True when replacing shape `key` affects only that shape's rebuilt geometry and has no
    /// simulation, binding or vibration state that requires a full scene checkpoint to restore.
    private func canUndoShapeInPlace(_ key: String) -> Bool {
        guard game.shapes[key] != nil else { return false }
        let affected = Set([key] + game.shapeDependants(of: key))
        if game.bindings.values.contains(where: { affected.contains($0.shape) }) { return false }
        for entity in game.entities.values {
            if affected.contains(entity.mesh) {
                if entity.solid == true || entity.body != nil || entity.deformable != nil { return false }
                if entity.cloth != nil || entity.hair != nil || entity.garment != nil || entity.vibration != nil { return false }
            }
            if let mesh = entity.vibration?.mesh, affected.contains(mesh) { return false }
            if let source = entity.retarget?.source, affected.contains(source) { return false }
        }
        return true
    }

    private func report(_ error: Error, stripping prefix: String?) {
        guard let prefix else { report(error); return }
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        if text.hasPrefix(prefix) { message = String(text.dropFirst(prefix.count)) }
        else { report(error) }
    }

    /// Replace one shape as one undo step, storing only the before/after recipe when safe so
    /// unchanged large assets are neither serialised nor hashed. Falls back to `edit` otherwise.
    @discardableResult func editShape(_ key: String, to recipe: ShapeRecipe, label: String, stripPrefix: String? = nil) -> Bool {
        guard !playing else { return false }
        guard let before = game.shapes[key], pending == nil, canUndoShapeInPlace(key) else {
            let stamp = token
            edit(label) {
                do { try $0.modelShape(recipe, as: key) }
                catch {
                    if let stripPrefix {
                        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                        if text.hasPrefix(stripPrefix) { throw StudioError.message(String(text.dropFirst(stripPrefix.count))) }
                    }
                    throw error
                }
            }
            return token != stamp && game.shapes[key] != nil
        }
        guard recipe != before else { return false }
        let state = editorState
        do {
            try game.modelShape(recipe, as: key)
            let after = game.shapes[key] ?? recipe
            guard after != before else { return false }
            record(label, .shape(ShapeStep(key: key, before: before, after: after)), before: state)
            return true
        } catch {
            report(error, stripping: stripPrefix)
            return false
        }
    }

    /// Rewrite the newest undo step when it edited `key`, keeping it a single undo step without
    /// serialising the whole scene when recorded as a `.shape` step.
    @discardableResult func amendShape(_ key: String, to recipe: ShapeRecipe, label: String? = nil, stripPrefix: String? = nil) -> Bool {
        guard !playing, pending == nil, var record = history.popUndo() else { return false }
        guard record.after.token == token else { history.pushUndo(record); return false }
        guard case .shape(var step) = record.change, step.key == key, canUndoShapeInPlace(key) else {
            history.pushUndo(record)
            return amend(label: label) {
                do { try $0.modelShape(recipe, as: key) }
                catch {
                    if let stripPrefix {
                        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                        if text.hasPrefix(stripPrefix) { throw StudioError.message(String(text.dropFirst(stripPrefix.count))) }
                    }
                    throw error
                }
            }
        }
        do {
            try game.modelShape(recipe, as: key)
            let after = game.shapes[key] ?? recipe
            step.after = after
            step.footprint = ShapeStep.estimate(key: key, before: step.before, after: after)
            record.change = .shape(step)
            token = UUID()
            record.after = editorState
            record.label = label ?? record.label
            record.time = Date()
            history.push(record)
            changed()
            return true
        } catch {
            history.pushUndo(record)
            report(error, stripping: stripPrefix)
            return false
        }
    }

    /// One undo step. Inside a gesture the change joins the gesture's step.
    /// A `coalesce` key merges repeated edits of the same kind made in quick succession.
    func edit(_ label: String? = nil, coalesce: String? = nil, _ action: (Game) throws -> Void) {
        guard !playing else { return }
        do {
            let old = try pending ?? baseline()
            do { try action(game) }
            catch {
                pending = nil
                try revert(to: old)
                throw error
            }
            if pending == nil { try commit(old, label: label, coalesce: coalesce) }
            else { changed() }
        } catch { report(error) }
    }

    /// Swap in a scene prepared off the main thread, such as an import, as one undo step.
    func adopt(_ next: Game, label: String) {
        guard !playing else { return }
        do {
            let old = try pending ?? baseline()
            pending = nil
            game = next
            try commit(old, label: label)
        } catch { report(error) }
    }

    /// Rewrite what the newest undo step produced and keep it one step: undo still returns
    /// to the scene before it. Only a step that stored a scene image can be amended.
    @discardableResult func amend(label: String? = nil, _ action: (Game) throws -> Void) -> Bool {
        guard !playing, pending == nil, var record = history.popUndo() else { return false }
        guard case .scene = record.change, record.after.token == token else { history.pushUndo(record); return false }
        do {
            let safety = try checkpoint()
            do { try action(game) }
            catch {
                try restore(safety)
                throw error
            }
            token = UUID()
            record.after = editorState
            record.label = label ?? record.label
            record.time = Date()
            pushHistory(record)
            changed()
            return true
        } catch {
            history.pushUndo(record)
            report(error)
            return false
        }
    }

    private func beginPlay(directing: Bool) throws {
        leaveMeshEdit()
        pickingDestination = false
        focusViewport()
        finishGesture()
        soloCollection = nil
        showingCommandPalette = false
        viewport?.releaseKeys()
        let old = try checkpoint()
        do {
            if directing {
                // The director and movie exporter start from the authored
                // game. Selecting a play mode must not spawn a new pawn.
                // Mute and solo shape only this preview; Stop restores the shot.
                if let shot = sequence, shot.mixed(timeline) != shot { try game.setCutscene(shot.mixed(timeline), named: sequenceName) }
                try game.playCutscene(sequenceName)
            } else {
                game.setView(mode)
                if let opening {
                    try game.playCutscene(opening.name, at: opening.tick)
                    game.pauseCutscene(opening.paused)
                }
            }
            if game.mission != nil { try game.markLevelStart() }
            if directing, let sequence {
                sequenceClock = SequenceSimulation(start:try game.fork(),duration:sequence.duration,cache:previewCache)
            }
            game.playBakedSequences(from: directing ? nil : bakedPlaybackFolder)
            beforePlay = old
            viewport?.setPlaying(true)
            changed()
        } catch {
            try restore(old, keepingCamera: false)
            throw error
        }
    }

    /// Keep the authored game intact, including its clock, gameplay state and
    /// asset buffers. Only explicit Apply can transfer settings back to it.
    func testPhysics() {
        guard !playing, !showingDirector, loadingScene == nil else { return }
        leaveMeshEdit()
        focusViewport()
        finishGesture()
        soloCollection = nil
        showingCommandPalette = false
        viewport?.releaseKeys()
        do {
            let preview = try physicsCopy(of: game)
            physicsOrigin = (game, mode)
            game = preview
            mode = .fly
            viewport?.setPlaying(true)
            changed()
        } catch { report(error) }
    }

    private func physicsCopy(of source: Game) throws -> Game {
        let preview = try source.fork(suspendingGameplay: true)
        preview.setView(.fly)
        previousImpact = nil
        previousLoad = nil
        // Remember the last accepted load even if the inspector redraws
        // several simulation steps after a short impact.
        preview.onTick = { [weak self] game, _ in
            guard let self, self.game === game else { return }
            if self.entity?.isFluid != true, let event = self.impactThisTick { self.previousImpact = event }
            if let event = self.loadThisTick { self.previousLoad = event }
        }
        return preview
    }

    private var impactThisTick: ContactSoundEvent? {
        guard let origin = physicsOrigin, game.tick > origin.game.tick else { return nil }
        let selected: String? = if case .entity(let id) = selection { id } else { nil }
        return game.contactSoundEvents.first { event in
            event.tick == game.tick && event.excitation.impactEnergy > 0 &&
                (selected.map { event.involves($0, in: game) } ?? true)
        }
    }

    /// Include the final frame even if the preview is paused on the strike.
    var previewImpact: ContactSoundEvent? { impactThisTick ?? previousImpact }

    private var loadThisTick: (tick: Int, load: LiquidResonance)? {
        guard let origin = physicsOrigin, game.tick > origin.game.tick, case .entity(let id) = selection else { return nil }
        let tank = game.liquidResonances(involving: id)
        let coast = game.oceanReceivers(involving: id).map(\.response)
        guard let load = (tank + coast).max(by: { $0.input.energy < $1.input.energy }) else { return nil }
        return (game.tick, load)
    }

    var previewLoad: (tick: Int, load: LiquidResonance)? { loadThisTick ?? previousLoad }

    /// Compare the same drop or surge under a new set of parameters.
    func restartPhysicsPreview() {
        guard let origin = physicsOrigin else { return }
        focusViewport()
        do {
            let restart = try physicsCopy(of: origin.game)
            restart.physics = game.physics
            restart.usesRecordedAudio = game.usesRecordedAudio
            viewport?.releaseKeys()
            viewport?.clearWaterReading()
            game = restart
            mode = .fly
            changed()
        } catch { report(error) }
    }

    func stopPhysicsPreview(apply: Bool) {
        guard let origin = physicsOrigin else { return }
        // Resign any active number field while it still targets the preview.
        focusViewport()
        let settings = game.physics
        viewport?.releaseKeys()
        viewport?.setPlaying(false)
        physicsOrigin = nil
        soloSelected = false
        physicsMonitor = .mix
        previousImpact = nil
        previousLoad = nil
        game = origin.game
        mode = origin.mode
        if apply { updatePhysics { $0 = settings } }
        changed()
    }

    func togglePlay() {
        if testingPhysics { stopPhysicsPreview(apply: false); return }
        do {
            if let old = beforePlay {
                cancelSequenceSeek()
                viewport?.releaseKeys()
                try restore(old, keepingCamera: false)
                beforePlay = nil
                viewport?.setPlaying(false)
                changed()
            } else if showingDirector, sequence != nil {
                previewSequence(at:sequenceTick,paused:false)
            } else {
                try beginPlay(directing:false)
            }
        } catch { report(error) }
    }

    func cancelSequenceSeek() {
        sequenceSeek?.cancel()
        sequenceSeek = nil
        sequenceClock = nil
        resumeAfterSeek = nil
        viewport?.clearWaterReading()
    }

    /// Move the camera immediately during a drag. Replace the provisional
    /// pose with the exact world state only when this request still owns Play.
    func previewSequence(at time: Int, paused: Bool, dragging: Bool = false) {
        guard let sequence else { return }
        let tick = max(0,min(sequence.duration-1,time))
        do {
            let starting = !playing
            if starting { try beginPlay(directing:true) }
            guard let clock = sequenceClock else { return }
            sequenceSeek?.cancel()
            viewport?.clearWaterReading()
            if game.playback?.name == sequenceName { try game.seekCutscene(to:tick) }
            else { try game.playCutscene(sequenceName,at:tick) }
            sequenceTick = tick
            invalidate()
            if starting && tick == 0 {
                game.pauseCutscene(paused)
                return
            }
            game.pauseCutscene()
            resumeAfterSeek = !paused
            let aspect = viewport?.renderAspect
            sequenceSeek = Task { [weak self] in
                do {
                    if dragging { try await Task.sleep(for:.milliseconds(85)) }
                    let ready = try await clock.frame(at:tick,aspect:aspect)
                    let cached = await clock.cached
                    try Task.checkCancellation()
                    guard let self, self.sequenceClock === clock, let resume = self.resumeAfterSeek else { return }
                    ready.pauseCutscene(!resume)
                    self.game = ready
                    self.caches.presenting = cached
                    self.sequenceSeek = nil
                    self.resumeAfterSeek = nil
                    self.viewport?.releaseKeys()
                    self.invalidate()
                } catch {
                    guard !Task.isCancelled, let self, self.sequenceClock === clock else { return }
                    self.sequenceSeek = nil
                    self.resumeAfterSeek = nil
                    self.report(error)
                }
            }
        } catch { report(error) }
    }

    func playOrPauseSequence() {
        if let resumeAfterSeek {
            self.resumeAfterSeek = !resumeAfterSeek
        } else if playing, let playback = game.playback, playback.name == sequenceName {
            viewport?.clearWaterReading()
            game.pauseCutscene(!playback.paused)
            sequenceTick = playback.tick
            invalidate()
        } else { previewSequence(at:playing ? 0 : sequenceTick,paused:false) }
    }

    func modify(_ change: (inout Entity) -> Void) {
        guard var item = entity else { return }
        if modifyKeyed(item, change) { return }
        let original = item
        change(&item)
        guard original != item else { return }
        edit { try $0.upsert(item) }
        if tool == .scale && entity?.isFluid == true { tool = .move }
    }

    func environment(_ change: (inout SceneEnvironment) -> Void) {
        if environmentKeyed(change) { return }
        var env = game.environment
        change(&env)
        guard env != game.environment else { return }
        guard env.isValid else { message = "Check light values, wind speed, fog and the order of the daylight keys."; return }
        do { try game.validateLightLinks(replacingEnvironment: env) }
        catch { message = error.localizedDescription; return }
        edit { $0.environment = env }
    }

    func bakeBasin(sources: [String], terrain: Bool) async throws {
        guard !playing, let item = entity, item.basin != nil, !sources.isEmpty || terrain else { return }
        focusViewport()
        finishGesture()
        let original = game, revision = token
        let bed = try await sampleBasinBed(game.fork(), id: item.id, sources: sources, terrain: terrain)
        try Task.checkCancellation()
        guard game === original, token == revision, pending == nil, !playing, entity?.id == item.id else {
            throw StudioError.message("The scene changed while baking. Bake again to use the current geometry.")
        }
        updateBasin { $0.bed = bed }
    }

    func modifyLight(_ change: (inout PointLight) -> Void) {
        if var fixture = entity?.light {
            change(&fixture)
            modify { $0.light = fixture }
            return
        }
        guard case .light(let index) = selection, light != nil else { return }
        environment { change(&$0.lights[index]) }
    }

    func name(_ base: String, asset: Bool = false) -> String {
        let used = asset ? Set(game.meshNames).union(game.meridianAssets.keys) : Set(game.entities.keys)
        var result = base, number = 1
        while used.contains(result) { number += 1; result = "\(base) \(number)" }
        return result
    }

    func meshSize(_ key: String) -> Float {
        if let surface = game.geometryStorage(key) { return surface.radius }
        if let mesh = game.mesh(key) { return mesh.radius }
        return game.model(key)?.parts.lazy.map(\.mesh.radius).max() ?? 1
    }

    private func spawnPosition(radius: Float) -> D3 {
        let camera = game.camera
        let distance = max(4, 2.5 * radius / tanf(camera.fovY / 2))
        return camera.position + D3(camera.forward * distance)
    }

    func addLight() {
        let point = PointLight(position: spawnPosition(radius: 0.5), color: V3(1, 0.74, 0.48), intensity: 75, radius: 12)
        appendLight(point)
    }

    private func appendLight(_ point: PointLight) {
        let index = game.environment.lights.count
        environment { $0.lights.append(point) }
        if game.environment.lights.indices.contains(index) { choose(.light(index)) }
    }

    func addWall() {
        focusViewport()
        let camera = game.camera
        var position = camera.position + D3(Camera(yaw: camera.yaw).forward) * 7
        position.y = (game.groundHeight(x: position.x, z: position.z) ?? 0) + 1.5
        var wall = Entity(id: name("Breakable wall"), mesh: "cube", position: position,
                          scale: V3(5, 3, 0.32), color: V3(0.64, 0.30, 0.17), roughness: 0.82, solid: true)
        wall.yaw = -camera.yaw
        wall.fracture = Fracture()
        edit { game in
            try game.upsert(wall)
            showingMission = false
            choose(.entity(wall.id))
            tool = .select
            frameWall(wall)
        }
    }

    private func frameWall(_ wall: Entity) {
        var camera = game.camera
        camera.yaw = -wall.yaw
        camera.pitch = -0.12
        let size = viewport?.bounds.size ?? CGSize(width: 1, height: 1)
        let aspect = Float(max(1, size.width) / max(1, size.height))
        let extent = max(wall.scale.x / aspect, wall.scale.y)
        let distance = max(1, 0.7 * extent / tanf(camera.fovY / 2)) + wall.scale.z / 2
        if camera.isOrthographic { camera.orthographicHeight = max(0.5, 1.4 * extent) }
        camera.position = wall.position - D3(camera.forward * distance)
        navigate(camera)
    }

    func testWall() {
        focusViewport()
        guard !playing, let wall = entity, wall.fracture != nil else { return }
        mode = .fly
        togglePlay()
        if playing { frameWall(wall) }
    }

    func insert(mesh: String, label: String? = nil) throws {
        let id = name(label ?? mesh)
        let position = spawnPosition(radius: meshSize(mesh))
        try game.upsert(Entity(id: id, mesh: mesh, position: position))
        choose(.entity(id))
        tool = .move
    }

    func create(_ kind: String) {
        var recipe = ShapeRecipe(kind: kind)
        switch kind {
        case "capsule": recipe.height = 2
        case "sweep":
            recipe.spine = [V3(-0.6, 0, 0), V3(-0.28, 0.22, 0), V3(0.12, 0.32, 0.05), V3(0.58, 0.22, 0.1)]
            recipe.radius = 0.065
        case "cloth": recipe = ShapeRecipe(kind: "plane", radius: 0.72, height: 1.85, segments: 14)
        case "hair":
            recipe.radius = 0.24
            recipe.height = 0.78
            recipe.thickness = 0.032
            recipe.segments = 96
            recipe.profile = [V2(0.08, 0), V2(-0.25, 0.1)]
        case "extrude": recipe.profile = [V2(-0.6, -0.45), V2(0.6, -0.45), V2(0.45, 0.45), V2(-0.45, 0.45)]
        case "lathe": recipe.profile = [V2(0.3, -0.6), V2(0.5, -0.15), V2(0.42, 0.25), V2(0.22, 0.5), V2(0.28, 0.6)]
        case "skin": recipe.skin = .figure
        default: break
        }
        if let starter = Self.starterRecipe(kind) { recipe = starter }
        let key = name(kind == "roundedBox" ? "Rounded Box" : kind.capitalized, asset: true)
        edit { game in
            try game.modelShape(recipe, as: key)
            try insert(mesh: key)
            if kind == "cloth", var sheet = entity {
                sheet.cloth = ClothSettings()
                sheet.pitch = .pi / 2
                sheet.roughness = 0.86
                sheet.color = V3(0.65, 0.08, 0.032)
                try game.upsert(sheet)
                showingMission = false
                focus()
            }
            if kind == "hair", var groom = entity {
                groom.color = V3(0.22, 0.07, 0.025)
                groom.roughness = 0.42
                try game.upsert(groom)
                showingMission = false
                focus()
            }
        }
    }

    func duplicate() { duplicateSelection() }

    func rename(_ id: String, to proposed: String) {
        let replacement = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replacement.isEmpty, id != replacement, game.entities[id] != nil else { return }
        guard game.entities[replacement] == nil else { message = "An object already has that name."; return }
        edit { game in
            // Clearing first restores visibility for a partially played scene before the copy.
            let mission = game.mission.flatMap { mission in
                mission.steps.contains { $0.target == id || $0.reveal == id } ? mission : nil
            }
            if mission != nil { try game.setMission(title: "", steps: []) }
            guard var item = game.entities[id] else { throw SceneError.invalidEntity(id, reason: "does not exist") }
            item.id = replacement
            try game.upsert(item)
            for var child in game.entities.values.filter({ $0.parent == id }) {
                child.parent = replacement
                try game.upsert(child)
            }
            for (name, original) in game.cutscenes {
                let shot = original.renamingActor(id, to: replacement)
                if shot != original { try game.setCutscene(shot, named: name) }
            }
            game.renameLoopTargets(id, to: replacement)
            for (name, var joint) in game.joints where joint.a == id || joint.b == id {
                if joint.a == id { joint.a = replacement }
                if joint.b == id { joint.b = replacement }
                try game.setJoint(joint, named: name)
            }
            for (name, binding) in game.triggers {
                let next = binding.renaming(id, to: replacement)
                if name == id || next != binding { try game.setTrigger(next, on: name == id ? replacement : name) }
            }
            try game.renameAgentReferences(from: id, to: replacement)
            for (owner, component) in game.logic {
                let next = component.graph.renaming(id, to: replacement)
                if owner == id { try game.setLogic(nil, on: owner) }
                if owner == id || next != component.graph { try game.setLogic(next, on: owner == id ? replacement : owner) }
            }
            if let route = game.routes[id], route.status == .moving, let end = route.path.points.last {
                try game.navigate(replacement, to: end, speed: route.speed, yawOffset: route.yawOffset,
                                  walkClip: route.walkClip, idleClip: route.idleClip)
            }
            if var avatar = game.avatar, avatar.entity == id {
                avatar.entity = replacement
                try game.setAvatar(avatar)
            }
            game.renameEntityInCollections(id, to: replacement)
            try game.moveAssetLink(from: id, to: replacement)
            guard game.remove(id) else { throw SceneError.invalidEntity(id, reason: "is still used by the avatar, the mission, a trigger, a joint, a deformable pin, a sequence, a loop, a pose constraint or a camera focus; remove that use first") }
            if let mission {
                var steps = mission.steps
                for i in steps.indices {
                    if steps[i].target == id { steps[i].target = replacement }
                    if steps[i].reveal == id { steps[i].reveal = replacement }
                }
                try game.setMission(title: mission.title, steps: steps, quest: mission.quest)
            }
            let members = picked
            if selection == .entity(id) { choose(.entity(replacement)) }
            if members.contains(.entity(id)) {
                setSelection(Set(members.map { $0 == .entity(id) ? .entity(replacement) : $0 }), active: selection)
            }
            if locked.remove(id) != nil { locked.insert(replacement) }
        }
    }

    func focus() {
        guard !playing, var point = worldPosition else { return }
        var camera = game.camera
        var radius: Float = 0.6
        if picked.count > 1 {
            let points = selectedIDs.compactMap { game.worldEntity($0) }.map { ($0.position, meshSize($0.mesh) * $0.visualScale.max()) }
                + selectedLights.map { (game.environment.lights[$0].position, Float(0.6)) }
            let low = points.reduce(points[0].0) { pointwiseMin($0, $1.0 - D3(repeating: Double($1.1))) }
            let high = points.reduce(points[0].0) { pointwiseMax($0, $1.0 + D3(repeating: Double($1.1))) }
            point = (low + high) / 2
            radius = Float(((high - low) * (high - low)).sum().squareRoot() / 2)
        } else if let item = entity, let world = game.worldEntity(item.id) {
            if let basin = item.basin {
                point.y += Double(basin.level)
                radius = (basin.size * basin.size).sum().squareRoot() * 0.5
                if camera.pitch > -0.25 { camera.pitch = -0.55 }
            } else if let tank = item.liquid {
                radius = Meridian.length(tank.size) * 0.5
            } else { radius = meshSize(item.mesh) * world.visualScale.max() }
        }
        let distance = camera.isOrthographic
            ? min(camera.far - radius, max(camera.near + radius, 2 * radius))
            : max(1, radius * 1.3 / sinf(camera.fovY * 0.5))
        if camera.isOrthographic {
            camera.orthographicHeight = min(Camera.heightRange.upperBound, max(0.5, 2.6 * radius))
        }
        camera.position = point - D3(camera.forward * distance)
        navigate(camera)
        focusViewport()
    }

    func navigate(_ camera: Camera) {
        guard camera.isValid, !steerCamera(camera) else { return }
        game.camera = camera
        if !playing && selection == .world { objectWillChange.send() }
        invalidate()
    }
}

/// Dense source triangles can take longer than a frame. Hand a private
/// simulation to the worker and return only the sampled heights.
@concurrent private func sampleBasinBed(_ copy: sending Game, id: String, sources: [String], terrain: Bool) async throws -> [Float] {
    try Task.checkCancellation()
    try copy.bakeBasinBed(id, from: sources, terrain: terrain)
    guard let bed = copy.entities[id]?.basin?.bed else { throw SceneError.invalidEntity(id, reason: "has no basin bed after baking") }
    return bed
}
#endif

import Foundation

/// A model described as a tree of solids, and how finely to mesh it. The
/// same recipe gives the same vertices and triangles, in the same order, on
/// every run and for any number of threads.
public struct FormRecipe: Codable, Sendable, Equatable {
    public static let maximumTriangles = DenseMeshRecipe.maximumTriangles
    /// Triangles to aim for when neither a detail size nor a budget is given.
    public static let defaultTriangles = 100_000

    public var form: FormNode
    /// Cell size in metres: the smallest feature the mesh can hold.
    public var detail: Float?
    /// Cells across the longest side, instead of a detail size.
    public var resolution: Int?
    /// Most triangles allowed. Without a detail size the mesh is made as fine as this permits.
    public var triangleBudget: Int?
    /// Corners of a box to cut the form to. Required when the form has no end, such as a plane.
    public var lower, upper: V3?
    /// Faces meeting at more than this many degrees shade as a hard edge. Default 40.
    public var sharpAngle: Float?
    /// Mixed into every noise seed.
    public var seed: UInt32?
    /// Separate pieces with fewer triangles than this are left out: crumbs
    /// broken off by noise, bubbles in gaps thinner than a cell. Default keeps all.
    public var minimumShell: Int?
    /// Fold and turn away the needle-thin triangles meshing leaves along
    /// slanting creases. Default true; false keeps the mesh as first meshed.
    public var tidy: Bool?
    /// Halve the cells, up to three times, wherever a wall, plate, wire or
    /// slot is too thin for them, and report what is thinner still. Default
    /// true; false meshes every part with the one cell size.
    public var thin: Bool?

    public init(form: FormNode, detail: Float? = nil, resolution: Int? = nil, triangleBudget: Int? = nil,
                lower: V3? = nil, upper: V3? = nil, sharpAngle: Float? = nil, seed: UInt32? = nil, minimumShell: Int? = nil,
                tidy: Bool? = nil, thin: Bool? = nil) {
        self.form = form
        self.detail = detail
        self.resolution = resolution
        self.triangleBudget = triangleBudget
        self.lower = lower
        self.upper = upper
        self.sharpAngle = sharpAngle
        self.seed = seed
        self.minimumShell = minimumShell
        self.tidy = tidy
        self.thin = thin
    }
}

/// What a recipe will cost, worked out from a coarse pass without building it.
public struct FormPlan: Codable, Sendable, Equatable {
    /// Cell size in metres the mesh will be built at.
    public var detail: Float
    /// Cells along x, y and z.
    public var cells: [Int]
    /// Predicted from a coarser mesh; exact when `exact` is true.
    public var triangles: Int
    public var exact: Bool
    public var lower, upper: V3
    public var parts: [String]
}

/// A built form: one mesh per part, wound outward and closed as a whole.
public struct FormBuild: Sendable {
    public struct Part: Sendable {
        public var name: String
        public var mesh: Mesh
        public var material: Material
    }
    public var parts: [Part]
    public var detail: Float
    public var cells: [Int]
    /// Cells the surface passes through: the work done, against `cells` multiplied out.
    public var surfaceCells: Int
    public var vertices, triangles: Int
    public var lower, upper: V3
    /// Separate closed pieces in the mesh, and how many small ones `minimumShell` left out.
    public var shells = 1, droppedShells = 0
    /// Shape of the worst triangle: 4√3 times its area over the sum of its squared sides, 1 when equilateral.
    public var minimumQuality: Float = 0
    /// What was done about features thinner than two cells. Nil when `thin` was false.
    public var thin: FormThinReport?
    /// Cells of different sizes would not meet in a closed surface, so the form was meshed at one size.
    var unstitched = false
}

extension FormRecipe {
    /// The compiled field cut to its box, and the cell size to mesh it at.
    struct Prepared {
        var field: FormField
        var parts: [FormPart]
        var bounds: FormBounds
        var detail: Float
        /// True when the caller fixed the cell size, so the budget is a limit and not a target.
        var fixed: Bool
        var budget: Int
        var sharpAngle: Float
        /// The form before relief roughened it, where thin features are looked for. Nil when it has no relief.
        var plain: FormField?
        /// The most relief moves the surface from the plain form.
        var relief: Float = 0
    }

    private func compiled(_ texture: @escaping (String) -> Texture2D?, detail: Float, plain: Bool = false) throws -> (FormField, [FormPart], FormBounds, Float) {
        var compiler = FormCompiler(texture: texture, detail: detail, seed: seed ?? 0)
        compiler.plain = plain
        var field = try compiler.compile(form)
        var bounds = field.bounds
        if lower != nil || upper != nil {
            guard let lower, let upper, (0..<3).allSatisfy({ lower[$0] < upper[$0] && Swift.abs(lower[$0]) <= 100_000 && Swift.abs(upper[$0]) <= 100_000 }) else {
                throw ModelingError("lower and upper are the two corners of a box, each lower coordinate below the upper one, within ±100000 metres")
            }
            let box = FormTransform(child: FormBox(size: upper - lower, round: 0), position: (lower + upper) * 0.5,
                                    rotation: FormRotation(), scale: V3(repeating: 1))
            field = FormCombine(.intersection, [field, box], blend: 0)
            bounds = bounds.intersection(FormBounds(low: lower, high: upper))
        }
        guard !bounds.isEmpty else { throw ModelingError("The form is empty: nothing of it lies inside the box") }
        guard bounds.isFinite else {
            throw ModelingError("The form has no end. Give lower and upper, the corners of the box to cut it to")
        }
        return (field, compiler.parts, bounds, compiler.relief)
    }

    func prepared(_ texture: @escaping (String) -> Texture2D?, threads: Int) throws -> Prepared {
        let extent = form.extent
        guard extent.nodes <= FormNode.maximumNodes, extent.depth <= FormNode.maximumDepth else {
            throw ModelingError("A form has at most \(FormNode.maximumNodes) nodes, nested \(FormNode.maximumDepth) deep")
        }
        guard detail == nil || resolution == nil else { throw ModelingError("Give detail or resolution, not both") }
        let budget = triangleBudget ?? (detail == nil && resolution == nil ? FormRecipe.defaultTriangles : FormRecipe.maximumTriangles)
        guard (1...FormRecipe.maximumTriangles).contains(budget) else {
            throw ModelingError("triangleBudget must be within 1...\(FormRecipe.maximumTriangles)")
        }
        let angle = sharpAngle ?? 40
        guard angle.isFinite, (0...180).contains(angle) else { throw ModelingError("sharpAngle must be within 0...180 degrees") }
        var (field, parts, bounds, relief) = try compiled(texture, detail: detail ?? 0.01)
        let longest = max(bounds.size.x, bounds.size.y, bounds.size.z)
        var size: Float, fixed = true
        if let detail {
            guard detail.isFinite, detail > 0 else { throw ModelingError("detail is a cell size in metres, above zero") }
            size = detail
        } else if let resolution {
            guard (4...16384).contains(resolution) else { throw ModelingError("resolution must be within 4...16384 cells") }
            size = longest / Float(resolution)
        } else {
            fixed = false
            size = try FormRecipe.fitted(field, bounds, budget: budget, threads: threads)
        }
        guard FormGrid(around: bounds, cell: size) != nil else {
            throw ModelingError("A detail of \(size) m needs more than 16384 cells across a form \(longest) m long. Use a detail of at least \(longest / 16000) m")
        }
        if detail == nil { (field, parts, bounds, relief) = try compiled(texture, detail: size) }
        let plain = relief > 0 && thin ?? true ? try compiled(texture, detail: size, plain: true).0 : nil
        return Prepared(field: field, parts: parts, bounds: bounds, detail: size, fixed: fixed, budget: budget, sharpAngle: angle,
                        plain: plain, relief: relief)
    }

    /// Triangles at a cell size, counted by meshing without shading.
    static func count(_ field: FormField, _ bounds: FormBounds, detail: Float, threads: Int) -> Int {
        guard let grid = FormGrid(around: bounds, cell: detail) else { return 0 }
        return FormMesher(root: field, grid: grid, threads: threads).surface().indices.count / 3
    }

    /// Predicted triangles at a cell size, from two coarser meshes: the
    /// count grows with the square of the resolution on a smooth form and
    /// faster on a rough one, and the pair of counts says how fast.
    static func predicted(_ field: FormField, _ bounds: FormBounds, detail: Float, threads: Int) -> (triangles: Int, exact: Bool) {
        let longest = max(bounds.size.x, bounds.size.y, bounds.size.z)
        var fine = longest / 192
        if detail >= fine { return (count(field, bounds, detail: detail, threads: threads), true) }
        var near = count(field, bounds, detail: fine, threads: threads)
        // A form too thin to show at this size is looked for at finer ones.
        while near == 0, fine * 0.5 > detail, longest / fine < 1536 {
            fine *= 0.5
            near = count(field, bounds, detail: fine, threads: threads)
        }
        let far = count(field, bounds, detail: fine * 2, threads: threads)
        let growth = far > 0 && near > 0 ? min(2.7, max(1.8, Float(log2(Double(near) / Double(far))))) : 2
        let scaled = Double(near) * pow(Double(fine / detail), Double(growth))
        return (Int(min(scaled, 1e12)), false)
    }

    /// The finest cell size whose mesh fits a triangle budget.
    private static func fitted(_ field: FormField, _ bounds: FormBounds, budget: Int, threads: Int) throws -> Float {
        let longest = max(bounds.size.x, bounds.size.y, bounds.size.z)
        var fine = longest / 192
        var near = count(field, bounds, detail: fine, threads: threads)
        while near == 0, longest / fine < 1536 {
            fine *= 0.5
            near = count(field, bounds, detail: fine, threads: threads)
        }
        guard near > 0 else { throw ModelingError("The form has no surface: it is empty, or thinner than 1/1500 of its length. Give a detail size") }
        let far = count(field, bounds, detail: fine * 2, threads: threads)
        let growth = far > 0 ? min(2.7, max(1.8, Float(log2(Double(near) / Double(far))))) : 2
        var size = fine * Float(pow(Double(near) / (0.9 * Double(budget)), 1 / Double(growth)))
        size = max(size, longest / 16000)
        // A coarse mesh is cheap to count, so settle it exactly; a fine one is trusted to the build's own check.
        if size >= fine {
            for _ in 0..<40 {
                if count(field, bounds, detail: size, threads: threads) <= budget { break }
                size *= 1.06
            }
        }
        return size
    }

    /// What building this recipe would produce, without building it.
    public func plan(texture: @escaping (String) -> Texture2D? = { _ in nil }, threads: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> FormPlan {
        let ready = try prepared(texture, threads: threads)
        let grid = FormGrid(around: ready.bounds, cell: ready.detail)!
        let guess = FormRecipe.predicted(ready.field, ready.bounds, detail: ready.detail, threads: threads)
        return FormPlan(detail: ready.detail, cells: (0..<3).map { Int(grid.cells[$0]) }, triangles: guess.triangles, exact: guess.exact,
                        lower: ready.bounds.low, upper: ready.bounds.high, parts: FormRecipe.names(ready.parts, untagged: true))
    }

    static func names(_ parts: [FormPart], untagged: Bool) -> [String] {
        (untagged || parts.isEmpty ? ["form"] : []) + parts.map(\.name)
    }
}

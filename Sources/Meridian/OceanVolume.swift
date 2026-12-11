import Foundation
import COcean

/// A world-anchored free-surface domain. X and Z span the coast, Y
/// includes both the water column and room for spray above still water.
public struct OceanVolume: Codable, Sendable, Equatable {
    public var center: SIMD2<Double>
    public var cells: SIMD3<Int32>
    public var cellSize: Float
    public var waterLayers: Int
    public var iterations: Int
    public var boundaryCells: Int
    public var windFetch: Float
    public var windDirection: V2?
    public var bed: Bed?
    public var bedMeshes: [String]?
    public var startAtRest: Bool
    public static let maximumCells = 1_572_864

    /// Soundings in metres down from mean water level, row-major with
    /// X contiguous. The four corner samples lie on the domain corners.
    public struct Bed: Codable, Equatable, Sendable {
        public var columns, rows: Int
        public var depths: [Float]
        public init(columns: Int, rows: Int, depths: [Float]) {
            self.columns=columns; self.rows=rows; self.depths=depths
        }
        var valid: Bool {
            (2...1024).contains(columns) && (2...1024).contains(rows) && depths.count == columns*rows &&
                depths.allSatisfy { (-512...512).contains($0) }
        }
        func depth(u: Float, v: Float) -> Float {
            let x=saturate(u)*Float(columns-1), z=saturate(v)*Float(rows-1)
            let i=min(columns-2,Int(x)), j=min(rows-2,Int(z))
            let k=j*columns+i, a=x-Float(i), b=z-Float(j)
            let p=depths[k]+a*(depths[k+1]-depths[k])
            let q=depths[k+columns]+a*(depths[k+columns+1]-depths[k+columns])
            return p+b*(q-p)
        }
    }

    public init(center: SIMD2<Double>, cells: SIMD3<Int32> = SIMD3(64,24,80), cellSize: Float = 0.24,
                waterLayers: Int = 13, iterations: Int = 12, boundaryCells: Int = 7, windFetch: Float = 12_000,
                windDirection: V2? = nil, bed: Bed? = nil, bedMeshes: [String]? = nil, startAtRest: Bool = false) {
        self.center=center; self.cells=cells; self.cellSize=cellSize; self.waterLayers=waterLayers
        self.iterations=iterations; self.boundaryCells=boundaryCells; self.windFetch=windFetch
        self.windDirection=windDirection; self.bed=bed; self.bedMeshes=bedMeshes; self.startAtRest=startAtRest
    }

    public init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        let cells=try c.decodeIfPresent(SIMD3<Int32>.self,forKey:.cells) ?? SIMD3(64,24,80)
        self.init(center:try c.decode(SIMD2<Double>.self,forKey:.center), cells:cells,
                  cellSize:try c.decodeIfPresent(Float.self,forKey:.cellSize) ?? 0.24,
                  waterLayers:try c.decodeIfPresent(Int.self,forKey:.waterLayers) ?? (cells.y==24 ? 13 : Int(cells.y)/2),
                  iterations:try c.decodeIfPresent(Int.self,forKey:.iterations) ?? 12,
                  boundaryCells:try c.decodeIfPresent(Int.self,forKey:.boundaryCells) ?? min(7,Int(min(cells.x,cells.z))/4),
                  windFetch:try c.decodeIfPresent(Float.self,forKey:.windFetch) ?? 12_000,
                  windDirection:try c.decodeIfPresent(V2.self,forKey:.windDirection),
                  bed:try c.decodeIfPresent(Bed.self,forKey:.bed),
                  bedMeshes:try c.decodeIfPresent([String].self,forKey:.bedMeshes),
                  startAtRest:try c.decodeIfPresent(Bool.self,forKey:.startAtRest) ?? false)
    }

    public var isValid: Bool {
        guard abs(center.x)<=1e12, abs(center.y)<=1e12,
              (8...512).contains(nx), (6...128).contains(ny), (8...512).contains(nz),
              nx*ny*nz<=Self.maximumCells, (0.04...4).contains(cellSize), (2...(ny-3)).contains(waterLayers),
              (2...80).contains(iterations), boundaryCells==0 || (2...max(2,min(nx,nz)/2-2)).contains(boundaryCells),
              (0...1e6).contains(windFetch), bed?.valid != false,
              (bedMeshes?.count ?? 0)<=2048, bedMeshes?.allSatisfy({ !$0.isEmpty && $0.count<=160 }) != false
        else { return false }
        if let v=windDirection { let n=(v*v).sum(); return n.isFinite && n>1e-10 }
        return true
    }

    var nx: Int { Int(cells.x) }
    var ny: Int { Int(cells.y) }
    var nz: Int { Int(cells.z) }
    var sy: Int { (nx+2)*(nz+2) }
    var sz: Int { nx+2 }
    var storageCount: Int { sy*(ny+2) }
    var depth: Float { Float(waterLayers)*cellSize }
    var span: V2 { V2(Float(nx),Float(nz))*cellSize }
    var corner: SIMD2<Double> { center-SIMD2<Double>(span)*0.5 }
    func index(_ x: Int,_ y: Int,_ z: Int) -> Int { (y+1)*sy+(z+1)*sz+x+1 }
    func origin(_ level: Double) -> D3 { D3(corner.x,level,corner.y) }
    func parameters(_ sea: Ocean, weather: V3 = .zero) -> MOGrid {
        let v=windDirection ?? sea.direction
        let direction=v/sqrtf((v*v).sum())
        let wind=direction*(sea.windSpeed ?? 0)+V2(weather.x,weather.z)
        return MOGrid(nx:cells.x,ny:cells.y,nz:cells.z,layers:Int32(waterLayers),iterations:Int32(iterations),
                      sponge:Int32(boundaryCells),dx:cellSize,gravity:sea.gravity,density:sea.waterDensity,
                      airDensity:sea.airDensity,viscosity:sea.kinematicViscosity*sea.waterDensity,tension:Float(sea.tension),
                      windX:wind.x,windZ:wind.y)
    }
}

extension MOVector {
    init(_ v: V3) { self.init(x:v.x,y:v.y,z:v.z) }
    var vector: V3 { V3(x,y,z) }
}

public struct OceanBodyResponse: Codable, Sendable, Equatable {
    public let impulse, angularImpulse, center, current: D3
    public let displacedVolume, fraction, buoyantForce, surface, wetArea: Double
}

public struct OceanVolumeImpact: Codable, Sendable, Equatable {
    public let entity: String?
    public let body: String?
    public let point, momentum: D3
    public let normal: V3
    public let joules, impulse, volume, depth: Double
}

public struct OceanVolumeReport: Codable, Sendable, Equatable {
    public let tick, steps: Int
    public let cells: SIMD3<Int32>
    public let cellSize: Float
    public let waterVolume, initialVolume, boundaryVolume, volumeError: Double
    public internal(set) var kineticEnergy: Double
    public let turbulentLoss, wallLoss, windWork: Double
    public internal(set) var momentum: D3
    public internal(set) var peakSpeed: Float
    public let courant, rmsDivergence, maximumDivergence: Float
    public let substeps, constrainedSteps, wetCells, surfaceCells, detachedCells: Int
    public internal(set) var overturningColumns: Int
    public internal(set) var lowestSurface, highestSurface, maximumVorticity: Float
    public let bodies: [String:OceanBodyResponse]
    public let impacts: [OceanVolumeImpact]
}

public struct OceanVolumeReading: Codable, Sendable, Equatable {
    public let cell: SIMD3<Int32>
    public let point: D3
    public let waterFraction, solidFraction: Float
    public let velocity: V3
    public let pressure: Double
    public let bed, surface, highest: Double
    public let foam, vorticity, convergence, breaking: Float
    public let layers: Int
}

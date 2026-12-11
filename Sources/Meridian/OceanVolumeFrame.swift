import Foundation
import COcean

/// Read-only view for the ocean mesh, pressure contacts and point
/// sensors. The full vertical field survives, including submerged voids.
final class OceanVolumeFrame: Sendable, Equatable {
    let box: OceanVolume
    let origin: D3
    let cells: [MOCell]
    let columns: [MOColumn]
    let report: OceanVolumeReport
    let participating: Set<String>
    let windBands: [(Float,Float,Float)]

    static func ==(a: OceanVolumeFrame,b: OceanVolumeFrame) -> Bool { a===b }

    init(_ state: OceanGridState, bed: OceanBed, ocean: Ocean) {
        let box=bed.box
        self.box=box
        origin=bed.origin
        cells=state.cells
        windBands=box.windBands(sea:ocean)
        var columns=[MOColumn](repeating:MOColumn(),count:box.nx*box.nz)
        mo_columns(box.parameters(ocean),state.cells,bed.cells,&columns)
        var low=Float.infinity, high = -Float.infinity, curl: Float=0, multiple=0
        var filled=[Bool](repeating:false,count:columns.count)
        for i in columns.indices {
            let c=columns[i]
            if c.layers<=0 { continue }
            if c.layers>1 { multiple+=1 }
            low=min(low,c.elevation)
            high=max(high,c.highest)
            curl=max(curl,c.vorticity)
            // Continue the exterior waterline into masked cells only for
            // mesh clipping. A point sensor always reads the actual cell.
            let j=min(box.ny-1,max(0,Int(floorf(c.highest/box.cellSize))+box.waterLayers))
            let k=box.index(i%box.nx,j,i/box.nx)
            filled[i]=cells[k].capacity>0.1 && cells[k+box.sy].capacity>0.1
        }
        for _ in 0..<4 {
            var next=filled
            for i in columns.indices where !filled[i] {
                let x=i%box.nx
                var h:Float=0,foam:Float=0,count:Float=0
                var v=V3.zero
                for j in [x>0 ? i-1:i, x<box.nx-1 ? i+1:i,i-box.nx,i+box.nx] where
                    j>=0 && j<columns.count && filled[j] {
                    h+=columns[j].elevation; v+=columns[j].velocity.vector
                    foam+=columns[j].foam;count+=1
                }
                if count>0 {
                    columns[i].elevation=h/count;columns[i].velocity=MOVector(v/count)
                    columns[i].foam=foam/count
                    next[i]=true
                }
            }
            filled=next
        }
        for i in columns.indices where !filled[i] {columns[i].elevation=0}
        self.columns=columns
        var report=state.report
        report.lowestSurface=low.isFinite ? low:0
        report.highestSurface=high.isFinite ? high:0
        report.overturningColumns=multiple
        report.maximumVorticity=curl
        self.report=report
        var ids=bed.fixed
        for id in report.bodies.keys { ids.formUnion(bed.moving[id] ?? [id]) }
        participating=ids
    }

    @inline(__always) func coordinates(_ point: SIMD2<Double>) -> V2 {
        V2(point-SIMD2(origin.x,origin.z))/box.cellSize
    }
    func covers(_ point: SIMD2<Double>) -> Bool {
        let p=coordinates(point)
        return p.x>=0 && p.y>=0 && p.x<Float(box.nx) && p.y<Float(box.nz)
    }
    func blendWeight(_ p: V2) -> Float {
        let edge=min(p.x,p.y,Float(box.nx)-p.x,Float(box.nz)-p.y)
        return softwareSmooth(0.4,2.5,edge)
    }

    struct Surface {
        let height: Float
        let slope: V2
        let velocity: V3
        let foam, mixing: Float
    }

    @inline(__always) func surface(_ p: V2, history: Float = 0) -> Surface? {
        let fade=blendWeight(p)
        guard fade>0 else {return nil}
        let q=pointwiseMin(pointwiseMax(p-0.5,.zero),V2(Float(box.nx-1),Float(box.nz-1)))
        let x=min(box.nx-2,Int(q.x)), z=min(box.nz-2,Int(q.y))
        let f=q-V2(Float(x),Float(z)), i=z*box.nx+x
        let a=columns[i],b=columns[i+1],c=columns[i+box.nx],d=columns[i+box.nx+1]
        let x0=a.elevation+f.x*(b.elevation-a.elevation)
        let x1=c.elevation+f.x*(d.elevation-c.elevation)
        let dx=(b.elevation-a.elevation)*(1-f.y)+(d.elevation-c.elevation)*f.y
        let velocity=mix(mix(a.velocity.vector,b.velocity.vector,f.x),mix(c.velocity.vector,d.velocity.vector,f.x),f.y)
        let foam0=a.foam+f.x*(b.foam-a.foam), foam1=c.foam+f.x*(d.foam-c.foam)
        return Surface(height:x0+(x1-x0)*f.y-velocity.y*min(history,0.09),
                       slope:V2(dx,x1-x0)/box.cellSize,velocity:velocity,
                       foam:foam0+(foam1-foam0)*f.y,mixing:fade)
    }

    // Interpolate between pressure samples in the same liquid. The gauge
    // pressure reaches zero at a free surface, not at the next air centre.
    private func gaugePressure(_ cell: MOCell, _ neighbour: MOCell, offset: Float,
                               physics: WorldPhysics) -> Double {
        guard cell.water > 0 else { return 0 }
        let a = cell.water / cell.capacity
        let t = abs(offset)
        let pressure: Float
        if neighbour.capacity == 0 {
            // A solid carries the load. Continue the hydrostatic gradient
            // over the last half cell without interpolating into the wall.
            pressure = cell.pressure - Float(physics.gravity) * box.cellSize * offset
        } else {
            let b = neighbour.water / neighbour.capacity
            if a >= 0.5 && b >= 0.5 {
                pressure = cell.pressure + (neighbour.pressure - cell.pressure) * t
            } else if a >= 0.5 || b >= 0.5 {
                let distance = max(0.0001, a + b - 0.5)
                let fromWet = a >= 0.5 ? t : 1 - t
                pressure = (a >= 0.5 ? cell.pressure : neighbour.pressure) * saturate(1 - fromWet / distance)
            } else {
                return 0
            }
        }
        return Double(pressure) * physics.waterDensity
    }

    func reading(at point:D3,physics:WorldPhysics) -> OceanVolumeReading? {
        let scale=box.cellSize
        let p=V3(point-origin)/scale+V3(0,Float(box.waterLayers),0)
        guard p.min()>=0,p.x<Float(box.nx),p.y<Float(box.ny),p.z<Float(box.nz) else {return nil}
        let x=Int(p.x),y=Int(p.y),z=Int(p.z), k=box.index(x,y,z)
        let f=cells[k], c=columns[x+z*box.nx]
        let u=cells[k-1].v.x, v=cells[k-box.sy].v.y, w=cells[k-box.sz].v.z
        let flow=V3(u+(f.v.x-u)*(p.x-Float(x)),v+(f.v.y-v)*(p.y-Float(y)),w+(f.v.z-w)*(p.z-Float(z)))
        let a=p.y-Float(y)-0.5, j=a<0 ? k-box.sy : k+box.sy
        let pressure=gaugePressure(f,cells[j],offset:a,physics:physics)
        return OceanVolumeReading(cell:SIMD3(Int32(x),Int32(y),Int32(z)),point:point,waterFraction:f.water,
            solidFraction:1-f.capacity,velocity:f.capacity>0 ? flow:.zero,pressure:pressure,
            bed:origin.y+Double(c.bottom),surface:origin.y+Double(c.elevation),highest:origin.y+Double(c.highest),
            foam:c.foam,vorticity:c.vorticity,convergence:c.convergence,breaking:c.breaking,layers:Int(c.layers))
    }

    func contact(at p: D3, physics: WorldPhysics) -> FluidContact? {
        guard let r=reading(at:p,physics:physics),r.waterFraction>0.001 else {return nil}
        let y=Int(r.cell.y)
        let low=origin.y+Double(y-box.waterLayers)*Double(box.cellSize)
        let a=min(1,r.waterFraction/max(0.0001,1-r.solidFraction))
        let k=box.index(Int(r.cell.x),y,Int(r.cell.z))
        let above=cells[k+box.sy]
        guard above.water>0.01 || p.y<low+Double(a*box.cellSize) else { return nil }
        var top=low+Double(a*box.cellSize)
        for j in (y+1)..<box.ny {
            let next=cells[k+(j-y)*box.sy]
            if next.water<=0.001 {break}
            top+=Double(next.water/max(0.0001,next.capacity)*box.cellSize)
        }
        return FluidContact(kind:.ocean,entity:nil,depth:max(0,Float(top-p.y)),velocity:r.velocity,
                            density:physics.waterDensity,gravity:physics.gravity,
                            surfaceTension:physics.interfaceTension,dynamicViscosity:physics.dynamicViscosity,
                            pressure:r.pressure)
    }
}

extension Game {
    /// The mass carried by a staggered face is half the liquid on
    /// either side. Normalize each component against its own support.
    func injectOceanMomentum(_ point:D3,momentum:D3,radius:Float) -> Bool {
        guard let ocean=liveOcean,let grid=oceanGrid,var state=oceanState else { return false }
        let box=grid.bed.box
        let p=V3(point-grid.bed.origin)/box.cellSize+V3(0,Float(box.waterLayers),0)
        // Fluid contact also covers the analytic far sea, which has no face masses.
        guard p.min()>=0, p.x<Float(box.nx), p.y<Float(box.ny), p.z<Float(box.nz) else { return false }
        let r=max(1.5,radius/box.cellSize)
        let base=physics.waterDensity*pow(Double(box.cellSize),3)
        let delta=[1,box.sy,box.sz]
        var weights=[(Int,V3)](), mass=D3.zero
        for y in max(0,Int(p.y-r))...min(box.ny-1,Int(p.y+r)) {
            for z in max(0,Int(p.z-r))...min(box.nz-1,Int(p.z+r)) {
                for x in max(0,Int(p.x-r))...min(box.nx-1,Int(p.x+r)) {
                    let i=box.index(x,y,z),a=state.cells[i]
                    guard a.capacity>0 else { continue }
                    let d=V3(Float(x),Float(y),Float(z))+0.5-p
                    var weight=V3.zero
                    for axis in 0..<3 {
                        let b=state.cells[i+delta[axis]]
                        if b.capacity==0 || a.water+b.water==0 {continue}
                        var arm=d
                        arm[axis]+=0.5
                        let k=saturate(1-dot(arm,arm)/(r*r))
                        weight[axis]=k*k
                        mass[axis]+=0.5*base*Double((a.water+b.water)*k*k)
                    }
                    if weight != .zero {weights.append((i,weight))}
                }
            }
        }
        var increment=V3.zero
        for axis in 0..<3 where momentum[axis] != 0 {
            guard mass[axis]>0 else { return false }
            increment[axis]=Float(momentum[axis]/mass[axis])
        }
        guard length(increment)<box.cellSize*480 else {return false}
        for (i,w) in weights {state.cells[i].v=MOVector(state.cells[i].v.vector+increment*w)}
        var tally=MOStatistics()
        mo_moments(box.parameters(ocean),state.cells,&tally)
        state.report.momentum=D3(tally.momentum.vector)
        state.report.kineticEnergy=tally.kineticEnergy
        state.report.peakSpeed=tally.peakSpeed
        state.edited=true
        oceanState=state
        oceanFrame=OceanVolumeFrame(state,bed:grid.bed,ocean:ocean)
        invalidateOceanFrame()
        wakePhysics()
        return true
    }

    func prepareOceanVolume(advance: Bool) {
        guard let ocean=environment.ocean, let box=ocean.volume, box.isValid else {return}
        if oceanGrid==nil { oceanGrid=OceanGrid(OceanBed(self,sea:ocean,box:box),sea:ocean) }
        guard let grid=oceanGrid else {return}
        if oceanState==nil || advance {
            oceanState=grid.solve(self,sea:ocean,prior:oceanState,advance:advance)
        }
        if let state=oceanState {
            oceanFrame=OceanVolumeFrame(state,bed:grid.bed,ocean:ocean)
        }
    }
    var liveOcean: Ocean? {
        guard var ocean=environment.ocean else { return nil }
        if ocean.volume != nil {
            if oceanFrame==nil { prepareOceanVolume(advance:false) }
            ocean.field3D=oceanFrame
        }
        return ocean
    }
    public func oceanVolumeReport() -> OceanVolumeReport? { liveOcean?.field3D?.report }
    public func oceanVolumeSample(at point:D3) -> OceanVolumeReading? {
        liveOcean?.field3D?.reading(at:point,physics:physics)
    }
}

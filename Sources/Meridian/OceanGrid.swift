import Foundation
import COcean

/// Only accepted conserved state and the last mechanical report are
/// checkpointed. Pressure scratch and the voxelized scene are rebuildable.
struct OceanGridState: Codable, Sendable {
    var cells: [MOCell]
    var report: OceanVolumeReport
    var edited = false

    private enum CodingKeys: String,CodingKey { case cells, report, edited }
    init(cells: [MOCell], report: OceanVolumeReport) { self.cells=cells; self.report=report }

    init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        report=try c.decode(OceanVolumeReport.self,forKey:.report)
        edited=try c.decodeIfPresent(Bool.self,forKey:.edited) ?? false
        let blob=try c.decode(Data.self,forKey:.cells)
        let stride=MemoryLayout<MOCell>.stride
        guard blob.count%stride==0,blob.count/stride<=OceanVolume.maximumCells*3 else { throw SceneError.invalidSnapshot(reason: "The saved ocean volume cells have the wrong size") }
        cells=Array(repeating:MOCell(),count:blob.count/stride)
        _=cells.withUnsafeMutableBytes { blob.copyBytes(to:$0) }
    }
    func encode(to encoder: Encoder) throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(report,forKey:.report)
        if edited {try c.encode(true,forKey:.edited)}
        try cells.withUnsafeBytes { try c.encode(Data($0),forKey:.cells) }
    }
    func valid(_ box: OceanVolume, at tick: Int) -> Bool {
        guard report.cells==box.cells, report.cellSize==box.cellSize, report.tick==tick,
              report.steps>=0, report.steps<=tick, cells.count==box.storageCount else {return false}
        return cells.allSatisfy {
            (0...1).contains($0.capacity) && (0...$0.capacity).contains($0.water) && (0...1).contains($0.foam) &&
                abs($0.pressure)<1e8 && length($0.v.vector)<10000
        }
    }
}

private struct OceanHulls {
    var solids=[MOHull](), rings=[MORing](), names=[String]()
    var owners=[String:String]()

    init(_ game: Game, bed: OceanBed) {
        let box=bed.box, size=box.span
        for id in bed.moving.keys.sorted() {
            guard let e=game.worldEntity(id), let body=e.body,body.displacesWater else { continue }
            let b=RigidBody(e), local=e.position-bed.origin
            let reach=b.half.norm
            guard min(local.x,local.z,Double(size.x)-local.x,Double(size.y)-local.z)>reach,
                  local.y+reach > -Double(box.depth),
                  local.y-reach < Double(box.ny-box.waterLayers)*Double(box.cellSize) else { continue }
            // A finite basin takes precedence over an ocean at the same XZ.
            if game.basinBelow(e.position,clearance:reach) != nil { continue }
            let full=body.displacedMass(scale:e.scale,in:game.physics)/game.physics.waterDensity
            guard full>0 else { continue }
            let parent=Int32(solids.count)
            for member in [id]+bed.moving[id]!.filter({$0 != id}) {
                guard let part=game.worldEntity(member), let tag=bed.tags[member], part.hidden != true else {continue}
                let axes=Basis(part), offset=part.position-e.position
                let ring=Int32(rings.count)
                var factor: Float=1
                let half=part.visualScale*0.5
                if let shape=game.shapes[part.mesh],shape.kind=="lathe",shape.edits==nil {
                    var sum=0.0
                    for (p,q) in zip(shape.profile,shape.profile.dropFirst()) {
                        sum+=Double(q.y-p.y)*Double(p.x*p.x+p.x*q.x+q.x*q.x)
                    }
                    let volume=abs(sum)*Double.pi/3*Double(8*half.x*half.y*half.z)
                    if volume>0 {
                        rings += shape.profile.map { MORing(radius:$0.x,height:$0.y) }
                        if member==id { factor=Float(min(1,full/volume)) }
                    }
                } else if member==id { factor=body.displacement ?? 1 }
                let spin=b.motion.angular
                let shape=MOHull(center:MOVector(V3(part.position-bed.origin)),axisX:MOVector(V3(axes.x)),
                    axisY:MOVector(V3(axes.y)),axisZ:MOVector(V3(axes.z)),half:MOVector(half),
                    linear:MOVector(V3(b.motion.velocity(at:offset))),angular:MOVector(V3(spin)),
                    inverseMoments:MOVector(V3(b.inverseMoments)),inverseMass:Float(b.inverseMass),
                    ballast:(body.ballast ?? 0)*Float(b.radius>0 ? b.radius:b.half.y),drag:body.effectiveWaterDrag,
                    volumeScale:factor,displacement:Float(full),owner:tag,parent:parent,
                    sphere:body.shape == .sphere && member==id ? 1:0,ringStart:ring,ringCount:Int32(rings.count)-ring)
                solids.append(shape)
                names.append(member)
                owners[member]=id
            }
        }
    }
}

/// This scratch space belongs to one simulation. Preview forks share
/// immutable arrays, never scratch, native pointers or time advancement.
final class OceanGrid {
    let bed: OceanBed
    private let scratch: OpaquePointer

    init?(_ bed: OceanBed, sea: Ocean) {
        self.bed=bed
        guard let workspace=mo_create(bed.box.parameters(sea)) else { return nil }
        scratch=workspace
    }

    deinit { mo_destroy(scratch) }

    func solve(_ game: Game, sea: Ocean, prior: OceanGridState?, advance: Bool) -> OceanGridState {
        let box=bed.box
        let current=game.tick
        let g=box.parameters(sea,weather:game.currentEnvironment.weather?.wind ?? .zero)
        let members=OceanHulls(game,bed:bed)
        let waves=box.forcing(sea,tick:current)
        var values=prior?.cells ?? [MOCell](repeating:MOCell(),count:box.storageCount)
        var tally=MOStatistics()
        var reactions=[MOReaction](repeating:MOReaction(),count:members.solids.count)
        var hits=[MOImpact](repeating:MOImpact(),count:bed.owners.count)
        if prior==nil {
            mo_initialize(scratch,g,&values,bed.cells,waves,Int32(waves.count),members.solids,Int32(members.solids.count),
                          members.rings,box.startAtRest ? 1:0)
        }
        if advance {
            mo_advance(scratch,g,&values,bed.cells,waves,Int32(waves.count),members.solids,Int32(members.solids.count),
                       members.rings,bed.materials,Int32(bed.materials.count),&reactions,&hits,Float(Game.timeStep),&tally)
        } else {
            mo_moments(g,values,&tally)
            tally.waterBefore=tally.waterAfter
        }
        var bodies=[String:OceanBodyResponse]()
        for (i,hull) in members.solids.enumerated() where hull.parent==i && advance {
            let load=reactions[i], id=members.names[i]
            let volume=Double(load.displacedVolume)
            let r=volume>0 ? 1/volume : 0
            bodies[id]=OceanBodyResponse(impulse:D3(load.impulse.vector),angularImpulse:D3(load.torque.vector),
                center:bed.origin+D3(hull.center.vector)+D3(load.wetMoment.vector)*r,current:D3(load.flowMoment.vector)*r,
                displacedVolume:volume,fraction:min(1,volume/Double(hull.displacement)),
                buoyantForce:Double(load.hydrostaticImpulse)/Game.timeStep,surface:sea.level+Double(load.surface),
                wetArea:Double(load.wettedArea)/Double(max(1,tally.substeps)))
        }
        var contacts=[OceanVolumeImpact]()
        for (i,event) in hits.enumerated() where event.energy>1e-12 && event.impulse>0 {
            let name=bed.owners[i]
            let normal=event.direction.vector
            contacts.append(OceanVolumeImpact(entity:name.isEmpty ? nil:name,body:members.owners[name],
                point:bed.origin+D3(event.moment.vector)/event.energy,momentum:D3(event.momentum.vector),
                normal:length(normal)>0.0000001 ? normalized(normal) : V3(0,1,0),
                joules:event.energy,impulse:event.impulse,volume:event.volume,depth:event.depthMoment/event.energy))
        }
        let boundary=(prior?.report.boundaryVolume ?? 0)+tally.boundaryVolume
        let initial=prior?.report.initialVolume ?? tally.waterBefore
        let report=OceanVolumeReport(tick:current+(advance ? 1:0),steps:(prior?.report.steps ?? 0)+(advance ? 1:0),
            cells:box.cells,cellSize:box.cellSize,waterVolume:tally.waterAfter,initialVolume:initial,
            boundaryVolume:boundary,volumeError:tally.waterAfter-initial-boundary,
            kineticEnergy:tally.kineticEnergy,turbulentLoss:tally.turbulentLoss,wallLoss:tally.wallLoss,
            windWork:tally.windWork,momentum:D3(tally.momentum.vector),peakSpeed:tally.peakSpeed,courant:tally.peakCourant,
            rmsDivergence:tally.rmsDivergence,maximumDivergence:tally.maxDivergence,substeps:Int(tally.substeps),
            constrainedSteps:Int(tally.constrainedSteps),wetCells:Int(tally.wetCells),surfaceCells:Int(tally.surfaceCells),
            detachedCells:Int(tally.isolatedCells),overturningColumns:0,lowestSurface:0,highestSurface:0,maximumVorticity:0,
            bodies:bodies,impacts:contacts)
        return OceanGridState(cells:values,report:report)
    }
}

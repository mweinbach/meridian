import Foundation
import COcean

/// Fixed bathymetry and obstruction volumes, independent of the camera,
/// visibility LOD, sampled wave phase and pressure solve.
struct OceanBed {
    let box: OceanVolume
    let origin: D3
    var cells: [MOBed]
    var owners = [String]()
    var tags = [String:Int32]()
    var materials = [MOMaterial]()
    var fixed = Set<String>()
    var moving = [String:[String]]()

    init(_ game: Game, sea: Ocean, box: OceanVolume) {
        self.box=box
        origin=box.origin(sea.level)
        cells=Array(repeating:MOBed(capacity:0,owner:-1),count:box.storageCount)
        _ = register("",.preset(.stone))
        let dx=box.cellSize
        for z in 0..<box.nz {
            for x in 0..<box.nx {
                let u=(Float(x)+0.5)/Float(box.nx), v=(Float(z)+0.5)/Float(box.nz)
                var d=box.bed?.depth(u:u,v:v) ?? box.depth
                if let height=game.groundHeight(x:origin.x+Double(dx)*(Double(x)+0.5),
                                                z:origin.z+Double(dx)*(Double(z)+0.5)) {
                    d=min(d,Float(sea.level-height))
                }
                let bottom=Float(box.waterLayers)-d/dx
                for y in 0..<box.ny {
                    cells[box.index(x,y,z)]=MOBed(capacity:saturate(Float(y+1)-bottom),owner:0)
                }
            }
        }
        let roots=Set(box.bedMeshes ?? [])
        let mid=V3(box.span.x*0.5,0,box.span.y*0.5)
        for id in game.orderedIDs {
            guard let local=game.entities[id],local.hidden != true,!local.isFluid,local.cloth==nil,
                  local.garment==nil,local.hair==nil,local.body?.kind != .trigger,
                  (local.alphaCutoff ?? 0)==0 else { continue }
            if let owner=Physics.dynamicOwner(local,in:game.entities) {
                guard game.entities[owner]?.body?.displacesWater==true,
                      owner==id || (game.physicalMaterialName(of:local) != nil && game.shapes[local.mesh]?.kind=="lathe")
                else { continue }
                moving[owner,default:[]].append(id)
                _ = register(id,game.physicalMaterial(of:local))
                continue
            }
            let structural=roots.contains(id) || local.collides || game.physicalMaterialName(of:local) != nil ||
                local.vibration != nil || game.surfaceTag(of:local) != nil
            guard structural, game.isFixedShore(local), let entity=game.worldEntity(id),entity.hidden != true,
                  game.surfaceTag(of:entity) != .water else { continue }
            if let bounds=game.shellBounds(entity.mesh) {
                let p=entity.position-origin+Basis(entity).rotate(D3((bounds.low+bounds.high)*entity.visualScale*0.5))
                let radius=Double(length((bounds.high-bounds.low)*entity.visualScale))*0.5
                if abs(p.x-Double(mid.x))>Double(mid.x)+radius || abs(p.z-Double(mid.z))>Double(mid.z)+radius ||
                    p.y+radius < -Double(box.depth) || p.y-radius > Double(box.ny-box.waterLayers)*Double(dx) { continue }
            }
            let draws: [Draw]
            if let mesh=game.assets.meshes[entity.mesh] {
                draws=[game.draw(entity,mesh:mesh,material:Material(),part:0,eye:origin)]
            } else if game.assets.models[entity.mesh] != nil {
                draws=game.draws(for:entity,eye:origin,fovY:nil,liquidQuality:nil)
            } else { continue }
            let key=register(id,game.physicalMaterial(of:entity))
            for draw in draws where draw.material.kind == .standard && draw.material.alphaCutoff==0 {
                if insert(draw,tag:key,ground:roots.contains(id)) { fixed.insert(id) }
            }
        }
    }

    @discardableResult private mutating func register(_ id:String,_ m:PhysicalMaterial) -> Int32 {
        if let key=tags[id] { return key }
        let key=Int32(owners.count)
        owners.append(id)
        tags[id]=key
        materials.append(MOMaterial(friction:Float(m.friction),roughness:Float(m.roughness),porosity:Float(m.porosity)))
        return key
    }

    /// Cast a 3x3 grid of vertical sample lines through each footprint.
    /// Pairing sorted intersections retains gaps under braces and overhangs.
    /// A seabed mesh instead fills downward from its highest triangle.
    private mutating func insert(_ draw: Draw, tag: Int32, ground: Bool) -> Bool {
        let sub=3, width=box.nx*sub, height=box.nz*sub, scale=Float(sub)/box.cellSize
        let mesh=draw.mesh
        let points=mesh.vertices.map { draw.transform($0.position)*scale }
        var cuts=[Int:[Float]]()
        for i in stride(from:0,to:mesh.indices.count,by:3) {
            let p=points[Int(mesh.indices[i])],q=points[Int(mesh.indices[i+1])],r=points[Int(mesh.indices[i+2])]
            let lo=pointwiseMin(p,pointwiseMin(q,r)),hi=pointwiseMax(p,pointwiseMax(q,r))
            if hi.x<0 || hi.z<0 || lo.x>Float(width) || lo.z>Float(height) { continue }
            let x0=Int(ceilf(max(0,lo.x-0.5))),x1=Int(floorf(min(Float(width-1),hi.x-0.5)))
            let z0=Int(ceilf(max(0,lo.z-0.5))),z1=Int(floorf(min(Float(height-1),hi.z-0.5)))
            let a=q-p,b=r-p,area=a.x*b.z-a.z*b.x
            guard x0<=x1,z0<=z1,abs(area)>1e-9 else { continue }
            for z in z0...z1 {
                let v=Float(z)+0.5-p.z
                for x in x0...x1 {
                    let u=Float(x)+0.5-p.x
                    let s=(u*b.z-v*b.x)/area,t=(v*a.x-u*a.z)/area
                    guard min(s,t) >= -0.00001, s+t<=1.00001 else { continue }
                    let y=(p.y+s*a.y+t*b.y)/Float(sub)+Float(box.waterLayers)
                    cuts[z*width+x,default:[]].append(y)
                }
            }
        }
        var occupied=[Int:Float]()
        for key in cuts.keys.sorted() {
            let x=key%width/sub,z=key/width/sub
            var values=[Float]()
            for v in cuts[key]!.sorted() where v-(values.last ?? -.infinity)>0.0001 { values.append(v) }
            if ground { values=[0,values.last!] }
            if values.count==1 {
                // Open plates still have two sides. Resolve a thin baffle
                // over half a cell rather than filling the water below it.
                values=[values[0]-0.25,values[0]+0.25]
            }
            for j in stride(from:0,to:values.count-1,by:2) {
                let low=min(Float(box.ny),max(0,values[j]))
                let high=min(Float(box.ny),max(0,values[j+1]))
                guard low<high else { continue }
                for y in Int(low)..<Int(ceilf(high)) {
                    let length=min(high,Float(y+1))-max(low,Float(y))
                    occupied[box.index(x,y,z),default:0]+=length/Float(sub*sub)
                }
            }
        }
        for (i,cover) in occupied {
            let porosity=cover>0.999 ? Float(0) : 1-cover
            if porosity<cells[i].capacity { cells[i]=MOBed(capacity:porosity,owner:tag) }
        }
        return !occupied.isEmpty
    }
}

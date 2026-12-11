import Foundation
import COcean

extension OceanVolumeFrame {
    /// One indexed surface through the full water/air boundary. The outer
    /// ring of the dual grid is reused by the distant wave mesh, so no
    /// heightfield spans a void below a crest and no seam can open.
    func mesh(for field:WaveField,contact:OceanContact?) -> Mesh {
        let data=mo_surface(box.parameters(field.sea),cells,columns)
        defer {mo_free_surface(data)}
        let n=Int(data.borderCount)
        var mesh=MeshBuilder(vertices:Int(data.vertexCount)+n*50, triangles:Int(data.indexCount)/3+n*100)
        let shift=V2(SIMD2(origin.x,origin.z)-field.anchor)
        let offset=V3(shift.x,0,shift.y)
        for p in UnsafeBufferPointer(start:data.vertices,count:Int(data.vertexCount)) {
            let normal=p.normal.vector
            let foam=saturate(p.foam+0.32*p.crest)
            mesh.vertices.append(Vertex(position:p.position.vector+offset,normal:normal,uv:V2(foam,0)))
        }
        mesh.indices.append(contentsOf:UnsafeBufferPointer(start:data.indices,count:Int(data.indexCount)))
        guard n>0 else { return mesh.build() }
        var previous=Array(UnsafeBufferPointer(start:data.border,count:n))
        let center=box.span*0.5+shift
        let radii=box.span*0.5-box.cellSize
        let edge=previous.map { index in
            let v=mesh.vertices[Int(index)].position
            return (V2(v.x,v.z)-center)/radii
        }
        let distance=length(V3(center.x,0,center.y))
        let near=min(14,max(0,distance-min(radii.x,radii.y)))
        var extra:Float=0
        
        while extra<760+distance {
            let width=box.cellSize + 0.126*max(0,extra-near)
            extra+=width
            let start=UInt32(mesh.vertices.count)
            for j in 0..<n {
                let point=center+edge[j]*(radii+extra)
                let sample=field.sample(point,footprint:width)
                var h=Float(sample.elevation-field.sea.level)
                var normal=sample.normal
                if let contact {
                    let change=contact.displacement(at:point)
                    h+=change.height
                    normal=normalized(normal-V3(change.slope.x,0,change.slope.y)*normal.y)
                }
                mesh.vertices.append(Vertex(position:V3(point.x,h,point.y),normal:normal,uv:V2(sample.crest,0)))
            }
            for j in 0..<n {
                let next=(j+1)%n
                mesh.quad(previous[j],start+UInt32(j),start+UInt32(next),previous[next])
            }
            for j in 0..<n {previous[j]=start+UInt32(j)}
        }
        return mesh.build()
    }
}

import Foundation

extension Model {
    /// A refined rig keeps the original vertices in front of the edge
    /// samples. Only the draw pose may use the control triangles. Queries,
    /// morphs, joint sampling and the simulation retain the full source.
    struct ControlPose: Sendable {
        let parts: [Part]
        let refinements: [RigRefinement?]
        private var limits = [(center: V3, error: Float)]()

        init?(_ input: [Part], refinements: [RigRefinement?]) {
            guard refinements.contains(where: { $0 != nil }) else { return nil }
            self.refinements = refinements
            var reduced = input
            for (i, part) in input.enumerated() {
                guard let refinement = refinements[i] else { continue }
                let count = refinement.baseCount, v = part.mesh.vertices, t = refinement.triangles
                var coarse = [UInt32](), error2: Float = 0
                coarse.reserveCapacity(t.count / 4)
                for (k,edge) in refinement.edges.enumerated() {
                    let p = (v[edge.a].position + v[edge.b].position) * 0.5
                    let delta = v[count+k].position - p
                    error2 = max(error2, dot(delta,delta))
                }
                for k in stride(from: 0, to: t.count, by: 12) {
                    coarse.append(t[k]); coarse.append(t[k+4]); coarse.append(t[k+8])
                }
                let mesh = Mesh(vertices: Array(v.prefix(count)), indices: coarse)
                reduced[i] = Part(mesh: mesh, material: part.material, materialName: part.materialName)
                limits.append(((mesh.bounds.low + mesh.bounds.high) * 0.5, sqrtf(error2)))
            }
            parts = reduced
        }

        /// Decide before skinning. Use the largest rest-pose deviation
        /// across the whole rig so adjacent material panels switch together.
        /// One unit is the angle of a pixel on a 1080-line reference view.
        func fits(_ entity: Entity, eye: D3, fovY: Float, tolerance: Float) -> Bool {
            guard tolerance > 0 else { return false }
            let frame = Basis(entity), scale = entity.visualScale
            let angular = Double(tanf(fovY * 0.5) * tolerance / 540)
            let stretch = Double(max(abs(scale.x), abs(scale.y), abs(scale.z)))
            for part in limits {
                let position = entity.position + frame.rotate(D3(part.center * scale))
                if Double(part.error) * stretch > (position - eye).norm * angular { return false }
            }
            return true
        }
    }
}

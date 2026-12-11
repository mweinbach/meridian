import Foundation

extension BreakerFlow.Spill {
    /// Particle order is from oldest (lowest) to youngest. A complete
    /// stream needs consecutive releases and no reversal of its tangent.
    func follows(_ older: Self) -> Bool {
        guard tick == older.tick + 1 else { return false }
        let gap = older.position-position
        let speed = length(velocity)
        return length(gap) < 0.023+speed*0.026 && dot(velocity,gap) > -0.008*speed
    }
}

extension BreakerBed {
    /// Partition the existing discharge into thin sheets and the jets
    /// that bound them. Return the depth assigned to each stream so the
    /// renderer cannot draw its entire volume again as a round jet.
    func membranes(_ spills: [BreakerFlow.Spill], into mesh: inout MeshBuilder) -> [Float] {
        struct Span {
            var tick: Int32 = -1
            var edge: UInt32 = 0
            var depth: Float = 0
            var opacity: Float = 0
            var connected = false
        }
        let n = Self.side, count = heights.count
        var last = [Int32](repeating:-1,count:count)
        var previous = [Int32](repeating:-1,count:spills.count)
        var used = [Float](repeating:0,count:spills.count)
        var spans = [Span](repeating:Span(),count:4*count)
        let offsets = [1,n,n-1,n+1]
        var start = 0
        while start < spills.count {
            let tick = spills[start].tick
            var end = start
            // The second transport pass can release a lower-indexed cell
            // after its neighbour. Resolve all sources before pairing them.
            while end < spills.count && spills[end].tick == tick {
                let drop = spills[end]
                if drop.form == .sheet {
                    let j = Int(last[drop.cell])
                    if j >= 0 && drop.follows(spills[j]) { previous[end] = Int32(j) }
                    last[drop.cell] = Int32(end)
                }
                end += 1
            }
            for i in start..<end where spills[i].form == .sheet {
                let a = spills[i], x = a.cell
                for (lane,offset) in offsets.enumerated() {
                    let y = x-offset, j = Int(last[y])
                    guard j >= 0, spills[j].tick == tick, owner[x] == owner[y],
                          abs(heights[x]-heights[y]) <= Self.stepHeight else { continue }
                    if lane >= 2 {
                        // Only bridge a diagonal if one of its two faces
                        // connects the same ledge. A discharging corner
                        // already contributes a pair of orthogonal films.
                        func connected(_ k: Int) -> Bool {
                            owner[k] == owner[x] && abs(heights[x]-heights[k]) <= Self.stepHeight &&
                                abs(heights[y]-heights[k]) <= Self.stepHeight
                        }
                        func emitting(_ k: Int) -> Bool {
                            let index = Int(last[k])
                            return index >= 0 && spills[index].tick == tick
                        }
                        guard connected(x-n) || connected(y+n),
                              !emitting(x-n), !emitting(y+n) else { continue }
                    }
                    let b = spills[j], gap = a.position-b.position
                    let rest = lane < 2 ? cell : cell*Float(2).squareRoot()
                    let stretch = length(gap)/rest
                    let coherence = 1-softwareSmooth(1.2,3.6,stretch)
                    guard coherence > 0 else { continue }
                    let flow = 0.5*(a.velocity+b.velocity)
                    let surface = cross(flow,gap)
                    let swept = length(surface)
                    guard swept > 0.00001 else { continue }
                    // Each source lends at most 1/8 of its parcel to any
                    // of its eight neighbours. Q / (width × speed) gives
                    // sheet thickness perpendicular to the moving face.
                    let depth = 0.25*min(a.depth,b.depth)*coherence
                    // A triangular section falls to zero at each strand.
                    // At the ridge it is twice the mean thickness.
                    let thickness = 2*depth*cell*cell*60 / max(swept,0.35*rest)
                    let air = min(1,0.5*(a.air+b.air))
                    let opacity = 0.60*(1-expf(-(22+35*air)*thickness))
                    guard opacity > 0.012 else { continue }
                    let normal = surface/swept
                    let k = x+lane*count, prior = spans[k]
                    let linked = Int(prior.tick)+1 == tick && previous[i] >= 0 && previous[j] >= 0 &&
                        dot(mesh.vertices[Int(prior.edge)].normal,normal) > 0
                    let edge = UInt32(mesh.vertices.count)
                    let uv = V2(0,0.49+0.44*air)
                    // The thicker stream carries the interior ridge with it.
                    // Leave both sides transparent, including a broken flank.
                    let ridge = mix(a.position,b.position,0.5+0.22*(b.depth-a.depth)/(a.depth+b.depth))
                    mesh.vertices.append(Vertex(position:a.position,normal:normal,uv:uv))
                    mesh.vertices.append(Vertex(position:ridge,normal:normal,uv:uv))
                    mesh.vertices.append(Vertex(position:b.position,normal:normal,uv:uv))
                    if linked {
                        // A torn sheet terminates at transparent edges.
                        // Test both streams before filling its middle.
                        if prior.connected {
                            mesh.vertices[Int(prior.edge)+1].uv.x = prior.opacity
                            used[Int(previous[i])] += prior.depth*0.5
                            used[Int(previous[j])] += prior.depth*0.5
                        }
                        mesh.quad(prior.edge,edge,edge+1,prior.edge+1)
                        mesh.quad(prior.edge+1,edge+1,edge+2,prior.edge+2)
                    }
                    spans[k] = Span(tick:Int32(tick),edge:edge,depth:depth,opacity:opacity,connected:linked)
                }
            }
            start = end
        }
        return used
    }
}

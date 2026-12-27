/// One RG16F texture for both the page table and filtered voxel data. This
/// preserves the existing eight texture bindings on every Metal renderer.
struct SmokeBrickAtlas {
    let width, height, depth: Int
    let data: [UInt16]

    init?(_ storage: RenderVolumeStorage) {
        guard let map = storage.bricks else { return nil }
        let mask = map.halo()
        let active = mask.count(where: { $0 })
        guard active > 0 else { return nil }
        let columns = min(16, active)
        let rows = min(16, (active + columns - 1) / columns)
        let layers = (active + columns * rows - 1) / (columns * rows)
        // 8^3 interior plus one voxel on each side for hardware trilinear
        // filtering. The leading slices hold a linear directory of brick IDs.
        let width = columns * 10, height = rows * 10
        let plane = width * height
        let header = (mask.count + plane - 1) / plane
        let depth = header + layers * 10
        // Never stage a bigger upload for a busy or thin domain.
        guard width * height * depth * 2 < storage.data.count else { return nil }
        let nx = storage.gridNX, ny = storage.gridNY, nz = storage.gridNZ
        var out = [UInt16](repeating: 0, count: 2 * plane * depth)
        var slot = 0
        for b in mask.indices where mask[b] {
            // Two numerically exact half-floats. Zero denotes an absent brick.
            out[b * 2] = VolumeHalf.pack(Float(1 + slot % 1024))
            out[b * 2 + 1] = VolumeHalf.pack(Float(slot / 1024))
            let srcX = (b % map.bx) * 8 - 1
            let srcY = ((b / map.bx) % map.by) * 8 - 1
            let srcZ = (b / (map.bx * map.by)) * 8 - 1
            let dstX = (slot % columns) * 10
            let dstY = ((slot / columns) % rows) * 10
            let dstZ = header + slot / (columns * rows) * 10
            for k in 0..<10 {
                let z = min(nz - 1, max(0, srcZ + k))
                for j in 0..<10 {
                    let y = min(ny - 1, max(0, srcY + j))
                    let src = (z * ny + y) * nx
                    let dst = (dstZ + k) * plane + (dstY + j) * width + dstX
                    for i in 0..<10 {
                        let from = (src + min(nx - 1, max(0, srcX + i))) * 2
                        out[(dst + i) * 2] = storage.data[from]
                        out[(dst + i) * 2 + 1] = storage.data[from + 1]
                    }
                }
            }
            slot += 1
        }
        self.width = width
        self.height = height
        self.depth = depth
        self.data = out
    }
}

#if canImport(MetalKit)
import MetalKit

/// One copy of a live mesh's pages on the GPU, with the version of each
/// page it holds. Bringing it up to a snapshot copies the pages whose
/// version differs and nothing else, whatever happened in between: a frame
/// that was skipped, an undo, or a stroke this copy never saw.
final class MetalLiveCopy {
    private(set) var vertices: (any MTLBuffer)?
    private(set) var indices: (any MTLBuffer)?
    private(set) var tints: (any MTLBuffer)?
    private(set) var edges: (any MTLBuffer)?
    private var vertexVersions = [UInt64](), indexVersions = [UInt64]()
    private var tintVersions = [UInt64](), edgeVersions = [UInt64]()
    /// The snapshot this copy was last brought up to, within one frame.
    fileprivate var holder: ObjectIdentifier?
    fileprivate var used = true

    /// Copies the pages of `pages` whose version differs from `seen` into
    /// `buffer`, each page at its place, and returns the bytes copied. The
    /// buffer is made, or made again with room to grow, when it is too
    /// small; every page is then copied.
    private static func bring<T>(_ buffer: inout (any MTLBuffer)?, _ seen: inout [UInt64], to pages: [[T]],
                                 versions: [UInt64], page: Int, device: any MTLDevice) throws -> Int {
        let stride = MemoryLayout<T>.stride, block = page * stride
        guard !pages.isEmpty else { return 0 }
        let needed = (pages.count - 1) * block + pages[pages.count - 1].count * stride
        if (buffer?.length ?? 0) < needed {
            // Room for a quarter more, so a surface that grows a little at a
            // time is not copied whole on every stroke.
            let length = (needed + needed / 4 + 65535) & ~65535
            guard length <= device.maxBufferLength,
                  let made = device.makeBuffer(length: length, options: [.storageModeShared, .cpuCacheModeWriteCombined])
            else { throw MetalFailure("Cannot allocate \(length) bytes for a live mesh") }
            buffer = made
            seen.removeAll(keepingCapacity: true)
        }
        if seen.count > pages.count { seen.removeLast(seen.count - pages.count) }
        while seen.count < pages.count { seen.append(0) }
        let target = buffer!.contents()
        var copied = 0
        for i in pages.indices where seen[i] != versions[i] {
            pages[i].withUnsafeBytes { bytes in
                (target + i * block).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                copied += bytes.count
            }
            seen[i] = versions[i]
        }
        return copied
    }

    /// Brings every buffer up to `snapshot` and returns the bytes copied.
    fileprivate func bring(to snapshot: LiveSnapshot, device: any MTLDevice) throws -> Int {
        let size = LiveMesh.pageSize, faces = snapshot.faces
        var copied = try Self.bring(&vertices, &vertexVersions, to: snapshot.points, versions: snapshot.versions,
                                    page: size, device: device)
        copied += try Self.bring(&indices, &indexVersions, to: faces.pages, versions: faces.versions,
                                 page: size * 3, device: device)
        if snapshot.tints.isEmpty {
            tints = nil
            tintVersions = []
        } else {
            copied += try Self.bring(&tints, &tintVersions, to: snapshot.tints, versions: snapshot.tintVersions,
                                     page: size, device: device)
        }
        if faces.edges.isEmpty {
            edges = nil
            edgeVersions = []
        } else {
            copied += try Self.bring(&edges, &edgeVersions, to: faces.edges, versions: faces.edgeVersions,
                                     page: size, device: device)
        }
        return copied
    }
}

/// The copies of live meshes that one submission in flight draws from. A
/// renderer keeps one of these for each submission it lets run at once and
/// writes to it only when the submission that last drew from it is done,
/// so a page is never changed under the GPU.
final class MetalLiveBuffers {
    private var copies = [ObjectIdentifier: [MetalLiveCopy]]()
    /// The live meshes kept alive while their identity is a key.
    private var owners = [ObjectIdentifier: LiveMesh.Identity]()
    /// Bytes copied to the GPU since `endFrame`, for measurement.
    private(set) var copied = 0
    /// Bytes copied in the last frame that ended.
    private(set) var lastCopied = 0

    func resource(for mesh: Mesh, device: any MTLDevice) throws -> MetalMesh? {
        guard let snapshot = mesh.live, snapshot.faces.triangleCount > 0 else { return nil }
        let key = ObjectIdentifier(snapshot.identity), holder = ObjectIdentifier(snapshot)
        owners[key] = snapshot.identity
        var list = copies[key] ?? []
        // Two states of one live mesh in a single frame, such as a stroke
        // beside its undo, each need a copy of their own.
        let copy: MetalLiveCopy
        if let held = list.first(where: { $0.holder == holder }) {
            copy = held
        } else {
            if let free = list.first(where: { $0.holder == nil }) {
                copy = free
            } else {
                copy = MetalLiveCopy()
                list.append(copy)
                copies[key] = list
            }
            copied += try copy.bring(to: snapshot, device: device)
            copy.holder = holder
        }
        copy.used = true
        guard let vertices = copy.vertices, let indices = copy.indices else { return nil }
        return MetalMesh(vertices: vertices, indices: indices, tints: copy.tints, edges: copy.edges)
    }

    /// Lets go of the copies no draw of this frame used.
    func endFrame() {
        lastCopied = copied
        copied = 0
        for (key, list) in copies {
            let kept = list.filter(\.used)
            for copy in kept {
                copy.used = false
                copy.holder = nil
            }
            if kept.isEmpty {
                copies[key] = nil
                owners[key] = nil
            } else if kept.count != list.count {
                copies[key] = kept
            }
        }
    }
}
#endif

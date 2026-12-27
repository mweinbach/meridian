#if canImport(Metal)
/// Device-side gather uses two directed visits for each physical bond.
/// No atomic float adds. Atomic allocation order is erased by sorting each
/// occupied bin by stable parcel ID before evaluating either endpoint.
let liquidPressureSource = """
#include <metal_stdlib>
using namespace metal;

struct Fluid {
    uint4 grid;   // count, row, plane, parcel held inside the nozzle
    float4 box;   // positive wall limits for parcel centres, spacing
    float4 mass;  // face moment, edge overlap, corner overlap, rest density
    float4 solve; // short-range packing, inverse spacing, dt, XSPH gain
};

constant uint slots = 32;
constant uint capacity = 96;

inline uint binFor(float3 point, constant Fluid &s) {
    const uint3 key = uint3(max(float3(0), (point + s.box.xyz) * (0.5f * s.solve.y))) + 1u;
    return key.x + key.y * s.grid.y + key.z * s.grid.z;
}

kernel void liquidBin(device const float3 *p [[buffer(0)]],
                      device atomic_uint *counts [[buffer(4)]],
                      device uint *members [[buffer(5)]],
                      device uint *occupied [[buffer(6)]],
                      device atomic_uint *stats [[buffer(8)]],
                      constant Fluid &s [[buffer(9)]], uint i [[thread_position_in_grid]]) {
    if (i >= s.grid.x) return;
    uint key = binFor(p[i], s);
    uint slot = atomic_fetch_add_explicit(counts + key, 1u, memory_order_relaxed);
    if (slot == 0) {
        uint activeIndex = atomic_fetch_add_explicit(stats, 1u, memory_order_relaxed);
        occupied[activeIndex] = key;
    }
    if (slot < slots) members[key * slots + slot] = i;
    else atomic_fetch_or_explicit(stats + 1, 1u, memory_order_relaxed);
}

// One thread per nonempty cell. No sort, pressure or neighbourhood scan
// over the dry volume. A crushed fill triggers a CPU retry, never truncation.
kernel void liquidOrder(device atomic_uint *counts [[buffer(4)]],
                        device uint *members [[buffer(5)]],
                        device const uint *occupied [[buffer(6)]],
                        device atomic_uint *stats [[buffer(8)]], uint i [[thread_position_in_grid]]) {
    if (i >= atomic_load_explicit(stats, memory_order_relaxed)) return;
    uint key = occupied[i];
    uint n = min(slots, atomic_load_explicit(counts + key, memory_order_relaxed));
    device uint *ids = members + key * slots;
    for (uint k = 1; k < n; ++k) {
        uint id = ids[k], j = k;
        while (j > 0 && ids[j - 1] < id) { ids[j] = ids[j - 1]; --j; }
        ids[j] = id;
    }
}

inline float wallMass(float3 point, constant Fluid &s) {
    float3 gap = (s.box.xyz - abs(point)) * s.solve.y;
    float3 t = saturate(1.0f - gap), w = t * t;
    return s.mass.x * (w.x + w.y + w.z)
         - s.mass.y * (w.x*w.y + w.x*w.z + w.y*w.z) + s.mass.z * w.x*w.y*w.z;
}

// Fixed 27-bin stencil, including a one-cell empty halo. Store neighbour
// IDs transposed so adjacent threads read consecutive lanes during correction.
kernel void liquidDensity(device const float3 *p [[buffer(0)]],
                          device float4 *field [[buffer(2)]],
                          device atomic_uint *counts [[buffer(4)]],
                          device const uint *members [[buffer(5)]],
                          device uint *neighbors [[buffer(7)]],
                          device atomic_uint *stats [[buffer(8)]],
                          constant Fluid &s [[buffer(9)]], uint i [[thread_position_in_grid]]) {
    if (i >= s.grid.x) return;
    float3 point = p[i], gradient = 0.0f;
    float density = 1.0f + wallMass(point, s), squared = 0;
    int key = int(binFor(point, s));
    uint count = 0;
    for (int z = -1; z <= 1; ++z) for (int y = -1; y <= 1; ++y) {
        int middle = key + z * int(s.grid.z) + y * int(s.grid.y);
        for (int cell = middle - 1; cell <= middle + 1; ++cell) {
            uint n = min(slots, atomic_load_explicit(counts + cell, memory_order_relaxed));
            for (uint k = 0; k < n; ++k) {
                uint j = members[cell * slots + k];
                if (i == j) continue;
                float3 d = (point - p[j]) * s.solve.y;
                float r2 = dot(d,d);
                if (r2 >= 4.0f) continue;
                if (count == capacity) {
                    atomic_fetch_or_explicit(stats + 1, 2u, memory_order_relaxed);
                    continue;
                }
                neighbors[i + count++ * s.grid.x] = j;
                float r = sqrt(r2), w = max(0.0f, 1 - 0.5f*r), cube = w*w*w;
                density += cube * w * (1 + 2*r);
                float3 g = d * (5*cube);
                gradient += g;
                squared += dot(g,g);
            }
        }
    }
    float pressure = 0.55f * max(0.0f, density - s.mass.w) / (squared + dot(gradient,gradient) + 0.05f);
    field[i] = float4(density, pressure, float(count), 0);
}

kernel void liquidCorrect(device const float3 *p [[buffer(0)]],
                          device float3 *out [[buffer(1)]],
                          device const float4 *field [[buffer(2)]],
                          device atomic_uint *counts [[buffer(4)]],
                          device const uint *occupied [[buffer(6)]],
                          device const uint *neighbors [[buffer(7)]],
                          device atomic_uint *stats [[buffer(8)]],
                          constant Fluid &s [[buffer(9)]], uint i [[thread_position_in_grid]]) {
    if (i >= s.grid.x) return;
    // Density was the last reader. Clear only occupied bins for the next
    // iteration, independently of where the parcel will be projected.
    if (i < atomic_load_explicit(stats, memory_order_relaxed))
        atomic_store_explicit(counts + occupied[i], 0u, memory_order_relaxed);
    float3 point = p[i], delta = 0;
    float4 a = field[i];
    for (uint k = 0; k < uint(a.z); ++k) {
        uint j = neighbors[i + k * s.grid.x];
        float4 b = field[j];
        float3 separation = point - p[j];
        float r = length(separation * s.solve.y);
        float w = max(0.0f, 1 - 0.5f*r);
        float scale = 5 * (w*w*w) * (a.y + b.y);
        if (r < s.solve.x) {
            if (r > 1e-5f) {
                float packing = min(1.0f, max(a.x,b.x) / s.mass.w);
                scale += 0.35f * max(0.0f, packing * (s.solve.x / r) - 1);
            } else {
                delta[(i+j) % 3] += (i > j ? 0.1f : -0.1f) * s.box.w;
            }
        }
        delta += separation * scale;
    }
    float cap = 0.18f * s.box.w;
    if (dot(delta, delta) > cap*cap) delta *= cap / length(delta);
    float3 q = i == s.grid.w ? point : clamp(point + delta, -s.box.xyz, s.box.xyz);
    if (!all(isfinite(q))) {
        atomic_fetch_or_explicit(stats + 1, 4u, memory_order_relaxed);
        q = point;
    }
    out[i] = q;
}

// Re-bin the corrected positions, retaining the pressure pass's densities.
// Each endpoint reads the same two densities and uses the same pair weight.
kernel void liquidSmooth(device const float3 *p [[buffer(0)]],
                         device float3 *out [[buffer(1)]],
                         device const float4 *field [[buffer(2)]],
                         device const float3 *prior [[buffer(3)]],
                         device atomic_uint *counts [[buffer(4)]],
                         device const uint *members [[buffer(5)]],
                         device atomic_uint *stats [[buffer(8)]],
                         constant Fluid &s [[buffer(9)]], uint i [[thread_position_in_grid]]) {
    if (i >= s.grid.x) return;
    float3 point = p[i], v = (point - prior[i]) / s.solve.z, delta = 0;
    uint count = 0;
    int key = int(binFor(point, s));
    for (int z = -1; z <= 1; ++z) for (int y = -1; y <= 1; ++y) {
        int middle = key + z * int(s.grid.z) + y * int(s.grid.y);
        for (int cell = middle - 1; cell <= middle + 1; ++cell) {
            uint n = min(slots, atomic_load_explicit(counts + cell, memory_order_relaxed));
            for (uint k = 0; k < n; ++k) {
                uint j = members[cell * slots + k];
                if (j == i) continue;
                float3 d = (point - p[j]) * s.solve.y;
                float r2 = dot(d,d);
                if (r2 >= 4.0f) continue;
                if (++count > capacity) {
                    atomic_fetch_or_explicit(stats + 1, 2u, memory_order_relaxed);
                    continue;
                }
                float r = sqrt(r2), w = max(0.0f, 1 - 0.5f*r);
                float weight = w*w*w*w*(1 + 2*r);
                float density = max(s.mass.w, max(field[i].x,field[j].x));
                delta += ((p[j] - prior[j]) / s.solve.z - v) * (s.solve.w * weight / density);
            }
        }
    }
    if (!all(isfinite(delta))) atomic_fetch_or_explicit(stats + 1, 4u, memory_order_relaxed);
    out[i] = delta;
}
"""
#endif

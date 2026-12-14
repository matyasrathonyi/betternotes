#ifndef NIB_INK_MASK_H
#define NIB_INK_MASK_H

#include <metal_stdlib>
using namespace metal;

// Eraser masks. A masked stroke shows only inside its mask, a region
// (non-zero fill) given as line edges in page space. Each masked piece has a record: the edges that meet a box
// around everything the piece can draw, a reference point inside that box and the region's winding there
// (InkMask.local in NibKit/Sources/NibStroke/InkMask.swift). The winding at a pixel is the reference's plus the
// signed crossings of the segment from the pixel to the reference with those edges (that segment stays inside the
// box, so every edge it crosses is listed); the distance to the nearest listed edge gives the same smoothstep ramp as
// the ink edge. Final coverage = ink coverage x mask coverage. InkMask.coverage is the CPU twin.

// Must match InkGPUMaskPiece in InkRenderer.swift (24 bytes).
struct InkMaskPiece {
    float2 ref;         // reference point, page points
    int winding;        // the region's winding at `ref`
    uint edgeStart;     // first edge in the edge buffer
    uint edgeCount;
    uint pad;
};

// Must match InkGPUMaskEdge in InkRenderer.swift (16 bytes).
struct InkMaskEdge {
    float2 a;           // page points
    float2 b;
};

static inline float inkMaskCross(float2 u, float2 v) {
    return u.x * v.y - u.y * v.x;
}

// The mask's coverage at page point `q`; `rampPoints` is the ramp's width in page points (ramp pixels x pixel).
static inline float inkMaskCoverage(uint record, float2 q, float rampPoints,
                                    const device InkMaskPiece *pieces, const device InkMaskEdge *edges) {
    InkMaskPiece m = pieces[record];
    int w = m.winding;
    float best = 3.0e38;
    float2 d = m.ref - q;
    for (uint i = 0u; i < m.edgeCount; i++) {
        InkMaskEdge e = edges[m.edgeStart + i];
        float2 ab = e.b - e.a;
        float2 aq = q - e.a;
        float l2 = dot(ab, ab);
        float t = l2 > 0.0 ? saturate(dot(aq, ab) / l2) : 0.0;
        float2 v = aq - t * ab;
        best = min(best, dot(v, v));
        // As InkMask.winding(at:_:): `q` and the reference on opposite sides of the edge, the edge's ends on
        // opposite sides of the segment (half-open at the ends, so a shared vertex counts once).
        float sp = inkMaskCross(ab, aq);
        float sr = inkMaskCross(ab, m.ref - e.a);
        float sa = inkMaskCross(d, e.a - q);
        float sb = inkMaskCross(d, e.b - q);
        if ((sp > 0.0) != (sr > 0.0) && (sa >= 0.0) != (sb >= 0.0)) {
            w += sp > 0.0 ? 1 : -1;
        }
    }
    float dist = sqrt(best);
    float sd = w != 0 ? -dist : dist;
    float r01 = saturate(0.5 - sd / max(rampPoints, 1e-6));
    return r01 * r01 * (3.0 - 2.0 * r01);  // InkEdge.coverage
}

#endif

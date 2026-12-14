#include <metal_stdlib>
#include "../InkMask.h"
using namespace metal;

// Nib Ink highlighter pass. The highlighter layer holds a factor image: opaque, white where
// nothing is highlighted, and Core Animation multiplies the paper under it by it (the layer's
// compositingFilter is multiplyBlendMode). The highlighter is exactly that:
// every channel of the backdrop times 1 - opacity x coverage x (1 - colour), strokes multiply each other,
// and one stroke counts once per pixel however often it crosses itself.
//
// "Once per pixel per stroke" with anti-aliased edges means the largest coverage any piece of the stroke
// gives the pixel. The fragment reads the framebuffer (programmable blending, Apple GPUs) and keeps in two
// memoryless attachments what the pixel looked like before the current stroke and that stroke's best
// coverage so far:
//   color(0)  factor image (the drawable)
//   color(1)  rgb: factor before the stroke that last touched the pixel, a: its best coverage there
//   color(2)  tag of that stroke (stroke index + 1, 16 bits)
// So the result is exactly base x factor(max coverage), independent of draw order inside the stroke.
// HighlightRasterizer in NibKit/Sources/NibStroke/Highlighter.swift is the CPU twin.
//
// The distance code is the same maths as NibInk.metal's (kept apart so the pen track can change its stroke
// fragment freely; both must agree with QuadDistance and SDFRasterizer).

// Same layouts as NibInk.metal (InkGPUSegment, InkGPUStroke, InkGPUUniforms in InkRenderer.swift).
struct HLSegment {
    float2 p0;
    float2 a;
    float2 b;
    float r0;
    float r1;
    float r2;
    uint stroke;
    uint flags;
    uint pad;
};

struct HLStrokeInfo {
    float4 color;   // straight colour, alpha = opacity (not premultiplied: the factor needs both)
};

struct HLUniforms {
    float2 origin;
    float2 pixelsPerPoint;
    float2 viewSize;
    float pixel;
    float ramp;
};

struct HLVOut {
    float4 position [[position]];
    uint seg [[flat]];
};

vertex HLVOut nibHighlightVertex(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 const device HLSegment *segs [[buffer(0)]],
                                 constant HLUniforms &u [[buffer(1)]]) {
    HLSegment s = segs[iid];
    float2 q1 = s.a;
    float2 q2 = 2.0 * s.a + s.b;
    float cl = length(q2);
    float2 ax = cl > 1e-6 ? q2 / cl : float2(1.0, 0.0);
    float2 ay = float2(-ax.y, ax.x);
    float2 p1 = float2(dot(q1, ax), dot(q1, ay));
    float2 p2 = float2(cl > 1e-6 ? cl : dot(q2, ax), dot(q2, ay));
    float2 lo = min(float2(0.0), min(p1, p2));
    float2 hi = max(float2(0.0), max(p1, p2));
    float grow = max(s.r0, max(s.r1, s.r2)) + (0.5 * u.ramp + 1.0) * u.pixel;
    float2 corner = mix(lo - grow, hi + grow, float2(float(vid & 1u), float(vid >> 1)));
    float2 rel = corner.x * ax + corner.y * ay;
    float2 pix = ((s.p0 - u.origin) + rel) * u.pixelsPerPoint;
    HLVOut out;
    out.position = float4(pix.x / u.viewSize.x * 2.0 - 1.0, 1.0 - pix.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.seg = iid;
    return out;
}

static inline float hlDist2(float2 d, float2 a, float2 b, float t) {
    float2 v = d + t * (2.0 * a + t * b);
    return dot(v, v);
}

static inline float hlPolish(float2 d, float2 a, float2 b, float t) {
    for (int i = 0; i < 2; i++) {
        float2 v = d + t * (2.0 * a + t * b);
        float2 tg = a + t * b;
        float g = dot(v, tg);
        float gp = 2.0 * dot(tg, tg) + dot(v, b);
        if (gp > 1e-20) {
            t = clamp(t - g / gp, 0.0, 1.0);
        }
    }
    return t;
}

static inline float hlCbrt(float x) {
    return sign(x) * pow(abs(x), 1.0 / 3.0);
}

static inline float hlQuadDistance(float2 a, float2 b, float2 q, float straight2, thread float &bestT) {
    float2 d = -q;
    float aa = dot(a, a);
    float bb = dot(b, b);
    float best = hlDist2(d, a, b, 0.0);
    bestT = 0.0;
    float d1 = hlDist2(d, a, b, 1.0);
    if (d1 < best) { best = d1; bestT = 1.0; }
    float cand[4];
    int n = 0;
    float2 chord = 2.0 * a + b;
    float cc = dot(chord, chord);
    if (cc > 1e-20) {
        cand[n++] = clamp(-dot(d, chord) / cc, 0.0, 1.0);
    }
    if (bb > straight2 && bb > 1e-6 * aa && bb > 1e-20) {
        float k = 1.0 / bb;
        float A = 3.0 * dot(a, b) * k;
        float B = (2.0 * aa + dot(d, b)) * k;
        float C = dot(a, d) * k;
        float p = B - A * A / 3.0;
        float qq = 2.0 * A * A * A / 27.0 - A * B / 3.0 + C;
        float shift = -A / 3.0;
        float h = qq * qq / 4.0 + p * p * p / 27.0;
        if (h >= 0.0) {
            float s = sqrt(h);
            cand[n++] = hlCbrt(-qq / 2.0 + s) + hlCbrt(-qq / 2.0 - s) + shift;
        } else {
            float m = 2.0 * sqrt(-p / 3.0);
            float arg = clamp((3.0 * qq / (2.0 * p)) * sqrt(-3.0 / p), -1.0, 1.0);
            float theta = acos(arg) / 3.0;
            cand[n++] = m * cos(theta) + shift;
            cand[n++] = m * cos(theta - 2.0943951024) + shift;
            cand[n++] = m * cos(theta - 4.1887902048) + shift;
        }
    }
    for (int i = 0; i < n; i++) {
        float t = hlPolish(d, a, b, clamp(cand[i], 0.0, 1.0));
        float dt = hlDist2(d, a, b, t);
        if (dt < best) { best = dt; bestT = t; }
    }
    return sqrt(best);
}

static inline float hlCoverage(HLSegment s, float2 pos, constant HLUniforms &u) {
    float2 q = (u.origin - s.p0) + pos / u.pixelsPerPoint;
    float straight = 0.25 * u.pixel;
    float t;
    float dist = hlQuadDistance(s.a, s.b, q, straight * straight, t);
    float w = 1.0 - t;
    float sd = dist - (w * w * s.r0 + 2.0 * w * t * s.r1 + t * t * s.r2);
    float r01 = saturate(0.5 - sd / (u.ramp * u.pixel));
    return r01 * r01 * (3.0 - 2.0 * r01);  // InkEdge.coverage
}

// A piece's coverage times its stroke's mask (flag 4, InkMask.h), as NibInk.metal's inkMasked; the largest per stroke
// is then taken over the masked coverages, which is what HighlightRasterizer does.
static inline float hlMaskedCoverage(HLSegment s, uint seg, float2 pos, constant HLUniforms &u,
                                     const device uint *maskOf, const device InkMaskPiece *maskPieces,
                                     const device InkMaskEdge *maskEdges) {
    float cov = hlCoverage(s, pos, u);
    if ((s.flags & 4u) == 0u || cov <= 0.0) {
        return cov;
    }
    return cov * inkMaskCoverage(maskOf[seg], u.origin + pos / u.pixelsPerPoint, u.ramp * u.pixel, maskPieces, maskEdges);
}

static inline half3 hlFactor(float4 c, float coverage) {
    float a = saturate(c.a) * coverage;
    return half3(1.0 - a * (1.0 - saturate(c.rgb)));
}

struct HLFrame {
    half4 factor [[color(0)]];
    half4 base [[color(1)]];
    uint tag [[color(2)]];
};

// Exact pass: programmable blending.
fragment HLFrame nibHighlightFragment(HLVOut in [[stage_in]],
                                      half4 fbFactor [[color(0)]],
                                      half4 fbBase [[color(1)]],
                                      uint fbTag [[color(2)]],
                                      const device HLSegment *segs [[buffer(0)]],
                                      constant HLUniforms &u [[buffer(1)]],
                                      constant HLStrokeInfo *strokes [[buffer(2)]],
                                      const device uint *maskOf [[buffer(3)]],
                                      const device InkMaskPiece *maskPieces [[buffer(4)]],
                                      const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    HLSegment s = segs[in.seg];
    float cov = hlMaskedCoverage(s, in.seg, in.position.xy, u, maskOf, maskPieces, maskEdges);
    uint tag = ((s.stroke + 1u) & 0xFFFFu);
    if (tag == 0u) { tag = 1u; }
    half4 base = fbTag == tag ? fbBase : half4(fbFactor.rgb, 0.0h);
    if (half(cov) <= base.a) {
        discard_fragment();
    }
    HLFrame out;
    out.base = half4(base.rgb, half(cov));
    out.tag = tag;
    out.factor = half4(base.rgb * hlFactor(strokes[s.stroke].color, cov), 1.0h);
    return out;
}

// Exact pass without programmable blending (the simulator; any GPU without it): per stroke, its pieces
// write their coverage into a scratch texture with max blending, then one triangle over the stroke's
// pixels multiplies the factor image by the factor of that coverage. Two passes per stroke, so slower,
// but the same result as the programmable pass and the CPU twin.
fragment float nibHighlightCoverageFragment(HLVOut in [[stage_in]],
                                            const device HLSegment *segs [[buffer(0)]],
                                            constant HLUniforms &u [[buffer(1)]],
                                            const device uint *maskOf [[buffer(3)]],
                                            const device InkMaskPiece *maskPieces [[buffer(4)]],
                                            const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    float cov = hlMaskedCoverage(segs[in.seg], in.seg, in.position.xy, u, maskOf, maskPieces, maskEdges);
    if (cov <= 0.0) {
        discard_fragment();
    }
    return cov;
}

struct HLFullVOut {
    float4 position [[position]];
};

vertex HLFullVOut nibHighlightFullVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    HLFullVOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment half4 nibHighlightResolveFragment(HLFullVOut in [[stage_in]],
                                           texture2d<float, access::read> coverage [[texture(0)]],
                                           constant HLStrokeInfo &stroke [[buffer(0)]]) {
    float cov = coverage.read(uint2(in.position.xy)).r;
    if (cov <= 0.0) {
        discard_fragment();
    }
    return half4(hlFactor(stroke.color, cov), 1.0h);
}

// Overlay (defaults v5): a stroke's largest coverage (the coverage pass), drawn source over at the
// highlighter's opacity on a transparent layer without multiply. Saved Nib Ink highlights draw this way while
// the highlighter is not a Nib Ink tool (on the iPad the multiply layer covered the paper).
fragment half4 nibHighlightOverlayFragment(HLFullVOut in [[stage_in]],
                                           texture2d<float, access::read> coverage [[texture(0)]],
                                           constant HLStrokeInfo &stroke [[buffer(0)]]) {
    float cov = coverage.read(uint2(in.position.xy)).r;
    if (cov <= 0.0) {
        discard_fragment();
    }
    float a = saturate(stroke.color.a) * cov;
    return half4(half3(stroke.color.rgb * a), half(a));
}

// Plain alpha (the route the plan rejects; only the decision test page draws it, for comparison):
// premultiplied colour x opacity x coverage, source over, max coverage per stroke not kept.
fragment half4 nibHighlightAlphaFragment(HLVOut in [[stage_in]],
                                         const device HLSegment *segs [[buffer(0)]],
                                         constant HLUniforms &u [[buffer(1)]],
                                         constant HLStrokeInfo *strokes [[buffer(2)]],
                                         const device uint *maskOf [[buffer(3)]],
                                         const device InkMaskPiece *maskPieces [[buffer(4)]],
                                         const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    HLSegment s = segs[in.seg];
    float cov = hlMaskedCoverage(s, in.seg, in.position.xy, u, maskOf, maskPieces, maskEdges);
    if (cov <= 0.0) {
        discard_fragment();
    }
    float4 c = strokes[s.stroke].color;
    float a = saturate(c.a) * cov;
    return half4(half3(c.rgb * a), half(a));
}

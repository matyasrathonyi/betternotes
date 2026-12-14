#include <metal_stdlib>
#include "InkMask.h"
using namespace metal;

// Nib's ink shader. A stroke is a chain of quadratic Bezier pieces
// with a radius at each control point; the stroke is the area swept by a circle of radius r(t) along
// the curve, so ends and joins are round. Each piece is drawn as one quad; the fragment computes the
// exact distance to the curve and an analytic smoothstep coverage ramp centred on the edge
// (InkEdge.rampPixels wide: 2.3 pixels, PencilKit's measured edge), the same at every zoom. SDFRasterizer in NibKit/Sources/NibStroke/Raster.swift is the CPU twin.
//
// Distance: the squared distance's derivative is a cubic in t; its real roots in [0, 1] and the two
// ends are the candidates (as QuadDistance in NibStroke/QuadGeometry.swift, which finds the same roots
// by bracketed Newton steps in Double). Here the closed form in float, as in Inigo Quilez's quadratic
// Bezier distance (MIT, shadertoy MlKcDD); written from the math. For float precision everything is
// relative to the piece's p0, the chord projection is an extra candidate (exact for straight pieces),
// and every candidate gets two Newton steps on the true distance.
//
// Joins: a piece draws a fragment only if its signed distance is less than its previous neighbour's
// and not greater than its next neighbour's, so each join pixel blends once. All three distances come
// from the same function on the same inputs (the straight-piece choice depends only on the piece and the
// uniforms), so neighbouring fragments agree bit for bit.

// Must match InkGPUSegment in InkRenderer.swift (48 bytes).
struct InkSegment {
    float2 p0;      // start, page points
    float2 a;       // p1 - p0
    float2 b;       // p0 - 2 p1 + p2
    float r0;
    float r1;
    float r2;
    uint stroke;    // index into the stroke table
    uint flags;     // 1: has a previous piece in its stroke, 2: has a next one, 4: masked (InkMask.h; its record is
                    // maskOf[piece]); bits 16...31 (1 - nib axis ratio) x 65535, 0 for a round nib
    uint nib;       // a flat nib's cos (low half) and sin of its angle, snorm16 each
};

// Must match InkGPUStroke in InkRenderer.swift (16 bytes).
struct InkStrokeInfo {
    float4 color;   // premultiplied sRGB values
};

// Must match InkGPUUniforms in InkRenderer.swift (32 bytes).
struct InkUniforms {
    float2 origin;          // page point at the target's top-left corner
    float2 pixelsPerPoint;  // target pixels per page point, x and y
    float2 viewSize;        // target size in pixels
    float pixel;            // page points per pixel for the coverage ramp
    float ramp;             // coverage ramp width in pixels (InkEdge.rampPixels; 2.3, as PencilKit)
};

struct StrokeVOut {
    float4 position [[position]];
    uint seg [[flat]];
};

vertex StrokeVOut inkStrokeVertex(uint vid [[vertex_id]],
                                  uint iid [[instance_id]],
                                  const device InkSegment *segs [[buffer(0)]],
                                  constant InkUniforms &u [[buffer(1)]]) {
    InkSegment s = segs[iid];
    // An oriented box around the control polygon (0, a, 2a + b relative to p0) along its chord: it
    // contains the curve, and for long diagonal pieces it covers far fewer pixels than an axis-aligned
    // box (rule 13 a). Dots and closed pieces (no chord) fall back to the axes.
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
    StrokeVOut out;
    out.position = float4(pix.x / u.viewSize.x * 2.0 - 1.0, 1.0 - pix.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.seg = iid;
    return out;
}

// Squared distance from the query to B(t), with d = p0 - query.
static inline float inkDist2(float2 d, float2 a, float2 b, float t) {
    float2 v = d + t * (2.0 * a + t * b);
    return dot(v, v);
}

// Two Newton steps on g(t) = (B(t) - query) . B'(t) / 2, clamped to [0, 1].
static inline float inkPolish(float2 d, float2 a, float2 b, float t) {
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

static inline float inkCbrt(float x) {
    return sign(x) * pow(abs(x), 1.0 / 3.0);
}

// Distance from `q` (relative to p0) to the piece's centre line and the parameter of the nearest point.
// `straight2`: pieces with |b|^2 at or under it lie within |b| / 4 of their uniformly parametrised chord;
// for them the chord projection is the only inner candidate (no cubic: rule 13 b). The caller passes
// (pixel / 4)^2, so such a piece bends less than 1/16 pixel, and the two Newton steps on the true
// distance make up the rest.
static inline float inkQuadDistance(float2 a, float2 b, float2 q, float straight2, thread float &bestT) {
    float2 d = -q;
    float aa = dot(a, a);
    float bb = dot(b, b);
    float best = inkDist2(d, a, b, 0.0);
    bestT = 0.0;
    float d1 = inkDist2(d, a, b, 1.0);
    if (d1 < best) { best = d1; bestT = 1.0; }

    float cand[4];
    int n = 0;
    // Projection on the chord: exact for straight pieces (and a good start for nearly straight ones).
    float2 chord = 2.0 * a + b;
    float cc = dot(chord, chord);
    if (cc > 1e-20) {
        cand[n++] = clamp(-dot(d, chord) / cc, 0.0, 1.0);
    }
    // The cubic t^3 + A t^2 + B t + C = 0, unless the piece is straight to within the tolerance.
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
            cand[n++] = inkCbrt(-qq / 2.0 + s) + inkCbrt(-qq / 2.0 - s) + shift;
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
        float t = inkPolish(d, a, b, clamp(cand[i], 0.0, 1.0));
        float dt = inkDist2(d, a, b, t);
        if (dt < best) { best = dt; bestT = t; }
    }
    return sqrt(best);
}

// The circle of the sweep that reaches furthest beside the nearest point (QuadSegment.sweptCircle, the CPU
// twin): where the radius changes by m per unit of length, the edge is tangent to the circle m d / sqrt(1 - m^2)
// of arc back towards the wider end (kept 0.001 inside the piece's ends, so a joint never ties with the
// neighbour's end circle). Its distance replaces `sd` when smaller (and `n` its normal, centre to query); a and
// b in the space the distance is taken in. Without it a fast thick-to-thin change drew the radius at
// the foot point and each piece's round end bulged out of the neck.
static inline void inkSweptCircle(InkSegment s, float2 a, float2 b, float2 q, float dist, float t,
                                  thread float &sd, thread float2 &n) {
    float speed = 2.0 * length(a + t * b);
    if (speed < 1e-6 || dist <= 0.0) {
        return;
    }
    float m = 2.0 * ((1.0 - t) * (s.r1 - s.r0) + t * (s.r2 - s.r1)) / speed;
    if (abs(m) < 1e-3) {
        return;
    }
    float mm = min(abs(m), 0.9);
    float t2 = clamp(t + sign(m) * mm * dist / sqrt(1.0 - mm * mm) / speed, 1e-3, 1.0 - 1e-3);
    float2 v = q - t2 * (2.0 * a + t2 * b);
    float l = length(v);
    float w = 1.0 - t2;
    float d2 = l - (w * w * s.r0 + 2.0 * w * t2 * s.r1 + t2 * t2 * s.r2);
    if (d2 < sd && l > 1e-6) {
        sd = d2;
        n = v / l;
    }
}

// Signed distance (page points) from the pixel centre at `pos` to the edge of piece `s`.
//
// Elliptical nib (the fountain pen): the area an ellipse (semi-axis r along angle + pi/2, ratio x r
// along the angle) sweeps along the curve is the area a circle of radius r sweeps in the space mapped by the
// nib's inverse matrix. The distance is taken there and turned back into page points by the length of the
// map's gradient (first order: exact at the edge, where the coverage ramp reads it). A quadratic stays a
// quadratic under the map, so the root finding is unchanged; the straight-piece tolerance stays safe because
// the map only stretches. QuadSegment.signedDistance (NibStroke) is the CPU twin.
static inline float inkSignedDistance(InkSegment s, float2 pos, constant InkUniforms &u) {
    float2 q = (u.origin - s.p0) + pos / u.pixelsPerPoint;
    float straight = 0.25 * u.pixel;
    float t;
    uint kb = s.flags >> 16;
    if (kb == 0u) {
        float dist = inkQuadDistance(s.a, s.b, q, straight * straight, t);
        float w = 1.0 - t;
        float sd = dist - (w * w * s.r0 + 2.0 * w * t * s.r1 + t * t * s.r2);
        float2 n0 = float2(0.0);
        inkSweptCircle(s, s.a, s.b, q, dist, t, sd, n0);
        return sd;
    }
    float k = max(1.0 - float(kb) / 65535.0, 0.01);
    float2 mi = unpack_snorm2x16_to_float(s.nib);   // minor axis (cos, sin of the nib angle)
    float2 ma = float2(-mi.y, mi.x);                // major axis
    float2 mq = float2(dot(q, ma), dot(q, mi) / k);
    float2 a = float2(dot(s.a, ma), dot(s.a, mi) / k);
    float2 b = float2(dot(s.b, ma), dot(s.b, mi) / k);
    float dist = inkQuadDistance(a, b, mq, straight * straight, t);
    float w = 1.0 - t;
    float sd = dist - (w * w * s.r0 + 2.0 * w * t * s.r1 + t * t * s.r2);
    // The unit normal in the mapped space: across the curve where the nearest point is inside the piece (the
    // vector to it is perpendicular to the tangent there, and the tangent stays defined on the centre line,
    // where that vector's direction is rounding noise); else towards the query. As QuadSegment.signedDistance.
    float2 tg = a + t * b;
    float tl = length(tg);
    float2 n;
    if (t > 0.0 && t < 1.0 && tl > 1e-6) {
        n = float2(-tg.y, tg.x) / tl;
    } else if (dist > 1e-6) {
        n = (mq - t * (2.0 * a + t * b)) / dist;
    } else {
        return sd * k;
    }
    inkSweptCircle(s, a, b, mq, dist, t, sd, n);
    float2 g = n.x * ma + (n.y / k) * mi;
    return sd / max(length(g), 1e-6);
}

// A masked piece's coverage times its mask's (InkMask.h); pieces without the flag are not changed.
static inline float inkMasked(float coverage, InkSegment s, uint seg, float2 pos, constant InkUniforms &u,
                              const device uint *maskOf, const device InkMaskPiece *maskPieces,
                              const device InkMaskEdge *maskEdges) {
    if ((s.flags & 4u) == 0u) {
        return coverage;
    }
    return coverage * inkMaskCoverage(maskOf[seg], u.origin + pos / u.pixelsPerPoint, u.ramp * u.pixel, maskPieces, maskEdges);
}

// Own coverage first (rule 13 d): no coverage, out. The join test runs only where it can change the
// result (rule 13 c): in the anti-aliasing band or for a translucent colour. An opaque interior pixel
// (coverage 1, alpha 1) comes out the same whichever piece of the stroke draws it, and drawing it twice
// gives the same value, so it skips both neighbours' distances. A masked piece's coverage includes its mask's
// before that test, so a pixel on a cut edge (ink coverage 1, mask coverage below 1) is blended once too.
fragment float4 inkStrokeFragment(StrokeVOut in [[stage_in]],
                                  const device InkSegment *segs [[buffer(0)]],
                                  constant InkUniforms &u [[buffer(1)]],
                                  constant InkStrokeInfo *strokes [[buffer(2)]],
                                  const device uint *maskOf [[buffer(3)]],
                                  const device InkMaskPiece *maskPieces [[buffer(4)]],
                                  const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    InkSegment s = segs[in.seg];
    float sd = inkSignedDistance(s, in.position.xy, u);
    float ramp01 = saturate(0.5 - sd / (u.ramp * u.pixel));
    float coverage = ramp01 * ramp01 * (3.0 - 2.0 * ramp01);  // smoothstep, as InkEdge.coverage
    if (coverage <= 0.0) {
        discard_fragment();
    }
    coverage = inkMasked(coverage, s, in.seg, in.position.xy, u, maskOf, maskPieces, maskEdges);
    if (coverage <= 0.0) {
        discard_fragment();
    }
    float4 color = strokes[s.stroke].color;
    if (coverage < 1.0 || color.a < 1.0) {
        if ((s.flags & 1u) != 0u && !(sd < inkSignedDistance(segs[in.seg - 1], in.position.xy, u))) {
            discard_fragment();
        }
        if ((s.flags & 2u) != 0u && !(sd <= inkSignedDistance(segs[in.seg + 1], in.position.xy, u))) {
            discard_fragment();
        }
    }
    return color * coverage;
}

// Speed C2 (`-inkCoreTightQuads YES`, default off; the app builds this pair only then): the two stages above
// with two changes for round nibs that leave every pixel the same. (a) The quad grows 0.05 pixel past the reach of
// the coverage ramp instead of 1 pixel. (b) The join test skips a neighbour's distance where the neighbour's box
// already decides it. Why both are exact: a round nib's sd is |q - B(t)| - r(t) for one curve point B(t) (every
// nearest-point candidate and the swept circle alike); B(t) lies in the box of the control points and r(t) is at
// most the largest radius, so sd >= dist(q, box) - rmax, and coverage needs sd < 0.5 ramp pixel. The 0.05 pixel
// margins absorb float rounding. Flat nibs (the fountain pen) keep the 1 pixel and always evaluate: their distance
// is first order, not covered by the bound. `-NibInkTightQuadsTest` compares both pipelines pixel by pixel. Keep
// these two in step with inkStrokeVertex and inkStrokeFragment.

vertex StrokeVOut inkStrokeVertexTight(uint vid [[vertex_id]],
                                       uint iid [[instance_id]],
                                       const device InkSegment *segs [[buffer(0)]],
                                       constant InkUniforms &u [[buffer(1)]]) {
    InkSegment s = segs[iid];
    float2 q1 = s.a;
    float2 q2 = 2.0 * s.a + s.b;
    float cl = length(q2);
    float2 ax = cl > 1e-6 ? q2 / cl : float2(1.0, 0.0);
    float2 ay = float2(-ax.y, ax.x);
    float2 p1 = float2(dot(q1, ax), dot(q1, ay));
    float2 p2 = float2(cl > 1e-6 ? cl : dot(q2, ax), dot(q2, ay));
    float2 lo = min(float2(0.0), min(p1, p2));
    float2 hi = max(float2(0.0), max(p1, p2));
    float margin = (s.flags >> 16) == 0u ? 0.05 : 1.0;  // (a)
    float grow = max(s.r0, max(s.r1, s.r2)) + (0.5 * u.ramp + margin) * u.pixel;
    float2 corner = mix(lo - grow, hi + grow, float2(float(vid & 1u), float(vid >> 1)));
    float2 rel = corner.x * ax + corner.y * ay;
    float2 pix = ((s.p0 - u.origin) + rel) * u.pixelsPerPoint;
    StrokeVOut out;
    out.position = float4(pix.x / u.viewSize.x * 2.0 - 1.0, 1.0 - pix.y / u.viewSize.y * 2.0, 0.0, 1.0);
    out.seg = iid;
    return out;
}

// A lower bound of round-nib piece n's signed distance at `pos`: the distance to the axis-aligned box of its control
// points less its largest radius (b).
static inline float inkBoxBound(InkSegment n, float2 pos, constant InkUniforms &u) {
    float2 q = (u.origin - n.p0) + pos / u.pixelsPerPoint;
    float2 c = 2.0 * n.a + n.b;
    float2 e = max(max(min(float2(0.0), min(n.a, c)) - q, q - max(float2(0.0), max(n.a, c))), float2(0.0));
    return length(e) - max(n.r0, max(n.r1, n.r2));
}

// `count` (InkTightQuadsTest only, inkStrokeFragmentTightCount): instead of drawing, the fragment adds (1, has
// coverage, neighbour distances today's join test evaluates, of those decided by the box) into a float target with
// additive blending. A template, not a function constant or device memory counters: either changed how today's
// functions above compile.
template <bool count>
static inline float4 inkTightFragment(StrokeVOut in, const device InkSegment *segs, constant InkUniforms &u,
                                      constant InkStrokeInfo *strokes, const device uint *maskOf,
                                      const device InkMaskPiece *maskPieces, const device InkMaskEdge *maskEdges) {
    float4 tally = float4(1.0, 0.0, 0.0, 0.0);
    InkSegment s = segs[in.seg];
    float sd = inkSignedDistance(s, in.position.xy, u);
    float ramp01 = saturate(0.5 - sd / (u.ramp * u.pixel));
    float coverage = ramp01 * ramp01 * (3.0 - 2.0 * ramp01);  // smoothstep, as InkEdge.coverage
    if (coverage <= 0.0) {
        if (count) { return tally; }
        discard_fragment();
    }
    // As inkStrokeFragment (the mask only lowers coverage, so the quad's reach and the bound (b) stay valid).
    coverage = inkMasked(coverage, s, in.seg, in.position.xy, u, maskOf, maskPieces, maskEdges);
    if (coverage <= 0.0) {
        if (count) { return tally; }
        discard_fragment();
    }
    tally.y = 1.0;
    float4 color = strokes[s.stroke].color;
    if (coverage < 1.0 || color.a < 1.0) {
        // (b): a neighbour whose bound is past sd + 0.05 pixel has the larger distance, so the test passes.
        bool roundNib = (s.flags >> 16) == 0u;
        float beyond = sd + 0.05 * u.pixel;
        if ((s.flags & 1u) != 0u) {
            InkSegment n = segs[in.seg - 1];
            bool decided = roundNib && (n.flags >> 16) == 0u && inkBoxBound(n, in.position.xy, u) > beyond;
            tally.zw += float2(1.0, decided ? 1.0 : 0.0);
            if (!decided && !(sd < inkSignedDistance(n, in.position.xy, u))) {
                if (count) { return tally; }
                discard_fragment();
            }
        }
        if ((s.flags & 2u) != 0u) {
            InkSegment n = segs[in.seg + 1];
            bool decided = roundNib && (n.flags >> 16) == 0u && inkBoxBound(n, in.position.xy, u) > beyond;
            tally.zw += float2(1.0, decided ? 1.0 : 0.0);
            if (!decided && !(sd <= inkSignedDistance(n, in.position.xy, u))) {
                if (count) { return tally; }
                discard_fragment();
            }
        }
    }
    return count ? tally : color * coverage;
}

fragment float4 inkStrokeFragmentTight(StrokeVOut in [[stage_in]],
                                       const device InkSegment *segs [[buffer(0)]],
                                       constant InkUniforms &u [[buffer(1)]],
                                       constant InkStrokeInfo *strokes [[buffer(2)]],
                                       const device uint *maskOf [[buffer(3)]],
                                       const device InkMaskPiece *maskPieces [[buffer(4)]],
                                       const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    return inkTightFragment<false>(in, segs, u, strokes, maskOf, maskPieces, maskEdges);
}

fragment float4 inkStrokeFragmentTightCount(StrokeVOut in [[stage_in]],
                                            const device InkSegment *segs [[buffer(0)]],
                                            constant InkUniforms &u [[buffer(1)]],
                                            constant InkStrokeInfo *strokes [[buffer(2)]],
                                            const device uint *maskOf [[buffer(3)]],
                                            const device InkMaskPiece *maskPieces [[buffer(4)]],
                                            const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    return inkTightFragment<true>(in, segs, u, strokes, maskOf, maskPieces, maskEdges);
}

// Full-target triangle: copies the shown content into a new drawable, or clears the scissor rect.
struct FullVOut {
    float4 position [[position]];
};

vertex FullVOut inkFullVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2u), float(vid & 2u));
    FullVOut out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 inkCopyFragment(FullVOut in [[stage_in]],
                                texture2d<float, access::read> source [[texture(0)]]) {
    return source.read(uint2(in.position.xy));
}

fragment float4 inkClearFragment(FullVOut in [[stage_in]]) {
    return float4(0.0);
}

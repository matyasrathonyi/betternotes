#include <metal_stdlib>
#include "../InkMask.h"
using namespace metal;

// Nib Ink graphite pencil (the only pencil look). CPU twin: GraphiteRasterizer in NibKit/Sources/NibStroke (same maths, same paper reads).
//
// Per stroke: the stamps write a deposit (amount k in .r, ADD; depth L in .a, MAX), then resolve quads over the
// stroke's stamp groups turn it into graphite: T = C(L + fill k / (1 + k)) x (1 - e^-k), C the paper coverage at
// that depth over the pixel (GraphitePaper's knots, two reads of the tile at incommensurate scales).
//
// The composite: the deposit's .g holds G, the graphite share laid so far in this pass. A stroke adds
// h = max(cap - G, 0) x T and is blended source-over with alpha s = h / (1 - G): graphite alone reaches exactly G + h
// (never above the cap) and over pen ink it greys that ink. Pen strokes between pencil strokes leave G alone.
//
// The deposit is the ink pass's colour attachment 1 (RGBA16F, memoryless where the GPU has tile memory, cleared
// to zero when the pass starts). Stamps lay it by fixed-function blending (.r add, .a max, .g kept); the resolve reads
// it by framebuffer fetch and writes it back with .r and .a cleared. Both are in primitive order per pixel without
// raster order groups (an earlier design read and wrote a device texture in raster order: the same deposit, about 4 x
// the GPU time on long lines).
//
// One quad per 4 consecutive stamps of a stroke (GraphiteRasterizer.stampGroup, groups counted from the
// stroke's first stamp). The pass was bound by its stamp count, 4 vertices and 2 triangles a stamp (iPad Pro M4,
// 60 long lines: 2.6 ms of stamps, 1.4 of them with every quad culled before tiling). The quad's fragment adds the
// group's amounts at full precision and keeps its deepest depth, and the attachment blends that once: one Float16
// rounding of the amount per group (the twin does the same). Stamps alone 2.6 -> 1.0 ms on the M4.
//
// Eraser masks (InkMask.h): a masked stroke's resolve quads each have a mask record (InkMaskBuffers'
// index per quad, InkMaskBuffers.none without one) and the resolve scales T by the mask's coverage at the pixel, so the
// stroke lays graphite only inside its mask (with the ink edge's ramp) and a hidden pixel keeps G. The deposit is
// cleared there as everywhere.

// Must match InkGPUGraphiteStamp (24 bytes) and GraphiteStamp's quanta in NibKit.
struct GraphiteStampGPU {
    float2 center;   // page points
    ushort a;        // semi-axis along the angle, pt x 1024
    ushort b;        // semi-axis across, pt x 1024
    ushort angle;    // x 2 pi / 65536
    ushort depth;    // x 1 / 43690 (up to 1.5)
    ushort amount;   // x 1 / 16384
    uchar skew;      // x 1 / 255
    uchar pad;
    uint stroke;     // index into the colour table
};

// Same layout as InkGPUUniforms.
struct GraphiteUniforms {
    float2 origin;
    float2 pixelsPerPoint;
    float2 viewSize;
    float pixel;     // page points per pixel
    float ramp;
};

// Must match InkGPUGraphiteParams.
struct GraphiteParams {
    float darkCap;
    float fill;
    float sheen;
    float pixelWiden;      // pixels
    float lod;             // log2(texels per point / pixels per point)
    float texelsPerPoint;  // 16
    float knotStep;        // (1 + ramp) / 15
    float paperRamp;       // GraphitePaper.ramp
    float unused;          // was the frame tag; the deposit now starts at zero with each pass
    float secondScale;     // GraphitePaper.secondScale
    float secondWeight;    // GraphitePaper.secondWeight
    float pad;
    float2 secondOffset;   // GraphitePaper.secondOffset (pt)
};

struct GraphiteStrokeInfo {
    float4 color;    // premultiplied
};

// A stamp group's quad: each stamp's ellipse-frame coordinates (x along its angle over a, y across over b; affine in
// the pixel position, so the rasteriser interpolates them exactly), widened depths, amounts (-1: past the stroke's
// end) and skews.
struct GraphiteVOut {
    float4 position [[position]];
    float2 l0 [[center_no_perspective]];
    float2 l1 [[center_no_perspective]];
    float2 l2 [[center_no_perspective]];
    float2 l3 [[center_no_perspective]];
    float4 depth [[flat]];
    float4 amount [[flat]];
    float4 skew [[flat]];
};

constant uint kStampGroup = 4;   // GraphiteRasterizer.stampGroup

constant int kKnots = 16;
constant int kPaper = 1024;

// The widening table (GraphiteRasterizer.widenTable): I(L0) at L0 = 2.5 i / 255.
static float widenedDepth(float L0, float rho, constant float *t) {
    float p = clamp(L0 / 2.5f * 255.0f, 0.0f, 255.0f);
    int i = min(int(p), 254);
    float target = (t[i] + (t[i + 1] - t[i]) * (p - float(i))) / rho;
    if (target <= t[0]) return 0.0f;
    int lo = 0, hi = 255;
    while (hi - lo > 1) {
        int mid = (lo + hi) / 2;
        if (t[mid] < target) lo = mid; else hi = mid;
    }
    float a = t[lo], b = t[hi];
    float f = b > a ? (target - a) / (b - a) : 0.0f;
    return 2.5f * (float(lo) + f) / 255.0f;
}

// One stamp as drawn at this zoom: centre, widened axes (pt), direction, widened depth, amount, skew.
struct GraphiteStampDrawn {
    float2 c;
    float2 ax;
    float2 d;
    float L;
    float k;
    float sk;
};

static GraphiteStampDrawn drawnStamp(GraphiteStampGPU s, constant GraphiteUniforms &u, constant GraphiteParams &g,
                                     constant float *widen) {
    float a0 = float(s.a) / 1024.0f, b0 = float(s.b) / 1024.0f;
    float L0 = float(s.depth) / 43690.0f;
    float px = g.pixelWiden * u.pixel;
    float a = sqrt(a0 * a0 + px * px), b = sqrt(b0 * b0 + px * px);
    float rho = a * b / (a0 * b0);
    if (rho > 1.0001f) L0 = widenedDepth(L0, rho, widen);
    float ang = float(s.angle) * (2.0f * M_PI_F / 65536.0f);
    GraphiteStampDrawn o;
    o.c = s.center;
    o.ax = float2(a, b);
    o.d = float2(cos(ang), sin(ang));
    o.L = L0;
    o.k = float(s.amount) / 16384.0f;
    o.sk = float(s.skew) / 255.0f;
    return o;
}

static float2 ellipseFrame(float2 page, GraphiteStampDrawn s) {
    float2 q = page - s.c;
    return float2(dot(q, s.d) / s.ax.x, dot(q, float2(-s.d.y, s.d.x)) / s.ax.y);
}

// Instance i draws stamps range.x + 4 i ..< min(range.x + 4 i + 4, range.y) (`range`: one stroke's stamps, or a run
// of its whole chunks, so groups count from the stroke's first stamp). The quad is the group's screen-aligned box with
// its corners snapped outward to whole pixels: it holds every pixel centre inside the ellipses, and the rasteriser's
// vertex snapping moves nothing, so the interpolated coordinates are the ones computed here.
vertex GraphiteVOut nibGraphiteStampVertex(uint vid [[vertex_id]],
                                           uint iid [[instance_id]],
                                           const device GraphiteStampGPU *stamps [[buffer(0)]],
                                           constant GraphiteUniforms &u [[buffer(1)]],
                                           constant GraphiteParams &g [[buffer(3)]],
                                           constant float *widen [[buffer(4)]],
                                           constant uint2 &range [[buffer(5)]]) {
    uint first = range.x + kStampGroup * iid, n = min(kStampGroup, range.y - first);
    GraphiteStampDrawn s[4];
    float2 lo = float2(1e9f), hi = float2(-1e9f);
    for (uint j = 0; j < kStampGroup; j++) {
        s[j] = drawnStamp(stamps[first + min(j, n - 1u)], u, g, widen);
        if (j >= n) { s[j].k = -1.0f; continue; }
        float2 ax2 = s[j].ax * s[j].ax, d2 = s[j].d * s[j].d;
        float2 h = sqrt(float2(ax2.x * d2.x + ax2.y * d2.y, ax2.x * d2.y + ax2.y * d2.x));
        lo = min(lo, s[j].c - h);
        hi = max(hi, s[j].c + h);
    }
    float2 plo = floor((lo - u.origin) * u.pixelsPerPoint), phi = ceil((hi - u.origin) * u.pixelsPerPoint);
    float2 pix = mix(plo, phi, float2(float(vid & 1u), float(vid >> 1)));
    float2 page = u.origin + pix / u.pixelsPerPoint;
    GraphiteVOut out;
    out.position = float4(pix.x / u.viewSize.x * 2.0f - 1.0f, 1.0f - pix.y / u.viewSize.y * 2.0f, 0.0f, 1.0f);
    out.l0 = ellipseFrame(page, s[0]);
    out.l1 = ellipseFrame(page, s[1]);
    out.l2 = ellipseFrame(page, s[2]);
    out.l3 = ellipseFrame(page, s[3]);
    out.depth = float4(s[0].L, s[1].L, s[2].L, s[3].L);
    out.amount = float4(s[0].k, s[1].k, s[2].k, s[3].k);
    out.skew = float4(s[0].sk, s[1].sk, s[2].sk, s[3].sk);
    return out;
}

// One stamp's depth (kept by max) and amount (added) at the pixel, if its ellipse holds the pixel centre.
static void stampAt(float2 l, float L, float k, float sk, thread float &dep, thread float &amt, thread bool &hit) {
    if (k < 0.0f) return;
    float r2 = dot(l, l);
    if (r2 >= 1.0f) return;
    float w = max(1.0f - sk * l.x, 0.0f);
    float one = 1.0f - r2;
    dep = max(dep, L * sqrt(one) * w);
    amt += k * 2.0f * one * w;
    hit = true;
}

// The group's deposit at the pixel (blended by the pipeline: .r add, .a max). No ink colour.
struct GraphiteStampOut {
    half4 deposit [[color(1)]];
};

fragment GraphiteStampOut nibGraphiteStamp(GraphiteVOut in [[stage_in]]) {
    float dep = 0.0f, amt = 0.0f;
    bool hit = false;
    stampAt(in.l0, in.depth.x, in.amount.x, in.skew.x, dep, amt, hit);
    stampAt(in.l1, in.depth.y, in.amount.y, in.skew.y, dep, amt, hit);
    stampAt(in.l2, in.depth.z, in.amount.z, in.skew.z, dep, amt, hit);
    stampAt(in.l3, in.depth.w, in.amount.w, in.skew.w, dep, amt, hit);
    GraphiteStampOut o;
    if (!hit) {
        discard_fragment();
        o.deposit = half4(0.0h);
        return o;
    }
    o.deposit = half4(half(amt), 0.0h, 0.0h, half(dep));
    return o;
}

// MARK: resolve

struct GraphiteRVOut {
    float4 position [[position]];
    uint stroke [[flat]];
    uint mask [[flat]];   // the quad's mask record, 0xFFFFFFFF none
};

// One quad per instance over `rects[iid]` (page points: x, y, w, h) with one pixel of margin (widened stamps reach under
// half a pixel past their stored ellipse; it was two pixels, the frame is the same), stroke index `stroke`.
// `masked` (0 or 1): whether `maskIndex` (per quad, indexed as `rects` from its start) is read.
vertex GraphiteRVOut nibGraphiteResolveVertex(uint vid [[vertex_id]],
                                              uint iid [[instance_id]],
                                              const device float4 *rects [[buffer(0)]],
                                              constant uint &stroke [[buffer(2)]],
                                              constant GraphiteUniforms &u [[buffer(1)]],
                                              const device uint *maskIndex [[buffer(6)]],
                                              constant uint &masked [[buffer(7)]]) {
    float4 r = rects[iid];
    float m = u.pixel;
    float2 corner = float2(float(vid & 1u), float(vid >> 1));
    float2 pix = (r.xy - m + corner * (r.zw + 2.0f * m) - u.origin) * u.pixelsPerPoint;
    GraphiteRVOut out;
    out.position = float4(pix.x / u.viewSize.x * 2.0f - 1.0f, 1.0f - pix.y / u.viewSize.y * 2.0f, 0.0f, 1.0f);
    out.stroke = stroke;
    out.mask = masked != 0u ? maskIndex[iid] : 0xFFFFFFFFu;
    return out;
}

static int wrapi(int i, int n) { int m = i % n; return m < 0 ? m + n : m; }

static float bilinearH(texture2d<float, access::read> h, float uu, float vv) {
    float x = uu - 0.5f, y = vv - 0.5f;
    float fx0 = floor(x), fy0 = floor(y);
    float fx = x - fx0, fy = y - fy0;
    int x0 = wrapi(int(fx0), kPaper), y0 = wrapi(int(fy0), kPaper);
    int x1 = x0 + 1 == kPaper ? 0 : x0 + 1, y1 = y0 + 1 == kPaper ? 0 : y0 + 1;
    float a = h.read(uint2(x0, y0)).r * (1.0f - fx) + h.read(uint2(x1, y0)).r * fx;
    float b = h.read(uint2(x0, y1)).r * (1.0f - fx) + h.read(uint2(x1, y1)).r * fx;
    return a * (1.0f - fy) + b * fy;
}

static float Tramp(float x, float ramp) { return clamp(x / ramp, 0.0f, 1.0f); }

// The knots by the sampler: bilinear within a level and linear between levels (the twin's `knot` and its blend),
// repeat addressing (the tile's wrap). Array mip m is paper level m + 1, normalised u = p x tpp / 1024.
constexpr sampler knotSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);

// GraphitePaper.single: one read of the tile at page point p, LOD `lod`.
static float coverage1(float L, float2 p, float lod, constant GraphiteParams &g, texture2d<float, access::read> h,
                       texture2d_array<float, access::sample> knots) {
    float dL = g.knotStep;
    int j = clamp(int(floor(L / dL)), 0, kKnots - 2);
    float Lj = float(j) * dL, Lj1 = float(j + 1) * dL;
    float f = clamp((L - Lj) / dL, 0.0f, 1.0f);
    float near = 0.0f;
    if (lod < 1.0f) {
        int i = wrapi(int(floor(p.x * g.texelsPerPoint)), kPaper), jj = wrapi(int(floor(p.y * g.texelsPerPoint)), kPaper);
        float hn = h.read(uint2(i, jj)).r;
        float c0 = Tramp(Lj - hn, g.paperRamp);
        near = c0 + (Tramp(Lj1 - hn, g.paperRamp) - c0) * f;
        if (lod < 0.0f) {
            float hb = bilinearH(h, p.x * g.texelsPerPoint, p.y * g.texelsPerPoint);
            float b0 = Tramp(Lj - hb, g.paperRamp);
            float bv = b0 + (Tramp(Lj1 - hb, g.paperRamp) - b0) * f;
            return near + (bv - near) * min(-lod, 1.0f);
        }
        if (lod == 0.0f) return near;
    }
    float2 uv = p * (g.texelsPerPoint / float(kPaper));
    float m = clamp(lod, 1.0f, 10.0f) - 1.0f;
    float a = knots.sample(knotSampler, uv, uint(j), level(m)).r;
    float b = knots.sample(knotSampler, uv, uint(j + 1), level(m)).r;
    float kv = a + (b - a) * f;
    return lod >= 1.0f ? kv : near + (kv - near) * lod;
}

// GraphitePaper.coverage: the mean of the two reads.
static float coverage(float L, float2 p, constant GraphiteParams &g, texture2d<float, access::read> h,
                      texture2d_array<float, access::sample> knots) {
    float a = coverage1(L, p, g.lod, g, h, knots);
    float b = coverage1(L, p * g.secondScale + g.secondOffset, g.lod + log2(g.secondScale), g, h, knots);
    return a + (b - a) * g.secondWeight;
}

// Reads the deposit by framebuffer fetch and writes it back with its stroke channels cleared; the ink blend (one,
// 1 - source alpha) lays s x (colour, 1).
struct GraphiteResolveOut {
    float4 color [[color(0)]];
    half4 deposit [[color(1)]];
};

fragment GraphiteResolveOut nibGraphiteResolve(GraphiteRVOut in [[stage_in]],
                                               half4 d [[color(1)]],
                                               constant GraphiteUniforms &u [[buffer(1)]],
                                               constant GraphiteStrokeInfo *strokes [[buffer(2)]],
                                               constant GraphiteParams &g [[buffer(3)]],
                                               texture2d<float, access::read> h [[texture(1)]],
                                               texture2d_array<float, access::sample> knots [[texture(2)]],
                                               const device InkMaskPiece *maskPieces [[buffer(4)]],
                                               const device InkMaskEdge *maskEdges [[buffer(5)]]) {
    GraphiteResolveOut o;
    if (d.r == 0.0h && d.a == 0.0h) {
        discard_fragment();
        o.color = float4(0.0f);
        o.deposit = d;
        return o;
    }
    float G = float(d.g);
    float k = float(d.r), L = float(d.a);
    float le = L + g.fill * k / (1.0f + k);
    float2 p = u.origin + in.position.xy / u.pixelsPerPoint;
    float4 col = strokes[in.stroke].color;
    float T = coverage(le, p, g, h, knots) * (1.0f - exp(-k)) * col.a;
    if (in.mask != 0xFFFFFFFFu) {
        T *= inkMaskCoverage(in.mask, p, u.ramp * u.pixel, maskPieces, maskEdges);
    }
    float cap = g.darkCap * (1.0f - g.sheen * clamp(le - 1.0f, 0.0f, 0.5f));
    float hd = max(cap - G, 0.0f) * T;
    o.deposit = half4(0.0h, half(G + hd), 0.0h, 0.0h);
    float s = hd / (1.0f - G);
    float3 rgb = col.a > 0.0f ? col.rgb / col.a : float3(0.0f);
    o.color = float4(rgb * s, s);
    return o;
}

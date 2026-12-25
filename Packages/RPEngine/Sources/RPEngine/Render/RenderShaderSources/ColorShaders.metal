// Phase 2 "Color" render node kernels.
//
// Compiled together with Spike/MetalSources/Shaders.metal,
// Render/RenderShaderSources/SkinShaders.metal and
// Render/RenderShaderSources/EyesTeethShaders.metal into ONE MTLLibrary by
// MetalContext (see MetalContext.shaderSources). The four files are concatenated
// in that fixed order and compiled in a single makeLibrary(source:) call, so
// adding this group costs **no extra compile** — still one per process, which is
// what RenderGraph.prewarm() relies on.
//
// Because it is one translation unit, this file must not redeclare anything the
// three earlier files declare. It deliberately *reuses* `kRPLuma` from
// SkinShaders.metal.
//
// Same conventions as the other three files:
//   image space = pixels, origin top-left, y down;
//   **value space = gamma-encoded sRGB, 0…1** (RenderQuality.pixelSpace,
//   ADR-0007). Two steps below — Exposure and White Balance — are physically
//   linear-light operations and say so: they convert, scale and convert back
//   inside one branch. Everything else is display-referred on purpose, which is
//   also what Photoshop's Curves/Contrast do and what
//   `panelpts/RetouchProUXP/commands.js` was written against.
//
// Why Metal and not a CIFilter chain, given docs/PLAN.md §1.3 says "Core Image +
// kernel" for this row: docs/ADR-0012. Short version — a golden test against a
// documented Double reference is the plan's Phase 2 bar, and CIColorControls /
// CIVibrance / CIToneCurve / CITemperatureAndTint have no published formula to
// write a reference against.

#include <metal_stdlib>
using namespace metal;

// ---------------------------------------------------------------------------
// 1. Auto D&B analysis: two-scale luminance on a small grid
//
// Port of `dodgeBurnMaps` in panelpts/RetouchProUXP/autoskin.js. That function
// worked on the panel's analysis raster — width SMALL_W = 320, height in
// proportion — and blurred the luminance plane twice: rBig = 0.055 x width
// (the large modelling blocks, which must survive) and rSmall = 0.012 x width
// (sensor noise and pores, which must not drive the correction). The deviation
// `small - big` is the local block error: negative means "darker than its
// surroundings" (dodge), positive means "brighter" (burn).
//
// Keeping the analysis on a 320-wide grid is not an approximation of the panel,
// it *is* the panel: same grid, same two fractions, same floors. It is also what
// makes the slider affordable — the alternative, two full-resolution RGBA blur
// layers, is 384 MB at 24 MP for one slider.
//
// The gf box kernels in Shaders.metal are not reused here because they filter a
// *pair* of textures at one radius, and this needs one texture at two different
// radii; pairing them would compute each blur twice.
// ---------------------------------------------------------------------------

struct ColorAnalysisParams {
    uint2 sourceSize;
    uint2 analysisSize;
};

/// Box-averages the source's luminance into the analysis grid. A block average
/// rather than a point sample: point sampling would alias exactly the pore-scale
/// detail the small blur exists to reject.
kernel void rp_color_luma_downsample(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> outLuma [[texture(1)]],
    constant ColorAnalysisParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.analysisSize.x || gid.y >= prm.analysisSize.y) { return; }
    // Integer block bounds, so the CPU reference lands on the same pixels.
    uint x0 = gid.x * prm.sourceSize.x / prm.analysisSize.x;
    uint y0 = gid.y * prm.sourceSize.y / prm.analysisSize.y;
    uint x1 = max(x0 + 1u, (gid.x + 1u) * prm.sourceSize.x / prm.analysisSize.x);
    uint y1 = max(y0 + 1u, (gid.y + 1u) * prm.sourceSize.y / prm.analysisSize.y);
    x1 = min(x1, prm.sourceSize.x);
    y1 = min(y1, prm.sourceSize.y);

    float sum = 0.0;
    float n = 0.0;
    for (uint y = y0; y < y1; ++y) {
        for (uint x = x0; x < x1; ++x) {
            sum += dot(source.read(uint2(x, y)).rgb, kRPLuma);
            n += 1.0;
        }
    }
    outLuma.write(float4((n > 0.0) ? sum / n : 0.0), gid);
}

struct ColorBoxParams {
    uint2 size;
    int radius;
};

/// Single-channel horizontal box, clamp-to-edge.
kernel void rp_color_box_h(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ColorBoxParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    int maxX = int(prm.size.x) - 1;
    float acc = 0.0;
    float n = 0.0;
    for (int d = -prm.radius; d <= prm.radius; ++d) {
        int x = clamp(int(gid.x) + d, 0, maxX);
        acc += input.read(uint2(uint(x), gid.y)).r;
        n += 1.0;
    }
    output.write(float4(acc / n), gid);
}

/// Single-channel vertical box, clamp-to-edge.
kernel void rp_color_box_v(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ColorBoxParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    int maxY = int(prm.size.y) - 1;
    float acc = 0.0;
    float n = 0.0;
    for (int d = -prm.radius; d <= prm.radius; ++d) {
        int y = clamp(int(gid.y) + d, 0, maxY);
        acc += input.read(uint2(gid.x, uint(y))).r;
        n += 1.0;
    }
    output.write(float4(acc / n), gid);
}

// ---------------------------------------------------------------------------
// 2. The "Color" composite
//
// One pass; three bound textures besides the picture, and the tables of
// `ColorResponse`:
//
//   curveLUT — 256 x 1 RGBA32Float, the fixed film curve (ColorToneCurve);
//   dnbBig   — analysis-grid luminance, blurred at rBig, twice;
//   dnbSmall — analysis-grid luminance, blurred at rSmall, once.
//
// The two analysis textures are only read inside the Auto D&B branch, and are
// bound to the LUT texture when that slider is 0 — a valid binding that is never
// sampled, the same substitution the eyes/teeth composite makes for an unused
// layer.
//
// The step order below is fixed and the Double reference in RPEngineTests
// reproduces it step for step; changing it changes the picture, so it is part of
// the contract, not an implementation detail.
// ---------------------------------------------------------------------------

struct ColorParams {
    // float4 first so Metal's 16-byte alignment and Swift's agree with no
    // padding surprises in between (ColorRenderNodeTests pins the stride).
    // Amounts are signed, -1…1 (docs/ADR-0016), unless marked 0…1.
    float4 hslA;   // red, orange, yellow, green
    float4 hslB;   // aqua, blue, purple, magenta
    float4 hueA;         // the same bands' hue rotation
    float4 hueB;
    float4 luminanceA;   // and luminance
    float4 luminanceB;
    // Per unit of zone weight, already scaled by the zone's saturation
    // (ColorResponse.grade).
    float4 tintShadows;
    float4 tintMidtones;
    float4 tintHighlights;
    float4 tintGlobal;
    /// Linear-sRGB white-balance gain for `wbTemperature`, computed on the CPU
    /// by `WhiteBalance.linearRGBGain` (docs/ADR-0023): a Bradford chromatic
    /// adaptation from the declared illuminant to the photograph's own neutral.
    /// **Exactly the identity when `wbTemperature == 0`**.
    float3x3 wbMatrix;
    /// Linear ProPhoto before the tone curve (docs/ADR-0062): the calibration, read when
    /// `mixesPrimaries` is 1, and the preset's white balance, read when `shiftsWhite` is.
    float3x3 primaries;
    float3x3 presetShift;
    float3x3 toProPhoto;    // linear sRGB -> linear ProPhoto
    float3x3 fromProPhoto;
    uint2 size;
    uint2 analysisSize;
    float exposure;        // the photo's own light, before anything else
    float wbTemperature;
    float wbTint;
    float vibrance;
    float saturation;
    float curves;          //  0…1  (one-directional)
    float autoDodgeBurn;   //  0…1  (one-directional)
    uint curveLUTSize;
    // "Tạo khối" (Contour, docs/PLAN.md §6.2). 0 = the group is off. The three
    // sliders' amounts are baked into each lobe's `strength`.
    uint contourLobeCount;
    // 1 = the step has something to do.
    uint mixesPrimaries;
    uint mixesBands;
    uint develops;         // `kRPTableDevelop` is not just the tone curve
    uint movesLight;       // highlights or shadows
    uint movesTones;       // whites, blacks, contrast or the drawn curve
    uint drawsChannels;    // a curve for one channel
    uint tintsZones;
    uint usesProPhoto;     // any of these
    uint shiftsWhite;
};

// The tables of `ColorResponse.Table`, `kRPTableCount` entries each, in this order.
constant uint kRPTableCount = 257;
constant float kRPTableReach = 1.5;
constant uint kRPTableUnbase = 0, kRPTableDevelop = 1, kRPTableHighlights = 2, kRPTableShadows = 4,
    kRPTableWhites = 7, kRPTableBlacks = 9, kRPTableContrast = 11, kRPTableDrawn = 12,
    kRPTableZones = 13, kRPTableChannels = 16, kRPTableBase = 19;
constant float3 kRPProPhotoLuma = float3(0.28804, 0.71187, 0.00009);

/// One soft ellipse of the contour mask, in image pixels. Must match
/// `ContourLobe` in ContourMask.swift field for field (the Swift side pins the
/// stride in a test).
struct ContourLobe {
    float2 centre;
    float2 axisU;        // unit; the short axis is its perpendicular (-y, x)
    float2 halfExtent;   // (along axisU, across it), pixels — always a fraction
                         // of faceWidth on the CPU side, never a pixel constant
    float strength;      // signed: + dodges (highlight), - burns (shadow)
    float pad;
};

/// Stops of exposure at slider ±100 — **five**, Lightroom's convention
/// (docs/ADR-0023). It was 1.0 until 2026-09-21, on the argument that "a portrait
/// that needs more than a stop needs a re-shoot"; that argument is wrong for the
/// one thing this group exists to do, which is *correct* a file that arrived
/// wrong, and a frame off the a6300 metered two stops down cannot be rescued by
/// a slider that stops at one. `exp2(amount * stops)` is symmetric in *stops*:
/// -100 is 1/32x, the exact inverse of +100's 32x, which a mirrored linear gain
/// (1 ± amount) would not be.
constant float kRPExposureStops = 5.0;
/// Green pulled down at "WB tint" = 100, i.e. toward magenta; pushed up (toward
/// green) at -100. Applied as pow(1 - gain, amount), so the two ends of the
/// slider are exact channel-wise inverses of each other.
///
/// Deliberately untouched by the 2026-09-21 temperature rework (docs/ADR-0023):
/// tint is the green/magenta axis *off* the Planckian locus, it has no Kelvin
/// meaning, and Lightroom keeps it on its own small relative scale too.
constant float kRPWBTintGain = 0.12;
/// Auto D&B: mask gain. autoskin.js used `k = strength / 50 * 9` on 0…255
/// luminance, i.e. `|dev| * 18` on 0…1 values at strength 100 — "one stop of
/// local error fills the mask".
constant float kRPDnBGain = 18.0;
/// Auto D&B dodge curve, fitted to commands.js's [[0,0],[128,146],[255,255]]:
/// x^0.8091 sends 128/255 to 146/255 exactly.
constant float kRPDodgeGamma = 0.8091;
/// Auto D&B burn curve, fitted to [[0,0],[128,110],[255,255]].
constant float kRPBurnGamma = 1.2199;
/// "Tạo khối": the same step with stronger curves. With Auto D&B's two, all three
/// sliders at 100 changed a photo by 16/255 at most (docs/ADR-0058).
constant float kRPContourDodgeGamma = 0.60;
constant float kRPContourBurnGamma = 1.60;
/// How much of the step scales the colour instead of bending each channel.
constant float kRPContourDodgeScaled = 0.50;
constant float kRPContourBurnScaled = 0.25;

/// sRGB transfer function, gamma-encoded -> linear light.
static inline float3 rp_color_to_linear(float3 c)
{
    float3 x = max(c, 0.0);
    float3 lo = x / 12.92;
    float3 hi = pow((x + 0.055) / 1.055, 2.4);
    return select(hi, lo, x <= 0.04045);
}

/// Linear light -> gamma-encoded sRGB.
static inline float3 rp_color_to_srgb(float3 c)
{
    float3 x = max(c, 0.0);
    float3 lo = x * 12.92;
    float3 hi = 1.055 * pow(x, 1.0 / 2.4) - 0.055;
    return select(hi, lo, x <= 0.0031308);
}

/// HSV hue in degrees, 0…360. Undefined for a neutral colour, where it returns
/// 0 — harmless, because every consumer multiplies by a saturation difference
/// that is zero there.
static inline float rp_color_hue(float3 c)
{
    float hi = max(c.r, max(c.g, c.b));
    float lo = min(c.r, min(c.g, c.b));
    float d = hi - lo;
    if (d <= 1e-6) { return 0.0; }
    float h;
    if (hi == c.r)      { h = fmod((c.g - c.b) / d, 6.0); }
    else if (hi == c.g) { h = (c.b - c.r) / d + 2.0; }
    else                { h = (c.r - c.g) / d + 4.0; }
    h *= 60.0;
    return (h < 0.0) ? h + 360.0 : h;
}

/// One channel of the curve LUT, linearly interpolated between entries.
static inline float rp_color_curve(
    texture2d<float, access::read> lut, uint n, float x, uint channel)
{
    float u = saturate(x) * float(n - 1u);
    uint i0 = uint(floor(u));
    uint i1 = min(i0 + 1u, n - 1u);
    float f = u - float(i0);
    float a = lut.read(uint2(i0, 0u))[channel];
    float b = lut.read(uint2(i1, 0u))[channel];
    return a + (b - a) * f;
}

/// Bilinear read of an analysis-grid texture at an image pixel centre.
///
/// Done by hand rather than through a `sampler`: a sampler's interpolation
/// weights are fixed-point and implementation-defined, and this value has to be
/// reproducible by a `Double` CPU reference to 45 dB.
static inline float rp_color_analysis(
    texture2d<float, access::read> t, uint2 gid, uint2 imageSize, uint2 n)
{
    float2 p =
        (float2(gid) + 0.5) * (float2(n) / float2(imageSize)) - 0.5;
    p = clamp(p, float2(0.0), float2(n) - 1.0);
    uint x0 = uint(floor(p.x));
    uint y0 = uint(floor(p.y));
    uint x1 = min(x0 + 1u, n.x - 1u);
    uint y1 = min(y0 + 1u, n.y - 1u);
    float fx = p.x - float(x0);
    float fy = p.y - float(y0);
    float a = t.read(uint2(x0, y0)).r;
    float b = t.read(uint2(x1, y0)).r;
    float c = t.read(uint2(x0, y1)).r;
    float d = t.read(uint2(x1, y1)).r;
    return mix(mix(a, b, fx), mix(c, d, fx), fy);
}

/// The contour mask at one pixel centre: the signed sum of every lobe, clamped
/// to -1…1.
///
/// Positive means "highlight here" and negative means "shadow here"; the caller
/// turns that into the *existing* dodge/burn LUT step. The falloff is
/// `1 - smoothstep(0, 1, r)` on the ellipse's normalised radius, i.e. 1 at the
/// centre and 0 at the rim with zero slope at both ends, so two overlapping lobes
/// blend and a lobe's rim never shows as an edge.
///
/// Summation order is the buffer's order and the clamp is last — the `Double` CPU
/// reference (`ContourMask.value(at:lobes:)`) does the same two things in the same
/// order, because a different order would be a different float32 sum.
static inline float rp_contour_mask(
    constant ContourLobe *lobes, uint count, uint2 gid)
{
    float2 p = float2(gid) + 0.5;
    float m = 0.0;
    for (uint i = 0; i < count; ++i) {
        float2 d = p - lobes[i].centre;
        float2 u = lobes[i].axisU;
        float a = dot(d, u) / lobes[i].halfExtent.x;
        float b = dot(d, float2(-u.y, u.x)) / lobes[i].halfExtent.y;
        float r2 = a * a + b * b;
        if (r2 >= 1.0) { continue; }
        float r = sqrt(r2);
        m += lobes[i].strength * (1.0 - r * r * (3.0 - 2.0 * r));
    }
    return clamp(m, -1.0, 1.0);
}

/// A table at `x`, 0…1.
template <typename Pointer>
static inline float rp_table(Pointer tables, uint table, float x)
{
    float u = saturate(x) * float(kRPTableCount - 1u);
    uint i0 = min(uint(u), kRPTableCount - 2u);
    uint at = table * kRPTableCount + i0;
    return mix(tables[at], tables[at + 1u], u - float(i0));
}

static inline float rp_encode(float x) { return rp_color_to_srgb(float3(x)).x; }
static inline float rp_decode(float x) { return rp_color_to_linear(float3(x)).x; }

/// `c` with its largest channel at `hi`, its smallest at `lo` and the third where it was
/// between them: a tone curve that keeps the hue.
static inline float3 rp_between(float3 c, float oldHi, float oldLo, float hi, float lo)
{
    return lo + (hi - lo) * ((c - oldLo) / max(oldHi - oldLo, 1e-7));
}

static inline float rp_max3(float3 c) { return max(c.r, max(c.g, c.b)); }
static inline float rp_min3(float3 c) { return min(c.r, min(c.g, c.b)); }

/// The eight HSL sliders of a band, before the tone curve, in ProPhoto (docs/ADR-0062).
/// The weights of the two bands a hue lies between add up to 1.
static inline float3 rp_color_bands(
    float3 u, constant ColorParams &prm, constant float *tables)
{
    const float centres[9] = { 0.0, 30.0, 55.0, 95.0, 160.0, 230.0, 275.0, 330.0, 360.0 };
    const float turnUp[8] = { 30.0, 30.0, 36.0, 58.5, 63.0, 40.5, 49.5, 30.0 };
    const float turnDown[8] = { 30.0, 30.0, 30.0, 36.0, 58.5, 63.0, 40.5, 49.5 };
    float hi = rp_max3(u);
    float lo = rp_min3(u);
    if (hi - lo <= 1e-6) { return u; }
    float hue = rp_color_hue(u);
    uint a = 7;
    while (a > 0u && hue < centres[a]) { --a; }
    uint b = (a + 1u) % 8u;
    float t = (hue - centres[a]) / (centres[a + 1u] - centres[a]);
    float turn = 0.0, more = 0.0, light = 0.0;
    for (uint i = 0; i < 2; ++i) {
        uint band = (i == 0u) ? a : b;
        float w = (i == 0u) ? 1.0 - t : t;
        float h = (band < 4u) ? prm.hueA[band] : prm.hueB[band - 4u];
        turn += w * h * ((h > 0.0) ? turnUp[band] : turnDown[band]);
        more += w * ((band < 4u) ? prm.hslA[band] : prm.hslB[band - 4u]);
        light += w * ((band < 4u) ? prm.luminanceA[band] : prm.luminanceB[band - 4u]);
    }
    more = clamp(more, -1.0, 1.0);

    float saturation = saturate((hi - lo) / hi);
    float held = pow(1.0 - saturation, 1.0 / 2.2);
    float chroma = 1.0 - held;
    if (more < 0.0) {
        chroma *= 1.0 + more;
    } else if (more > 0.0) {
        // Less for a colour that is strong or bright already.
        float room = max(2.0 * (1.0 - chroma / 0.62), 0.02);
        float bright = pow(min(hi, 1.0), 1.0 / 2.2);
        float cap = max(3.2 * pow(max(1.0 - bright, 0.0), 1.1), 0.05);
        float gain = 1.0 / pow(1.0 / (room * room * room) + 1.0 / (cap * cap * cap), 1.0 / 3.0);
        chroma *= 1.0 + more * 0.35 / (1.0 - 0.65 * more) * gain * 1.15;
    }
    float after = 1.0 - pow(max(1.0 - chroma, 0.0), 2.2);

    float tone = rp_encode(min(hi, 1.0));
    // How bright the tone curve will show it.
    float shown = rp_table(tables, kRPTableBase, tone);
    float stops = min(5.4 * pow(shown, 1.45), 3.9) * saturation * light;
    if (stops > 0.0) { stops *= 1.0 - min(0.28 * stops, 0.45); }
    hi *= exp2(stops + min(more, 0.0) * 0.83 * saturation);
    float3 k = fmod(float3(5.0, 3.0, 1.0) + (hue + turn + 360.0) / 60.0, 6.0);
    return hi * (1.0 - after * clamp(min(k, 4.0 - k), 0.0, 1.0));
}

/// "Độ rực", after the tone curve. Down takes the strongest colours along the least; up
/// lifts pale colours and leaves skin mostly alone.
static inline float3 rp_color_vibrance(float3 c, float amount)
{
    float hi = rp_max3(c);
    float s = saturate(1.0 - rp_min3(c) / max(hi, 1e-9));
    if (s <= 1e-6) { return c; }
    float room = saturate(1.0 - (rp_encode(hi) - 0.55) / 0.45);
    float t = fabs(amount);
    float colour, light;
    if (amount < 0.0) {
        colour = 1.0 - (0.96 - 0.58 * pow(s, 1.35)) * pow(t, 0.86);
        float off = (s - 0.6) / 0.65;
        light = 1.0 - 0.48 * (1.0 - off * off) * min(1.0, s / 0.1) * room * pow(t, 1.32);
    } else {
        float h = rp_color_hue(c);
        float skin = (h < 20.0) ? 0.25 : (h < 40.0) ? 0.25 + (h - 20.0) / 40.0
            : (h < 55.0) ? 0.75 + (h - 40.0) / 60.0 : (h < 325.0) ? 1.0
            : (h < 340.0) ? 1.0 - (h - 325.0) / 30.0 : 0.5 - (h - 340.0) / 80.0;
        float pale = s / 0.5;
        pale *= pale;
        colour = 1.0 + 1.5 / (1.0 + pale * pale) * skin * pow(t, 1.8);
        light = 1.0 + 0.13 * min(1.0, s / 0.5) * (1.0 - 0.6 * saturate((s - 0.8) / 0.2))
            * room * t;
    }
    float after = min(s * colour, 1.0);
    return min(hi * light, 1.0) * (1.0 - after / s * (1.0 - c / max(hi, 1e-9)));
}

// ---------------------------------------------------------------------------
// Highlights, Shadows, Whites and Blacks follow how the picture is lit (docs/ADR-0062):
// one pass counts its tones on the analysis grid, one thread turns the counts and the
// sliders into the two curves every pixel then reads.
// ---------------------------------------------------------------------------

constant uint kRPToneBins = 256;

struct ColorStatisticsParams {
    float3x3 toProPhoto;
    uint2 sourceSize;
    uint2 analysisSize;
};

/// Counts luminance, largest and smallest channel, encoded.
kernel void rp_color_statistics(
    texture2d<float, access::read> source [[texture(0)]],
    device atomic_uint *counts [[buffer(0)]],
    constant ColorStatisticsParams &prm [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.analysisSize.x || gid.y >= prm.analysisSize.y) { return; }
    uint2 from = gid * prm.sourceSize / prm.analysisSize;
    uint2 to = min(max(from + 1u, (gid + 1u) * prm.sourceSize / prm.analysisSize), prm.sourceSize);
    // At most eight samples each way: more change nothing.
    uint2 stride = max((to - from + 7u) / 8u, uint2(1u));
    float3 sum = 0.0;
    float n = 0.0;
    for (uint y = from.y; y < to.y; y += stride.y) {
        for (uint x = from.x; x < to.x; x += stride.x) {
            sum += saturate(source.read(uint2(x, y)).rgb);
            n += 1.0;
        }
    }
    float3 c = saturate(prm.toProPhoto * rp_color_to_linear(sum / max(n, 1.0)));
    float3 tones = rp_color_to_srgb(float3(dot(c, kRPProPhotoLuma), rp_max3(c), rp_min3(c)));
    for (uint i = 0; i < 3; ++i) {
        uint bin = min(uint(tones[i] * float(kRPToneBins)), kRPToneBins - 1u);
        atomic_fetch_add_explicit(&counts[i * kRPToneBins + bin], 1u, memory_order_relaxed);
    }
}

static inline float rp_percentile(device const uint *counts, float share)
{
    uint total = 0;
    for (uint i = 0; i < kRPToneBins; ++i) { total += counts[i]; }
    float wanted = share * float(total);
    float before = 0.0;
    for (uint i = 0; i < kRPToneBins; ++i) {
        float here = float(counts[i]);
        if (here > 0.0 && before + here >= wanted) {
            return (float(i) + (wanted - before) / here) / float(kRPToneBins);
        }
        before += here;
    }
    return 1.0;
}

/// Writes two curves of `kRPTableCount` entries: what light is multiplied by at an encoded
/// luminance (Highlights, then Shadows), and an encoded value to an encoded value (Whites,
/// Blacks, Contrast, the drawn curve). Neither ever turns down.
kernel void rp_color_resolve(
    device const uint *counts [[buffer(0)]],
    constant float *tables [[buffer(1)]],
    device float *curves [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid > 0u) { return; }
    float median = rp_percentile(counts, 0.5);
    float dark = saturate((0.5 - median) / 0.15);
    float spread = rp_percentile(counts, 0.9) - median;
    float whiteShort = saturate((0.98 - rp_percentile(counts + kRPToneBins, 0.99)) / 0.115);
    float blackShort = saturate((rp_percentile(counts + 2u * kRPToneBins, 0.01) - 0.07) / 0.12);

    float light[2 * kRPTableCount];
    float ends[2 * kRPTableCount];
    float4 highest = 0.0;
    for (uint i = 0; i < kRPTableCount; ++i) {
        float x = float(i) / float(kRPTableCount - 1u);
        constant float *h = tables + kRPTableHighlights * kRPTableCount + i;
        constant float *s = tables + kRPTableShadows * kRPTableCount + i;
        constant float *w = tables + kRPTableWhites * kRPTableCount + i;
        constant float *b = tables + kRPTableBlacks * kRPTableCount + i;
        uint n = kRPTableCount;
        float4 y = x + float4(
            h[0] + h[n] * dark, s[0] + s[n] * dark + s[2u * n] * spread,
            mix(w[0], w[n], whiteShort), mix(b[0], b[n], blackShort));
        highest = max(highest, saturate(y));
        light[i] = highest.x;
        light[n + i] = highest.y;
        ends[i] = highest.z;
        ends[n + i] = highest.w;
    }
    for (uint i = 0; i < kRPTableCount; ++i) {
        float x = float(max(i, 1u)) / float(kRPTableCount - 1u);
        float y = rp_table((thread float *)light, 1u, light[max(i, 1u)]);
        curves[i] = rp_decode(y) / rp_decode(x);
        float t = rp_table((thread float *)ends, 1u, ends[i]);
        t = rp_table(tables, kRPTableContrast, t);
        curves[kRPTableCount + i] = rp_table(tables, kRPTableDrawn, t);
    }
}

kernel void rp_color_composite(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> curveLUT [[texture(1)]],
    texture2d<float, access::read> dnbBig [[texture(2)]],
    texture2d<float, access::read> dnbSmall [[texture(3)]],
    texture2d<float, access::write> destination [[texture(4)]],
    constant ColorParams &prm [[buffer(0)]],
    constant ContourLobe *contourLobes [[buffer(1)]],
    constant float *tables [[buffer(2)]],
    constant float *toneCurves [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 src = source.read(gid);

    // Absolute: a signed sum would read "exposure +50, temperature -50" as nothing on.
    float active = fabs(prm.exposure) + fabs(prm.wbTemperature) + fabs(prm.wbTint)
                 + prm.curves + prm.autoDodgeBurn + float(prm.usesProPhoto);
    // Bit-exact passthrough with every slider at 0. Each step below is already
    // the identity at 0, but the final clamp is not, and "slider at 0 changes
    // nothing" has to hold for out-of-range inputs too.
    //
    // Contour is tested separately rather than added to `active`: its amounts do
    // not reach the kernel as scalars (they are baked into the lobes), and a
    // frame with contour up but every colour slider at 0 must still take the
    // branch below.
    if (!(active > 0.0) && prm.contourLobeCount == 0u) {
        destination.write(src, gid);
        return;
    }

    float3 c = src.rgb;

    // 1. Auto D&B. First, because its analysis was measured on the incoming
    //    picture: it is a correction of *this* frame's local luminance error,
    //    and every step after it is a global grade on the corrected frame.
    if (prm.autoDodgeBurn > 0.0) {
        float big = rp_color_analysis(dnbBig, gid, prm.size, prm.analysisSize);
        float small = rp_color_analysis(dnbSmall, gid, prm.size, prm.analysisSize);
        float dev = small - big;   // < 0 darker than its surroundings -> dodge
        float w = min(1.0, fabs(dev) * kRPDnBGain * prm.autoDodgeBurn);
        float g = (dev < 0.0) ? kRPDodgeGamma : kRPBurnGamma;
        c = mix(c, pow(max(c, 0.0), float3(g)), w);
    }

    // 1b. Contour ("Tạo khối", docs/PLAN.md §6.2). The same dodge/burn step
    //     as Auto D&B above, with stronger gammas (docs/ADR-0058) and
    //     the landmark-anchored mask supplying the weight and the direction where
    //     Auto D&B has the frame's own local luminance error supply both. That is
    //     the whole difference between the two, and it is why this needed no new
    //     kernel: a contour is a dodge/burn that knows where the cheekbone is.
    //
    //     Immediately after Auto D&B and before the grade, for the same reason:
    //     it is a modelling correction of the incoming picture, and everything
    //     from step 2 on is a global grade of the corrected one.
    //
    //     Outside every lobe the mask is exactly 0, `w` is exactly 0, and `mix`
    //     with t = 0 returns `c` bit-for-bit — which is what makes "the forehead
    //     centre moved by exactly 0" a measurable claim and not a tolerance.
    if (prm.contourLobeCount > 0u) {
        float m = rp_contour_mask(contourLobes, prm.contourLobeCount, gid);
        float w = fabs(m);
        if (w > 0.0) {
            float3 base = max(c, 0.0);
            // A gamma alone turns a shadow red and a highlight pale; scaling alone turns a
            // shadow grey. Some of each keeps the colour of the skin.
            float g = (m > 0.0) ? kRPContourDodgeGamma : kRPContourBurnGamma;
            float k = pow(clamp(dot(base, kRPLuma), 1e-4, 1.0), g - 1.0);
            // No channel past white.
            k = min(k, max(1.0, 1.0 / max(max(base.r, max(base.g, base.b)), 1e-4)));
            float3 shaped = mix(
                pow(base, float3(g)), base * k,
                (m > 0.0) ? kRPContourDodgeScaled : kRPContourBurnScaled);
            c = mix(c, shaped, w);
        }
    }

    // 2. Exposure + White Balance, in **linear light**. Both are scalings of the
    //    light that reached the sensor, so both belong here and not in the
    //    display-referred space the rest of this file works in; doing them
    //    together pays for the transfer function once.
    if (prm.exposure != 0.0 || prm.wbTemperature != 0.0 || prm.wbTint != 0.0) {
        float3 lin = rp_color_to_linear(c);
        lin *= exp2(prm.exposure * kRPExposureStops);
        // Temperature: the CPU-built Bradford adaptation matrix (see wbMatrix
        // above and docs/ADR-0023). Exactly the identity at wbTemperature == 0,
        // so "only Exposure moved" is still bit-exact.
        float3 adapted = prm.wbMatrix * lin;
        // Tint: unchanged from docs/ADR-0012 — one channel, one pow, no Kelvin.
        float3 tint = float3(1.0, pow(1.0 - kRPWBTintGain, prm.wbTint), 1.0);
        adapted *= tint;
        // Renormalise so the white balance changes the colour of the light and
        // not the amount of it: divide by what the pair does to a linear white.
        // kRPLuma's weights are the Rec.709 luminance coefficients, and here —
        // unlike everywhere else in this package — they are applied to genuinely
        // linear values, which is what they are for.
        float3 white = (prm.wbMatrix * float3(1.0)) * tint;
        adapted /= max(dot(white, kRPLuma), 1e-4);
        c = rp_color_to_srgb(adapted);
    }

    // 3. The grade, as Camera Raw was measured to do it (docs/ADR-0062): colours are mixed
    //    in linear ProPhoto *before* the camera profile's tone curve, tones are moved after it.
    if (prm.usesProPhoto != 0u) {
        c = saturate(prm.toProPhoto * rp_color_to_linear(c));

        if (prm.mixesPrimaries != 0u || prm.mixesBands != 0u || prm.saturation != 0.0
            || prm.develops != 0u || prm.shiftsWhite != 0u) {
            float hi = rp_max3(c);
            float lo = rp_min3(c);
            float3 u = rp_between(
                c, hi, lo, rp_decode(rp_table(tables, kRPTableUnbase, rp_encode(hi))),
                rp_decode(rp_table(tables, kRPTableUnbase, rp_encode(lo))));
            if (prm.shiftsWhite != 0u) {
                // Less and less near white: where the sensor was full there is no colour of
                // light to correct, and a tinted sky would show an outline.
                float whiteness = saturate((rp_encode(lo) - 0.75) / 0.25);
                u = max(mix(prm.presetShift * u, u, pow(whiteness, 3.5)), 0.0);
            }
            if (prm.mixesPrimaries != 0u) { u = max(prm.primaries * u, 0.0); }
            if (prm.mixesBands != 0u) { u = rp_color_bands(u, prm, tables); }
            if (prm.saturation != 0.0) {
                float y = dot(u, kRPProPhotoLuma);
                u = max(y + (u - y) * (1.0 + prm.saturation), 0.0);
            }
            hi = rp_max3(u);
            lo = rp_min3(u);
            c = rp_between(
                u, hi, lo,
                rp_decode(rp_table(tables, kRPTableDevelop, rp_encode(hi) / kRPTableReach)),
                rp_decode(rp_table(tables, kRPTableDevelop, rp_encode(lo) / kRPTableReach)));
        }

        if (prm.vibrance != 0.0) { c = rp_color_vibrance(c, prm.vibrance); }

        // Highlights and Shadows scale the light, so colours keep their strength.
        if (prm.movesLight != 0u) {
            c = saturate(c * rp_table(toneCurves, 0u, rp_encode(dot(c, kRPProPhotoLuma))));
        }
        // The rest is a curve, and curves raise the colour with the contrast.
        if (prm.movesTones != 0u) {
            float hi = rp_max3(c);
            float lo = rp_min3(c);
            c = rp_between(
                c, hi, lo, rp_decode(rp_table(toneCurves, 1u, rp_encode(hi))),
                rp_decode(rp_table(toneCurves, 1u, rp_encode(lo))));
        }
        if (prm.drawsChannels != 0u) {
            float3 x = rp_color_to_srgb(c);
            c = rp_color_to_linear(float3(
                rp_table(tables, kRPTableChannels, x.r),
                rp_table(tables, kRPTableChannels + 1u, x.g),
                rp_table(tables, kRPTableChannels + 2u, x.b)));
        }

        // A tint works on the odds x / (1 - x), so black and white stay.
        if (prm.tintsZones != 0u) {
            c = clamp(c, 1e-6, 1.0 - 1e-6);
            float y = rp_encode(dot(c, kRPProPhotoLuma));
            float3 odds = c / (1.0 - c);
            odds *= max(1.0 + rp_table(tables, kRPTableZones, y) * prm.tintShadows.rgb, 0.15);
            odds /= max(
                1.0 - rp_table(tables, kRPTableZones + 2u, y) * prm.tintHighlights.rgb, 0.27);
            odds *= exp(
                rp_table(tables, kRPTableZones + 1u, y) * prm.tintMidtones.rgb
                + prm.tintGlobal.rgb);
            c = odds / (1.0 + odds);
        }
        c = rp_color_to_srgb(saturate(prm.fromProPhoto * c));
    }

    // 4. Curves: the fixed per-channel film LUT (ColorToneCurve). ONE-DIRECTIONAL
    //    (0…1): extrapolating past 0 would send the curve's lifted toe (0.030)
    //    negative and crush the bottom 3 % of the range to black. docs/ADR-0016.
    if (prm.curves > 0.0) {
        float3 f = float3(
            rp_color_curve(curveLUT, prm.curveLUTSize, c.r, 0u),
            rp_color_curve(curveLUT, prm.curveLUTSize, c.g, 1u),
            rp_color_curve(curveLUT, prm.curveLUTSize, c.b, 2u));
        c = mix(c, f, prm.curves);
    }

    destination.write(float4(clamp(c, 0.0, 1.0), src.a), gid);
}

// Texture, Clarity, Dehaze (rp_fx_detail) and vignette, grain (rp_fx_finish).
// docs/ADR-0036. Gamma-encoded sRGB like the rest; reuses SkinShaders' kRPLuma and
// ColorShaders' tables.

struct FXGridParams {
    uint2 size;      // source of rp_fx_stats, otherwise the grid
    uint2 gridSize;
    int radius;
};

/// Block means of (Y, D, Y·Y, Y·D). D is the darkest channel: haze lifts it.
kernel void rp_fx_stats(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> grid [[texture(1)]],
    constant FXGridParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.gridSize)) { return; }
    uint2 lo = gid * prm.size / prm.gridSize;
    uint2 hi = min(max(lo + 1u, (gid + 1u) * prm.size / prm.gridSize), prm.size);
    float2 sum = 0.0;
    for (uint y = lo.y; y < hi.y; ++y) {
        for (uint x = lo.x; x < hi.x; ++x) {
            float3 c = saturate(source.read(uint2(x, y)).rgb);
            sum += float2(dot(c, kRPLuma), min(c.r, min(c.g, c.b)));
        }
    }
    float2 m = sum / float((hi.x - lo.x) * (hi.y - lo.y));
    grid.write(float4(m, m.x * m.x, m.x * m.y), gid);
}

static inline float4 rp_fx_box(
    texture2d<float, access::read> t, uint2 gid, int radius, int2 axis, int limit)
{
    int at = (axis.x != 0) ? int(gid.x) : int(gid.y);
    int lo = max(at - radius, 0);
    int hi = min(at + radius, limit - 1);
    float4 sum = 0.0;
    for (int i = lo; i <= hi; ++i) { sum += t.read(uint2(int2(gid) + axis * (i - at))); }
    return sum / float(hi - lo + 1);
}

kernel void rp_fx_box_h(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> grid [[texture(1)]],
    constant FXGridParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.gridSize)) { return; }
    grid.write(rp_fx_box(source, gid, prm.radius, int2(1, 0), int(prm.gridSize.x)), gid);
}

kernel void rp_fx_box_v(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> grid [[texture(1)]],
    constant FXGridParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.gridSize)) { return; }
    grid.write(rp_fx_box(source, gid, prm.radius, int2(0, 1), int(prm.gridSize.y)), gid);
}

/// Guided-filter lines: smooth Y ~ a.x·Y + a.y, smooth D ~ a.z·Y + a.w. Both
/// follow the photo's edges, which is what keeps halos away.
kernel void rp_fx_lines(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> grid [[texture(1)]],
    constant FXGridParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.gridSize)) { return; }
    float4 m = source.read(gid);
    float variance = max(m.z - m.x * m.x, 0.0) + 0.01;
    float a = (variance - 0.01) / variance;
    float b = (m.w - m.x * m.y) / variance;
    grid.write(float4(a, m.x * (1.0 - a), b, m.y - b * m.x), gid);
}

struct FXDetailParams {
    uint2 size;
    uint2 gridSize;
    float texture;   // -1…1
    float clarity;   // -1…1
    float dehaze;    // -1…1
    float spacing;   // pixels between two taps of the texture window
    uint usesGrid;
};

constant float kRPClarityMax = 0.8;
constant float kRPTextureMax = 1.0;
constant float kRPDehazeMax = 0.8;
constant float kRPHazeMax = 0.35;

kernel void rp_fx_detail(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> lines [[texture(1)]],
    texture2d<float, access::write> destination [[texture(2)]],
    constant FXDetailParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    float4 src = source.read(gid);
    float3 c = src.rgb;
    float y = dot(c, kRPLuma);
    float lift = 0.0;

    if (prm.texture != 0.0) {
        // An edge-keeping average of the pores' neighbourhood; what it leaves
        // out is the texture.
        float sum = 0.0;
        float weights = 0.0;
        int2 top = int2(prm.size) - 1;
        for (int j = -2; j <= 2; ++j) {
            for (int i = -2; i <= 2; ++i) {
                int2 at = clamp(int2(gid) + int2(round(float2(i, j) * prm.spacing)), int2(0), top);
                float v = dot(source.read(uint2(at)).rgb, kRPLuma);
                float d = (v - y) / 0.12;
                float w = exp(-0.25 * float(i * i + j * j) - d * d);
                sum += w * v;
                weights += w;
            }
        }
        lift += prm.texture * kRPTextureMax * (y - sum / weights);
    }

    float veil = 0.0;
    if (prm.usesGrid != 0u) {
        float2 p = (float2(gid) + 0.5) * float2(prm.gridSize) / float2(prm.size) - 0.5;
        p = clamp(p, float2(0.0), float2(prm.gridSize) - 1.0);
        uint2 a = uint2(floor(p));
        uint2 b = min(a + 1u, prm.gridSize - 1u);
        float2 f = p - float2(a);
        float4 k = mix(
            mix(lines.read(a), lines.read(uint2(b.x, a.y)), f.x),
            mix(lines.read(uint2(a.x, b.y)), lines.read(b), f.x), f.y);
        // Black and white have no local contrast to give.
        float edge = 2.0 * saturate(y) - 1.0;
        lift += prm.clarity * kRPClarityMax * (y - (k.x * y + k.y)) * (1.0 - edge * edge * edge * edge);
        veil = saturate(k.z * y + k.w);
    }
    c += lift;

    // Haze is white light laid over the picture: more where even the darkest
    // channel is bright.
    if (prm.dehaze > 0.0) {
        float v = prm.dehaze * kRPDehazeMax * veil;
        c = (c - v) / (1.0 - v);
    } else if (prm.dehaze < 0.0) {
        c = mix(c, float3(0.92), -prm.dehaze * kRPHazeMax * (0.4 + 0.6 * veil));
    }
    destination.write(float4(saturate(c), src.a), gid);
}

struct FXFinishParams {
    float2 origin;   // the crop's own axes: position = origin + x·stepX + y·stepY,
    float2 stepX;    // -1…1 across what is left of the photo
    float2 stepY;
    uint2 size;
    float vignette;  // -1…1
    float middle;    // radius where half of the vignette is reached, corner = 1
    float grain;     // strength at mid grey
    float cell;      // grain size, pixels
};

static inline float rp_fx_hash(int2 p)
{
    uint h = uint(p.x) * 374761393u + uint(p.y) * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h ^= h >> 16;
    return float(h & 0xffffu) / 32767.5 - 1.0;
}

kernel void rp_fx_finish(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant FXFinishParams &prm [[buffer(0)]],
    constant float *tables [[buffer(1)]],  // unbase, base
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    float4 src = source.read(gid);
    float3 c = src.rgb;
    float2 p = float2(gid) + 0.5;

    if (prm.vignette != 0.0) {
        float2 u = prm.origin + p.x * prm.stepX + p.y * prm.stepY;
        float w = fabs(prm.vignette)
            / (1.0 + exp((prm.middle - length(u) * M_SQRT1_2_F) / 0.085));
        if (prm.vignette < 0.0) {
            // Less light, so before the tone curve: bright tones give way last.
            float3 lin = rp_color_to_linear(saturate(c));
            float hi = rp_max3(lin);
            float lo = rp_min3(lin);
            float keep = 1.0 - w;
            c = rp_color_to_srgb(rp_between(
                lin, hi, lo,
                rp_decode(rp_table(tables, 1u, rp_encode(
                    keep * rp_decode(rp_table(tables, 0u, rp_encode(hi)))))),
                rp_decode(rp_table(tables, 1u, rp_encode(
                    keep * rp_decode(rp_table(tables, 0u, rp_encode(lo))))))));
        } else {
            c = mix(c, float3(1.0), w);
        }
    }
    if (prm.grain > 0.0) {
        float2 q = p / prm.cell;
        int2 i = int2(floor(q));
        float2 f = q - float2(i);
        f = f * f * (3.0 - 2.0 * f);
        float n = mix(
            mix(rp_fx_hash(i), rp_fx_hash(i + int2(1, 0)), f.x),
            mix(rp_fx_hash(i + int2(0, 1)), rp_fx_hash(i + 1), f.x), f.y);
        float edge = 2.0 * saturate(dot(c, kRPLuma)) - 1.0;
        c += n * prm.grain * (1.0 - edge * edge * edge * edge);
    }
    destination.write(float4(saturate(c), src.a), gid);
}

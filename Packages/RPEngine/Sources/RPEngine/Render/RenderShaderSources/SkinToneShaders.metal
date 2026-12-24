// docs/ADR-0039: what "Khử đỏ" and "Đều màu da" pull the skin towards, and the
// skin area the user corrected by hand.
//
// The reference is the *healthy* skin near each pixel: a blur over skin only, in
// which redder and darker skin counts for little. The plain blur these sliders
// used before contained the acne itself, and the wall behind the cheek.
//
// All lengths are in pixels of a small grid on which a face is 100 wide
// (SkinToneLayers.swift), so preview and export get the same answer. Colours are
// natural logarithms of gamma-encoded sRGB + 0.01, multiplied by the weight in
// `.a`; dividing a blur of them by its `.a` is a mean over the skin alone.

#include <metal_stdlib>
using namespace metal;

struct SkinToneParams {
    uint2 size;      // of the small grid
    uint2 fullSize;  // of the picture
    float2 direction;
    float sigma;
    uint pass;
};

constant float kRPToneOffset = 0.01;
constant float3 kRPToneLuma = float3(0.30, 0.59, 0.11);

static float3 rp_tone_mean(float4 v) { return v.rgb / max(v.a, 1e-4); }
static float rp_tone_redness(float3 v) { return v.r - v.g; }

/// Log-colour the "Khử đỏ" slider adds at 1. Blood darkens green most and red
/// least; undoing it therefore brightens. A small mark is lifted all the way, a
/// flushed cheek mostly loses its colour. The lift ends at the healthy skin's own
/// lightness, or a very red mark would turn into a light spot.
static float3 rp_tone_unredden(float3 x, float3 healthy, float broad) {
    float excess = clamp(rp_tone_redness(x) - rp_tone_redness(healthy) - 0.015, 0.0, 0.4);
    float green = mix(2.2, 0.8, broad) * excess;
    float blue = clamp((healthy.b - healthy.g) - (x.b - x.g), -0.3, 0.5)
        * excess / (excess + 0.05) * 0.85;
    float lift = green - kRPToneLuma.r * excess + kRPToneLuma.b * blue;
    float most = max(dot(healthy - x, kRPToneLuma), 0.5 * excess);
    green -= max(lift - most, 0.0);
    return float3(green - excess, green, green + blue);
}

/// How much of a pixel inside the mask is skin next to the healthy skin there.
/// Nostrils and hairs are none, however the mask was drawn; nor is a wall, a
/// white cuff, or a highlight that has no colour left.
static float rp_tone_is_skin(float3 x, float3 healthy) {
    return smoothstep(-1.6, -1.0, dot(x - healthy, kRPToneLuma))
        * smoothstep(0.25, 0.6, rp_tone_redness(x) / max(rp_tone_redness(healthy), 0.05));
}

/// Pass 1 leaves out what is no skin beside `healthy`, so that the dark of a
/// nostril does not leak into the skin at its rim.
kernel void rp_tone_down(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> mask [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    texture2d<float, access::read> healthy [[texture(3)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float3 around = prm.pass == 1 ? rp_tone_mean(healthy.read(gid)) : float3(0.0);
    float2 scale = float2(prm.fullSize) / float2(prm.size);
    int n = clamp(int(ceil(max(scale.x, scale.y))), 1, 8);
    float4 sum = float4(0.0);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 p = (float2(gid) + (float2(i, j) + 0.5) / float(n)) * scale;
            uint2 q = min(uint2(p), prm.fullSize - 1);
            float m = mask.read(q).r;
            float3 x = log(max(source.read(q).rgb, 0.0) + kRPToneOffset);
            if (prm.pass == 1) { m *= rp_tone_is_skin(x, around); }
            sum += float4(x * m, m);
        }
    }
    out.write(sum / float(n * n), gid);
}

/// Separable Gaussian. A wide one skips pixels; its input is smooth by then.
kernel void rp_tone_blur(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> out [[texture(1)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    int stride = max(1, int(prm.sigma / 4.0));
    int reach = int(ceil(prm.sigma * 3.0 / float(stride)));
    int2 step = int2(prm.direction) * stride;
    float4 sum = float4(0.0);
    float total = 0.0;
    for (int i = -reach; i <= reach; ++i) {
        float d = float(i * stride) / prm.sigma;
        float w = exp(-0.5 * d * d);
        total += w;
        int2 p = int2(gid) + step * i;
        // Outside the photo there is no skin: weight 0, not a repeated edge.
        if (p.x < 0 || p.y < 0 || p.x >= int(prm.size.x) || p.y >= int(prm.size.y)) { continue; }
        sum += w * source.read(uint2(p));
    }
    out.write(sum / total, gid);
}

/// The commonest redness of the skin in the picture, so that a hand of another
/// colour or a wrongly included piece of wall does not count as healthy skin.
///
/// One threadgroup of 96 threads, a column of samples each; on one thread this
/// took longer than the rest of the node together.
constant int kRPToneCenterSide = 96;

kernel void rp_tone_center(
    texture2d<float, access::read> skin [[texture(0)]],
    constant SkinToneParams &prm [[buffer(0)]],
    device float *center [[buffer(1)]],
    threadgroup float2 *columns [[threadgroup(0)]],
    uint column [[thread_index_in_threadgroup]])
{
    constexpr int side = kRPToneCenterSide;
    float redness[side];
    bool isSkin[side];
    for (int j = 0; j < side; ++j) {
        float2 p = (float2(column, j) + 0.5) / float(side) * float2(prm.size);
        float4 v = skin.read(min(uint2(p), prm.size - 1));
        isSkin[j] = v.a >= 0.5;
        redness[j] = rp_tone_redness(rp_tone_mean(v));
    }
    float estimate = 0.0;
    for (int round = 0; round < 5; ++round) {
        float2 sum = float2(0.0);
        for (int j = 0; j < side; ++j) {
            if (!isSkin[j]) { continue; }
            float d = (redness[j] - estimate) / 0.15;
            float w = round == 0 ? 1.0 : exp(-d * d) + 1e-6;
            sum += float2(w * redness[j], w);
        }
        columns[column] = sum;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        float2 total = float2(0.0, 1e-6);
        for (int i = 0; i < side; ++i) { total += columns[i]; }
        estimate = total.x / total.y;
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (column == 0) { center[0] = estimate; }
}

/// Pass 0 weights the skin by how usual its colour is, pass 1 also by how far it
/// is from redder and darker than the wide mean of pass 0.
kernel void rp_tone_weight(
    texture2d<float, access::read> skin [[texture(0)]],
    texture2d<float, access::read> wide [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    constant SkinToneParams &prm [[buffer(0)]],
    device const float *center [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 v = skin.read(gid);
    float3 a = rp_tone_mean(v);
    float d = (rp_tone_redness(a) - center[0]) / 0.22;
    float usual = v.a * (exp(-d * d) + 1e-3);
    float w = usual;
    if (prm.pass == 1) {
        float3 around = rp_tone_mean(wide.read(gid));
        float e = (rp_tone_redness(a) - rp_tone_redness(around)) / 0.07;
        float dark = min(dot(a - around, kRPToneLuma), 0.0) / 0.35;
        w = usual * (exp(-e * e - dark * dark) + 1e-3);
    }
    out.write(float4(a * w, w), gid);
}

/// The healthy colour, in the shade the skin lies in. Skin in shadow is lit by
/// skin, so it is redder and less blue than skin in the light, and pulling the
/// side of a nose to the colour of the cheek turns it grey. Shadow darkens red as
/// much as green, blood hardly does: that tells them apart, over an area wider
/// than a mark. The shade only ever takes away from a correction.
kernel void rp_tone_shade(
    texture2d<float, access::read> skin [[texture(0)]],
    texture2d<float, access::read> wide [[texture(1)]],
    texture2d<float, access::read> healthy [[texture(2)]],
    texture2d<float, access::write> out [[texture(3)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    constexpr float warmth = 0.6;     // log-redness per log-unit of shade
    constexpr float bloodInRed = 0.4; // darkening of red per log-redness of blood
    float3 r = rp_tone_mean(healthy.read(gid));
    float4 v = skin.read(gid);
    float4 w = wide.read(gid);
    if (v.a > 0.02 && w.a > 0.02) {
        float3 a = rp_tone_mean(v);
        float3 b = rp_tone_mean(w);
        float excess = max(rp_tone_redness(b) - rp_tone_redness(r), 0.0);
        float shade = warmth * max(r.r - b.r - bloodInRed * excess, 0.0)
            / (1.0 - bloodInRed * warmth);
        float3 d = float3(
            clamp(shade, 0.0, max(rp_tone_redness(a) - rp_tone_redness(r), 0.0)), 0.0,
            max(-shade, min((a.b - a.g) - (r.b - r.g), 0.0)));
        r += d - dot(d, kRPToneLuma);
    }
    out.write(float4(r, 1.0), gid);
}

/// Redness above the healthy skin; its blur says whether it is a mark or a patch.
kernel void rp_tone_excess(
    texture2d<float, access::read> skin [[texture(0)]],
    texture2d<float, access::read> healthy [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 v = skin.read(gid);
    float e = clamp(rp_tone_redness(rp_tone_mean(v))
                    - rp_tone_redness(rp_tone_mean(healthy.read(gid))) - 0.015, 0.0, 0.4);
    out.write(float4(e * v.a, 0.0, 0.0, v.a), gid);
}

/// What "Khử đỏ" adds at 1, and the skin as it leaves it. On the grid, whose
/// pixels are wider than a pore, so that pores keep all of their contrast.
kernel void rp_tone_calm(
    texture2d<float, access::read> skin [[texture(0)]],
    texture2d<float, access::read> healthy [[texture(1)]],
    texture2d<float, access::read> excess [[texture(2)]],
    texture2d<float, access::read> excessAround [[texture(3)]],
    texture2d<float, access::write> calm [[texture(4)]],
    texture2d<float, access::write> calmed [[texture(5)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 v = skin.read(gid);
    if (v.a < 0.02) {
        calm.write(float4(0.0), gid);
        calmed.write(float4(0.0), gid);
        return;
    }
    float3 a = rp_tone_mean(v);
    float e = rp_tone_mean(excess.read(gid)).r;
    float around = rp_tone_mean(excessAround.read(gid)).r;
    // How wide the red patch is: 0 for a mark, 1 for a flushed cheek.
    float broad = e > 1e-4 ? saturate(around / e) : 0.0;
    float3 add = rp_tone_unredden(a, rp_tone_mean(healthy.read(gid)), broad);
    // A cell with little skin in it, the edge of a nostril say, asks for much and
    // counts for little where the composite samples between cells.
    float weight = v.a * v.a;
    calm.write(float4(add * weight, weight), gid);
    calmed.write(float4((a + add) * v.a, v.a), gid);
}

/// What "Đều màu da" adds at 1: the healthy skin's colour, and blotches of
/// lightness evened out against the skin a little further round. `.a`: how light the
/// skin is here.
kernel void rp_tone_even(
    texture2d<float, access::read> skin [[texture(0)]],
    texture2d<float, access::read> around [[texture(1)]],
    texture2d<float, access::read> healthy [[texture(2)]],
    texture2d<float, access::write> out [[texture(3)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 v = skin.read(gid);
    if (v.a < 0.02) {
        out.write(float4(0.0, 0.0, 0.0, -2.0), gid);
        return;
    }
    float3 b = rp_tone_mean(v);
    float3 r = rp_tone_mean(healthy.read(gid));
    float dr = clamp((r.r - r.g) - (b.r - b.g), -0.35, 0.35) * 0.85;
    float db = clamp((r.b - r.g) - (b.b - b.g), -0.35, 0.35) * 0.85;
    float dg = -(kRPToneLuma.r * dr + kRPToneLuma.b * db);
    float lift = dot(rp_tone_mean(around.read(gid)) - b, kRPToneLuma);
    lift = clamp(lift > 0.0 ? lift : 0.5 * lift, -0.08, 0.2);
    out.write(float4(float3(dr + dg, dg, db + dg) + lift, dot(b, kRPToneLuma)), gid);
}

/// Both on one pixel. `c` is gamma-encoded; `even` is for skin as it is, `evenCalm`
/// for skin without its redness, which must not be corrected twice.
float3 rp_tone_apply(
    float3 c, float3 healthy, float3 calm, float4 even, float3 evenCalm, float redness,
    float evenTone)
{
    float3 x = log(max(c, 0.0) + kRPToneOffset);
    float skin = rp_tone_is_skin(x, healthy);
    // `calm` lifts the skin here as a whole. What is lighter than that by more than
    // pores make it, such as the rim of a nostril, needs that much less.
    float lighter = max(dot(x, kRPToneLuma) - even.a - 0.05, 0.0);
    calm -= min(lighter, max(dot(calm, kRPToneLuma), 0.0));
    float3 y = x + skin * (redness * calm + evenTone * mix(even.rgb, evenCalm, redness));
    return exp(y) - kRPToneOffset;
}

/// The skin "Cọ da" looks at: what was found counts fully, and round a stroke
/// everything counts a little, or fully where nothing was found.
kernel void rp_tone_area(
    texture2d<float, access::read> found [[texture(0)]],
    texture2d<float, access::sample> around [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
    float near = around.sample(bilinear, (float2(gid) + 0.5) / float2(prm.size)).r;
    float m = prm.pass == 1 ? max(found.read(gid).r, 0.15 * near) : near;
    out.write(float4(m, 0.0, 0.0, 1.0), gid);
}

/// `source - base` averaged onto a small grid (SkinBandLayer).
kernel void rp_skin_band_down(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> base [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    constant SkinToneParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float2 scale = float2(prm.fullSize) / float2(prm.size);
    int n = clamp(int(ceil(max(scale.x, scale.y))), 1, 8);
    float3 sum = float3(0.0);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 p = (float2(gid) + (float2(i, j) + 0.5) / float(n)) * scale;
            uint2 q = min(uint2(p), prm.fullSize - 1);
            sum += source.read(q).rgb - base.read(q).rgb;
        }
    }
    out.write(float4(sum / float(n * n), 1.0), gid);
}

// ---------------------------------------------------------------------------
// The area the user corrected: `added` is skin whatever was found, `removed` is not.

struct SkinRegionParams {
    uint2 size;
    uint found;
};

kernel void rp_skin_region(
    texture2d<float, access::read> mask [[texture(0)]],
    texture2d<float, access::sample> added [[texture(1)]],
    texture2d<float, access::sample> removed [[texture(2)]],
    texture2d<float, access::write> out [[texture(3)]],
    constant SkinRegionParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(prm.size);
    float found = prm.found != 0 ? mask.read(gid).r : 0.0;
    float m = max(found * (1.0 - removed.sample(bilinear, uv).r), added.sample(bilinear, uv).r);
    out.write(float4(m, m, m, 1.0), gid);
}

/// "Hiện vùng da": red over the area the sliders reach, and paler over skin that
/// "Cọ mask" keeps them out of.
kernel void rp_skin_tint(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> mask [[texture(1)]],
    texture2d<float, access::write> out [[texture(2)]],
    texture2d<float, access::read> area [[texture(3)]],
    constant SkinRegionParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 c = source.read(gid);
    float amount = max(0.5 * mask.read(gid).r, 0.25 * area.read(gid).r);
    out.write(float4(mix(c.rgb, float3(0.95, 0.12, 0.10), amount), c.a), gid);
}

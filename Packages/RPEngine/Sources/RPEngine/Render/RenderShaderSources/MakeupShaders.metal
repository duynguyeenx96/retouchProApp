// "Trang điểm" (MakeupRenderNode, docs/ADR-0059): how the colour of the lips, cheeks
// and eyelids differs from the bare skin of the same face, and more of that difference.
//
// The search runs on a small upright map of each face (MakeupMap):
//   rp_makeup_gather     the face, as OKLab lightness and chroma / lightness, which
//                        light and shadow leave alone;
//   rp_makeup_histogram, rp_makeup_median   the colour of its bare skin;
//   rp_makeup_layers, rp_makeup_blur        the differences, averaged;
//   rp_makeup_fields     what is makeup, and what each slider adds there;
//   rp_makeup_composite  the picture itself, one pixel at a time;
//   rp_makeup_tint       "Hiện vùng trang điểm".
//
// Mirrored in Double by MakeupReference in the tests. Reads BlemishShaders'
// `rp_blemish_bilinear`.

#include <metal_stdlib>
using namespace metal;

// Must match MakeupRenderNode.swift.
struct RPMakeupParams {
    float4 toImage0;   // a, c, tx
    float4 toImage1;   // b, d, ty
    float4 toMap0;
    float4 toMap1;
    uint2 size;        // the picture
    uint2 origin;      // the part of it to draw
    uint2 mapSize;
    uint taps;
    float lips;
    float blush;
    float eyes;
    uint2 pad;
};

constant int kRPMakeupBins = 512;
constant float kRPMakeupRange = 0.2f;

static float rp_makeup_step(float a, float b, float x)
{
    float t = clamp((x - a) / (b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static float3 rp_makeup_lab(float3 c)
{
    c = clamp(c, 0.0f, 1.0f);
    float3 l = select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f);
    float3 m = float3(
        dot(l, float3(0.4122214708f, 0.5363325363f, 0.0514459929f)),
        dot(l, float3(0.2119034982f, 0.6806995451f, 0.1073969566f)),
        dot(l, float3(0.0883024619f, 0.2817188376f, 0.6299787005f)));
    m = pow(max(m, 0.0f), 1.0f / 3.0f);
    return float3(
        dot(m, float3(0.2104542553f, 0.7936177850f, -0.0040720468f)),
        dot(m, float3(1.9779984951f, -2.4285922050f, 0.4505937099f)),
        dot(m, float3(0.0259040371f, 0.7827717662f, -0.8086757660f)));
}

static float3 rp_makeup_rgb(float3 o)
{
    float3 m = float3(
        o.x + 0.3963377774f * o.y + 0.2158037573f * o.z,
        o.x - 0.1055613458f * o.y - 0.0638541728f * o.z,
        o.x - 0.0894841775f * o.y - 1.2914855480f * o.z);
    m = m * m * m;
    float3 l = clamp(float3(
        dot(m, float3(4.0767416621f, -3.3077115913f, 0.2309699292f)),
        dot(m, float3(-1.2684380046f, 2.6097574011f, -0.3413193965f)),
        dot(m, float3(-0.0041960863f, -0.7034186147f, 1.7076147010f))), 0.0f, 1.0f);
    return select(1.055f * pow(l, 1.0f / 2.4f) - 0.055f, 12.92f * l, l <= 0.0031308f);
}

/// Warm light is yellow; blush and eye shadow are red, pink or violet.
static float2 rp_makeup_warm(float2 d)
{
    float a = max(d.x, 0.0f);
    float yellow = d.y - 0.9f * a;
    return float2(a, clamp(d.y, -0.35f * a, 0.35f * a)) * (1.0f - rp_makeup_step(0.0f, 0.02f, yellow));
}

kernel void rp_makeup_gather(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> face [[texture(1)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.mapSize.x || gid.y >= prm.mapSize.y) { return; }
    float3 sum = float3(0.0f);
    for (uint j = 0; j < prm.taps; j++) {
        for (uint i = 0; i < prm.taps; i++) {
            float3 p = float3(float2(gid) + (float2(i, j) + 0.5f) / float(prm.taps), 1.0f);
            sum += rp_blemish_bilinear(
                source, float2(dot(prm.toImage0.xyz, p), dot(prm.toImage1.xyz, p)), prm.size);
        }
    }
    float3 middle = float3(float2(gid) + 0.5f, 1.0f);
    float2 at = float2(dot(prm.toImage0.xyz, middle), dot(prm.toImage1.xyz, middle));
    bool inside = all(at >= 0.0f) && all(at <= float2(prm.size));
    float3 lab = rp_makeup_lab(sum / float(prm.taps * prm.taps));
    face.write(float4(lab.x, lab.yz / max(lab.x, 0.02f), inside ? 1.0f : 0.0f), gid);
}

kernel void rp_makeup_histogram(
    texture2d<float, access::read> face [[texture(0)]],
    texture2d<float, access::read> first [[texture(1)]],
    device atomic_uint *bins [[buffer(1)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.mapSize.x || gid.y >= prm.mapSize.y) { return; }
    float4 c = face.read(gid);
    if (first.read(gid).r <= 0.5f || c.a < 0.5f) { return; }
    int2 bin = clamp(
        int2(floor((c.yz / kRPMakeupRange + 1.0f) * 0.5f * float(kRPMakeupBins))), 0,
        kRPMakeupBins - 1);
    atomic_fetch_add_explicit(&bins[bin.x], 1, memory_order_relaxed);
    atomic_fetch_add_explicit(&bins[kRPMakeupBins + bin.y], 1, memory_order_relaxed);
}

static float rp_makeup_middle(device const uint *bins, float want)
{
    float seen = 0.0f;
    for (int k = 0; k < kRPMakeupBins; k++) {
        float here = float(bins[k]);
        if (here > 0.0f && seen + here >= want) {
            float place = (float(k) + (want - seen) / here) / float(kRPMakeupBins);
            return (2.0f * place - 1.0f) * kRPMakeupRange;
        }
        seen += here;
    }
    return 0.0f;
}

/// Also empties the bins for the next face.
kernel void rp_makeup_median(
    device uint *bins [[buffer(1)]],
    device float4 &skin [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid > 0)) { return; }
    uint total = 0;
    for (int k = 0; k < kRPMakeupBins; k++) { total += bins[k]; }
    float want = 0.5f * float(total);
    // Too little skin to compare anything with.
    skin = float4(
        rp_makeup_middle(bins, want), rp_makeup_middle(bins + kRPMakeupBins, want),
        total >= 400 ? 1.0f : 0.0f, 0.0f);
    for (int k = 0; k < 2 * kRPMakeupBins; k++) { bins[k] = 0; }
}

kernel void rp_makeup_layers(
    texture2d<float, access::read> face [[texture(0)]],
    texture2d<float, access::read> first [[texture(1)]],
    texture2d<float, access::write> wide [[texture(2)]],
    texture2d<float, access::write> close [[texture(3)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    device const float4 &skin [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.mapSize.x || gid.y >= prm.mapSize.y) { return; }
    float4 c = face.read(gid);
    float2 d = c.yz - skin.xy;
    float z = first.read(gid).b * c.a;
    wide.write(float4(d * z, z, c.x), gid);
    close.write(float4(d, 0.0f, 0.0f), gid);
}

struct RPMakeupBlur {
    int2 step;
    float sigma;
    int radius;
};

kernel void rp_makeup_blur(
    texture2d<float, access::read> from [[texture(0)]],
    texture2d<float, access::write> to [[texture(1)]],
    constant RPMakeupBlur &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    int2 size = int2(from.get_width(), from.get_height());
    if (int(gid.x) >= size.x || int(gid.y) >= size.y) { return; }
    float4 sum = float4(0.0f);
    float weights = 0.0f;
    for (int i = -prm.radius; i <= prm.radius; i++) {
        float w = exp(-0.5f * float(i * i) / (prm.sigma * prm.sigma));
        sum += w * from.read(uint2(clamp(int2(gid) + i * prm.step, int2(0), size - 1)));
        weights += w;
    }
    to.write(sum / weights, gid);
}

kernel void rp_makeup_fields(
    texture2d<float, access::read> wide [[texture(0)]],
    texture2d<float, access::read> close [[texture(1)]],
    texture2d<float, access::read> first [[texture(2)]],
    texture2d<float, access::read> second [[texture(3)]],
    texture2d<float, access::write> colour [[texture(4)]],
    texture2d<float, access::write> parts [[texture(5)]],
    texture2d<float, access::write> rest [[texture(6)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    device const float4 &skin [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.mapSize.x || gid.y >= prm.mapSize.y) { return; }
    float4 w = wide.read(gid), a = first.read(gid), b = second.read(gid);
    float2 near = close.read(gid).xy;
    float2 cheek = rp_makeup_warm(w.xy / max(w.z, 0.05f));
    float2 lid = rp_makeup_warm(near);
    float blush = skin.z * a.a * rp_makeup_step(0.006f, 0.028f, cheek.x);
    float shadow = skin.z * b.r * rp_makeup_step(0.01f, 0.04f, length(lid));
    float lips = skin.z * a.g * rp_makeup_step(0.015f, 0.05f, near.x);
    colour.write(float4(0.6f * blush * cheek, 0.6f * shadow * lid), gid);
    parts.write(float4(lips, skin.z * b.g, b.b, skin.z * b.a), gid);
    rest.write(float4(w.w, blush, shadow, 0.0f), gid);
}

static float4 rp_makeup_at(texture2d<float, access::read> map, float2 p, uint2 size)
{
    p = clamp(p - 0.5f, float2(0.0f), float2(size) - 1.0f);
    uint2 i = uint2(p), j = min(i + 1, size - 1);
    float2 f = p - float2(i);
    return mix(
        mix(map.read(i), map.read(uint2(j.x, i.y)), f.x),
        mix(map.read(uint2(i.x, j.y)), map.read(j), f.x), f.y);
}

/// Leaves pixels alone that no slider reaches.
kernel void rp_makeup_composite(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> colour [[texture(1)]],
    texture2d<float, access::read> parts [[texture(2)]],
    texture2d<float, access::read> rest [[texture(3)]],
    texture2d<float, access::write> destination [[texture(4)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    device const float4 &skin [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint2 at = gid + prm.origin;
    if (at.x >= prm.size.x || at.y >= prm.size.y) { return; }
    float3 p = float3(float2(at) + 0.5f, 1.0f);
    float2 m = float2(dot(prm.toMap0.xyz, p), dot(prm.toMap1.xyz, p));
    if (any(m < 0.0f) || any(m > float2(prm.mapSize))) { return; }
    float4 add = rp_makeup_at(colour, m, prm.mapSize);
    float4 part = rp_makeup_at(parts, m, prm.mapSize);
    float4 more = rp_makeup_at(rest, m, prm.mapSize);
    float reach = prm.lips * part.x + prm.blush * more.y + prm.eyes * max(max(more.z, part.y), part.w);
    if (reach < 1e-3f) { return; }
    float4 c = source.read(at);
    float3 lab = rp_makeup_lab(c.rgb);
    float l = max(lab.x, 0.02f);
    float2 q = lab.yz / l;
    q += prm.lips * 0.5f * part.x * (q - skin.xy) + prm.blush * add.xy + prm.eyes * add.zw;
    float detail = lab.x - more.x;
    float dark = min(detail, 0.0f), light = max(detail, 0.0f);
    float light2 = lab.x + prm.lips * part.x * (0.35f * detail - 0.035f * lab.x)
        + prm.eyes * (part.y * (0.45f * dark + 0.25f * light * (1.0f - part.z)) + part.w * 0.35f * dark);
    light2 = clamp(light2, 0.0f, 1.0f);
    destination.write(float4(rp_makeup_rgb(float3(light2, q * light2)), c.a), at);
}

/// Blue: lips and blush are red already.
kernel void rp_makeup_tint(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> parts [[texture(2)]],
    texture2d<float, access::read> rest [[texture(3)]],
    texture2d<float, access::write> destination [[texture(4)]],
    constant RPMakeupParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint2 at = gid + prm.origin;
    if (at.x >= prm.size.x || at.y >= prm.size.y) { return; }
    float3 p = float3(float2(at) + 0.5f, 1.0f);
    float2 m = float2(dot(prm.toMap0.xyz, p), dot(prm.toMap1.xyz, p));
    if (any(m < 0.0f) || any(m > float2(prm.mapSize))) { return; }
    float4 part = rp_makeup_at(parts, m, prm.mapSize);
    float4 more = rp_makeup_at(rest, m, prm.mapSize);
    float found = max(
        max(part.x, more.y), max(more.z, max(part.y * (1.0f - part.z), part.w)));
    if (found < 1e-3f) { return; }
    float4 c = source.read(at);
    destination.write(float4(mix(c.rgb, float3(0.10f, 0.35f, 0.98f), 0.55f * found), c.a), at);
}

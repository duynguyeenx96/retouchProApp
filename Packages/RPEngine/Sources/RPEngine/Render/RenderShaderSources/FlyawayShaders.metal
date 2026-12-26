// "Tóc con" of the "Tẩy vết" tool (FlyawayPass, docs/ADR-0060).
//
// A hair standing off the head is a thin line on something calm. The search runs on the
// part of the picture round the stroke, shrunk so that the brush is at most 48 pixels:
//   rp_fly_shrink, rp_fly_soft
//   rp_fly_squeeze, rp_fly_lines   what is thinner than a small disk, brighter or darker;
//   rp_fly_count, rp_fly_calm      how much of that is only noise;
//   rp_fly_mark, rp_fly_reach, rp_fly_spread   the lines, and where they lie so close
//                                  together that they are the hair itself;
//   rp_fly_seed, rp_fly_push, rp_fly_pull      what is calm, carried into the gaps;
//   rp_fly_settle                  that, no further from the picture than the line was;
//   rp_fly_apply                   back into the picture, with the grain of a calm place.
//
// Mirrored in Double by FlyawayReference in the tests. Reads BlemishShaders'
// `rp_blemish_bilinear`.

#include <metal_stdlib>
using namespace metal;

// Must match FlyawayPass.swift.
struct RPFlyParams {
    uint2 size;       // the picture
    uint2 origin;     // the part searched, and its size in the picture
    uint2 area;
    uint2 small;      // that part shrunk
    uint2 box;        // the stroke's own box
    uint2 boxSize;
    float2 step;      // picture pixels per small one
    uint taps;
    uint pointCount;
    float radius;     // of the brush, in the picture
    float feather;
    float opacity;
    uint takesAll;
};

struct RPFlyDisk {
    float radius;
    uint shrinks;
};

constant int kRPFlyBins = 512;
constant float kRPFlyRange = 0.5f;

static uint2 rp_fly_edge(int2 p, uint2 size) { return uint2(clamp(p, int2(0), int2(size) - 1)); }

kernel void rp_fly_shrink(
    texture2d<float, access::read> picture [[texture(0)]],
    texture2d<float, access::write> small [[texture(1)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float3 sum = float3(0.0f);
    for (uint j = 0; j < prm.taps; j++) {
        for (uint i = 0; i < prm.taps; i++) {
            float2 p = (float2(gid) + (float2(i, j) + 0.5f) / float(prm.taps)) * prm.step;
            sum += rp_blemish_bilinear(picture, p + float2(prm.origin), prm.size);
        }
    }
    small.write(float4(sum / float(prm.taps * prm.taps), 1.0f), gid);
}

kernel void rp_fly_soft(
    texture2d<float, access::read> from [[texture(0)]],
    texture2d<float, access::write> to [[texture(1)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float4 sum = float4(0.0f);
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float w = (i == 0 ? 0.5f : 0.25f) * (j == 0 ? 0.5f : 0.25f);
            sum += w * from.read(rp_fly_edge(int2(gid) + int2(i, j), prm.small));
        }
    }
    to.write(sum, gid);
}

/// The darkest and the brightest in a disk, for each colour.
kernel void rp_fly_squeeze(
    texture2d<float, access::read> soft [[texture(0)]],
    texture2d<float, access::write> low [[texture(1)]],
    texture2d<float, access::write> high [[texture(2)]],
    constant RPFlyParams &prm [[buffer(0)]],
    constant RPFlyDisk &disk [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float4 lo = float4(1e6f), hi = float4(-1e6f);
    int n = int(disk.radius);
    for (int j = -n; j <= n; j++) {
        for (int i = -n; i <= n; i++) {
            if (float(i * i + j * j) > disk.radius * disk.radius) { continue; }
            float4 c = soft.read(rp_fly_edge(int2(gid) + int2(i, j), prm.small));
            lo = min(lo, c);
            hi = max(hi, c);
        }
    }
    low.write(lo, gid);
    high.write(hi, gid);
}

/// How much brighter, and darker, a pixel is than what stays when thin things go. The
/// largest of them in `bright`'s alpha.
kernel void rp_fly_lines(
    texture2d<float, access::read> soft [[texture(0)]],
    texture2d<float, access::read> low [[texture(1)]],
    texture2d<float, access::read> high [[texture(2)]],
    texture2d<float, access::write> bright [[texture(3)]],
    texture2d<float, access::write> dark [[texture(4)]],
    constant RPFlyParams &prm [[buffer(0)]],
    constant RPFlyDisk &disk [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float3 opened = float3(-1e6f), closed = float3(1e6f);
    int n = int(disk.radius);
    for (int j = -n; j <= n; j++) {
        for (int i = -n; i <= n; i++) {
            if (float(i * i + j * j) > disk.radius * disk.radius) { continue; }
            uint2 p = rp_fly_edge(int2(gid) + int2(i, j), prm.small);
            opened = max(opened, low.read(p).rgb);
            closed = min(closed, high.read(p).rgb);
        }
    }
    float3 c = soft.read(gid).rgb;
    float3 up = c - opened, down = closed - c;
    float3 most = max(up, down);
    bright.write(float4(up, max(most.r, max(most.g, most.b))), gid);
    dark.write(float4(down, 0.0f), gid);
}

kernel void rp_fly_count(
    texture2d<float, access::read> bright [[texture(0)]],
    device atomic_uint *bins [[buffer(1)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    int bin = int(bright.read(gid).a / kRPFlyRange * float(kRPFlyBins));
    atomic_fetch_add_explicit(&bins[clamp(bin, 0, kRPFlyBins - 1)], 1, memory_order_relaxed);
}

/// What the calmest tenth shows is noise: the least a line has to stand out, and that
/// noise alone. Empties the bins for the next stroke.
kernel void rp_fly_calm(
    device uint *bins [[buffer(1)]],
    device float *least [[buffer(2)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid > 0)) { return; }
    float want = 0.1f * float(prm.small.x * prm.small.y), seen = 0.0f, calm = 0.0f;
    for (int k = 0; k < kRPFlyBins; k++) {
        float here = float(bins[k]);
        if (here > 0.0f && seen < want && seen + here >= want) {
            calm = (float(k) + (want - seen) / here) / float(kRPFlyBins) * kRPFlyRange;
        }
        seen += here;
        bins[k] = 0;
    }
    least[0] = max(0.025f, 2.2f * calm);
    least[1] = 2.2f * calm;
}

/// The lines, and in `faint` those the head of hair is found by: sleek dark hair shows
/// its strands so weakly that it passed for calm ground.
kernel void rp_fly_mark(
    texture2d<float, access::read> bright [[texture(0)]],
    texture2d<float, access::write> marks [[texture(1)]],
    texture2d<float, access::write> faint [[texture(2)]],
    texture2d<float, access::read> soft [[texture(3)]],
    device const float *least [[buffer(2)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float most = bright.read(gid).a;
    marks.write(float4(most > least[0] ? 1.0f : 0.0f), gid);
    float3 c = soft.read(gid).rgb;
    float light = clamp(max(c.r, max(c.g, c.b)) / 0.4f, 0.4f, 0.65f);
    faint.write(float4(most > max(0.025f * light, least[1]) ? 1.0f : 0.0f), gid);
}

/// The two halves of growing, or shrinking, a mark by a disk: first how far the nearest
/// pixel of it is along the row, then over the rows.
kernel void rp_fly_reach(
    texture2d<float, access::read> marks [[texture(0)]],
    texture2d<float, access::write> reach [[texture(1)]],
    constant RPFlyParams &prm [[buffer(0)]],
    constant RPFlyDisk &disk [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    int n = int(disk.radius), nearest = 1000;
    for (int i = -n; i <= n; i++) {
        int x = int(gid.x) + i;
        if (x < 0 || x >= int(prm.small.x)) { continue; }
        bool isSet = marks.read(uint2(x, gid.y)).r > 0.5f;
        if (isSet != (disk.shrinks != 0)) { nearest = min(nearest, abs(i)); }
    }
    reach.write(float4(float(nearest)), gid);
}

kernel void rp_fly_spread(
    texture2d<float, access::read> reach [[texture(0)]],
    texture2d<float, access::write> marks [[texture(1)]],
    constant RPFlyParams &prm [[buffer(0)]],
    constant RPFlyDisk &disk [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    int n = int(disk.radius);
    float nearest = 1e9f;
    for (int j = -n; j <= n; j++) {
        int y = int(gid.y) + j;
        if (y < 0 || y >= int(prm.small.y)) { continue; }
        float d = reach.read(uint2(gid.x, y)).r;
        nearest = min(nearest, d * d + float(j * j));
    }
    bool isNear = nearest <= disk.radius * disk.radius;
    marks.write(float4(isNear != (disk.shrinks != 0) ? 1.0f : 0.0f), gid);
}

/// Marks that are not the hair itself.
kernel void rp_fly_lone(
    texture2d<float, access::read> marks [[texture(0)]],
    texture2d<float, access::read> body [[texture(1)]],
    texture2d<float, access::write> lone [[texture(2)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    lone.write(float4(marks.read(gid).r * (1.0f - body.read(gid).r)), gid);
}

/// The calm pixels, which fill the rest, and beside them what is to go (r) and what
/// has to stay (g).
kernel void rp_fly_seed(
    texture2d<float, access::read> small [[texture(0)]],
    texture2d<float, access::read> near [[texture(1)]],
    texture2d<float, access::read> body [[texture(2)]],
    texture2d<float, access::read> lone [[texture(3)]],
    texture2d<float, access::write> seed [[texture(4)]],
    texture2d<float, access::write> areas [[texture(5)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float hair = body.read(gid).r;
    float calm = 1.0f - near.read(gid).r;
    if (prm.takesAll != 0) { calm *= 1.0f - hair; }
    seed.write(float4(small.read(gid).rgb * calm, calm), gid);
    areas.write(float4(lone.read(gid).r, hair, 0.0f, 0.0f), gid);
}

kernel void rp_fly_push(
    texture2d<float, access::read> fine [[texture(0)]],
    texture2d<float, access::write> coarse [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= coarse.get_width() || gid.y >= coarse.get_height()) { return; }
    uint2 size = uint2(fine.get_width(), fine.get_height());
    float4 sum = float4(0.0f);
    for (uint j = 0; j < 2; j++) {
        for (uint i = 0; i < 2; i++) { sum += fine.read(min(2 * gid + uint2(i, j), size - 1)); }
    }
    coarse.write(0.25f * sum, gid);
}

/// From the coarsest down: a level's own colour where it has enough, else the one above.
kernel void rp_fly_pull(
    texture2d<float, access::read> seed [[texture(0)]],
    texture2d<float, access::read> above [[texture(1)]],
    texture2d<float, access::write> filled [[texture(2)]],
    constant uint &isTop [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= filled.get_width() || gid.y >= filled.get_height()) { return; }
    float4 c = seed.read(gid);
    float3 own = c.rgb / max(c.a, 1e-5f);
    if (isTop != 0) { filled.write(float4(own, 1.0f), gid); return; }
    uint2 size = uint2(above.get_width(), above.get_height());
    float2 p = clamp((float2(gid) + 0.5f) * 0.5f - 0.5f, float2(0.0f), float2(size) - 1.0f);
    uint2 i = uint2(p), j = min(i + 1, size - 1);
    float2 f = p - float2(i);
    float3 coarse = mix(
        mix(above.read(i), above.read(uint2(j.x, i.y)), f.x),
        mix(above.read(uint2(i.x, j.y)), above.read(j), f.x), f.y).rgb;
    float t = clamp((c.a - 0.1f) / 0.5f, 0.0f, 1.0f);
    filled.write(float4(mix(coarse, own, t * t * (3.0f - 2.0f * t)), 1.0f), gid);
}

/// The new colour, and in alpha how much of it to take. `bright` and `dark` are the most
/// that lines close by stand out.
kernel void rp_fly_settle(
    texture2d<float, access::read> soft [[texture(0)]],
    texture2d<float, access::read> bright [[texture(1)]],
    texture2d<float, access::read> dark [[texture(2)]],
    texture2d<float, access::read> filled [[texture(3)]],
    texture2d<float, access::read> areas [[texture(4)]],
    texture2d<float, access::write> made [[texture(5)]],
    constant RPFlyParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.small.x || gid.y >= prm.small.y) { return; }
    float3 fill = filled.read(gid).rgb;
    float amount = 1.0f;
    if (prm.takesAll == 0) {
        float3 c = soft.read(gid).rgb;
        fill = clamp(
            fill, c - 1.25f * bright.read(gid).rgb - 0.01f, c + 1.25f * dark.read(gid).rgb + 0.01f);
        float2 area = areas.read(gid).rg;
        amount = min(1.0f, 1.3f * area.x) * (1.0f - area.y);
    }
    made.write(float4(fill, amount), gid);
}

static float4 rp_fly_at(texture2d<float, access::read> map, float2 p, uint2 size)
{
    p = clamp(p - 0.5f, float2(0.0f), float2(size) - 1.0f);
    uint2 i = uint2(p), j = min(i + 1, size - 1);
    float2 f = p - float2(i);
    return mix(
        mix(map.read(i), map.read(uint2(j.x, i.y)), f.x),
        mix(map.read(uint2(i.x, j.y)), map.read(j), f.x), f.y);
}

kernel void rp_fly_apply(
    texture2d<float, access::read> picture [[texture(0)]],
    texture2d<float, access::read> made [[texture(1)]],
    texture2d<float, access::read> seed [[texture(2)]],
    texture2d<float, access::write> patch [[texture(3)]],
    constant RPFlyParams &prm [[buffer(0)]],
    constant float2 *line [[buffer(1)]],
    constant int2 *ways [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.boxSize.x || gid.y >= prm.boxSize.y) { return; }
    uint2 at = gid + prm.box;
    float4 original = picture.read(at);
    float2 p = float2(at) + 0.5f;
    float2 q = p - line[0];
    float nearest = dot(q, q);
    for (uint i = 1; i < prm.pointCount; i++) {
        float2 a = line[i - 1];
        float2 along = line[i] - a;
        float2 e = p - a;
        float length2 = dot(along, along);
        float t = length2 > 0.0f ? clamp(dot(e, along) / length2, 0.0f, 1.0f) : 0.0f;
        e -= t * along;
        nearest = min(nearest, dot(e, e));
    }
    float r = prm.radius;
    float4 fill = rp_fly_at(made, (p - float2(prm.origin)) / prm.step, prm.small);
    if (nearest >= r * r || fill.a <= 0.0f) { patch.write(original, gid); return; }

    // The fill is smooth. The grain comes from the nearest calm place.
    float3 grain = float3(0.0f);
    for (uint k = 0; k < 24; k++) {
        int2 there = int2(at) + ways[k];
        int2 inside = there - int2(prm.origin);
        if (any(inside < 0) || any(inside >= int2(prm.area))) { continue; }
        uint2 s = min(uint2((float2(inside) + 0.5f) / prm.step), prm.small - 1);
        if (seed.read(s).a <= 0.5f) { continue; }
        float3 mean = float3(0.0f);
        for (int j = -2; j <= 2; j++) {
            for (int i = -2; i <= 2; i++) {
                float w = float((i == 0 ? 6 : 6 - 2 * abs(i) - (abs(i) == 2 ? 1 : 0))
                    * (j == 0 ? 6 : 6 - 2 * abs(j) - (abs(j) == 2 ? 1 : 0))) / 256.0f;
                mean += w * picture.read(rp_fly_edge(there + int2(i, j), prm.size)).rgb;
            }
        }
        grain = picture.read(uint2(there)).rgb - mean;
        break;
    }
    float edge = max(prm.feather * r, 0.5f);
    float t = clamp((sqrt(nearest) - (r - edge)) / edge, 0.0f, 1.0f);
    float w = prm.opacity * (1.0f - t * t * (3.0f - 2.0f * t)) * fill.a;
    patch.write(float4(original.rgb + (fill.rgb + grain - original.rgb) * w, original.a), gid);
}

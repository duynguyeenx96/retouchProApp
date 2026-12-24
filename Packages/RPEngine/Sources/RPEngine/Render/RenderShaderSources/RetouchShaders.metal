// The strokes of the "Tẩy vết" tool (RetouchRenderNode, docs/ADR-0053).
//
//   rp_retouch_ring   one thread per sample round the stroke: how much the place
//                     differs from its source there, both averaged over 3 x 3 taps;
//   rp_retouch_sides  one thread, only for a stroke over an outline: tells the
//                     samples on the thing from those on what is behind it;
//   rp_retouch_fill   one thread per pixel of the stroke's box: the source pixel,
//                     plus (unless it is a plain copy) those differences carried
//                     inwards, weighted by 1 / distance^2. Round a dab that is the
//                     Poisson integral BlemishShaders uses.
//
// Mirrored in Double by RetouchReference in the tests. Reads BlemishShaders'
// `rp_blemish_bilinear`.

#include <metal_stdlib>
using namespace metal;

// Must match RetouchRenderNode.swift.
struct RPRetouchSample {
    float2 point;   // pixels
    float2 normal;
};

struct RPRetouchParams {
    uint2 size;      // the picture
    uint2 origin;    // the box
    int2 offset;     // place -> source, whole pixels
    uint sampleCount;
    uint pointCount;
    float radius;
    float feather;
    float opacity;
    uint blends;
    uint keepsOutline;
    uint3 pad;
};

struct RPRetouchSides {
    float4 own;
    float4 other;
};

static float3 rp_retouch_mean(
    texture2d<float, access::read> src, float2 p, float2 n, float r, uint2 size)
{
    float2 t = float2(-n.y, n.x) * (0.075f * r);
    float3 sum = float3(0.0f);
    for (int i = -1; i <= 1; i++) {
        for (int j = -1; j <= 1; j++) {
            sum += rp_blemish_bilinear(src, p + n * (0.1f * r * float(i)) + t * float(j), size);
        }
    }
    return sum / 9.0f;
}

kernel void rp_retouch_ring(
    texture2d<float, access::read> source [[texture(0)]],
    constant RPRetouchParams &prm [[buffer(0)]],
    constant RPRetouchSample *samples [[buffer(1)]],
    device float4 *ring [[buffer(2)]],
    device float4 *seen [[buffer(4)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= prm.sampleCount) { return; }
    RPRetouchSample s = samples[gid];
    float3 here = rp_retouch_mean(source, s.point, s.normal, prm.radius, prm.size);
    float3 there = rp_retouch_mean(
        source, s.point + float2(prm.offset), s.normal, prm.radius, prm.size);
    float2 q = s.point;
    // Off the picture there is no light to match.
    bool inside = q.x >= 0.0f && q.y >= 0.0f && q.x <= float(prm.size.x) && q.y <= float(prm.size.y);
    ring[gid] = float4(here - there, inside ? 1.0f : 0.0f);
    seen[gid] = float4(here, inside ? 1.0f : 0.0f);
}

// The source lies on the near side all over, so that is the group it looks like.
kernel void rp_retouch_sides(
    constant RPRetouchParams &prm [[buffer(0)]],
    device float4 *ring [[buffer(2)]],
    device const float4 *seen [[buffer(4)]],
    device RPRetouchSides &sides [[buffer(5)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid > 0) { return; }
    float3 mean = float3(0.0f), from = float3(0.0f);
    float count = 0.0f;
    for (uint k = 0; k < prm.sampleCount; k++) {
        mean += seen[k].a * seen[k].rgb;
        from += seen[k].a * (seen[k].rgb - ring[k].rgb);
        count += seen[k].a;
    }
    mean /= max(count, 1.0f);
    from /= max(count, 1.0f);
    float3 a = mean, b = mean;
    float most = -1.0f;
    for (uint k = 0; k < prm.sampleCount; k++) {
        float3 e = seen[k].rgb - mean;
        if (seen[k].a > 0.0f && dot(e, e) > most) { most = dot(e, e); a = seen[k].rgb; }
    }
    most = -1.0f;
    for (uint k = 0; k < prm.sampleCount; k++) {
        float3 e = seen[k].rgb - a;
        if (seen[k].a > 0.0f && dot(e, e) > most) { most = dot(e, e); b = seen[k].rgb; }
    }
    for (int pass = 0; pass < 3; pass++) {
        float3 sumA = float3(0.0f), sumB = float3(0.0f);
        float countA = 0.0f, countB = 0.0f;
        for (uint k = 0; k < prm.sampleCount; k++) {
            if (seen[k].a == 0.0f) { continue; }
            float3 ea = seen[k].rgb - a, eb = seen[k].rgb - b;
            if (dot(ea, ea) < dot(eb, eb)) { sumA += seen[k].rgb; countA += 1.0f; }
            else { sumB += seen[k].rgb; countB += 1.0f; }
        }
        if (countA > 0.0f) { a = sumA / countA; }
        if (countB > 0.0f) { b = sumB / countB; }
    }
    float3 ea = from - a, eb = from - b;
    bool ownIsA = dot(ea, ea) < dot(eb, eb);
    float3 own = ownIsA ? a : b, other = ownIsA ? b : a;
    sides.own = float4(own, 0.0f);
    sides.other = float4(other, 0.0f);
    // Samples in the blur between the two would tint what is filled in.
    float3 gap = own - other;
    for (uint k = 0; k < prm.sampleCount; k++) {
        float3 e = seen[k].rgb - own;
        if (dot(e, e) > 0.0625f * dot(gap, gap)) { ring[k].a = 0.0f; }
    }
}

kernel void rp_retouch_fill(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> patch [[texture(1)]],
    constant RPRetouchParams &prm [[buffer(0)]],
    constant RPRetouchSample *samples [[buffer(1)]],
    device const float4 *ring [[buffer(2)]],
    constant float2 *line [[buffer(3)]],
    device const RPRetouchSides &sides [[buffer(5)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint2 at = gid + prm.origin;
    if (at.x >= prm.size.x || at.y >= prm.size.y) { return; }
    float4 original = source.read(at);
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
    if (nearest >= r * r) { patch.write(original, gid); return; }

    int2 from = clamp(int2(at) + prm.offset, int2(0), int2(prm.size) - 1);
    float3 value = source.read(uint2(from)).rgb;
    if (prm.blends != 0) {
        float3 sum = float3(0.0f);
        float weights = 0.0f;
        for (uint k = 0; k < prm.sampleCount; k++) {
            float2 e = p - samples[k].point;
            float w = ring[k].a * r * r / max(dot(e, e), 1e-6f);
            sum += w * ring[k].rgb;
            weights += w;
        }
        value += sum / max(weights, 1e-12f);
    }
    // At least half a pixel of edge, or a hard brush leaves stairs.
    float edge = max(prm.feather * r, 0.5f);
    float t = clamp((sqrt(nearest) - (r - edge)) / edge, 0.0f, 1.0f);
    float w = prm.opacity * (1.0f - t * t * (3.0f - 2.0f * t));
    if (prm.keepsOutline != 0) {
        // How much of this pixel is the thing itself (as in BlemishShaders).
        float3 other = sides.other.rgb;
        float s = distance(original.rgb, other) / max(distance(sides.own.rgb, other), 1e-6f);
        s = clamp((s - 0.08f) / 0.84f, 0.0f, 1.0f);
        value = other + (value - other) * s;
        float u = min(1.0f, s / 0.25f);
        w *= u * u * (3.0f - 2.0f * u);
    }
    patch.write(float4(original.rgb + (value - original.rgb) * w, original.a), gid);
}

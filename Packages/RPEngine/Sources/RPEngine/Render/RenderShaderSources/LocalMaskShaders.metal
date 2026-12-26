// The masks (LocalMaskRenderNode, docs/ADR-0065).
//   adjusted  the whole picture with the sliders of this mask;
//   coverage  where the mask is, coarser than the picture;
//   added, removed  what the brush put in and took out.

#include <metal_stdlib>
using namespace metal;

// Must match LocalMaskRenderNode.swift.
struct RPLocalMaskParams {
    float4 rowX;  // picture pixel -> coverage, 0…1
    float4 rowY;
    uint2 size;
    float amount;
    uint inverted;
    uint hasCoverage;
    uint hasBrush;
    uint tints;  // show the mask instead of applying it
};

constant float3 kRPMaskTint = float3(0.94f, 0.16f, 0.16f);
constant float kRPMaskTintMost = 0.55f;

kernel void rp_local_mask(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> adjusted [[texture(1)]],
    texture2d<float, access::sample> coverage [[texture(2)]],
    texture2d<float, access::sample> added [[texture(3)]],
    texture2d<float, access::sample> removed [[texture(4)]],
    texture2d<float, access::write> destination [[texture(5)]],
    constant RPLocalMaskParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 at = float3(float2(gid) + 0.5f, 1.0f);
    float m = 0.0f;
    if (prm.hasCoverage != 0) {
        m = coverage.sample(smooth, float2(dot(prm.rowX.xyz, at), dot(prm.rowY.xyz, at))).r;
    }
    if (prm.inverted != 0) { m = 1.0f - m; }
    if (prm.hasBrush != 0) {
        // Last, so that what was painted stays as painted when the mask is inverted.
        float2 uv = at.xy / float2(prm.size);
        m = max(m * (1.0f - removed.sample(smooth, uv).r), added.sample(smooth, uv).r);
    }
    float4 original = source.read(gid);
    float3 to = prm.tints != 0 ? kRPMaskTint : adjusted.read(gid).rgb;
    float t = m * (prm.tints != 0 ? kRPMaskTintMost : prm.amount);
    destination.write(float4(mix(original.rgb, to, t), original.a), gid);
}

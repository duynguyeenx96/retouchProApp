// "Tóc" (HairRenderNode, docs/ADR-0061). Values are gamma-encoded sRGB.
//   low       the picture, blurred: what surrounds a strand;
//   hairMask  how sure it is that this is hair.
// Reads `kRPLuma` of SkinShaders. Mirrored in Double by HairReference in the tests.

#include <metal_stdlib>
using namespace metal;

// Must match HairRenderNode.swift.
struct RPHairParams {
    uint2 size;
    float gloss;
    float exponent;  // of the light, 1 = untouched
};

/// At "Bóng tóc" 100: how much further a strand stands from its surroundings, how much
/// brighter than them counts as shining, and how far that is lifted towards white.
constant float kRPHairContrast = 0.4f;
constant float kRPHairKnee = 0.06f;
constant float kRPHairLift = 0.12f;
/// Near black, noise would turn into coloured specks.
constant float kRPHairMostLight = 2.5f;

kernel void rp_hair_composite(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> low [[texture(1)]],
    texture2d<float, access::read> hairMask [[texture(2)]],
    texture2d<float, access::write> destination [[texture(3)]],
    constant RPHairParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 original = source.read(gid);
    // Half sure is not sure: the mask is coarse, and its edge lies on the background.
    float m = hairMask.read(gid).r;
    m = clamp((m - 0.35f) / 0.5f, 0.0f, 1.0f);
    m = m * m * (3.0f - 2.0f * m);
    if (m <= 0.0f) { destination.write(original, gid); return; }

    float3 c = original.rgb;
    float3 around = low.read(gid).rgb;
    if (prm.gloss > 0.0f) {
        float shine = clamp(dot(c - around, kRPLuma) / kRPHairKnee, 0.0f, 1.0f);
        c += (c - around) * (kRPHairContrast * prm.gloss);
        c += (1.0f - c) * (kRPHairLift * prm.gloss * shine);
    }
    if (prm.exponent != 1.0f) {
        // One factor for all three keeps the hue. What is darker than its surroundings
        // changes as much as they do, so the gaps between strands neither fog nor fill.
        float y = max(max(dot(c, kRPLuma), dot(around, kRPLuma)), 1e-4f);
        c *= min(pow(y, prm.exponent - 1.0f), kRPHairMostLight);
    }
    c = clamp(c, 0.0f, max(1.0f, original.rgb));
    destination.write(float4(mix(original.rgb, c, m), original.a), gid);
}

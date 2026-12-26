// "Sửa da" (docs/ADR-0050): one mask out of the face model's skin and the skin found on
// the body. No retouch maths lives here, only what mask feeds rp_skin_composite.
//
// The larger of the two wins, inside the face crop as well: lips, eyes, brows and hair
// are already left out of the body mask (BodySkinFinder). The result is never below the
// face mask, so switching the body on cannot weaken the face.
//
// Compiled together with the other RenderShaderSources files into one MTLLibrary by
// MetalContext, listed last in MetalContext.shaderSources.

#include <metal_stdlib>
using namespace metal;

kernel void rp_body_skin_union(
    texture2d<float, access::read> faceMask [[texture(0)]],
    texture2d<float, access::read> bodyMask [[texture(1)]],
    texture2d<float, access::write> outMask [[texture(2)]],
    texture2d<float, access::read> clothes [[texture(3)]],
    constant uint2& has [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= outMask.get_width() || gid.y >= outMask.get_height()) { return; }
    // The face model takes a sleeve held to the mouth for skin; the one for clothes knows.
    float u = faceMask.read(gid).r;
    if (has.y != 0) { u *= 1.0 - smoothstep(0.35, 0.7, clothes.read(gid).r); }
    if (has.x != 0) { u = max(u, bodyMask.read(gid).r); }
    outMask.write(float4(u, u, u, 1.0), gid);
}

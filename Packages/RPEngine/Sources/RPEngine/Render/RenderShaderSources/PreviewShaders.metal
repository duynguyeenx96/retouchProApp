// Phase 2 live-preview presentation kernel.
//
// Compiled together with Spike/MetalSources/Shaders.metal and the three slider
// groups' files into ONE MTLLibrary by MetalContext (see
// MetalContext.shaderSources). Still one compile per process, which is what
// RenderGraph.prewarm() relies on.
//
// This file has NO retouch maths in it and must never get any. It is the last
// step of the interactive path only: the render graph has already produced the
// edited picture at preview resolution, and this pass copies that picture into
// the drawable of an MTKView at whatever position and scale the canvas viewport
// (zoom / pan) currently asks for, filling the rest with the canvas background.
//
// Conventions, same as the other files:
//   image space = pixels, origin top-left, y down;
//   value space = gamma-encoded sRGB, 0…1 (RenderQuality.pixelSpace, ADR-0007).
//
// **Why the values go into the drawable unchanged.** The graph works in
// sRGB-*encoded* values, and LivePreviewRenderer configures the layer as
// `bgra8Unorm` (NOT `_srgb`) with a plain sRGB colour space, so a value written
// here is displayed as that sRGB code value. Writing to a `bgra8Unorm_srgb`
// drawable instead would apply the encoding a second time and wash the picture
// out; that combination is the classic "canvas looks faded" bug and is pinned by
// LivePreviewRendererTests.presentIsExactAtOneToOne, which requires the
// round trip through this kernel to be exact at 1:1 scale.

#include <metal_stdlib>
using namespace metal;

/// Entries of a lens table: `LensWarp.steps`.
constant int kRPLensSteps = 65;

/// A table that runs from the middle of the photo (0) to its corner (1).
static inline float rp_lens_factor(constant float *table, float radius)
{
    float at = min(radius, 1.0f) * float(kRPLensSteps - 1);
    int index = min(int(at), kRPLensSteps - 2);
    return mix(table[index], table[index + 1], at - float(index));
}

/// A point of the straight picture to the photo as the lens drew it, in pixels
/// (docs/ADR-0043). The nine numbers after the table are the perspective
/// (docs/ADR-0047).
static inline float2 rp_lens_bend(constant float *table, float2 point, float2 size)
{
    float2 middle = size * 0.5f;
    float reach = length(middle);
    constant float *turn = table + kRPLensSteps;
    float3 at = float3((point - middle) / reach, 1.0f);
    float2 out = float2(
        turn[0] * at.x + turn[1] * at.y + turn[2], turn[3] * at.x + turn[4] * at.y + turn[5]);
    out *= reach / (turn[6] * at.x + turn[7] * at.y + turn[8]);
    return middle + out * rp_lens_factor(table, length(out) / reach);
}

struct RPPreviewPresentParams {
    uint2 destinationSize;
    // Where the image goes inside the destination, in destination pixels.
    float2 origin;
    float2 size;
    // What to write outside that rectangle.
    float4 background;
    // 1 = sample with a linear filter (zoomed out / fractional scale),
    // 0 = nearest neighbour (1:1 and integer zoom-in, so pixel peeping shows
    // the pixels rather than a blur).
    uint linearFilter;
    // Crop and straighten (docs/ADR-0031): 0...1 of the shown rectangle to
    // 0...1 of the photo, as the two columns (x, y) then the offset.
    float4 uvMatrix;
    float2 uvOffset;
    // Size of the photo when its lens is corrected, else 0.
    float2 lensSize;
};

kernel void rp_preview_present(
    texture2d<float, access::sample> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant RPPreviewPresentParams &prm [[buffer(0)]],
    constant float *lens [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.destinationSize.x || gid.y >= prm.destinationSize.y) { return; }

    // Pixel centre, so a 1:1 placement lands exactly on source texel centres.
    float2 centre = float2(gid) + 0.5f;
    float2 uv = (centre - prm.origin) / max(prm.size, float2(1e-6f));

    float4 out = prm.background;
    bool shown = uv.x >= 0.0f && uv.x <= 1.0f && uv.y >= 0.0f && uv.y <= 1.0f;
    uv = prm.uvMatrix.xy * uv.x + prm.uvMatrix.zw * uv.y + prm.uvOffset;
    shown = shown && uv.x >= 0.0f && uv.x <= 1.0f && uv.y >= 0.0f && uv.y <= 1.0f;
    if (shown) {
        if (prm.lensSize.x > 0.0f) {
            uv = rp_lens_bend(lens, uv * prm.lensSize, prm.lensSize) / prm.lensSize;
        }
        constexpr sampler linearSampler(
            coord::normalized, filter::linear, mip_filter::none, address::clamp_to_edge);
        constexpr sampler nearestSampler(
            coord::normalized, filter::nearest, mip_filter::none, address::clamp_to_edge);
        float3 rgb = prm.linearFilter != 0u
            ? source.sample(linearSampler, uv).rgb
            : source.sample(nearestSampler, uv).rgb;
        out = float4(rgb, 1.0f);
    }
    destination.write(out, gid);
}

// MARK: - Crop and straighten, for a file (docs/ADR-0031)

struct RPCropParams {
    // Output pixels to photo pixels, as the two columns then the offset.
    float4 matrix;
    float2 offset;
    // 1 = every output pixel is a photo pixel: copy, never interpolate.
    uint exact;
    uint bends;
};

static inline float4 rpCatmullRom(float t)
{
    float t2 = t * t;
    float t3 = t2 * t;
    return float4(
        -0.5f * t3 + t2 - 0.5f * t,
        1.5f * t3 - 2.5f * t2 + 1.0f,
        -1.5f * t3 + 2.0f * t2 + 0.5f * t,
        0.5f * t3 - 0.5f * t2);
}

kernel void rp_crop(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant RPCropParams &prm [[buffer(0)]],
    constant float *lens [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) { return; }
    float2 centre = float2(gid) + 0.5f;
    // Photo position with texel centres on whole numbers.
    float2 at = prm.matrix.xy * centre.x + prm.matrix.zw * centre.y + prm.offset;
    if (prm.bends != 0u) {
        at = rp_lens_bend(lens, at, float2(source.get_width(), source.get_height()));
    }
    at -= 0.5f;
    int2 last = int2(source.get_width(), source.get_height()) - 1;

    if (prm.exact != 0u) {
        int2 texel = clamp(int2(rint(at)), int2(0), last);
        destination.write(float4(source.read(uint2(texel)).rgb, 1.0f), gid);
        return;
    }
    // Bicubic: a straightened photo keeps its sharpness, where bilinear would
    // soften every hair.
    float2 base = floor(at);
    float4 wx = rpCatmullRom(at.x - base.x);
    float4 wy = rpCatmullRom(at.y - base.y);
    float3 sum = float3(0.0f);
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            int2 texel = clamp(int2(base) + int2(x - 1, y - 1), int2(0), last);
            sum += source.read(uint2(texel)).rgb * wx[x] * wy[y];
        }
    }
    destination.write(float4(sum, 1.0f), gid);
}

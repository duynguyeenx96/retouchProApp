// Deleted objects (EraseRenderNode, docs/ADR-0066). Reads ColorShaders' helpers.
//   fills  one layer for each object; its alpha is how much of the photo it covers.

struct RPEraseParams {
    float2 origin;  // of the picture, 0…1
    float2 extent;
    float4 red;  // rows: what the RAW development did to the colours
    float4 green;
    float4 blue;
    float grain;
    float level;
    float2 unused;
};

static inline float rp_erase_random(uint2 at, uint layer)
{
    uint h = at.x * 374761393u + at.y * 668265263u + layer * 2246822519u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h ^= h >> 16;
    return float(h & 0xffffffu) / 16777215.0f;
}

kernel void rp_erase(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d_array<float, access::sample> fills [[texture(1)]],
    texture2d<float, access::write> destination [[texture(2)]],
    constant RPEraseParams *params [[buffer(0)]],
    constant uint &count [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint2 size = uint2(source.get_width(), source.get_height());
    if (gid.x >= size.x || gid.y >= size.y) { return; }
    constexpr sampler smooth(
        coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(size);
    float4 colour = source.read(gid);
    for (uint i = 0; i < count; i++) {
        constant RPEraseParams &prm = params[i];
        float2 at = (uv - prm.origin) / prm.extent;
        if (any(at < 0.0f) || any(at > 1.0f)) { continue; }
        float4 fill = fills.sample(smooth, at, i, level(prm.level));
        if (fill.a <= 0.0f) { continue; }
        float3 light = rp_color_to_linear(fill.rgb);
        light = float3(dot(prm.red.xyz, light), dot(prm.green.xyz, light), dot(prm.blue.xyz, light));
        float3 rgb = rp_color_to_srgb(saturate(light));
        // Two randoms make a bell of them, near enough.
        float noise = rp_erase_random(gid, 2 * i) + rp_erase_random(gid, 2 * i + 1) - 1.0f;
        rgb = saturate(rgb + noise * 2.45f * prm.grain);
        colour.rgb = mix(colour.rgb, rgb, fill.a);
    }
    destination.write(colour, gid);
}

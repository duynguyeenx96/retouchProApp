// Noise reduction (docs/ADR-0037): an à trous wavelet in brightness and two
// colour differences. Detail is kept where its neighbourhood holds more of it
// than noise would.

struct NoiseParams {
    uint2 size;
    int spacing;
    uint first;      // 1: `current` is still RGB
    float luma;      // expected noise of this level
    float chroma;
};

/// (brightness, blue − brightness, red − brightness). Linear, so it holds for
/// differences too.
static inline float3 rp_dn_split(float3 c)
{
    float y = dot(c, kRPLuma);
    return float3(y, c.b - y, c.r - y);
}

static inline float3 rp_dn_join(float3 v)
{
    float r = v.x + v.z;
    float b = v.x + v.y;
    return float3(r, (v.x - kRPLuma.r * r - kRPLuma.b * b) / kRPLuma.g, b);
}

static inline float3 rp_dn_read(texture2d<float, access::read> t, uint2 at, uint first)
{
    float3 c = t.read(at).rgb;
    return first != 0u ? rp_dn_split(c) : c;
}

constant float kRPNoiseKernel[3] = { 0.375, 0.25, 0.0625 };

kernel void rp_dn_blur(
    texture2d<float, access::read> current [[texture(0)]],
    texture2d<float, access::write> next [[texture(1)]],
    constant NoiseParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    int2 top = int2(prm.size) - 1;
    float3 sum = 0.0;
    for (int j = -2; j <= 2; ++j) {
        for (int i = -2; i <= 2; ++i) {
            uint2 at = uint2(clamp(int2(gid) + int2(i, j) * prm.spacing, int2(0), top));
            sum += kRPNoiseKernel[abs(i)] * kRPNoiseKernel[abs(j)] * current.read(at).rgb;
        }
    }
    next.write(float4(prm.first != 0u ? rp_dn_split(sum) : sum, 1.0), gid);
}

/// Takes this level's noise out of the picture.
kernel void rp_dn_remove(
    texture2d<float, access::read> current [[texture(0)]],
    texture2d<float, access::read> next [[texture(1)]],
    texture2d<float, access::read> before [[texture(2)]],
    texture2d<float, access::write> after [[texture(3)]],
    constant NoiseParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    int2 top = int2(prm.size) - 1;
    float3 here = rp_dn_read(current, gid, prm.first) - next.read(gid).rgb;
    float3 energy = 0.0;
    for (int j = -2; j <= 2; ++j) {
        for (int i = -2; i <= 2; ++i) {
            uint2 at = uint2(clamp(int2(gid) + int2(i, j) * prm.spacing, int2(0), top));
            float3 d = rp_dn_read(current, at, prm.first) - next.read(at).rgb;
            energy += d * d;
        }
    }
    // Evenly weighted: a smaller sample leaves lone dots on smooth skin.
    energy /= 25.0;
    float3 noise = float3(prm.luma, prm.chroma, prm.chroma);
    float3 drop = min(noise * noise / max(energy, 1e-12), 1.0);
    float4 c = before.read(gid);
    after.write(float4(c.rgb - rp_dn_join(here * drop), c.a), gid);
}

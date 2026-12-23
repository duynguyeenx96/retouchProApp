// "Ống kính" (docs/ADR-0043): coloured edges and dark corners. Reads
// `rpCatmullRom` and `rp_lens_factor` from PreviewShaders, the sRGB curves from
// ColorShaders and `kRPLuma` from SkinShaders.

struct RPLensParams {
    uint2 size;
    float purple;        // 0…1
    float green;
    float vignette;      // stops at the corner
    float falloffPower;
    float reach;         // pixels
    uint shiftsColours;
};

/// Bicubic at a position with texel centres on halves.
static float3 rp_lens_sample(texture2d<float, access::read> source, float2 position)
{
    float2 at = position - 0.5f;
    float2 base = floor(at);
    float4 wx = rpCatmullRom(at.x - base.x);
    float4 wy = rpCatmullRom(at.y - base.y);
    int2 last = int2(source.get_width(), source.get_height()) - 1;
    float3 sum = 0.0f;
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            int2 texel = clamp(int2(base) + int2(x - 1, y - 1), int2(0), last);
            sum += source.read(uint2(texel)).rgb * wx[x] * wy[y];
        }
    }
    return sum;
}

/// The photo with red and blue laid back over green.
static float3 rp_lens_aligned(
    texture2d<float, access::read> source, constant RPLensParams &prm,
    constant float *shifts, int2 texel)
{
    int2 last = int2(prm.size) - 1;
    texel = clamp(texel, int2(0), last);
    float3 here = source.read(uint2(texel)).rgb;
    if (prm.shiftsColours == 0u) { return here; }
    float2 middle = float2(prm.size) * 0.5f;
    float2 out = float2(texel) + 0.5f - middle;
    float radius = length(out) / length(middle);
    float red = rp_lens_factor(shifts, radius);
    float blue = rp_lens_factor(shifts + kRPLensSteps, radius);
    if (red != 0.0f) { here.r = rp_lens_sample(source, middle + out * (1.0f + red)).r; }
    if (blue != 0.0f) { here.b = rp_lens_sample(source, middle + out * (1.0f + blue)).b; }
    return max(here, 0.0f);
}

/// (purple, green): how much of either a colour holds.
static inline float2 rp_lens_cast(float3 c)
{
    return max(float2(min(c.r, c.b) - c.g, c.g - max(c.r, c.b)), 0.0f);
}

kernel void rp_lens(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant RPLensParams &prm [[buffer(0)]],
    constant float *shifts [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    float3 c = rp_lens_aligned(source, prm, shifts, int2(gid));

    float2 amount = float2(prm.purple, prm.green);
    if (any(amount > 0.0f)) {
        // A fringe is a thin line: across it, both sides are free of its
        // colour. Something purple of its own has purple on at least one side
        // whichever way one looks.
        constexpr float2 ways[4] = {
            float2(1, 0), float2(0.7071f, 0.7071f), float2(0, 1), float2(-0.7071f, 0.7071f)
        };
        float2 own = rp_lens_cast(c);
        float2 around = 1.0f;
        float darkest = dot(c, kRPLuma);
        float brightest = darkest;
        for (int i = 0; i < 4; i++) {
            int2 step = int2(rint(ways[i] * prm.reach));
            float3 a = rp_lens_aligned(source, prm, shifts, int2(gid) + step);
            float3 b = rp_lens_aligned(source, prm, shifts, int2(gid) - step);
            around = min(around, max(rp_lens_cast(a), rp_lens_cast(b)));
            float2 light = float2(dot(a, kRPLuma), dot(b, kRPLuma));
            darkest = min(darkest, min(light.x, light.y));
            brightest = max(brightest, max(light.x, light.y));
        }
        float2 excess = max(own - around, 0.0f);
        // Only where light meets dark; colour noise is neither.
        float edge = smoothstep(0.08f, 0.2f, brightest - darkest);
        float2 part = amount * edge * smoothstep(0.01f, 0.04f, excess)
            * excess / max(own, 1e-4f);
        c = mix(c, float3(dot(c, kRPLuma)), max(part.x, part.y));
    }

    if (prm.vignette != 0.0f) {
        float2 middle = float2(prm.size) * 0.5f;
        float radius = length(float2(gid) + 0.5f - middle) / length(middle);
        float gain = exp2(prm.vignette * pow(radius, prm.falloffPower));
        float3 light = rp_color_to_linear(c);
        // Up to white and no further, without changing the hue on the way.
        float most = max(max(light.r, light.g), light.b);
        light *= gain > 1.0f ? max(1.0f, min(gain, 1.0f / max(most, 1e-4f))) : gain;
        c = rp_color_to_srgb(light);
    }
    destination.write(float4(c, 1.0f), gid);
}

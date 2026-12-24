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

/// Red over green, blue over green and the luma of a place beside a fringe. Bilinear:
/// it is only compared with, never shown.
static float3 rp_lens_beside(
    texture2d<float, access::read> source, constant RPLensParams &prm,
    constant float *shifts, int2 texel)
{
    int2 last = int2(prm.size) - 1;
    texel = clamp(texel, int2(0), last);
    float3 here = source.read(uint2(texel)).rgb;
    if (prm.shiftsColours != 0u) {
        float2 middle = float2(prm.size) * 0.5f;
        float2 out = float2(texel) + 0.5f - middle;
        float radius = length(out) / length(middle);
        for (uint i = 0u; i < 2u; i++) {
            float by = rp_lens_factor(shifts + i * kRPLensSteps, radius);
            float2 at = middle + out * (1.0f + by) - 0.5f;
            int2 low = int2(floor(at));
            float2 part = at - floor(at);
            float3 rows[2];
            for (int y = 0; y < 2; y++) {
                rows[y] = mix(
                    source.read(uint2(clamp(low + int2(0, y), int2(0), last))).rgb,
                    source.read(uint2(clamp(low + int2(1, y), int2(0), last))).rgb, part.x);
            }
            float3 value = mix(rows[0], rows[1], part.y);
            if (i == 0u) { here.r = value.r; } else { here.b = value.b; }
        }
    }
    return float3(here.r - here.g, here.b - here.g, dot(here, kRPLuma));
}

struct RPLensFringe {
    float2 purple;    // what to take off red and blue
    float2 green;     // the same, negative
};

/// The part of a colour that belongs to neither side of an edge.
///
/// Between something bright and something dark a pixel should be a mix of the two;
/// a fringe is red and blue (or green) on top of that. Judged by the mix and not by
/// the colour itself, the purple on the edge of brown hair counts, and a red cord
/// or a pink petal does not.
static RPLensFringe rp_lens_fringe(
    texture2d<float, access::read> source, constant RPLensParams &prm,
    constant float *shifts, int2 at, float3 c)
{
    constexpr float2 ways[4] = {
        float2(1, 0), float2(0.7071f, 0.7071f), float2(0, 1), float2(-0.7071f, 0.7071f)
    };
    float2 own = float2(c.r - c.g, c.b - c.g);
    float luma = dot(c, kRPLuma);
    RPLensFringe found = { 0.0f, 0.0f };
    float mostPurple = 0.0f;
    float mostGreen = 0.0f;
    for (int i = 0; i < 8; i++) {
        int2 step = int2(rint(ways[i & 3] * prm.reach * (i < 4 ? 1.0f : 2.0f)));
        float3 a = rp_lens_beside(source, prm, shifts, at + step);
        float3 b = rp_lens_beside(source, prm, shifts, at - step);
        float3 bright = a.z > b.z ? a : b;
        float3 dark = a.z > b.z ? b : a;
        float2 excess = own - mix(
            dark.xy, bright.xy, saturate((luma - dark.z) / max(bright.z - dark.z, 0.02f)));
        // An edge, beside a light that is itself neither purple nor green, and no
        // brighter than that light.
        float2 size = abs(excess);
        float share = smoothstep(0.10f, 0.25f, bright.z - min(dark.z, luma))
            * (1.0f - smoothstep(0.04f, 0.10f, abs(bright.x + bright.y) * 0.5f))
            * (1.0f - smoothstep(0.0f, 0.04f, luma - bright.z))
            * smoothstep(0.1f, 0.35f, min(size.x, size.y) / max(max(size.x, size.y), 1e-4f));
        // Neither channel far more than the other, or it is some other colour.
        float2 taken = min(size, 2.0f * size.yx);
        if (all(excess > 0.0f)) {
            float much = min(min(excess.x, excess.y), (own.x + own.y) * 0.5f);
            share *= smoothstep(0.008f, 0.025f, much);
            if (share * much > mostPurple) {
                mostPurple = share * much;
                found.purple = share * taken;
            }
        } else if (all(excess < 0.0f)) {
            // Darker than both sides it is a leaf.
            float much = min(min(-excess.x, -excess.y), -(own.x + own.y) * 0.5f);
            share *= smoothstep(0.008f, 0.025f, much)
                * (1.0f - smoothstep(0.0f, 0.04f, dark.z - luma));
            if (share * much > mostGreen) {
                mostGreen = share * much;
                found.green = -share * taken;
            }
        }
    }
    return found;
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

    if (prm.purple > 0.0f || prm.green > 0.0f) {
        RPLensFringe found = rp_lens_fringe(source, prm, shifts, int2(gid), c);
        float2 taken = prm.purple * found.purple + prm.green * found.green;
        float3 clean = c - float3(taken.x, 0.0f, taken.y);
        c = max(clean + dot(c - clean, kRPLuma), 0.0f);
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

/// Counts, for every tile of `kRPFringeTile` pixels: purple fringe, purple of its own,
/// green fringe, green of its own.
constant uint kRPFringeTile = 32u;

kernel void rp_lens_fringes(
    texture2d<float, access::read> source [[texture(0)]],
    constant RPLensParams &prm [[buffer(0)]],
    constant float *shifts [[buffer(1)]],
    device atomic_uint *counts [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint2 tiles = prm.size / kRPFringeTile;
    uint2 tile = gid / kRPFringeTile;
    if (any(tile >= tiles)) { return; }
    float3 c = rp_lens_aligned(source, prm, shifts, int2(gid));
    RPLensFringe found = rp_lens_fringe(source, prm, shifts, int2(gid), c);
    float cast = (c.r + c.b) * 0.5f - c.g;
    device atomic_uint *here = counts + (tile.y * tiles.x + tile.x) * 4u;
    float purple = min(found.purple.x, found.purple.y);
    float green = min(-found.green.x, -found.green.y);
    if (purple > 0.02f) {
        atomic_fetch_add_explicit(here, 1u, memory_order_relaxed);
    } else if (purple < 0.01f && cast > 0.05f) {
        atomic_fetch_add_explicit(here + 1, 1u, memory_order_relaxed);
    }
    if (green > 0.02f) {
        atomic_fetch_add_explicit(here + 2, 1u, memory_order_relaxed);
    } else if (green < 0.01f && cast < -0.05f) {
        atomic_fetch_add_explicit(here + 3, 1u, memory_order_relaxed);
    }
}

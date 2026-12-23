// Noise reduction (docs/ADR-0037): non-local means. Each pixel becomes the
// average of the nearby pixels whose surroundings look like its own, so a
// strand of hair is averaged along itself. How alike is judged against the
// noise measured in this very picture.

struct NoiseParams {
    uint2 size;
    uint2 blocks;    // the measuring grid
    uint row;        // first row of this band
    float luma;      // slider, 0…1
    float chroma;
};

constant int kRPNoiseBlock = 16;
constant int kRPNoiseTones = 8;
constant int kRPNoiseReach = 5;
constant float kRPNoiseTap[3] = { 0.375, 0.25, 0.0625 };

struct NoiseLevels {
    float luma[kRPNoiseTones];   // sigma, by brightness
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

/// Brightness as it is, then the two colour differences and the brightness,
/// each smoothed.
kernel void rp_dn_guide(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> guide [[texture(1)]],
    constant NoiseParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    int2 top = int2(prm.size) - 1;
    float3 sum = 0.0;
    for (int j = -2; j <= 2; ++j) {
        for (int i = -2; i <= 2; ++i) {
            uint2 at = uint2(clamp(int2(gid) + int2(i, j), int2(0), top));
            sum += kRPNoiseTap[abs(i)] * kRPNoiseTap[abs(j)] * source.read(at).rgb;
        }
    }
    float3 smooth = rp_dn_split(sum);
    guide.write(float4(dot(source.read(gid).rgb, kRPLuma), smooth.yz, smooth.x), gid);
}

/// Per block: mean brightness, and the variance left once a slope is taken out.
kernel void rp_dn_measure(
    texture2d<float, access::read> guide [[texture(0)]],
    constant NoiseParams &prm [[buffer(0)]],
    device float4 *found [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.blocks)) { return; }
    uint2 origin = gid * (prm.size - uint(kRPNoiseBlock)) / max(prm.blocks - 1u, 1u);
    float3 sum = 0.0, square = 0.0, alongX = 0.0, alongY = 0.0;
    for (int j = 0; j < kRPNoiseBlock; ++j) {
        for (int i = 0; i < kRPNoiseBlock; ++i) {
            float3 v = guide.read(origin + uint2(i, j)).xyz;
            sum += v;
            square += v * v;
            alongX += v * (float(i) - 7.5);
            alongY += v * (float(j) - 7.5);
        }
    }
    float n = float(kRPNoiseBlock * kRPNoiseBlock);
    float3 mean = sum / n;
    float3 slope = (alongX * alongX + alongY * alongY) / (n * n * 21.25);
    float3 variance = max(square / n - mean * mean - slope, 0.0);
    found[gid.y * prm.blocks.x + gid.x] =
        float4(mean.x, variance.x, 0.5 * (variance.y + variance.z), 0.0);
}

constant int kRPNoiseSteps = 96;

/// The quarter of the blocks with the least in them hold little but noise.
static float rp_dn_quarter(thread const ushort *counts, uint total)
{
    float wanted = float(total) * 0.25;
    float below = 0.0;
    for (int i = 0; i < kRPNoiseSteps; ++i) {
        float here = float(counts[i]);
        if (here > 0.0 && below + here >= wanted) {
            float at = (float(i) + (wanted - below) / here) / float(kRPNoiseSteps);
            return exp2(0.5 * (at * 24.0 - 24.0));
        }
        below += here;
    }
    return 0.0;
}

kernel void rp_dn_choose(
    constant NoiseParams &prm [[buffer(0)]],
    device const float4 *found [[buffer(1)]],
    device NoiseLevels &levels [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid != 0u) { return; }
    // The last two rows: every tone together, and colour.
    ushort counts[(kRPNoiseTones + 2) * kRPNoiseSteps];
    uint totals[kRPNoiseTones + 2];
    for (int i = 0; i < (kRPNoiseTones + 2) * kRPNoiseSteps; ++i) { counts[i] = 0; }
    for (int i = 0; i < kRPNoiseTones + 2; ++i) { totals[i] = 0; }
    for (uint b = 0; b < prm.blocks.x * prm.blocks.y; ++b) {
        float4 f = found[b];
        // Clipped to black or white there is no noise left to see.
        if (f.x < 0.03 || f.x > 0.95) { continue; }
        int2 step = int2((log2(max(f.yz, 1e-12)) + 24.0) / 24.0 * float(kRPNoiseSteps));
        step = clamp(step, 0, kRPNoiseSteps - 1);
        int tone = min(int(f.x * float(kRPNoiseTones)), kRPNoiseTones - 1);
        counts[tone * kRPNoiseSteps + step.x] += 1; totals[tone] += 1;
        counts[kRPNoiseTones * kRPNoiseSteps + step.x] += 1; totals[kRPNoiseTones] += 1;
        counts[(kRPNoiseTones + 1) * kRPNoiseSteps + step.y] += 1; totals[kRPNoiseTones + 1] += 1;
    }
    float all = rp_dn_quarter(counts + kRPNoiseTones * kRPNoiseSteps, totals[kRPNoiseTones]);
    for (int tone = 0; tone < kRPNoiseTones; ++tone) {
        float own = totals[tone] < 40
            ? all : rp_dn_quarter(counts + tone * kRPNoiseSteps, totals[tone]);
        // A tone found only in hair or cloth would pass that off as noise.
        levels.luma[tone] = clamp(own, 0.6 * all, 1.4 * all);
    }
    levels.chroma =
        rp_dn_quarter(counts + (kRPNoiseTones + 1) * kRPNoiseSteps, totals[kRPNoiseTones + 1]);
}

kernel void rp_dn_average(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> guide [[texture(1)]],
    texture2d<float, access::write> clean [[texture(2)]],
    constant NoiseParams &prm [[buffer(0)]],
    device const NoiseLevels &levels [[buffer(1)]],
    uint2 position [[thread_position_in_grid]])
{
    uint2 gid = position + uint2(0u, prm.row);
    if (any(gid >= prm.size)) { return; }
    int2 top = int2(prm.size) - 1;
    int2 here = int2(gid);
    float4 g = guide.read(gid);
    float tone = clamp(g.w * float(kRPNoiseTones) - 0.5, 0.0, float(kRPNoiseTones) - 1.0);
    int low = min(int(tone), kRPNoiseTones - 2);
    float sigma = mix(levels.luma[low], levels.luma[low + 1], tone - float(low));
    float perLuma = 1.0 / (2.0 * max(sigma * sigma, 1e-8));
    float sigmaC = max(levels.chroma, 0.008);
    float perChroma = 1.0 / (4.0 * sigmaC * sigmaC);

    float patch[25];
    for (int k = 0; k < 25; ++k) {
        int2 o = int2(k % 5, k / 5) - 2;
        patch[k] = guide.read(uint2(clamp(here + o, int2(0), top))).x;
    }
    float3 own = source.read(gid).rgb;
    float3 sum = 0.0;
    float total = 0.0;
    float most = 0.0;
    for (int j = -kRPNoiseReach; j <= kRPNoiseReach; ++j) {
        for (int i = -kRPNoiseReach; i <= kRPNoiseReach; ++i) {
            if (i == 0 && j == 0) { continue; }
            int2 other = here + int2(i, j);
            uint2 at = uint2(clamp(other, int2(0), top));
            float2 dc = guide.read(at).yz - g.yz;
            float apart = max(dot(dc, dc) * perChroma - 1.0, 0.0);
            if (apart > 10.0) { continue; }
            float distance = 0.0;
            for (int k = 0; k < 25; ++k) {
                int2 o = int2(k % 5, k / 5) - 2;
                float d = guide.read(uint2(clamp(other + o, int2(0), top))).x - patch[k];
                distance += kRPNoiseTap[abs(o.x)] * kRPNoiseTap[abs(o.y)] * d * d;
            }
            apart += max(distance * perLuma - 1.0, 0.0);
            float weight = exp(-1.6 * apart);
            sum += weight * source.read(at).rgb;
            total += weight;
            most = max(most, weight);
        }
    }
    most = max(most, 1e-4);
    clean.write(float4((sum + most * own) / (total + most), 1.0), gid);
}

kernel void rp_dn_mix(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::read> clean [[texture(1)]],
    texture2d<float, access::write> destination [[texture(2)]],
    constant NoiseParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (any(gid >= prm.size)) { return; }
    float4 c = source.read(gid);
    float3 change = rp_dn_split(clean.read(gid).rgb - c.rgb);
    change *= float3(prm.luma, prm.chroma, prm.chroma);
    destination.write(float4(c.rgb + rp_dn_join(change), c.a), gid);
}

// Phase 5 M1 — "Tẩy vết" spot healing (BlemishHealRenderNode, docs/ADR-0028).
//
// Compiled together with the other render kernels into one MTLLibrary by
// MetalContext — see its doc comment. Declares its own structs and shares no
// constant with the files before it; appended last so their line numbers do not
// move.
//
// Two kernels:
//
//   rp_blemish_choose    one thread per spot: sample the spot's boundary ring,
//                        score 16 candidate source patches, keep the best one
//                        and store (offset, ring difference) in `heal`;
//   rp_blemish_composite one thread per pixel: every pixel inside a spot's disk
//                        becomes  source(p + offset) + membrane(ring diff)
//                        blended in with a feathered weight; every other pixel
//                        is copied bit-exact.
//
// The maths is spelled out in BlemishHealRenderNode.swift and mirrored line for
// line by BlemishHealReference (Double) in the tests. Coordinates are pixels,
// origin top-left, y down, pixel (x, y) centred at (x + 0.5, y + 0.5).
//
// Every direction vector comes from the `dirs` table the CPU fills in Double
// and hands over as float — the shader never calls cos/sin, so fast-math trig
// cannot make the GPU disagree with the reference.

#include <metal_stdlib>
using namespace metal;

// Must match BlemishHealRenderNode.swift (`BlemishSpotGPU`, `BlemishParams`).
struct RPBlemishSpot {
    float2 center;   // pixels
    float radius;    // pixels
    float pad;
};

struct RPBlemishParams {
    uint2 size;
    uint spotCount;
    uint pad;
};

constant int kRPBlemishRing = 32;       // boundary samples
constant int kRPBlemishTaps = 3;        // tangential taps per sample (dirs table = 96)
constant int kRPBlemishCandidates = 16; // 8 directions x 2 distances
constant int kRPBlemishStride = 35;     // float4 per spot in `heal`: header, 32 diffs, edge

// Bilinear read, clamp-to-edge, pixel-centre convention. Written out rather
// than using a sampler: hardware filtering quantises the weights (8 fractional
// bits on some GPUs), which a Double reference cannot reproduce.
static float3 rp_blemish_bilinear(texture2d<float, access::read> src, float2 p, uint2 size) {
    float u = p.x - 0.5f;
    float v = p.y - 0.5f;
    float fx0 = floor(u);
    float fy0 = floor(v);
    float fx = u - fx0;
    float fy = v - fy0;
    int maxX = int(size.x) - 1;
    int maxY = int(size.y) - 1;
    int x0 = clamp(int(fx0), 0, maxX);
    int x1 = clamp(int(fx0) + 1, 0, maxX);
    int y0 = clamp(int(fy0), 0, maxY);
    int y1 = clamp(int(fy0) + 1, 0, maxY);
    float3 a = src.read(uint2(x0, y0)).rgb;
    float3 b = src.read(uint2(x1, y0)).rgb;
    float3 c = src.read(uint2(x0, y1)).rgb;
    float3 d = src.read(uint2(x1, y1)).rgb;
    float3 top = a + (b - a) * fx;
    float3 bottom = c + (d - c) * fx;
    return top + (bottom - top) * fy;
}

// Ring sample k around `m`: the mean of 3 radial x 3 tangential bilinear taps.
static float3 rp_blemish_ring_sample(
    texture2d<float, access::read> src, float2 m, float r, int k,
    constant float2 *dirs, uint2 size)
{
    float3 sum = float3(0.0f);
    for (int j = 0; j < kRPBlemishTaps; j++) {
        float2 dir = dirs[k * kRPBlemishTaps + j];
        sum += rp_blemish_bilinear(src, m + dir * (1.05f * r), size);
        sum += rp_blemish_bilinear(src, m + dir * (1.15f * r), size);
        sum += rp_blemish_bilinear(src, m + dir * (1.25f * r), size);
    }
    return sum / 9.0f;
}

// Harmonic (membrane) interpolation inside a disk of radius R from N boundary
// values: the discrete Poisson integral, normalised by the sum of its weights
// so a constant boundary reproduces the constant exactly.
//   P_k = (1 - rho^2) / (1 - 2 (q . e_k) / R + rho^2),   rho = |q| / R
static float3 rp_blemish_membrane(
    float2 q, float R, thread const float3 *ring, constant float2 *dirs)
{
    float rho2 = dot(q, q) / (R * R);
    float3 sum = float3(0.0f);
    float weights = 0.0f;
    for (int k = 0; k < kRPBlemishRing; k++) {
        float2 e = dirs[k * kRPBlemishTaps + 1];
        float denominator = 1.0f - 2.0f * dot(q, e) / R + rho2;
        float w = (1.0f - rho2) / max(denominator, 1e-6f);
        sum += w * ring[k];
        weights += w;
    }
    return sum / max(weights, 1e-12f);
}

// Same, reading the ring out of the `heal` buffer (device memory).
static float3 rp_blemish_membrane_device(
    float2 q, float R, device const float4 *ring, constant float2 *dirs)
{
    float rho2 = dot(q, q) / (R * R);
    float3 sum = float3(0.0f);
    float weights = 0.0f;
    for (int k = 0; k < kRPBlemishRing; k++) {
        float2 e = dirs[k * kRPBlemishTaps + 1];
        float denominator = 1.0f - 2.0f * dot(q, e) / R + rho2;
        // .a is 0 where the ring left the mark's own surface.
        float w = ring[k].a * (1.0f - rho2) / max(denominator, 1e-6f);
        sum += w * ring[k].rgb;
        weights += w;
    }
    return sum / max(weights, 1e-12f);
}

// A mark at the outline of a face: its ring lies partly on skin, partly on what
// is behind. `side` gets 1 for the samples on the mark's own surface.
struct RPBlemishEdge {
    bool found;
    float3 own;
    float3 other;
};

static RPBlemishEdge rp_blemish_edge(
    thread const float3 *ring, float3 middle, thread float *side)
{
    RPBlemishEdge edge = { false, float3(0.0f), float3(0.0f) };
    float3 mean = float3(0.0f);
    for (int k = 0; k < kRPBlemishRing; k++) { side[k] = 1.0f; mean += ring[k]; }
    mean /= float(kRPBlemishRing);
    // Two groups, started from the sample furthest from the mean and the one
    // furthest from that.
    float3 a = mean, b = mean;
    float most = -1.0f;
    for (int k = 0; k < kRPBlemishRing; k++) {
        float3 e = ring[k] - mean;
        if (dot(e, e) > most) { most = dot(e, e); a = ring[k]; }
    }
    most = -1.0f;
    for (int k = 0; k < kRPBlemishRing; k++) {
        float3 e = ring[k] - a;
        if (dot(e, e) > most) { most = dot(e, e); b = ring[k]; }
    }
    int countA = 0;
    bool inA[kRPBlemishRing];
    for (int pass = 0; pass < 3; pass++) {
        float3 sumA = float3(0.0f), sumB = float3(0.0f);
        countA = 0;
        for (int k = 0; k < kRPBlemishRing; k++) {
            float3 ea = ring[k] - a, eb = ring[k] - b;
            inA[k] = dot(ea, ea) < dot(eb, eb);
            if (inA[k]) { sumA += ring[k]; countA++; } else { sumB += ring[k]; }
        }
        if (countA == 0 || countA == kRPBlemishRing) { return edge; }
        a = sumA / float(countA);
        b = sumB / float(kRPBlemishRing - countA);
    }
    float3 gap = a - b;
    float apart = dot(gap, gap);
    float within = 0.0f;
    int turns = 0;
    for (int k = 0; k < kRPBlemishRing; k++) {
        float3 e = ring[k] - (inA[k] ? a : b);
        within += dot(e, e);
        if (inA[k] != inA[(k + 1) % kRPBlemishRing]) { turns++; }
    }
    within /= float(kRPBlemishRing);
    // Far apart, each of one colour, and each in one piece.
    if (apart < 0.04f || within > 0.0625f * apart || turns != 2) { return edge; }
    // The mark is on the larger part; where both are about as large, on the one
    // its middle looks more like.
    bool ownIsA = countA * 2 > kRPBlemishRing;
    if (abs(countA * 2 - kRPBlemishRing) <= 8) {
        float3 ea = middle - a, eb = middle - b;
        ownIsA = dot(ea, ea) < dot(eb, eb);
    }
    edge.found = true;
    edge.own = ownIsA ? a : b;
    edge.other = ownIsA ? b : a;
    for (int k = 0; k < kRPBlemishRing; k++) { side[k] = inA[k] == ownIsA ? 1.0f : 0.0f; }
    return edge;
}

kernel void rp_blemish_choose(
    texture2d<float, access::read> source [[texture(0)]],
    constant RPBlemishParams &prm [[buffer(0)]],
    constant RPBlemishSpot *spots [[buffer(1)]],
    constant float2 *dirs [[buffer(2)]],
    device float4 *heal [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= prm.spotCount) { return; }
    RPBlemishSpot spot = spots[gid];
    float r = spot.radius;
    float2 c = spot.center;
    float R = 1.15f * r;
    float W = float(prm.size.x);
    float H = float(prm.size.y);

    float3 target[kRPBlemishRing];
    for (int k = 0; k < kRPBlemishRing; k++) {
        target[k] = rp_blemish_ring_sample(source, c, r, k, dirs, prm.size);
    }

    float3 middle = float3(0.0f);
    for (int s = 0; s < 9; s++) {
        float2 q = s == 0 ? float2(0.0f) : dirs[((s - 1) * 4) * kRPBlemishTaps + 1] * (0.5f * r);
        middle += rp_blemish_bilinear(source, c + q, prm.size);
    }
    middle /= 9.0f;
    float side[kRPBlemishRing];
    RPBlemishEdge edge = rp_blemish_edge(target, middle, side);
    float sides = 0.0f;
    for (int k = 0; k < kRPBlemishRing; k++) { sides += side[k]; }

    float bestScore = 3.0e38f;  // not INFINITY: fast-math may assume no infinities
    int best = 0;
    float2 bestOffset = float2(0.0f);
    int bestStray = 0;
    float3 bestRing[kRPBlemishRing];
    for (int k = 0; k < kRPBlemishRing; k++) { bestRing[k] = target[k]; }

    for (int j = 0; j < kRPBlemishCandidates; j++) {
        // Direction j % 8 (every 45 degrees = every 4th ring direction),
        // distance 2.25 r for j < 8, 3 r after.
        float2 dir = dirs[((j % 8) * 4) * kRPBlemishTaps + 1];
        float distance = (j < 8 ? 2.25f : 3.0f) * r;
        float2 offset = rint(dir * distance);
        float2 m = c + offset;

        float penalty = 0.0f;
        float extent = 1.25f * r;
        if (m.x - extent < 0.0f || m.y - extent < 0.0f || m.x + extent > W
            || m.y + extent > H) {
            penalty = 1e6f;
        }
        for (uint l = 0; l < prm.spotCount; l++) {
            if (l == gid) { continue; }
            float2 dl = m - spots[l].center;
            float reach = extent + spots[l].radius;
            if (dot(dl, dl) < reach * reach) { penalty = 1e6f; }
        }

        float3 ring[kRPBlemishRing];
        float ringError = 0.0f;
        int stray = 0;
        for (int k = 0; k < kRPBlemishRing; k++) {
            ring[k] = rp_blemish_ring_sample(source, m, r, k, dirs, prm.size);
            float3 e = ring[k] - target[k];
            ringError += side[k] * dot(e, e);
            if (edge.found) {
                float3 own = ring[k] - edge.own, other = ring[k] - edge.other;
                if (dot(other, other) < dot(own, own)) { stray++; }
            }
        }
        ringError /= sides;
        // At an outline the donor has to be skin all over.
        penalty += 1e6f * float(stray);

        // A candidate that is itself a blemish (its middle departs from what its
        // own ring predicts) is a bad donor even when its ring matches.
        float interiorError = 0.0f;
        for (int s = 0; s < 9; s++) {
            float2 q = s == 0 ? float2(0.0f) : dirs[((s - 1) * 4) * kRPBlemishTaps + 1] * (0.5f * r);
            float3 value = rp_blemish_bilinear(source, m + q, prm.size);
            float3 e = value - rp_blemish_membrane(q, R, ring, dirs);
            interiorError += dot(e, e);
        }
        interiorError /= 9.0f;

        float score = ringError + interiorError + penalty;
        if (score < bestScore) {
            bestScore = score;
            best = j;
            bestOffset = offset;
            bestStray = stray;
            for (int k = 0; k < kRPBlemishRing; k++) { bestRing[k] = ring[k]; }
        }
    }

    uint base = gid * kRPBlemishStride;
    heal[base] = float4(bestOffset, float(best), bestScore);
    for (int k = 0; k < kRPBlemishRing; k++) {
        heal[base + 1 + k] = float4(target[k] - bestRing[k], side[k]);
    }
    // 0: no outline, 1: an outline, 2: one with no skin next to it to heal from.
    heal[base + 33] = float4(edge.other, edge.found ? (bestStray > 2 ? 2.0f : 1.0f) : 0.0f);
    heal[base + 34] = float4(edge.own, 0.0f);
}

kernel void rp_blemish_composite(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    constant RPBlemishParams &prm [[buffer(0)]],
    constant RPBlemishSpot *spots [[buffer(1)]],
    constant float2 *dirs [[buffer(2)]],
    device const float4 *heal [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= prm.size.x || gid.y >= prm.size.y) { return; }
    float4 original = source.read(gid);
    float2 p = float2(gid) + 0.5f;
    float3 value = original.rgb;
    bool touched = false;
    int maxX = int(prm.size.x) - 1;
    int maxY = int(prm.size.y) - 1;
    for (uint i = 0; i < prm.spotCount; i++) {
        RPBlemishSpot spot = spots[i];
        float2 q = p - spot.center;
        float r = spot.radius;
        float d2 = dot(q, q);
        if (d2 >= r * r) { continue; }
        float d = sqrt(d2);
        // Full strength to 0.6 r, smoothstep down to 0 at r.
        float t = clamp((d - 0.6f * r) / (0.4f * r), 0.0f, 1.0f);
        float w = 1.0f - t * t * (3.0f - 2.0f * t);
        uint base = i * kRPBlemishStride;
        float4 header = heal[base];
        int sx = clamp(int(gid.x) + int(header.x), 0, maxX);
        int sy = clamp(int(gid.y) + int(header.y), 0, maxY);
        float3 donor = source.read(uint2(sx, sy)).rgb;
        float3 healed = donor + rp_blemish_membrane_device(q, 1.15f * r, heal + base + 1, dirs);
        float4 behind = heal[base + 33];
        if (behind.a > 1.5f) { continue; }
        if (behind.a > 0.5f) {
            // How much of this pixel is skin, and how much what is behind it.
            float s = distance(original.rgb, behind.rgb) / distance(heal[base + 34].rgb, behind.rgb);
            s = clamp((s - 0.08f) / 0.84f, 0.0f, 1.0f);
            healed = behind.rgb + (healed - behind.rgb) * s;
            float u = min(1.0f, s / 0.25f);
            w *= u * u * (3.0f - 2.0f * u);
        }
        value = value + (healed - value) * w;
        touched = true;
    }
    destination.write(touched ? float4(value, original.a) : original, gid);
}

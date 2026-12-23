// The LUT of a preset (docs/ADR-0048). Gamma-encoded sRGB in and out, which is what
// a `.cube` made for finished pictures expects. The twin of `ColorTable.color(for:)`.

struct TableParams {
    float3 low;
    float3 high;
    uint size;
    float strength;
};

kernel void rp_table(
    texture2d<float, access::read> source [[texture(0)]],
    texture2d<float, access::write> destination [[texture(1)]],
    texture3d<float, access::read> table [[texture(2)]],
    constant TableParams &prm [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) { return; }
    float4 c = source.read(gid);
    float last = float(prm.size - 1u);
    float3 at = saturate((c.rgb - prm.low) / (prm.high - prm.low)) * last;
    float3 base = min(floor(at), last - 1.0f);
    float3 f = at - base;
    uint3 p = uint3(base);
    // From the darkest corner of the cell to the brightest, along the largest
    // part first: the tetrahedron the colour lies in. Greys stay on its edge.
    uint3 one = f.x >= f.y
        ? (f.x >= f.z ? uint3(1, 0, 0) : uint3(0, 0, 1))
        : (f.y >= f.z ? uint3(0, 1, 0) : uint3(0, 0, 1));
    uint3 three = f.z <= f.y
        ? (f.z <= f.x ? uint3(0, 0, 1) : uint3(1, 0, 0))
        : (f.y <= f.x ? uint3(0, 1, 0) : uint3(1, 0, 0));
    uint3 two = uint3(1) - three;
    float high = max(f.x, max(f.y, f.z));
    float low = min(f.x, min(f.y, f.z));
    float middle = f.x + f.y + f.z - high - low;
    float3 a = table.read(p).rgb;
    float3 b = table.read(p + one).rgb;
    float3 d = table.read(p + two).rgb;
    float3 e = table.read(p + 1u).rgb;
    float3 graded = a * (1.0f - high) + b * (high - middle) + d * (middle - low) + e * low;
    destination.write(float4(mix(c.rgb, graded, prm.strength), c.a), gid);
}

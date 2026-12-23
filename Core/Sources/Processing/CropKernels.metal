#include <metal_stdlib>
using namespace metal;

// Maps output (cropped, upright) pixel coordinates to stored source coordinates:
//   source = [a b; c d] · output + t     (continuous pixel space; pixel i spans [i, i+1))
struct CropUniforms {
    float4 abcd;
    float2 t;
    float2 sourceChromaFactor;      // source chroma subsampling (sx, sy)
    float2 destinationChromaFactor; // destination chroma subsampling
};

static inline float2 mapPoint(constant CropUniforms &u, float2 p) {
    return float2(u.abcd.x * p.x + u.abcd.y * p.y, u.abcd.z * p.x + u.abcd.w * p.y) + u.t;
}

// Luma: nearest sample. With quarter-turn transforms and integer crops every output
// pixel maps to exactly one source pixel, so this is a bit-exact copy. Reading and
// writing normalised formats also converts between 8- and 16-bit storage.
kernel void cropLuma(texture2d<float, access::read>  source      [[texture(0)]],
                     texture2d<float, access::write> destination [[texture(1)]],
                     constant CropUniforms &u                     [[buffer(0)]],
                     uint2 gid                                    [[thread_position_in_grid]])
{
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) return;
    float2 s = mapPoint(u, float2(gid) + 0.5);
    int2 maxIndex = int2(source.get_width() - 1, source.get_height() - 1);
    int2 si = clamp(int2(floor(s)), int2(0), maxIndex);
    destination.write(source.read(uint2(si)), gid);
}

// Chroma: bilinear sample at the exact source position of each output chroma sample.
// When the crop is aligned to the subsampling grid the weights are 0/1 and the copy is
// bit-exact; odd offsets, rotations of 4:2:2, and subsampling changes are resampled.
kernel void cropChroma(texture2d<float, access::read>  source      [[texture(0)]],
                       texture2d<float, access::write> destination [[texture(1)]],
                       constant CropUniforms &u                     [[buffer(0)]],
                       uint2 gid                                    [[thread_position_in_grid]])
{
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) return;
    float2 lumaPoint = (float2(gid) + 0.5) * u.destinationChromaFactor;
    float2 s = mapPoint(u, lumaPoint);
    float2 c = s / u.sourceChromaFactor - 0.5;
    float2 base = floor(c);
    float2 f = c - base;
    int2 maxIndex = int2(source.get_width() - 1, source.get_height() - 1);
    int2 i0 = clamp(int2(base), int2(0), maxIndex);
    int2 i1 = clamp(int2(base) + 1, int2(0), maxIndex);
    float4 v00 = source.read(uint2(i0.x, i0.y));
    float4 v10 = source.read(uint2(i1.x, i0.y));
    float4 v01 = source.read(uint2(i0.x, i1.y));
    float4 v11 = source.read(uint2(i1.x, i1.y));
    float4 top = f.x == 0.0 ? v00 : mix(v00, v10, f.x);
    float4 bottom = f.x == 0.0 ? v01 : mix(v01, v11, f.x);
    destination.write(f.y == 0.0 ? top : mix(top, bottom, f.y), gid);
}

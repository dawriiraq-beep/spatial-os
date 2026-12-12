#include <metal_stdlib>
using namespace metal;

// Barrel pre-distortion that cancels the pincushion distortion of VR-headset lenses.
// Runs as an ARView post-process pass for each eye of the side-by-side renderer.
kernel void lensDistort(texture2d<float, access::sample> source [[texture(0)]],
                        texture2d<float, access::write>  target [[texture(1)]],
                        constant float &strength               [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]])
{
    uint w = target.get_width();
    uint h = target.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(w, h);
    float2 centered = uv * 2.0 - 1.0;
    // Correct for the eye viewport aspect so the distortion is circular.
    float aspect = float(w) / float(h);
    float2 p = float2(centered.x * aspect, centered.y);
    float r2 = dot(p, p);
    float scale = 1.0 + strength * r2 + strength * 0.35 * r2 * r2;
    float2 src = (p * scale) / float2(aspect, 1.0);
    float2 suv = src * 0.5 + 0.5;

    bool inside = all(suv >= 0.0) && all(suv <= 1.0);
    float4 color = inside ? source.sample(s, suv) : float4(0.0);
    target.write(color, gid);
}

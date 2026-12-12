#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

// ---------------------------------------------------------------------------
// SpatialOS glass surface shader (RealityKit CustomMaterial, lit).
//
// custom_parameter():
//   x = focus     0…1   gaze / interaction glow of the window frame
//   y = ambient   0…2   normalized room light intensity (ARKit light estimate)
//   z = warmth   -1…1   room light colour temperature (-1 cool … +1 warm)
//   w = ±aspect         |w| = panel aspect ratio (width / height);
//                       w < 0 selects the floating control-bar mode
//
// custom texture: window content (mode 0) or control-bar artwork (mode 1).
// The frame is drawn as a frosted glass bezel; its roughness / metallic / specular
// vary towards the rim so RealityKit's environment probes (ARKit environment
// texturing) reflect the real room along the window edges.
// ---------------------------------------------------------------------------

constexpr sampler kContentSampler(coord::normalized, address::clamp_to_edge,
                                  filter::linear, mip_filter::linear);

static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// Signed distance to a rounded box (half extents b, corner radius r).
static inline float sdRoundedBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static inline float3 srgbToLinear(float3 c) {
    return pow(max(c, 0.0), float3(2.2));
}

[[visible]]
void glassSurface(realitykit::surface_parameters params)
{
    auto surface = params.surface();
    float4 cp = params.uniforms().custom_parameter();
    float focus   = clamp(cp.x, 0.0, 1.0);
    float ambient = clamp(cp.y, 0.0, 2.0);
    float warmth  = clamp(cp.z, -1.0, 1.0);
    // w > 50  → floating panel (aspect = w - 100, opacity in y, corner radius in z);
    // w < 0 → control bar; else window.
    bool  isPanel = cp.w > 50.0;
    bool  isBar   = cp.w < 0.0 || isPanel;
    float panelOpacity = isPanel ? clamp(cp.y, 0.0, 1.0) : 1.0;
    // Panels carry their corner radius (height units, 0.5 = capsule) in z instead of a room warmth.
    float panelRadius = (isPanel && cp.z > 0.001f) ? clamp(cp.z, 0.0f, 0.5f) : 0.06f;
    if (isPanel) { ambient = 1.0; warmth = 0.0; }
    float aspect  = max(isPanel ? (cp.w - 100.0) : abs(cp.w), 0.1);
    float time    = params.uniforms().time();

    // RealityKit uv origin is bottom-left; content textures are top-left.
    float2 uv = params.geometry().uv0();
    float2 tuv = float2(uv.x, 1.0 - uv.y);

    // Normalised panel space: height == 1, width == aspect.
    float2 p = (tuv - 0.5) * float2(aspect, 1.0);
    float2 half_size = float2(aspect, 1.0) * 0.5;
    float radius = isPanel ? panelRadius : (isBar ? 0.5 : 0.075);   // soft ~32 pt corners
    float d = sdRoundedBox(p, half_size, radius);

    // Antialiased silhouette.
    float aa = 0.0035;
    float inside = 1.0 - smoothstep(-aa, aa, d);

    // Room light tint on the glass: warm rooms push the rim amber, cool rooms blue.
    float3 coolTint = float3(0.70, 0.84, 1.00);
    float3 warmTint = float3(1.00, 0.86, 0.68);
    float3 roomTint = mix(coolTint, warmTint, warmth * 0.5 + 0.5);
    float roomLight = 0.35 + 0.65 * ambient;

    // Fresnel rim from the view direction (sign independent).
    float3 n = normalize(params.geometry().normal());
    float3 v = normalize(params.geometry().view_direction());
    float fresnel = pow(1.0 - clamp(abs(dot(n, v)), 0.0, 1.0), 3.0);

    // RealityKit texture samples are half4; widen explicitly.
    float4 tex = float4(params.textures().custom().sample(kContentSampler, tuv));
    float3 texLinear = srgbToLinear(tex.rgb);

    // Home View icon sprite (panel with corner radius < 0): only the artwork itself (round icon + label) is
    // drawn, no frosted plate; hovering adds a glowing glass ring and halo around the icon circle. Sprite
    // layout (HomeLayout): 220×280 px, circle Ø150 px centred at (110, 95) → in panel space (height = 1)
    // centre (0, −0.1607), radius 0.2679.
    if (isPanel && cp.z < -0.5f) {
        float glow = clamp(cp.x, 0.0f, 1.0f);
        float dist = length(p - float2(0.0f, -0.1607f));
        float circleR = 0.2679f;
        float outside = max(dist - circleR, 0.0f);
        float halo = glow * exp(-outside * 26.0f) * smoothstep(circleR - 0.01f, circleR + 0.004f, dist);
        float ringLine = glow * (1.0f - smoothstep(0.0f, 0.012f, abs(dist - circleR)));
        float spec = glow * (1.0f - smoothstep(0.0f, 0.22f, length(p - float2(-0.08f, -0.30f)))) * 0.25f;
        float alpha = clamp(tex.a + halo * 0.75f + ringLine * 0.6f, 0.0f, 1.0f) * panelOpacity;
        float3 haloColor = float3(0.62f, 0.86f, 1.0f);
        float3 emissive = texLinear * (1.0f + 0.30f * glow) + haloColor * (halo * 0.9f + ringLine * 1.4f) + float3(spec);
        surface.set_base_color(half3(0.0h));
        surface.set_emissive_color(half3(emissive));
        surface.set_opacity(half(alpha));
        surface.set_roughness(half(0.2h));
        surface.set_metallic(half(0.0h));
        surface.set_specular(half(0.5h));
        return;
    }

    if (isBar) {
        // Floating Liquid Glass (ornaments, launcher, panels): light translucent frost so the room stays visible
        // through it, a bright specular rim along the top edge, and a soft highlight that glides across the glass
        // as the head moves (view-dependent), with the high-contrast white artwork on top.
        float grain = valueNoise(p * 90.0 + time * 0.03);
        float frost = (isPanel ? 0.40 : 0.28) + 0.06 * grain;
        float edge = smoothstep(0.0, -0.05, d);
        float rim  = (1.0 - edge) * inside;
        float sweep = pow(0.5 + 0.5 * sin((p.x * 0.7 - p.y * 1.3) * 2.2 + (v.x * 1.7 + v.y * 2.3) * 3.0), 18.0);
        float topEdge = smoothstep(0.03, 0.0, -d) * smoothstep(-0.1, 0.45, p.y / half_size.y);
        float3 specularGlow = float3(1.0) * (sweep * 0.10 + topEdge * 0.35) * inside;
        float alpha = inside * mix(frost + sweep * 0.06, 1.0, tex.a) * panelOpacity;
        float3 glassBase = mix(roomTint * (0.10 + 0.05 * roomLight), float3(0.30, 0.33, 0.38), 0.22);
        float3 emissive = mix(glassBase, texLinear, tex.a) + roomTint * rim * (0.35 + 0.5 * focus) * roomLight
                        + specularGlow;

        surface.set_base_color(half3(glassBase));
        surface.set_emissive_color(half3(emissive));
        surface.set_opacity(half(alpha));
        surface.set_roughness(half(0.18));
        surface.set_metallic(half(0.0));
        surface.set_specular(half(0.9));
        return;
    }

    // ------- Window panel -------
    // Bezel: outer ring of frosted glass around the live content.
    float bezel = 0.003;   // no visible grey frame: content runs to the glass edge
    float bezelMask = smoothstep(-bezel - 0.006, -bezel + 0.006, d);   // 0 in content, 1 on bezel
    float contentMask = (1.0 - bezelMask) * inside;
    float bezelAlpha = bezelMask * inside;

    // Content, slightly dimmed when not focused so the focused window "pops".
    float dim = mix(0.84, 1.0, focus);
    float3 content = texLinear * dim;
    // Soft top sheen across the glass cover.
    float sheen = smoothstep(0.55, -0.55, p.y - p.x * 0.25) * 0.045;
    content += roomTint * sheen * roomLight;
    // Liquid-glass cover: a faint specular streak that glides over the content as the head moves.
    float sweepW = pow(0.5 + 0.5 * sin((p.x * 0.7 - p.y * 1.3) * 2.2 + (v.x * 1.7 + v.y * 2.3) * 3.0), 22.0);
    content += float3(sweepW * 0.035) * roomLight;

    // Frost grain + animated micro-noise on the bezel.
    float grain = valueNoise(p * 140.0) * 0.5 + valueNoise(p * 55.0 + time * 0.05) * 0.5;
    float frost = 0.34 + 0.12 * grain;

    // Focus glow: bright inner edge with a travelling highlight.
    float edgeDist = -d;                                    // distance inwards from silhouette
    float glow = exp(-edgeDist * 90.0) * inside;            // hugging the silhouette
    float angle = atan2(p.y, p.x);
    float travel = 0.55 + 0.45 * sin(angle * 2.0 - time * 2.4);
    float focusGlow = glow * focus * (0.75 + 0.5 * travel);
    float idleRim = glow * 0.22 * (0.4 + fresnel);

    float3 glowColor = mix(float3(0.45, 0.78, 1.0), roomTint, 0.35);
    // Thin specular rim (~0.5 pt): brighter on the top-left, tinted by the room light.
    float rimThin = smoothstep(0.0065, 0.0, edgeDist) * inside;
    float rimAngle = 0.5 + 0.5 * dot(normalize(p + float2(1e-4)), float2(-0.7, 0.7));
    float3 rimColor = mix(float3(0.55, 0.75, 1.0), float3(1.0), rimAngle) * mix(float3(1.0), roomTint, 0.35);
    float3 bezelColor = roomTint * 0.02;
    float3 emissive = content * contentMask
                    + bezelColor * bezelAlpha * (0.55 + 0.45 * grain)
                    + glowColor * (focusGlow * 1.8 + idleRim)
                    + rimColor * rimThin * (0.50 + 0.55 * focus + 0.3 * rimAngle) * roomLight;

    float alpha = contentMask + bezelAlpha * frost + glow * (0.35 + focus * 0.5);
    alpha = clamp(alpha, 0.0, 1.0) * inside;

    // Rim reflections: lower roughness + higher specular at the edge picks up probes.
    float rimWeight = clamp(glow * 1.6 + fresnel * 0.6 + bezelAlpha * 0.5, 0.0, 1.0);
    float roughness = mix(0.55, 0.06, rimWeight);
    float metallic  = mix(0.0, 0.55, bezelAlpha * (0.5 + 0.5 * fresnel));
    float specular  = mix(0.35, 1.0, rimWeight);

    surface.set_base_color(half3(mix(float3(0.02), roomTint * 0.55, bezelAlpha)));
    surface.set_emissive_color(half3(emissive));
    surface.set_opacity(half(alpha));
    surface.set_roughness(half(roughness));
    surface.set_metallic(half(metallic));
    surface.set_specular(half(specular));
}

// ---------------------------------------------------------------------------
// Gaze reticle: soft ring that breathes.
// custom_parameter(): x = pinch 0…1, y = dwell-click progress 0…1,
//                     z = 1 → 3D air-hand cursor (halo ring that tightens into a glowing ring on pinch).
// ---------------------------------------------------------------------------
[[visible]]
void reticleSurface(realitykit::surface_parameters params)
{
    auto surface = params.surface();
    float4 rp = params.uniforms().custom_parameter();
    float pinch = clamp(rp.x, 0.0, 1.0);
    float dwell = clamp(rp.y, 0.0, 1.0);
    float hand = clamp(rp.z, 0.0, 1.0);
    float time = params.uniforms().time();
    float2 uv = params.geometry().uv0();
    float2 c = uv - 0.5;
    float r = length(c) * 2.0;                              // 0 centre … 1 edge
    float breathe = 0.5 + 0.5 * sin(time * 3.0);
    // Hand cursor: wider open ring (0.62) that snaps to a tight ring (0.38) when the fingers pinch.
    float openR = mix(0.78, 0.62, hand);
    float closedR = mix(0.46, 0.38, hand);
    float ringR = mix(openR, closedR, pinch) + 0.03 * breathe * (1.0 - pinch);
    float ringWidth = mix(0.10, mix(0.07, 0.12, pinch), hand);
    float ring = smoothstep(ringWidth, 0.0, abs(r - ringR));
    float dotMask = smoothstep(0.16, 0.10, r) * (0.5 + 0.5 * pinch) * (1.0 - 0.7 * hand);
    // Soft halo around the hand ring: faint while hovering, a bright bloom while pinching.
    float halo = hand * exp(-abs(r - ringR) * mix(14.0, 7.0, pinch)) * mix(0.22, 0.85, pinch)
               * (1.0 - smoothstep(0.85, 1.0, r));
    // Dwell-click progress: clockwise arc from 12 o'clock on the outer ring.
    float t = atan2(c.x, c.y) / 6.2831853;
    if (t < 0.0) { t += 1.0; }
    float arcMask = (dwell > 0.001 && t <= dwell) ? 1.0 : 0.0;
    float arcTrack = smoothstep(0.05, 0.0, abs(r - 0.9)) * 0.25 * (1.0 - hand);
    float arc = smoothstep(0.07, 0.0, abs(r - 0.9)) * arcMask;
    float a = clamp(ring + dotMask + arcTrack + arc + halo, 0.0, 1.0) * (1.0 - smoothstep(0.97, 1.0, r));
    float3 glowColor = mix(float3(0.55, 0.85, 1.0), float3(0.45, 0.95, 1.0), hand);
    float3 color = mix(float3(1.0), glowColor, max(pinch, arc));
    float brightness = 1.4 + hand * pinch * 1.2;
    surface.set_base_color(half3(0.0));
    surface.set_emissive_color(half3(color * brightness));
    surface.set_opacity(half(a));
    surface.set_roughness(half(1.0));
    surface.set_metallic(half(0.0));
}

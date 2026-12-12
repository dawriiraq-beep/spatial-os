#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

// ---------------------------------------------------------------------------
// Immersive 360° environments rendered on an inside-out sphere that follows the viewer.
//
// custom_parameter():
//   xyz = ambient colour sampled from the active window (drives IMAX light spill)
//   w   = environmentID * 2 + immersion   (id 0 IMAX, 1 mountain night, 2 nebula, 3 zen garden;
//                                          immersion 0…1 is the sphere opacity)
// ---------------------------------------------------------------------------

static inline float h11(float p) {
    p = fract(p * 0.1031);
    p *= p + 33.33;
    p *= p + p;
    return fract(p);
}

static inline float h21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float a = h21(i), b = h21(i + float2(1, 0)), c = h21(i + float2(0, 1)), d = h21(i + float2(1, 1));
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float fbm(float2 p) {
    float v = 0.0, a = 0.5;
    for (int i = 0; i < 5; i++) {
        v += a * vnoise(p);
        p = p * 2.03 + 17.0;
        a *= 0.5;
    }
    return v;
}

static inline float azimuth(float3 d) { return atan2(d.x, -d.z); }   // -π … π, 0 = straight ahead

static inline float starField(float3 d, float density) {
    float3 g = d * 220.0;
    float3 cell = floor(g);
    float r = h21(cell.xy + cell.z * 31.7);
    float3 local = fract(g) - 0.5;
    float twinkle = 0.6 + 0.4 * h21(cell.yz);
    float s = smoothstep(0.22, 0.0, length(local)) * step(density, r) * twinkle;
    return s;
}

// ----- 0: IMAX hall -----------------------------------------------------------------------
static inline float3 imaxHall(float3 d, float3 ambient, float t) {
    float3 col = float3(0.008, 0.008, 0.012);
    float ahead = max(dot(d, float3(0, 0, -1)), 0.0);
    float glow = pow(ahead, 3.0);
    // Side wall acoustic panels with subtle vertical strips.
    float az = azimuth(d);
    float strip = 0.5 + 0.5 * sin(az * 46.0);
    col += float3(0.012, 0.010, 0.014) * strip * smoothstep(-0.2, 0.3, d.y);
    // Floor: rising seat rows catching the screen's light.
    if (d.y < -0.02) {
        float2 p = d.xz / -d.y;
        float rows = 0.5 + 0.5 * cos(p.y * 3.1);
        float seats = 0.5 + 0.5 * cos(p.x * 2.2);
        float fall = exp(-length(p) * 0.18);
        col += float3(0.02, 0.012, 0.014) * rows * (0.4 + 0.6 * seats) * fall;
        col += ambient * 0.20 * glow * rows * fall;
    }
    // Light spill on walls and ceiling from the screen.
    col += ambient * (0.32 * glow + 0.05) * (0.35 + 0.65 * smoothstep(-0.3, 0.6, d.y));
    // Projector beam dust motes.
    float beam = smoothstep(0.35, 0.0, length(d.xy - float2(0.0, 0.45))) * step(0.0, d.z) ;
    col += float3(0.08, 0.08, 0.1) * beam * (0.5 + 0.5 * vnoise(d.xz * 40.0 + t * 0.3)) * 0.2;
    return col;
}

// ----- 1: Night summit under stars and aurora -------------------------------------------
static inline float3 mountainNight(float3 d, float t) {
    float az = azimuth(d);
    float ridge = 0.03 + 0.16 * fbm(float2(az * 2.4, 3.0)) + 0.05 * fbm(float2(az * 9.0, 8.0));
    float3 sky = mix(float3(0.01, 0.02, 0.06), float3(0.0, 0.0, 0.015), clamp(d.y * 1.4, 0.0, 1.0));
    sky += float3(0.02, 0.04, 0.08) * exp(-abs(d.y) * 7.0);                    // horizon haze
    sky += starField(d, 0.965) * float3(0.9, 0.95, 1.0);
    // Aurora curtains.
    if (d.y > 0.02) {
        float band = fbm(float2(az * 2.2 + t * 0.03, d.y * 3.0 - t * 0.02));
        float curtain = smoothstep(0.35, 0.8, band) * smoothstep(0.02, 0.25, d.y) * smoothstep(0.95, 0.3, d.y);
        float shimmer = 0.6 + 0.4 * sin(az * 30.0 + t * 1.3 + band * 8.0);
        float3 aur = mix(float3(0.1, 1.0, 0.55), float3(0.55, 0.25, 0.95), smoothstep(0.2, 0.7, d.y));
        sky += aur * curtain * shimmer * 0.85;
    }
    if (d.y < ridge) {
        float rim = smoothstep(ridge - 0.025, ridge, d.y);
        float3 rock = float3(0.012, 0.016, 0.026) + float3(0.10, 0.12, 0.16) * rim * 0.6;   // snow rim light
        return rock + float3(0.0, 0.01, 0.015) * (1.0 - clamp(-d.y * 4.0, 0.0, 1.0));
    }
    return sky;
}

// ----- 2: Cosmic nebula with orbiting planets -------------------------------------------
static inline float3 nebula(float3 d, float t) {
    float2 uv = float2(azimuth(d) * 1.2, d.y * 2.4);
    float n1 = fbm(uv * 1.7 + t * 0.01);
    float n2 = fbm(uv * 3.1 - float2(t * 0.015, 0.0) + 7.0);
    float3 col = float3(0.01, 0.005, 0.03);
    col += float3(0.55, 0.12, 0.65) * pow(n1, 2.4) * 1.6;
    col += float3(0.10, 0.35, 0.85) * pow(n2, 2.8) * 1.3;
    col += float3(1.0, 0.45, 0.2) * pow(fbm(uv * 5.0 + 3.0), 4.0) * 0.5;
    col += starField(d, 0.93) * 1.1;
    // Three orbiting planets.
    for (int i = 0; i < 3; i++) {
        float fi = float(i);
        float a = t * (0.035 + 0.02 * fi) + fi * 2.1;
        float3 pd = normalize(float3(sin(a), 0.18 * sin(a * 0.7 + fi) + 0.1 * fi - 0.1, -cos(a)));
        float size = 0.050 + 0.028 * fi;
        float c = dot(d, pd);
        if (c > cos(size)) {
            float k = (c - cos(size)) / (1.0 - cos(size));
            float3 light = normalize(float3(-0.6, 0.4, 0.5));
            float3 normal = normalize(mix(d - pd * c, pd, 0.0) + pd * 0.4 + (d - pd * c) * 6.0);
            float lit = clamp(dot(normal, light) * 0.8 + 0.25, 0.0, 1.0);
            float3 base = (i == 0) ? float3(0.9, 0.55, 0.3) : (i == 1 ? float3(0.3, 0.6, 0.9) : float3(0.75, 0.7, 0.85));
            float bands = 0.8 + 0.2 * sin((d.y - pd.y) * 90.0 * (1.0 + fi));
            col = mix(col, base * lit * bands, smoothstep(0.0, 0.08, k));
        }
        if (i == 2) {   // ring on the third planet
            float3 up = normalize(float3(0.2, 1.0, 0.1));
            float ringDist = abs(dot(d - pd, up)) ;
            float rr = length(d - pd);
            float ring = smoothstep(0.012, 0.0, ringDist) * smoothstep(0.17, 0.09, rr) * smoothstep(0.07, 0.10, rr);
            col += float3(0.8, 0.75, 0.6) * ring * 0.6;
        }
    }
    return col;
}

// ----- 3: Japanese garden in the rain -----------------------------------------------------
static inline float3 zenGarden(float3 d, float t) {
    float az = azimuth(d);
    float3 sky = mix(float3(0.34, 0.37, 0.42), float3(0.14, 0.16, 0.21), clamp(d.y * 1.6, 0.0, 1.0));
    sky *= 0.6 + 0.4 * fbm(float2(az * 1.5, d.y * 4.0 + t * 0.01));
    // Far hills.
    float hills = 0.02 + 0.08 * fbm(float2(az * 2.0 + 4.0, 1.0));
    float3 col = sky;
    if (d.y < hills && d.y > -0.03) col = mix(float3(0.10, 0.13, 0.14), float3(0.17, 0.2, 0.22), smoothstep(0.0, hills, d.y));
    // Pines: thin triangular silhouettes at hashed azimuths.
    for (int i = 0; i < 9; i++) {
        float a0 = (float(i) / 9.0) * 6.2831853 - 3.1415926 + h11(float(i) * 7.3) * 0.5;
        float da = abs(fract((az - a0) / 6.2831853 + 0.5) - 0.5) * 6.2831853;
        float h = 0.16 + 0.12 * h11(float(i) * 3.7);
        float width = 0.09 * (1.0 - clamp((d.y + 0.02) / h, 0.0, 1.0));
        if (d.y > -0.02 && d.y < h && da < width) col = float3(0.03, 0.06, 0.05) + 0.02 * float(i % 3);
    }
    // Ground: wet stone and pond.
    if (d.y <= -0.02) {
        float2 p = d.xz / -d.y;
        float fall = exp(-length(p) * 0.09);
        float stones = vnoise(p * 1.3);
        float pond = smoothstep(0.45, 0.55, fbm(p * 0.25 + 3.0));
        float3 stone = float3(0.07, 0.075, 0.08) * (0.6 + 0.8 * stones);
        float3 water = float3(0.04, 0.07, 0.09) + sky * 0.25 * fall;
        col = mix(stone, water, pond) * (0.35 + 0.65 * fall) + sky * 0.05;
    }
    // Rain streaks falling around the viewer (denser close to the horizon).
    float cell = floor(az * 220.0);
    float rnd = h11(cell);
    float speed = 2.5 + rnd * 3.0;
    float y = fract(d.y * 26.0 + t * speed + rnd * 13.0);
    float streak = step(0.55, rnd) * smoothstep(0.16, 0.0, y) * smoothstep(0.5, 0.0, abs(fract(az * 220.0) - 0.5));
    col += float3(0.55, 0.62, 0.7) * streak * 0.30;
    return col;
}

[[visible]]
void environmentSurface(realitykit::surface_parameters params)
{
    auto surface = params.surface();
    float4 cp = params.uniforms().custom_parameter();
    float t = params.uniforms().time();
    float id = floor(cp.w * 0.5 + 0.0001);
    float immersion = clamp(cp.w - id * 2.0, 0.0, 1.0);
    float3 d = normalize(params.geometry().model_position());

    float3 col;
    if (id < 0.5)      col = imaxHall(d, cp.xyz, t);
    else if (id < 1.5) col = mountainNight(d, t);
    else if (id < 2.5) col = nebula(d, t);
    else               col = zenGarden(d, t);

    surface.set_base_color(half3(0.0));
    surface.set_emissive_color(half3(col));
    surface.set_opacity(half(immersion));
    surface.set_roughness(half(1.0));
    surface.set_metallic(half(0.0));
    surface.set_specular(half(0.0));
}

// ---------------------------------------------------------------------------
// Interactive pond ripples for the zen garden.
// custom_parameter(): x,y = ripple centre (entity-local metres), z = ripple age (s), w = immersion
// ---------------------------------------------------------------------------
[[visible]]
void rippleSurface(realitykit::surface_parameters params)
{
    auto surface = params.surface();
    float4 cp = params.uniforms().custom_parameter();
    float t = params.uniforms().time();
    float3 mp = params.geometry().model_position();
    float2 p = mp.xz;

    float dist = length(p - cp.xy);
    float front = cp.z * 1.2;
    float wave = sin((dist - front) * 26.0) * exp(-pow(dist - front, 2.0) * 30.0) * exp(-cp.z * 0.7);
    float interactive = (cp.z < 6.0) ? max(wave, 0.0) : 0.0;

    // Ambient raindrops: hashed cells spawn expanding rings.
    float2 cell = floor(p * 0.8);
    float2 local = fract(p * 0.8) - 0.5;
    float phase = fract(t * 0.6 + h21(cell));
    float rr = length(local - (float2(h21(cell + 3.1), h21(cell + 8.7)) - 0.5) * 0.6);
    float drop = sin((rr - phase * 0.45) * 40.0) * exp(-pow(rr - phase * 0.45, 2.0) * 120.0) * (1.0 - phase);
    float radial = exp(-length(p) * 0.06);
    float a = clamp(interactive * 0.9 + max(drop, 0.0) * 0.55 * radial, 0.0, 1.0) * clamp(cp.w, 0.0, 1.0);

    surface.set_base_color(half3(0.0));
    surface.set_emissive_color(half3(float3(0.6, 0.72, 0.8) * a));
    surface.set_opacity(half(a * 0.8));
    surface.set_roughness(half(1.0));
    surface.set_metallic(half(0.0));
}

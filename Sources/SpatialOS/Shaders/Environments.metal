#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

// ---------------------------------------------------------------------------
// Immersive 360° worlds, rendered on an inside-out sphere that follows the viewer. The sphere entity is
// yawed so its −Z (the world's "front": the sun, the lake, the screen) faces where the viewer looked when the
// world appeared.
//
// custom_parameter():
//   x, y, z = IMAX ambilight: left / centre / right screen colours, each packed as a 24-bit integer
//             (r | g << 8 | b << 16, linear 0…255) — unused by the other worlds
//   w       = worldID * 2 + immersion   (immersion 0…1)
//
// World ids (ImmersiveEnvironment.rawValue):
//   0 Alpine Lake Dawn · 1 Desert Night Stars · 2 Above the Clouds · 3 Tropical Lagoon · 4 IMAX Theater ·
//   5 Rainy Neon Loft
//
// Progressive immersion: the world opens as a soft-edged portal in front that widens with the dial and wraps
// all the way around at 100 %.
//
// GPU budget: the sphere covers the whole screen at 120 Hz (twice in VR), so each world uses at most three
// 4-octave fbm calls plus a few value-noise / hash lookups.
// ---------------------------------------------------------------------------

static inline float ss(float a, float b, float x) {
    // smoothstep that is well defined for reversed edges (a > b).
    float t = clamp((x - a) / (b - a), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float h11(float p) {
    p = fract(p * 0.1031f);
    p *= p + 33.33f;
    p *= p + p;
    return fract(p);
}

static inline float h21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}

static inline float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float a = h21(i), b = h21(i + float2(1, 0)), c = h21(i + float2(0, 1)), d = h21(i + float2(1, 1));
    float2 u = f * f * (3.0f - 2.0f * f);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float fbm4(float2 p) {
    float v = 0.0f, a = 0.5f;
    for (int i = 0; i < 4; i++) {
        v += a * vnoise(p);
        p = p * 2.03f + 17.0f;
        a *= 0.5f;
    }
    return v;
}

static inline float azimuth(float3 d) { return atan2(d.x, -d.z); }   // −π … π, 0 = the world's front

/// Unit circle point of the azimuth: periodic noise input, so no seam behind the viewer.
static inline float2 ring(float az) { return float2(cos(az), sin(az)); }

/// Shortest angle between two azimuths.
static inline float angleBetween(float a, float b) {
    float d = fmod(fabs(a - b), 6.2831853f);
    return min(d, 6.2831853f - d);
}

static inline float3 unpackColor(float v) {
    uint u = uint(max(v, 0.0f) + 0.5f);
    return float3(float(u & 255u), float((u >> 8) & 255u), float((u >> 16) & 255u)) / 255.0f;
}

/// Twinkling star layer: `scale` cells per radian-ish, `density` = fraction of empty cells.
static inline float starLayer(float3 d, float scale, float density, float t) {
    float3 g = d * scale;
    float3 cell = floor(g);
    float r = h21(cell.xy + cell.z * 31.7f);
    float3 local = fract(g) - 0.5f;
    float twinkle = 0.55f + 0.45f * sin(t * (1.3f + 3.0f * h21(cell.yz)) + r * 40.0f);
    return ss(0.24f, 0.0f, length(local)) * step(density, r) * twinkle;
}

static inline float3 sunDirection(float azimuthRad, float elevation) {
    return normalize(float3(sin(azimuthRad) * cos(elevation), sin(elevation), -cos(azimuthRad) * cos(elevation)));
}

// ----- 0: Alpine Lake Dawn ----------------------------------------------------------------------------------

static inline float3 dawnSky(float3 d, float3 sunDir) {
    float h = clamp(d.y, -0.1f, 1.0f);
    float3 horizon = float3(1.00f, 0.56f, 0.36f);
    float3 mid = float3(0.52f, 0.42f, 0.66f);
    float3 zenith = float3(0.09f, 0.15f, 0.40f);
    float3 col = mix(horizon, mid, ss(0.0f, 0.16f, h));
    col = mix(col, zenith, ss(0.14f, 0.75f, h));
    float s = max(dot(d, sunDir), 0.0f);
    col += float3(1.0f, 0.50f, 0.28f) * pow(s, 6.0f) * 0.55f;
    col += float3(1.0f, 0.82f, 0.58f) * pow(s, 70.0f) * 0.9f;
    col += float3(1.0f, 0.95f, 0.85f) * ss(0.9993f, 0.9997f, s) * 6.0f;
    return col;
}

/// Sky, mountains and the far tree line for a direction at or above the lake (`ridge` = mountain height at
/// this azimuth, computed once and shared with the reflection).
static inline float3 alpineAbove(float3 d, float az, float ridge, float3 sunDir) {
    float3 col = dawnSky(d, sunDir);
    float2 cs = ring(az);
    float trees = 0.010f + 0.010f * vnoise(cs * 55.0f);
    if (d.y < ridge) {
        // Front peaks are back-lit silhouettes; the side peaks catch pink alpenglow on their snow.
        float side = ss(0.35f, 1.5f, fabs(az));
        float3 rock = mix(float3(0.10f, 0.10f, 0.19f), float3(0.20f, 0.15f, 0.24f), side);
        float snow = ss(ridge - 0.07f, ridge - 0.025f, d.y) * (0.55f + 0.45f * vnoise(cs * 30.0f + d.y * 40.0f));
        float3 snowCol = mix(float3(0.45f, 0.42f, 0.55f), float3(1.0f, 0.72f, 0.74f), side);
        col = mix(rock, snowCol, snow);
        col += float3(1.0f, 0.65f, 0.45f) * ss(ridge - 0.006f, ridge, d.y) * (1.0f - side) * 0.8f;   // rim light
        col = mix(col, float3(0.95f, 0.62f, 0.50f), 0.30f);                                             // haze
    }
    if (d.y < trees) col = float3(0.025f, 0.045f, 0.05f);
    return col;
}

static inline float3 alpineDawn(float3 d, float t) {
    float3 sunDir = sunDirection(0.0f, 0.085f);
    float az = azimuth(d);
    float2 cs = ring(az);
    // Mountains: one periodic fbm, lower straight ahead so the rising sun shows between the peaks.
    float ridge = 0.03f + 0.17f * fbm4(cs * 1.8f + float2(3.1f, 7.2f));
    ridge *= mix(0.45f, 1.0f, ss(0.2f, 1.2f, fabs(az)));

    float3 col;
    if (d.y >= 0.0f) {
        col = alpineAbove(d, az, ridge, sunDir);
        // Thin pink dawn clouds.
        if (d.y > 0.02f) {
            float c = fbm4(d.xz / (d.y + 0.25f) * 1.4f + float2(t * 0.008f, 0.0f));
            float cloud = ss(0.55f, 0.80f, c) * ss(0.02f, 0.15f, d.y);
            float glow = pow(max(dot(d, sunDir), 0.0f), 4.0f);
            col = mix(col, mix(float3(0.95f, 0.62f, 0.62f), float3(1.0f, 0.80f, 0.55f), glow), cloud * 0.7f);
        }
    } else {
        // Mirror-calm lake with slow ripples reflecting the sky and the peaks.
        float2 p = d.xz / max(-d.y, 0.002f);
        float dist = length(p);
        float2 w = float2(vnoise(p * 0.9f + float2(t * 0.25f, t * 0.18f)),
                          vnoise(p * 1.7f - float2(t * 0.20f, -t * 0.31f))) - 0.5f;
        float3 r = normalize(float3(d.x + w.x * 0.05f * (-d.y), -d.y + w.y * 0.02f, d.z + w.y * 0.05f * (-d.y)));
        float3 reflected = alpineAbove(r, az, ridge, sunDir);
        float fresnel = 0.02f + 0.98f * pow(1.0f + d.y, 5.0f);
        float3 deep = float3(0.02f, 0.06f, 0.08f);
        col = mix(deep, reflected, clamp(fresnel * 0.6f + 0.45f, 0.0f, 0.95f));
        float glitter = pow(max(dot(r, sunDir), 0.0f), 260.0f) * step(0.55f, vnoise(p * 7.0f + t * 1.5f));
        col += float3(1.0f, 0.75f, 0.5f) * glitter * 3.0f * exp(-dist * 0.01f);
    }
    // Morning mist hugging the water line.
    col = mix(col, float3(0.98f, 0.70f, 0.58f), exp(-fabs(d.y) * 34.0f) * 0.35f);
    return col;
}

// ----- 1: Desert Night Stars --------------------------------------------------------------------------------

static inline float3 desertNight(float3 d, float t) {
    float az = azimuth(d);
    float2 cs = ring(az);
    float3 col = mix(float3(0.035f, 0.04f, 0.085f), float3(0.004f, 0.007f, 0.022f), ss(0.0f, 0.6f, d.y));
    // Faint warm light pollution of a far town.
    float town = exp(-angleBetween(az, 2.3f) * 2.5f);
    col += float3(0.11f, 0.06f, 0.035f) * exp(-fabs(d.y) * 12.0f) * (0.35f + 0.65f * town);

    // Milky Way: a tilted great circle with dust lanes and a bright warm core.
    float3 n = normalize(float3(0.42f, 0.58f, 0.70f));
    float3 b1 = normalize(cross(n, float3(0.0f, 1.0f, 0.0f)));
    float3 b2 = cross(n, b1);
    float band = dot(d, n);
    float bandMask = exp(-band * band * 26.0f);
    float structure = fbm4(float2(dot(d, b1), dot(d, b2)) * 3.2f + band * 6.0f);
    float core = pow(max(dot(d, normalize(b1 * 0.8f - b2 * 0.6f)), 0.0f), 3.0f);
    float lanes = ss(0.56f, 0.72f, structure) * exp(-band * band * 150.0f);
    float mw = bandMask * (0.30f + 0.95f * structure) * (0.5f + 1.3f * core) * (1.0f - 0.65f * lanes);
    if (d.y > -0.02f) {
        col += mix(float3(0.50f, 0.56f, 0.82f), float3(1.0f, 0.84f, 0.62f), core) * mw * 0.42f;
        col += starLayer(d, 260.0f, 0.975f, t) * float3(0.9f, 0.93f, 1.0f);
        col += starLayer(d, 110.0f, 0.992f, t) * float3(1.0f, 0.95f, 0.85f) * 1.4f;
        col += starLayer(d, 420.0f, 0.93f, t) * bandMask * 0.55f;
    }

    // Moon high behind-right, soft halo and faint maria.
    float3 moonDir = sunDirection(2.2f, 0.75f);
    float m = max(dot(d, moonDir), 0.0f);
    col += float3(0.45f, 0.52f, 0.75f) * pow(m, 40.0f) * 0.35f;
    float disc = ss(0.99975f, 0.99985f, m);
    col = mix(col, float3(0.95f, 0.95f, 0.88f) * (0.8f + 0.2f * vnoise(d.xy * 900.0f)), disc);

    // Shooting star every ~9 s across a random part of the sky.
    float cycle = floor(t / 9.0f);
    float phase = fract(t / 9.0f);
    if (phase < 0.22f && d.y > 0.1f) {
        float a0 = h11(cycle * 3.7f) * 6.2831853f - 3.1415926f;
        float e0 = 0.35f + 0.35f * h11(cycle * 5.1f + 2.0f);
        float k = phase / 0.22f;
        float2 head = float2(a0 + k * 0.55f, e0 - k * 0.14f);
        float2 tail = float2(a0 + max(k - 0.25f, 0.0f) * 0.55f, e0 - max(k - 0.25f, 0.0f) * 0.14f);
        float daz = az - head.x;
        daz -= 6.2831853f * floor((daz + 3.1415926f) / 6.2831853f);
        float2 q = float2(daz, d.y - head.y);
        float2 seg = tail - head;
        float h = clamp(dot(q, seg) / max(dot(seg, seg), 1e-5f), 0.0f, 1.0f);
        float dd = length(q - seg * h);
        col += float3(0.85f, 0.9f, 1.0f) * ss(0.004f, 0.0f, dd) * (1.0f - h) * (1.0f - k) * 1.6f;
    }

    // Dunes on the horizon and moonlit sand with wind ripples underfoot.
    float dune = 0.02f + 0.035f * (0.5f + 0.5f * sin(az * 3.0f + 1.3f)) * (0.6f + 0.4f * sin(az * 7.0f + 0.4f))
               + 0.012f * vnoise(cs * 6.0f);
    if (d.y < dune) {
        float crest = ss(dune - 0.005f, dune, d.y);
        float3 far = float3(0.045f, 0.040f, 0.055f) + float3(0.22f, 0.24f, 0.32f) * crest * 0.45f;
        col = far;
        if (d.y < 0.0f) {
            float2 p = d.xz / max(-d.y + 0.01f, 0.01f);
            float ripple = 0.5f + 0.5f * sin(p.x * 2.1f + p.y * 0.7f + vnoise(p * 0.3f) * 5.0f);
            float fall = exp(-length(p) * 0.05f);
            float3 sand = float3(0.11f, 0.095f, 0.11f) * (0.75f + 0.25f * ripple);
            sand += float3(0.12f, 0.07f, 0.04f) * town * 0.2f;
            col = mix(far, sand, ss(0.0f, -0.05f, d.y)) * (0.6f + 0.4f * fall);
        }
    }
    return col;
}

// ----- 2: Above the Clouds ----------------------------------------------------------------------------------

static inline float3 aboveClouds(float3 d, float t) {
    float3 sunDir = sunDirection(0.35f, 0.13f);
    float h = d.y;
    float3 col = mix(float3(1.00f, 0.72f, 0.42f), float3(0.30f, 0.48f, 0.85f), ss(0.0f, 0.35f, h));
    col = mix(col, float3(0.10f, 0.22f, 0.55f), ss(0.30f, 0.95f, h));
    float s = max(dot(d, sunDir), 0.0f);
    col += float3(1.0f, 0.68f, 0.35f) * pow(s, 5.0f) * 0.6f;
    col += float3(1.0f, 0.90f, 0.70f) * pow(s, 90.0f) * 1.2f;
    col += float3(1.0f, 0.97f, 0.90f) * ss(0.9991f, 0.9996f, s) * 7.0f;

    // God rays fanning out from the sun.
    float3 u = normalize(cross(sunDir, float3(0.0f, 1.0f, 0.0f)));
    float3 v = cross(u, sunDir);
    float a = atan2(dot(d, v), dot(d, u));
    float rays = ss(0.35f, 0.75f, vnoise(ring(a) * 6.0f + t * 0.03f));
    col += float3(1.0f, 0.80f, 0.55f) * pow(s, 3.0f) * rays * 0.35f;

    if (h > 0.02f) {
        // High cirrus streaks.
        float2 q = d.xz / (h + 0.3f);
        float c = fbm4(float2(q.x * 1.2f, q.y * 3.5f) + t * 0.004f);
        float cirrus = ss(0.52f, 0.85f, c) * ss(0.02f, 0.2f, h);
        col = mix(col, mix(float3(1.0f, 0.86f, 0.75f), float3(1.0f, 0.75f, 0.55f), pow(s, 2.0f)), cirrus * 0.55f);
    }
    if (h < 0.035f) {
        // The golden sea of clouds, drifting slowly.
        float2 p = d.xz / max(0.04f - h, 0.008f) * 0.22f + float2(t * 0.010f, t * 0.004f);
        float c = fbm4(p);
        float density = ss(0.30f, 0.72f, c);
        float detail = vnoise(p * 3.1f);
        float lit = clamp(c * 1.2f + detail * 0.3f, 0.0f, 1.0f);
        float3 shadowCol = float3(0.52f, 0.47f, 0.68f);
        float3 litCol = float3(1.0f, 0.86f, 0.62f);
        float3 sea = mix(float3(0.42f, 0.40f, 0.60f), mix(shadowCol, litCol, lit), density);
        float3 mirror = normalize(float3(d.x, -d.y, d.z));
        sea += float3(1.0f, 0.72f, 0.42f) * pow(max(dot(mirror, sunDir), 0.0f), 10.0f) * 0.45f * density;
        // Horizon haze blends the cloud sea into the sky.
        float haze = exp(-max(0.035f - h, 0.0f) * 10.0f);
        col = mix(sea, col, haze * ss(-0.02f, 0.035f, h));
    }
    return col;
}

// ----- 3: Tropical Lagoon -----------------------------------------------------------------------------------

static inline float3 lagoonSky(float3 d, float3 sunDir) {
    float3 col = mix(float3(0.62f, 0.83f, 0.96f), float3(0.16f, 0.43f, 0.88f), ss(0.0f, 0.7f, d.y));
    float s = max(dot(d, sunDir), 0.0f);
    col += float3(1.0f, 0.95f, 0.85f) * pow(s, 16.0f) * 0.5f;
    col += float3(1.0f, 1.0f, 0.95f) * ss(0.9992f, 0.9996f, s) * 8.0f;
    return col;
}

static inline float3 tropicalLagoon(float3 d, float t) {
    float3 sunDir = sunDirection(-0.6f, 0.95f);
    float az = azimuth(d);
    float2 cs = ring(az);
    float3 col;
    if (d.y >= 0.0f) {
        col = lagoonSky(d, sunDir);
        // Puffy cumulus sitting on the horizon.
        if (d.y < 0.4f) {
            float c = fbm4(cs * 2.6f + float2(d.y * 5.0f, -d.y * 3.0f) + float2(t * 0.004f, 0.0f));
            float cloud = ss(0.52f, 0.78f, c) * ss(0.0f, 0.05f, d.y) * ss(0.38f, 0.1f, d.y);
            float3 cloudCol = mix(float3(0.78f, 0.82f, 0.88f), float3(1.0f), ss(0.0f, 0.2f, d.y));
            col = mix(col, cloudCol, cloud);
        }
        // Three green islands with white beaches.
        float island = 0.0f;
        island = max(island, 0.040f * exp(-pow(angleBetween(az, 0.55f) / 0.22f, 2.0f)));
        island = max(island, 0.026f * exp(-pow(angleBetween(az, -1.9f) / 0.30f, 2.0f)));
        island = max(island, 0.018f * exp(-pow(angleBetween(az, 2.6f) / 0.18f, 2.0f)));
        island *= 0.8f + 0.2f * vnoise(cs * 40.0f);
        if (d.y < island) {
            col = mix(float3(0.06f, 0.24f, 0.12f), float3(0.16f, 0.42f, 0.20f), vnoise(cs * 90.0f + d.y * 200.0f));
            if (d.y < 0.0025f) col = float3(0.95f, 0.90f, 0.76f);
        }
    } else {
        float2 p = d.xz / max(-d.y, 0.002f);
        float dist = length(p);
        float shallow = exp(-dist * 0.06f);
        float3 deep = float3(0.03f, 0.30f, 0.55f);
        float3 turquoise = float3(0.22f, 0.85f, 0.78f);
        float3 sand = float3(0.86f, 0.80f, 0.62f);
        float3 base = mix(deep, mix(turquoise, sand, 0.35f * exp(-dist * 0.25f)), shallow);
        // Caustics dancing on the sandy bottom.
        float c1 = vnoise(p * 1.3f + float2(t * 0.35f, t * 0.21f));
        float c2 = vnoise(p * 1.47f - float2(t * 0.29f, -t * 0.33f) + 5.3f);
        float caustic = pow(1.0f - fabs(c1 - c2), 8.0f) * shallow * 0.55f;
        // Small waves: reflected sky with Fresnel, and sun glitter.
        float2 wn = float2(vnoise(p * 0.7f + t * 0.4f), vnoise(p * 0.77f - t * 0.37f + 3.7f)) - 0.5f;
        float3 r = normalize(float3(d.x + wn.x * 0.08f, -d.y, d.z + wn.y * 0.08f));
        float3 refl = lagoonSky(r, sunDir);
        float fresnel = 0.02f + 0.98f * pow(1.0f + d.y, 5.0f);
        col = mix(base + caustic * float3(0.9f, 1.0f, 0.95f), refl, clamp(fresnel, 0.0f, 0.9f));
        float glitter = pow(max(dot(r, sunDir), 0.0f), 400.0f) * step(0.6f, vnoise(p * 6.0f + t));
        col += float3(1.0f, 0.98f, 0.9f) * glitter * 4.0f;
        // Turquoise glow toward the horizon.
        col = mix(col, float3(0.55f, 0.85f, 0.92f), exp(dist * -0.004f) * exp(d.y * 30.0f) * 0.25f);
    }
    return col;
}

// ----- 4: IMAX Theater with ambilight -------------------------------------------------------------------------

static inline float3 imaxTheater(float3 d, float3 packed, float t) {
    float3 L = unpackColor(packed.x);
    float3 C = unpackColor(packed.y);
    float3 R = unpackColor(packed.z);
    float3 col = float3(0.006f, 0.006f, 0.009f);
    float ahead = max(-d.z, 0.0f);
    float az = azimuth(d);

    // Acoustic wall panels.
    float strip = 0.5f + 0.5f * sin(az * 46.0f);
    col += float3(0.012f, 0.010f, 0.014f) * strip * ss(-0.2f, 0.3f, d.y);
    // Ceiling coffers.
    if (d.y > 0.2f) {
        float2 q = d.xz / d.y * 1.4f;
        float grid = max(ss(0.46f, 0.5f, fabs(fract(q.x) - 0.5f)), ss(0.46f, 0.5f, fabs(fract(q.y) - 0.5f)));
        col += float3(0.010f, 0.010f, 0.013f) * grid;
    }
    // Stadium seating catching the screen light, and warm aisle step lights.
    if (d.y < -0.02f) {
        float2 p = d.xz / -d.y;
        float rows = 0.5f + 0.5f * cos(p.y * 3.1f);
        float seats = 0.5f + 0.5f * cos(p.x * 2.2f);
        float fall = exp(-length(p) * 0.18f);
        col += float3(0.020f, 0.012f, 0.014f) * rows * (0.4f + 0.6f * seats) * fall;
        col += C * 0.20f * pow(ahead, 3.0f) * rows * fall;
        float aisle = exp(-pow((fabs(p.x) - 2.6f) * 7.0f, 2.0f)) * step(0.82f, fract(p.y * 1.5f));
        col += float3(1.0f, 0.55f, 0.22f) * aisle * fall * 0.7f;
    }
    // Ambilight: the left / right walls glow with the left / right of the picture, the centre floods the
    // ceiling and floor in front.
    float wallL = ss(0.1f, -0.85f, d.x);
    float wallR = ss(-0.1f, 0.85f, d.x);
    float height = 0.4f + 0.6f * ss(-0.3f, 0.5f, d.y);
    col += (L * wallL + R * wallR) * (0.16f + 0.55f * ahead) * height * 0.55f;
    col += C * (0.32f * pow(ahead, 3.0f) + 0.04f) * (0.35f + 0.65f * ss(-0.3f, 0.6f, d.y));
    // Projector beam behind and above, with drifting dust.
    float beam = ss(0.35f, 0.0f, length(d.xy - float2(0.0f, 0.45f))) * step(0.0f, d.z);
    col += float3(0.08f, 0.08f, 0.10f) * beam * (0.5f + 0.5f * vnoise(d.xz * 40.0f + t * 0.3f)) * 0.25f;
    // Green exit signs low on both side walls.
    float3 exitL = sunDirection(-1.9f, 0.04f), exitR = sunDirection(1.9f, 0.04f);
    float exits = pow(max(dot(d, exitL), 0.0f), 3000.0f) + pow(max(dot(d, exitR), 0.0f), 3000.0f);
    col += float3(0.1f, 0.85f, 0.35f) * exits * 1.5f;
    return col;
}

// ----- 5: Rainy Neon Loft (night balcony over the city) ------------------------------------------------------

static inline float3 rainyNeon(float3 d, float t) {
    float az = azimuth(d);
    float2 cs = ring(az);
    float front = ss(1.95f, 1.35f, fabs(az));          // 1 = open balcony side, 0 = loft interior behind

    // Night sky with low clouds lit magenta by the city.
    float3 sky = mix(float3(0.20f, 0.07f, 0.20f), float3(0.025f, 0.02f, 0.055f), ss(0.0f, 0.45f, d.y));
    if (d.y > 0.0f) {
        float c = fbm4(d.xz / (d.y + 0.2f) * 1.2f + float2(t * 0.012f, t * 0.004f));
        sky += float3(0.28f, 0.10f, 0.26f) * ss(0.45f, 0.8f, c) * exp(-d.y * 3.0f);
    }
    float3 col = sky;

    // Far skyline: many small buildings with lit windows.
    float b = floor(az * 12.0f);
    float hFar = 0.02f + 0.10f * h11(b * 3.7f + 1.0f);
    if (d.y < hFar) {
        col = float3(0.018f, 0.018f, 0.032f);
        float2 cell = floor(float2(az * 72.0f, d.y * 90.0f));
        float2 f = fract(float2(az * 72.0f, d.y * 90.0f));
        float lit = step(0.62f, h21(cell)) * step(0.25f, f.x) * step(f.x, 0.75f) * step(0.3f, f.y) * step(f.y, 0.7f);
        float3 warm = mix(float3(1.0f, 0.72f, 0.38f), float3(0.55f, 0.75f, 1.0f), step(0.7f, h21(cell + 7.0f)));
        col += warm * lit * 0.55f;
    }
    // Near towers with neon signs.
    float bn = floor(az * 5.0f);
    float hNear = 0.06f + 0.22f * h11(bn * 1.3f + 5.0f);
    float fx = fract(az * 5.0f);
    bool tower = h11(bn * 9.1f) > 0.35f && fx > 0.12f && fx < 0.88f;
    if (tower && d.y < hNear) {
        col = float3(0.010f, 0.010f, 0.020f);
        float2 cell = floor(float2(az * 40.0f, d.y * 55.0f));
        float2 f = fract(float2(az * 40.0f, d.y * 55.0f));
        float lit = step(0.7f, h21(cell + 3.0f)) * step(0.2f, f.x) * step(f.x, 0.8f) * step(0.25f, f.y) * step(f.y, 0.75f);
        col += float3(1.0f, 0.78f, 0.5f) * lit * 0.45f;
    }
    // Neon: a vertical sign on some near towers, glowing pink or cyan, flickering now and then.
    float signOn = step(0.5f, h11(bn * 7.1f)) * (tower ? 1.0f : 0.0f);
    float3 neon = mix(float3(1.0f, 0.18f, 0.65f), float3(0.15f, 0.95f, 1.0f), step(0.5f, h11(bn * 2.9f)));
    float flicker = 0.85f + 0.15f * sin(t * (14.0f + 10.0f * h11(bn))) * step(0.08f, fract(t * 0.13f + h11(bn * 4.0f)));
    float2 sq = float2((fx - 0.33f) * 1.26f, d.y - (hNear - 0.07f));
    float2 sz = float2(0.012f, 0.05f);
    float2 e = max(fabs(sq) - sz, 0.0f);
    float signDist = length(e);
    col += neon * signOn * flicker * (ss(0.003f, 0.0f, signDist) * 1.6f + exp(-signDist * 45.0f) * 0.35f);
    // Neon haze over the street canyon.
    col += float3(0.30f, 0.08f, 0.28f) * exp(-fabs(d.y + 0.05f) * 10.0f) * 0.35f * front;

    // Balcony: top rail, balusters and wet tiles reflecting the neon.
    float railTop = -0.30f;
    if (d.y < railTop + 0.006f && d.y > railTop - 0.006f) {
        col = mix(col, float3(0.05f, 0.05f, 0.07f) + neon * 0.15f, front);
    }
    if (d.y < railTop) {
        float baluster = step(fract(az * 24.0f), 0.08f);
        col = mix(col, float3(0.03f, 0.03f, 0.045f), baluster * front);
    }
    if (d.y < -0.55f) {
        float2 p = d.xz / -d.y;
        float2 tile = fract(p * 1.6f);
        float grout = max(ss(0.47f, 0.5f, fabs(tile.x - 0.5f)), ss(0.47f, 0.5f, fabs(tile.y - 0.5f)));
        float3 floorCol = float3(0.035f, 0.033f, 0.045f) * (1.0f - 0.5f * grout);
        // Rain rings on the wet floor.
        float2 cell = floor(p * 1.3f);
        float2 local = fract(p * 1.3f) - 0.5f;
        float ph = fract(t * 0.9f + h21(cell));
        float rr = length(local - (float2(h21(cell + 3.1f), h21(cell + 8.7f)) - 0.5f) * 0.6f);
        float drop = ss(0.03f, 0.0f, fabs(rr - ph * 0.4f)) * (1.0f - ph);
        float3 reflection = mix(float3(0.55f, 0.15f, 0.50f), float3(0.15f, 0.55f, 0.65f), 0.5f + 0.5f * cs.y);
        floorCol += reflection * (0.12f + 0.10f * vnoise(p * 2.0f + t * 0.2f)) + float3(0.5f, 0.55f, 0.7f) * drop * 0.25f;
        col = mix(col, floorCol, ss(-0.55f, -0.62f, d.y));
    }

    // Loft interior behind: warm wall, a lamp's glow, dark door frames at the opening.
    float3 interior = float3(0.050f, 0.034f, 0.028f) * (0.7f + 0.3f * ss(-0.6f, 0.3f, d.y));
    float lamp = exp(-angleBetween(az, 3.1415926f) * 3.0f) * exp(-fabs(d.y - 0.12f) * 6.0f);
    interior += float3(1.0f, 0.62f, 0.32f) * lamp * 0.5f;
    col = mix(interior, col, front);
    float frame = ss(0.05f, 0.0f, fabs(fabs(az) - 1.65f));
    col = mix(col, float3(0.02f, 0.018f, 0.02f), frame);

    // Rain streaks falling in front of everything.
    float cell = floor(az * 220.0f);
    float rnd = h11(cell);
    float speed = 2.5f + rnd * 3.0f;
    float y = fract(d.y * 22.0f + t * speed + rnd * 13.0f);
    float streak = step(0.55f, rnd) * ss(0.16f, 0.0f, y) * ss(0.5f, 0.0f, fabs(fract(az * 220.0f) - 0.5f));
    col += float3(0.55f, 0.62f, 0.75f) * streak * 0.28f * (0.35f + 0.65f * front);
    return col;
}

// ----- Surface entry point ----------------------------------------------------------------------------------

[[visible]]
void environmentSurface(realitykit::surface_parameters params)
{
    auto surface = params.surface();
    float4 cp = params.uniforms().custom_parameter();
    float t = params.uniforms().time();
    float id = floor(cp.w * 0.5f + 0.0001f);
    float immersion = clamp(cp.w - id * 2.0f, 0.0f, 1.0f);
    float3 d = normalize(params.geometry().model_position());

    float3 col;
    if (id < 0.5f)      col = alpineDawn(d, t);
    else if (id < 1.5f) col = desertNight(d, t);
    else if (id < 2.5f) col = aboveClouds(d, t);
    else if (id < 3.5f) col = tropicalLagoon(d, t);
    else if (id < 4.5f) col = imaxTheater(d, cp.xyz, t);
    else                col = rainyNeon(d, t);

    // Progressive portal: a soft-edged opening in front (a little wider than tall) that grows with the dial
    // and wraps all the way around at 100 %.
    float3 q = normalize(float3(d.x, d.y * 1.35f, d.z));
    float ang = acos(clamp(-q.z, -1.0f, 1.0f));
    float e = ss(0.0f, 1.0f, immersion);
    float edge = mix(0.50f, 3.6f, e);
    float feather = mix(0.22f, 0.5f, e);
    float portal = 1.0f - ss(edge - feather, edge + feather, ang);
    float alpha = portal * ss(0.0f, 0.08f, immersion);
    if (immersion >= 0.999f) alpha = 1.0f;

    surface.set_base_color(half3(0.0h));
    surface.set_emissive_color(half3(max(col, 0.0f)));
    surface.set_opacity(half(alpha));
    surface.set_roughness(half(1.0h));
    surface.set_metallic(half(0.0h));
    surface.set_specular(half(0.0h));
}

// ---------------------------------------------------------------------------
// Interactive ripples on the water worlds' lake / lagoon (gaze-driven rings plus ambient drops).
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
    float front = cp.z * 1.2f;
    float wave = sin((dist - front) * 26.0f) * exp(-pow(dist - front, 2.0f) * 30.0f) * exp(-cp.z * 0.7f);
    float interactive = (cp.z < 6.0f) ? max(wave, 0.0f) : 0.0f;

    // Ambient drops: hashed cells spawn expanding rings.
    float2 cell = floor(p * 0.8f);
    float2 local = fract(p * 0.8f) - 0.5f;
    float phase = fract(t * 0.6f + h21(cell));
    float rr = length(local - (float2(h21(cell + 3.1f), h21(cell + 8.7f)) - 0.5f) * 0.6f);
    float drop = sin((rr - phase * 0.45f) * 40.0f) * exp(-pow(rr - phase * 0.45f, 2.0f) * 120.0f) * (1.0f - phase);
    float radial = exp(-length(p) * 0.06f);
    float a = clamp(interactive * 0.9f + max(drop, 0.0f) * 0.35f * radial, 0.0f, 1.0f) * clamp(cp.w, 0.0f, 1.0f);

    surface.set_base_color(half3(0.0h));
    surface.set_emissive_color(half3(float3(0.75f, 0.85f, 0.9f) * a));
    surface.set_opacity(half(a * 0.7f));
    surface.set_roughness(half(1.0h));
    surface.set_metallic(half(0.0h));
}

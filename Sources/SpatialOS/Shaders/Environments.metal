#include <metal_stdlib>
#include <RealityKit/RealityKit.h>

using namespace metal;

// ---------------------------------------------------------------------------
// Immersive 360° environments, rendered on an inside-out sphere that follows the viewer. The sphere entity is
// yawed so its −Z (the world's "front": the sun, the lake, the screen) faces where the viewer looked when the
// world appeared.
//
// custom_parameter():
//   x, y, z = unused
//   w       = environmentID * 2 + immersion   (immersion 0…1)
//
// Environment ids (ImmersiveEnvironment.rawValue; 2, 4, 5 are retired and never sent):
//   0 Lake (alpine dawn) · 1 Starry Night · 3 Beach · 6 Dark Cinema (pure black) · 7 Sea Sunrise ·
//   8 Luxury Lounge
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

// ----- 0: Lake (alpine dawn) ----------------------------------------------------------------------------------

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

// ----- 1: Starry Night (desert under the Milky Way) --------------------------------------------------------------------------------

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

// ----- 3: Beach ------------------------------------------------------------------------------------------------
// Standing on warm sand at the water's edge: the sea and its surf in front, a palm grove behind.

static inline float3 lagoonSky(float3 d, float3 sunDir) {
    float3 col = mix(float3(0.62f, 0.83f, 0.96f), float3(0.16f, 0.43f, 0.88f), ss(0.0f, 0.7f, d.y));
    float s = max(dot(d, sunDir), 0.0f);
    col += float3(1.0f, 0.95f, 0.85f) * pow(s, 16.0f) * 0.5f;
    col += float3(1.0f, 1.0f, 0.95f) * ss(0.9992f, 0.9996f, s) * 8.0f;
    return col;
}

static inline float3 beachDay(float3 d, float t) {
    float3 sunDir = sunDirection(0.5f, 0.75f);
    float az = azimuth(d);
    float2 cs = ring(az);
    float back = ss(1.9f, 2.4f, fabs(az));                 // 0 = the sea side, 1 = the grove behind
    float3 col;
    if (d.y >= 0.0f) {
        col = lagoonSky(d, sunDir);
        if (d.y < 0.4f) {
            float c = fbm4(cs * 2.6f + float2(d.y * 5.0f, -d.y * 3.0f) + float2(t * 0.004f, 0.0f));
            float cloud = ss(0.55f, 0.80f, c) * ss(0.0f, 0.05f, d.y) * ss(0.38f, 0.1f, d.y);
            col = mix(col, mix(float3(0.80f, 0.84f, 0.90f), float3(1.0f), ss(0.0f, 0.2f, d.y)), cloud);
        }
        // Palm grove and dunes behind the beach.
        float grove = (0.035f + 0.05f * vnoise(cs * 18.0f) + 0.03f * vnoise(cs * 55.0f)) * back;
        if (d.y < grove) {
            float leaf = vnoise(cs * 120.0f + d.y * 300.0f);
            col = mix(float3(0.05f, 0.20f, 0.09f), float3(0.16f, 0.40f, 0.16f), leaf);
        }
        // Sea haze on the horizon in front.
        col = mix(col, float3(0.75f, 0.88f, 0.95f), exp(-d.y * 40.0f) * 0.35f * (1.0f - back));
    } else {
        float2 p = d.xz / max(-d.y, 0.002f);
        float ahead = -p.y;                                    // metres toward the sea on the floor plane
        float swash = 3.2f + 0.45f * sin(t * 0.55f + p.x * 0.18f) + 0.25f * sin(t * 0.9f + p.x * 0.41f + 1.7f);
        float shore = swash + 40.0f * back;                    // no sea behind the viewer
        float3 sand = mix(float3(0.88f, 0.80f, 0.62f), float3(0.96f, 0.90f, 0.74f), vnoise(p * 2.3f));
        sand *= 0.92f + 0.08f * vnoise(p * 9.0f);
        if (ahead < shore) {
            float wet = ss(shore - 1.4f, shore, ahead);
            col = mix(sand, sand * float3(0.70f, 0.68f, 0.62f), wet);
            col += float3(1.0f) * exp(-fabs(ahead - shore) * 7.0f) * 0.55f;           // foam edge
        } else {
            float dist = ahead - shore;
            float shallow = exp(-dist * 0.08f);
            float3 base = mix(float3(0.02f, 0.26f, 0.50f), float3(0.20f, 0.82f, 0.78f), shallow);
            // Caustics dancing on the sandy bottom.
            float c1 = vnoise(p * 1.3f + float2(t * 0.35f, t * 0.21f));
            float c2 = vnoise(p * 1.47f - float2(t * 0.29f, -t * 0.33f) + 5.3f);
            base += float3(0.9f, 1.0f, 0.95f) * pow(1.0f - fabs(c1 - c2), 8.0f) * shallow * 0.45f;
            // Small waves: reflected sky with Fresnel, sun glitter, white surf lines rolling in.
            float2 wn = float2(vnoise(p * 0.7f + t * 0.4f), vnoise(p * 0.77f - t * 0.37f + 3.7f)) - 0.5f;
            float3 r = normalize(float3(d.x + wn.x * 0.08f, -d.y, d.z + wn.y * 0.08f));
            float fresnel = 0.02f + 0.98f * pow(1.0f + d.y, 5.0f);
            col = mix(base, lagoonSky(r, sunDir), clamp(fresnel, 0.0f, 0.9f));
            float glitter = pow(max(dot(r, sunDir), 0.0f), 400.0f) * step(0.6f, vnoise(p * 6.0f + t));
            col += float3(1.0f, 0.98f, 0.9f) * glitter * 4.0f;
            float surf = ss(0.75f, 0.95f, sin(dist * 1.6f - t * 1.4f + vnoise(p * 0.5f) * 2.0f)) * exp(-dist * 0.25f);
            col = mix(col, float3(0.95f, 0.97f, 1.0f), surf * 0.55f);
        }
    }
    return col;
}

// ----- 7: Sea Sunrise -------------------------------------------------------------------------------------------
// Open sea all around, the sun just clearing the horizon in front, a glittering golden path toward you.

static inline float3 sunriseSky(float3 d, float3 sunDir) {
    float h = clamp(d.y, -0.05f, 1.0f);
    float3 col = mix(float3(1.00f, 0.55f, 0.28f), float3(0.95f, 0.62f, 0.55f), ss(0.0f, 0.12f, h));
    col = mix(col, float3(0.12f, 0.22f, 0.48f), ss(0.10f, 0.70f, h));
    float2 flatD = float2(d.x, d.z) + float2(1e-4f, 0.0f);
    float2 flatSun = float2(sunDir.x, sunDir.z) + float2(1e-4f, 0.0f);
    float toward = 0.5f + 0.5f * dot(normalize(flatD), normalize(flatSun));
    col = mix(col * float3(0.55f, 0.60f, 0.85f), col, toward * 0.6f + 0.4f);   // cooler sky away from the sun
    float s = max(dot(d, sunDir), 0.0f);
    col += float3(1.0f, 0.55f, 0.25f) * pow(s, 8.0f) * 0.7f;
    col += float3(1.0f, 0.85f, 0.6f) * pow(s, 90.0f) * 1.2f;
    col += float3(1.0f, 0.95f, 0.85f) * ss(0.9990f, 0.9995f, s) * 7.0f;
    return col;
}

static inline float3 seaSunrise(float3 d, float t) {
    float3 sunDir = sunDirection(0.0f, 0.05f);
    float3 col;
    if (d.y >= 0.0f) {
        col = sunriseSky(d, sunDir);
        if (d.y > 0.015f) {
            // Thin clouds lit orange from below.
            float c = fbm4(d.xz / (d.y + 0.18f) * 1.1f + float2(t * 0.006f, 0.0f));
            float cloud = ss(0.56f, 0.82f, c) * ss(0.015f, 0.12f, d.y);
            float lit = pow(max(dot(d, sunDir), 0.0f), 3.0f);
            col = mix(col, mix(float3(0.55f, 0.35f, 0.45f), float3(1.0f, 0.62f, 0.38f), lit), cloud * 0.8f);
        }
    } else {
        float2 p = d.xz / max(-d.y, 0.002f);
        float dist = length(p);
        float2 w = float2(vnoise(p * 0.55f + float2(t * 0.30f, t * 0.12f)),
                          vnoise(p * 1.1f - float2(t * 0.22f, -t * 0.27f))) - 0.5f;
        float3 r = normalize(float3(d.x + w.x * 0.06f, -d.y, d.z + w.y * 0.06f));
        float fresnel = 0.02f + 0.98f * pow(1.0f + d.y, 5.0f);
        col = mix(float3(0.04f, 0.07f, 0.13f), sunriseSky(r, sunDir), clamp(fresnel * 0.85f + 0.2f, 0.0f, 0.95f));
        // Glittering sun path toward the viewer.
        float path = pow(max(dot(r, sunDir), 0.0f), 60.0f);
        float sparkle = step(0.62f, vnoise(p * 5.0f + float2(t * 1.3f, -t * 0.9f)));
        col += float3(1.0f, 0.72f, 0.42f) * path * (0.6f + 2.4f * sparkle) * exp(-dist * 0.004f);
        col = mix(col, float3(1.0f, 0.62f, 0.40f), exp(d.y * 45.0f) * 0.25f);      // horizon glow on the water
    }
    return col;
}

// ----- 8: Luxury Lounge ------------------------------------------------------------------------------------------
// A warm penthouse lounge: walnut panels with brass seams and sconces, a cove-lit ceiling with a chandelier,
// polished marble floor with a rug, and a panoramic window onto the city at night in front.

static inline float3 cityNight(float3 d, float az, float t) {
    float3 col = mix(float3(0.10f, 0.08f, 0.16f), float3(0.02f, 0.025f, 0.06f), ss(0.0f, 0.45f, d.y));
    float b = floor(az * 14.0f);
    float hFar = 0.03f + 0.12f * h11(b * 3.7f + 1.0f);
    if (d.y < hFar) {
        col = float3(0.02f, 0.02f, 0.035f);
        float2 g = float2(az * 80.0f, d.y * 100.0f);
        float2 cell = floor(g);
        float2 f = fract(g);
        float lit = step(0.6f, h21(cell)) * step(0.25f, f.x) * step(f.x, 0.75f) * step(0.3f, f.y) * step(f.y, 0.7f);
        float3 warm = mix(float3(1.0f, 0.75f, 0.42f), float3(0.6f, 0.78f, 1.0f), step(0.72f, h21(cell + 7.0f)));
        col += warm * lit * (0.45f + 0.15f * sin(t * 0.5f + h21(cell) * 30.0f));
    }
    col += float3(0.35f, 0.18f, 0.10f) * exp(-fabs(d.y) * 14.0f) * 0.35f;      // city glow on the horizon
    return col;
}

static inline float3 luxuryLounge(float3 d, float t) {
    float az = azimuth(d);
    float windowSide = ss(1.25f, 0.95f, fabs(az));         // 1 = the panoramic window wall in front
    // Walnut panels with brass seams and warm sconces.
    float3 wall = float3(0.16f, 0.09f, 0.055f) * (0.75f + 0.25f * vnoise(float2(az * 40.0f, d.y * 6.0f)));
    float seam = ss(0.46f, 0.5f, fabs(fract(az * 6.0f) - 0.5f));
    wall = mix(wall, float3(0.55f, 0.40f, 0.18f), seam * 0.6f);
    float sconce = exp(-pow((fract(az * 3.0f) - 0.5f) * 9.0f, 2.0f)) * exp(-pow((d.y - 0.10f) * 9.0f, 2.0f));
    wall += float3(1.0f, 0.70f, 0.38f) * sconce * 0.6f;
    float3 col = wall;
    // Panoramic window between slim mullions, with a faint reflection of the room on the glass.
    if (windowSide > 0.001f && d.y > -0.18f && d.y < 0.42f) {
        float3 view = cityNight(d, az, t);
        float mullion = ss(0.47f, 0.5f, fabs(fract(az * 4.0f) - 0.5f));
        view = mix(view, float3(0.05f, 0.04f, 0.035f), mullion);
        view += float3(0.025f, 0.015f, 0.009f);
        float frame = ss(-0.18f, -0.16f, d.y) * ss(0.42f, 0.40f, d.y);
        col = mix(col, view, windowSide * frame);
    }
    // Ceiling: glowing cove ring and a sparkling chandelier overhead.
    if (d.y > 0.42f) {
        float2 q = d.xz / d.y;
        float r = length(q);
        float3 ceilingCol = float3(0.09f, 0.06f, 0.045f);
        ceilingCol += float3(1.0f, 0.72f, 0.40f) * exp(-fabs(r - 1.6f) * 6.0f) * 0.45f;
        float chandelier = exp(-r * 5.0f);
        float sparkle = step(0.8f, vnoise(q * 40.0f + t * 0.8f));
        ceilingCol += float3(1.0f, 0.85f, 0.6f) * chandelier * (0.6f + 0.8f * sparkle);
        col = mix(col, ceilingCol, ss(0.42f, 0.48f, d.y));
    }
    // Polished marble floor with soft veins and reflections, a burgundy rug with a gold border.
    if (d.y < -0.18f) {
        float2 p = d.xz / -d.y;
        float vein = fbm4(p * 0.9f + float2(3.0f, 1.0f));
        float3 marble = mix(float3(0.80f, 0.77f, 0.72f), float3(0.55f, 0.50f, 0.46f), ss(0.45f, 0.75f, vein)) * 0.55f;
        float3 mirrored = float3(d.x, -d.y, d.z);
        float3 reflection = (cityNight(mirrored, az, t) * windowSide + wall * (1.0f - windowSide)) * 0.35f;
        float3 floorCol = marble + reflection;
        float rug = step(fabs(p.x), 1.4f) * step(fabs(p.y + 0.4f), 1.0f);
        float3 rugCol = float3(0.30f, 0.06f, 0.07f) * (0.85f + 0.15f * vnoise(p * 30.0f));
        float border = clamp(step(1.25f, fabs(p.x)) + step(0.85f, fabs(p.y + 0.4f)), 0.0f, 1.0f);
        rugCol = mix(rugCol, float3(0.65f, 0.48f, 0.20f), border);
        floorCol = mix(floorCol, rugCol, rug);
        col = mix(col, floorCol, ss(-0.18f, -0.24f, d.y));
    }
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

    // One explicit branch per environment id (retired ids 2, 4, 5 are never sent).
    float3 col;
    if (id < 0.5f)      col = alpineDawn(d, t);        // 0 Lake
    else if (id < 1.5f) col = desertNight(d, t);       // 1 Starry Night
    else if (id < 3.5f) col = beachDay(d, t);          // 3 Beach
    else if (id < 6.5f) col = float3(0.0f);            // 6 Dark Cinema: pure black
    else if (id < 7.5f) col = seaSunrise(d, t);        // 7 Sea Sunrise
    else                col = luxuryLounge(d, t);      // 8 Luxury Lounge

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

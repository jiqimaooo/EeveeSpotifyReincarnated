#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// Full-screen triangle strip without a vertex buffer.
vertex VertexOut karaoke_bg_vertex(uint vertexID [[vertex_id]]) {
    float2 positions[4] = {
        float2(-1.0, -1.0), float2(1.0, -1.0),
        float2(-1.0,  1.0), float2(1.0,  1.0)
    };
    VertexOut out;
    float2 p = positions[vertexID];
    out.position = float4(p, 0.0, 1.0);
    out.uv = float2((p.x + 1.0) * 0.5, 1.0 - (p.y + 1.0) * 0.5);
    return out;
}

// Legacy single-pass entry kept for backwards compatibility.
struct KaraokeBgParams {
    float time;
    float warpIntensity;
    float blurRadius;
};

static inline float2 hash22(float2 p) {
    float n = sin(dot(p, float2(41.3, 289.1)));
    return fract(float2(262144.0, 32768.0) * n) * 2.0 - 1.0;
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = dot(hash22(i + float2(0, 0)), f - float2(0, 0));
    float b = dot(hash22(i + float2(1, 0)), f - float2(1, 0));
    float c = dot(hash22(i + float2(0, 1)), f - float2(0, 1));
    float d = dot(hash22(i + float2(1, 1)), f - float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

fragment float4 karaoke_bg_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> albumArt [[texture(0)]],
    constant KaraokeBgParams &params [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 warpUV = in.uv * 3.0 + float2(params.time * 0.05, params.time * 0.03);
    float2 offset = float2(valueNoise(warpUV), valueNoise(warpUV + float2(7.3, 2.1))) * params.warpIntensity * 0.08;
    float2 sampleUV = clamp(in.uv + offset, 0.0, 1.0);
    float4 color = float4(0);
    for (int i = 0; i < 8; i++) {
        float angle = (float(i) / 8.0) * 6.28318;
        color += albumArt.sample(s, sampleUV + float2(cos(angle), sin(angle)) * params.blurRadius);
    }
    return color / 8.0;
}

// MARK: - Apple Music Multi-Pass Fluid Mesh Pipeline (Spatial Color Lobes + Kawase Blur)

struct FluidComposeParams {
    float time;
    float crossfade;      // 0 = oldTex, 1 = newTex
    float aspectRatio;    // viewport width / height
    float saturation;     // ~1.62 for vibrant Apple Music chroma
    float maxLuminance;   // upper luminance knee so white lyrics always pop
    float padding0;
    float padding1;
    float padding2;
};

struct KawaseParams {
    float2 texelSize;
    float offset;
    float padding;
};

struct PresentParams {
    float time;
    float vignetteStrength;
    float dimAmount;
    float padding;
};

static inline float2 rotate2D(float2 p, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return float2(p.x * c - p.y * s, p.x * s + p.y * c);
}

static inline float3 sampleBlendedArtwork(
    texture2d<float> prevTex,
    texture2d<float> currTex,
    sampler s,
    float2 uv,
    float mixFactor
) {
    float2 wrapped = abs(fract(uv * 0.5 + 0.5) * 2.0 - 1.0);
    float3 a = prevTex.sample(s, wrapped).rgb;
    float3 b = currTex.sample(s, wrapped).rgb;
    return mix(a, b, mixFactor);
}

static inline float2 radialTwist(float2 p, float strength, float radius) {
    float dist = length(p);
    float factor = exp(-dist * dist / max(radius * radius, 0.01));
    return rotate2D(p, strength * factor);
}

fragment float4 am_fluid_compose_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> prevArt [[texture(0)]],
    texture2d<float> currArt [[texture(1)]],
    constant FluidComposeParams &params [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);

    float t = params.time;
    float2 uv = in.uv;
    float2 centered = uv - 0.5;
    centered.x *= params.aspectRatio;

    // 4 broad, softly overlapping spatial lobes producing Apple Music's seamless large-scale
    // atmospheric color pools rather than small patchy blotches.
    float2 lobe0 = float2(0.24 + 0.24 * sin(t * 0.16), 0.22 + 0.20 * cos(t * 0.13));
    float2 lobe1 = float2(0.76 + 0.20 * cos(t * 0.14), 0.28 + 0.22 * sin(t * 0.18));
    float2 lobe2 = float2(0.28 + 0.24 * cos(t * 0.12 + 1.4), 0.78 + 0.18 * sin(t * 0.15));
    float2 lobe3 = float2(0.74 + 0.22 * sin(t * 0.13 + 2.3), 0.76 + 0.20 * cos(t * 0.16));

    float w0 = exp(-dot(uv - lobe0, uv - lobe0) * 2.1);
    float w1 = exp(-dot(uv - lobe1, uv - lobe1) * 2.0);
    float w2 = exp(-dot(uv - lobe2, uv - lobe2) * 2.1);
    float w3 = exp(-dot(uv - lobe3, uv - lobe3) * 2.2);
    float wSum = max(0.0001, w0 + w1 + w2 + w3);

    float2 p0 = rotate2D(radialTwist(centered * 0.52, 0.90 * sin(t * 0.12), 0.95), t * 0.10) + float2(0.32, 0.32);
    float2 p1 = rotate2D(radialTwist(centered * 0.48, -0.95 * cos(t * 0.11), 0.90), -t * 0.12 + 1.57) + float2(0.68, 0.34);
    float2 p2 = rotate2D(radialTwist(centered * 0.46, 0.85 * sin(t * 0.10 + 2.1), 0.95), t * 0.11 + 3.14) + float2(0.34, 0.68);
    float2 p3 = rotate2D(radialTwist(centered * 0.55, -0.80 * cos(t * 0.12 + 0.8), 1.00), -t * 0.09 + 4.71) + float2(0.68, 0.70);

    float3 c0 = sampleBlendedArtwork(prevArt, currArt, s, p0, params.crossfade);
    float3 c1 = sampleBlendedArtwork(prevArt, currArt, s, p1, params.crossfade);
    float3 c2 = sampleBlendedArtwork(prevArt, currArt, s, p2, params.crossfade);
    float3 c3 = sampleBlendedArtwork(prevArt, currArt, s, p3, params.crossfade);

    float3 color = (c0 * w0 + c1 * w1 + c2 * w2 + c3 * w3) / wSum;

    // Preserve rich color tone without over-saturating vivid red/blue covers into neon glow.
    float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    color = mix(float3(luma), color, params.saturation);
    color = max(color, 0.0);

    float maxC = max(color.r, max(color.g, color.b));
    float minC = min(color.r, min(color.g, color.b));
    float chroma = maxC - minC;
    if (chroma > 0.38) {
        float tame = clamp((chroma - 0.38) * 0.42, 0.0, 0.26);
        float neutral = mix(luma, maxC * 0.55, 0.45);
        color = mix(color, float3(neutral), tame);
    }

    color = pow(clamp(color, 0.0, 1.0), float3(1.18));
    color *= 0.78;

    float postMax = max(color.r, max(color.g, color.b));
    if (postMax > 0.54) {
        float targetPeak = 0.54 + (postMax - 0.54) * 0.16;
        color *= targetPeak / max(postMax, 0.0001);
    }
    float postLuma = dot(color, float3(0.2126, 0.7152, 0.0722));
    if (postLuma > params.maxLuminance) {
        float target = params.maxLuminance + (postLuma - params.maxLuminance) * 0.22;
        color *= target / max(postLuma, 0.0001);
    } else if (postLuma < 0.065) {
        color += float3(0.036, 0.038, 0.050) * (1.0 - postLuma / 0.065);
    }

    return float4(clamp(color, 0.0, 1.0), 1.0);
}

fragment float4 am_kawase_down_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> sourceTex [[texture(0)]],
    constant KawaseParams &params [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 halfPixel = params.texelSize * params.offset;

    float4 sum = sourceTex.sample(s, in.uv) * 4.0;
    sum += sourceTex.sample(s, in.uv - halfPixel);
    sum += sourceTex.sample(s, in.uv + halfPixel);
    sum += sourceTex.sample(s, in.uv + float2(halfPixel.x, -halfPixel.y));
    sum += sourceTex.sample(s, in.uv - float2(halfPixel.x, -halfPixel.y));
    return sum * 0.125;
}

fragment float4 am_kawase_up_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> sourceTex [[texture(0)]],
    constant KawaseParams &params [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 hp = params.texelSize * params.offset;

    float4 sum = float4(0.0);
    sum += sourceTex.sample(s, in.uv + float2(-hp.x * 2.0, 0.0));
    sum += sourceTex.sample(s, in.uv + float2(-hp.x,  hp.y)) * 2.0;
    sum += sourceTex.sample(s, in.uv + float2(0.0,    hp.y * 2.0));
    sum += sourceTex.sample(s, in.uv + float2( hp.x,  hp.y)) * 2.0;
    sum += sourceTex.sample(s, in.uv + float2( hp.x * 2.0, 0.0));
    sum += sourceTex.sample(s, in.uv + float2( hp.x, -hp.y)) * 2.0;
    sum += sourceTex.sample(s, in.uv + float2(0.0,   -hp.y * 2.0));
    sum += sourceTex.sample(s, in.uv + float2(-hp.x, -hp.y)) * 2.0;
    return sum / 12.0;
}

fragment float4 am_present_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> blurredTex [[texture(0)]],
    constant PresentParams &params [[buffer(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 color = blurredTex.sample(s, in.uv).rgb;

    // Subtle Apple Music vertical gradient: richer upper canvas gently grounding darker toward the bottom controls.
    float verticalDepth = mix(1.0, 0.68, smoothstep(0.18, 1.0, in.uv.y));
    float topSoft = mix(0.88, 1.0, smoothstep(0.0, 0.16, in.uv.y));
    float shade = mix(1.0, verticalDepth * topSoft, 0.65 + params.vignetteStrength * 0.6);
    color *= shade * (1.0 - params.dimAmount);

    // Triangular dithering eliminates 8-bit OLED banding on dark smooth gradients.
    float2 seed = in.position.xy + fract(params.time) * 17.0;
    float n1 = fract(sin(dot(seed, float2(12.9898, 78.233))) * 43758.5453);
    float n2 = fract(sin(dot(seed + 1.37, float2(39.3468, 11.135))) * 24634.6345);
    float dither = (n1 + n2 - 1.0) / 255.0;

    return float4(clamp(color + dither, 0.0, 1.0), 1.0);
}

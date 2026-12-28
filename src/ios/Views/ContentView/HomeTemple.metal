#include <metal_stdlib>
using namespace metal;

struct TempleDot {
    float4 position [[position]];
    float diameter [[point_size]];
    float4 ink;
    float3 profile; // radius, Gaussian standard deviation, half extent in points
};

vertex TempleDot psycheTempleParticles(uint index [[vertex_id]],
                                       device const float4 *points [[buffer(0)]],
                                       constant float4 *frame [[buffer(1)]]) {
    const float4 viewport = frame[0];
    const float4 tint = frame[1];
    const float4 particle = points[index];
    float2 offset = 0.0f;
    // Tap nearby points simultaneously. Distance only attenuates momentum,
    // so no travelling wave or moving light crosses the façade.
    const float reach = clamp(viewport.x * 0.16f, 54.0f, 74.0f);
    for (uint i = 0; i < uint(tint.w); ++i) {
        float4 tap = frame[2 + i];
        float2 delta = particle.xy - tap.xy;
        float d2 = dot(delta, delta);
        if (d2 >= reach * reach) continue;
        float distance = sqrt(d2);
        // Stable per-point scatter gives each dot its own direction and speed.
        // Every tap starts from the rest position, so taps can overlap.
        float3 seed = fract(float3(particle.xy, float(index)) * float3(0.1031f, 0.1137f, 0.1379f) + tap.w);
        seed += dot(seed, seed.yzx + 19.19f);
        float3 random = fract((seed.xxy + seed.yzz) * seed.zyx);
        float2 radial = delta / max(distance, 0.1f);
        float2 drift = 2.0f * random.xy - 1.0f;
        float2 velocity = radial * (8.0f + 10.0f * random.z) + drift * 3.8f;
        float falloff = 1.0f - distance / reach;
        float age = tap.z * (6.4f + 4.8f * random.x);
        float motion = age * exp(1.0f - age) * (1.0f - smoothstep(0.62f, 1.0f, tap.z));
        offset += velocity * (falloff * falloff * motion);
    }
    // Soft saturation avoids piling rapid taps against a hard circular edge.
    offset *= rsqrt(1.0f + dot(offset, offset) / (24.0f * 24.0f));
    float2 pos = particle.xy + offset;
    float blur = smoothstep(viewport.w, viewport.w + 62.0f, particle.y);
    float radius = particle.z;
    float sigma = blur * 4.25f;
    float extent = radius + 1.0f / viewport.z + sigma * 2.75f;
    float opacity = particle.w * (tint.x > 0.9f ? 0.76f : 0.65f)
                  * (1.0f - 0.68f * blur);
    TempleDot out;
    out.position = float4(pos / viewport.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    out.diameter = extent * 2.0f * viewport.z;
    out.ink = float4(tint.xyz, opacity);
    out.profile = float3(radius, sigma, extent);
    return out;
}

// Both fields use point sprites in the same premultiplied-alpha pipeline.
// Each butterfly record contains the original artwork dot and a seeded
// outward trajectory. There is no constant screen-space drift.
vertex TempleDot psycheLaunchParticles(uint index [[vertex_id]],
                                       device const float4 *points [[buffer(0)]],
                                       constant float4 *frame [[buffer(1)]]) {
    float4 viewport = frame[0];
    float4 point = points[2 * index];
    float4 flight = points[2 * index + 1];
    float t = viewport.w;
    float k = smoothstep(0.095f + flight.z * 0.21f, 0.85f + flight.z * 0.15f, t);
    float2 xy = point.xy + flight.xy * k;
    float glint = (1.0f - smoothstep(0.0f, 0.16f, abs(length(point.xy) / 82.0f - 2.1f * t)))
                * smoothstep(0.0f, 0.075f, t);
    float radius = point.z * (1.0f + glint * 0.25f) * (1.0f - 0.36f * k);
    float extent = radius + 1.0f / viewport.z;
    float3 base = flight.w > 0.72f ? frame[2].rgb : frame[1].rgb;
    TempleDot out;
    out.position = float4(xy / viewport.xy * float2(2.0f, -2.0f), 0.0f, 1.0f);
    out.diameter = 2.0f * extent * viewport.z;
    out.ink = float4(mix(base, frame[3].rgb, glint),
                     point.w * (1.0f - smoothstep(0.05f, 0.98f, k)));
    out.profile = float3(radius, 0.0f, extent);
    return out;
}

fragment half4 psycheTempleDot(TempleDot in [[stage_in]], float2 uv [[point_coord]]) {
    float radius = in.profile.x;
    float sigma = in.profile.y;
    float d = length((uv - 0.5f) * 2.0f * in.profile.z);
    float aa = max(fwidth(d) * 0.55f, 0.12f);
    float crisp = 1.0f - smoothstep(radius - aa, radius + aa, d);
    if (sigma <= 0.001f) {
        float alpha = saturate(in.ink.a * crisp);
        return half4(half3(in.ink.rgb * alpha), half(alpha));
    }
    // Broaden each dot's footprint while preserving its integrated intensity.
    // Only the background blurs, so list text and avatars always stay sharp.
    float variance = radius * radius * 0.5f + sigma * sigma;
    float gaussian = 0.5f * radius * radius / variance * exp(-0.5f * d * d / variance);
    float a = saturate(in.ink.a * mix(crisp, gaussian, smoothstep(0.0f, 1.2f, sigma)));
    return half4(half3(in.ink.rgb * a), half(a));
}

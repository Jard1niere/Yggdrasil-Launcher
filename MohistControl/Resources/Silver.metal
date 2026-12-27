#include <metal_stdlib>
using namespace metal;

// Test the procedural silhouette at each MSAA sample, including transparent edges.
struct Segment {
    float4 position [[position]];
    float2 plane [[sample_perspective]];
    float4 a [[flat]];
    float4 b [[flat]];
    float4 tangentA [[flat]];
    float4 tangentB [[flat]];
};

vertex Segment strandVertex(uint vertexID [[vertex_id]], uint segment [[instance_id]],
                             device const float4 *points [[buffer(0)]], constant uint &intervals [[buffer(1)]]) {
    const float2 corners[] = { {0,0}, {1,0}, {0,1}, {1,1} };
    uint start = (segment / intervals) * (intervals + 1);
    uint end = start + intervals;
    uint index = segment + segment / intervals;
    float4 a = points[index], b = points[index + 1];
    bool closed = distance(points[start], points[end]) < 0.001;
    float4 previous = index > start ? points[index - 1] : (closed ? points[end - 1] : 2.0 * a - b);
    float4 next = index + 1 < end ? points[index + 2] : (closed ? points[start + 1] : 2.0 * b - a);
    float2 lo = min(a.xy - a.w, b.xy - b.w);
    float2 hi = max(a.xy + a.w, b.xy + b.w);
    float2 xy = mix(lo, hi, corners[vertexID]);
    return {float4(xy / 105.0, 0.5, 1.0), xy, a, b, (b - previous) * 0.5, (next - a) * 0.5};
}

struct Surface {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

fragment Surface strandFragment(Segment in [[stage_in]]) {
    float4 axis = in.b - in.a;
    float2 v = in.plane - in.a.xy;
    float l = dot(axis.xy, axis.xy) - axis.w * axis.w;
    float k = dot(v,axis.xy) + in.a.w * axis.w;
    float dz = axis.z;
    float h = in.a.w * in.a.w - dot(v, v);
    float t = 0.0;
    if (l > 0.0001) {
        float top = max(0.0, (h * l + k * k) / (l + dz * dz));
        t = saturate((k + dz * sqrt(top)) / l);
    } else if (2.0 * k > l) {
        t = 1.0;
    }
    float4 s = in.a + axis * t;
    float2 diff = in.plane - s.xy;
    float z2 = s.w * s.w - dot(diff, diff);
    if (s.w < 0.012 || z2 <= 0.0) discard_fragment();
    float z = sqrt(z2);
    float3 n = float3(diff, z) / s.w;
    // Reproject the radial normal onto the smoothly varying tangent. The
    // radius derivative supplies the slope of tapered strands. End caps keep
    // their spherical normals outside the tangent plane.
    float4 tangent = mix(in.tangentA, in.tangentB, t);
    float speed = length(tangent.xyz);
    if (speed > abs(tangent.w) + 0.0001) {
        float3 direction = tangent.xyz / speed;
        float slope = tangent.w / speed;
        float3 radial = n - direction * dot(n, direction);
        float3 smooth = radial * sqrt((1.0 - slope * slope) / max(dot(radial, radial), 0.0001)) - direction * slope;
        float cap = smoothstep(0.04, 0.18, abs(dot(n, direction) + slope));
        n = normalize(mix(smooth, n, cap));
    }
    float3 r = reflect(float3(0.0, 0.0, -1.0), n);
    float band = r.y + r.x * 0.25 - 0.002 * in.plane.x;
    float metal = 0.05 + 0.25 * (r.z + 1.0) + 0.43 * smoothstep(-0.08, 0.82, band);
    metal *= 1.0 - 0.95 * smoothstep(-0.4, -0.17, band) * (1.0 - smoothstep(0.08, 0.19, band));
    metal += 0.62 * smoothstep(0.4, 0.48, band) * (1.0 - smoothstep(0.55, 0.82, band));
    metal += 0.52 * smoothstep(-0.97, -0.7, band) * (1.0 - smoothstep(-0.53, -0.42, band));
    metal *= 1.0 - 0.88 * smoothstep(0.62, 0.92, r.z + 0.36 * r.x);
    metal += 0.59 * (1.0 - smoothstep(0.018, 0.095, abs(band + 0.20)));
    metal += 0.89 * (1.0 - smoothstep(0.07, 0.19, abs(r.x + 0.56 * r.z - 0.24 * r.y)));
    metal += 0.62 * smoothstep(0.85, 0.97, r.x + 0.2 * r.y);
    float depth = s.z + z;
    float light = 0.016 + 0.87 * metal + 0.12 * max(0.0,dot(n,float3(-0.43,0.85,0.31)));
    light *= 0.70 + 0.30 * smoothstep(-20.0, 17.0, depth);
    light += 0.31 * pow(saturate(1.0 - n.z), 3.0);
    return {float4(float3(saturate(light)), 1.0), 0.5 - depth * 0.004};
}

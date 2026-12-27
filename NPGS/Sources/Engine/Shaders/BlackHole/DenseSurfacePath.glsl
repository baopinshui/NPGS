#ifndef NPGS_DENSE_SURFACE_PATH
#define NPGS_DENSE_SURFACE_PATH

// 同一个 RK 连续读出同时决定表面交点和体积积分的外部光段。
struct DenseSurfacePath
{
    vec4 A, B, C, D;
    float Limit;
    bool Active;
    bool Outside;
    bool Hit;
};
DenseSurfacePath DensePath;

vec4 DensePathPoint(float t)
{
    return ((DensePath.A * t + DensePath.B) * t + DensePath.C) * t + DensePath.D;
}

vec4 DensePathTangent(float t)
{
    return (3.0 * DensePath.A * t + 2.0 * DensePath.B) * t + DensePath.C;
}

float DensePathSurfaceValue(float t, vec3 scale)
{
    vec3 p = DensePathPoint(t).xyz * scale;
    return dot(p, p) - 1.0;
}

float DensePathSurfaceRoot(float radius, float spin)
{
    vec3 scale = vec3(inversesqrt(radius * radius + spin * spin), 1.0 / radius,
        inversesqrt(radius * radius + spin * spin));
    float first = DensePathSurfaceValue(0.0, scale);
    float last = DensePathSurfaceValue(1.0, scale);
    DensePath.Outside = first >= 0.0;
    float lo = 0.0, hi = 1.0;
    if (first > 0.0 && last > 0.0)
    {
        // 掠过表面时两端都在外侧，先求该步曲线的径向极小值。
        vec3 p = DensePath.D.xyz * scale;
        vec3 chord = (DensePathPoint(1.0).xyz - DensePath.D.xyz) * scale;
        float t = dot(chord, chord) > 0.0 ? clamp(-dot(p, chord) / dot(chord, chord), 0.0, 1.0) : 0.0;
        for (int i = 0; i < 4; ++i)
        {
            p = DensePathPoint(t).xyz * scale;
            vec3 v = DensePathTangent(t).xyz * scale;
            vec3 a = (6.0 * DensePath.A.xyz * t + 2.0 * DensePath.B.xyz) * scale;
            float curvature = dot(v, v) + dot(p, a);
            if (curvature <= 0.0) break;
            t = clamp(t - dot(p, v) / curvature, 0.0, 1.0);
        }
        if (DensePathSurfaceValue(t, scale) > 0.0) return -1.0;
        hi = t;
    }
    else if (first < 0.0 && last < 0.0) return -1.0;
    if (first == 0.0) return 0.0;

    vec2 seeds = IntersectKerrEllipsoid(DensePath.D.xyz,
        DensePathPoint(1.0).xyz - DensePath.D.xyz, radius, spin);
    float t = DensePath.Outside ? min(seeds.x, seeds.y) : max(seeds.x, seeds.y);
    if (!(t > lo && t < hi)) t = 0.5 * (lo + hi);
    for (int i = 0; i < 10; ++i)
    {
        vec3 p = DensePathPoint(t).xyz * scale;
        float f = dot(p, p) - 1.0;
        if (abs(f) < 2e-7) return t;
        if ((f > 0.0) == DensePath.Outside) lo = t;
        else hi = t;
        float derivative = 2.0 * dot(p, DensePathTangent(t).xyz * scale);
        float next = t - f / derivative;
        t = next > lo && next < hi ? next : 0.5 * (lo + hi);
    }
    return 0.5 * (lo + hi);
}

bool PrepareDenseSurfacePath(vec4 start, vec4 end, vec4 startP, vec4 endP,
    float parameter, float spin, float charge, float side, bool outgoing)
{
    DensePath.Limit = 1.0;
    DensePath.Outside = true;
    KerrGeometry g0, g1;
    ComputeGeometryScalars(start.xyz, spin, charge, 1.0, side, outgoing, g0);
    ComputeGeometryScalars(end.xyz, spin, charge, 1.0, side, outgoing, g1);
    vec4 v0 = RaiseIndex(startP, g0) * parameter;
    vec4 v1 = RaiseIndex(endP, g1) * parameter;
    DensePath.A = 2.0 * (start - end) + v0 + v1;
    DensePath.B = 3.0 * (end - start) - 2.0 * v0 - v1;
    DensePath.C = v0;
    DensePath.D = start;
    if (side * iDensestarsurfaceR < 0.0) return false;
    float root = DensePathSurfaceRoot(abs(iDensestarsurfaceR), spin);
    if (root < 0.0) return false;
    vec4 hit = DensePathPoint(root);
    float omega = spin / (iDensestarsurfaceR * iDensestarsurfaceR + spin * spin);
    vec4 velocity = vec4(omega * vec3(hit.z, 0.0, -hit.x), 1.0);
    float energy = -dot(mix(startP, endP, root), velocity);
    if (energy * MaterialObserverEnergy() < 0.0 && iWhitehole == 0) return false;
    DensePath.Limit = root;
    return true;
}

#endif

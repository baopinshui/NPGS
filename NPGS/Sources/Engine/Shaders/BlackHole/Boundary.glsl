#ifndef NPGS_BLACK_HOLE_BOUNDARY
#define NPGS_BLACK_HOLE_BOUNDARY

struct BlackHoleBoundary
{
    vec3 Offset;
    float Radius;
};

// |x+s*d|²=(R+s*dR)²；两个根按进入、离开排列，也保留整段穿球的情况。
bool BlackHoleBoundaryRoots(BlackHoleBoundary start, BlackHoleBoundary delta, out vec2 roots)
{
    float a = dot(delta.Offset, delta.Offset) - delta.Radius * delta.Radius;
    float b = dot(start.Offset, delta.Offset) - start.Radius * delta.Radius;
    float c = dot(start.Offset, start.Offset) - start.Radius * start.Radius;
    if (abs(a) < 1e-6 * max(dot(delta.Offset, delta.Offset), delta.Radius * delta.Radius))
    {
        if (b == 0.0) return false;
        float root = -0.5 * c / b;
        roots = b < 0.0 ? vec2(root, 1e30) : vec2(-1e30, root);
        return true;
    }
    vec3 radial = start.Radius * delta.Offset - delta.Radius * start.Offset;
    vec3 transverse = cross(start.Offset, delta.Offset);
    float discriminant = dot(radial, radial) - dot(transverse, transverse);
    if (!(discriminant >= 0.0) || a == 0.0) return false;
    float root = sqrt(discriminant);
    float q = -b - (b < 0.0 ? -root : root);
    roots = q == 0.0 ? vec2(-b / a)
        : (b < 0.0 ? vec2(c / q, q / a) : vec2(q / a, c / q));
    return true;
}

float BlackHoleBoundaryFraction(BlackHoleBoundary start, BlackHoleBoundary end)
{
    BlackHoleBoundary delta = BlackHoleBoundary(end.Offset - start.Offset, end.Radius - start.Radius);
    vec2 roots;
    if (BlackHoleBoundaryRoots(start, delta, roots)) return clamp(roots.y, 0.0, 1.0);
    return 1.0;
}


#endif

#ifndef NPGS_PLANET_COLUMN_INVERSE
#define NPGS_PLANET_COLUMN_INVERSE

#ifdef __cplusplus
namespace Npgs::PlanetOptics
{
#define PLANET_INVERSE_INLINE inline
#else
#define PLANET_INVERSE_INLINE
#endif

PLANET_INVERSE_INLINE float PlanetColumnLogRatio(float first, float last)
{
    float change = (first - last) / last;
    return abs(change) < 0.001f
        ? change * (1.0f - change * (0.5f - change / 3.0f)) : log(first / last);
}

// The outward tail has d(-log tail)/ds=1/Q(s), where Q excludes local density.
// Its initial curvature is (1-mu*Q/H)/Q^2. Solve in local metres, not a CDF
// obtained by subtracting nearly equal columns on the dilute side of a chord.
PLANET_INVERSE_INLINE vec2 PlanetInverseTailKnown(float radius, float altitude, float along,
    float height, float logarithmicDrop, float initialColumn)
{
    float r = radius + altitude;
    float curvature = max(0.0f, 1.0f - (along / r) * (initialColumn / height));
    float distance = initialColumn * (2.0f * logarithmicDrop)
        / (1.0f + sqrt(1.0f + 2.0f * curvature * logarithmicDrop));
    // -1 <= Q'(s) <= 0 brackets the distance by Q0*(1-exp(-t)) and Q0*t.
    // Their midpoint has absolute normalized error <= t^2/4. Below 1e-3
    // this is <2.5e-7, without differencing quantized LUT values in Newton.
    if (logarithmicDrop < 0.001f)
        distance = initialColumn * logarithmicDrop
            * (1.0f - logarithmicDrop * (0.25f - logarithmicDrop / 12.0f));
    for (int iteration = 0; iteration < (logarithmicDrop < 0.001f ? 0 : 4); ++iteration)
    {
        float square = distance * (2.0f * along + distance);
        float delta = square / (sqrt(r * r + square) + r);
        float column = PlanetOutwardLookup(r + delta, height, (along + distance) / (r + delta));
        float value = delta / height + PlanetColumnLogRatio(initialColumn, column);
        distance += (logarithmicDrop - value) * column;
    }
    float square = distance * (2.0f * along + distance);
    float delta = square / (sqrt(r * r + square) + r);
    return vec2(distance, delta);
}

PLANET_INVERSE_INLINE vec2 PlanetInverseTail(float radius, float altitude, float along,
    float height, float logarithmicDrop)
{
    float r = radius + altitude;
    return PlanetInverseTailKnown(radius, altitude, along, height, logarithmicDrop,
        PlanetOutwardLookup(r, height, along / r));
}

#ifdef __cplusplus
}
#endif
#undef PLANET_INVERSE_INLINE
#endif

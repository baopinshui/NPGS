#ifndef NPGS_PLANET_CLOUD_COLUMN
#define NPGS_PLANET_CLOUD_COLUMN
#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetCloud
{
using glm::vec2;
using glm::vec3;
using glm::max;
using glm::min;
using glm::clamp;
using std::sqrt;
#define PLANET_COLUMN_INLINE inline
#else
#define PLANET_COLUMN_INLINE
#endif

// One half of a cloud shell in density-space metres. The impact altitude is
// measured from the reference ellipsoid. Keep the short span separately from
// the large closest-point coordinate; do not subtract two rounded endpoints.
// Return (inner z, span, inner altitude); an empty shell has zero span.
PLANET_COLUMN_INLINE vec3 PlanetCloudColumnGeometry(float radius, float impactAltitude,
    float bottom, float top)
{
    if (!(top > impactAltitude && top > bottom)) return vec3(0.0f);
    float lower = max(bottom, impactAltitude);
    float inner = sqrt((lower - impactAltitude) * (2.0f * radius + lower + impactAltitude));
    float outer = sqrt((top - impactAltitude) * (2.0f * radius + top + impactAltitude));
    float span = (top - lower) * (2.0f * radius + top + lower) / (outer + inner);
    return vec3(inner, span, lower);
}

PLANET_COLUMN_INLINE float PlanetCloudColumnHeightOffset(float radius, vec3 column, float coordinate)
{
    float advance = column.y * coordinate;
    float squareDifference = advance * (2.0f * column.x + advance);
    float lowerRadius = radius + column.z;
    return squareDifference / (sqrt(lowerRadius * lowerRadius + squareDifference) + lowerRadius);
}

PLANET_COLUMN_INLINE float PlanetCloudColumnCoordinate(float radius, vec3 column, float heightAboveLower)
{
    if (heightAboveLower <= 0.0f) return 0.0f;
    float squareDifference = heightAboveLower * (2.0f * (radius + column.z) + heightAboveLower);
    float z = sqrt(column.x * column.x + squareDifference);
    float advance = squareDifference / (z + column.x);
    return min(1.0f, advance / column.y);
}

// Cumulative optical columns are monotone. Limit only the reconstructed
// slopes, never the physical density or the integrated mass at the knots.
PLANET_COLUMN_INLINE vec2 PlanetCloudColumnSlopes(float difference, vec2 endpointSlopes)
{
    if (!(difference > 0.0f)) return vec2(0.0f);
    vec2 scaled = endpointSlopes / difference;
    float square = scaled.x * scaled.x + scaled.y * scaled.y;
    if (square > 9.0f) endpointSlopes *= 3.0f / sqrt(square);
    return endpointSlopes;
}

PLANET_COLUMN_INLINE float PlanetCloudColumnCubic(float first, float last, vec2 slopes, float u)
{
    float difference = last - first;
    slopes = PlanetCloudColumnSlopes(difference, slopes);
    // Relative form preserves a short segment without subtracting large
    // weighted cumulative values. Each query chooses the nearest ray end.
    return first + u * (slopes.x + u * (3.0f * difference - 2.0f * slopes.x - slopes.y
        + u * (slopes.x + slopes.y - 2.0f * difference)));
}

#ifdef __cplusplus
}
#endif
#undef PLANET_COLUMN_INLINE
#endif

#ifndef NPGS_PLANET_CLOUD_SHADOW_GEOMETRY
#define NPGS_PLANET_CLOUD_SHADOW_GEOMETRY
#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetCloud
{
using glm::vec2;
using glm::min;
using std::sqrt;
using std::sinh;
using std::asinh;
using std::sin;
using std::asin;
#define PLANET_SHADOW_INLINE inline
#else
#define PLANET_SHADOW_INLINE
#endif

// Interior impact lines and the thin tangent annulus have separate charts.
// Uniform projected x/y samples cannot resolve a shell with thickness << R.
// Return impact altitude and transverse radius without subtracting two radii.
PLANET_SHADOW_INLINE vec2 PlanetShadowImpact(float radius,vec2 heights,float row,int rows)
{
    float halfRows=float(rows/2);
    if(row>=halfRows)
    {
        float altitude=heights.x+(heights.y-heights.x)*(row-halfRows)/(halfRows-1.0f);
        return vec2(altitude,radius+altitude);
    }
    float inner=radius+heights.x;
    float cosine=row==halfRows-1.0f ? 1.0f : sin(1.570796326794897f*row/(halfRows-1.0f));
    float sine=sqrt((1.0f-cosine)*(1.0f+cosine));
    return vec2(heights.x-inner*cosine*cosine/(1.0f+sine),inner*sine);
}

PLANET_SHADOW_INLINE float PlanetShadowImpactCoordinate(float radius,vec2 heights,float altitude,int rows)
{
    float halfRows=float(rows/2);
    if(altitude>=heights.x)
        return halfRows+(halfRows-1.0f)*(altitude-heights.x)/(heights.y-heights.x);
    float inner=radius+heights.x;
    float cosine=sqrt((heights.x-altitude)*(2.0f*radius+heights.x+altitude))/inner;
    return (halfRows-1.0f)*asin(min(1.0f,cosine))*0.6366197723675813f;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_SHADOW_INLINE
#endif

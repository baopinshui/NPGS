#ifndef NPGS_PLANET_FAR_BOUND
#define NPGS_PLANET_FAR_BOUND
#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::PlanetPhotometry
{
using glm::vec3;using glm::vec4;using glm::max;using glm::min;using glm::abs;
#define PLANET_FAR_BOUND_INLINE inline
#else
#define PLANET_FAR_BOUND_INLINE
#endif
// Componentwise envelope of the shared far Lambert, Rayleigh and water estimate.
PLANET_FAR_BOUND_INLINE vec3 PlanetFarMaterialEnvelope(vec4 shape,vec4 geometry,vec4 ground,vec4 chemistry)
{
    float ratio=shape.y+geometry.y;
    float square=ratio*ratio;
    float projected=max(1.0f,ratio);
    float depolarization=chemistry.y;
    float phaseArea=(3.0f/32.0f)*max(1.0f+3.0f*depolarization,2.0f+2.0f*depolarization)
        /(1.0f+2.0f*depolarization);
    float minimumSupport=min(1.0f,square);
    float mirror=0.25f*square/(minimumSupport*minimumSupport);
    return projected*((2.0f/3.0f)*abs(vec3(ground))+vec3(phaseArea))+vec3(mirror);
}
#ifdef __cplusplus
}
#endif
#undef PLANET_FAR_BOUND_INLINE
#endif

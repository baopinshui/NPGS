#ifndef NPGS_PLANET_UNIFORM_SOURCE
#define NPGS_PLANET_UNIFORM_SOURCE
#include "PlanetLayerStack.h"

#ifdef __cplusplus
namespace Npgs::PlanetCloud
{
#define PLANET_UNIFORM_INLINE inline
#else
#define PLANET_UNIFORM_INLINE
#endif

// Hemispheric source per unit optical depth, constant in a slab. Factoring
// tanh(kD/2)/k removes both conservative and zero-thickness singularities.
PLANET_UNIFORM_INLINE PlanetLayerResponse PlanetUniformLayerLoss(float depth, float albedo, float absorption,
    float asymmetry, float sourceUp, float sourceDown)
{
    vec2 diffuse = PlanetDiffuseLayerLoss(depth, albedo, absorption, asymmetry);
    float transport = absorption + albedo * (1.0f - asymmetry);
    float z = sqrt(absorption * transport) * depth;
    float width;
    if (z < 0.01f)
        width = depth * (1.0f - z*z*(1.0f/3.0f - 2.0f*z*z/15.0f));
    else
    {
        float decay = exp(-2.0f*z);
        width = (1.0f-decay) / ((1.0f+decay)*sqrt(absorption*transport));
    }
    float symmetric = width / (2.0f*(1.0f+absorption*width));
    float antisymmetric = width / (2.0f*(1.0f+transport*width));
    float same = symmetric + antisymmetric;
    float cross = symmetric - antisymmetric;
    PlanetLayerResponse result;
    result.Transmission = diffuse.y;
    result.AbsorptionTop = result.AbsorptionBottom = PlanetDiffuseAbsorptionLoss(depth,albedo,absorption,asymmetry);
    result.SourceUp = same*sourceUp + cross*sourceDown;
    result.SourceDown = cross*sourceUp + same*sourceDown;
    return result;
}

PLANET_UNIFORM_INLINE PlanetLayerResponse PlanetUniformLayer(float depth, float albedo,
    float asymmetry, float sourceUp, float sourceDown)
{
    return PlanetUniformLayerLoss(depth,albedo,1.0f-albedo,asymmetry,sourceUp,sourceDown);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_UNIFORM_INLINE
#endif

#ifndef NPGS_PLANET_CLOUD_LOCAL_RESPONSE
#define NPGS_PLANET_CLOUD_LOCAL_RESPONSE
#include "PlanetBeamClosed.h"
#include "PlanetLayerStack.h"

#ifdef __cplusplus
namespace Npgs::PlanetCloud
{
#define PLANET_LOCAL_CLOUD_INLINE inline
#else
#define PLANET_LOCAL_CLOUD_INLINE
#endif

// Local homogeneous transport closure, not a global atmosphere model.
// Optical depths are measured along the local isodensity normal. The beam
// energy is specified at the illuminated outer boundary, before cloud loss.
PLANET_LOCAL_CLOUD_INLINE PlanetLayerResponse PlanetCloudBeamResponse(
    float depth, float albedo, float absorption, float asymmetry,
    float cosine, float upwardFraction, bool fromTop)
{
    vec4 beam = PlanetBeamLayerClosedLoss(depth, albedo, absorption, asymmetry,
        cosine, fromTop ? upwardFraction : 1.0f - upwardFraction);
    float loss = PlanetDiffuseAbsorptionLoss(depth, albedo, absorption, asymmetry);
    PlanetLayerResponse result;
    result.Transmission = beam.y;
    result.AbsorptionTop = result.AbsorptionBottom = loss;
    result.SourceUp = cosine * (fromTop ? beam.z : beam.w);
    result.SourceDown = cosine * (fromTop ? beam.w : beam.z);
    return result;
}

// Diffuse irradiance at the internal interface, per unit incident beam energy.
// This contains photons scattered at least once; a view integrator scattering
// it again produces order >=2. The direct beam is evaluated separately.
// Open top/bottom boundaries allow escape even for exactly conservative drops.
PLANET_LOCAL_CLOUD_INLINE vec2 PlanetCloudLocalDiffuse(float above, float below,
    float albedo, float absorption, float asymmetry, float cosine,
    float upwardFraction, bool fromTop)
{
    if (!(cosine > 0.0f && albedo > 0.0f)) return vec2(0.0f);
    PlanetLayerResponse top = PlanetCloudBeamResponse(above, albedo, absorption,
        asymmetry, cosine, upwardFraction, fromTop);
    PlanetLayerResponse bottom = PlanetCloudBeamResponse(below, albedo, absorption,
        asymmetry, cosine, upwardFraction, fromTop);
    float transmission = exp(-(fromTop ? above : below) / cosine);
    if (fromTop)
    {
        bottom.SourceUp *= transmission;
        bottom.SourceDown *= transmission;
    }
    else
    {
        top.SourceUp *= transmission;
        top.SourceDown *= transmission;
    }
    return PlanetLayerInterfaceFlux(top, bottom);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_LOCAL_CLOUD_INLINE
#endif

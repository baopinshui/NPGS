#ifndef NPGS_PLANET_LAYER_STACK
#define NPGS_PLANET_LAYER_STACK
#include "PlanetBeamTransport.h"

#ifdef __cplusplus
namespace Npgs::PlanetCloud
{
#define PLANET_STACK_INLINE inline
#else
#define PLANET_STACK_INLINE
#endif

struct PlanetLayerResponse
{
    float Transmission;
    float AbsorptionTop;
    float AbsorptionBottom;
    float SourceUp;
    float SourceDown;
};

// Store absorption and transmission instead of 1-reflectance. This retains
// the escape probability of a conservative cloud even when R rounds to one.
PLANET_STACK_INLINE float PlanetDiffuseAbsorptionLoss(float depth, float albedo, float absorption, float asymmetry)
{
    if (absorption == 0.0f) return 0.0f;
    float transport = absorption + albedo * (1.0f - asymmetry);
    float removed = PlanetBeamRemoved(2.0f * sqrt(absorption * transport) * depth);
    float z = sqrt(absorption / transport) * removed / (2.0f - removed);
    return 2.0f * z / (1.0f + z);
}

PLANET_STACK_INLINE float PlanetDiffuseAbsorption(float depth, float albedo, float asymmetry)
{
    return PlanetDiffuseAbsorptionLoss(depth, albedo, 1.0f-albedo, asymmetry);
}

PLANET_STACK_INLINE PlanetLayerResponse PlanetMakeLayerResponse(float depth, float albedo,
    float asymmetry, float incidenceCosine, float upwardFraction)
{
    vec4 beam = PlanetBeamLayer(depth, albedo, asymmetry, incidenceCosine, upwardFraction);
    float absorption = PlanetDiffuseAbsorption(depth, albedo, asymmetry);
    PlanetLayerResponse result;
    result.Transmission = beam.y;
    result.AbsorptionTop = result.AbsorptionBottom = absorption;
    result.SourceUp = beam.z;
    result.SourceDown = beam.w;
    return result;
}

PLANET_STACK_INLINE float PlanetLayerDenominator(PlanetLayerResponse top, PlanetLayerResponse bottom)
{
    float escapeTop = top.AbsorptionBottom + top.Transmission;
    float escapeBottom = bottom.AbsorptionTop + bottom.Transmission;
    return escapeTop + (1.0f - escapeTop) * escapeBottom;
}

// Arbitrary heterogeneous reciprocal layers. The bottom source already
// includes attenuation of its external illuminating beam through the top.
PLANET_STACK_INLINE PlanetLayerResponse PlanetJoinLayerResponses(PlanetLayerResponse top,
    PlanetLayerResponse bottom)
{
    float denominator = PlanetLayerDenominator(top, bottom);
    float reflectTop = 1.0f - (top.AbsorptionBottom + top.Transmission);
    float reflectBottom = 1.0f - (bottom.AbsorptionTop + bottom.Transmission);
    float topGain = top.Transmission / denominator;
    float bottomGain = bottom.Transmission / denominator;
    PlanetLayerResponse result;
    result.Transmission = topGain * bottom.Transmission;
    result.AbsorptionTop = top.AbsorptionTop + topGain
        * (bottom.AbsorptionTop + reflectBottom * top.AbsorptionBottom);
    result.AbsorptionBottom = bottom.AbsorptionBottom + bottomGain
        * (top.AbsorptionBottom + reflectTop * bottom.AbsorptionTop);
    result.SourceUp = top.SourceUp + topGain * (bottom.SourceUp + reflectBottom * top.SourceDown);
    result.SourceDown = bottom.SourceDown + bottomGain * (top.SourceDown + reflectTop * bottom.SourceUp);
    return result;
}

// Up/down diffuse irradiance at an internal interface. Multiplying its
// isotropic radiance by sigma_s produces second and higher scattering orders.
PLANET_STACK_INLINE vec2 PlanetLayerInterfaceFlux(PlanetLayerResponse top, PlanetLayerResponse bottom)
{
    float denominator = PlanetLayerDenominator(top, bottom);
    float reflectTop = 1.0f - (top.AbsorptionBottom + top.Transmission);
    float reflectBottom = 1.0f - (bottom.AbsorptionTop + bottom.Transmission);
    return vec2(bottom.SourceUp + reflectBottom * top.SourceDown,
        top.SourceDown + reflectTop * bottom.SourceUp) / denominator;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_STACK_INLINE
#endif

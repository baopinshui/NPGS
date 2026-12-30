#ifndef NPGS_PLANET_CLOUD_LAYER
#define NPGS_PLANET_CLOUD_LAYER

#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
layout(constant_id=6) const uint PlanetCloudGridFields=4u;
#else
const uint PlanetCloudGridFields=4u;
#endif
const bool PlanetHasWaterCloudPair=PlanetCloudGridFields==2u;

// On the selected finite-medium modules slot 7 is free.  The host
// verifies a giant with no linked ice.  Deep liquid, independent
// crystal and aerosol layers can all coexist in this variant.
#if defined(NPGS_PLANET_VIEW_CAPABILITY) && (defined(NPGS_PLANET_MEDIUM_PREPARE) || (defined(NPGS_PLANET_EARLY_FALLBACK) && defined(NPGS_PLANET_MATTE_LAYER)))
layout(constant_id=7) const bool PlanetIndependentGiant=false;
#else
const bool PlanetIndependentGiant=false;
#endif

// CachedGas is selected only for a hard surface with finite gas sources.
// Other consumers still query the material, including finite lensed paths.
#ifdef NPGS_PLANET_VOLUME_SPECIALIZATION
const bool PlanetMayHaveGiantClouds=!PlanetCachedGasOnly;
#else
const bool PlanetMayHaveGiantClouds=true;
#endif

struct PlanetCloudLayer
{
    vec4 Shape;
    vec4 Extinction;
    vec4 Scattering;
    vec4 Microphysics;
    uvec4 State;
    vec4 Dynamics;
};
layout(std430, set=0, binding=52) readonly buffer PlanetCloudBuffer { PlanetCloudLayer PlanetClouds[]; };
#endif

#ifndef NPGS_PLANET_CLOUD_LAYER
#define NPGS_PLANET_CLOUD_LAYER

#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
layout(constant_id=6) const uint PlanetCloudGridFields=4u;
#else
const uint PlanetCloudGridFields=4u;
#endif
const bool PlanetHasWaterCloudPair=PlanetCloudGridFields==2u;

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

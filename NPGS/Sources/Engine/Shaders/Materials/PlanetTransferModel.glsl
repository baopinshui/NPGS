#ifndef NPGS_PLANET_TRANSFER_MODEL
#define NPGS_PLANET_TRANSFER_MODEL
#include "PlanetTransferGeometry.h"

// Canonical spherical density coordinates. The lower opaque bound moves the
// origin of altitude, while the exponential coefficients retain physical density.
PlanetData PlanetTransferModel(PlanetData planet)
{
    float lower = PlanetOpaqueHeight(planet);
    vec3 density = PlanetDensity(planet, lower);
    float metric = 0.5 * (1.0 + planet.Shape.y);
    planet.Shape.x += lower;
    planet.Shape.z -= lower;
    planet.Shape.w = planet.Shape.x;
    planet.Rayleigh.rgb *= density.x * metric;
    planet.MieScattering.rgb *= density.y * metric;
    planet.MieExtinction.rgb *= density.y * metric;
    planet.Absorption.rgb *= density.z * metric;
    planet.Terrain = vec4(0.0);
    planet.TerrainBounds = vec4(0.0);
    return planet;
}
#endif

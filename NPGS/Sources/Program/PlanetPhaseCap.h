#pragma once
#include "PlanetDropletTable.h"
#include "PlanetPhaseIntegral.h"

namespace Npgs::World
{
inline glm::dvec3 PlanetPhaseCapMass(const FPlanetDropletTable& Table, unsigned Model,
    double CenterAngle, double CapRadius)
{
    unsigned Base = Model * PlanetDropletStride;
    return IntegratePlanetPhaseCap(std::span(Table.Values.data() + Base + 3, PlanetDropletAngles),
        glm::dvec3(Table.Values[Base + 2]), CenterAngle, CapRadius);
}
}

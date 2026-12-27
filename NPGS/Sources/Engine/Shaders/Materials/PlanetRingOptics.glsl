#ifndef NPGS_PLANET_RING_OPTICS
#define NPGS_PLANET_RING_OPTICS
#include "PlanetRingGeometry.h"

PlanetRingSegments PlanetRingIntervals(PlanetData planet, vec3 position, vec3 positionLow, vec3 direction,
    float first, float last)
{
    return PlanetClipRingSplit(position, positionLow, direction, normalize(planet.SpinAxis.xyz),
        planet.RingShape.x, planet.RingShape.y, planet.RingShape.z, first, last);
}

PlanetRingSegments PlanetRingIntervals(PlanetData planet, vec3 position, vec3 direction,
    float first, float last)
{
    return PlanetClipRing(position, direction, normalize(planet.SpinAxis.xyz),
        planet.RingShape.x, planet.RingShape.y, planet.RingShape.z, first, last);
}

float PlanetRingTransmission(PlanetData planet, vec3 position, vec3 direction)
{
    if (!(planet.RingShape.w > 0.0)) return 1.0;
    PlanetRingSegments segments = PlanetRingIntervals(planet, position, direction, 0.0, 1e30);
    float depth = planet.RingShape.w * PlanetRingPathLength(segments, 1.0)
        / (2.0 * planet.RingShape.z);
    return exp(-depth);
}

// 有限星盘对同一真实环体积采样；中心方向在环边缘不能代表半影。
float PlanetRingDiskTransmission(PlanetData planet, vec3 position, vec3 direction, float sineRadius)
{
    if (!(planet.RingShape.w > 0.0)) return 1.0;
    if (sineRadius == 0.0) return PlanetRingTransmission(planet, position, direction);
    vec3 u = normalize(cross(abs(direction.y) < 0.9 ? vec3(0,1,0) : vec3(1,0,0), direction));
    vec3 v = cross(direction, u);
    float cap = sineRadius * sineRadius / (1.0 + sqrt((1.0-sineRadius)*(1.0+sineRadius)));
    float transmission = 0.0;
    for (uint sampleIndex = 0u; sampleIndex < 16u; ++sampleIndex)
    {
        float z = 1.0 - cap * (float(sampleIndex) + 0.5) / 16.0;
        float r = sqrt((1.0-z)*(1.0+z));
        float phi = 2.39996322973 * float(sampleIndex);
        vec3 incoming = z * direction + r * (cos(phi)*u + sin(phi)*v);
        transmission += PlanetRingTransmission(planet, position, incoming);
    }
    return transmission / 16.0;
}
#endif

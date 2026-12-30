#ifndef NPGS_PLANET_GROUND_GEOMETRY
#define NPGS_PLANET_GROUND_GEOMETRY
#include "PlanetFrame.glsl"
#include "PlanetWaves.glsl"
#include "PlanetTerrainRay.h"

float PlanetGroundLevel(PlanetData planet)
{
    return planet.Ocean.x > 0.0 ? planet.Terrain.z : 0.0;
}

PlanetTerrainHit PlanetIntersectGround(uint index, PlanetLocalRay ray, float maximumMeters, float footprint)
{
    PlanetData planet = Planets[index].Surface;
    PlanetTerrainHit empty = PlanetTerrainHit(vec2(0.0), 0.0, 0u, false);
    if (!(planet.Shape.w > 0.0)) return empty;
    if (!(planet.Terrain.x > 0.0))
    {
        float level = PlanetGroundLevel(planet);
        float distance = PlanetGroundDistance(planet.Shape.x + level, ray.Altitude - level, ray.Mu);
        empty.Distance = vec2(distance / ray.MetricLength, 0.0);
        empty.Found = distance >= 0.0 && empty.Distance.x <= maximumMeters;
        return empty;
    }
    PlanetSplitVector density = PlanetDensityCoordinates(ray.OriginHigh, ray.OriginLow,
        planet.SpinAxis.xyz, planet.Geometry.zw);
    PlanetFrame inverseFrame = PlanetFrames[index];
    inverseFrame.SurfaceRotation.yw = -inverseFrame.SurfaceRotation.yw;
    vec3 high, low, detail, detailLow, direction, directionLow;
    PlanetWorldWaveVector(planet, inverseFrame, density.High, high, low);
    PlanetWorldWaveVector(planet, inverseFrame, density.Low, detail, detailLow);
    for (int axis = 0; axis < 3; ++axis)
    {
        vec2 value = PlanetSplitAdd(vec2(high[axis], low[axis]), vec2(detail[axis], detailLow[axis]));
        high[axis] = value.x;
        low[axis] = value.y;
    }
    PlanetWorldWaveVector(planet, inverseFrame, ray.Direction, direction, directionLow);
    float waterRange = 0.0;
#ifdef NPGS_PLANET_SURFACE_PREPARE
    waterRange = GroundCone.LayerSphere.z;
#endif
    PlanetTerrainHit hit = PlanetTraceTerrain(high, low, normalize(direction + directionLow),
        planet.Shape.x, planet.Geometry.x, planet.Terrain, planet.Geology, planet.Evolution, planet.TerrainBounds,
        planet.State.z, planet.Ocean.x > 0.0, maximumMeters * ray.MetricLength, footprint,
        max(0.002, 0.02 * footprint * planet.Shape.x), waterRange);
    float first = hit.Distance.x / ray.MetricLength;
    hit.Distance = PlanetSplitSum(first,
        (fma(-first, ray.MetricLength, hit.Distance.x) + hit.Distance.y) / ray.MetricLength);
    return hit;
}

vec4 PlanetGroundSegment(vec4 segment, float metricLength, PlanetTerrainHit ground)
{
    if (ground.Found)
    {
        segment.z = (ground.Distance.x + ground.Distance.y) * metricLength;
        segment.y = min(segment.y, segment.z);
        segment.w = 1.0;
    }
    return segment;
}
#endif

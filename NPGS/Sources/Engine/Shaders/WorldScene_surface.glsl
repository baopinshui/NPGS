#ifndef NPGS_WORLD_SURFACE
#define NPGS_WORLD_SURFACE

#include "Materials/GiantStar.glsl"
#include "WorldScene_volume.glsl"
#include "WorldScene_catalog.glsl"

bool WorldSurfaceIntersection(int index, vec4 event, vec4 eventLow, vec4 direction, float maximum, out float distance, out float distanceLow)
{
    return WorldFlatIntersection(WorldGetSurface(index), event, eventLow, direction, maximum, distance, distanceLow);
}

void WorldFinishSurface(int index, vec4 start, vec4 startLow, vec4 event, vec4 eventLow, vec4 end, vec4 endLow, vec4 momentum, inout WorldRay ray)
{
    WorldSurface surface = WorldGetSurface(index);
    float width = WorldSurfacePixelWidth(surface, event.w, eventLow.w);
    WorldVolumeResult material = WorldEvaluateFlatProxy(WorldFlatMeanAddress(index, true), surface, start, startLow, event, eventLow, end, endLow,
        momentum, ray.ObserverEnergy, ray.Crossings == 0, width);
    ray.Event = event;
    ray.EventLow = eventLow;
    ray.Momentum = momentum;
    WorldAccumulateVolume(material.Radiance, material.Transmission, ray);
}

bool WorldConsumeContentSegment(vec4 start, vec4 startLow, vec4 end, vec4 endLow, vec4 momentum, bool catalog, inout WorldRay ray)
{
    if (ray.UniverseOffset != 0 || ray.SpaceSide != 1) return false;
    vec4 delta = WorldDifference(end, endLow, start, startLow);
    float parameter = max(abs(delta.w), length(delta.xyz));
    if (!(parameter > 0.0))
    {
        return false;
    }
    TraceFlatSegment(start, startLow, end, endLow, length(delta.xyz), catalog, true,
        WorldCatalogSurfaceHit(-1, length(delta.xyz), false), ray);
    if (ray.Status == 3) return true;
    ray.Event = end;
    ray.EventLow = endLow;
    return false;
}

bool WorldConsumeSegment(vec4 start, vec4 startLow, vec4 end, vec4 endLow, vec4 momentum, inout WorldRay ray)
{
    return WorldConsumeContentSegment(start, startLow, end, endLow, momentum, true, ray);
}

float WorldContentDistance(WorldRay ray, out float maximumLow)
{
    float maximum = 0.0;
    maximumLow = 0.0;
    for (int index = 0; index < WorldSurfaceCount(); ++index)
    {
        WorldSurface surface = WorldGetSurface(index);
        if (!WorldSurfaceActive(surface)) continue;
        vec4 direction = -ray.Momentum / length(ray.Momentum.xyz);
        vec3 localDirection;
        float anchorDistance, anchorDistanceLow;
        vec3 origin = WorldSurfaceClosest(surface, ray.Event, ray.EventLow, direction, localDirection, anchorDistance, anchorDistanceLow);
        vec2 interval;
        float bound = WorldSurfaceBound(surface) + 2.0 * WorldSurfacePixelWidth(surface, ray.Event.w, ray.EventLow.w);
        if (BlackHoleBoundaryRoots(BlackHoleBoundary(origin, bound), BlackHoleBoundary(localDirection, 0.0), interval))
        {
            vec4 distance, low;
            WorldSplitAdd(vec4(anchorDistance), vec4(interval.y), distance, low);
            WorldAddOffset(distance, low, vec4(anchorDistanceLow));
            if (distance.x > maximum || (distance.x == maximum && low.x > maximumLow))
            {
                maximum = distance.x;
                maximumLow = low.x;
            }
        }
    }
    return maximum;
}

void WorldTerminalContent(inout WorldRay ray, float maximum, float maximumLow)
{
    if ((ray.Status != 1 && ray.Status != 2) || all(lessThanEqual(ray.Transmittance, vec3(0.0)))) return;
    if (maximum <= 0.0) return;
    vec4 start = ray.Event;
    vec4 startLow = ray.EventLow;
    vec4 endpoint, endpointLow;
    WorldLineEvent(start, startLow, -ray.Momentum / length(ray.Momentum.xyz), maximum, endpoint, endpointLow);
    WorldAddOffset(endpoint, endpointLow, -maximumLow * ray.Momentum / length(ray.Momentum.xyz));
    WorldConsumeContentSegment(start, startLow, endpoint, endpointLow, ray.Momentum, false, ray);
    // 几何查询范围来自实际内容；保留真实出口，不能拿终端点作为天空观察位置。
    ray.Event = start;
    ray.EventLow = startLow;
}

#endif

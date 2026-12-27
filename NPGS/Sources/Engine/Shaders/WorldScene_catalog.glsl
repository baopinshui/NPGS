#ifndef NPGS_WORLD_CATALOG
#define NPGS_WORLD_CATALOG

#include "WorldScene_footprint.glsl"
#include "WorldScene_volume.glsl"
#include "Materials/DenseStarSurface.glsl"
#include "Materials/StarSurface.glsl"
#include "WorldScene_disk.glsl"



#include "WorldSky_query.glsl"

bool CatalogBoxHit(CatalogNode node, vec3 origin, vec3 direction, float maximum, float angle)
{
    // 将像素锥保守扩成盒子的查询边界，避免亚像素恒星被中心射线剔除。
    vec3 extent = max(abs(node.Minimum), abs(node.Maximum));
    float margin = 2.0 * angle * length(extent);
    vec3 lower = node.Minimum - margin - origin;
    vec3 upper = node.Maximum + margin - origin;
    float first = 0.0, last = maximum;
    for (int axis = 0; axis < 3; ++axis)
    {
        if (abs(direction[axis]) < 1e-20)
        {
            if (lower[axis] > 0.0 || upper[axis] < 0.0) return false;
        }
        else
        {
            float a = lower[axis] / direction[axis], b = upper[axis] / direction[axis];
            first = max(first, min(a, b));
            last = min(last, max(a, b));
            if (last < first) return false;
        }
    }
    return true;
}

WorldSurface WorldCatalogProxy(CatalogStar star, vec4 start, vec4 startLow)
{
    int kind = int(star.Properties.x);
    int material = kind == 1 ? WorldGiantMaterial : kind == 5 ? WorldDiffuseSurfaceMaterial
        : star.SurfaceIndex != 0u ? WorldPhotosphereMaterial : kind == 3 ? WorldDenseStarMaterial : WorldOpaqueMaterial;
    WorldSurface proxy = WorldSurface(vec4(0.0), vec4(0.0), vec4(star.RadianceTemperature.rgb, 0.0),
        vec4(0.0), star.PositionRadius.w, int(star.ObjectId), star.RadianceTemperature.w, 1e-4,
        0.0, 0.0, material, 0.0, vec4(0.0), star.SurfaceIndex, star.Properties.y,
        star.Observation != 0u ? CatalogObservations[star.Observation].System : star.ObjectId, 0.0,
        kind == 0 ? star.SpinAxis : vec4(0.0),
        vec4(CatalogObservationDelay(star), star.EventTime, 0.0));
    if (material == WorldGiantMaterial)
    {
        proxy.MaterialTimeRate = star.GiantClockRatio / proxy.Radius;
        proxy.MaterialTime = WorldAnimationTime(CatalogAnimationClock(star), 0.0, proxy.MaterialTimeRate);
    }
    vec4 center = start, centerLow = startLow;
    WorldAddOffset(center, centerLow, -vec4(Scene.CameraEvent.xyz, 0.0));
    WorldAddOffset(center, centerLow, vec4(star.PositionRadius.xyz, 0.0));
    proxy.Position.xyz = center.xyz;
    proxy.PositionLow.xyz = centerLow.xyz;
    return proxy;
}

WorldVolumeResult WorldCatalogFlat(CatalogStar star, vec4 start, vec4 startLow, vec3 direction,
    float size, float maximum, bool direct)
{
    WorldSurface proxy = WorldCatalogProxy(star, start, startLow);
    float bound = WorldSurfaceBound(proxy);
    float width = bound / size;
    float along = dot(star.PositionRadius.xyz, direction);
    vec4 distance, distanceLow;
    WorldSplitAdd(vec4(max(0.0, along)), vec4(bound + 2.0 * width), distance, distanceLow);
    if (maximum < distance.x)
    {
        distance = vec4(maximum);
        distanceLow = vec4(0.0);
    }
    vec4 end, endLow;
    WorldLineEvent(start, startLow, vec4(direction, -1.0), distance.x, end, endLow);
    WorldAddOffset(end, endLow, distanceLow.x * vec4(direction, -1.0));
    vec4 sampleEvent = start, sampleLow = startLow;
    sampleEvent.w = Scene.FrameTime;
    sampleLow.w = star.EventTime;
    return WorldEvaluateFlatProxy(WorldFlatMeanAddress(0, false), proxy, start, startLow, sampleEvent, sampleLow, end, endLow,
        vec4(-direction, 1.0), 1.0, direct, width);
}

// 已分辨材质在遍历结束后执行，昂贵纹理不与查询游标和候选状态同时存活。
WorldVolumeResult WorldSampleCatalogSurface(vec4 start, vec4 startLow, vec3 direction, float angle, float shift, float maximum,
    WorldCatalogSurfaceHit surface, int crossings)
{
    if (surface.Source < 0) return WorldVolume(vec3(0.0), 1.0);
    vec4 origin = start, originLow = startLow;
    WorldAddOffset(origin, originLow, -Scene.CameraEvent);
    CatalogStar star = WorldSkyStarRelative(uint(surface.Source), origin.xyz, originLow.xyz,
        ((start.w - Scene.FrameTime) + startLow.w), angle);
    vec3 relative = star.PositionRadius.xyz;
    int kind = int(star.Properties.x);
    float radius = WorldHasCompactSpacetime(kind) ? star.Properties.z * WorldCatalogCompactRadius(star) : star.PositionRadius.w;
    float bound = kind == 1 ? GiantStarBoundRadius(radius) : radius;
    float width = max(1e-8, WorldLength(relative) * angle);
    float size = bound / width;
    vec3 impact = cross(direction, cross(relative, direction));
    float impactRadius = length(impact);
    vec3 emission = star.RadianceTemperature.rgb;
    vec3 transmission = vec3(0.0);
    if (WorldHasCompactSpacetime(kind))
    {
        if ((WorldCatalogContent(star) & 1) == 0 && int(star.Properties.x) != 3) return WorldVolume(vec3(0.0), 1.0);
        emission = WorldCatalogDiskRadiance(star, direction, shift);
        transmission = vec3(1.0 - WorldCatalogDiskMean(star, abs(dot(direction, star.SpinAxis.xyz))).a);
    }
    else
    {
        WorldVolumeResult material = WorldCatalogFlat(star, start, startLow, direction, size,
            maximum, crossings == 0);
        emission = material.Radiance;
        transmission = material.Transmission;
    }
    return WorldVolume(emission * pow(shift, 4.0), transmission);
}

vec3 WorldCatalogUnresolvedSegment(vec4 start, vec4 startLow, vec3 origin, vec3 originLow,
    vec3 direction, float angle, float shift, float minimum, float maximum, int crossings)
{
    vec3 radiance = vec3(0.0);
        WorldSkyQuery query = BeginWorldSkyQuery(WorldSkyAnchorOffset(origin, originLow), direction, maximum, angle,
            false, false, crossings > 0);
        query.Minimum = minimum / SkyAnchorHigh.w;
        uint nodeIndex;
        bool integrated;
        while (NextWorldSkySample(query, nodeIndex, integrated))
        {
            if (integrated)
            {
                radiance += pow(shift, 4.0)
                    * WorldSkyIntegratedLight(nodeIndex, direction, angle);
                continue;
            }
            uint sourceIndex = SkyNodes[nodeIndex].Links.y;
            CatalogStar star = WorldSkyStarRelative(sourceIndex, origin, originLow, ((start.w - Scene.FrameTime) + startLow.w), angle);
            float radius = star.PositionRadius.w;
            if (!(radius > 0.0)) continue;
            vec3 relative = star.PositionRadius.xyz;
            float distance = CatalogDistance(relative);
            int kind = int(star.Properties.x);
            if (WorldHasCompactSpacetime(kind) && 6.28318530718 * WorldCatalogGravityRadius(star)
                >= 0.1 * min(CatalogPhotometry.z, angle * angle) * distance) continue;
            float along = dot(relative, direction);
            if (along <= minimum || along > maximum) continue;
            float width = max(1e-8, WorldLength(relative) * angle);
            if (WorldHasCompactSpacetime(kind)) radius = star.Properties.z * WorldCatalogCompactRadius(star);
            float bound = kind == 1 ? GiantStarBoundRadius(radius) : radius;
            float size = bound / width;
            if (size >= 2.0) continue;
            vec3 impact = cross(direction, cross(relative, direction));
            float impactRadius = length(impact);
            if (impactRadius > bound + 2.0 * width) continue;
            vec3 view = crossings == 0 ? normalize(star.PositionRadius.xyz) : direction;
            mat3 basis = WorldSourceFrame(view);
            vec2 offset = vec2(dot(impact, basis[0]), dot(impact, basis[1]));
            float area = 3.14159265359 * radius * radius;
            vec2 halfWidth = vec2(0.88622692545 * radius);
            float filtered;
            if (WorldHasCompactSpacetime(kind))
                filtered = crossings == 0 ? WorldRelativeSourceShapeWeight(star.PositionRadius.xyz, view, area, halfWidth)
                    : area / (width * width) * WorldSourceDistribution(offset / width, halfWidth / width);
            else
            {
                vec4 shape = kind == 0 ? star.SpinAxis : vec4(0.0);
                mat2 ellipse = SpheroidProjectedDisk(view, basis[0], basis[1], shape);
                filtered = crossings == 0 ? WorldRelativeSpheroidWeight(star.PositionRadius.xyz, view, radius, shape)
                    : area * SpheroidProjectedRatio(view, shape) / (width * width)
                        * WorldDiskDistribution(offset / width, (radius / width) * ellipse);
            }
            float coverage = clamp(mix(filtered, impactRadius < radius ? 1.0 : 0.0,
                smoothstep(1.0, 2.0, size)), 0.0, 1.0);
            if (coverage <= 0.0) continue;
            vec3 emission = star.RadianceTemperature.rgb;
            if (WorldHasCompactSpacetime(kind))
            {
                if ((WorldCatalogContent(star) & 1) == 0 && int(star.Properties.x) != 3) continue;
                emission = WorldCatalogDiskRadiance(star, direction, shift);
            }
            else if (int(star.Properties.x) != 5 && star.SurfaceIndex != 0u)
                emission = starDiskRadiance(star.SurfaceIndex - 1u, -direction,
                    star.EventTime, CatalogObservationDelay(star));
            radiance += emission * coverage * pow(shift, 4.0);
        }
    return radiance;
}

// 所有来源按同一入射顺序合成；目录仍用 BVH 找候选，不展开全目录。
void TraceFlatSegment(vec4 start, vec4 startLow, vec4 end, vec4 endLow, float maximum,
    bool catalog, bool resident, WorldCatalogSurfaceHit known, inout WorldRay ray)
{
    if (ray.UniverseOffset != 0 || ray.SpaceSide != 1 || all(lessThanEqual(ray.Transmittance, vec3(0.0)))) return;
    catalog = catalog && CatalogHeader.x != 0u && CatalogHeader.z == 0u && (int(SkySampling.y) & 1) == 0;
    vec4 relativeEvent = start, relativeLow = startLow;
    WorldAddOffset(relativeEvent, relativeLow, -Scene.CameraEvent);
    vec3 direction = normalize(-ray.Momentum.xyz);
    vec4 tangent = -ray.Momentum / length(ray.Momentum.xyz);
    float angle = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y, WorldSourceAngularWidth);
    float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
    float time = (start.w - Scene.FrameTime) + startLow.w;
    float afterDistance = -1.0, emissionDistance = 0.0;
    int afterSource = -1, consumed = 0;
    vec3 radiance = vec3(0.0);
    vec3 transmission = vec3(1.0);
    uint layers = (resident ? uint(WorldSurfaceCount()) : 0u) + (catalog ? SkyDimensions.x : 0u) + 1u;
    for (uint layer = 0u; layer < layers && any(greaterThan(transmission, vec3(0.0))); ++layer)
    {
        float nearest = maximum, nearestLow = 0.0;
        int selected = -1;
        for (int index = 0; resident && index < WorldSurfaceCount(); ++index)
        {
            if ((consumed & (1 << index)) != 0) continue;
            float distance, low;
            if (WorldFlatIntersection(WorldGetSurface(index), start, startLow, tangent, nearest, distance, low))
            {
                nearest = distance;
                nearestLow = low;
                selected = index;
            }
        }
        WorldCatalogSurfaceHit hit = WorldCatalogSurfaceHit(-1, nearest, true);
        if (catalog)
        {
            if (known.Known && afterSource < 0 && known.Source >= 0)
                hit = known.Distance <= nearest ? known : hit;
            else hit = WorldFindCatalogSurfaceAfter(relativeEvent.xyz, relativeLow.xyz, direction, nearest,
                angle, time, afterDistance, afterSource);
            vec3 unresolved = WorldCatalogUnresolvedSegment(start, startLow, relativeEvent.xyz, relativeLow.xyz,
                direction, angle, shift, emissionDistance, hit.Distance, ray.Crossings);
            radiance += transmission * WorldSkyEnergyColor(unresolved, ray.EnergySign);
            emissionDistance = hit.Distance;
        }
        if (hit.Source < 0 && selected < 0) break;
        WorldSurface object;
        WorldFlatMeanAddress address = WorldFlatMeanAddress(selected, true);
        vec4 event, low, materialEnd = end, materialEndLow = endLow;
        vec4 momentum = ray.Momentum;
        float observerEnergy = ray.ObserverEnergy;
        float width;
        float catalogShift = 1.0;
        if (hit.Source >= 0)
        {
            CatalogStar star = WorldSkyStarRelative(uint(hit.Source), relativeEvent.xyz, relativeLow.xyz, time, angle);
            afterDistance = hit.Distance;
            afterSource = hit.Source;
            known.Known = false;
            int kind = int(star.Properties.x);
            if (WorldHasCompactSpacetime(kind))
            {
                if ((WorldCatalogContent(star) & 1) != 0 || kind == 3)
                {
                    vec3 disk = WorldCatalogDiskRadiance(star, direction, shift);
                    radiance += transmission * WorldSkyEnergyColor(disk, ray.EnergySign) * pow(shift, 4.0);
                    transmission *= 1.0 - WorldCatalogDiskMean(star, abs(dot(direction, star.SpinAxis.xyz))).a;
                }
                continue;
            }
            object = WorldCatalogProxy(star, start, startLow);
            address = WorldFlatMeanAddress(0, false);
            float radius = star.PositionRadius.w;
            float bound = kind == 1 ? GiantStarBoundRadius(radius) : radius;
            float size = bound / max(1e-8, WorldLength(star.PositionRadius.xyz) * angle);
            width = WorldSurfaceBound(object) / size;
            float along = dot(star.PositionRadius.xyz, direction);
            vec4 distance, distanceLow;
            WorldSplitAdd(vec4(max(0.0, along)), vec4(WorldSurfaceBound(object) + 2.0 * width), distance, distanceLow);
            if (maximum < distance.x)
            {
                distance = vec4(maximum);
                distanceLow = vec4(0.0);
            }
            WorldLineEvent(start, startLow, vec4(direction, -1.0), distance.x, materialEnd, materialEndLow);
            WorldAddOffset(materialEnd, materialEndLow, distanceLow.x * vec4(direction, -1.0));
            event = start;
            low = startLow;
            event.w = Scene.FrameTime;
            low.w = star.EventTime;
            momentum = vec4(-direction, 1.0);
            observerEnergy = 1.0;
            catalogShift = pow(shift, 4.0);
        }
        else
        {
            object = WorldGetSurface(selected);
            WorldLineEvent(start, startLow, tangent, nearest, event, low);
            WorldAddOffset(event, low, nearestLow * tangent);
            width = WorldSurfacePixelWidth(object, event.w, low.w);
            consumed |= 1 << selected;
        }
        // 目录与驻留对象只准备各自的补偿事件，共用一次重材质调用。
        WorldVolumeResult material = WorldEvaluateFlatProxy(address, object, start, startLow, event, low,
            materialEnd, materialEndLow, momentum, observerEnergy, ray.Crossings == 0, width);
        if (hit.Source >= 0) material.Radiance = WorldSkyEnergyColor(material.Radiance, ray.EnergySign);
        radiance += transmission * material.Radiance * catalogShift;
        transmission *= material.Transmission;
    }
    WorldAccumulateVolume(radiance, transmission, ray);
}

void TraceCatalogSegment(vec4 start, vec4 startLow, float maximum, WorldCatalogSurfaceHit surface, inout WorldRay ray)
{
    vec4 end, low;
    WorldLineEvent(start, startLow, -ray.Momentum / length(ray.Momentum.xyz), maximum, end, low);
    TraceFlatSegment(start, startLow, end, low, maximum, true, true, surface, ray);
}

void TraceCatalogSegment(vec4 start, vec4 startLow, float maximum, inout WorldRay ray)
{
    TraceCatalogSegment(start, startLow, maximum, WorldCatalogSurfaceHit(-1, maximum, false), ray);
}
#endif

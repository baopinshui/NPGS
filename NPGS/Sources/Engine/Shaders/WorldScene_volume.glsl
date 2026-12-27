#ifndef NPGS_WORLD_VOLUME
#define NPGS_WORLD_VOLUME

#include "Common/Radiometry.h"
#include "Common/Observation.glsl"
#include "Common/Spheroid.h"
#include "Materials/GiantStar.glsl"
#include "Materials/StarSurface.glsl"
#include "Materials/DenseStarSurface.glsl"

layout(set = 1, binding = 11) uniform sampler3D CatalogNoise;
#include "WorldScene_footprint.glsl"
#include "Materials/PlanetMaterial.glsl"

const int WorldOpaqueMaterial = 0;
const int WorldGiantMaterial = 1;
const int WorldNebulaMaterial = 2;
const int WorldPhotosphereMaterial = 3;
const int WorldDenseStarMaterial = 4;
const int WorldDiffuseSurfaceMaterial = 5;

struct WorldSurface
{
    vec4 Position;
    vec4 Velocity;
    vec4 Emission;
    vec4 ScreenBounds;
    float Radius;
    int Id;
    float Temperature;
    float Density;
    float MaterialTime;
    float MaterialTimeRate;
    int Material;
    float Extinction;
    vec4 PositionLow;
    uint SurfaceIndex;
    float RotationPeriod;
    uint ObservationSystem;
    float Reserved;
    vec4 ShapeAxis;
    vec4 ObservationClock; // 延迟秒高/低位、已选中心事件时间、保留位。
};

#ifndef NPGS_NO_WORLD_SURFACES
layout(std140, set = 0, binding = 3) uniform WorldSurfaceArgs
{
    int Count;
    int Padding0;
    int Padding1;
    int Padding2;
    WorldSurface Objects[8];
} Surfaces;
#endif

int WorldSurfaceCount()
{
#ifdef NPGS_NO_WORLD_SURFACES
    return 0;
#else
    return Surfaces.Count;
#endif
}

WorldSurface WorldGetSurface(int index)
{
#ifdef NPGS_NO_WORLD_SURFACES
    return WorldSurface(vec4(0.0), vec4(0.0), vec4(0.0), vec4(0.0), 0.0, 0, 0.0, 1e-4, 0.0, 0.0, 0, 0.0, vec4(0.0), 0u, 0.0, 0u, 0.0, vec4(0.0), vec4(0.0));
#else
    return Surfaces.Objects[index];
#endif
}

float WorldSurfaceBound(WorldSurface surface)
{
    float ratio = surface.Material == WorldGiantMaterial ? 1.135
        : surface.Material == WorldDiffuseSurfaceMaterial && surface.SurfaceIndex != 0u
            ? PlanetBoundRatio(surface.SurfaceIndex - 1u) : 1.0;
    return surface.Radius * ratio;
}

bool WorldSurfaceIsVolume(WorldSurface surface)
{
    return surface.Material == WorldGiantMaterial || surface.Material == WorldNebulaMaterial
        || (surface.Material == WorldDiffuseSurfaceMaterial && surface.SurfaceIndex != 0u);
}

bool WorldSurfaceActive(WorldSurface surface)
{
    if (!(surface.Radius > 0.0)) return false;
    return surface.Material != WorldNebulaMaterial
        || surface.Emission.x > 0.0 || surface.Extinction > 0.0;
}

vec3 WorldSurfaceCameraOffset(WorldSurface surface, float time, float timeLow)
{
    vec4 center = surface.Position, centerLow = surface.PositionLow;
    if (surface.ObservationSystem == WorldObservationSystem && WorldObservationSystem != 0u)
        WorldMoveCenter(center, centerLow, surface.Velocity.xyz, time, timeLow, Scene.FrameTime);
    return center.xyz + centerLow.xyz;
}

vec3 WorldSurfaceCameraOffset(WorldSurface surface, float time)
{
    return WorldSurfaceCameraOffset(surface, time, 0.0);
}

float WorldSurfacePixelWidth(WorldSurface surface, float time, float timeLow)
{
    return WorldRelativePixelWidth(WorldSurfaceCameraOffset(surface, time, timeLow));
}

// 平直物体与目录材质共用系统绑定。先取参考中心附近的锚点，再计算小尺度 D-s。
struct WorldSurfaceLine
{
    vec3 Anchor;
    vec3 Relative;
    vec3 Direction;
    vec4 Event;
    vec4 EventLow;
    float Distance;
    float DistanceLow;
    float Time;
};

WorldSurfaceLine WorldPrepareSurfaceLine(WorldSurface surface, vec4 start, vec4 startLow, vec4 direction)
{
    WorldSurfaceLine line;
    vec4 center, centerLow;
    WorldSplitAdd(vec4(Scene.CameraEvent.xyz, 0.0), vec4(surface.Position.xyz, 0.0), center, centerLow);
    WorldAddOffset(center, centerLow, surface.PositionLow);
    vec3 relative = WorldDifference(center, centerLow, start, startLow).xyz;
    float norm = length(direction.xyz);
    vec3 travel = direction.xyz / norm;
    float along = dot(relative, travel);
    line.Distance = max(0.0, along / norm);
    line.DistanceLow = 0.0;
    WorldLineEvent(start, startLow, direction, line.Distance, line.Event, line.EventLow);
    vec3 entry = WorldDifference(line.Event, line.EventLow, center, centerLow).xyz;
    if (line.Distance > 0.0)
    {
        float correction = -dot(entry, travel) / norm;
        WorldLineEvent(line.Event, line.EventLow, direction, correction, line.Event, line.EventLow);
        vec4 high, low;
        WorldSplitAdd(vec4(line.Distance), vec4(correction), high, low);
        line.Distance = high.x;
        line.DistanceLow = low.x;
        entry = WorldDifference(line.Event, line.EventLow, center, centerLow).xyz;
    }
    uint system = surface.ObservationSystem;
    if (system != 0u && system == WorldObservationSystem)
        line.Time = (line.Event.w - Scene.FrameTime) + line.EventLow.w;
    else
    {
        float distance = WorldLength(relative);
        float impact = WorldLength(cross(entry, travel));
        float correction = along >= 0.0 && distance > 0.0
            ? impact * (impact / distance) / (1.0 + along / distance) : distance - along;
        line.Time = surface.ObservationClock.z - (correction - dot(entry, travel)) * direction.w / norm;
    }
    line.Relative = entry - surface.Velocity.xyz * line.Time;
    line.Anchor = WorldBoost(vec4(line.Relative, 0.0), surface.Velocity.xyz).xyz;
    line.Direction = WorldBoost(direction, surface.Velocity.xyz).xyz;
    return line;
}

vec3 WorldSurfaceLineEvent(WorldSurface surface, WorldSurfaceLine line, vec4 event, vec4 eventLow)
{
    return line.Anchor + WorldBoost(WorldDifference(event, eventLow, line.Event, line.EventLow), surface.Velocity.xyz).xyz;
}

vec3 WorldSurfaceClosest(WorldSurface surface, vec4 start, vec4 startLow, vec4 direction,
    out vec3 localDirection, out float anchorDistance, out float anchorDistanceLow)
{
    WorldSurfaceLine line = WorldPrepareSurfaceLine(surface, start, startLow, direction);
    localDirection = line.Direction;
    anchorDistance = line.Distance;
    anchorDistanceLow = line.DistanceLow;
    return line.Anchor;
}

WorldVolumeChord WorldSurfaceChord(WorldSurface surface, WorldSurfaceLine line,
    vec4 start, vec4 startLow, vec4 end, vec4 endLow, float timeDirection,
    out bool complete, out float materialTime, out float materialTimeRate)
{
    vec3 anchor = line.Anchor / surface.Radius;
    vec3 localDirection = normalize(line.Direction);
    vec3 impact = cross(localDirection, cross(anchor, localDirection));
    vec3 firstEvent = WorldSurfaceLineEvent(surface, line, start, startLow) / surface.Radius;
    vec3 lastEvent = WorldSurfaceLineEvent(surface, line, end, endLow) / surface.Radius;
    float first = dot(firstEvent, localDirection), last = dot(lastEvent, localDirection);
    float bound = WorldSurfaceBound(surface) / surface.Radius;
    vec3 roots;
    if (surface.ShapeAxis.w != 0.0)
        roots = SpheroidInterval(impact, localDirection, bound, surface.ShapeAxis);
    else
    {
        float radius = length(impact);
        float halfChord = sqrt(max(0.0, (bound - radius) * (bound + radius)));
        roots = vec3(-halfChord, halfChord, bound - radius);
    }
    complete = first <= roots.x && last >= roots.y;
    first = max(first, roots.x);
    last = min(last, roots.y);
    materialTimeRate = timeDirection * surface.Radius / length(line.Direction);
    materialTime = line.Time + (first - dot(anchor, localDirection)) * materialTimeRate;
    return WorldVolumeChord(impact + first * localDirection, localDirection,
        roots.z > 0.0 ? max(0.0, last - first) : 0.0);
}

bool WorldFlatIntersection(WorldSurface surface, vec4 event, vec4 eventLow, vec4 direction, float maximum, out float distance, out float distanceLow)
{
    if (!WorldSurfaceActive(surface)) return false;
    vec3 localDirection;
    float anchorDistance, anchorDistanceLow;
    vec3 origin = WorldSurfaceClosest(surface, event, eventLow, direction, localDirection, anchorDistance, anchorDistanceLow);
    vec2 interval;
    float width = WorldSurfacePixelWidth(surface, event.w, eventLow.w);
    float bound = WorldSurfaceBound(surface);
    float queryRadius = bound < 2.0 * width ? bound + 2.0 * width : bound;
    bool intersects;
    if (surface.ShapeAxis.w != 0.0 && queryRadius == bound)
    {
        vec3 roots = SpheroidInterval(origin, localDirection, queryRadius, surface.ShapeAxis);
        interval = roots.xy;
        intersects = roots.z > 0.0;
    }
    else intersects = BlackHoleBoundaryRoots(BlackHoleBoundary(origin, queryRadius), BlackHoleBoundary(localDirection, 0.0), interval);
    if (!intersects)
    {
        return false;
    }
    vec4 roots, low;
    WorldSplitAdd(vec4(anchorDistance), vec4(interval, 0.0, 0.0), roots, low);
    WorldAddOffset(roots, low, vec4(anchorDistanceLow));
    if (roots.y < 0.0) return false;
    if (bound <= width || (!WorldSurfaceIsVolume(surface) && bound < 2.0 * width))
    {
        WorldSplitAdd(vec4(anchorDistance), vec4(-dot(origin, localDirection) / dot(localDirection, localDirection)), roots, low);
        WorldAddOffset(roots, low, vec4(anchorDistanceLow));
    }
    else if (WorldSurfaceIsVolume(surface) && roots.x < 0.0)
    {
        roots.x = 0.0;
        low.x = 0.0;
    }
    else if (!WorldSurfaceIsVolume(surface) && roots.x < 0.0)
    {
        roots.x = roots.y;
        low.x = low.y;
    }
    distance = roots.x;
    distanceLow = low.x;
    return distance >= 0.0 && distance <= maximum;
}

// Shadertoy wclcRr：保留非周期三角噪声的层级和坐标，不能以格点值噪声直接替代。
float WorldNebulaNoise(vec3 position, int octaves, float multiplier)
{
    const mat3 rotation = mat3(0.33338, 0.56034, -0.71817,
        -0.87887, 0.32651, -0.15323, 0.15162, 0.69596, 0.61339) * 2.1;
    float value = 0.0;
    float weight = 3.5;
    float warp = 1.0;
    for (int octave = 0; octave < octaves; ++octave)
    {
        position = position * rotation * multiplier;
        position += sin(position.zxy * warp) * 0.25;
        value += 1.8 - abs(dot(cos(position), sin(position.zxy)) - 0.3) * weight;
        weight *= 0.7;
        warp *= 1.45;
    }
    return value;
}

float WorldNebulaSoftplus(float value)
{
    return max(value, 0.0) + log(1.0 + exp(-abs(value)));
}

struct WorldNebulaSample
{
    vec3 Emission;
    float Extinction;
    float CoreExtinction;
};

WorldNebulaSample WorldSampleNebula(vec3 position, vec3 direction, float cameraRadius,
                                    float coreOpacity)
{
    // position 以外边界半径归一；原作的外壳半径是外边界的 1/1.2。
    vec3 shellPosition = 1.2 * position;
    float radius = length(shellPosition);
    float radius2 = dot(shellPosition, shellPosition);
    float along = dot(shellPosition, direction);
    float impact2 = max(0.0, radius2 - along * along);
    float shellCameraRadius = 1.2 * cameraRadius;
    vec3 outerEmission = vec3(0.0);
    vec4 inner = vec4(0.0);

    float density = 2.666 * max(0.0, 8.0 * (radius - 0.3) * (1.2 - radius))
        * WorldNebulaSoftplus(2.6094379124 - 2.0 * abs(2.0 * radius + 3.5
            - WorldNebulaNoise(1.7 * shellPosition, 4, 1.2))) / 5.0;
    density *= density;
    density *= density;

    if (radius < 1.0)
    {
        // 原表达式在 r=0.2 有极点；保留两侧形态，限定不可见内区的放大量。
        float offset = radius - 0.2;
        float inverseOffset = (offset < 0.0 ? -1.0 : 1.0) / max(abs(offset), 1e-5);
        float modulation = min(1.0, radius + 0.05 * inverseOffset - 0.05);
        float noise = 1.2 * (WorldNebulaNoise(shellPosition, 2, 1.2) - 1.0)
            + 0.7 * modulation * (WorldNebulaNoise(2.0 * shellPosition, 3, 1.7) - 2.0);
        float broad = max(0.0, 1.0 - 3.0 * abs(0.5 * sin(15.0 * (radius - 0.45))
            - 0.5 - 0.13 * noise));
        float narrow = max(0.0, 1.0 - (10.0 / 3.0) * (1.0 - broad));
        float falloff = 3.0 * radius + 0.01;
        broad *= (1.0 - radius) * min(5.0, 1.0 + 2.0 / (falloff * falloff));
        narrow *= (1.0 - radius) * min(5.0, 1.0 + 3.0 / (falloff * falloff * falloff));
        outerEmission = vec3(0.6 * broad + narrow, 0.5 * narrow, 0.5 * narrow);
        if (along < 0.0)
        {
            outerEmission *= clamp(30.0 * (impact2 - 1.0 / 36.0), 0.0, 1.0);
        }

        if (radius < 1.0 / 3.0)
        {
            vec3 corePosition = 3.0 * shellPosition;
            float coreRadius = 3.0 * radius;
            vec3 radial = coreRadius > 1e-6 ? corePosition / coreRadius : vec3(0.0, 1.0, 0.0);
            coreRadius += 0.02 * WorldNebulaSoftplus(6.0 + 3.0 * WorldNebulaNoise(radial, 2, 1.0));
            float structure = WorldNebulaNoise(3.0 * corePosition / max(tanh(2.0 * coreRadius), 1e-6), 3, 1.3);
            float rim = pow(coreRadius, 1.2);
            vec3 emission = mix(vec3(0.0, 1.125, 1.5), vec3(1.3, 1.0, 0.5), max(rim - 0.05, 0.0));
            emission.r += 6.0 * pow(rim, 6.0);
            float blend = clamp(2.0 * coreRadius + 0.2 * max(0.0, 1.0 - 4.0 * coreRadius) - 0.5, 0.0, 1.0);
            float strength = max(0.0, min(5.0 * (1.0 - coreRadius), 1.0)
                - 0.35 * sqrt(abs(2.0 * mix(2.0, structure, blend) - 1.0) + 0.1));
            strength *= mix(2.0 * coreRadius * coreRadius * coreRadius, 0.5 + 0.5 * coreRadius,
                min(9.0 * shellCameraRadius * shellCameraRadius, 1.0));
            float glow = sin(3.1416 * pow(coreRadius, 5.0));
            inner = vec4(emission, 0.02) * ((1.0 + glow * glow) * strength);
            float facing = max(0.0, 1.0 - clamp((3.0 * shellCameraRadius - 0.3) / 0.9, 0.0, 1.0)
                * abs(dot(direction, corePosition)));
            inner.rgb *= pow(vec3(facing), vec3(3.0, 2.5, 2.0));
            // 原作先扰动半径，再计算此角向噪声坐标。
            inner *= mix(1.0, WorldNebulaSoftplus(6.0 + 12.0
                * WorldNebulaNoise(1.5 * corePosition / max(coreRadius, 1e-6), 1, 1.0)) / 8.0,
                pow(3.0 * radius, 3.0));
        }
    }

    outerEmission *= 1.0 - min(1.0, 10.0 * (inner.r + inner.g + inner.b));
    outerEmission *= pow(max(1.0 - coreOpacity, 0.0), 9000.0 * max(1e-5, 1.0 / 9.0 - impact2))
        * min(1.0, pow(3.0 * shellCameraRadius, 3.0));
    // 中心 1/r² 点光辉按步进尺度软化，避免中心光线出现无穷亮度。
    vec3 emission = 3.0 * inner.rgb + outerEmission + vec3(0.0005 / max(radius2, 0.0001));
    return WorldNebulaSample(1.8 * emission, 0.6 * (density + 3.0 * inner.a), 3.0 * inner.a);
}

WorldVolumeResult WorldSampleNebulaSegment(WorldSurface surface, WorldVolumeChord chord,
    float cameraRadius, float firstStep)
{
    if (!(chord.Length > 0.0)) return WorldVolume(vec3(0.0), 1.0);
    // 固定世界轴下的原作物体标架：Y=(1,0,1)/sqrt(2)，X=(0,1,0)。
    const mat3 objectFrame = mat3(0.0, 1.0, 0.0,
        0.7071067812, 0.0, 0.7071067812, 0.7071067812, 0.0, -0.7071067812);
    vec3 objectDirection = transpose(objectFrame) * chord.Direction;
    vec3 origin = transpose(objectFrame) * chord.Origin;
    float covered = chord.Length;
    int steps = int(ceil(covered / 0.016));
    float stepLength = covered / float(steps);
    float opticalDepth = max(surface.Extinction * surface.Radius, 0.0);
    float brightness = kNebulaRadianceScale * surface.Emission.x;
    float transmission = 1.0;
    float coreOpacity = 0.0;
    vec3 radiance = vec3(0.0);
    float walked = 0.0;
    for (int index = 0; index <= steps && walked < covered; ++index)
    {
        // 首段随机长度，末段补齐；发射与消光都使用实际段长。
        float actualStep = min(stepLength * (index == 0 ? firstStep : 1.0), covered - walked);
        vec3 position = origin + (walked + 0.5 * actualStep) * objectDirection;
        WorldNebulaSample material = WorldSampleNebula(position, objectDirection, cameraRadius, coreOpacity);
        float depth = material.Extinction * opticalDepth * actualStep;
        float attenuation = exp(-depth);
        float integral = depth > 1e-4 ? (1.0 - attenuation) / depth : 1.0 - 0.5 * depth;
        vec3 color = material.Emission * (actualStep * integral);
        // 原作的红化及饱和度作用于当前云内累计的透射率。
        vec3 reddened = color * pow(vec3(transmission), vec3(1.0, 3.0, 6.0));
        float sum = dot(reddened, vec3(1.0));
        if (sum > 1e-8)
        {
            radiance += reddened * (dot(color, vec3(1.0)) * pow(transmission, 3.0) / sum)
                * pow(3.0 * reddened / sum, vec3(0.1));
        }
        transmission *= attenuation;
        coreOpacity = min(1.0, coreOpacity + material.CoreExtinction * opticalDepth * actualStep);
        walked += actualStep;
        if (transmission <= 0.0) break;
    }
    return WorldVolume(brightness * radiance, transmission);
}

// 新增平直体积只扩展这里的材质分派与对象远景模板；求交、裁剪及合成不分材质。
struct WorldFlatMeanAddress
{
    int Slot;
    bool Available;
};

WorldVolumeResult WorldSampleFlatMaterial(WorldFlatMeanAddress mean, WorldSurface surface,
    WorldVolumeChord chord, float elapsedTime, float width)
{
#ifndef NPGS_STAR_MESH
    if (surface.Material == WorldGiantMaterial)
    {
        GiantStarParameters parameters = GiantStarParameters(1.0, surface.Temperature,
            surface.Density, surface.MaterialTime
                + elapsedTime * surface.MaterialTimeRate, 0.5);
        GiantStarResult result = TraceGiantStarSegment(chord.Origin, chord.Direction, chord.Length,
            parameters, WorldVolumeFirstStep(uint(surface.Id)));
        float bound = WorldSurfaceBound(surface) / surface.Radius;
        vec3 normalization;
        if (!mean.Available) normalization = WorldCatalogGiantMean(surface.Temperature);
        else normalization = max(FarSource.StarMean[mean.Slot].rgb, vec3(1e-20)) * bound * bound;
        return WorldVolume(result.Color * surface.Emission.rgb / normalization, result.Transmission);
    }
    if (surface.Material == WorldNebulaMaterial)
    {
        vec3 center = WorldSurfaceCameraOffset(surface, Scene.CameraEvent.w);
#ifdef NPGS_SKY_CONTENT_BUILD
        vec3 observer = WorldSkyBakeRelativeOrigin;
#else
        vec3 observer = vec3(0.0);
#endif
        float radius = length(WorldBoost(vec4(observer - center, 0.0), surface.Velocity.xyz).xyz) / surface.Radius;
        return WorldSampleNebulaSegment(surface, chord, radius, WorldVolumeFirstStep(uint(surface.Id)));
    }
#ifndef NPGS_CATALOG_NONPLANET_SURFACE
    if (surface.Material == WorldDiffuseSurfaceMaterial && surface.SurfaceIndex != 0u)
    {
        uint planetIndex = surface.SurfaceIndex - 1u;
        float radius = Planets[planetIndex].Surface.Shape.x;
        PlanetLocalRay local = PlanetMakeLocalRay(Planets[planetIndex].Surface, chord.Origin * radius,
            vec3(0.0), chord.Direction);
        local.EventCt = vec2(elapsedTime * PlanetFrames[planetIndex].PositionHigh.w, 0.0);
        float first;
        float footprint = width * radius / surface.Radius;
        return PlanetEvaluateLocalMaterial(planetIndex, local, chord.Direction, chord.Length * radius,
            true, false, 0.0, footprint, first);
    }
#endif
#endif
    vec3 normal = normalize(SpheroidMap(SpheroidMap(chord.Origin, surface.ShapeAxis), surface.ShapeAxis));
    vec3 view = -chord.Direction;
    vec3 radiance = surface.Emission.rgb;
    if (surface.Material == WorldPhotosphereMaterial)
    {
        float footprint = width / surface.Radius;
        float mu = max(dot(normal, view), sqrt(footprint));
        radiance = starSurfaceRadiance(surface.SurfaceIndex - 1u,
            normalize(SpheroidMap(chord.Origin, surface.ShapeAxis)), normal, view, elapsedTime, footprint / mu, surface.ObservationClock.xy);
        float size = surface.Radius / width;
        if (size < 6.0)
            radiance = mix(starDiskRadiance(surface.SurfaceIndex - 1u, view, elapsedTime, surface.ObservationClock.xy),
                radiance, smoothstep(2.0, 6.0, size));
    }
#ifndef NPGS_STAR_MESH
    else if (surface.Material == WorldDenseStarMaterial)
    {
        vec2 phase = WorldDenseStarPhases(elapsedTime, max(surface.RotationPeriod, 1e-6), surface.ObservationClock.xy);
        radiance *= pow(DenseStarTemperatureFactor(normal, phase.x, phase.y, CatalogNoise), 4.0);
    }
    else if (surface.Material == WorldDiffuseSurfaceMaterial)
        radiance *= 0.2 + 0.8 * max(0.0, dot(normal, view));
#endif
    return WorldVolume(radiance, 0.0);
}

WorldVolumeResult WorldFlatMaterialMean(WorldFlatMeanAddress meanAddress, WorldSurface surface, vec3 view, bool direct, float elapsedTime)
{
    if (surface.Material == WorldNebulaMaterial)
    {
        vec4 mean = WorldCloudMean(meanAddress.Slot, view, direct);
        return WorldVolume(mean.rgb, 1.0 - WorldCloudOpacity(meanAddress.Slot, view, direct));
    }
    if (surface.Material == WorldPhotosphereMaterial)
        return WorldVolume(starDiskRadiance(surface.SurfaceIndex - 1u, -view, elapsedTime, surface.ObservationClock.xy), 0.0);
    float bound = WorldSurfaceBound(surface) / surface.Radius;
    float opacity = 1.0;
    if (surface.Material == WorldGiantMaterial)
    {
        if (!meanAddress.Available) opacity = WorldCatalogGiantTemplate(surface.Temperature).a / (bound * bound);
        else opacity = FarSource.StarMean[meanAddress.Slot].a;
    }
    return WorldVolume(surface.Emission.rgb / (bound * bound), 1.0 - opacity);
}

WorldVolumeResult WorldEvaluateFlatProxy(WorldFlatMeanAddress meanAddress, WorldSurface surface, vec4 start, vec4 startLow, vec4 event, vec4 eventLow,
    vec4 end, vec4 endLow, vec4 momentum, float observerEnergy, bool direct, float width)
{
    vec4 emitter = WorldBoost(vec4(0.0, 0.0, 0.0, 1.0), -surface.Velocity.xyz);
    float energy = -dot(vec4(momentum.xyz, -momentum.w), emitter);
    float shift = clamp(observerEnergy / max(energy, 1e-20), 0.01, 100.0);
    vec3 centerOffset = WorldSurfaceCameraOffset(surface, event.w, eventLow.w);
    float bound = WorldSurfaceBound(surface);
    float size = bound / width;
    // 有限段的两个补偿端点独立换系，材质只接收物体尺度的局部弦。
    bool complete;
    vec4 tangent = -momentum / length(momentum.xyz);
    WorldSurfaceLine line = WorldPrepareSurfaceLine(surface, start, startLow, tangent);
    float materialTime, materialTimeRate;
    WorldVolumeChord chord = WorldSurfaceChord(surface, line, start, startLow, end, endLow,
        tangent.w, complete, materialTime, materialTimeRate);
    WorldVolumeResult material = WorldVolume(vec3(0.0), 1.0);
    if (!WorldSurfaceIsVolume(surface) && chord.Length > 0.0)
    {
        vec3 localStart = WorldSurfaceLineEvent(surface, line, start, startLow) / surface.Radius;
        vec3 mappedStart = SpheroidMap(localStart, surface.ShapeAxis);
        if (dot(mappedStart, mappedStart) < 1.0)
        {
            vec3 impact = cross(chord.Direction, cross(chord.Origin, chord.Direction));
            float halfChord = SpheroidInterval(impact, chord.Direction, 1.0, surface.ShapeAxis).y;
            float last = dot(WorldSurfaceLineEvent(surface, line, end, endLow) / surface.Radius, chord.Direction);
            if (last < halfChord) chord.Length = 0.0;
            else
            {
                materialTime += (halfChord - dot(chord.Origin, chord.Direction)) * materialTimeRate;
                chord.Origin = impact + halfChord * chord.Direction;
            }
        }
    }
    // 被传播段端点截断的体积只能积分实际弦，不能套用完整对象的远景光量。
    vec3 direction = normalize(-momentum.xyz);
    float blend = complete && Scene.CausalSign < 0 ? 1.0 - smoothstep(1.0, 2.0, size) : 0.0;
    if (blend < 1.0 && chord.Length > 0.0)
    {
        float materialWidth = width;
        if (surface.Material == WorldPhotosphereMaterial)
        {
            vec3 localStart = WorldSurfaceLineEvent(surface, line, start, startLow) / surface.Radius;
            float angle = direct ? 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y
                : width / max(length(localStart) * surface.Radius, 1e-20);
            // 贴面时光束只传播到真实交点；星心距离用于覆盖，不用于滤掉表面细节。
            materialWidth = length(chord.Origin - localStart) * surface.Radius * angle;
        }
        material = WorldSampleFlatMaterial(meanAddress, surface, chord,
            materialTime, max(materialWidth, 1e-8));
    }
    if (blend > 0.0)
    {
        vec3 view = direct ? normalize(centerOffset) : direction;
        mat3 basis = WorldSourceFrame(view);
        vec3 impact = cross(direction, cross(line.Relative, direction));
        vec2 offset = vec2(dot(impact, basis[0]), dot(impact, basis[1]));
        float area = 3.14159265359 * bound * bound;
        mat2 ellipse = SpheroidProjectedDisk(view, basis[0], basis[1], surface.ShapeAxis);
        float ratio = SpheroidProjectedRatio(view, surface.ShapeAxis);
        float weight = direct ? WorldRelativeSpheroidWeight(centerOffset, view, bound, surface.ShapeAxis)
            : area * ratio / (width * width) * WorldDiskDistribution(offset / width, (bound / width) * ellipse);
        WorldVolumeResult mean = WorldFlatMaterialMean(meanAddress, surface, view, direct, materialTime);
        material.Radiance = mix(material.Radiance, mean.Radiance * weight, blend);
        material.Transmission = mix(material.Transmission,
            1.0 - clamp((1.0 - mean.Transmission) * weight, 0.0, 1.0), blend);
    }
    material.Radiance *= pow(shift, 4.0);
    return material;
}

#endif

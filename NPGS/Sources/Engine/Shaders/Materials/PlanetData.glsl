#ifndef NPGS_PLANET_DATA
#define NPGS_PLANET_DATA

#include "PlanetGeometry.h"

struct PlanetClimateData
{
    vec4 Control;
    vec4 SnowOptics;
    vec4 IceOptics;
    vec4 ThermalEmission;
    vec4 Substellar;
    vec4 Temperature[16];
    vec4 Phase[32];
};

struct PlanetData
{
    vec4 Shape;
    vec4 Rayleigh;
    vec4 MieScattering;
    vec4 MieExtinction;
    vec4 Absorption;
    vec4 Ground;
    vec4 Ocean;
    vec4 Thermal;
    vec4 SpinAxis;
    vec4 Geometry;
    vec4 Chemistry;
    uvec4 State;
    uvec4 Lighting;
    vec4 Terrain;
    vec4 OceanWaves;
    vec4 RingShape;
    vec4 RingOptics;
    vec4 Geology;
    vec4 TerrainBounds;
    vec4 Evolution;
    vec4 MeanSurface;
    vec4 WaveModes[12];
    vec4 WaveFrequencies[3];
};

bool PlanetHasWaterReflection(PlanetData planet)
{
    return planet.Ocean.w >= 0.0 && planet.Ocean.y > 0.0;
}

struct PlanetStoredData
{
    PlanetData Surface;
    PlanetClimateData Climate;
};

layout(std430, set = 0, binding = 22) readonly buffer PlanetMaterialBuffer
{
    uvec4 PlanetCounts;
    PlanetStoredData Planets[];
};

bool PlanetHasIncidentVolume(PlanetData planet)
{
#ifdef NPGS_PLANET_VIEW_CAPABILITY
    // Host selection requires a positive gas/cloud diffuse field.
    return true;
#else
    return planet.State.w>0u || any(greaterThan(planet.Rayleigh.rgb+planet.MieExtinction.rgb
        +planet.Absorption.rgb,vec3(0.0)));
#endif
}

// The solid-atmosphere column extends to space. Giant columns currently
// retain their cloud envelope; their deep convective boundary is independent.
bool PlanetHasDiffuseGas(PlanetData planet)
{
    return planet.Shape.w>0.0 && planet.Rayleigh.w>0.0
        && any(greaterThan(planet.Rayleigh.rgb,vec3(0.0)));
}

bool PlanetHasDiffuseField(PlanetData planet)
{
    return planet.State.w>0u || PlanetHasDiffuseGas(planet);
}

float PlanetOpaqueHeight(PlanetData planet)
{
    return planet.Ocean.x > 0.0 ? max(planet.TerrainBounds.x, planet.Terrain.z) : planet.TerrainBounds.x;
}

float PlanetBoundRatio(uint index)
{
    PlanetData planet = Planets[index].Surface;
    return max(planet.Shape.x + planet.Shape.z,
        length(planet.RingShape.yz)) / planet.Shape.x;
}

// 同心扁椭球 -> 球面密度坐标，输入/输出均使用同一长度单位。
vec3 PlanetDensityPosition(PlanetData planet, vec3 position)
{
    vec3 axis = planet.SpinAxis.xyz;
    return position + axis * (dot(position, axis) * (planet.Geometry.z + planet.Geometry.w));
}

struct PlanetLocalRay
{
    vec3 Radial;
    float Altitude;
    vec3 Direction;
    float MetricLength;
    float Mu;
    vec3 OriginHigh;
    vec3 OriginLow;
    vec2 EventCt;
};

// 入射位置先在世界入口中完成高精度求差与事件/动量换系；这里仅作椭球密度坐标变换。
PlanetLocalRay PlanetMakeLocalRay(PlanetData planet, vec3 position, vec3 positionLow, vec3 direction)
{
    PlanetSplitVector density = PlanetDensityCoordinates(position, positionLow,
        planet.SpinAxis.xyz, planet.Geometry.zw);
    PlanetLocalRay ray;
    ray.OriginHigh = position;
    ray.OriginLow = positionLow;
    ray.EventCt = vec2(0.0);
    vec3 positionSum = density.High + density.Low;
    float radialLength = length(positionSum);
    ray.Radial = radialLength > 0.0 ? positionSum / radialLength : vec3(0.0);
    ray.Altitude = PlanetPreciseAltitude(density.High, density.Low, planet.Shape.x, planet.Geometry.x);
    vec3 mappedDirection = PlanetDensityPosition(planet, direction);
    ray.MetricLength = length(mappedDirection);
    ray.Direction = mappedDirection / ray.MetricLength;
    ray.Mu = dot(ray.Radial, ray.Direction);
    return ray;
}

PlanetLocalRay PlanetAdvanceLocalRay(PlanetData planet, PlanetLocalRay ray, vec3 direction, vec2 advance)
{
    PlanetSplitVector origin = PlanetSplitAdvance(ray.OriginHigh, ray.OriginLow, direction, advance);
    PlanetLocalRay result = PlanetMakeLocalRay(planet, origin.High, origin.Low, direction);
    result.EventCt = PlanetSplitAdd(ray.EventCt, -advance);
    return result;
}

PlanetLocalRay PlanetReanchorMaterialRay(PlanetData planet, PlanetLocalRay ray, vec3 direction,
    inout float maximumMeters, out vec2 advance)
{
    float bound = max(planet.Shape.x + planet.Shape.z, length(planet.RingShape.yz));
    vec2 projection = PlanetSplitDot(ray.OriginHigh, direction);
    projection.y += dot(ray.OriginLow, direction);
    vec2 candidate = PlanetSplitSum(-projection.x, -2.0 * bound);
    candidate.y -= projection.y;
    advance = vec2(0.0);
    if (!(candidate.x > 0.0)) return ray;
    advance = PlanetSplitSum(candidate.x, candidate.y);
    PlanetLocalRay result = PlanetAdvanceLocalRay(planet, ray, direction, advance);
    vec2 remaining = PlanetSplitSum(maximumMeters, -advance.x);
    maximumMeters = remaining.x + (remaining.y - advance.y);
    return result;
}

vec3 PlanetSurfaceNormal(PlanetData planet, vec3 densityNormal)
{
    // S 对称；实体法线为密度坐标梯度 S^T n，而非椭球中心的径向向量。
    return normalize(PlanetDensityPosition(planet, densityNormal));
}

#endif

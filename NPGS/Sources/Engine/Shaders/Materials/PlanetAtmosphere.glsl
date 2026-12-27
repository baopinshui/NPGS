#ifndef NPGS_PLANET_ATMOSPHERE
#define NPGS_PLANET_ATMOSPHERE
#extension GL_EXT_control_flow_attributes : enable

#include "PlanetData.glsl"
#include "PlanetOptics.h"

const uint PlanetOpticalWidth = 256u;
const uint PlanetOpticalHeight = 128u;

#ifdef NPGS_PLANET_OPTICAL_WRITE
layout(std430, set = 0, binding = 23) buffer PlanetOpticalBuffer
#else
layout(std430, set = 0, binding = 23) readonly buffer PlanetOpticalBuffer
#endif
{
    float PlanetChapmanTable[];
};

float PlanetOutwardLookup(float radius, float height, float mu)
{
    float x = radius / height;
    vec2 size = vec2(PlanetOpticalWidth - 1u, PlanetOpticalHeight - 1u);
    // x > 2^40 的曲率修正低于 FP32 分辨率，末行给出对应极限，不限制物理半径或标高。
    vec2 coordinate = min(PlanetChapmanUv(x, mu), vec2(1.0)) * size;
    uvec2 first = uvec2(min(floor(coordinate), size - 1.0));
    vec2 weight = coordinate - vec2(first);
    weight.y *= (coordinate.y + float(first.y)) / (2.0 * float(first.y) + 1.0);
    uint index = first.y * PlanetOpticalWidth + first.x;
    float a = mix(PlanetChapmanTable[index], PlanetChapmanTable[index + 1u], weight.x);
    float b = mix(PlanetChapmanTable[index + PlanetOpticalWidth],
        PlanetChapmanTable[index + PlanetOpticalWidth + 1u], weight.x);
    return height * mix(a, b, weight.y) / (mu + inversesqrt(1.0 + x));
}

#include "PlanetColumn.h"
#include "PlanetScaledColumn.glsl"
#include "PlanetSegment.h"

// Inward density is exp(-h/H). The radius along a line is convex, so its
// secant bounds h from above and gives an analytic lower bound on optical
// depth. Once every channel exceeds 278 log(2), even an FP32-maximum
// suffix rounds to zero after attenuation.
float PlanetGasVisibleEnd(PlanetData planet, PlanetLocalRay ray, vec2 span)
{
    float height = planet.Rayleigh.w;
    if (planet.Shape.w > 0.0 || !(height > 0.0) || !(span.y > span.x)) return span.y;

    vec3 extinction = planet.Rayleigh.rgb;
    if (planet.MieScattering.w == height) extinction += planet.MieExtinction.rgb;
    if (planet.Absorption.w == height) extinction += planet.Absorption.rgb;
    float weakest = min(extinction.x, min(extinction.y, extinction.z));
    if (!(weakest > 0.0)) return span.y;

    float observerRadius = planet.Shape.x + ray.Altitude;
    float along = fma(observerRadius, ray.Mu, span.x);
    float extent = min(-along, span.y - span.x);
    if (!(extent > 0.0)) return span.y;
    float transverse = observerRadius * sqrt(max(0.0, (1.0 - ray.Mu) * (1.0 + ray.Mu)));
    float firstRadius = length(vec2(transverse, along));
    float lastRadius = length(vec2(transverse, along + extent));
    float slope = (-2.0 * along - extent) / (firstRadius + lastRadius);
    float altitude = ray.Altitude + span.x * ((observerRadius * ray.Mu + along) / (observerRadius + firstRadius));

    // Slope is the decrease in altitude per metre over the entire inward
    // span. For a very dense entrance the constant-density bound suffices.
    // Raising both secant endpoints by their floating-point geometry error
    // preserves the density lower bound for radii much larger than one H.
    float altitudeError = 8.0 * 1.1920928955078125e-7
        * (observerRadius + abs(ray.Altitude) + span.x + extent);
    float logMetres = log(193.0) + log(ray.MetricLength) - log(weakest)
        + (altitude + altitudeError) / height;
    float x = logMetres + log(slope) - log(height);
    float distance = x < -4.0 ? exp(logMetres)
        : (height / slope) * (max(x, 0.0) + log(1.0 + exp(-abs(x))));
    if (!(distance < extent)) return span.y;

    // A deep entry can reach the depth threshold inside one absolute-distance
    // ulp. Round the cutoff outward, retaining a representable emitting layer.
    float end = uintBitsToFloat(floatBitsToUint(span.x + distance) + 1u);
    return end > span.x ? min(end, span.y) : span.y;
}

vec3 PlanetColumnLookup(PlanetData planet, float altitude, float mu)
{
    // CPU support bounds the omitted tangent tail by FLT_MIN optical depth.
    // Incident illumination can therefore use the infinite column directly.
    vec3 heights = vec3(planet.Rayleigh.w, planet.MieScattering.w, planet.Absorption.w);
    vec3 columns;
    [[dont_unroll]] for (int component = 0; component < 3; ++component)
        columns[component] = heights[component] > 0.0
            ? PlanetInfiniteColumn(planet.Shape.x, altitude, mu, heights[component]) : 0.0;
    return columns;
}

vec3 PlanetOpticalDepth(PlanetData planet, vec3 column)
{
    return planet.Rayleigh.xyz * column.x + planet.MieExtinction.xyz * column.y
        + planet.Absorption.xyz * column.z;
}

vec3 PlanetGasOpticalDepth(PlanetData planet, float altitude, float mu, float distance, float metric)
{
    float height=planet.Rayleigh.w;
    bool sharedProfile=height>0.0 && (planet.MieScattering.w==height || all(equal(planet.MieExtinction.rgb,vec3(0.0))))
        && (planet.Absorption.w==height || all(equal(planet.Absorption.rgb,vec3(0.0))));
    if(sharedProfile)
    {
        vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
        return PlanetScaledOpticalDepth(beta,PlanetScaledColumn(planet.Shape.x,altitude,mu,distance,height),metric);
    }

    vec3 depth = vec3(0.0);
    vec3 heights = vec3(planet.Rayleigh.w, planet.MieScattering.w, planet.Absorption.w);
    [[dont_unroll]] for (int component = 0; component < 3; ++component)
    {
        vec3 extinction = component == 0 ? planet.Rayleigh.rgb
            : component == 1 ? planet.MieExtinction.rgb : planet.Absorption.rgb;
        if (any(greaterThan(extinction, vec3(0.0))))
            depth += PlanetScaledOpticalDepth(extinction,
                PlanetScaledColumn(planet.Shape.x, altitude, mu, distance, heights[component]), metric);
    }
    return depth;
}

vec3 PlanetTransmittanceToSpace(PlanetData planet, float altitude, float mu, float metricLength)
{
    if (!(planet.Shape.z > 0.0)) return vec3(1.0);
    float surface = PlanetOpaqueHeight(planet);
    if (planet.Shape.w > 0.0 && PlanetGroundDistance(planet.Shape.x + surface, altitude - surface, mu) >= 0.0) return vec3(0.0);
    if (altitude > planet.Shape.z && mu >= 0.0) return vec3(1.0);
    if (planet.Shape.w == 0.0)
        return exp(-PlanetGasOpticalDepth(planet, altitude, mu,
            PlanetTopDistance(planet.Shape.x, planet.Shape.z, altitude, mu), metricLength));
    return exp(-PlanetOpticalDepth(planet, PlanetColumnLookup(planet, altitude, mu)) / metricLength);
}

vec3 PlanetSegmentTransmittance(PlanetData planet, PlanetLocalRay ray, float first, float last)
{
    if (!(last > first) || !(planet.Shape.z > 0.0)) return vec3(1.0);
    float altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, first);
    float mu = ((planet.Shape.x + ray.Altitude) * ray.Mu + first) / (planet.Shape.x + altitude);
    float distance = last - first;
    if (planet.Shape.w == 0.0)
        return exp(-PlanetGasOpticalDepth(planet, altitude, mu, distance, ray.MetricLength));
    vec3 heights = vec3(planet.Rayleigh.w, planet.MieScattering.w, planet.Absorption.w);
    vec3 column;
    [[dont_unroll]] for (int component = 0; component < 3; ++component)
        column[component] = PlanetFiniteColumn(planet.Shape.x, altitude, mu, distance, heights[component]);
    return exp(-PlanetOpticalDepth(planet, column) / ray.MetricLength);
}

vec3 PlanetDensity(PlanetData planet, float altitude)
{
    return vec3(planet.Rayleigh.w > 0.0 ? exp(-altitude / planet.Rayleigh.w) : 0.0,
        planet.MieScattering.w > 0.0 ? exp(-altitude / planet.MieScattering.w) : 0.0,
        planet.Absorption.w > 0.0 ? exp(-altitude / planet.Absorption.w) : 0.0);
}

#endif

#ifndef NPGS_PLANET_RADIATIVE_MEASURE
#define NPGS_PLANET_RADIATIVE_MEASURE
#include "PlanetAtmosphere.glsl"

const float PlanetMeasureNodes[32] = float[32](
    0.00136806907526, 0.00719424422737, 0.0176188722062, 0.0325469620311,
    0.051839422117, 0.0753161931337, 0.102758102016, 0.13390894063,
    0.168477866535, 0.20614212138, 0.246550045534, 0.289324361935,
    0.334065698859, 0.380356318874, 0.427764019209, 0.475846167156,
    0.524153832844, 0.572235980791, 0.619643681126, 0.665934301141,
    0.710675638065, 0.753449954466, 0.79385787862, 0.831522133465,
    0.86609105937, 0.897241897984, 0.924683806866, 0.948160577883,
    0.967453037969, 0.982381127794, 0.992805755773, 0.998631930925);

const float PlanetMeasureWeights[32] = float[32](
    0.00350930500473, 0.00813719736545, 0.0126960326546, 0.0171369314565,
    0.0214179490111, 0.0254990296312, 0.0293420467393, 0.0329111113882,
    0.0361728970544, 0.0390969478935, 0.0416559621135, 0.0438260465022,
    0.0455869393479, 0.0469221995404, 0.0478193600396, 0.0482700442574,
    0.0482700442574, 0.0478193600396, 0.0469221995404, 0.0455869393479,
    0.0438260465022, 0.0416559621135, 0.0390969478935, 0.0361728970544,
    0.0329111113882, 0.0293420467393, 0.0254990296312, 0.0214179490111,
    0.0171369314565, 0.0126960326546, 0.00813719736545, 0.00350930500473);

// Geometry and outgoing extinction are independent of the incident illumination.
// The shared-profile rule integrates constants exactly in each spectral channel.
struct PlanetMeasureGeometry
{
    float MinimumAltitude;
    float MinimumRadius;
    float AlongMinimum;
    float Closest;
    float Shift;
    float Scale;
};
struct PlanetMeasureInterval
{
    float Begin;
    float Altitude;
    float Mu;
    float Column;
    float Reference;
    float ReferenceMass;
    float Side;
    vec2 Edges;
    vec3 ColumnMass;
};
struct PlanetMeasureSample
{
    float Distance;
    float Altitude;
    vec3 Weight;
};

bool PlanetHasSharedProfile(PlanetData planet)
{
    return planet.Rayleigh.w > 0.0
        && (!any(greaterThan(planet.MieExtinction.rgb, vec3(0.0)))
            || planet.MieScattering.w == planet.Rayleigh.w)
        && (!any(greaterThan(planet.Absorption.rgb, vec3(0.0)))
            || planet.Absorption.w == planet.Rayleigh.w);
}

PlanetMeasureGeometry PlanetMakeMeasureGeometry(PlanetData planet, PlanetLocalRay ray, vec4 segment)
{
    PlanetMeasureGeometry geometry;
    geometry.Closest = clamp(-(planet.Shape.x + ray.Altitude) * ray.Mu, segment.x, segment.y);
    geometry.MinimumAltitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, geometry.Closest);
    geometry.MinimumRadius = planet.Shape.x + geometry.MinimumAltitude;
    geometry.AlongMinimum = abs((planet.Shape.x + ray.Altitude) * ray.Mu + geometry.Closest);
    geometry.Shift = geometry.AlongMinimum / sqrt(2.0 * planet.Rayleigh.w * geometry.MinimumRadius);
    geometry.Scale = 1.0 / (sqrt(1.0 + geometry.Shift * geometry.Shift) + geometry.Shift);
    return geometry;
}

PlanetMeasureInterval PlanetMakeMeasureInterval(PlanetData planet, PlanetLocalRay ray,
    vec4 segment, PlanetMeasureGeometry geometry, float begin, float end)
{
    PlanetMeasureInterval interval;
    interval.Begin = begin;
    interval.Altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, begin);
    interval.Mu = ((planet.Shape.x + ray.Altitude) * ray.Mu + begin)
        / (planet.Shape.x + interval.Altitude);
    interval.Column = PlanetFiniteColumn(planet.Shape.x, interval.Altitude, interval.Mu,
        end - begin, planet.Rayleigh.w);
    vec3 beta = planet.Rayleigh.rgb + planet.MieExtinction.rgb + planet.Absorption.rgb;
    interval.Reference = 3.402823466e38;
    for (int channel = 0; channel < 3; ++channel)
        if (beta[channel] > 0.0) interval.Reference = min(interval.Reference, beta[channel]);
    float depth = interval.Reference * interval.Column / ray.MetricLength;
    interval.ReferenceMass = depth * PlanetSegmentIntegral(vec3(depth)).x;
    float entryAltitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, segment.x);
    float entryMu = ((planet.Shape.x + ray.Altitude) * ray.Mu + segment.x)
        / (planet.Shape.x + entryAltitude);
    float preceding = PlanetFiniteColumn(planet.Shape.x, entryAltitude, entryMu,
        begin - segment.x, planet.Rayleigh.w) / ray.MetricLength;
    vec3 channelDepth = beta * (interval.Column / ray.MetricLength);
    interval.ColumnMass = exp(-beta * preceding) * PlanetSegmentIntegral(channelDepth)
        * (interval.Column / ray.MetricLength);
    interval.Side = end <= geometry.Closest ? -1.0 : 1.0;
    vec2 offset = abs(vec2(begin, end) - geometry.Closest);
    vec2 square = offset * (2.0 * geometry.AlongMinimum + offset);
    vec2 gap = square / (sqrt(geometry.MinimumRadius * geometry.MinimumRadius + square)
        + geometry.MinimumRadius) / planet.Rayleigh.w;
    vec2 q = geometry.Shift == 0.0 ? sqrt(gap)
        : gap / (sqrt(geometry.Shift * geometry.Shift + gap) + geometry.Shift);
    interval.Edges = q / (q + geometry.Scale);
    return interval;
}

vec3 PlanetMeasureDensityPoint(PlanetData planet, PlanetMeasureGeometry geometry,
    PlanetMeasureInterval interval, float coordinate)
{
    float t = mix(interval.Edges.x, interval.Edges.y, coordinate);
    float q = geometry.Scale * t / (1.0 - t);
    float altitudeGap = planet.Rayleigh.w * q * (q + 2.0 * geometry.Shift);
    float square = altitudeGap * (2.0 * geometry.MinimumRadius + altitudeGap);
    float along = sqrt(geometry.AlongMinimum * geometry.AlongMinimum + square);
    float distance = geometry.Closest + interval.Side * (geometry.Shift == 0.0
        ? along : square / (along + geometry.AlongMinimum));
    // Analytically cancel the removable tangent singularity before evaluation.
    float ratio = geometry.Shift == 0.0
        ? inversesqrt(planet.Rayleigh.w * (2.0 * geometry.MinimumRadius + altitudeGap))
        : (q + geometry.Shift) / along;
    float jacobian = 2.0 * planet.Rayleigh.w * ratio * (geometry.MinimumRadius + altitudeGap)
        * geometry.Scale / ((1.0 - t) * (1.0 - t)) * abs(interval.Edges.y - interval.Edges.x);
    return vec3(distance, geometry.MinimumAltitude + altitudeGap, jacobian);
}

PlanetMeasureSample PlanetReadMeasureSample(PlanetData planet, PlanetLocalRay ray,
    PlanetMeasureGeometry geometry, PlanetMeasureInterval interval, uint node)
{
    PlanetMeasureSample pointSample;
    pointSample.Distance = interval.Begin;
    pointSample.Altitude = interval.Altitude;
    pointSample.Weight = vec3(0.0);
    if (!(interval.ReferenceMass > 0.0)) return pointSample;
    float fraction = PlanetMeasureNodes[node] * interval.ReferenceMass;
    float opticalDistance = fraction < 0.01
        ? fraction * (1.0 + fraction * (0.5 + fraction / 3.0)) : -log(1.0 - fraction);
    float target = opticalDistance * ray.MetricLength / interval.Reference;
    float lower = 0.0, upper = 1.0;
    float coordinate = target / interval.Column;
    for (int iteration = 0; iteration < 12; ++iteration)
    {
        vec3 point = PlanetMeasureDensityPoint(planet, geometry, interval, coordinate);
        float value = PlanetFiniteColumn(planet.Shape.x, interval.Altitude, interval.Mu,
            point.x - interval.Begin, planet.Rayleigh.w);
        if (value < target) lower = coordinate;
        else upper = coordinate;
        float derivative = exp(-point.y / planet.Rayleigh.w) * point.z;
        float next = coordinate - (value - target) / derivative;
        coordinate = next >= lower && next <= upper ? next : 0.5 * (lower + upper);
    }
    vec3 point = PlanetMeasureDensityPoint(planet, geometry, interval, coordinate);
    pointSample.Distance = point.x;
    pointSample.Altitude = point.y;
    vec3 beta = planet.Rayleigh.rgb + planet.MieExtinction.rgb + planet.Absorption.rgb;
    pointSample.Weight = PlanetMeasureWeights[node]
        * exp(-(beta - vec3(interval.Reference)) * (target / ray.MetricLength));
    return pointSample;
}
#endif

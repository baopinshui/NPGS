#ifndef NPGS_PLANET_AURORA
#define NPGS_PLANET_AURORA

#include "PlanetEmissionData.glsl"

float PlanetAuroraDeposition(vec4 coefficients, float logY)
{
    return exp(log(coefficients.x) + coefficients.y * logY
        - coefficients.z * exp(coefficients.w * logY));
}

vec3 PlanetAuroraEmission(uint index, vec3 radial, float altitude, float footprintMeters)
{
    PlanetAuroraModel model = PlanetEmissions[index].Aurora;
    vec4 frame = PlanetFrames[index].Aurora;
    if (!(frame.x > 0.0 && altitude >= 0.0 && altitude < model.Profile.w)) return vec3(0.0);
    vec3 body = PlanetCloudBodyRadial(index, radial);
    float cosine = dot(body, model.Axis.xyz);
    float radiusRatio = 1.0 + altitude / Planets[index].Surface.Shape.x;
    float footCosine = sqrt(max(0.0, 1.0 - (1.0 - cosine * cosine) / radiusRatio));
    float latitude = (footCosine - frame.y) / (frame.z - frame.y);
    if (!(latitude > 0.0 && latitude < 1.0)) return vec3(0.0);
    // sin(theta)dtheta=dcos(theta)，6u(1-u)在两半球椭圆中的面积均值为一。
    float oval = 6.0 * latitude * (1.0 - latitude);
    mat3 basis = PlanetFieldBasis(model.Axis.xyz);
    vec3 local = transpose(basis) * body;
    float longitude = atan(local.y, local.x);
    float transverse = Planets[index].Surface.Shape.x * sqrt(max(0.0, 1.0-cosine*cosine));
    float filterWidth = footprintMeters / max(transverse, footprintMeters);
    float phase = 6.28318530718 * frame.w;
    float curtain = 1.0 + 0.28 * exp(-0.5 * pow(23.0 * filterWidth, 2.0)) * cos(23.0 * longitude - phase)
        + 0.14 * exp(-0.5 * pow(61.0 * filterWidth, 2.0)) * cos(61.0 * longitude + 2.0 * phase);
    float scaledAltitude = altitude / model.Profile.x;
    float logY = model.Profile.y - 0.7 * scaledAltitude;
    float profile = (PlanetAuroraDeposition(model.DepositionA, logY)
        + PlanetAuroraDeposition(model.DepositionB, logY)) * model.Profile.z / model.Profile.x;
    float column = model.Axis.w * exp(-scaledAltitude);
    vec3 spectrum = model.Green.rgb / (1.0 + column / model.Green.w)
        + model.Red.rgb / (1.0 + column / model.Red.w) + model.Blue.rgb;
    return frame.x * (oval * curtain * profile / (radiusRatio * radiusRatio)) * spectrum;
}

vec3 PlanetIntegrateAurora(uint index, PlanetLocalRay ray, vec3 direction, vec4 gas,
    PlanetRingSegments rings, float footprintMeters)
{
    PlanetAuroraModel model = PlanetEmissions[index].Aurora;
    if (!(PlanetFrames[index].Aurora.x > 0.0)) return vec3(0.0);
    vec4 interval = PlanetClipSegment(Planets[index].Surface.Shape.x, model.Profile.w, ray.Altitude,
        ray.Mu, gas.y, false);
    if (interval.w == 0.0) return vec3(0.0);
    vec2 physical = interval.xy / ray.MetricLength;
    float target = max(model.Profile.x / 3.0, footprintMeters);
    uint samples = uint(clamp(ceil((physical.y - physical.x) / target), 8.0, 128.0));
    float step = (physical.y - physical.x) / float(samples);
    vec3 light = vec3(0.0);
    for (uint i = 0u; i < samples; ++i)
    {
        float distance = physical.x + (float(i) + 0.5) * step;
        float mapped = distance * ray.MetricLength;
        float altitude = PlanetAltitude(Planets[index].Surface.Shape.x, ray.Altitude, ray.Mu, mapped);
        vec3 radial = normalize(ray.Radial + mapped / (Planets[index].Surface.Shape.x + ray.Altitude) * ray.Direction);
        vec3 source = PlanetAuroraEmission(index, radial, altitude, footprintMeters);
        if (all(equal(source, vec3(0.0)))) continue;
        vec3 transmission = PlanetSegmentTransmittance(Planets[index].Surface, ray, 0.0, mapped)
            * PlanetCloudSegmentTransmission(index, ray, 0.0, distance, footprintMeters);
        float ringLength = 0.0;
        for (int side = 0; side < rings.Count; ++side)
        {
            PlanetPathInterval ring = PlanetRingIntervalAt(rings, side);
            vec2 last = PlanetPathMinimum(vec2(distance, 0.0), ring.Last);
            ringLength += max(0.0, PlanetSplitDifference(last, ring.First));
        }
        if (ringLength > 0.0)
            transmission *= exp(-Planets[index].Surface.RingShape.w * ringLength / (2.0 * Planets[index].Surface.RingShape.z));
        light += step * transmission * source;
    }
    return light;
}
#endif

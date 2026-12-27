#ifndef NPGS_PLANET_WAVES
#define NPGS_PLANET_WAVES
#include "PlanetWaveSpectrum.h"
#include "PlanetWaveDifferential.h"

struct PlanetWaveSurface
{
    vec3 Normal;
    float Roughness;
};

// 波矢在物体轴中固定；用旋转的高低位将其变回物理世界轴，保持亚米相位。
void PlanetWorldWaveVector(PlanetData planet, PlanetFrame frame, vec3 vector,
    out vec3 high, out vec3 low)
{
    vec3 axis = normalize(planet.SpinAxis.xyz);
    vec3 parallel = axis * dot(axis, vector);
    vec3 tangent = vector - parallel;
    vec3 crossAxis = cross(axis, vector);
    precise vec3 cosineTerm = frame.SurfaceRotation.x * tangent;
    precise vec3 sineTerm = frame.SurfaceRotation.y * crossAxis;
    vec3 error = fma(vec3(frame.SurfaceRotation.x), tangent, -cosineTerm)
        + fma(vec3(frame.SurfaceRotation.y), crossAxis, -sineTerm)
        + frame.SurfaceRotation.z * tangent + frame.SurfaceRotation.w * crossAxis;
    for (int component = 0; component < 3; ++component)
    {
        vec2 first = PlanetSplitSum(cosineTerm[component], sineTerm[component]);
        vec2 second = PlanetSplitSum(first.x, parallel[component]);
        high[component] = second.x;
        low[component] = first.y + second.y + error[component];
    }
}

vec2 PlanetWaveSeconds(vec2 eventCt)
{
    // c=299792448+10，两项除法保留光行时低位，避免先将ct高低位合并。
    float high = eventCt.x / 299792448.0;
    float low = (fma(-high, 299792448.0, eventCt.x) + eventCt.y - high * 10.0) / 299792448.0;
    return PlanetSplitSum(high, low);
}

float PlanetWaveAngle(PlanetLocalRay point, vec3 k, vec3 kLow, vec2 seconds, float frequency, float framePhase)
{
    vec2 phase = PlanetSplitDot(point.OriginHigh, k);
    phase = PlanetSplitAdd(phase, vec2(dot(point.OriginLow, k) + dot(point.OriginHigh, kLow), 0.0));
    precise float temporal = frequency * seconds.x;
    vec2 time = vec2(temporal, fma(frequency, seconds.x, -temporal) + frequency * seconds.y);
    phase = PlanetSplitAdd(PlanetSplitAdd(phase, -time), vec2(-framePhase, 0.0));
    return 6.28318530718 * PlanetWaveCycles(phase.x, phase.y);
}

PlanetWaveSurface PlanetReadWaveGeometry(uint index, PlanetLocalRay point, vec3 radial, float footprintMeters,
    vec3 positionDx, vec3 positionDy, vec3 macroDx, vec3 macroDy, vec2 distanceDerivative,
    bool differentiate, out vec3 normalDx, out vec3 normalDy)
{
    PlanetData planet = Planets[index].Surface;
    PlanetFrame frame = PlanetFrames[index];
    vec3 normal = PlanetSurfaceNormal(planet, radial);
    PlanetWaveSurface result = PlanetWaveSurface(normal, planet.Ocean.w);
    normalDx = macroDx;
    normalDy = macroDy;
    if (!(planet.Ocean.y > 0.0 && planet.OceanWaves.y > 0.0 && planet.Ocean.w > 0.0)) return result;
    vec2 seconds = PlanetWaveSeconds(point.EventCt);
    vec3 slope = vec3(0.0), slopeDx = vec3(0.0), slopeDy = vec3(0.0);
    float resolvedSlope = 0.0;
    for (uint wave = 0u; wave < 12u; ++wave)
    {
        vec4 mode = planet.WaveModes[wave];
        vec3 k, kLow;
        PlanetWorldWaveVector(planet, frame, mode.xyz, k, kLow);
        vec3 tangent = k - normal * dot(normal, k);
        vec2 bandWeights = PlanetWavePartition(6.28318530718 * length(tangent) * footprintMeters);
        if (bandWeights.x <= 1e-5) continue;
        float frequency = planet.WaveFrequencies[wave / 4u][wave % 4u];
        float angle = PlanetWaveAngle(point, k, kLow, seconds, frequency, frame.WavePhases[wave / 4u][wave % 4u]);
        float amplitude = mode.w * bandWeights.x;
        if (differentiate)
        {
            vec2 phaseDerivative = vec2(dot(k+kLow, positionDx), dot(k+kLow, positionDy))
                + (frequency / 299792458.0) * distanceDerivative;
            PlanetWaveSlopeJet jet = PlanetWaveSlopeDifferential(normal, macroDx, macroDy,
                k, amplitude, angle, phaseDerivative);
            slope += jet.Value;
            slopeDx += jet.Dx;
            slopeDy += jet.Dy;
        }
        else slope -= (6.28318530718 * amplitude * sin(angle)) * tangent;
        resolvedSlope += 19.7392088022 * amplitude * amplitude * dot(tangent, tangent);
    }
    vec3 gradient = normal - slope;
    float magnitude = length(gradient);
    result.Normal = gradient / magnitude;
    if (differentiate)
    {
        vec3 dx = macroDx - slopeDx, dy = macroDy - slopeDy;
        normalDx = (dx - result.Normal * dot(result.Normal, dx)) / magnitude;
        normalDy = (dy - result.Normal * dot(result.Normal, dy)) / magnitude;
    }
    // 分辨波段退出统计斜率方差，避免同一波段同时成为几何波纹与粗糙BRDF。
    result.Roughness = sqrt(max(0.0, planet.Ocean.w * planet.Ocean.w - resolvedSlope));
    return result;
}

PlanetWaveSurface PlanetReadWaves(uint index, PlanetLocalRay ray, vec3 physicalDirection,
    float distance, vec3 radial, float footprintMeters)
{
    PlanetLocalRay point = PlanetAdvanceLocalRay(Planets[index].Surface, ray, physicalDirection, vec2(distance, 0.0));
    vec3 unusedDx, unusedDy;
    return PlanetReadWaveGeometry(index, point, radial, footprintMeters,
        vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec2(0.0), false, unusedDx, unusedDy);
}
#endif

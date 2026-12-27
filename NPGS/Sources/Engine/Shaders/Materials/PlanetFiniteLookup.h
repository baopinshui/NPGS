#ifndef NPGS_PLANET_FINITE_LOOKUP
#define NPGS_PLANET_FINITE_LOOKUP
#include "PlanetDropletLayout.h"
#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
#include <span>
namespace Npgs::World
{
using glm::vec3;
using glm::vec4;
using glm::mix;
using glm::exp;
using std::sqrt;
using std::log;
using std::min;
using std::abs;
using uint = unsigned;
#define PLANET_FINITE_FUNCTION inline
#define PLANET_FINITE_DATA std::span<const glm::vec4> values,
#define PLANET_FINITE_PASS values,
#define PLANET_FINITE_LOAD(at) values[at]
#else
#define PLANET_FINITE_FUNCTION
#define PLANET_FINITE_DATA
#define PLANET_FINITE_PASS
#define PLANET_FINITE_LOAD(at) PlanetDropletValues[at]
#endif

PLANET_FINITE_FUNCTION vec3 PlanetFiniteGpuRow(PLANET_FINITE_DATA uint base, uint row, float x)
{
    uint first = min(uint(x), PlanetFiniteAngles - 2u);
    uint at = base + row * PlanetFiniteAngles + first;
    return exp(mix(vec3(PLANET_FINITE_LOAD(at)), vec3(PLANET_FINITE_LOAD(at + 1u)), x - float(first)));
}

PLANET_FINITE_FUNCTION vec3 PlanetFiniteGpuPhase(PLANET_FINITE_DATA uint record, float theta, float radius)
{
    vec4 parameters = PLANET_FINITE_LOAD(record);
    float ratio = radius / parameters.x;
    float square = ratio * ratio;
    // GLSL has no log1p. Preserve the point-source limit in FP32.
    float logarithm = square < 0.001f ? square * (1.0f - square * (0.5f - square / 3.0f)) : log(1.0f + square);
    float coordinate = sqrt(logarithm / parameters.y);
    float position = coordinate * float(PlanetFiniteRadii - 1u);
    uint row = min(uint(position), PlanetFiniteRadii - 2u);
    float offset = (theta - radius) * 0.3183098861837907f;
    float limb = sqrt(abs(offset));
    if (offset < 0.0f) limb = -limb;
    float x = 0.5f * float(PlanetFiniteAngles - 1u) * (1.0f + limb);
    uint base = record + 1u;
    vec3 phase = mix(PlanetFiniteGpuRow(PLANET_FINITE_PASS base, row, x),
        PlanetFiniteGpuRow(PLANET_FINITE_PASS base, row + 1u, x), position - float(row));
    float correction = coordinate * float(PlanetFiniteNormalizations - 1u);
    uint first = min(uint(correction), PlanetFiniteNormalizations - 2u);
    uint at = base + PlanetFiniteNormalizationOffset + first;
    return phase * mix(vec3(PLANET_FINITE_LOAD(at)), vec3(PLANET_FINITE_LOAD(at + 1u)), correction - float(first));
}

#ifdef __cplusplus
}
#endif
#undef PLANET_FINITE_FUNCTION
#undef PLANET_FINITE_DATA
#undef PLANET_FINITE_PASS
#undef PLANET_FINITE_LOAD
#endif

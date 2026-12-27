#ifndef NPGS_PLANET_WAVE_DIFFERENTIAL
#define NPGS_PLANET_WAVE_DIFFERENTIAL
#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetWaveDifferential
{
using glm::vec2;
using glm::vec3;
using glm::dot;
using std::sin;
using std::cos;
#define PLANET_WAVE_DIFFERENTIAL_INLINE inline
#else
#define PLANET_WAVE_DIFFERENTIAL_INLINE
#endif

struct PlanetWaveSlopeJet
{
    vec3 Value;
    vec3 Dx;
    vec3 Dy;
};

// 球面/椭球切平面随位置旋转；不能只微分正弦而遗漏投影波矢的变化。
PLANET_WAVE_DIFFERENTIAL_INLINE PlanetWaveSlopeJet PlanetWaveSlopeDifferential(vec3 normal,
    vec3 normalDx, vec3 normalDy, vec3 k, float amplitude, float angle, vec2 phaseDerivative)
{
    float projection = dot(normal, k);
    vec3 tangent = k - normal * projection;
    float a = -6.28318530718f * amplitude * sin(angle);
    float b = -39.4784176044f * amplitude * cos(angle);
    PlanetWaveSlopeJet result;
    result.Value = a * tangent;
    result.Dx = b * phaseDerivative.x * tangent
        - a * (projection * normalDx + normal * dot(normalDx, k));
    result.Dy = b * phaseDerivative.y * tangent
        - a * (projection * normalDy + normal * dot(normalDy, k));
    return result;
}
#ifdef __cplusplus
}
#endif
#undef PLANET_WAVE_DIFFERENTIAL_INLINE
#endif

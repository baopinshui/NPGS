#ifndef NPGS_SINGLE_RADIAL_FADE
#define NPGS_SINGLE_RADIAL_FADE

#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::World
{
using FadeScalar = double;
using FadeValue = glm::dvec2;
inline
#else
#define FadeScalar float
#define FadeValue vec2
#endif

FadeValue SingleRadialFade(FadeScalar radius, FadeScalar boundary)
{
    if (radius <= 100.0)
        return FadeValue(1.0, 0.0);
    if (radius >= boundary)
        return FadeValue(0.0);

    FadeScalar width = boundary - 100.0;
    FadeScalar u = (radius - 100.0) / width;
    FadeScalar v = (boundary - radius) / width;
    FadeScalar u2 = u * u, v2 = v * v;

    // 正系数 Bernstein 求值；拟合推进角度及其斜率增长，避免近似直线段。
    FadeScalar tail = v2 * v2 + 7.0 * u * v2 * v;
    tail += 13.277911376015 * u2 * v2 + 22.129852293358 * u2 * u * v;
    tail += 2.523722642619 * u2 * u2;
    FadeScalar value = v2 * v * tail;
    FadeScalar slope = -u * v2 * (15.444177247971 * v2 * v + 78.424518602954 * u2 * v + 7.571167927858 * u2 * u) / width;
    return FadeValue(value, slope);
}

#ifdef __cplusplus
}
#else
#undef FadeScalar
#undef FadeValue
#endif
#endif

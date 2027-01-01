#ifndef NPGS_SINGLE_RADIAL_FADE
#define NPGS_SINGLE_RADIAL_FADE

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <algorithm>
#include <cmath>
namespace Npgs::World
{
using FadeScalar = double;
using FadeValue = glm::dvec2;
inline
#else
#define FadeScalar float
#define FadeValue vec2
#endif

// 从100Rs到外边界，w及其前两阶导数与两侧相接。
// 在这段用ds=dr+dw/2。弱场偏折中由质量梯度多出的一阶项随之抵消。
// 输入|r|和衰减终止半径，返回权重和它对|r|的导数。
FadeValue SingleRadialFade(FadeScalar radius, FadeScalar boundary)
{
    if (radius <= 100.0)
        return FadeValue(1.0, 0.0);
    if (radius >= boundary)
        return FadeValue(0.0);

    FadeScalar width = boundary - 100.0;
    FadeScalar u = (radius - 100.0) / width;
    FadeScalar v = (boundary - radius) / width;
    FadeScalar v2 = v * v;
    FadeScalar weight = v2 * v2 * (1.0 + u * (4.0 + 10.0 * u));
    FadeScalar slope = -60.0 * u * u * v2 * v / width;
    return FadeValue(weight, slope);
}

#ifdef __cplusplus
inline
#endif
// w对半径的二阶导数，输入仍以该场项的Rs为单位。
FadeScalar SingleRadialFadeSecond(FadeScalar radius, FadeScalar boundary)
{
    if (radius <= 100.0 || radius >= boundary)
        return 0.0;

    FadeScalar width = boundary - 100.0;
    FadeScalar u = (radius - 100.0) / width;
    FadeScalar v = (boundary - radius) / width;
    return -60.0 * u * v * v * (2.0 - 5.0 * u) / (width * width);
}

#ifdef __cplusplus
inline
#endif
// 在淡出层沿r积分。first、end为|r|，side为r的符号，boundary为淡出终点。
// dT/ds=2μ/Δ，dφ/ds=a(dT/ds)/(r²+a²)，返回时间差和绕Y轴的转角。
FadeValue SingleFarShift(FadeScalar first, FadeScalar end, FadeScalar side,
                         FadeScalar M, FadeScalar a, FadeScalar Q2, FadeScalar boundary)
{
#ifdef __cplusplus
    using std::min;
    using std::sqrt;
#endif
    FadeValue shift = FadeValue(0.0);
    // s=√|r|，6点Gauss求积。外半径501Rs时只积一段。
    do
    {
        FadeScalar last = min(6.0 * first, end);
        FadeScalar left = sqrt(first);
        FadeScalar h = 0.5 * (sqrt(last) - left);
        FadeValue integral = FadeValue(0.0);
        for (int i = 0; i < 6; ++i)
        {
            FadeScalar node = i < 2 ? 0.238619186083197 : i < 4 ? 0.661209386466265 : 0.932469514203152;
            FadeScalar weight = i < 2 ? 0.467913934572691 : i < 4 ? 0.360761573048139 : 0.171324492379170;
            FadeScalar s = left + h + ((i & 1) == 0 ? -h : h) * node;
            FadeScalar r = side * s * s;
            FadeValue fade = SingleRadialFade(s * s, boundary);
            FadeScalar mass = (2.0 * M * r - Q2) * fade.x;
            FadeScalar rr = r * r + a * a;
            FadeScalar time = weight * s * (1.0 + 0.5 * side * fade.y) * mass / (rr - mass);
            integral += FadeValue(time, time / rr);
        }
        shift += 4.0 * side * h * FadeValue(integral.x, a * integral.y);
        first = last;
    } while (first < end);
    return shift;
}

#ifdef __cplusplus
}
#else
#undef FadeScalar
#undef FadeValue
#endif
#endif

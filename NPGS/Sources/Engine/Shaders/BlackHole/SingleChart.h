#ifndef NPGS_SINGLE_CHART
#define NPGS_SINGLE_CHART

// 裸奇环的方位角原函数 ∫dr/Δ，取正宇宙无穷远处为零。
// x = r - M，k² = a² + Q² - M²。用 atan2 避免远处两个 π/2 相减。
// 穿盘后仍沿用同一个积分常数。时间换系保留原来的零点。
#ifdef __cplusplus
#include <cmath>
namespace Npgs
{
inline double NakedKerrPhaseIntegral(double x, double k)
{
    return -std::atan2(k, x) / k;
}
}
#else

// 已判定为裸奇环后，补回 Q² - M² 的舍入余项，并融合 a² 的乘加。
// 接近极端时，先将 a² 舍入到 float 再减 M² 会放大 1/k 的误差。
float NakedKerrGapSquared(float M, float a, float Q2)
{
    precise float M2 = M * M;
    precise float offset = Q2 - M2;
    precise float part = offset - Q2;
    precise float error = (Q2 - (offset - part)) - (M2 + part);
    precise float k2 = fma(a, a, offset) + error;
    return k2;
}

float NakedKerrPhaseIntegral(float x, float k)
{
    return -atan(k, x) / k;
}
#endif

#endif

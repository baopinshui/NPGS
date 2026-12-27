#ifndef NPGS_PLANET_WAVE_SPECTRUM
#define NPGS_PLANET_WAVE_SPECTRUM

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetWaves
{
using glm::vec2;
using glm::vec3;
using glm::dot;
using glm::max;
using glm::min;
using std::sqrt;
using std::exp;
using std::tanh;
using std::cos;
using std::sin;
using std::floor;
#define PLANET_WAVE_INLINE inline
#else
#define PLANET_WAVE_INLINE
#endif

// k: rad/m；水深m、重力m/s²、表面张力N/m、液体密度kg/m³。
PLANET_WAVE_INLINE float PlanetWaveFrequency(float k, float gravity, float depth,
    float surfaceTension, float density)
{
    return sqrt((gravity * k + surfaceTension / density * k * k * k) * tanh(k * depth));
}

// Pierson–Moskowitz 深水充分发展风浪谱 S(k)，单位m³；wind为海面上19.5m处风速。
// 海况未知时风速是明确的模型输入；谱不外推为浅水破碎、毛细尾部或极端风暴模型。
PLANET_WAVE_INLINE float PlanetGravityWaveSpectrum(float k, float gravity, float wind)
{
    if (!(k > 0.0f && gravity > 0.0f && wind > 0.0f)) return 0.0f;
    float peak = 0.877f * 0.877f * gravity / (wind * wind);
    float ratio = peak / k;
    return 0.00405f / (k * k * k) * exp(-1.25f * ratio * ratio);
}

// Gaussian像素足迹对波振幅的滤波；其余斜率能量交给BRDF，远处不丢失高光能量。
// 返回(显式振幅权重, 未分辨方差权重)，两者平方/方差之和为1。
PLANET_WAVE_INLINE vec2 PlanetWavePartition(float projectedWaveNumber)
{
    float variance = projectedWaveNumber * projectedWaveNumber / 12.0f;
    float resolved = exp(-0.5f * variance);
    // 小足迹下避免1-exp(-x)相消丢掉整条波段的残余方差。
    float unresolved = variance < 0.01f
        ? variance * (1.0f - variance * (0.5f - variance / 6.0f))
        : 1.0f - exp(-variance);
    return vec2(resolved, unresolved);
}

// 周期减法先分别处理高低位，避免米以下波纹在行星尺度坐标上消失。
PLANET_WAVE_INLINE float PlanetWaveCycles(float high, float low)
{
    float value = (high - floor(high)) + (low - floor(low));
    return value - floor(value);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_WAVE_INLINE
#endif

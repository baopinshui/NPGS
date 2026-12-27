#ifndef NPGS_PLANET_TERRAIN_RAY
#define NPGS_PLANET_TERRAIN_RAY

#include "PlanetGeometry.h"
#include "PlanetSegment.h"
#include "PlanetTerrain.h"

#ifdef __cplusplus
namespace Npgs::PlanetTerrainRay
{
using glm::vec2;
using glm::vec3;
using glm::vec4;
using glm::dot;
using glm::length;
using glm::min;
using glm::max;
using glm::normalize;
using glm::sqrt;
using std::abs;
using PlanetGeometry::PlanetSplitVector;
using PlanetGeometry::PlanetSplitAdvance;
using PlanetGeometry::PlanetSplitSum;
using PlanetGeometry::PlanetSplitAdd;
using PlanetGeometry::PlanetSplitDifference;
using PlanetGeometry::PlanetPreciseAltitude;
using PlanetOptics::PlanetClipSegment;
using PlanetOptics::PlanetGroundDistance;
using PlanetTerrain::PlanetTerrainSurface;
using PlanetTerrain::PlanetTerrainSample;
using PlanetTerrain::PlanetImpactExposure;
using PlanetTerrain::PlanetTerrainAmplitudes;
using uint = unsigned;
#define PLANET_TERRAIN_RAY_INLINE inline
#else
#define PLANET_TERRAIN_RAY_INLINE
#endif

// F(x)=1/(1+k*x²) 的 |F'|<=9*sqrt(k)/(8*sqrt(3))，|F''|<=2k。
PLANET_TERRAIN_RAY_INLINE vec2 PlanetTerrainFoldBounds(vec2 bounds, float k)
{
    return 0.65f * sqrt(k) * bounds + vec2(0.0f, 2.0f * k * bounds.x * bounds.x);
}

// 把三线性插值视作三个独立 Bernoulli 变量的期望。角点值位于 [-1,1]，
// 在标准化的一、二阶正交基上系数平方和 <= 1。q 为五次插值权，u=t(1-t)，
// q'²/[q(1-q)]=900u/(10+15u+36u²)<=3.75²，故梯度范数 <= 3.75，
// Hessian 对角项 <= 20/sqrt(3)，非对角二次型 <= 2*3.75²/sqrt(3)。
PLANET_TERRAIN_RAY_INLINE vec2 PlanetTerrainDerivativeBounds(vec4 geology, vec4 evolution)
{
    const float noiseGradient = 3.75f;
    const float noiseHessian = 27.79f;
    const vec2 frequencyRatio = vec2(2.03f, 2.03f * 2.03f);
    vec2 region = vec2(noiseGradient * 2.7f, noiseHessian * 2.7f * 2.7f);
    vec2 belt = frequencyRatio * region;
    vec2 massif = frequencyRatio * belt;
    vec2 hill = frequencyRatio * massif;
    vec4 amplitude = PlanetTerrainAmplitudes(evolution.z);
    vec2 bounds = amplitude.x * region + amplitude.y * belt + amplitude.z * massif + amplitude.w * hill;
    bounds += (0.10f + 0.24f * evolution.y)
        * PlanetTerrainFoldBounds(region + 0.25f * belt + 0.064f * massif, 14.0f);
    bounds += (0.09f * evolution.z)
        * PlanetTerrainFoldBounds(belt + 0.24f * massif + 0.061f * hill, 7.0f);

    // 撞击径向多项式在单位圆内斜率 <= 3.1，径向和切向曲率绝对值 <= 21。
    // 随半径平方缩放后曲率界不再依赖局部支撑大小。
    const vec2 largeImpact = vec2(3.1f * 4.5f / 0.4f, 21.0f * 4.5f * 4.5f / 0.16f);
    const vec2 smallImpact = vec2(3.1f * 11.25f / 0.4f, 21.0f * 11.25f * 11.25f / 0.16f);
    vec2 impact = 0.21f * largeImpact + 0.078f * smallImpact;
    vec2 age = 2.0f * evolution.y * region
        + vec2(0.0f, (1.0f + 2.0f * evolution.y) * evolution.y * region.x * region.x);
    bounds += PlanetImpactExposure(evolution)
        * (impact + 0.288f * age + vec2(0.0f, 2.0f * age.x * impact.x));
    if (geology.x > 0.0f)
    {
        float g = 1.3f * noiseGradient, h = 1.69f * noiseHessian;
        float first = 1.875f / geology.z, second = 5.77350269f / (geology.z * geology.z);
        bounds = 0.2375166f * bounds + geology.x * vec2(first * g, second * g * g + first * h);
    }
    return bounds;
}

struct PlanetTerrainHit
{
    vec2 Distance;
    float Residual;
    uint Samples;
    bool Found;
};

// f(s+u)>=f+f'u-Mu²/2；正根给出下一次采样之前不可能穿面的距离。
// 无试步、回退或重积分；近交点时退化为Newton预测，掠射处保留曲率项。
PLANET_TERRAIN_RAY_INLINE float PlanetTerrainSafeStep(float gap, float derivative, float curvature)
{
    float root = sqrt(derivative * derivative + 2.0f * curvature * gap);
    return derivative < 0.0f ? 2.0f * gap / (root - derivative) : (root + derivative) / curvature;
}

// 输入为物体轴中的球面密度坐标，方向已归一；半径与路径都保留低位。
// 岩面与库存海面作实体并集；观察者在内部时找首次出口，不把内部当作零距离表面。
PLANET_TERRAIN_RAY_INLINE PlanetTerrainHit PlanetTraceTerrain(vec3 origin, vec3 originLow, vec3 direction,
    float radius, float radiusLow, vec4 terrain, vec4 geology, vec4 evolution, vec4 bounds, uint seed,
    bool ocean, float maximum, float footprint, float tolerance)
{
    PlanetTerrainHit result;
    result.Distance = vec2(0.0f);
    result.Residual = 0.0f;
    result.Samples = 0u;
    result.Found = false;
    if (!(maximum > 0.0f)) return result;
    float altitude = PlanetPreciseAltitude(origin, originLow, radius, radiusLow);
    float mu = dot(normalize(origin + originLow), direction);
    float lower = ocean ? max(bounds.x, terrain.z) : bounds.x;
    float upper = ocean ? max(bounds.y, terrain.z) : bounds.y;
    // 球壳只提供搜索包围区间。FP32根的舍入不得把内部出口推过真实海面；
    // 向外扩展包围球的8 ulp尺度覆盖局部二次式误差，真实高度求值不作偏移。
    float rounding = 9.53674316e-7f * radius;
    lower -= rounding;
    upper += rounding;
    vec4 interval = PlanetClipSegment(radius, upper, altitude, mu, maximum, false);
    if (interval.w == 0.0f) return result;
    vec2 cursor = vec2(interval.x, 0.0f);
    if (altitude < lower)
    {
        float exit = PlanetGroundDistance(radius + lower, altitude - lower, mu);
        cursor = vec2(exit, 0.0f);
    }
    // 不让最小球的数值入口超越有限前景。
    if (PlanetSplitDifference(cursor, vec2(interval.y, 0.0f)) > 0.0f) return result;
    float rmin = radius + lower;
    float curvature = bounds.w;
    vec2 previous = cursor;
    float previousGap = 0.0f;
    while (PlanetSplitDifference(vec2(interval.y, 0.0f), cursor) >= 0.0f)
    {
        PlanetSplitVector point = PlanetSplitAdvance(origin, originLow, direction, cursor);
        vec3 radial = normalize(point.High + point.Low);
        float height = PlanetPreciseAltitude(point.High, point.Low, radius, radiusLow);
        PlanetTerrainSample sampleValue = PlanetTerrainSurface(radial, seed, footprint, geology, evolution);
        float ground = terrain.x * sampleValue.Height - terrain.y;
        float radialDerivative = dot(radial, direction);
        float derivative = radialDerivative - terrain.x * dot(sampleValue.Gradient, direction) / (radius + height);
        float gap = height - ground;
        float rockGap = gap, rockDerivative = derivative;
        float waterGap = height - terrain.z;
        if (ocean && waterGap < gap) { gap = waterGap; derivative = radialDerivative; }
        ++result.Samples;
        result.Residual = gap;
        if (abs(gap) <= tolerance)
        {
            result.Distance = cursor;
            result.Found = true;
            return result;
        }
        // FP32 高度场在交点附近可能跨过零。前后两点已夹住表面，
        // 在本步内插值；把异号间距送回安全步长公式会产生负步并往复。
        if ((previousGap < 0.0f && gap > 0.0f) || (previousGap > 0.0f && gap < 0.0f))
        {
            float fraction = previousGap / (previousGap - gap);
            float offset = fraction * PlanetSplitDifference(cursor, previous);
            result.Distance = PlanetSplitAdd(previous, vec2(offset, 0.0f));
            result.Found = true;
            return result;
        }
        previous = cursor;
        previousGap = gap;
        float step = gap < 0.0f ? PlanetTerrainSafeStep(-gap, -derivative, curvature)
            : PlanetTerrainSafeStep(rockGap, rockDerivative, curvature);
        if (ocean && gap > 0.0f)
            step = min(step, PlanetTerrainSafeStep(waterGap, radialDerivative, 1.0f / rmin));
        cursor = PlanetSplitAdd(cursor, vec2(step, 0.0f));
    }
    return result;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_TERRAIN_RAY_INLINE
#endif

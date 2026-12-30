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
using glm::exp;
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
using PlanetTerrain::PlanetTerrainEnvelope;
using PlanetTerrain::PlanetResolveShelf;
using PlanetTerrain::PlanetContinentField;
using PlanetTerrain::PlanetTerrainBroadUpper;
using PlanetTerrain::PlanetTerrainSample;
using PlanetTerrain::PlanetImpactExposure;
using PlanetTerrain::PlanetResidualBound;
using PlanetTerrain::PlanetShelfFrequency;
using PlanetTerrain::PlanetShelfStrength;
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
PLANET_TERRAIN_RAY_INLINE vec2 PlanetTerrainEnvelopeBounds(vec4 geology, vec4 evolution)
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
        // 过渡带 p(1-p) 对 u 的斜率不超过 1.007，曲率不超过 7.03125。
        float slope = g / geology.z;
        bounds += (PlanetShelfStrength * geology.x * evolution.z) *
            vec2(1.007f * slope, 7.03125f * slope * slope + 1.007f * h / geology.z);
    }
    return bounds;
}

PLANET_TERRAIN_RAY_INLINE vec2 PlanetTerrainDerivativeBounds(vec4 geology, vec4 evolution)
{
    vec2 bounds = PlanetTerrainEnvelopeBounds(geology, evolution);
    if (geology.x > 0.0f)
    {
        float amplitude = 0.25f * PlanetShelfStrength * geology.x;
        float slope = PlanetShelfStrength * geology.x * 1.007f * (1.3f * 3.75f) / geology.z;
        vec2 grain = vec2(3.75f * PlanetShelfFrequency,
            27.79f * PlanetShelfFrequency * PlanetShelfFrequency);
        const vec2 ratio = vec2(2.03f, 2.03f * 2.03f);
        vec2 belt = ratio * vec2(3.75f * 2.7f, 27.79f * 2.7f * 2.7f);
        vec2 valley = belt + 0.24f * ratio * belt + 0.061f * ratio * ratio * belt;
        grain = 0.78f * grain + 0.44f * PlanetTerrainFoldBounds(valley, 7.0f);
        bounds += evolution.z * (amplitude * grain + vec2(0.0f, 2.0f * slope * grain.x));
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
    bool ocean, float maximum, float footprint, float tolerance, float waterRange)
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
    float band = exp(-0.5f * (1.3f * footprint) * (1.3f * footprint));
    float envelopeCurvature = bounds.w;
    bool eroded = geology.x > 0.0f && evolution.z > 0.0f;
    // 只有水面高于最小包络，才可能凭大陆场证明整段位于深水区。
    bool deepWater = ocean && geology.x > 0.0f && terrain.x * PlanetResidualBound - terrain.y < terrain.z;
    float closest = (radius + altitude) / rmin;
    float leastCosine2 = 1.0f - closest * closest * (1.0f - mu * mu);
    if (eroded && leastCosine2 < 4.0f * bounds.w * (upper - lower))
    {
        vec2 d = terrain.x * PlanetTerrainEnvelopeBounds(geology, evolution);
        envelopeCurvature = 1.00002f * (1.0f / rmin + (d.y + 2.0f * d.x) / (rmin * rmin));
    }
    vec2 previous = cursor;
    float previousGap = 0.0f;
    while (PlanetSplitDifference(vec2(interval.y, 0.0f), cursor) >= 0.0f)
    {
        PlanetSplitVector point = PlanetSplitAdvance(origin, originLow, direction, cursor);
        vec3 radial = normalize(point.High + point.Low);
        float height = PlanetPreciseAltitude(point.High, point.Low, radius, radiusLow);
        float radialDerivative = dot(radial, direction);
        vec4 broad = vec4(0.0f);
        float waterGap = height - terrain.z;
        float waterStep = 0.0f;
        bool approaching = deepWater && waterGap >= 0.0f && radialDerivative < 0.0f;
        if (approaching) waterStep = -waterGap / radialDerivative;
        // 相机海域内复用整层证明。仍走相同切线步和夹根判断，不移动水面或首交。
        bool submerged = approaching && cursor.x + waterStep < waterRange;
        if (!submerged)
        {
            if (geology.x > 0.0f) broad = PlanetContinentField(radial, seed);
            if (approaching)
            {
                // 海平面外的径向高度为凸函数。到切线预测点之前半径不小于海平面半径。
                // 大陆场的梯度不超过 1.3*3.75，方向变化率不超过 1/rmin。
                float sweep = min(2.0f, waterStep / rmin);
                float upperField = broad.w + 4.875f * (sweep + 1.90734863e-6f);
                float cap = PlanetTerrainBroadUpper(upperField, geology, band);
                submerged = terrain.x * cap - terrain.y < terrain.z;
            }
        }
        float curvature = bounds.w;
        float ground = terrain.z;
        float derivative = radialDerivative;
        if (!submerged)
        {
            PlanetTerrainSample sampleValue = PlanetTerrainEnvelope(radial, seed, footprint, geology, evolution, broad, band);
            float outer = height - (terrain.x * (sampleValue.Height + sampleValue.Shelf.w) - terrain.y);
            // 在上包络之外，可取上包络到射线的更紧曲率界；接近地表才需要细节。
            // 近法向时直接预测完整地形，避免为跨越包络多取样一次。
            if (eroded && outer > tolerance && radialDerivative * radialDerivative < 4.0f * bounds.w * outer)
            {
                sampleValue.Height += sampleValue.Shelf.w;
                sampleValue.Gradient += vec3(sampleValue.Shelf);
                curvature = envelopeCurvature;
            }
            else
            {
                sampleValue = PlanetResolveShelf(sampleValue, radial, seed);
            }
            ground = terrain.x * sampleValue.Height - terrain.y;
            derivative = radialDerivative - terrain.x * dot(sampleValue.Gradient, direction) / (radius + height);
        }
        float gap = height - ground;
        float rockGap = gap, rockDerivative = derivative;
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
        float step = submerged ? waterStep : gap < 0.0f ? PlanetTerrainSafeStep(-gap, -derivative, curvature)
            : PlanetTerrainSafeStep(rockGap, rockDerivative, curvature - 1.0f / rmin);
        // 在实体外，径向高度沿直线为凸函数。岩面下界去掉球面负曲率项，
        // 海面只需用切线求下界；从实体内部找出口时仍保留双侧曲率界。
        if (ocean && !submerged && gap > 0.0f && radialDerivative < 0.0f)
            step = min(step, -waterGap / radialDerivative);
        cursor = PlanetSplitAdd(cursor, vec2(step, 0.0f));
    }
    return result;
}

PLANET_TERRAIN_RAY_INLINE PlanetTerrainHit PlanetTraceTerrain(vec3 origin, vec3 originLow, vec3 direction,
    float radius, float radiusLow, vec4 terrain, vec4 geology, vec4 evolution, vec4 bounds, uint seed,
    bool ocean, float maximum, float footprint, float tolerance)
{
    return PlanetTraceTerrain(origin, originLow, direction, radius, radiusLow, terrain, geology,
        evolution, bounds, seed, ocean, maximum, footprint, tolerance, 0.0f);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_TERRAIN_RAY_INLINE
#endif

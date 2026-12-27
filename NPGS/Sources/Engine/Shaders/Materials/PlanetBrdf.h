#ifndef NPGS_PLANET_BRDF
#define NPGS_PLANET_BRDF

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetBrdf
{
using glm::vec3;
using glm::vec2;
using glm::vec4;
using std::cos;
using std::sin;
using glm::dot;
using glm::cross;
using glm::normalize;
using glm::max;
using glm::sqrt;
using glm::exp;
using std::abs;
using std::asin;
using glm::min;
#define PLANET_BRDF_INLINE inline
#else
#define PLANET_BRDF_INLINE
#endif

// 非偏振介电 Fresnel；eta 为透射侧/入射侧折射率，可用于水面两侧。
PLANET_BRDF_INLINE float PlanetDielectricFresnel(float cosine, float eta)
{
    if (eta == 1.0f) return 0.0f;
    float transmittedSine2 = (1.0f - cosine) * (1.0f + cosine) / (eta * eta);
    if (transmittedSine2 >= 1.0f) return 1.0f;
    float transmittedCosine = sqrt(1.0f - transmittedSine2);
    float s = (cosine - eta * transmittedCosine) / (cosine + eta * transmittedCosine);
    float p = (eta * cosine - transmittedCosine) / (eta * cosine + transmittedCosine);
    return 0.5f * (s * s + p * p);
}

// GGX + 高度相关 Smith 遮蔽。alpha 是斜率尺度；alpha=0 的镜面 delta 由方向查询处理。
PLANET_BRDF_INLINE float PlanetOceanBrdf(vec3 normal, vec3 incoming, vec3 outgoing, float alpha, float eta)
{
    float ni = dot(normal, incoming), no = dot(normal, outgoing);
    if (!(ni > 0.0f && no > 0.0f && alpha > 0.0f)) return 0.0f;
    vec3 halfSum = incoming + outgoing;
    float halfLength = sqrt(dot(halfSum, halfSum));
    vec3 halfVector = halfSum / halfLength;
    float nh = dot(normal, halfVector);
    vec3 transverse = cross(normal, halfVector);
    // 不作 1-(n.h)^2 相减，极光滑水面的高光峰仍保留斜率尺度。
    float denominator = dot(transverse, transverse) + alpha * alpha * nh * nh;
    float distribution = alpha * alpha / (3.14159265358979323846f * denominator * denominator);
    float vi = sqrt(ni * ni + alpha * alpha * (1.0f - ni * ni));
    float vo = sqrt(no * no + alpha * alpha * (1.0f - no * no));
    float visibility = 0.5f / (ni * vo + no * vi);
    return PlanetDielectricFresnel(0.5f * halfLength, eta) * distribution * visibility;
}

// 可见 GGX 法线的球冠采样；outgoing 在法线为 +Z 的局部标架中。
// Dupuy/Belcour 2023；采样后以 G2/G1 加权，掠射方向不增加能量。
PLANET_BRDF_INLINE vec3 PlanetOceanVisibleNormal(vec3 outgoing, float alpha, vec2 sampleIndex)
{
    vec3 view = normalize(vec3(alpha * outgoing.x, alpha * outgoing.y, outgoing.z));
    float z = 1.0f - sampleIndex.x * (1.0f + view.z);
    float radius = sqrt(max(0.0f, (1.0f - z) * (1.0f + z)));
    float phi = 6.283185307179586f * sampleIndex.y;
    vec3 halfVector = view + vec3(radius * cos(phi), radius * sin(phi), z);
    return normalize(vec3(alpha * halfVector.x, alpha * halfVector.y, max(0.0f, halfVector.z)));
}
PLANET_BRDF_INLINE float PlanetOceanSampleWeight(vec3 outgoing, vec3 halfVector, vec3 incoming,
    float alpha, float eta)
{
    float ni = incoming.z, no = outgoing.z;
    if (!(ni > 0.0f && no > 0.0f)) return 0.0f;
    float vi = sqrt(ni * ni + alpha * alpha * (1.0f - ni * ni));
    float vo = sqrt(no * no + alpha * alpha * (1.0f - no * no));
    float visibility = ni * (no + vo) / (ni * vo + no * vi);
    return PlanetDielectricFresnel(max(0.0f, dot(outgoing, halfVector)), eta) * visibility;
}

// 按法线分布积分整个未分辨椭球。ni*no 与微表面 BRDF 的分母相消；
// 球面面积测度由 GGX 重要性采样，避免在极小高光区域均匀采样整颗行星。
PLANET_BRDF_INLINE vec3 PlanetOceanFarReflection(vec3 outgoing, vec3 incoming, vec3 axis,
    float ratio, float alpha, float eta, vec3 extinction)
{
    vec3 sum = incoming + outgoing;
    float sumLength = sqrt(dot(sum,sum));
    if (!(sumLength > 0.0f)) return vec3(0.0f);
    vec3 halfVector = sum / sumLength;
    float cosineHalf = 0.5f * sumLength;
    float fresnel = PlanetDielectricFresnel(cosineHalf,eta);
    vec3 transverse = incoming - cosineHalf * halfVector;
    float transverseSquare = dot(transverse,transverse);
    vec3 u = transverseSquare > 1e-12f ? transverse / sqrt(transverseSquare)
        : normalize(cross(halfVector, abs(halfVector.y) < 0.9f ? vec3(0,1,0) : vec3(1,0,0)));
    vec3 v = cross(halfVector,u);
    vec3 result = vec3(0.0f);
    // 在法线斜率累积分布与可见方位区间上作 Gauss-Legendre 积分。
    const vec4 nodes = vec4(0.0694318442f,0.3300094782f,0.6699905218f,0.9305681558f);
    const vec4 weights = vec4(0.1739274226f,0.3260725774f,0.3260725774f,0.1739274226f);
    float sineHalf = sqrt(max(0.0f,1.0f-cosineHalf*cosineHalf));
    float split = cosineHalf*cosineHalf
        / (cosineHalf*cosineHalf+alpha*alpha*sineHalf*sineHalf);
    const vec4 radialNodesLow = vec4(0.0198550718f,0.1016667613f,0.2372337950f,0.4082826788f);
    const vec4 radialNodesHigh = vec4(0.5917173212f,0.7627662050f,0.8983332387f,0.9801449282f);
    const vec4 radialWeights = vec4(0.0506142681f,0.1111905172f,0.1568533229f,0.1813418917f);
    for (int part=0;part<2;++part)
    {
        float begin = part==0 ? 0.0f : split;
        float span = part==0 ? split : 1.0f-split;
        if (!(span>0.0f)) continue;
        for (int ring=0;ring<8;++ring)
        {
            float cdf = begin+span*(ring<4 ? radialNodesLow[ring] : radialNodesHigh[ring-4]);
            float slope2 = alpha*alpha*cdf/(1.0f-cdf);
            float nh = 1.0f/sqrt(1.0f+slope2);
            float radius = sqrt(slope2)*nh;
            float middle = cosineHalf*nh;
            float spread = sineHalf*radius;
            // 显式积分同时面向光源和观者的法线域，极细新月不依靠随机命中。
            float width = spread>middle ? asin(middle/spread) : 1.570796326795f;
            for (int sampleIndex=0;sampleIndex<4;++sampleIndex)
            {
                float phi = 1.570796326795f-width*nodes[sampleIndex];
                float x = radius*cos(phi), y = radius*sin(phi);
                float ni = middle+sineHalf*x, no = middle-sineHalf*x;
                float vi = sqrt(ni*ni+alpha*alpha*(1.0f-ni*ni));
                float vo = sqrt(no*no+alpha*alpha*(1.0f-no*no));
                float visibility = 2.0f*ni*no/(ni*vo+no*vi);
                float measure = 0.0f;
                for (int quadrant=0;quadrant<4;++quadrant)
                {
                    vec3 normal = nh*halfVector + (quadrant<2 ? x : -x)*u
                        + (quadrant%2==0 ? y : -y)*v;
                    float c = dot(axis,normal);
                    float support = 1.0f+(ratio*ratio-1.0f)*c*c;
                    measure += 0.25f*ratio*ratio/(support*support);
                }
                result += exp(-extinction*(1.0f/ni+1.0f/no))
                    *(fresnel*visibility*measure*span*radialWeights[ring<4 ? ring : 7-ring]*weights[sampleIndex]
                        *(0.636619772368f*width)/(4.0f*nh));
            }
        }
    }
    return result;
}

PLANET_BRDF_INLINE vec3 PlanetMatteBrdf(vec3 reflectance)
{
    return reflectance * 0.31830988618379067154f;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_BRDF_INLINE
#endif

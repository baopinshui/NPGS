#ifndef NPGS_PLANET_TWO_STREAM
#define NPGS_PLANET_TWO_STREAM

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetCloud
{
using glm::vec2;
using std::sqrt;
using std::exp;
#define PLANET_STREAM_INLINE inline
#else
#define PLANET_STREAM_INLINE
#endif

// Heng et al. 2014的半球闭合；输入为法向消光光深、单散射反照率及g。
// 返回漫射半球通量(R,T)，不含直射束；不可与已含同一漫射能量的单散射重复相加。
PLANET_STREAM_INLINE vec2 PlanetDiffuseLayerLoss(float depth, float albedo, float absorption, float asymmetry)
{
    float transport = absorption + albedo * (1.0f - asymmetry);
    float a = absorption + transport;
    float b = albedo * (1.0f - asymmetry);
    float k = 2.0f * sqrt(absorption * transport);
    float x = k * depth;
    float q, sech;
    if (x < 0.001f)
    {
        float x2 = x * x;
        q = depth * (1.0f - x2 * (1.0f / 3.0f - 2.0f * x2 / 15.0f));
        sech = 1.0f - x2 * (0.5f - 5.0f * x2 / 24.0f);
    }
    else
    {
        float attenuation = exp(-x);
        float square = attenuation * attenuation;
        q = (1.0f - square) / (k * (1.0f + square));
        sech = 2.0f * attenuation / (1.0f + square);
    }
    float denominator = 1.0f + a * q;
    return vec2(b * q, sech) / denominator;
}

PLANET_STREAM_INLINE vec2 PlanetDiffuseLayer(float depth, float albedo, float asymmetry)
{
    return PlanetDiffuseLayerLoss(depth, albedo, 1.0f-albedo, asymmetry);
}

// 两个对称层的精确通量叠加；内部往返几何级数只计一次。
PLANET_STREAM_INLINE vec2 PlanetAddDiffuseLayers(vec2 front, vec2 back)
{
    float denominator = 1.0f - front.x * back.x;
    return vec2(front.x + front.y * front.y * back.x / denominator,
        front.y * back.y / denominator);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_STREAM_INLINE
#endif

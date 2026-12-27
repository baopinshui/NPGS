#ifndef NPGS_PLANET_LIQUID_OPTICS
#define NPGS_PLANET_LIQUID_OPTICS

#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::PlanetLiquid
{
using glm::vec3;
using glm::max;
using glm::exp;
using glm::sqrt;
using uint = unsigned;
#define PLANET_LIQUID_INLINE inline
#else
#define PLANET_LIQUID_INLINE
#endif

// 两通量水柱。表面到床面的往返透射作像素足迹平均，不将岸线两侧的深度先混合。
PLANET_LIQUID_INLINE vec3 PlanetLiquidAlbedo(uint species, float refraction, float depth,
    float halfWidth, vec3 bed, float sediment, float biomass)
{
    // NASA Ocean Optics Protocols IV, table 1.1, 680/550/440 nm。
    // 纯水散射按前后半球等分。颗粒/色素及非水液体为显式的可见光模型先验。
    vec3 absorption = vec3(0.465f, 0.0565f, 0.00635f);
    vec3 back = vec3(0.0003f, 0.0007f, 0.0018f);
    if (species == 0u)
    {
        absorption += sediment * vec3(0.062f, 0.118f, 0.36f)
            + biomass * vec3(0.034f, 0.008f, 0.070f);
        back += sediment * vec3(0.112f, 0.106f, 0.084f)
            + biomass * vec3(0.003f, 0.007f, 0.006f);
    }
    else
    {
        absorption = species == 1u ? vec3(0.048f, 0.024f, 0.019f)
            : species == 2u ? vec3(0.008f) : vec3(0.125f, 0.025f, 0.016f);
        back = vec3(0.0003f, 0.0007f, 0.0018f) * (refraction - 1.0f) / 0.335f;
    }
    vec3 k = sqrt(absorption * (absorption + 2.0f * back));
    vec3 deep = back / (absorption + back + k);
    vec3 column = deep;
    float nearDepth = max(0.0f, depth - halfWidth);
    if (nearDepth < 1400.0f)
    {
        float spread = max(0.0f, depth + halfWidth - nearDepth);
        vec3 t = exp((-2.0f * nearDepth) * k);
        if (spread > 0.01f)
        {
            vec3 x = (2.0f * spread) * k;
            t *= (1.0f - exp(-x)) / x;
        }
        // 消去上下行通量后的一次有理式，含床面多次反射，零深度退化为床面。
        vec3 delta = bed - deep;
        vec3 base = 1.0f - deep * bed;
        column = (deep * base + delta * t) / (base + deep * delta * t);
    }
    // 只计穿过界面后再逸出的漫射能量。半球平均 Schlick，反向透过率由互易性给出。
    float f = (refraction - 1.0f) / (refraction + 1.0f);
    float enter = (20.0f / 21.0f) * (1.0f - f * f);
    float escape = enter / (refraction * refraction);
    return (enter * escape) * column / (1.0f - (1.0f - escape) * column);
}

#undef PLANET_LIQUID_INLINE
#ifdef __cplusplus
}
#endif
#endif

#ifndef NPGS_PLANET_COLUMN
#define NPGS_PLANET_COLUMN

// 调用前提供 PlanetOutwardLookup(r,H,mu)；存储查询与有限段代数分离。
#ifdef __cplusplus
namespace Npgs::PlanetOptics
{
using glm::abs;
#define PLANET_COLUMN_INLINE inline
#else
#define PLANET_COLUMN_INLINE
#endif

PLANET_COLUMN_INLINE float PlanetInfiniteColumn(float radius, float altitude, float mu, float height)
{
    float r = radius + altitude;
    float outward = PlanetOutwardLookup(r, height, abs(mu)) * exp(-altitude / height);
    if (mu >= 0.0f) return outward;
    float radial = sqrt(max(0.0f, 1.0f - mu * mu));
    float tangentAltitude = altitude - r * mu * mu / (1.0f + radial);
    float tangent = PlanetOutwardLookup(r * radial, height, 0.0f) * exp(-tangentAltitude / height);
    return 2.0f * tangent - outward;
}

PLANET_COLUMN_INLINE float PlanetFiniteColumn(float radius, float altitude, float mu, float distance, float height)
{
    if (!(height > 0.0f) || !(distance > 0.0f)) return 0.0f;
    float r = radius + altitude;
    // 短段直接求小量：密度指数变化不超过 0.5f 时，四 Gauss 节点不作大柱相减。
    float variation = abs(mu) * distance + distance * distance / (2.0f * r);
    if (variation < 0.5f * height)
    {
        float a = PlanetAltitude(radius, altitude, mu, distance * 0.06943184420297371f);
        float b = PlanetAltitude(radius, altitude, mu, distance * 0.33000947820757187f);
        float c = PlanetAltitude(radius, altitude, mu, distance * 0.6699905217924281f);
        float d = PlanetAltitude(radius, altitude, mu, distance * 0.9305681557970262f);
        return distance * (0.17392742256872693f * (exp(-a / height) + exp(-d / height))
            + 0.32607257743127307f * (exp(-b / height) + exp(-c / height)));
    }
    float endAltitude = PlanetAltitude(radius, altitude, mu, distance);
    float endMu = (r * mu + distance) / (radius + endAltitude);
    // 按径向朝向选取条件较好的尾柱；穿过最近点时拆成两个正贡献。
    if (mu >= 0.0f)
        return PlanetInfiniteColumn(radius, altitude, mu, height)
            - PlanetInfiniteColumn(radius, endAltitude, endMu, height);
    if (endMu <= 0.0f)
        return PlanetInfiniteColumn(radius, endAltitude, -endMu, height)
            - PlanetInfiniteColumn(radius, altitude, -mu, height);
    return PlanetInfiniteColumn(radius, altitude, mu, height)
        - PlanetInfiniteColumn(radius, endAltitude, endMu, height);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_COLUMN_INLINE
#endif

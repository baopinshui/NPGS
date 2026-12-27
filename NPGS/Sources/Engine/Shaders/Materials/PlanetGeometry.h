#ifndef NPGS_PLANET_GEOMETRY
#define NPGS_PLANET_GEOMETRY

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetGeometry
{
using glm::vec2;
using glm::vec3;
using glm::vec4;
inline float fma(float a, float b, float c) { return std::fma(a, b, c); }
inline vec3 fma(vec3 a, vec3 b, vec3 c)
{
    return vec3(std::fma(a.x, b.x, c.x), std::fma(a.y, b.y, c.y), std::fma(a.z, b.z, c.z));
}
using glm::sqrt;
using glm::dot;
#define PLANET_GEOMETRY_INLINE inline
#define PLANET_PRECISE
#else
#define PLANET_GEOMETRY_INLINE
#define PLANET_PRECISE precise
#endif

struct PlanetSplitVector
{
    vec3 High;
    vec3 Low;
};

PLANET_GEOMETRY_INLINE vec2 PlanetSplitSum(float a, float b)
{
    PLANET_PRECISE float sum = a + b;
    PLANET_PRECISE float virtualB = sum - a;
    PLANET_PRECISE float error = (a - (sum - virtualB)) + (b - virtualB);
    return vec2(sum, error);
}

PLANET_GEOMETRY_INLINE vec2 PlanetSplitAdd(vec2 a, vec2 b)
{
    vec2 high = PlanetSplitSum(a.x, b.x);
    vec2 low = PlanetSplitSum(a.y, b.y);
    vec2 sum = PlanetSplitSum(high.x, high.y + low.x);
    return PlanetSplitSum(sum.x, sum.y + low.y);
}

PLANET_GEOMETRY_INLINE float PlanetSplitDifference(vec2 a, vec2 b)
{
    vec2 difference = PlanetSplitSum(a.x, -b.x);
    return difference.x + (difference.y + a.y - b.y);
}

struct PlanetPathInterval
{
    vec2 First;
    vec2 Last;
};

PLANET_GEOMETRY_INLINE vec2 PlanetSplitDot(vec3 a, vec3 b)
{
    PLANET_PRECISE vec3 products = a * b;
    vec3 errors = fma(a, b, -products);
    vec2 xy = PlanetSplitSum(products.x, products.y);
    vec2 xyz = PlanetSplitSum(xy.x, products.z);
    return vec2(xyz.x, xy.y + xyz.y + errors.x + errors.y + errors.z);
}

// 沿同一物理光线平移表示原点，保留距离低位；薄层/波相位不能先把大距离合并。
PLANET_GEOMETRY_INLINE PlanetSplitVector PlanetSplitAdvance(vec3 high, vec3 low, vec3 direction, vec2 distance)
{
    PLANET_PRECISE vec3 offset = direction * distance.x;
    vec3 offsetLow = fma(direction, vec3(distance.x), -offset);
    PLANET_PRECISE vec3 detail = direction * distance.y;
    vec3 detailLow = fma(direction, vec3(distance.y), -detail);
    PlanetSplitVector result;
    for (int axis = 0; axis < 3; ++axis)
    {
        vec2 sum = PlanetSplitAdd(vec2(high[axis], low[axis]), vec2(offset[axis], offsetLow[axis]));
        vec2 reduced = PlanetSplitAdd(sum, vec2(detail[axis], detailLow[axis]));
        result.High[axis] = reduced.x;
        result.Low[axis] = reduced.y;
    }
    return result;
}

// S=I+k aa^T，将同心扁椭球变成球；k 的高低位由 CPU 按原始扁率与轴归一计算。
PLANET_GEOMETRY_INLINE PlanetSplitVector PlanetDensityCoordinates(vec3 high, vec3 low, vec3 axis, vec2 coefficient)
{
    vec2 projection = PlanetSplitDot(high, axis);
    projection.y += dot(low, axis);
    PLANET_PRECISE float scale = projection.x * coefficient.x;
    float scaleLow = fma(projection.x, coefficient.x, -scale)
        + projection.y * coefficient.x + projection.x * coefficient.y;
    PLANET_PRECISE vec3 offset = axis * scale;
    vec3 offsetLow = fma(axis, vec3(scale), -offset) + axis * scaleLow;
    PlanetSplitVector result;
    for (int i = 0; i < 3; ++i)
    {
        vec2 value = PlanetSplitSum(high[i], offset[i]);
        result.High[i] = value.x;
        result.Low[i] = value.y + low[i] + offsetLow[i];
    }
    return result;
}

PLANET_GEOMETRY_INLINE float PlanetPreciseAltitude(vec3 high, vec3 low, float radius, float radiusLow)
{
    PLANET_PRECISE vec3 unit = high / radius;
    vec3 correction = (fma(-unit, vec3(radius), high) + low) / radius;
    vec2 square = PlanetSplitDot(unit, unit);
    square.y += 2.0f * dot(unit, correction) + dot(correction, correction);
    vec2 difference = PlanetSplitSum(square.x, -1.0f);
    float delta = difference.x + (difference.y + square.y);
    return radius * delta / (sqrt(square.x + square.y) + 1.0f) - radiusLow;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_GEOMETRY_INLINE
#undef PLANET_PRECISE
#endif

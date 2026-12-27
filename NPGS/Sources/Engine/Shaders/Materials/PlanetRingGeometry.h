#ifndef NPGS_PLANET_RING_GEOMETRY
#define NPGS_PLANET_RING_GEOMETRY

#include "PlanetGeometry.h"

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
namespace Npgs::PlanetRing
{
using glm::vec2;
using glm::vec3;
using glm::vec4;
using glm::dot;
using glm::cross;
using glm::length;
using glm::min;
using glm::max;
using std::sqrt;
using std::abs;
using PlanetGeometry::fma;
using PlanetGeometry::PlanetSplitSum;
using PlanetGeometry::PlanetSplitAdd;
using PlanetGeometry::PlanetSplitDot;
using PlanetGeometry::PlanetSplitAdvance;
using PlanetGeometry::PlanetSplitDifference;
using PlanetGeometry::PlanetPathInterval;
using PlanetGeometry::PlanetSplitVector;
#define PLANET_RING_INLINE inline
#else
#define PLANET_RING_INLINE
#endif

struct PlanetRingSegments
{
    vec2 Near;
    vec2 Far;
    vec2 NearLow;
    vec2 FarLow;
    int Count;
};

// 原点应已移至环附近，长度采用同一单位；axis 为单位轴，direction 不必归一化。
// 返回有限厚环带的真实区间，平行/共面光线不靠角度下限或淡出处理。
PLANET_RING_INLINE vec2 PlanetRingCylinder(vec3 radial, vec3 travel, float radius)
{
    float speed2 = dot(travel, travel);
    if (speed2 == 0.0f)
        return dot(radial, radial) < radius * radius ? vec2(-1e30f, 1e30f) : vec2(1.0f, -1.0f);

    float impact = length(cross(radial, travel)) / sqrt(speed2);
    if (impact >= radius) return vec2(1.0f, -1.0f);
    float projection = dot(radial, travel);
    float discriminant = sqrt(speed2 * ((radius - impact) * (radius + impact)));
    float q = -projection - (projection >= 0.0f ? discriminant : -discriminant);
    float distance = length(radial);
    float first = q / speed2;
    float second = ((distance - radius) * (distance + radius)) / q;
    return vec2(min(first, second), max(first, second));
}

PLANET_RING_INLINE PlanetRingSegments PlanetClipRingSplit(vec3 origin, vec3 originLow, vec3 direction, vec3 axis,
    float innerRadius, float outerRadius, float halfThickness, float first, float last)
{
    PlanetRingSegments result;
    result.Near = vec2(0.0f);
    result.Far = vec2(0.0f);
    result.NearLow = vec2(0.0f);
    result.FarLow = vec2(0.0f);
    result.Count = 0;
    if (!(outerRadius > innerRadius && innerRadius >= 0.0f && halfThickness > 0.0f && last > first))
        return result;

    // 先移到最近点；若环面交点也在包围球附近，再移至该平面。
    // 最后的平面残差在局部坐标重算，薄层厚度不与远处入口距离相减。
    float inputFirst = first, inputLast = last;
    float speed2 = dot(direction, direction);
    vec2 projection = PlanetSplitDot(origin, direction);
    projection.y += dot(originLow, direction);
    vec2 anchor = vec2(-projection.x / speed2, 0.0f);
    anchor.y = (-fma(anchor.x, speed2, projection.x) - projection.y) / speed2;
    PlanetSplitVector position = PlanetSplitAdvance(origin, originLow, direction, anchor);
    vec2 heightSplit = PlanetSplitDot(position.High, axis);
    heightSplit.y += dot(position.Low, axis);
    float vertical = dot(direction, axis);
    if (vertical != 0.0f)
    {
        float move = -(heightSplit.x + heightSplit.y) / vertical;
        if (abs(move) * sqrt(speed2) <= 2.0f * outerRadius)
        {
            anchor = PlanetSplitAdd(anchor, vec2(move, 0.0f));
            position = PlanetSplitAdvance(origin, originLow, direction, anchor);
            heightSplit = PlanetSplitDot(position.High, axis);
            heightSplit.y += dot(position.Low, axis);
        }
    }
    first = PlanetSplitDifference(vec2(first, 0.0f), anchor);
    last = PlanetSplitDifference(vec2(last, 0.0f), anchor);
    float height = heightSplit.x + heightSplit.y;
    origin = position.High + position.Low;
    if (vertical == 0.0f)
    {
        if (abs(height) >= halfThickness) return result;
    }
    else
    {
        float a = (-halfThickness - height) / vertical;
        float b = (halfThickness - height) / vertical;
        first = max(first, min(a, b));
        last = min(last, max(a, b));
    }
    if (!(last > first)) return result;

    vec3 radial = origin - height * axis;
    vec3 travel = direction - vertical * axis;
    vec2 outer = PlanetRingCylinder(radial, travel, outerRadius);
    first = max(first, outer.x);
    last = min(last, outer.y);
    if (!(last > first)) return result;

    vec2 inner = innerRadius > 0.0f ? PlanetRingCylinder(radial, travel, innerRadius) : vec2(1.0f, -1.0f);
    if (!(inner.y > first && inner.x < last && inner.y > inner.x))
    {
        result.Near = vec2(first, last);
        result.Count = 1;
    }
    else
    {
        if (inner.x > first)
        {
            result.Near = vec2(first, min(last, inner.x));
            result.Count = 1;
        }
        if (last > inner.y)
        {
            vec2 remaining = vec2(max(first, inner.y), last);
            if (result.Count == 0) result.Near = remaining;
            else result.Far = remaining;
            result.Count += 1;
        }
    }
    for (int side = 0; side < result.Count; ++side)
    {
        vec2 local = side == 0 ? result.Near : result.Far;
        vec2 a = PlanetSplitAdd(anchor, vec2(local.x, 0.0f));
        vec2 b = PlanetSplitAdd(anchor, vec2(local.y, 0.0f));
        if (PlanetSplitDifference(a, vec2(inputFirst, 0.0f)) < 0.0f) a = vec2(inputFirst, 0.0f);
        if (PlanetSplitDifference(b, vec2(inputLast, 0.0f)) > 0.0f) b = vec2(inputLast, 0.0f);
        if (side == 0) { result.Near = vec2(a.x, b.x); result.NearLow = vec2(a.y, b.y); }
        else { result.Far = vec2(a.x, b.x); result.FarLow = vec2(a.y, b.y); }
    }
    return result;
}

PLANET_RING_INLINE PlanetRingSegments PlanetClipRing(vec3 origin, vec3 direction, vec3 axis,
    float innerRadius, float outerRadius, float halfThickness, float first, float last)
{
    return PlanetClipRingSplit(origin, vec3(0.0f), direction, axis,
        innerRadius, outerRadius, halfThickness, first, last);
}

PLANET_RING_INLINE PlanetPathInterval PlanetRingIntervalAt(PlanetRingSegments segments, int side)
{
    vec2 high = side == 0 ? segments.Near : segments.Far;
    vec2 low = side == 0 ? segments.NearLow : segments.FarLow;
    PlanetPathInterval result;
    result.First = vec2(high.x, low.x);
    result.Last = vec2(high.y, low.y);
    return result;
}

PLANET_RING_INLINE float PlanetRingPathLength(PlanetRingSegments segments, float speed)
{
    float result = 0.0f;
    for (int side = 0; side < segments.Count; ++side)
    {
        PlanetPathInterval interval = PlanetRingIntervalAt(segments, side);
        result += PlanetSplitDifference(interval.Last, interval.First);
    }
    return speed * result;
}

#ifdef __cplusplus
}
#endif
#undef PLANET_RING_INLINE
#endif

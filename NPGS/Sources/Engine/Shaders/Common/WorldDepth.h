#ifndef NPGS_WORLD_DEPTH
#define NPGS_WORLD_DEPTH
#ifdef __cplusplus
#include <cmath>
namespace Npgs::WorldDepth
{
using std::log2;
using std::exp2;
#define WORLD_DEPTH_INLINE inline
#else
#define WORLD_DEPTH_INLINE
#endif
WORLD_DEPTH_INLINE float WorldDepthEncode(float distance)
{
    if (distance < 0.125f)
    {
        float y = distance / (2.0f + distance), square = y*y;
        float natural = 2.0f*y*(1.0f + square*(1.0f/3.0f + square*(1.0f/5.0f + square/7.0f)));
        return natural * (1.4426950408889634f / 128.0f);
    }
    return log2(1.0f + distance) / 128.0f;
}
WORLD_DEPTH_INLINE float WorldDepthDecode(float depth)
{
    float x = depth * (128.0f * 0.6931471805599453f);
    if (x < 0.125f)
        return x*(1.0f + x*(0.5f + x*(1.0f/6.0f + x*(1.0f/24.0f + x*(1.0f/120.0f + x/720.0f)))));
    return exp2(128.0f * depth) - 1.0f;
}
#ifdef __cplusplus
}
#endif
#undef WORLD_DEPTH_INLINE
#endif

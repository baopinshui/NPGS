#ifndef NPGS_WORLD_RAY
#define NPGS_WORLD_RAY

// 沿同一局部笛卡尔图累计转角，不对总量取模；仅供天空光束覆盖读出。
vec4 WorldPathTurn = vec4(0.0);

void WorldAccumulateTurn(vec3 a, vec3 b)
{
    vec3 turn = cross(a, b);
    float sine = length(turn);
    if (sine > 0.0)
    {
        float angle = atan(sine, dot(a, b));
        WorldPathTurn += vec4(turn * (angle / sine), angle);
    }
}

float WorldSourceAngularWidth = 0.0;
float WorldSourceAngularMinimum = 0.0;

struct WorldFlatLine
{
    vec4 Origin;
    vec4 OriginLow;
    vec4 Momentum;
    bool Valid;
};

struct WorldRay
{
    vec4 Event;
    vec4 EventLow;
    vec4 Momentum;
    vec3 Radiance; // 接收端 SI 辐射三刺激值，约定见 Common/Radiometry.h
    vec3 Transmittance;
    float ObserverEnergy;
    int Status;
    int Crossings;
    int FirstObject;
    uint ObservationSystem;
    int UniverseOffset;
    int SpaceSide;
    int EnergySign; // 0 表示未经过单洞，±1 表示单洞发射与接收投影的相对符号。
    float SourceAngularWidth; // 引力域出口的像素方向跨度；0 使用直视尺度。
    // 平直段保留固定直线锚点；与 Event/Momentum 一起仅在域入口和出口换系。
    vec4 PathTurn; // xyz 为累计转轴向量，w 为未缠绕总转角。
    WorldFlatLine FlatLine;
};

vec4 WorldBoost(vec4 value, vec3 beta)
{
    float gamma = inversesqrt(1.0 - dot(beta, beta));
    float projection = dot(beta, value.xyz);
    vec3 space = value.xyz + (gamma * gamma / (gamma + 1.0) * projection - gamma * value.w) * beta;
    return vec4(space, gamma * (value.w - projection));
}

bool WorldSphereInterval(vec3 position, vec3 direction, float radius, out vec2 interval)
{
    float a = dot(direction, direction);
    if (!(a > 0.0))
    {
        return false;
    }
    float b = dot(position, direction);
    // 用叉积形式避免远处射线的 b²-|x|² 大数相减。
    float perpendicular2 = dot(cross(position, direction), cross(position, direction)) / a;
    float discriminant = a * (radius * radius - perpendicular2);
    if (!(discriminant >= 0.0))
    {
        return false;
    }
    float root = sqrt(discriminant);
    interval = vec2(-b - root, -b + root) / a;
    return interval.y >= 0.0;
}

struct WorldVolumeChord
{
    vec3 Origin;
    vec3 Direction;
    float Length;
};

struct WorldVolumeResult
{
    vec3 Radiance;
    vec3 Transmission;
};

WorldVolumeResult WorldVolume(vec3 radiance, vec3 transmission)
{
    return WorldVolumeResult(radiance, transmission);
}

WorldVolumeResult WorldVolume(vec3 radiance, float transmission)
{
    return WorldVolumeResult(radiance, vec3(transmission));
}

// 在物体半径单位中求弦；最近点用叉积构造，避免远处入口的大数相减。
WorldVolumeChord WorldClipVolume(vec3 origin, vec3 direction, float maximum, float bound)
{
    float along = dot(origin, direction);
    vec3 impact = cross(direction, cross(origin, direction));
    float radius = length(impact);
    float halfChord = sqrt(max(0.0, (bound - radius) * (bound + radius)));
    float first = max(along, -halfChord);
    float last = min(halfChord, along + maximum);
    return WorldVolumeChord(impact + first * direction, direction,
        radius < bound ? max(0.0, last - first) : 0.0);
}

void WorldAccumulateVolume(vec3 radiance, vec3 transmission, inout WorldRay ray)
{
    ray.Radiance += ray.Transmittance * radiance;
    ray.Transmittance *= transmission;
    if (all(lessThanEqual(ray.Transmittance, vec3(0.0)))) ray.Status = 3;
}

#include "BlackHole/Boundary.glsl"

#endif

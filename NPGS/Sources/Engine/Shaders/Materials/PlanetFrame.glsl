#ifndef NPGS_PLANET_FRAME
#define NPGS_PLANET_FRAME

#include "PlanetData.glsl"
#include "PlanetSegment.h"

struct PlanetFrame
{
    vec4 PositionHigh;
    vec4 PositionLow;
    vec4 Velocity;
    uvec4 State;
    vec4 Emission;
    vec4 CameraEventHigh;
    vec4 CameraEventLow;
    vec4 FarRadiance;
    vec4 SurfaceRotation;
    vec4 WavePhases[3];
    vec4 Aurora;
    vec4 CloudRotation;
};

#ifdef NPGS_PLANET_FRAME_WRITE
layout(std430, set = 0, binding = 24) buffer PlanetFrameBuffer
#else
layout(std430, set = 0, binding = 24) readonly buffer PlanetFrameBuffer
#endif
{
    PlanetFrame PlanetFrames[];
};

// 在推迟轨道事件的局部惯性系中计算有限天体光段；长度、能量一起换系。
vec4 PlanetBoost(vec4 value, vec3 beta)
{
    float gamma = inversesqrt(1.0 - dot(beta, beta));
    float projection = dot(beta, value.xyz);
    return vec4(value.xyz + (gamma * gamma / (gamma + 1.0) * projection - gamma * value.w) * beta,
        gamma * (value.w - projection));
}
vec4 PlanetCameraPhoton(uint index, vec3 direction)
{
    return PlanetBoost(vec4(direction, -1.0), PlanetFrames[index].Velocity.xyz);
}
PlanetLocalRay PlanetCameraRay(uint index, vec3 localDirection)
{
    PlanetFrame frame = PlanetFrames[index];
    PlanetLocalRay ray = PlanetMakeLocalRay(Planets[index].Surface, frame.CameraEventHigh.xyz, frame.CameraEventLow.xyz, localDirection);
    ray.EventCt = vec2(frame.CameraEventHigh.w, frame.CameraEventLow.w);
    return ray;
}
float PlanetOpaqueBoundDistance(PlanetData planet, PlanetLocalRay ray)
{
    if (planet.Shape.w <= 0.0) return -1.0;
    float lower = PlanetOpaqueHeight(planet);
    return PlanetGroundDistance(planet.Shape.x + lower, ray.Altitude - lower, ray.Mu);
}

vec4 PlanetAtmosphereBoundSegment(PlanetData planet, PlanetLocalRay ray, float maximum)
{
    // 零海拔只定义密度坐标。地形谷地中的视线可以穿过参考椭球。
    vec2 shell = PlanetShellInterval(planet.Shape.x, planet.Shape.z, ray.Altitude, ray.Mu);
    return PlanetLimitSegment(shell, maximum, PlanetOpaqueBoundDistance(planet, ray));
}

float PlanetSurfaceDistance(uint index, PlanetLocalRay ray, float localEnergy)
{
    if (!(Planets[index].Surface.Shape.w > 0.0)) return -1.0;
    PlanetData planet = Planets[index].Surface;
    // 预剔除只使用内接实体；相机位于地形包围层内时留给真实材质求交。
    if (ray.Altitude < planet.TerrainBounds.y) return -1.0;
    float distance = PlanetOpaqueBoundDistance(planet, ray);
    if (distance < 0.0) return -1.0;
    return distance / ray.MetricLength / localEnergy / PlanetFrames[index].PositionHigh.w;
}
#endif

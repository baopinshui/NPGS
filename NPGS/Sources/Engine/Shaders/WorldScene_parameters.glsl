#ifndef NPGS_WORLD_PARAMETERS
#define NPGS_WORLD_PARAMETERS
#include "Common/WorldDepth.h"

bool WorldHasCompactSpacetime(int kind)
{
    return kind == 2 || kind == 3;
}

struct WorldSingleMaterial
{
    float InnerRadius;
    float OuterRadius;
    float Thickness;
    float Flare;
    float AccretionRate;
    float DiskBrightness;
    float DiskOpacity;
    float DiskSaturation;
    float JetBrightness;
    float JetSaturation;
    float MaterialCharge;
    float PhotonRingBoost;
    float Reddening;
    float RedshiftColor;
    float RedshiftIntensity;
    float Enabled;
};

float WorldCompactRadius(WorldSingleMaterial material)
{
    float radius = material.OuterRadius > material.InnerRadius
        ? max(1.2 * material.OuterRadius, material.Thickness + max(0.0, material.Flare * material.OuterRadius)) : 0.0;
    if (material.AccretionRate >= 0.01 && material.JetBrightness > 0.0)
        radius = max(radius, length(vec2(30.0, 8.8)) * material.InnerRadius);
    return radius;
}

const int WorldInertialMotion = 0;
const int WorldKeplerMotion = 1;
const int WorldHierarchicalMotion = 2;
const int WorldBinaryMemberMotion = 3;
const int WorldBinaryMotion = 4;
const int WorldResidentDomainCount = 4;
const int WorldCatalogDomainBase = WorldResidentDomainCount + 1;

#include "Common/WorldBinaryData.glsl"

struct WorldDomain
{
    vec4 Center;
    vec4 CenterLow;
    vec4 Velocity;
    vec4 Spin;
    vec4 Orientation;
    float Mass;
    float ChargeSquared; // Signed Q² + P² in scene units.
    int Motion;
    int Member;
    vec4 OrbitMajor;
    vec4 OrbitMinor;
    vec4 OrbitPhase;
    WorldSingleMaterial Material;
    vec4 AnimationClock;
    int Method;
    int Content;
    int Active;
    int Reserved;
    WorldBinaryData Binary;
};

layout(std140, set = 0, binding = 2) uniform WorldSceneArgs
{
    mat4 CameraFrame;
    vec4 CameraEvent;
    float FrameTime;
    float CatalogTimeScale;
    float Quality;
    float FovRadians;
    vec2 Resolution;
    int CausalSign;
    int CameraDomain;
    int MaxSteps;
    int Debug;
    float FadeRadiusRs;
    float CameraEnergyScale;
    int LensedStarArcs;
    float BinaryOrbitFilter;
    float VolumeJitterTime;
    float BackgroundBrightness;
    mat4 CameraRayBasis;
    mat4 CameraRayRotation;
    vec4 CameraRayBoost;
    float MaterialSecondsHigh;
    float MaterialSecondsLow;
    float LensedStarArcThreshold;
    int PlanetVolumetricClouds;
    uvec4 CatalogSources;
    WorldDomain Domains[4];
    ivec4 CameraTopology;
    vec3 CameraSinglePosition;
    float BackgroundShiftMax;
    vec4 CameraKerr;
    mat3x4 CameraPenrose;
} Scene;

// 世界光路保留能量大小。单洞材质比较发射端与实际 U 的有符号投影。
int WorldObserverEnergySign()
{
    return Scene.CameraTopology.w < 0 ? -1 : 1;
}

// 频移图和半屏放大率由天空阶段处理，两个局部核心只接收域内诊断。
int WorldSingleDebug()
{
    if (Scene.Debug == 4 || Scene.Debug >= 6) return 0;
    return Scene.Debug;
}

bool WorldSingleCamera(int domain)
{
    return Scene.CameraTopology.x != 0 && domain == Scene.CameraDomain && domain > 0;
}

// The camera event and null form are already in the signed, spin-aligned rest chart.
vec4 WorldSingleCameraCovector(vec4 momentum)
{
    vec4 l = vec4(Scene.CameraKerr.xyz, 1.0);
    return vec4(momentum.xyz, -momentum.w) + Scene.CameraKerr.w * dot(l, momentum) * l;
}

// Larger first-domain cells are selected by spacetime capability, independently of scene identity.
uint WorldCoarseStride()
{
    int domain = Scene.CameraDomain;
    return domain > 0 && domain <= WorldResidentDomainCount
        && Scene.Domains[domain - 1].Motion == WorldBinaryMotion ? 4u : 2u;
}

// 所有时间均为场景 L/c；rate 是 CPU 标定的恒星时钟与场景时钟之比。
double WorldMaterialSeconds(float offset, vec2 delay)
{
    return (double(Scene.MaterialSecondsHigh) - double(delay.x))
        + (double(Scene.MaterialSecondsLow) - double(delay.y))
        + double(offset) / double(Scene.CatalogTimeScale);
}

float WorldAnimationTime(vec4 clock, float offset, float rate)
{
    double seconds = (double(Scene.MaterialSecondsHigh) - double(clock.x))
        + (double(Scene.MaterialSecondsLow) - double(clock.y))
        + double(offset) / double(Scene.CatalogTimeScale);
    double time = seconds * (double(rate) * double(Scene.CatalogTimeScale)) + double(clock.z);
    return float(time);
}

vec2 WorldDenseStarPhases(float offset, float period, vec2 delay)
{
    double time = WorldMaterialSeconds(offset, delay) * double(Scene.CatalogTimeScale);
    return vec2(float(mod(time, 628.318530717958647692LF)),
        float(mod(time / double(period), 1.0LF) * 6.28318530717958647692LF));
}

float WorldFadeRadiusRs()
{
    return max(Scene.FadeRadiusRs, 501.0);
}

// 补偿运算只用于世界查询和局部图的边界，局部积分仍使用普通 FP32。
void WorldSplitAdd(vec4 a, vec4 b, out vec4 high, out vec4 low)
{
    precise vec4 sum = a + b;
    precise vec4 virtualB = sum - a;
    precise vec4 error = (a - (sum - virtualB)) + (b - virtualB);
    high = sum;
    low = error;
}

vec4 WorldDifference(vec4 a, vec4 aLow, vec4 b, vec4 bLow)
{
    vec4 high, low;
    WorldSplitAdd(a, -b, high, low);
    precise vec4 correction = (low + aLow) - bLow;
    return high + correction;
}

void WorldAddOffset(inout vec4 event, inout vec4 low, vec4 offset)
{
    vec4 high, error;
    WorldSplitAdd(event, offset, high, error);
    WorldSplitAdd(high, low + error, event, low);
}

void WorldLineEvent(vec4 origin, vec4 originLow, vec4 direction, float distance,
    out vec4 event, out vec4 low)
{
    precise vec4 offset = distance * direction;
    vec4 productLow = fma(vec4(distance), direction, -offset);
    event = origin;
    low = originLow + productLow;
    WorldAddOffset(event, low, offset);
}

vec4 WorldCameraRelativeEvent(vec4 event, vec4 low)
{
    return WorldDifference(event, low, Scene.CameraEvent, vec4(0.0));
}

void WorldMoveCenter(inout vec4 center, inout vec4 centerLow, vec3 velocity,
    float time, float timeLow, float referenceTime)
{
    vec4 elapsed, elapsedLow;
    WorldSplitAdd(vec4(time), vec4(-referenceTime), elapsed, elapsedLow);
    WorldLineEvent(center, centerLow, vec4(velocity, 0.0), elapsed.x, center, centerLow);
    WorldAddOffset(center, centerLow, vec4((elapsedLow.x + timeLow) * velocity, 0.0));
}

#endif

#ifndef NPGS_WORLD_MOTION
#define NPGS_WORLD_MOTION

#include "WorldSky_data.glsl"

#define NPGS_BINARY_REFERENCE_CLOCK
#define SYS OriginalBinarySystem
#define InitBinarySystem InitOriginalBinarySystem
#define ComputeKinematics ComputeOriginalKinematics
#define GetLienardWiechertKinematics GetOriginalRetardedKinematics
#include "BlackHole/BinaryMotion.h"
#undef GetLienardWiechertKinematics
#undef ComputeKinematics
#undef InitBinarySystem
#undef SYS

int TransportDomain;

// 只在进入双洞时适配一次物理时钟，积分内核继续读取现有 BinaryClock。
#define ReadWorldPairOrientation() WorldReadPairOrientation(TransportDomain)


int OriginalBinaryDomain = 0;

void EnsureOriginalBinary()
{
    if (OriginalBinaryDomain == TransportDomain) return;
    vec4 q = ReadWorldPairOrientation();
    BinaryClock = WorldReadBinaryClock(TransportDomain);
    vec3 first = BinaryClock.PrimarySpin.xyz;
    vec3 second = BinaryClock.SecondarySpin.xyz;
    first += 2.0 * cross(-q.xyz, cross(-q.xyz, first) + q.w * first);
    second += 2.0 * cross(-q.xyz, cross(-q.xyz, second) + q.w * second);
    OriginalBinarySystem.bh1 = BlackHoleBase(BinaryClock.PrimaryMass, first / BinaryClock.PrimaryMass, BinaryClock.PrimaryCharge);
    OriginalBinarySystem.bh2 = BlackHoleBase(BinaryClock.SecondaryMass, second / BinaryClock.SecondaryMass, BinaryClock.SecondaryCharge);
    OriginalBinarySystem.m = BinaryClock.TotalMass;
    OriginalBinarySystem.eta = BinaryClock.SymmetricMassRatio;
    OriginalBinarySystem.delta_m = BinaryClock.MassDifference;
    OriginalBinarySystem.chi_eff = BinaryClock.EffectiveSpin;
    OriginalBinarySystem.G_eff = BinaryClock.EffectiveGravity;
    OriginalBinarySystem.MergerCenter = BinaryClock.MergerCenter.xyz;
    OriginalBinarySystem.v_kick_up = BinaryClock.KickVelocity.xyz;
    OriginalBinarySystem.a_fin_up = BinaryClock.FinalSpin.xyz;
    OriginalBinarySystem.M_fin = BinaryClock.RemnantMass;
    OriginalBinarySystem.Q_fin_star = (BinaryClock.PrimaryCharge * BinaryClock.PrimaryMass
            + BinaryClock.SecondaryCharge * BinaryClock.SecondaryMass) / BinaryClock.RemnantMass;
    OriginalBinarySystem.n_hat_0 = vec3(0.0, 1.0, 0.0);
    OriginalBinarySystem.u_hat_0 = vec3(-1.0, 0.0, 0.0);
    OriginalBinarySystem.v_hat_0 = vec3(0.0, 0.0, 1.0);
    OriginalBinarySystem.tc = BinaryClock.MergerTime;
    OriginalBinaryDomain = TransportDomain;
}

struct TransportSystem
{
    float m;
};

TransportSystem SYS;

// 每次进入对象时固定一个惯性局部图；加速运动继续由事件时间求值。
mat4 TransportToWorld = mat4(1.0);
mat4 TransportToLocal = mat4(1.0);
vec4 TransportReference = vec4(0.0);
vec4 TransportReferenceLow = vec4(0.0);
bool TransportLocal = false;
bool TransportStationary = false;
float TransportMass;
float TransportChargeSquared;
float TransportBoundaryRadius;
vec3 TransportSpin;

void WorldOrbitOffset(int domain, float time, out vec3 offset, out vec3 velocity)
{
    WorldDomainOffset(WorldReadDomain(domain), time, offset, velocity);
}

vec4 TransportWorldEvent(vec4 event)
{
    return TransportReference + (TransportReferenceLow + TransportToWorld * event);
}



vec3 WorldRotatePair(vec3 value)
{
    vec4 q = ReadWorldPairOrientation();
    return value + 2.0 * cross(q.xyz, cross(q.xyz, value) + q.w * value);
}

Kinematics RotatePairMotion(Kinematics motion)
{
    motion.X1_up = WorldRotatePair(motion.X1_up);
    motion.X2_up = WorldRotatePair(motion.X2_up);
    motion.V1_up = WorldRotatePair(motion.V1_up);
    motion.V2_up = WorldRotatePair(motion.V2_up);
    motion.a1_up = WorldRotatePair(motion.a1_up);
    motion.a2_up = WorldRotatePair(motion.a2_up);
    return motion;
}

Kinematics WorldPairMotion(vec4 event, vec4 eventLow, int member)
{
    EnsureOriginalBinary();
    vec4 q = ReadWorldPairOrientation();
    WorldDomain object = WorldReadDomain(TransportDomain);
    vec4 relative = WorldDifference(event, eventLow, object.Center, object.CenterLow);
    vec3 position = relative.xyz;
    position += 2.0 * cross(-q.xyz, cross(-q.xyz, position) + q.w * position);
    float time = (event.w - Scene.CameraEvent.w) + eventLow.w;
    Kinematics motion = RotatePairMotion(GetOriginalRetardedKinematics(vec4(position, time), member));
    motion.FirstChargeSquared = motion.Q1 * motion.Q1;
    return motion;
}

Kinematics WorldPairMotion(vec4 event)
{
    return WorldPairMotion(event, vec4(0.0), 0);
}

float WorldSingleChargeSquared(Kinematics motion)
{
    return motion.M1 > 0.0 ? motion.FirstChargeSquared : motion.Q2 * motion.Q2;
}

Kinematics StationaryKinematics(float mass, vec3 spin, float chargeSquared)
{
    Kinematics motion;
    motion.X1_up = vec3(0.0);
    motion.X2_up = vec3(0.0);
    motion.V1_up = vec3(0.0);
    motion.V2_up = vec3(0.0);
    motion.a1_up = spin;
    motion.a2_up = vec3(0.0);
    motion.Q1 = 0.0;
    motion.FirstChargeSquared = chargeSquared;
    motion.Q2 = 0.0;
    motion.M1 = mass;
    motion.M2 = 0.0;
    motion.IsRemnant = false;
    motion.InteractionMass = vec2(motion.M1, motion.M2);
    motion.EarliestSourceTime = 0.0;
    motion.LatestSourceTime = 0.0;
    return motion;
}

Kinematics ReadWorldKinematics(vec4 event, vec4 eventLow, out vec3 centerLow)
{
    centerLow = vec3(0.0);
    WorldDomain object = WorldReadDomain(TransportDomain);
    if (object.Motion != WorldBinaryMemberMotion && object.Motion != WorldBinaryMotion)
    {
        Kinematics motion = StationaryKinematics(object.Mass, object.Spin.xyz, object.ChargeSquared);
        vec4 center, residual;
        WorldDomainCenter(object, event, eventLow, center, residual, motion.V1_up);
        motion.X1_up = center.xyz;
        centerLow = residual.xyz;
        return motion;
    }
    Kinematics motion = WorldPairMotion(event, eventLow, object.Member);
    if (object.Motion == WorldBinaryMemberMotion)
    {
        vec4 center = object.Center, residual = object.CenterLow;
        WorldAddOffset(center, residual, vec4(object.Member == 1 ? motion.X1_up : motion.X2_up, 0.0));
        centerLow = residual.xyz;
        if (object.Member == 1)
        {
            motion.M2 = 0.0;
            motion.X1_up = center.xyz;
        }
        else
        {
            motion.M1 = 0.0;
            motion.X2_up = center.xyz;
        }
    }
    return motion;
}

Kinematics GetLienardWiechertKinematics(vec4 event)
{
    vec3 centerLow;
    return ReadWorldKinematics(event, vec4(0.0), centerLow);
}


Kinematics GetStationaryLocalKinematics(vec4 event)
{
    return StationaryKinematics(TransportMass, TransportSpin, TransportChargeSquared);
}

bool SetPhotonFilterSpan(vec4 span)
{
    return false;
}

Kinematics GetBinaryLocalKinematics(vec4 event)
{
    // 质心局部图内直接查询历史场；不把热循环事件换回世界空间。
    // SetWorldBlackHoleChart 已完成系统初始化，RK4 子阶段不再携带初始化分支。
    vec4 clock = vec4(TransportToWorld[0].w, TransportToWorld[1].w,
                      TransportToWorld[2].w, TransportToWorld[3].w);
    float referenceTime = (TransportReference.w - Scene.CameraEvent.w) + TransportReferenceLow.w;
    float time = referenceTime + dot(clock, event);
    Kinematics motion = GetOriginalRetardedKinematics(vec4(event.xyz, time));
    motion.FirstChargeSquared = motion.Q1 * motion.Q1;
    return motion;
}


Kinematics GetLocalKinematics(vec4 event)
{
    // 世界入口及独立几何查询保留通用接口；RK4 使用入口选定的专用函数。
    if (!TransportLocal)
    {
        return GetLienardWiechertKinematics(event);
    }
    if (TransportStationary)
    {
        return GetStationaryLocalKinematics(event);
    }
    return GetBinaryLocalKinematics(event);
}

#endif

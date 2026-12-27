#ifndef NPGS_CATALOG_JOINT_MOTION
#define NPGS_CATALOG_JOINT_MOTION

#include "Common/ConicPolynomial.glsl"
#include "Common/WorldBinaryData.glsl"
#include "Common/BinaryStage.h"

struct CatalogJointMotion
{
    vec4 Orientation;
    vec4 Range;
    vec4 MergerCenter;
    vec4 KickVelocity;
    vec2 Coverage;
    float LengthScale;
    float MergerTime;
    uint Stride;
    float RootBound, PrimaryBound, SecondaryBound;
    WorldBinaryData Binary;
    uvec4 Sources;
    ivec4 Methods, Contents;
    float FrameSeparation, UnitScale;
    vec2 WorldlineTimeOffset;
    vec4 ObservationCenter, ObservationCenterLow;
    vec4 ObservationMembers[2], ObservationMembersLow[2];
};

// 输出相对系统固定原点的位置（场景 L）和速度（c）；调用方保留全局定点原点。
bool CatalogJointState(CatalogJointMotion motion, float memberScale, float time,
    out vec3 position, out vec3 velocity)
{
    position = velocity = vec3(0.0);
    if (!(motion.UnitScale > 0.0) || isnan(time) || isinf(time)) return false;
    bool covered = time >= motion.Coverage.x && time <= motion.Coverage.y;
    // 后台补齐期间读取已有端点，不向区间外外推高阶多项式。
    time = clamp(time, motion.Coverage.x, motion.Coverage.y);
    if (time >= motion.MergerTime)
    {
        position = motion.LengthScale * motion.MergerCenter.xyz
            + (time - motion.MergerTime) * motion.KickVelocity.xyz;
        velocity = motion.KickVelocity.xyz;
    }
    else
    {
        bool resident;
        ConicJet state = EvaluateConicWorldline(motion.Range,
            motion.WorldlineTimeOffset, ConicScaledTime(time, motion.Binary.WorldlineTimeScale), resident);
        covered = covered && resident;
        position = motion.LengthScale * (state.Center + memberScale * state.Position);
        velocity = state.CenterVelocity + memberScale * state.Velocity;
    }
    vec4 q = motion.Orientation;
    position += 2.0 * cross(q.xyz, cross(q.xyz, position) + q.w * position);
    velocity += 2.0 * cross(q.xyz, cross(q.xyz, velocity) + q.w * velocity);
    return covered;
}
#endif

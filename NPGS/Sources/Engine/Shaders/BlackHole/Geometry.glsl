// 单洞与双洞共用的 KN 几何；坐标 xyz,t，度规 +++-。
#ifndef NPGS_TRANSPORT_GEOMETRY
#define NPGS_TRANSPORT_GEOMETRY
#include "SingleRadialFade.h"

struct KerrData
{
    float r;
    float r2;
    float a2;
    float f;
    float RingDistance;
    vec3 Position;
    vec3 Velocity;
    float Gamma;
    float BoostK;
    vec4 NullVector;
    vec3 GradF;
    vec3 GradNullX;
    vec3 GradNullY;
    vec3 GradNullZ;
    vec3 GradNullT;
};

struct BinaryGeometry
{
    Kinematics Motion;
    vec2 AppliedFade;
    KerrData First;
    KerrData Second;
    float LowerFirst;
    float LowerSecond;
    float LowerCross;
};

struct RayState
{
    vec4 X;
    vec4 P;
};

struct CameraFrame
{
    vec4 U;
    vec4 X;
    vec4 Y;
    vec4 Z;
};

struct TraceResult
{
    vec3 EscapeDir;
    float FreqShift;
    int Status;
    int Steps;
};

bool IsFinite(vec4 value)
{
    return !any(isnan(value)) && !any(isinf(value));
}

vec4 FlatLower(vec4 value)
{
    return vec4(value.xyz, -value.w);
}

float CubicInterpolate(float value)
{
    return value * value * (3.0 - 2.0 * value);
}

float GravityFade(vec3 position, float mass)
{
    // 与单洞的材质包围半径一致；每步冻结淡出，不对它求导。
    float radiusRs = length(position) / (2.0 * mass);
#ifdef NPGS_WORLD_TRANSPORT
    return CubicInterpolate(clamp(1.0 - (radiusRs - 100.0) / (WorldFadeRadiusRs() - 100.0), 0.0, 1.0));
#else
    return CubicInterpolate(clamp(1.0 - (radiusRs - 100.0) / 401.0, 0.0, 1.0));
#endif
}

vec3 TransformGradient(vec3 value, KerrData data)
{
    return value + data.BoostK * data.Velocity * dot(data.Velocity, value);
}

void ComputeKerr(float mass, vec3 spin, float chargeSquared, vec3 center, vec3 velocity, vec3 position, float fade,
                 bool skipInactive, out KerrData data)
{
    data.r = 0.0;
    data.r2 = 0.0;
    data.a2 = 0.0;
    data.f = 0.0;
    data.RingDistance = 1e30;
    data.Position = vec3(0.0);
    data.Velocity = velocity;
    data.Gamma = 1.0;
    data.BoostK = 0.5;
    data.NullVector = vec4(0.0);
    data.GradF = vec3(0.0);
    data.GradNullX = vec3(0.0);
    data.GradNullY = vec3(0.0);
    data.GradNullZ = vec3(0.0);
    data.GradNullT = vec3(0.0);
    if (mass == 0.0)
    {
        return;
    }

    float speed2 = dot(velocity, velocity);
    data.Gamma = inversesqrt(1.0 - speed2);
    data.BoostK = data.Gamma * data.Gamma / (data.Gamma + 1.0);
    vec3 offset = position - center;
    data.Position = offset + data.BoostK * velocity * dot(velocity, offset);

    float position2 = dot(data.Position, data.Position);
    data.a2 = dot(spin, spin);
    float axial = dot(spin, data.Position);
    float halfB = 0.5 * (position2 - data.a2);
    float root = sqrt(halfB * halfB + axial * axial);
    data.r2 = halfB >= 0.0 ? halfB + root : axial * axial / max(root - halfB, 1e-30);
    data.r = sqrt(max(data.r2, 1e-24 * mass * mass));
    data.r2 = data.r * data.r;

    float spinLength = sqrt(data.a2);
    float height = spinLength > 0.0 ? axial / spinLength : 0.0;
    float cylindrical = sqrt(max(0.0, position2 - height * height));
    data.RingDistance = length(vec2(cylindrical - spinLength, height));

    float invR2 = 1.0 / data.r2;
    float sigma = data.r2 + axial * axial * invR2;
    float invSigma = 1.0 / sigma;
    float invD = 1.0 / (data.r2 + data.a2);
    data.f = (2.0 * mass * data.r - chargeSquared) * invSigma * fade;
    if (skipInactive && fade == 0.0)
    {
        // 几何距离仍供捕获、淡出及步长使用；零场项不再构造光线力的梯度。
        return;
    }

    // outgoing KS。此零向量是本地单洞 outgoing l^mu 的整体负号，度规不变。
    vec3 localNull = (data.r * data.Position + cross(spin, data.Position) + spin * (axial / data.r)) * invD;
    float velocityDotNull = dot(velocity, localNull);
    data.NullVector = vec4(localNull + (data.BoostK * velocityDotNull + data.Gamma) * velocity,
                           data.Gamma * (1.0 + velocityDotNull));

    vec3 gradR = (data.r2 * data.Position + axial * spin) * (invSigma / data.r);
    vec3 gradSigma = 2.0 * ((position2 - data.a2) * data.Position + 2.0 * axial * spin) * invSigma;
    vec3 gradF = (2.0 * mass * fade * gradR - data.f * gradSigma) * invSigma;
    vec3 spinInvR2 = spin * invR2;
    vec3 numeratorX =
        gradR.x * data.Position + vec3(data.r, spin.z, -spin.y) + spinInvR2 * (spin.x * data.r - axial * gradR.x);
    vec3 numeratorY =
        gradR.y * data.Position + vec3(-spin.z, data.r, spin.x) + spinInvR2 * (spin.y * data.r - axial * gradR.y);
    vec3 numeratorZ =
        gradR.z * data.Position + vec3(spin.y, -spin.x, data.r) + spinInvR2 * (spin.z * data.r - axial * gradR.z);
    vec3 denominatorGradient = 2.0 * data.r * gradR;
    vec3 nullX = (numeratorX - localNull * denominatorGradient.x) * invD;
    vec3 nullY = (numeratorY - localNull * denominatorGradient.y) * invD;
    vec3 nullZ = (numeratorZ - localNull * denominatorGradient.z) * invD;

    vec3 gradX = TransformGradient(vec3(nullX.x, nullY.x, nullZ.x), data);
    vec3 gradY = TransformGradient(vec3(nullX.y, nullY.y, nullZ.y), data);
    vec3 gradZ = TransformGradient(vec3(nullX.z, nullY.z, nullZ.z), data);
    vec3 gradVelocityDotNull = velocity.x * gradX + velocity.y * gradY + velocity.z * gradZ;
    data.GradF = TransformGradient(gradF, data);
    data.GradNullX = gradX + data.BoostK * velocity.x * gradVelocityDotNull;
    data.GradNullY = gradY + data.BoostK * velocity.y * gradVelocityDotNull;
    data.GradNullZ = gradZ + data.BoostK * velocity.z * gradVelocityDotNull;
    data.GradNullT = data.Gamma * gradVelocityDotNull;
}

void ComputeKerr(float mass, vec3 spin, float charge, vec3 center, vec3 velocity, vec3 position, float fade,
                 out KerrData data)
{
    ComputeKerr(mass, spin, charge * charge, center, velocity, position, fade, true, data);
}

// 双项 KS 逆矩阵的三个对称系数共用同一分母。号差检查只取行列式，无需求逆。
struct BinaryMetricFactors
{
    float First;
    float Second;
    float Cross;
    float Determinant;
};

BinaryMetricFactors GetBinaryMetricFactors(BinaryGeometry geometry)
{
    vec4 first = geometry.First.NullVector;
    vec4 second = geometry.Second.NullVector;
    float firstNorm = dot(first, FlatLower(first));
    float secondNorm = dot(second, FlatLower(second));
    float crossNorm = dot(first, FlatLower(second));
    float f1 = geometry.First.f;
    float f2 = geometry.Second.f;
    float firstFactor = 1.0 - f1 * firstNorm;
    float secondFactor = 1.0 - f2 * secondNorm;
    float determinant = firstFactor * secondFactor - f1 * f2 * crossNorm * crossNorm;

    return BinaryMetricFactors(f1 * secondFactor, f2 * firstFactor, f1 * f2 * crossNorm, determinant);
}

void MatchCovariantMetric(inout BinaryGeometry geometry)
{
    BinaryMetricFactors factors = GetBinaryMetricFactors(geometry);
    geometry.LowerFirst = factors.First / factors.Determinant;
    geometry.LowerSecond = factors.Second / factors.Determinant;
    geometry.LowerCross = factors.Cross / factors.Determinant;
}

// 调用方保证旧淡出非零；沿用冻结淡出的梯度，按新系数同比缩放。
void RefreshGeometryFade(vec2 fade, inout BinaryGeometry geometry)
{
    vec2 scale = fade / geometry.AppliedFade;
    geometry.First.f *= scale.x;
    geometry.First.GradF *= scale.x;
    geometry.Second.f *= scale.y;
    geometry.Second.GradF *= scale.y;
    geometry.AppliedFade = fade;
    MatchCovariantMetric(geometry);
}

#ifdef NPGS_WORLD_TRANSPORT
void ComputeMotionGeometry(vec4 position, Kinematics motion, vec2 fade, bool skipInactive,
                           out BinaryGeometry geometry)
{
    geometry.Motion = motion;
    geometry.AppliedFade = fade;
    ComputeKerr(motion.M1, motion.a1_up, motion.FirstChargeSquared, motion.X1_up, motion.V1_up, position.xyz, fade.x,
                skipInactive, geometry.First);
    // 只复用输入完全相同的重合场项；保留两项表示及原有求和顺序。
    if (motion.IsRemnant && fade.x == fade.y
        && motion.M1 == motion.M2 && motion.Q1 == motion.Q2
        && motion.a1_up == motion.a2_up && motion.X1_up == motion.X2_up && motion.V1_up == motion.V2_up)
    {
        geometry.Second = geometry.First;
    }
    else
    {
        ComputeKerr(motion.M2, motion.a2_up, motion.Q2 * motion.Q2, motion.X2_up, motion.V2_up, position.xyz, fade.y,
                    skipInactive, geometry.Second);
    }
    MatchCovariantMetric(geometry);
}

void ComputeMotionGeometry(vec4 position, Kinematics motion, vec2 fade, out BinaryGeometry geometry)
{
    ComputeMotionGeometry(position, motion, fade, true, geometry);
}

void ComputeGeometry(vec4 position, vec2 fade, out BinaryGeometry geometry)
{
    Kinematics motion = GetLocalKinematics(position);
    ComputeMotionGeometry(position, motion, fade, geometry);
}
#else
void ComputeGeometry(vec4 position, vec2 fade, out BinaryGeometry geometry)
{
    geometry.Motion = GetLienardWiechertKinematics(position);
    geometry.AppliedFade = fade;
    Kinematics motion = geometry.Motion;
    ComputeKerr(motion.M1, motion.a1_up, motion.Q1, motion.X1_up, motion.V1_up, position.xyz, fade.x,
                geometry.First);
    ComputeKerr(motion.M2, motion.a2_up, motion.Q2, motion.X2_up, motion.V2_up, position.xyz, fade.y,
                geometry.Second);
    MatchCovariantMetric(geometry);
}
#endif

vec2 BinaryGeometryFade(BinaryGeometry geometry)
{
    float first = geometry.Motion.M1 > 0.0 ? GravityFade(geometry.First.Position, geometry.Motion.InteractionMass.x) : 0.0;
    float second = geometry.Motion.M2 > 0.0 ? GravityFade(geometry.Second.Position, geometry.Motion.InteractionMass.y) : 0.0;
    return vec2(first, second);
}

vec2 GeometryFade(BinaryGeometry geometry)
{
    float first = geometry.Motion.M1 > 0.0 ? GravityFade(geometry.First.Position, geometry.Motion.InteractionMass.x) : 0.0;
    float second = geometry.Motion.M2 > 0.0 ? GravityFade(geometry.Second.Position, geometry.Motion.InteractionMass.y) : 0.0;
#ifdef NPGS_WORLD_TRANSPORT
    if (WorldDomainKind(TransportDomain) == 3)
    {
        first = geometry.Motion.M1 > 0.0
            ? SingleRadialFade(abs(geometry.First.r) / (2.0 * geometry.Motion.M1), WorldFadeRadiusRs()).x : 0.0;
        second = geometry.Motion.M2 > 0.0
            ? SingleRadialFade(abs(geometry.Second.r) / (2.0 * geometry.Motion.M2), WorldFadeRadiusRs()).x : 0.0;
    }
#endif
    return vec2(first, second);
}

vec4 RaiseIndexBinary(vec4 value, BinaryGeometry geometry)
{
    vec4 first = geometry.First.NullVector;
    vec4 second = geometry.Second.NullVector;
    vec4 result = FlatLower(value) - geometry.First.f * dot(first, value) * first -
                  geometry.Second.f * dot(second, value) * second;
    return result;
}

vec4 LowerIndexBinary(vec4 value, BinaryGeometry geometry)
{
    vec4 first = FlatLower(geometry.First.NullVector);
    vec4 second = FlatLower(geometry.Second.NullVector);
    float firstDot = dot(first, value);
    float secondDot = dot(second, value);
    vec4 result = FlatLower(value) + (geometry.LowerFirst * firstDot + geometry.LowerCross * secondDot) * first +
                  (geometry.LowerSecond * secondDot + geometry.LowerCross * firstDot) * second;
    // 静界附近先构造 g_tt，再乘 p^t；避免两个很大的时间分量相减丢失守恒能量。
    float firstTime = geometry.LowerFirst * first.w + geometry.LowerCross * second.w;
    float secondTime = geometry.LowerSecond * second.w + geometry.LowerCross * first.w;
    float timeMetric = fma(firstTime, first.w, fma(secondTime, second.w, -1.0));
    result.w = fma(timeMetric, value.w,
        dot(firstTime * first.xyz + secondTime * second.xyz, value.xyz));
    return result;
}


vec4 TransportRestCovector(vec4 value, vec3 velocity)
{
    float gamma = inversesqrt(1.0 - dot(velocity, velocity));
    float projection = dot(velocity, value.xyz);
    vec3 space = value.xyz + (gamma * gamma / (gamma + 1.0) * projection + gamma * value.w) * velocity;
    return vec4(space, gamma * (value.w + projection));
}

vec4 LocalFlatMomentum(vec4 momentum, BinaryGeometry geometry)
{
    // 插值协变动量，保留单洞共动能量；随后在平直度规下恢复零约束。
    float firstWeight = abs(geometry.First.f);
    float secondWeight = abs(geometry.Second.f);
    vec3 velocity = (firstWeight * geometry.Motion.V1_up + secondWeight * geometry.Motion.V2_up)
        / max(firstWeight + secondWeight, 1e-30);
    vec4 rest = TransportRestCovector(momentum, velocity);
    rest.xyz *= abs(rest.w) / max(length(rest.xyz), 1e-30);
    return FlatLower(TransportRestCovector(rest, -velocity));
}

#endif

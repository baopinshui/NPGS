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
    float Fade;
    float RingDistance;
    vec3 Position;
    vec3 Velocity;
    float Gamma;
    float BoostK;
    vec4 FieldVector;      // KS主方向，径向分量除以G
    vec4 RadialVector;     // 成员共动系的∂X/∂r，随场源一起boost
    float RadialFactor;
    float InverseScale;    // 1/G
    float ScaleSlope;      // d(1/G)/dr
    float InverseD;
    float Axial;
    vec3 Spin;
    vec3 GradR;
    vec3 GradF;
    vec3 GradRadial;
};

struct BinaryGeometry
{
    Kinematics Motion;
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

// 共动系使用成员自己的交互半径。合并后两项共用遗迹的Rs。
float MemberFadeBoundary()
{
#ifdef NPGS_WORLD_TRANSPORT
    return WorldFadeRadiusRs();
#else
    return 501.0;
#endif
}

// 对每个场项先在共动系里令ds=G dr，再变换到质心系。
// 输入场源状态和位置，输出逆度规的两项、径向函数及其空间导数。
void ComputeKerr(float mass, vec3 spin, float chargeSquared, vec3 center, vec3 velocity, vec3 position,
                 float interactionMass, out KerrData data)
{
    data.r = 0.0;
    data.r2 = 0.0;
    data.a2 = 0.0;
    data.f = 0.0;
    data.Fade = 0.0;
    data.RingDistance = 1e30;
    data.Position = vec3(0.0);
    data.Velocity = velocity;
    data.Gamma = 1.0;
    data.BoostK = 0.5;
    data.FieldVector = vec4(0.0);
    data.RadialVector = vec4(0.0);
    data.RadialFactor = 0.0;
    data.InverseScale = 1.0;
    data.ScaleSlope = 0.0;
    data.InverseD = 0.0;
    data.Axial = 0.0;
    data.Spin = spin;
    data.GradR = vec3(0.0);
    data.GradF = vec3(0.0);
    data.GradRadial = vec3(0.0);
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
    float unit = 2.0 * interactionMass;
    float rho = data.r / unit;
    vec2 fade = SingleRadialFade(rho, MemberFadeBoundary());
    data.Fade = fade.x;
    if (fade.x == 0.0) return;

    data.InverseD = invD;
    data.Axial = axial;
    data.GradR = (data.r2 * data.Position + axial * spin) * (invSigma / data.r);
    vec3 gradSigma = 4.0 * data.r * data.GradR - 2.0 * data.Position;
    float numerator = 2.0 * mass * data.r - chargeSquared;
    float slope = 2.0 * mass * fade.x + numerator * fade.y / unit;
    data.f = numerator * invSigma * fade.x;
    data.GradF = (slope * data.GradR - data.f * gradSigma) * invSigma;

    // 逆度规的空间平直项沿径向多出(1/G²-1)nnᵀ/(n·n)。
    // 遗迹由两个半质量场相加，径向项也按质量分摊。
    vec3 axis = (data.r * data.Position + spin * (axial / data.r)) * invD;
    if (fade.y != 0.0)
    {
        float d = 0.5 * fade.y;
        float h = 1.0 / (1.0 + d);
        float dh = -0.5 * SingleRadialFadeSecond(rho, MemberFadeBoundary()) * h * h / unit;
        data.InverseScale = h;
        data.ScaleSlope = dh;
        float share = mass / interactionMass;
        float factor = share * d * (2.0 + d) * h * h;
        float D = data.r2 + data.a2;
        data.RadialFactor = factor * D * invSigma;
        float rate = 2.0 * (data.r * factor - share * h * dh * D);
        data.GradRadial = (rate * data.GradR - data.RadialFactor * gradSigma) * invSigma;
        float vn = dot(velocity, axis);
        data.RadialVector = vec4(axis + data.BoostK * vn * velocity, data.Gamma * vn);
    }

    // outgoing KS，主方向取单洞l^μ的整体负号。
    vec3 field = data.InverseScale * axis + cross(spin, data.Position) * invD;
    float vf = dot(velocity, field);
    data.FieldVector = vec4(field + (data.BoostK * vf + data.Gamma) * velocity, data.Gamma * (1.0 + vf));
}

struct BinaryMetricFactors
{
    float First;
    float Second;
    float Cross;
    float Determinant;
};

BinaryMetricFactors GetBinaryMetricFactors(BinaryGeometry geometry)
{
    vec4 first = geometry.First.FieldVector;
    vec4 second = geometry.Second.FieldVector;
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

// 输入质心系事件和同一时刻的运动学，输出两个场项和降指标所需系数。
void ComputeMotionGeometry(vec4 position, Kinematics motion, out BinaryGeometry geometry)
{
    geometry.Motion = motion;
#ifdef NPGS_WORLD_TRANSPORT
    float firstChargeSquared = motion.FirstChargeSquared;
#else
    float firstChargeSquared = motion.Q1 * motion.Q1;
#endif
    ComputeKerr(motion.M1, motion.a1_up, firstChargeSquared, motion.X1_up, motion.V1_up,
                position.xyz, motion.InteractionMass.x, geometry.First);
    if (motion.IsRemnant && motion.M1 == motion.M2 && motion.Q1 == motion.Q2
        && motion.a1_up == motion.a2_up && motion.X1_up == motion.X2_up && motion.V1_up == motion.V2_up
        && motion.InteractionMass.x == motion.InteractionMass.y)
    {
        geometry.Second = geometry.First;
    }
    else
    {
        ComputeKerr(motion.M2, motion.a2_up, motion.Q2 * motion.Q2, motion.X2_up, motion.V2_up,
                    position.xyz, motion.InteractionMass.y, geometry.Second);
    }
    MatchCovariantMetric(geometry);
}

void ComputeGeometry(vec4 position, out BinaryGeometry geometry)
{
#ifdef NPGS_WORLD_TRANSPORT
    Kinematics motion = GetLocalKinematics(position);
#else
    Kinematics motion = GetLienardWiechertKinematics(position);
#endif
    ComputeMotionGeometry(position, motion, geometry);
}

// 一个场项对升指标的贡献，输入协变四动量。
vec4 RaiseKerrTerm(vec4 p, KerrData data)
{
    return -data.f * dot(data.FieldVector, p) * data.FieldVector
        - data.RadialFactor * dot(data.RadialVector, p) * data.RadialVector;
}

vec4 RaiseIndexBinary(vec4 value, BinaryGeometry geometry)
{
    return FlatLower(value) + RaiseKerrTerm(value, geometry.First) + RaiseKerrTerm(value, geometry.Second);
}

// 叠加场只在需要降指标、判定光锥或解空间二次型时展开完整矩阵。
mat4 BinaryInverseMetric(BinaryGeometry geometry)
{
    mat4 basis = mat4(1.0);
    return mat4(RaiseIndexBinary(basis[0], geometry), RaiseIndexBinary(basis[1], geometry),
                RaiseIndexBinary(basis[2], geometry), RaiseIndexBinary(basis[3], geometry));
}

bool HasRadialScale(BinaryGeometry geometry)
{
    return geometry.First.RadialFactor != 0.0 || geometry.Second.RadialFactor != 0.0;
}

vec4 LowerKerrPair(vec4 value, BinaryGeometry geometry)
{
    vec4 first = FlatLower(geometry.First.FieldVector);
    vec4 second = FlatLower(geometry.Second.FieldVector);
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


vec4 LowerIndexBinary(vec4 value, BinaryGeometry geometry)
{
    if (HasRadialScale(geometry))
        return inverse(BinaryInverseMetric(geometry)) * value;
    return LowerKerrPair(value, geometry);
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

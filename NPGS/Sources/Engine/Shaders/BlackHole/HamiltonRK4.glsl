// 共用 RK4 和上一步误差反馈；接受本步，只预测下一步。
#ifndef NPGS_TRANSPORT_RK4
#define NPGS_TRANSPORT_RK4

#ifdef NPGS_PHOTON_FILTER
bool SamePhotonMotion(Kinematics a, Kinematics b)
{
    return a.X1_up == b.X1_up && a.X2_up == b.X2_up
        && a.V1_up == b.V1_up && a.V2_up == b.V2_up
        && a.a1_up == b.a1_up && a.a2_up == b.a2_up
        && a.M1 == b.M1 && a.M2 == b.M2 && a.Q1 == b.Q1 && a.Q2 == b.Q2
        && a.InteractionMass == b.InteractionMass && a.IsRemnant == b.IsRemnant;
}

#endif

vec3 KerrForce(vec4 momentum, KerrData data)
{
    float contraction = dot(data.NullVector, momentum);
    vec3 gradient = momentum.x * data.GradNullX + momentum.y * data.GradNullY + momentum.z * data.GradNullZ +
                    momentum.w * data.GradNullT;
    return 0.5 * contraction * contraction * data.GradF + data.f * contraction * gradient;
}

RayState GetDerivatives(vec4 momentum, BinaryGeometry geometry)
{
    RayState derivative;
    derivative.X = RaiseIndexBinary(momentum, geometry);
    vec3 firstForce = KerrForce(momentum, geometry.First);
    vec3 secondForce = KerrForce(momentum, geometry.Second);
    // 沿用原作的平动绝热近似；未包含轨道加速、自旋变化及推迟状态的完整链式导数。
    derivative.P = vec4(firstForce + secondForce,
                        -dot(geometry.Motion.V1_up, firstForce) - dot(geometry.Motion.V2_up, secondForce));
    return derivative;
}

void CorrectWorldNullMomentum(inout vec4 momentum, BinaryGeometry geometry)
{
    // 静止单洞固定 RK4 已积分出的 P_t，调整空间动量，保留其守恒能量。
    KerrData first = geometry.First;
    KerrData second = geometry.Second;
    if (first.f == 0.0)
    {
        first = second;
        second.f = 0.0;
    }
    if (first.f < 0.0 && second.f == 0.0 && first.Velocity == vec3(0.0))
    {
        vec3 center = first.f * momentum.w * first.NullVector.w * first.NullVector.xyz / (1.0 - first.f);
        vec3 spatial = momentum.xyz - center;
        float parallel = dot(first.NullVector.xyz, spatial);
        float norm = dot(spatial, spatial) - first.f * parallel * parallel;
        if (norm > 0.0)
        {
            momentum.xyz = center + spatial * (abs(momentum.w) * inversesqrt((1.0 - first.f) * norm));
        }
        return;
    }

    float firstDot = dot(first.NullVector.xyz, momentum.xyz);
    float secondDot = dot(second.NullVector.xyz, momentum.xyz);
    float a = dot(momentum.xyz, momentum.xyz) - first.f * firstDot * firstDot - second.f * secondDot * secondDot;
    float b =
        -2.0 * momentum.w * (first.f * firstDot * first.NullVector.w + second.f * secondDot * second.NullVector.w);
    float c = -momentum.w * momentum.w *
              (1.0 + first.f * first.NullVector.w * first.NullVector.w +
               second.f * second.NullVector.w * second.NullVector.w);
    float discriminant = b * b - 4.0 * a * c;
    if (discriminant >= 0.0 && abs(2.0 * a) > 1e-9)
    {
        float root = sqrt(discriminant);
        float firstScale = (-b + root) / (2.0 * a);
        float secondScale = (-b - root) / (2.0 * a);
        float scale = abs(firstScale - 1.0) < abs(secondScale - 1.0) ? firstScale : secondScale;
        momentum.xyz *= mix(scale, 1.0, clamp(abs(scale - 1.0) / 0.1 - 1.0, 0.0, 1.0));
    }
}

bool CorrectBinaryNullMomentum(inout vec4 momentum, BinaryGeometry geometry)
{
    // 原双洞规则：固定空间动量，重解 P_t。选取与传入光线连续的根。
    vec4 first = geometry.First.NullVector;
    vec4 second = geometry.Second.NullVector;
    float f1 = geometry.First.f;
    float f2 = geometry.Second.f;
    float firstDot = dot(first.xyz, momentum.xyz);
    float secondDot = dot(second.xyz, momentum.xyz);
    float a = -1.0 - f1 * first.w * first.w - f2 * second.w * second.w;
    float b = -2.0 * (f1 * firstDot * first.w + f2 * secondDot * second.w);
    float c = dot(momentum.xyz, momentum.xyz) - f1 * firstDot * firstDot - f2 * secondDot * secondDot;
    float discriminant = fma(-4.0 * a, c, b * b);
    if (discriminant >= 0.0 && (a != 0.0 || b != 0.0 || c == 0.0))
    {
        // q 形式避免近零根的相消；a=0 时保留线性方程的有限根。
        float root = sqrt(discriminant);
        float q = -0.5 * (b + (b >= 0.0 ? root : -root));
        if (a == 0.0)
        {
            if (b == 0.0) return c == 0.0;
            momentum.w = -c / b;
        }
        else if (q == 0.0)
        {
            momentum.w = -b / (2.0 * a);
        }
        else
        {
            float firstRoot = q / a;
            float secondRoot = c / q;
            momentum.w = abs(firstRoot - momentum.w) < abs(secondRoot - momentum.w)
                ? firstRoot : secondRoot;
        }
        return IsFinite(momentum);
    }

    // 负 f 可使固定空间动量的时间方程无实根。推广单洞的偏心缩放：
    // H = (p-center)^T S (p-center) + P_t^2 (a-b^T S^-1 b)。
    // 仅在空间块正定时使用这个椭球；不把负判别式钳成一条伪光线。
    // S 是单位阵的两项秩一更新，只需求解两条零向量张成的二维子空间。
    float firstFactor = 1.0 - f1 * dot(first.xyz, first.xyz);
    float secondFactor = 1.0 - f2 * dot(second.xyz, second.xyz);
    float crossTerm = dot(first.xyz, second.xyz);
    float determinant = firstFactor * secondFactor - f1 * f2 * crossTerm * crossTerm;
    if (!(firstFactor + secondFactor > 0.0 && determinant > 0.0)) return false;
    vec3 mixed = -f1 * first.w * first.xyz - f2 * second.w * second.xyz;
    vec3 shifted = (-f1 * (secondFactor * first.w + f2 * crossTerm * second.w) * first.xyz
        - f2 * (firstFactor * second.w + f1 * crossTerm * first.w) * second.xyz) / determinant;
    vec3 center = -momentum.w * shifted;
    vec3 offset = momentum.xyz - center;
    float firstOffset = dot(first.xyz, offset);
    float secondOffset = dot(second.xyz, offset);
    float norm = dot(offset, offset) - f1 * firstOffset * firstOffset - f2 * secondOffset * secondOffset;
    float radius2 = momentum.w * momentum.w * (dot(mixed, shifted) - a);
    if (!(norm > 0.0 && radius2 > 0.0)) return false;
    momentum.xyz = center + offset * sqrt(radius2 / norm);
    return IsFinite(momentum);
}

bool CorrectSingleNullMomentum(inout vec4 momentum, BinaryGeometry geometry)
{
#ifdef NPGS_WORLD_TRANSPORT
    if (geometry.First.f == 0.0 && geometry.Second.f == 0.0)
    {
        // 平直段保持传入动量；重复投影会把舍入残差累积成额外频移。
        return true;
    }

    // 世界独立单洞沿用瞬时共动投影。
    float firstWeight = abs(geometry.First.f);
    float secondWeight = abs(geometry.Second.f);
    vec3 velocity = (firstWeight * geometry.Motion.V1_up + secondWeight * geometry.Motion.V2_up)
        / max(firstWeight + secondWeight, 1e-30);
    vec4 restMomentum = TransportRestCovector(momentum, velocity);
    vec4 restSpatial = vec4(restMomentum.xyz, 0.0);
    vec4 spatial = TransportRestCovector(restSpatial, -velocity);
    vec4 temporal = momentum - spatial;
    vec4 raisedTemporal = RaiseIndexBinary(temporal, geometry);
    float a = dot(spatial, RaiseIndexBinary(spatial, geometry));
    float b = 2.0 * dot(spatial, raisedTemporal);
    float c = dot(temporal, raisedTemporal);
    float discriminant = b * b - 4.0 * a * c;
    if (discriminant >= 0.0 && abs(a) > 1e-9)
    {
        float root = sqrt(discriminant);
        float first = (-b + root) / (2.0 * a);
        float second = (-b - root) / (2.0 * a);
        float scale = abs(first - 1.0) < abs(second - 1.0) ? first : second;
        scale = mix(scale, 1.0, clamp(abs(scale - 1.0) / 0.1 - 1.0, 0.0, 1.0));
        momentum += (scale - 1.0) * spatial;
    }
#else
    CorrectWorldNullMomentum(momentum, geometry);
#endif
    // 传播循环统一检查事件和动量是否有限；单洞投影沿用原来的接受规则。
    return true;
}

float RingDistance(BinaryGeometry geometry)
{
    return min(geometry.First.RingDistance, geometry.Second.RingDistance);
}

float GeometricStep(RayState derivative, KerrData data)
{
    if (data.RingDistance == 1e30)
    {
        return 1e30;
    }
    // 沿用原双洞的空间仿射速度；单洞退化为同一静止系公式。
    float velocityDotX = dot(data.Velocity, derivative.X.xyz);
    vec3 localVelocity = derivative.X.xyz + data.BoostK * velocityDotX * data.Velocity -
                         data.Gamma * derivative.X.w * data.Velocity;
    return data.RingDistance / (length(localVelocity) + 1e-9);
}

float InitialStep(RayState derivative, BinaryGeometry geometry)
{
    // 初始反馈预算与后续几何限步使用同一空间仿射尺度。
    return 0.1 * min(GeometricStep(derivative, geometry.First), GeometricStep(derivative, geometry.Second))
        / max(iQuality, 0.01);
}

float StepTolerance()
{
    return max(6.4e-4 / pow(max(iQuality, 1.0), 4.0), 1.28e-6);
}

float BinaryFeedbackWeight(Kinematics motion)
{
#ifdef NPGS_WORLD_TRANSPORT
    if (TransportStationary) return 1.0;
    BinarySystem system = OriginalBinarySystem;
    float fadeRadius = WorldFadeRadiusRs();
#else
    if (SYS.bh1.M == 0.0 || SYS.bh2.M == 0.0) return 1.0;
    BinarySystem system = SYS;
    float fadeRadius = 501.0;
#endif
    float separation = length(motion.X1_up - motion.X2_up);
    float before = smoothstep(0.9, 1.0, separation / (2.0 * fadeRadius * system.m));
    float after = smoothstep(32.0 * system.m, 96.0 * system.m, motion.EarliestSourceTime - system.tc);
    return max(before, after);
}

bool CorrectNullMomentum(inout vec4 momentum, BinaryGeometry geometry)
{
#ifdef NPGS_WORLD_TRANSPORT
    bool binary = !TransportStationary;
#else
    bool binary = SYS.bh1.M > 0.0 && SYS.bh2.M > 0.0;
#endif
    return binary ? CorrectBinaryNullMomentum(momentum, geometry) : CorrectSingleNullMomentum(momentum, geometry);
}

float SelectStep(RayState state, RayState derivative, BinaryGeometry geometry, float nextStep, float feedback)
{
    float stepGeometry =
        min(GeometricStep(derivative, geometry.First), GeometricStep(derivative, geometry.Second));
    float stepForce = length(state.P.xyz) / (length(derivative.P.xyz) + 1e-15 / SYS.m);
    float quality = max(iQuality, 0.01);
    float step = min(0.5 * min(stepGeometry, stepForce), nextStep * quality);
    if (feedback < 1.0)
    {
        // 始终保留几何/力上限，反馈历史仍逐步更新，恢复时不继承旧的小步长。
        step = mix(0.5 * min(stepGeometry, stepForce), step, feedback);
    }
    float result = max(step, 1e-7 * SYS.m) / quality;
    return -result;
}

// 对线性预测半径上的三次淡出求精确平均；区间外分别为零场和完整场。
float MeanGravityFade(vec3 first, vec3 second, float mass)
{
    if (mass <= 0.0) return 0.0;
#ifdef NPGS_WORLD_TRANSPORT
    float width = WorldFadeRadiusRs() - 100.0;
#else
    float width = 401.0;
#endif
    float start = 1.0 - (length(first) / (2.0 * mass) - 100.0) / width;
    float end = 1.0 - (length(second) / (2.0 * mass) - 100.0) / width;
    float low = min(start, end);
    float high = max(start, end);
    float a = clamp(low, 0.0, 1.0);
    float b = clamp(high, 0.0, 1.0);
    // 因式分解原函数的差，避免近等半径相减损失精度。
    float squareSum = a * a + b * b;
    float mean = squareSum + a * b - 0.5 * (a + b) * squareSum;
    if (low >= 0.0 && high <= 1.0) return mean;
    if (high == low) return CubicInterpolate(a);
    float plateau = max(high - max(low, 1.0), 0.0);
    return ((b - a) * mean + plateau) / (high - low);
}

// 两成员沿当前切向预测本步末的位置，只用于选取本步冻结的淡出系数。
vec2 PredictedMeanGeometryFade(BinaryGeometry geometry, vec4 tangent, float step)
{
    KerrData first = geometry.First;
    KerrData second = geometry.Second;
    vec3 firstRate = tangent.xyz + first.BoostK * dot(first.Velocity, tangent.xyz) * first.Velocity
        - first.Gamma * tangent.w * first.Velocity;
    vec3 secondRate = tangent.xyz + second.BoostK * dot(second.Velocity, tangent.xyz) * second.Velocity
        - second.Gamma * tangent.w * second.Velocity;
    return vec2(MeanGravityFade(first.Position, first.Position + step * firstRate, geometry.Motion.InteractionMass.x),
        MeanGravityFade(second.Position, second.Position + step * secondRate, geometry.Motion.InteractionMass.y));
}

#include "HamiltonStep.glsl"


#endif

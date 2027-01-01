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

// 在场源系先将动量与径向、自旋两部分的梯度收缩，再变回质心系。
// 输入协变动量和单个场项，返回它对dX/dλ、dP/dλ的贡献。
RayState KerrDerivative(vec4 momentum, KerrData data)
{
    if (data.Fade == 0.0)
        return RayState(vec4(0.0), vec4(0.0));

    vec3 q = momentum.xyz + (data.BoostK * dot(data.Velocity, momentum.xyz)
        + data.Gamma * momentum.w) * data.Velocity;
    float qa = dot(q, data.Spin);
    float qx = dot(q, data.Position);
    float n = (data.r * qx + qa * data.Axial / data.r) * data.InverseD;
    vec3 rotation = cross(q, data.Spin);
    float twist = dot(rotation, data.Position) * data.InverseD;
    vec3 gradN = (data.r * q + (qa / data.r) * data.Spin
        + (qx - qa * data.Axial / data.r2 - 2.0 * data.r * n) * data.GradR) * data.InverseD;
    vec3 gradTwist = (rotation - 2.0 * data.r * twist * data.GradR) * data.InverseD;
    vec3 gradField = data.InverseScale * gradN + gradTwist + data.ScaleSlope * n * data.GradR;

    float k = dot(data.FieldVector, momentum);
    vec3 force = 0.5 * k * k * data.GradF + data.f * k * gradField
               + 0.5 * n * n * data.GradRadial + data.RadialFactor * n * gradN;
    force += data.BoostK * data.Velocity * dot(data.Velocity, force);
    // 平动近似只计场源位移，不对轨道速度、旋量或推迟状态求导。
    return RayState(RaiseKerrTerm(momentum, data), vec4(force, -dot(data.Velocity, force)));
}

RayState GetDerivatives(vec4 momentum, BinaryGeometry geometry)
{
    RayState first = KerrDerivative(momentum, geometry.First);
    RayState second = KerrDerivative(momentum, geometry.Second);
    return RayState(FlatLower(momentum) + first.X + second.X, first.P + second.P);
}

// H(p,T)=aT²+bT+c，T是协变时间动量。输入固定的空间动量和两项几何。
vec3 BinaryNullForm(vec3 spatial, BinaryGeometry geometry)
{
    vec4 s = RaiseIndexBinary(vec4(spatial, 0.0), geometry);
    vec4 t = RaiseIndexBinary(vec4(0.0, 0.0, 0.0, 1.0), geometry);
    return vec3(t.w, 2.0 * s.w, dot(spatial, s.xyz));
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
    if (first.f < 0.0 && second.f == 0.0 && !HasRadialScale(geometry) && first.Velocity == vec3(0.0))
    {
        vec3 center = first.f * momentum.w * first.FieldVector.w * first.FieldVector.xyz / (1.0 - first.f);
        vec3 spatial = momentum.xyz - center;
        float parallel = dot(first.FieldVector.xyz, spatial);
        float norm = dot(spatial, spatial) - first.f * parallel * parallel;
        if (norm > 0.0)
        {
            momentum.xyz = center + spatial * (abs(momentum.w) * inversesqrt((1.0 - first.f) * norm));
        }
        return;
    }

    vec3 form = BinaryNullForm(momentum.xyz, geometry);
    float a = form.z;
    float b = form.y * momentum.w;
    float c = form.x * momentum.w * momentum.w;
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
    vec3 form = BinaryNullForm(momentum.xyz, geometry);
    float a = form.x;
    float b = form.y;
    float c = form.z;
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
    mat4 metric = BinaryInverseMetric(geometry);
    mat3 space = mat3(metric);
    float minor = fma(space[0][0], space[1][1], -space[0][1] * space[0][1]);
    if (!(space[0][0] > 0.0 && minor > 0.0 && determinant(space) > 0.0)) return false;
    vec3 mixed = metric[3].xyz;
    vec3 shifted = inverse(space) * mixed;
    vec3 offset = momentum.xyz + momentum.w * shifted;
    float norm = dot(offset, space * offset);
    float radius2 = momentum.w * momentum.w * (dot(mixed, shifted) - a);
    if (!(norm > 0.0 && radius2 > 0.0)) return false;
    momentum.xyz = offset * sqrt(radius2 / norm) - momentum.w * shifted;
    return IsFinite(momentum);
}

bool CorrectSingleNullMomentum(inout vec4 momentum, BinaryGeometry geometry)
{
#ifdef NPGS_WORLD_TRANSPORT
    if (geometry.First.Fade == 0.0 && geometry.Second.Fade == 0.0)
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

#include "HamiltonStep.glsl"


#endif

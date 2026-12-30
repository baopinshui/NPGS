// 数值双洞世界线与推迟查询，CPU 和世界 shader 共用。
// C++ 使用 double，GLSL 从本帧参考事件读取 C2 多项式缓存。
#ifdef __cplusplus
#define BINARY_OUT(type) type&
#else
#define BINARY_OUT(type) out type
#endif

struct BlackHoleBase
{
    float M;
    vec3 a_star_up;
    float Q_star;
};

struct BinarySystem
{
    BlackHoleBase bh1;
    BlackHoleBase bh2;
    float m;
    float eta;
    float delta_m;
    vec3 n_hat_0;
    vec3 u_hat_0;
    vec3 v_hat_0;
    vec3 J_dir;
    float chi_eff;
    float G_eff;
    float tc;
    vec3 v_kick_up;
    vec3 MergerCenter;
    vec3 a_fin_up;
    float Q_fin_star;
    float M_fin;
};

struct Kinematics
{
    vec3 X1_up;
    vec3 V1_up;
    vec3 a1_up;
    float Q1;
    float M1;
    vec3 X2_up;
    vec3 V2_up;
    vec3 a2_up;
    float Q2;
    float M2;
    bool IsRemnant;
#ifdef __cplusplus
    glm::dvec2 InteractionMass;
#else
    vec2 InteractionMass;
#endif
    float EarliestSourceTime;
    float LatestSourceTime;
#ifdef NPGS_WORLD_MOTION
    // 世界入口提供有符号的度规项；双洞动力学继续使用原始 Q1、Q2。
    float FirstChargeSquared;
#endif
};

BinarySystem SYS;
#ifdef NPGS_BINARY_REFERENCE_CLOCK
WorldBinaryData BinaryClock;
#endif
#ifdef __cplusplus
const float C_LIGHT = 299792.458;

void OrthonormalBasis(vec3 n, BINARY_OUT(vec3) u, BINARY_OUT(vec3) v)
{
    vec3 up = abs(n.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    u = normalize(cross(up, n));
    v = cross(n, u);
}

vec3 RotateVector(vec3 v_up, vec3 axis_up, float angle)
{
    float c = cos(angle), s = sin(angle);
    return v_up * c + cross(axis_up, v_up) * s + axis_up * dot(axis_up, v_up) * (1.0 - c);
}

void InitBinarySystem(float iMass1, float iMass2, vec3 iSpin1, vec3 iSpin2,
                      float iCharge1, float iCharge2, vec3 iOrbitNormal, float iInitialSeparation)
{
    SYS.bh1.M = iMass1;
    SYS.bh2.M = iMass2;
    SYS.bh1.a_star_up = iSpin1;
    SYS.bh2.a_star_up = iSpin2;
    SYS.bh1.Q_star = iCharge1;
    SYS.bh2.Q_star = iCharge2;
    SYS.m = SYS.bh1.M + SYS.bh2.M;

    // 单洞不进入旋近公式，避免 eta=0 的除零。
    if (SYS.bh1.M == 0.0 || SYS.bh2.M == 0.0)
    {
        return;
    }
    SYS.eta = (SYS.bh1.M * SYS.bh2.M) / (SYS.m * SYS.m);
    SYS.delta_m = (SYS.bh1.M - SYS.bh2.M) / SYS.m;
    SYS.G_eff = max(0.05, 1.0 - SYS.bh1.Q_star * SYS.bh2.Q_star);

    SYS.n_hat_0 =
        dot(iOrbitNormal, iOrbitNormal) > 0.0 ? normalize(iOrbitNormal) : vec3(0.0, 0.0, 1.0);
    OrthonormalBasis(SYS.n_hat_0, SYS.u_hat_0, SYS.v_hat_0);
    float R_init = iInitialSeparation > 0.0 ? iInitialSeparation : 8.0 * SYS.m;
    float L_mag = SYS.eta * SYS.m * sqrt(SYS.G_eff * SYS.m * R_init);
    vec3 L_0 = L_mag * SYS.n_hat_0;

    vec3 S1 = (SYS.bh1.M * SYS.bh1.M) * SYS.bh1.a_star_up;
    vec3 S2 = (SYS.bh2.M * SYS.bh2.M) * SYS.bh2.a_star_up;
    vec3 J_tot = L_0 + S1 + S2;
    float J_mag = length(J_tot);
    SYS.J_dir = J_mag > 0.0 ? J_tot / J_mag : SYS.n_hat_0;
    SYS.chi_eff = dot(SYS.bh1.M * SYS.bh1.a_star_up + SYS.bh2.M * SYS.bh2.a_star_up, SYS.n_hat_0) / SYS.m;

    SYS.v_kick_up = vec3(0.0);
    SYS.MergerCenter = vec3(0.0);
    // Unbound histories never consume a remnant; the numerical plunge overwrites these values.
    SYS.M_fin = SYS.m;
    SYS.Q_fin_star = (SYS.bh1.Q_star * SYS.bh1.M + SYS.bh2.Q_star * SYS.bh2.M) / SYS.m;
    SYS.a_fin_up = (S1 + S2) / (SYS.m * SYS.m);
}

#endif
vec3 ConicPointCenter, ConicPointVelocity;
vec3 ConicSourceCenter, ConicSourceVelocity;

#ifndef __cplusplus
#extension GL_EXT_control_flow_attributes : enable
#define NPGS_PHOTON_FILTER
const float FilterSourceSpan = 0.0;
#include "ConicMotion.glsl"
void ResetPhotonFilter() {}
#endif

Kinematics ComputeKinematics(float time, float distance)
{
    return ConicKinematics(time);
}

Kinematics PostMergerKinematics(float time)
{
    return ConicKinematics(time);
}

float ConicSourceRate = 0.0;
#ifndef __cplusplus
float ConicPointBoundaryRadius;
bool ConicLocalAmplitude = false;
#endif

// |reference + offset| - |reference|，避免远区光行时相消掉局部轨道尺度。
float ConicDistanceDifference(vec3 reference, vec3 offset)
{
    float radius = length(reference);
    if (radius == 0.0) return length(offset);
    vec3 direction = reference / radius;
    vec3 relative = offset / radius;
    return (2.0 * dot(direction, offset) + dot(relative, offset))
        / (length(direction + relative) + 1.0);
}

float ConicCenterTime(vec4 event)
{
#ifdef __cplusplus
    if (ObservationMapped)
        return event.w + ConicDistanceDifference(ObservationOrigin, -ObservationCenter)
            - ConicDistanceDifference(ObservationOrigin, vec3(event) - ObservationOrigin);
#endif
    return event.w - length(vec3(event));
}

float ConicObservationTime(vec4 event)
{
#ifdef __cplusplus
    if (ObservationMapped)
        return event.w + length(ObservationOrigin - ObservationCenter);
#endif
    return event.w;
}

Kinematics ConicRetardedKinematics(vec4 event, int member)
{
    float centerTime = ConicCenterTime(event);
    float centerDistance = length(vec3(event));
    float firstTime = centerTime, secondTime = centerTime;
    bool firstMerged = false, secondMerged = false;
    Kinematics result;
    // One polynomial call site keeps trajectory lookup out of three duplicated live instruction trees.
#ifndef __cplusplus
    [[dont_unroll]]
#endif
    for (int stage = 0; stage < 3; ++stage)
    {
        float time = stage == 0 ? centerTime : (stage == 1 ? firstTime : secondTime);
        if ((stage == 1 && member == 2) || (stage == 2 && member == 1))
        {
            if (stage == 1) firstMerged = time >= SYS.tc;
            else secondMerged = time >= SYS.tc;
            continue;
        }
        Kinematics value = ConicKinematics(time);
        if (stage == 0)
        {
            result = value;
            ConicSourceCenter = ConicPointCenter + ConicPointVelocity * centerDistance;
            ConicSourceVelocity = ConicPointVelocity;
            // Relative speed measures angular motion and rapid radial approach without an orbit-type switch.
            ConicSourceRate = length(value.V1_up - value.V2_up)
                / max(length(value.X1_up - value.X2_up), 1e-12 * SYS.m);
            vec3 first = vec3(event) - value.X1_up;
            vec3 second = vec3(event) - value.X2_up;
            float r1 = length(first), r2 = length(second);
            firstTime -= ConicDistanceDifference(vec3(event), -value.X1_up)
                / (1.0 - dot(first / max(r1, 1e-12 * SYS.m), value.V1_up));
            secondTime -= ConicDistanceDifference(vec3(event), -value.X2_up)
                / (1.0 - dot(second / max(r2, 1e-12 * SYS.m), value.V2_up));
        }
        else if (stage == 1)
        {
            result.X1_up = value.X1_up + value.V1_up * (centerDistance + (centerTime - firstTime));
            result.V1_up = value.V1_up;
            result.a1_up = value.a1_up;
            result.Q1 = value.Q1;
            result.M1 = value.M1;
            result.InteractionMass.x = value.InteractionMass.x;
            firstMerged = value.IsRemnant;
        }
        else
        {
            result.X2_up = value.X2_up + value.V2_up * (centerDistance + (centerTime - secondTime));
            result.V2_up = value.V2_up;
            result.a2_up = value.a2_up;
            result.Q2 = value.Q2;
            result.M2 = value.M2;
            result.InteractionMass.y = value.InteractionMass.y;
            secondMerged = value.IsRemnant;
        }
    }
    if (firstMerged && secondMerged) result = PostMergerKinematics(ConicObservationTime(event));
    result.EarliestSourceTime = min(centerTime, min(firstTime, secondTime));
    result.LatestSourceTime = max(centerTime, max(firstTime, secondTime));
    return result;
}

Kinematics ComputeRetardedKinematics(vec4 X_obs, int member)
{
    if (SYS.bh1.M == 0.0 || SYS.bh2.M == 0.0)
    {
        Kinematics single;
        single.X1_up = vec3(0.0);
        single.X2_up = vec3(0.0);
        single.V1_up = vec3(0.0);
        single.V2_up = vec3(0.0);
        single.M1 = SYS.bh1.M;
        single.M2 = SYS.bh2.M;
        single.a1_up = SYS.bh1.a_star_up * single.M1;
        single.a2_up = SYS.bh2.a_star_up * single.M2;
        single.Q1 = SYS.bh1.Q_star * single.M1;
        single.Q2 = SYS.bh2.Q_star * single.M2;
        single.IsRemnant = false;
        single.InteractionMass.x = single.M1;
        single.InteractionMass.y = single.M2;
        single.EarliestSourceTime = X_obs.w;
        single.LatestSourceTime = X_obs.w;
        return single;
    }

    // 一次推迟时间修正，再按历史速度外推虚拟中心；沿用原作的场拼接。
    float t_obs = X_obs.w;
    vec3 pos_obs = vec3(X_obs);
    float r_center = length(pos_obs);
    float historySpan = 0.0;
#ifdef NPGS_PHOTON_FILTER
    historySpan = FilterSourceSpan;
#endif
    float t_ret_center = ConicCenterTime(X_obs);
    if (t_ret_center - 0.5 * historySpan >= SYS.tc)
    {
        // 中心历史已经合并，两成员的推迟修正相同；仍确认修正后的历史也已合并。
        // 此时原公式是同一条匀速世界线，不再计算三次旋近、相位和进动。
        vec3 center = PostMergerKinematics(t_ret_center).X1_up;
        vec3 offset = pos_obs - center;
        float distance = length(offset);
        vec3 direction = offset / max(distance, 1e-12 * SYS.m);
        float retarded = t_ret_center - ConicDistanceDifference(pos_obs, -center)
            / (1.0 - dot(direction, SYS.v_kick_up));
        if (retarded - 0.5 * historySpan >= SYS.tc)
        {
            Kinematics merged = PostMergerKinematics(ConicObservationTime(X_obs));
            merged.EarliestSourceTime = min(t_ret_center, retarded);
            merged.LatestSourceTime = max(t_ret_center, retarded);
            return merged;
        }
    }
    return ConicRetardedKinematics(X_obs, member);
}

float PhotonNearFieldWeight(vec4 event, Kinematics motion)
{
    // 使用未过滤中心及共动距离；重合后每项的有效质量恢复为遗迹总质量。
    float firstMass = motion.InteractionMass.x;
    float secondMass = motion.InteractionMass.y;

    vec3 firstOffset = vec3(event) - motion.X1_up;
    vec3 secondOffset = vec3(event) - motion.X2_up;
    float firstSpeed2 = dot(motion.V1_up, motion.V1_up);
    float secondSpeed2 = dot(motion.V2_up, motion.V2_up);
    float firstParallel = dot(firstOffset, motion.V1_up);
    float secondParallel = dot(secondOffset, motion.V2_up);
    float firstDistance = sqrt(dot(firstOffset, firstOffset)
        + firstParallel * firstParallel / max(1.0 - firstSpeed2, 1e-12));
    float secondDistance = sqrt(dot(secondOffset, secondOffset)
        + secondParallel * secondParallel / max(1.0 - secondSpeed2, 1e-12));
    float first = firstMass > 0.0 ? smoothstep(5.0, 10.0, firstDistance / firstMass) : 1.0;
    float second = secondMass > 0.0 ? smoothstep(5.0, 10.0, secondDistance / secondMass) : 1.0;
    return min(first, second);
}

float PhotonSourceExtent(Kinematics motion, vec3 center)
{
    return max(length(motion.X1_up - center), length(motion.X2_up - center));
}

float PhotonExteriorWeight(vec4 event, vec3 center, float extent)
{
    float radius = length(vec3(event) - center);
    if (radius >= 2.0 * extent) return 1.0;
    if (radius <= extent) return 0.0;
    // 只有源分布外部才允许收拢；不在两洞之间造出新的强场中心。
    return smoothstep(extent, 2.0 * extent, radius);
}

Kinematics FilterNumericalMotion(vec4 event, Kinematics motion, vec3 center, vec3 velocity)
{
    if (ConicSourceRate == 0.0) return motion;
    float extent = PhotonSourceExtent(motion, center);
    float weight = min(PhotonNearFieldWeight(event, motion), PhotonExteriorWeight(event, center, extent));
    float power = length(vec3(event) - center) * ConicSourceRate / 3.141592653589793;
    power *= power;
    power *= power;
    power *= power;
    float retained = mix(1.0, 1.0 / (1.0 + power), weight);
    motion.X1_up = center + retained * (motion.X1_up - center);
    motion.X2_up = center + retained * (motion.X2_up - center);
    motion.V1_up = velocity + retained * (motion.V1_up - velocity);
    motion.V2_up = velocity + retained * (motion.V2_up - velocity);
    return motion;
}

Kinematics GetRetardedKinematics(vec4 event, int member)
{
    ConicSourceRate = 0.0;
    Kinematics motion = ComputeRetardedKinematics(event, member);
#ifndef __cplusplus
    // Proxy geometry always encloses the unfiltered physical sources.
    float fade = 2.0 * WorldFadeRadiusRs();
    ConicPointBoundaryRadius = 1.5 * max(length(motion.X1_up) + fade * motion.InteractionMass.x,
        length(motion.X2_up) + fade * motion.InteractionMass.y);
    if (ConicLocalAmplitude && BinaryClock.OrbitFilter != 0.0)
        return FilterNumericalMotion(event, motion,
            ConicSourceCenter, ConicSourceVelocity);
#endif
    return motion;
}

Kinematics GetLienardWiechertKinematics(vec4 X_obs)
{
    return GetRetardedKinematics(X_obs, 0);
}

// member=1/2 时仅对应成员的运动学有效；相位和推迟历史范围仍包含两成员。
Kinematics GetLienardWiechertKinematics(vec4 X_obs, int member)
{
    return GetRetardedKinematics(X_obs, member);
}


#undef BINARY_OUT

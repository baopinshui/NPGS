#ifndef NPGS_CONIC_MOTION
#define NPGS_CONIC_MOTION
#include "../Common/ConicData.glsl"

#include "../Common/ConicPolynomial.glsl"

ConicJet EvaluateConic(float time)
{
    float queryTime = time + BinaryClock.MotionTimeOffset;
    if (!(queryTime >= BinaryClock.MotionBegin && queryTime <= BinaryClock.MotionEnd))
    {
#ifdef NPGS_CATALOG_MOTION
        RequestMotionTime(BinaryClock.CatalogJoint, queryTime);
#endif
        // 缺失历史暂用已有状态，相机和其他物体仍正常更新。
        if (isnan(queryTime) || isinf(queryTime))
            return ConicJet(vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));
        queryTime = clamp(queryTime, BinaryClock.MotionBegin, BinaryClock.MotionEnd);
    }
    int stride = int(BinaryClock.OrbitalCoefficients.y);
    bool resident;
    ConicJet result = EvaluateConicWorldline(BinaryClock.ConicRange,
        BinaryClock.WorldlineTimeOffset, ConicScaledTime(queryTime, BinaryClock.WorldlineTimeScale), resident);
#ifdef NPGS_CATALOG_MOTION
    if (!resident) RequestMotionTime(BinaryClock.CatalogJoint, queryTime);
#endif
    result.Velocity *= BinaryClock.WorldlineTimeScale.x;
    result.CenterVelocity *= BinaryClock.WorldlineTimeScale.x;
    if (stride == 5)
    {
        result.Spin1 = SYS.bh1.a_star_up * (SYS.bh1.M * SYS.bh1.M / (SYS.m * SYS.m));
        result.Spin2 = SYS.bh2.a_star_up * (SYS.bh2.M * SYS.bh2.M / (SYS.m * SYS.m));
    }
    return result;
}

float ConicMeanPhase(float time, float unusedSpan)
{
    float u = clamp((time - BinaryClock.ConicRange.z) / (16.0 * SYS.m), 0.0, 1.0);
    return u*u*u*(10.0 + u*(-15.0 + 6.0*u));
}

Kinematics ConicKinematics(float time)
{
    vec3 position, rate, firstSpin, secondSpin;
    if (time >= BinaryClock.MergerTime)
    {
        position = rate = vec3(0.0);
        firstSpin = secondSpin = SYS.M_fin * SYS.a_fin_up;
        ConicPointCenter = SYS.MergerCenter + SYS.v_kick_up * (time - SYS.tc);
        ConicPointVelocity = SYS.v_kick_up;
    }
    else
    {
        ConicJet jet = EvaluateConic(time);
        position = SYS.m * jet.Position;
        rate = SYS.m * jet.Velocity;
        firstSpin = jet.Spin1 * (SYS.m*SYS.m/SYS.bh1.M);
        secondSpin = jet.Spin2 * (SYS.m*SYS.m/SYS.bh2.M);
        ConicPointCenter = SYS.m * jet.Center;
        ConicPointVelocity = SYS.m * jet.CenterVelocity;
    }
    float phase = ConicMeanPhase(time, 0.0);
    Kinematics result;
    result.X1_up = ConicPointCenter + (SYS.bh2.M/SYS.m)*position;
    result.X2_up = ConicPointCenter - (SYS.bh1.M/SYS.m)*position;
    result.V1_up = ConicPointVelocity + (SYS.bh2.M/SYS.m)*rate;
    result.V2_up = ConicPointVelocity - (SYS.bh1.M/SYS.m)*rate;
    result.a1_up = mix(firstSpin, SYS.M_fin*SYS.a_fin_up, phase);
    result.a2_up = mix(secondSpin, SYS.M_fin*SYS.a_fin_up, phase);
    result.M1 = mix(SYS.bh1.M, 0.5*SYS.M_fin, phase);
    result.M2 = mix(SYS.bh2.M, 0.5*SYS.M_fin, phase);
    float charge = SYS.Q_fin_star * SYS.M_fin * 0.7071067811865476;
    result.Q1 = mix(SYS.bh1.Q_star*SYS.bh1.M, charge, phase);
    result.Q2 = mix(SYS.bh2.Q_star*SYS.bh2.M, charge, phase);
    result.alpha = phase;
    result.EarliestSourceTime = result.LatestSourceTime = time;
    return result;
}
#endif

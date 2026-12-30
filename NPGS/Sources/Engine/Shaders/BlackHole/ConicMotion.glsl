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

// 表头后是 CPU 生成的等时长五次曲线，参数以初始总质量为单位。
void ReadRingParameters(float time, inout Kinematics result)
{
    const int IntervalCount = 8; // 与 FBinaryMotion::RingIntervals 一致。
    const int WordsPerInterval = 3 * 6;
    float begin = BinaryClock.ConicRange.z;
    float coordinate = float(IntervalCount) * ((time - begin) / (SYS.tc - begin));
    int index = min(int(coordinate), IntervalCount - 1);
    float u = coordinate - float(index);
    int directory = floatBitsToInt(BinaryClock.ConicRange.x);
    int base = directory + 3 * int(BinaryClock.ConicRange.y) + WordsPerInterval * index;

    // 每阶依次为两个 (a, 度规质量) 和一组 (Q₁, Q₂, 吸收与淡出质量₁, 吸收与淡出质量₂)。
    vec4 first = vec4(0.0);
    vec4 second = vec4(0.0);
    vec4 chargeAndScale = vec4(0.0);
    [[dont_unroll]]
    for (int k = 5; k >= 0; --k)
    {
        first = first * u + ConicData[base + 3 * k];
        second = second * u + ConicData[base + 3 * k + 1];
        chargeAndScale = chargeAndScale * u + ConicData[base + 3 * k + 2];
    }
    result.a1_up = SYS.m * first.xyz;
    result.a2_up = SYS.m * second.xyz;
    result.M1 = SYS.m * first.w;
    result.M2 = SYS.m * second.w;
    result.Q1 = SYS.m * chargeAndScale.x;
    result.Q2 = SYS.m * chargeAndScale.y;
    result.InteractionMass = SYS.m * chargeAndScale.zw;
}

Kinematics ConicKinematics(float time)
{
    Kinematics result;
    result.EarliestSourceTime = result.LatestSourceTime = time;
    if (time >= SYS.tc)
    {
        ConicPointCenter = SYS.MergerCenter + SYS.v_kick_up * (time - SYS.tc);
        ConicPointVelocity = SYS.v_kick_up;
        result.X1_up = result.X2_up = ConicPointCenter;
        result.V1_up = result.V2_up = ConicPointVelocity;
        result.a1_up = result.a2_up = SYS.M_fin * SYS.a_fin_up;
        result.M1 = result.M2 = 0.5 * SYS.M_fin;
        result.Q1 = result.Q2 = SYS.Q_fin_star * SYS.M_fin * 0.7071067811865476;
        result.InteractionMass = vec2(SYS.M_fin);
        result.IsRemnant = true;
        return result;
    }

    ConicJet jet = EvaluateConic(time);
    ConicPointCenter = SYS.m * jet.Center;
    ConicPointVelocity = SYS.m * jet.CenterVelocity;
    result.X1_up = ConicPointCenter + SYS.bh2.M * jet.Position;
    result.X2_up = ConicPointCenter - SYS.bh1.M * jet.Position;
    result.V1_up = ConicPointVelocity + (SYS.bh2.M / SYS.m) * jet.Velocity;
    result.V2_up = ConicPointVelocity - (SYS.bh1.M / SYS.m) * jet.Velocity;
    result.IsRemnant = false;
    if (time > BinaryClock.ConicRange.z && BinaryClock.ConicRange.y > 0.0)
    {
        ReadRingParameters(time, result);
    }
    else
    {
        result.a1_up = jet.Spin1 * (SYS.m * SYS.m / SYS.bh1.M);
        result.a2_up = jet.Spin2 * (SYS.m * SYS.m / SYS.bh2.M);
        result.M1 = SYS.bh1.M;
        result.M2 = SYS.bh2.M;
        result.Q1 = SYS.bh1.Q_star * SYS.bh1.M;
        result.Q2 = SYS.bh2.Q_star * SYS.bh2.M;
        result.InteractionMass = vec2(result.M1, result.M2);
    }
    return result;
}
#endif

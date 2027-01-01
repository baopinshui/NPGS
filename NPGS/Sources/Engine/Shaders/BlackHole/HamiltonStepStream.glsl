#extension GL_EXT_control_flow_attributes : enable
// 按调用方指定的几何函数实例化；RK4 和上一步反馈只维护这一份实现。
bool StepGeodesicAdaptive(inout RayState state, inout RayState k1, inout BinaryGeometry geometry,
                          inout float nextStep, float tolerance)
{
#if defined(NPGS_LOCAL_KIND) && NPGS_LOCAL_KIND != 2
    // 单洞没有合并窗口；轨道单洞也不能读取未初始化的双洞系统。
    float feedback = 1.0;
#else
    float feedback = BinaryFeedbackWeight(geometry.Motion);
#endif
    float step = SelectStep(state, k1, geometry, nextStep, feedback);
#ifdef NPGS_PHOTON_FILTER
    // 步幅确定后，按光子滤波范围更新起点运动学。
    if (
#ifdef NPGS_BINARY_REFERENCE_CLOCK
        BinaryClock.OrbitFilter == 0.0 &&
#endif
        SetPhotonFilterSpan(step * k1.X))
    {
        BinaryGeometry filteredGeometry;
        ComputeGeometry(state.X, filteredGeometry);
        if (!SamePhotonMotion(geometry.Motion, filteredGeometry.Motion))
        {
            geometry = filteredGeometry;
            if (!CorrectNullMomentum(state.P, geometry)) return false;
            k1 = GetDerivatives(state.P, geometry);
        }
    }
#endif
    float distance = RingDistance(geometry);
    float positionScale2 = max(distance * distance, 1e-20);
    float momentumScale2 = max(dot(state.P, state.P), 1e-20);
    RayState total = k1;
    RayState previous = k1;
    RayState endpoint;
    [[dont_unroll]] for (int stageIndex = 0; stageIndex < 3; ++stageIndex)
    {
        float offset = stageIndex < 2 ? 0.5 * step : step;
        RayState stage;
        stage.X = state.X + offset * previous.X;
        stage.P = state.P + offset * previous.P;
        RayState derivative = ComputeBinaryStageDerivative(stage.X, stage.P);
        previous = derivative;
        total.X += stageIndex == 2 ? derivative.X : 2.0 * derivative.X;
        total.P += stageIndex == 2 ? derivative.P : 2.0 * derivative.P;
    }
    state.X += (step / 6.0) * total.X;
    state.P += (step / 6.0) * total.P;
    // Full geometry is needed only after the stage loop; it is not a loop-carried state.
    ComputeGeometry(state.X, geometry);
    if (!CorrectNullMomentum(state.P, geometry)) return false;
    endpoint = GetDerivatives(state.P, geometry);
    RayState k4 = previous;

    // 与单洞相同的 RK4/三阶嵌入估计；本步接受，仅预测下一步，不拒步或重积分。
    vec4 errorX = (step / 6.0) * (k4.X - endpoint.X);
    vec4 errorP = (step / 6.0) * (k4.P - endpoint.P);
    float error = sqrt(max(dot(errorX, errorX) / positionScale2, dot(errorP, errorP) / momentumScale2));
    float factor = clamp(0.9 * sqrt(sqrt(tolerance / max(error, 1e-20))), 0.2, 2.0);
    nextStep = abs(step) * factor * clamp(RingDistance(geometry) / max(distance, 1e-10), 0.25, 1.0);
    k1 = endpoint;
    return true;
}

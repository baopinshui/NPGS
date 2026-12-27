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
    // 双洞始终按同一规则平均外围淡出，不能在当前帧合并时切换历史光线的积分规则。
    bool averageFade = false;
#if defined(NPGS_WORLD_TRANSPORT) && !defined(NPGS_LOCAL_KIND) \
    && (!defined(NPGS_WORLD_LOCAL_KIND) || NPGS_WORLD_LOCAL_KIND == 2)
    averageFade = !TransportStationary;
#endif
    float step = SelectStep(state, k1, geometry, nextStep, feedback);
    vec2 predictedFade = geometry.AppliedFade;
    if (averageFade)
    {
        vec2 localFade = GeometryFade(geometry);
        averageFade = min(localFade.x, localFade.y) > 0.0 && min(localFade.x, localFade.y) < 1.0;
        if (averageFade)
        {
            predictedFade = PredictedMeanGeometryFade(geometry, k1.X, step);
            averageFade = min(predictedFade.x, predictedFade.y) > 0.0;
        }
    }
#ifdef NPGS_PHOTON_FILTER
    // 先固定步幅再准备起点场；淡出段采用预测平均值，不试步或修改本步长度。
    if (
#ifdef NPGS_BINARY_REFERENCE_CLOCK
        BinaryClock.OrbitFilter == 0.0 &&
#endif
        SetPhotonFilterSpan(step * k1.X))
    {
        BinaryGeometry filteredGeometry;
        ComputeGeometry(state.X, averageFade ? predictedFade : geometry.AppliedFade, filteredGeometry);
        if (!SamePhotonMotion(geometry.Motion, filteredGeometry.Motion)
            || (averageFade && geometry.AppliedFade != filteredGeometry.AppliedFade))
        {
            geometry = filteredGeometry;
            if (!CorrectNullMomentum(state.P, geometry)) return false;
            k1 = GetDerivatives(state.P, geometry);
        }
    }
#endif
#ifdef NPGS_BINARY_REFERENCE_CLOCK
    // Instantaneous source motion still uses the existing mean outer fade for this step.
    if (averageFade)
    {
        if (min(geometry.AppliedFade.x, geometry.AppliedFade.y) > 0.0)
        {
            RefreshGeometryFade(predictedFade, geometry);
        }
        else
        {
            // 零淡出项未构造力梯度，进入有效范围时必须重建，不能除以旧零系数。
            Kinematics motion = geometry.Motion;
            ComputeMotionGeometry(state.X, motion, predictedFade, geometry);
        }
        if (!CorrectNullMomentum(state.P, geometry)) return false;
        k1 = GetDerivatives(state.P, geometry);
    }
#endif
    float distance = RingDistance(geometry);
    float positionScale2 = max(distance * distance, 1e-20);
    float momentumScale2 = max(dot(state.P, state.P), 1e-20);
    vec2 fade = averageFade ? geometry.AppliedFade : GeometryFade(geometry);
    BinaryGeometry stageGeometry;

    RayState stage;
    stage.X = state.X + 0.5 * step * k1.X;
    stage.P = state.P + 0.5 * step * k1.P;
    ComputeGeometry(stage.X, fade, stageGeometry);
    RayState k2 = GetDerivatives(stage.P, stageGeometry);

    stage.X = state.X + 0.5 * step * k2.X;
    stage.P = state.P + 0.5 * step * k2.P;
    ComputeGeometry(stage.X, fade, stageGeometry);
    RayState k3 = GetDerivatives(stage.P, stageGeometry);

    stage.X = state.X + step * k3.X;
    stage.P = state.P + step * k3.P;
    ComputeGeometry(stage.X, fade, stageGeometry);
    RayState k4 = GetDerivatives(stage.P, stageGeometry);

    state.X += (step / 6.0) * (k1.X + 2.0 * k2.X + 2.0 * k3.X + k4.X);
    state.P += (step / 6.0) * (k1.P + 2.0 * k2.P + 2.0 * k3.P + k4.P);
    ComputeGeometry(state.X, fade, geometry);
    // 嵌入误差比较同一个冻结场；随后用端点实际淡出恢复零约束。
    RayState rawEndpoint;
    if (averageFade)
    {
        rawEndpoint = GetDerivatives(state.P, geometry);
        RefreshGeometryFade(GeometryFade(geometry), geometry);
    }
    if (!CorrectNullMomentum(state.P, geometry))
    {
        return false;
    }
    RayState endpoint = GetDerivatives(state.P, geometry);

    // 与单洞相同的 RK4/三阶嵌入估计；本步接受，仅预测下一步，不拒步或重积分。
    vec4 errorX = (step / 6.0) * (k4.X - (averageFade ? rawEndpoint.X : endpoint.X));
    vec4 errorP = (step / 6.0) * (k4.P - (averageFade ? rawEndpoint.P : endpoint.P));
    float error = sqrt(max(dot(errorX, errorX) / positionScale2, dot(errorP, errorP) / momentumScale2));
    float factor = clamp(0.9 * sqrt(sqrt(tolerance / max(error, 1e-20))), 0.2, 2.0);
    nextStep = abs(step) * factor * clamp(RingDistance(geometry) / max(distance, 1e-10), 0.25, 1.0);
    k1 = endpoint;
    return true;
}

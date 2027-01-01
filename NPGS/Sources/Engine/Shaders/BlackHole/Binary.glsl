int BinaryStepCount; // 仅供独立演示诊断；不进入跨域光线缓存。

bool BinaryCaptured(BinaryGeometry geometry)
{
    Kinematics motion = geometry.Motion;
    float firstMass = motion.InteractionMass.x;
    float secondMass = motion.InteractionMass.y;
    float firstDiscriminant = firstMass * firstMass - geometry.First.a2 - motion.Q1 * motion.Q1;
    float secondDiscriminant = secondMass * secondMass - geometry.Second.a2 - motion.Q2 * motion.Q2;
    float firstRadius = firstMass + sqrt(max(0.0, firstDiscriminant));
    float secondRadius = secondMass + sqrt(max(0.0, secondDiscriminant));
    return (motion.M1 > 0.0 && firstDiscriminant >= 0.0 && geometry.First.r < firstRadius)
        || (motion.M2 > 0.0 && secondDiscriminant >= 0.0 && geometry.Second.r < secondRadius);
}

// 用 k^t 区分光锥两支要求 D = -det(g^μν) > 0 且 g^tt < 0。带电时 f 可以为负。
bool BinaryTimeSliceValid(BinaryGeometry geometry)
{
    if (HasRadialScale(geometry))
    {
        mat4 metric = BinaryInverseMetric(geometry);
        return metric[3][3] < 0.0 && determinant(metric) < 0.0;
    }
    float t1 = geometry.First.FieldVector.w;
    float t2 = geometry.Second.FieldVector.w;
    float inverseTT = -1.0 - geometry.First.f * t1 * t1 - geometry.Second.f * t2 * t2;
    float determinant = GetBinaryMetricFactors(geometry).Determinant;
    return inverseTT < 0.0 && determinant > 0.0;
}

// 同一惯性图内的双洞光线与平直段缓存；协变/逆变分量不混用。
struct BinaryRayState
{
    vec4 Event;
    vec4 Momentum;
    vec4 Covector;
    vec4 FlatOrigin;
    vec4 FlatMomentum;
    bool FlatValid;
    int End;
};

// 联合双洞唯一传播循环；入口按调用者已有的动量分量选择，避免往返升降指标。
// 运动学和边界查询由物体适配层提供。
void TraceBinaryBlackHole(inout BinaryRayState ray, bool covariantInput, int maxSteps)
{
#ifdef NPGS_PHOTON_FILTER
    ResetPhotonFilter();
#endif
    RayState state;
    state.X = ray.Event;
    BinaryGeometry geometry;
    ComputeBinaryGeometry(state.X, geometry);
    SYS.m = geometry.Motion.M1 + geometry.Motion.M2;
    if (geometry.First.f != 0.0 || geometry.Second.f != 0.0)
    {
        ray.FlatValid = false;
    }
    state.P = covariantInput ? ray.Covector : LowerIndexBinary(ray.Momentum, geometry);
    RayState derivative = GetDerivatives(state.P, geometry);
    // 入口无法定向时，不预设光线属于哪一支。
    float entrySign = BinaryTimeSliceValid(geometry) ? sign(derivative.X.w) : 0.0;
    float nextStep = InitialStep(derivative, geometry);
    float tolerance = StepTolerance();
    BlackHoleBoundary previousBoundary = BinaryBoundary(state.X, geometry.Motion);
    float previousClearance = length(previousBoundary.Offset) - previousBoundary.Radius;
    ray.End = BH_EXHAUSTED;

    vec4 exitPreviousEvent;
    float exitFraction = 1.0;
    float exitClearance = 0.0;
    bool setExitFlatOrigin = false;
    BinaryStepCount = 0;
    for (int index = 0; index < maxSteps; ++index)
    {
        if (BinaryCaptured(geometry))
        {
            ray.End = BH_CAPTURED;
            break;
        }

        // 允许异常区内折返。仅切向量反向时复核当前号差。
        if (entrySign * derivative.X.w < 0.0 && BinaryTimeSliceValid(geometry))
        {
            ray.End = BH_TIME_REVERSED;
            break;
        }

        vec4 previousEvent = state.X;
#ifdef NPGS_WORLD_RAY
        vec3 previousDirection = derivative.X.xyz;
#endif
        if (!StepBinaryGeodesicAdaptive(state, derivative, geometry, nextStep, tolerance))
        {
            ray.End = BH_INVALID_NULL;
            break;
        }
        if (!IsFinite(state.X) || !IsFinite(state.P))
        {
            ray.End = BH_FAILED;
            break;
        }
        ++BinaryStepCount;
        vec4 localMomentum = derivative.X;
        BlackHoleBoundary boundary = BinaryBoundary(state.X, geometry.Motion);
        float clearance = length(boundary.Offset) - boundary.Radius;
        if (clearance >= 0.0 && clearance > previousClearance)
        {
            // 平直外壳中按两端已有运动学插值球心/半径，一次解析求出离开根。
            float fraction = BlackHoleBoundaryFraction(previousBoundary, boundary);
            // 出界后的动量已在平直外壳中，沿用末端值。
            localMomentum = ray.FlatValid ? ray.FlatMomentum : LocalFlatMomentum(state.P, geometry);
            // 一步跨入平直外壳时，交点动量不会再经过循环入口。
            if (entrySign * localMomentum.w < 0.0)
            {
                ray.End = BH_TIME_REVERSED;
                break;
            }
            exitPreviousEvent = previousEvent;
            exitFraction = fraction;
            exitClearance = clearance;
            state.P = FlatLower(localMomentum);
#ifdef NPGS_WORLD_RAY
            WorldAccumulateTurn(previousDirection, localMomentum.xyz);
#endif
            geometry.First.f = 0.0;
            geometry.Second.f = 0.0;
            geometry.First.RadialFactor = 0.0;
            geometry.Second.RadialFactor = 0.0;
            if (!ray.FlatValid)
            {
                setExitFlatOrigin = true;
                ray.FlatMomentum = localMomentum;
                ray.FlatValid = true;
            }
            ray.End = BH_EXITED;
            break;
        }

        bool currentFlat = geometry.First.Fade == 0.0 && geometry.Second.Fade == 0.0;
        if (!currentFlat)
        {
            ray.FlatValid = false;
        }
        else
        {
            // 两项均已退为平直，记录直线段的起点和动量。
            localMomentum = ray.FlatValid ? ray.FlatMomentum : LocalFlatMomentum(state.P, geometry);
            state.P = FlatLower(localMomentum);
            derivative.X = localMomentum;
            derivative.P = vec4(0.0);
            geometry.First.f = 0.0;
            geometry.Second.f = 0.0;
            geometry.First.RadialFactor = 0.0;
            geometry.Second.RadialFactor = 0.0;
            geometry.LowerFirst = 0.0;
            geometry.LowerSecond = 0.0;
            geometry.LowerCross = 0.0;
            if (!ray.FlatValid)
            {
                ray.FlatOrigin = state.X;
                ray.FlatMomentum = localMomentum;
                ray.FlatValid = true;
            }
        }
#ifdef NPGS_WORLD_RAY
        // 累计切向方向的转角；直线穿球为零，不混入绕质心的位置扫角。
        WorldAccumulateTurn(previousDirection, localMomentum.xyz);
#endif
        previousBoundary = boundary;
        previousClearance = clearance;
    }
    // 出口读出在循环后完成，不把边界插值写回循环中的积分状态。
    ray.Event = ray.End == BH_EXITED ? mix(exitPreviousEvent, state.X, exitFraction) : state.X;
#ifdef NPGS_WORLD_TRANSPORT
    if (ray.End == BH_EXITED)
    {
        ray.Event = RefineConicExitEvent(exitPreviousEvent, state.X, previousClearance, exitClearance);
    }
#endif
    if (setExitFlatOrigin)
    {
        ray.FlatOrigin = ray.Event;
    }
    ray.Covector = state.P;
    ray.Momentum = RaiseIndexBinary(state.P, geometry);
#ifdef NPGS_PHOTON_FILTER
    ResetPhotonFilter();
#endif
}

// 独立演示持有协变动量；出口仍使用三种黑洞共用的参数式接口。
BlackHoleResult TraceBinaryBlackHole(BlackHoleRay ray, int maxSteps)
{
    BinaryRayState localRay = BinaryRayState(ray.Event, vec4(0.0), ray.Covector,
        ray.Event, vec4(0.0), false, BH_EXHAUSTED);
    TraceBinaryBlackHole(localRay, true, maxSteps);
    BlackHoleResult result = MakeBlackHoleResult(ray, localRay.End);
    result.Event = localRay.Event;
    result.Covector = localRay.Covector;
    result.EnergySign = -localRay.Covector.w * ray.Observation.Energy < 0.0 ? -1 : 1;
    return result;
}

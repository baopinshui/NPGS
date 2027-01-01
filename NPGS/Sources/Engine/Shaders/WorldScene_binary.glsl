// 世界双洞适配：质心惯性图、数值世界线与整体过渡球。
void ComputeBinaryGeometry(vec4 position, out BinaryGeometry geometry)
{
    ConicLocalAmplitude = true;
    Kinematics motion = GetBinaryLocalKinematics(position);
    ConicLocalAmplitude = false;
    ComputeMotionGeometry(position, motion, geometry);
}

// 中间RK节点一次只保留一个场，和端点共用同一度规及解析导数。
RayState ComputeBinaryStageDerivative(vec4 position, vec4 momentum)
{
    ConicLocalAmplitude = true;
    Kinematics motion = GetBinaryLocalKinematics(position);
    ConicLocalAmplitude = false;
    RayState result;
    result.X = FlatLower(momentum);
    result.P = vec4(0.0);
    bool same = motion.M1 == motion.M2 && motion.Q1 == motion.Q2
        && motion.a1_up == motion.a2_up && motion.X1_up == motion.X2_up
        && motion.V1_up == motion.V2_up && motion.InteractionMass.x == motion.InteractionMass.y;
    RayState term;
    [[dont_unroll]] for (int member = 0; member < 2; ++member)
    {
        if (member == 0 || !same)
        {
            KerrData data;
            ComputeKerr(member == 0 ? motion.M1 : motion.M2,
                member == 0 ? motion.a1_up : motion.a2_up,
                member == 0 ? motion.FirstChargeSquared : motion.Q2 * motion.Q2,
                member == 0 ? motion.X1_up : motion.X2_up,
                member == 0 ? motion.V1_up : motion.V2_up, position.xyz,
                member == 0 ? motion.InteractionMass.x : motion.InteractionMass.y, data);
            term = KerrDerivative(momentum, data);
        }
        result.X += term.X;
        result.P += term.P;
    }
    return result;
}

#define ComputeGeometry ComputeBinaryGeometry
#define StepGeodesicAdaptive StepBinaryGeodesicAdaptive
#define CorrectNullMomentum CorrectBinaryNullMomentum
#if defined(NPGS_WORLD_LOCAL_KIND) && NPGS_WORLD_LOCAL_KIND == 2
#include "BlackHole/HamiltonStepStream.glsl"
#else
#include "BlackHole/HamiltonStep.glsl"
#endif
#undef CorrectNullMomentum
#undef StepGeodesicAdaptive
#undef ComputeGeometry

BlackHoleBoundary BinaryBoundary(vec4 event, Kinematics motion)
{
    return BlackHoleBoundary(event.xyz, ConicPointBoundaryRadius);
}

// The propagation loop already brackets an outward crossing. Keep every root query inside it.
vec4 RefineConicExitEvent(vec4 first, vec4 last, float firstValue, float lastValue)
{
    ResetPhotonFilter();
    float lower = 0.0, upper = 1.0;
    float lowerValue = firstValue, upperValue = lastValue;
    vec4 point = last;
    int previousSide = 0;
    for (int iteration = 0; iteration < 16; ++iteration)
    {
        float fraction = lowerValue / (lowerValue - upperValue);
        float parameter = mix(lower, upper, fraction);
        point = mix(first, last, parameter);
        BlackHoleBoundary boundary = BinaryBoundary(point, GetBinaryLocalKinematics(point));
        float value = length(boundary.Offset) - boundary.Radius;
        if (abs(value) <= 1e-4 * SYS.m) break;
        if (value < 0.0)
        {
            lower = parameter;
            lowerValue = value;
            if (previousSide == -1) upperValue *= 0.5;
            previousSide = -1;
        }
        else
        {
            upper = parameter;
            upperValue = value;
            if (previousSide == 1) lowerValue *= 0.5;
            previousSide = 1;
        }
    }
    return point;
}

// Refine the boundary on the outgoing flat ray, without changing its direction or optical history.
vec4 RefineBinaryExitEvent(vec4 event, vec4 momentum)
{
    ResetPhotonFilter();
    vec4 tangent = -momentum / momentum.w;
    BlackHoleBoundary boundary = BinaryBoundary(event, GetBinaryLocalKinematics(event));
    float previousValue = length(boundary.Offset) - boundary.Radius;
    vec2 roots;
    if (!BlackHoleBoundaryRoots(boundary, BlackHoleBoundary(tangent.xyz, 0.0), roots)) return event;
    float previous = 0.0, distance = roots.y;
    for (int iteration = 0; iteration < 4; ++iteration)
    {
        vec4 point = event + distance * tangent;
        boundary = BinaryBoundary(point, GetBinaryLocalKinematics(point));
        float value = length(boundary.Offset) - boundary.Radius;
        float difference = value - previousValue;
        if (difference == 0.0) break;
        float next = distance - value * ((distance - previous) / difference);
        previous = distance;
        previousValue = value;
        distance = next;
    }
    return event + distance * tangent;
}

#include "BlackHole/Binary.glsl"

void TraceWorldBinaryBlackHole(inout WorldRay ray)
{
    BinaryRayState localRay = BinaryRayState(ray.Event, ray.Momentum, vec4(0.0),
        ray.FlatLine.Origin, ray.FlatLine.Momentum, ray.FlatLine.Valid, BH_EXHAUSTED);
    WorldPathTurn = vec4(0.0);
    TraceBinaryBlackHole(localRay, false, Scene.MaxSteps);
    ray.PathTurn += vec4(mat3(TransportToWorld) * WorldPathTurn.xyz, WorldPathTurn.w);
    ray.Event = localRay.Event;
    ray.Momentum = localRay.Momentum;
    ray.Status = localRay.End;
    if (localRay.End == BH_CAPTURED || localRay.End == BH_TIME_REVERSED)
    {
        ray.Transmittance = vec3(0.0);
    }
    ray.FlatLine.Origin = localRay.FlatOrigin;
    ray.FlatLine.Momentum = localRay.FlatMomentum;
    ray.FlatLine.Valid = localRay.FlatValid;
}

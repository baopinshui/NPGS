// 世界双洞适配：质心惯性图、数值世界线与整体过渡球。
void ComputeBinaryGeometry(vec4 position, vec2 fade, out BinaryGeometry geometry)
{
    ConicLocalAmplitude = true;
    Kinematics motion = GetBinaryLocalKinematics(position);
    ConicLocalAmplitude = false;
    ComputeMotionGeometry(position, motion, fade, true, geometry);
}

// Contract the Kerr null-vector gradient before constructing any spatial derivative matrix.
// The rest-frame momentum and the spatial boost share the same symmetric Jacobian.
RayState KerrHamiltonianTerm(float mass, vec3 spin, float charge, vec3 center, vec3 velocity,
                             vec3 position, vec4 momentum, float fade)
{
    RayState term;
    term.X = term.P = vec4(0.0);
    if (mass == 0.0 || fade == 0.0) return term;
    float gamma = inversesqrt(1.0 - dot(velocity, velocity));
    float boost = gamma * gamma / (gamma + 1.0);
    vec3 offset = position - center;
    vec3 x = offset + boost * velocity * dot(velocity, offset);
    float a2 = dot(spin, spin), axial = dot(spin, x);
    float x2 = dot(x, x), halfB = 0.5 * (x2 - a2);
    float root = sqrt(halfB * halfB + axial * axial);
    float r2 = halfB >= 0.0 ? halfB + root : axial * axial / max(root - halfB, 1e-30);
    float r = sqrt(max(r2, 1e-24 * mass * mass));
    r2 = r * r;
    float inverseSigma = 1.0 / (r2 + axial * axial / r2);
    float inverseD = 1.0 / (r2 + a2);
    vec3 localNull = (r * x + cross(spin, x) + spin * (axial / r)) * inverseD;
    float vn = dot(velocity, localNull);
    vec4 nullVector = vec4(localNull + (boost * vn + gamma) * velocity, gamma * (1.0 + vn));
    float contraction = dot(nullVector, momentum);
    float f = (2.0 * mass * r - charge * charge) * inverseSigma * fade;
    vec3 gradR = (r2 * x + axial * spin) * (inverseSigma / r);
    vec3 gradSigma = 2.0 * ((x2 - a2) * x + 2.0 * axial * spin) * inverseSigma;
    vec3 gradF = (2.0 * mass * fade * gradR - f * gradSigma) * inverseSigma;
    vec3 q = momentum.xyz + (boost * dot(velocity, momentum.xyz) + gamma * momentum.w) * velocity;
    float qa = dot(q, spin), ql = dot(q, localNull);
    vec3 gradContraction = (r * q + cross(q, spin) + (qa / r) * spin
        + (dot(q, x) - qa * axial / r2 - 2.0 * r * ql) * gradR) * inverseD;
    vec3 force = 0.5 * contraction * contraction * gradF + f * contraction * gradContraction;
    force += boost * velocity * dot(velocity, force);
    term.X = -f * contraction * nullVector;
    term.P = vec4(force, -dot(velocity, force));
    return term;
}

RayState ComputeBinaryStageDerivative(vec4 position, vec4 momentum, vec2 fade)
{
    ConicLocalAmplitude = true;
    Kinematics motion = GetBinaryLocalKinematics(position);
    ConicLocalAmplitude = false;
    RayState result;
    result.X = FlatLower(momentum);
    result.P = vec4(0.0);
    bool same = motion.M1 == motion.M2 && motion.Q1 == motion.Q2
        && motion.a1_up == motion.a2_up && motion.X1_up == motion.X2_up
        && motion.V1_up == motion.V2_up && fade.x == fade.y;
    RayState term;
    [[dont_unroll]] for (int member = 0; member < 2; ++member)
    {
        if (member == 0 || !same)
            term = KerrHamiltonianTerm(member == 0 ? motion.M1 : motion.M2,
                member == 0 ? motion.a1_up : motion.a2_up,
                member == 0 ? motion.Q1 : motion.Q2,
                member == 0 ? motion.X1_up : motion.X2_up,
                member == 0 ? motion.V1_up : motion.V2_up, position.xyz, momentum,
                member == 0 ? fade.x : fade.y);
        result.X += term.X;
        result.P += term.P;
    }
    return result;
}

#define ComputeGeometry ComputeBinaryGeometry
#define StepGeodesicAdaptive StepBinaryGeodesicAdaptive
#define CorrectNullMomentum CorrectBinaryNullMomentum
#define GeometryFade BinaryGeometryFade
#if defined(NPGS_WORLD_LOCAL_KIND) && NPGS_WORLD_LOCAL_KIND == 2
#include "BlackHole/HamiltonStepStream.glsl"
#else
#include "BlackHole/HamiltonStep.glsl"
#endif
#undef GeometryFade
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

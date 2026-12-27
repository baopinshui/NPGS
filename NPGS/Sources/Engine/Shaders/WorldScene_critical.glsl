#include "Common/WorldCriticalFrame.h"

// 以能量归一化的 Lz、Carter 常数构造径向势；临界光子轨道满足其局部极小值为零。
vec2 CriticalRadialMinimum(vec3 x, vec4 p, float r, float a, float chargeSquared)
{
    float energy = -p.w;
    if (energy == 0.0) return vec2(0.0, 0.0);
    vec3 momentum = p.xyz / energy;
    float angular = x.z * momentum.x - x.x * momentum.z;
    float rho = length(x.xz);
    float cosTheta = x.y / r;
    float sinTheta = rho / sqrt(r * r + a * a);
    float carter;
    if (rho > 1e-8 * r)
    {
        float polar = cosTheta / sinTheta * dot(x.xz, momentum.xz) - r * sinTheta * momentum.y;
        carter = polar * polar + cosTheta * cosTheta * (angular * angular / (sinTheta * sinTheta) - a * a);
    }
    else carter = (r * r + a * a) * dot(momentum.xz, momentum.xz) - a * a;
    float k = carter + (angular - a) * (angular - a);
    float coefficient = a * a - carter - angular * angular;
    if (coefficient >= 0.0) return vec2(1000.0, 0.0);
    float scale = sqrt(-coefficient / 6.0);
    float argument = -k / (8.0 * scale * scale * scale);
    if (argument < -1.0 || argument > 1.0) return vec2(1000.0, 0.0);
    float minimum = 2.0 * scale * cos(acos(argument) / 3.0);
    float r2 = minimum * minimum;
    float potential = (r2 + coefficient) * r2 + k * minimum - a * a * carter - chargeSquared * k;
    return vec2(potential / (r2 * r2), minimum);
}

// Every primary ray starts at the same event with its own four-momentum.
WorldCriticalFrame WorldPrepareCriticalFrame(WorldRay incoming, int domain)
{
    TransportDomain = domain;
    SetWorldMaterial(domain);
    SetWorldBlackHoleChart(domain, incoming.Event, incoming.EventLow);
    WorldCriticalFrame frame;
    frame.ToLocal = TransportToLocal;
    vec4 local = TransportToLocal * WorldDifference(incoming.Event, incoming.EventLow,
        TransportReference, TransportReferenceLow);
    Kinematics motion = GetStationaryLocalKinematics(local);
    BinaryGeometry geometry;
    ComputeMotionGeometry(local, motion, vec2(1.0), true, geometry);
    ComputeMotionGeometry(local, motion, GeometryFade(geometry), true, geometry);
    frame.FirstNull = geometry.First.NullVector;
    frame.SecondNull = geometry.Second.NullVector;
    frame.LowerCoefficients = vec3(geometry.LowerFirst, geometry.LowerCross, geometry.LowerSecond);
    bool first = motion.M1 > 0.0;
    vec3 spin = first ? motion.a1_up : motion.a2_up;
    frame.ToAxes = transpose(SingleRayOrientation(spin));
    frame.Velocity = first ? motion.V1_up : motion.V2_up;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec4 offset = WorldBoost(vec4(local.xyz - center, 0.0), frame.Velocity);
    frame.Position = (frame.ToAxes * offset.xyz) / (2.0 * (first ? motion.M1 : motion.M2));
    if (WorldSingleCamera(domain)) frame.Position = Scene.CameraSinglePosition;
    float unit = 2.0 * (motion.M1 + motion.M2);
    frame.Spin = (WorldSingleCamera(domain) ? (frame.ToAxes * spin).y : length(spin)) / unit;
    frame.ChargeSquared = WorldSingleChargeSquared(motion) / (unit * unit);
    frame.Radius = KerrSchildRadius(frame.Position, frame.Spin, float(incoming.SpaceSide));
    if (length(frame.Position) > 100.0 || frame.Spin * frame.Spin + frame.ChargeSquared > 0.25)
        frame.Radius = -1.0;
    return frame;
}

vec2 WorldCriticalAtMomentum(WorldCriticalFrame frame, vec4 momentum)
{
    if (frame.Radius < 0.5) return vec2(1000.0, 0.0);
    if (WorldSingleCamera(Scene.CameraDomain))
    {
        vec4 local = frame.ToLocal * momentum;
        local.xyz = frame.ToAxes * local.xyz;
        return CriticalRadialMinimum(frame.Position, WorldSingleCameraCovector(local),
            frame.Radius, frame.Spin, frame.ChargeSquared);
    }
    // The original lowering order preserves g_tt near the stationary limit.
    BinaryGeometry geometry;
    geometry.First.NullVector = frame.FirstNull;
    geometry.Second.NullVector = frame.SecondNull;
    geometry.LowerFirst = frame.LowerCoefficients.x;
    geometry.LowerCross = frame.LowerCoefficients.y;
    geometry.LowerSecond = frame.LowerCoefficients.z;
    vec4 p = LowerIndexBinary(frame.ToLocal * momentum, geometry);
    p = TransportRestCovector(p, frame.Velocity);
    p.xyz = frame.ToAxes * p.xyz;
    return CriticalRadialMinimum(frame.Position, p, frame.Radius, frame.Spin, frame.ChargeSquared);
}

vec2 WorldCriticalMinimum(WorldRay incoming, int domain)
{
    if (domain <= 0) return vec2(1000.0, 0.0);
    return WorldCriticalAtMomentum(WorldPrepareCriticalFrame(incoming, domain), incoming.Momentum);
}

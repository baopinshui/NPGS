// 世界单洞适配层：入口固定共动图，共用独立单洞的完整传播核心。
#include "WorldScene_lens.glsl"

struct SingleRayPoint
{
    vec4 X;
    vec4 P;
};


float SingleMaterialPixelStride = 1.0;

mat3 SingleRayOrientation(vec3 spin)
{
    vec3 up = length(spin) > 0.0 ? normalize(spin) : SingleSurfaceAxis;
    // The ordinary single-hole disk keeps its directed axis when the signed Kerr spin reverses.
    // Orbiting binary members retain their continuously evolving spin-aligned material frame.
    if (WorldReadDomain(TransportDomain).Motion != WorldBinaryMemberMotion
        && dot(up, SingleSurfaceAxis) < 0.0) up = -up;
    vec3 reference = abs(up.x) < 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0);
    vec3 right = normalize(reference - dot(reference, up) * up);
    return mat3(right, up, cross(right, up));
}

SingleRayPoint SingleRaySample(RayState state, Kinematics motion)
{
    bool first = motion.M1 > 0.0;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    vec3 spin = first ? motion.a1_up : motion.a2_up;
    float radius = 2.0 * (first ? motion.M1 : motion.M2);
    mat3 rotation = transpose(SingleRayOrientation(spin));
    vec4 offset = WorldBoost(vec4(state.X.xyz - center, 0.0), velocity);
    vec4 momentum = TransportRestCovector(state.P, velocity);
    // KN 的平移对称性允许保留入口相对时间，绝对动画相位单独传给材质。
    float time = state.X.w * sqrt(1.0 - dot(velocity, velocity));
    SingleRayPoint point;
    point.X = vec4(rotation * offset.xyz, time + offset.w) / radius;
    point.P = vec4(rotation * momentum.xyz, momentum.w);
    return point;
}

// 域内入射时先将坐标切线的径向分量换成ds，再按单洞核心的KS标架降指标。
// 径向轴和主方向在同一惯性系中，n·n=Σ/(r²+a²)。
vec4 SingleFrameCovector(vec4 momentum, KerrData data)
{
    vec4 field = data.FieldVector;
    if (data.RadialFactor != 0.0)
    {
        vec4 n = data.RadialVector;
        float projection = dot(FlatLower(n), momentum) / dot(FlatLower(n), n);
        momentum += (1.0 / data.InverseScale - 1.0) * projection * n;
        field += (1.0 - data.InverseScale) * n;
    }
    vec4 l = FlatLower(field);
    return FlatLower(momentum) + data.f * dot(l, momentum) * l;
}

SingleRayPoint SingleIncidentPoint(WorldRay ray, Kinematics motion, mat3 orientation, out bool outgoing)
{
    outgoing = true;
    if (WorldSingleCamera(TransportDomain) && ray.Crossings == 0)
    {
        outgoing = Scene.CameraTopology.x < 0;
        SingleRayPoint point;
        point.X = vec4(Scene.CameraSinglePosition, 0.0);
        point.P = WorldSingleCameraCovector(vec4(transpose(orientation) * ray.Momentum.xyz, ray.Momentum.w));
        return point;
    }
    RayState state;
    state.X = ray.Event;
    if (ray.SpaceSide < 0)
    {
        // Incoming from the flat boundary of the negative sheet.
        state.P = vec4(ray.Momentum.xyz, -ray.Momentum.w);
    }
    else
    {
        BinaryGeometry geometry;
        ComputeMotionGeometry(ray.Event, motion, geometry);
        state.P = SingleFrameCovector(ray.Momentum, motion.M1 > 0.0 ? geometry.First : geometry.Second);
    }
    return SingleRaySample(state, motion);
}

#include "WorldScene_single_optics.glsl"

void PrepareSingleOptics(inout BlackHoleRay ray, mat3 orientation, float chargeSquared, int crossings, vec2 pixel)
{
    if (!SingleHoleOptics) return;
    ray.Debug = WorldSingleDebug();
    bool camera = WorldSingleCamera(TransportDomain) && crossings == 0;
    bool haze;
    if (!SelectSingleOptics(ray, camera, haze)) return;

    mat4 frame = mat4(transpose(orientation)) * TransportToLocal * Scene.CameraFrame;
    vec3 view = WorldLensDirection(pixel, Scene.Resolution, Scene.FovRadians, Scene.CausalSign);
    if (haze) RefractSingleCamera(ray, frame, chargeSquared, view);
    if (ray.Observation.Polarization != 0)
        SetSinglePolarization(ray, frame, chargeSquared, view, camera);
}

void TraceStationaryBlackHole(inout WorldRay ray)
{
    SetWorldMaterial(TransportDomain);
    int content = WorldSingleContent(TransportDomain);
    int method = WorldSingleMethod(TransportDomain);
    // 分离变量由独立入口分派，不偷换算法。
    if (method != 0)
    {
        ray.Status = BH_UNSUPPORTED;
        return;
    }
    Kinematics motion = GetStationaryLocalKinematics(ray.Event);
    float unit = 2.0 * (motion.M1 + motion.M2);
    vec4 clock = WorldReadDomain(TransportDomain).AnimationClock;
    SingleAnimationTime = WorldAnimationTime(clock, (TransportReference.w - Scene.FrameTime) + TransportReferenceLow.w, 1.0 / unit);
    vec3 spin = motion.M1 > 0.0 ? motion.a1_up : motion.a2_up;
    mat3 orientation = SingleRayOrientation(spin);
    SingleSpin = dot(spin, orientation[1]) / (0.5 * unit);
    SingleMassSol = iBlackHoleMassSol * unit;
    bool outgoing;
    SingleRayPoint point = SingleIncidentPoint(ray, motion, orientation, outgoing);
    BlackHoleRay inputRay = MakeBlackHoleRay(point.X, point.P,
        float(WorldObserverEnergySign()) * ray.ObserverEnergy, float(ray.SpaceSide), outgoing);
    // 粗点按对应的全分辨率像素取种子，与该像素补算时使用相同的体积子步相位。
    vec2 materialPixel = SingleMaterialPixelStride * floor(gl_FragCoord.xy) + 0.5;
    vec2 materialUv = materialPixel / Scene.Resolution;
    materialUv.y = 1.0 - materialUv.y;
    // iTime 来自真实时间；这里只抖动盘和喷流的材质子步首相位。
    inputRay.DiskPhase = RandomStep(materialUv, iTime);
    inputRay.JetPhase = RandomStep(materialUv.yx, iTime + 0.37);
    inputRay.BoundaryRadius = TransportBoundaryRadius / unit;
    inputRay.FadeRadius = WorldFadeRadiusRs();
    inputRay.Grid = iGrid;
#ifdef NPGS_SINGLE_PRECOMPUTE
    inputRay.Grid = 0;
#endif
    inputRay.Extension = (content & 2) != 0 ? 1 : 0;
    inputRay.Materials = (content & 1) != 0;
    float chargeSquared = 4.0 * WorldSingleChargeSquared(motion) / (unit * unit);
#ifdef NPGS_NO_SINGLE_MATERIALS
    inputRay.Materials = false;
#endif
    PrepareSingleOptics(inputRay, orientation, chargeSquared, ray.Crossings, materialPixel);
    WorldPathTurn = vec4(0.0);
    BlackHoleResult result = TraceSingleBlackHole(inputRay, SingleSpin, chargeSquared,
        SingleMassSol, Scene.Quality, -ray.UniverseOffset);
    ray.Radiance += ray.Transmittance * result.AccumColor.rgb;
    ray.Transmittance *= SingleHoleOptics ? WorldSingleTransmission(MaterialTransmission) : vec3(MaterialTransmission);
    ray.Status = result.End;
    ray.UniverseOffset += result.UniverseOffset;
    ray.SpaceSide = int(result.Side);
    if (SingleHoleOptics) ray.EnergySign = result.EnergySign;
    if (ray.Status != BH_EXITED && ray.Status != BH_BACKGROUND)
    {
        ray.Transmittance = vec3(0.0);
        return;
    }
    vec4 event = result.Event;
    vec4 covector = result.Covector;
    if (!result.Outgoing)
        transformKerrSchild_YSpin(event, result.Side, covector, 0.5, 0.5 * SingleSpin,
            0.25 * chargeSquared, false);
    ray.Event = unit * vec4(orientation * event.xyz, event.w);
    ray.Momentum = vec4(orientation * covector.xyz, -covector.w);

    vec3 turnAxis = orientation * WorldPathTurn.xyz;
    ray.PathTurn += vec4(mat3(TransportToWorld) * turnAxis, WorldPathTurn.w);
    ray.FlatLine.Origin = ray.Event;
    ray.FlatLine.Momentum = ray.Momentum;
    ray.FlatLine.Valid = true;
}


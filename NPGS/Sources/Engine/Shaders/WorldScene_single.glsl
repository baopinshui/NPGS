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
        ComputeMotionGeometry(ray.Event, motion, vec2(1.0), true, geometry);
        ComputeMotionGeometry(ray.Event, motion, GeometryFade(geometry), true, geometry);
        state.P = LowerIndexBinary(ray.Momentum, geometry);
    }
    return SingleRaySample(state, motion);
}

int WorldSinglePolarization()
{
    return Scene.CausalSign < 0 && Scene.CameraEnergyScale > 0.0
        ? iPolarization : 0;
}

// 相机标架与光线共用一次物体换系。热扰动先改变光线，偏振参考轴再投影到新波面。
void PrepareSingleOptics(inout BlackHoleRay ray, mat3 orientation, float chargeSquared, int crossings, vec2 pixel)
{
    if (!SingleHoleOptics) return;
    ray.Debug = WorldSingleDebug();
    ray.Observation.Polarization = WorldSinglePolarization();
    bool camera = WorldSingleCamera(TransportDomain) && crossings == 0;
    bool haze = camera && iEnableHeatHaze == 1
        && Scene.CameraTopology.z == 0 && ray.Side > 0.0;
    if (!haze && ray.Observation.Polarization == 0) return;

    float a = 0.5 * SingleSpin;
    float q2 = 0.25 * chargeSquared;
    mat4 frame = mat4(transpose(orientation)) * TransportToLocal * Scene.CameraFrame;
    bool space = Scene.CausalSign > 0;
    vec4 timeAxis = space ? frame[3] : frame[0];
    vec4 back = space ? frame[0] : frame[3];
    vec4 right = frame[1], up = frame[2];
    // 直接取窗口系数，避免在近类光标架上用大分量之差恢复屏幕方向。
    vec3 view = WorldLensDirection(pixel, Scene.Resolution, Scene.FovRadians, Scene.CausalSign);
    vec4 sight = view.x * right + view.y * up + view.z * back;
    if (haze)
    {
        SetSingleParameters(SingleSpin, chargeSquared, SingleMassSol, Scene.Quality, 0,
                            ray.Extension, ray.Grid, ray.Debug, ray.FadeRadius);
#if !NPGS_BH_LEGACY_MATERIALS
        InitializeAccretionPhysics();
#endif
        vec3 diagnostic;
        vec3 delta = SingleHazeDeflection(ray.Event.xyz, normalize((sight - timeAxis).xyz),
                                          SingleAnimationTime, a, q2, iHeatHaze, ray.Debug == 1, diagnostic);
        ray.AccumColor.rgb += WorldSingleOverlayScale() * diagnostic;
        if (any(notEqual(delta, vec3(0.0))))
        {
            // 在正交标架中重建零光线。类空镜头固定 U 分量，保留分片及观测投影。
            vec3 d = view + vec3(dot(delta, right.xyz), dot(delta, up.xyz),
                                  space ? 0.0 : dot(delta, back.xyz)) / Scene.CameraEnergyScale;
            float scale = space ? length(d) : 1.0;
            view = normalize(d);
            sight = view.x * right + view.y * up + view.z * back;
            ray.Covector = WorldSingleCameraCovector(scale * (timeAxis - sight));
        }
    }
    if (ray.Observation.Polarization == 0) return;

    // 两个 KS 图中共用相同的 Walker-Penrose 缩并，换图的径向项在反对称积中抵消。
    // 直接在当前图计算，避免为参考轴额外跨越视界换系。
    vec4 fx = (right - view.x * sight) / (Scene.CameraEnergyScale * length(view.yz));
    vec4 fy = (up - view.y * sight) / (Scene.CameraEnergyScale * length(view.xz));
    vec4 fxDown = camera ? WorldSingleCameraCovector(fx) : vec4(fx.xyz, -fx.w);
    vec4 fyDown = camera ? WorldSingleCameraCovector(fy) : vec4(fy.xyz, -fy.w);
    float r = KerrSchildRadius(ray.Event.xyz, a, ray.Side);
    ray.PolarizationX = GetWalkerPenrose(ray.Event, ray.Covector, fxDown, a, q2, r);
    ray.PolarizationY = GetWalkerPenrose(ray.Event, ray.Covector, fyDown, a, q2, r);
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


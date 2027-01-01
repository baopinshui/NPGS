#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_lens.glsl"
#define NPGS_WORLD_TRANSPORT
#include "WorldScene_motion.glsl"
#undef NPGS_WORLD_TRANSPORT
#define NPGS_BH_SEPARATED
#include "WorldScene_single_core.glsl"
#undef NPGS_BH_SEPARATED
#include "WorldScene_surface.glsl"
#include "WorldScene_state.glsl"

#include "WorldScene_camera.glsl"
#include "WorldScene_camera_sky.glsl"
#include "WorldScene_domain_ray.glsl"
#include "WorldScene_single_optics.glsl"

// 相机首段按当前视线组合 CPU 给出的 (W,E,dr/dλ)。换域后沿用入射四动量。
// 关闭热扰动和偏振时只需屏幕方向，不读四维标架。
void PrepareSeparatedOptics(inout BlackHoleRay ray, bool camera, vec2 pixel, vec3 velocity,
                            mat3 orientation, float chargeSquared)
{
    bool haze;
    bool optics = SelectSingleOptics(ray, camera, haze);
    bool seed = camera && abs(iCameraProjection.w) >= 2.0;
    if (!seed && !optics) return;

    vec3 view = WorldLensDirection(pixel, Scene.Resolution, Scene.FovRadians, Scene.CausalSign);
    float scale = 1.0;
    mat4 frame;
    if (optics)
    {
        // 与入射动量同序，先换到天体共动系，再转到自旋轴。
        for (int i = 0; i < 4; ++i)
        {
            vec4 axis = WorldBoost(Scene.CameraFrame[i], velocity);
            frame[i] = vec4(transpose(orientation) * axis.xyz, axis.w);
        }
        if (haze) scale = RefractSingleCamera(ray, frame, chargeSquared, view);
    }
    if (seed)
    {
        // 热扰动改变了视线，能量、球面切向量和径向速度必须取同一组系数。
        vec4 coefficients = Scene.CausalSign < 0 ? vec4(1.0, -view) : scale * vec4(-view.z, -view.xy, 1.0);
        vec4 angularEnergy = iCameraRayFrame * coefficients;
        ray.Covector.w = -angularEnergy.w;
        ray.Observation.RayW = angularEnergy.xyz;
        ray.Observation.RayDr = dot(iCameraRadialFrame, coefficients);
        ray.Observation.RayReady = true;
    }
    if (ray.Observation.Polarization != 0)
        SetSinglePolarization(ray, frame, chargeSquared, view, camera);
}

void WriteSingleSky(uint index, int domain, WorldRay ray)
{
    WorldOpticalState optical = WorldOpticalState(ray.Event, ray.EventLow, ray.Momentum,
        ray.Radiance, ray.Transmittance, ray.ObserverEnergy, ray.Status, ray.Crossings,
        ray.FirstObject, ray.ObservationSystem, ray.PathTurn,
        ivec4(ray.UniverseOffset, ray.SpaceSide, ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
    if (Tile.Sampling == 1u)
        Coarse[index] = WorldCoarseSample(optical, ivec4(domain, ray.FirstObject, ray.Crossings, WorldDomainKind(domain)));
    else
        StoreWorldBackground(index, optical);
}

// 在实际入射事件建立单洞共动图；整个域内使用同一个分离变量核心。
void main()
{
    if (gl_HelperInvocation) return;
    uint index = WorldRayIndex();
    // 粗采样、全分辨率重算和材质相位都取 WorldInitialRay 对应的像素中心。
    vec2 pixel = Tile.Sampling == 1u ? float(WorldGridStride()) * floor(gl_FragCoord.xy) + 0.5
                                    : gl_FragCoord.xy;
    bool direct = WorldSingleSky();
    if ((!direct || Tile.Sampling == 2u) && Continuation[index].Kind != 3) return;
    WorldRay ray;
    int domain;
    if (direct)
    {
        domain = Scene.CameraDomain;
        ray = WorldCameraRay(pixel);
        if (ray.Status != 1)
        {
            WriteSingleSky(index, 0, ray);
            return;
        }
        ray.FirstObject = domain;
    }
    else
    {
        domain = Continuation[index].Domain;
        ray = ReadWorldRay(index);
    }
    int content = WorldSingleContent(domain);
    WorldDomain object = WorldReadDomain(domain);
    if (object.Motion == WorldBinaryMotion)
    {
        StoreOpticalStatus(index, BH_UNSUPPORTED);
        Continuation[index].Kind = -1;
        return;
    }

    TransportDomain = domain;
    WorldBindDomainRay(domain, ray);
    vec3 centerLow;
    Kinematics motion = ReadWorldKinematics(ray.Event, ray.EventLow, centerLow);
    bool first = motion.M1 > 0.0;
    float mass = first ? motion.M1 : motion.M2;
    float unit = 2.0 * mass;
    vec3 spin = first ? motion.a1_up : motion.a2_up;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    vec4 origin = vec4(first ? motion.X1_up : motion.X2_up, ray.Event.w);
    vec4 originLow = vec4(centerLow, ray.EventLow.w);
    vec3 diskAxis = vec3(0.0, 1.0, 0.0);
    vec4 q = object.Orientation;
    diskAxis += 2.0 * cross(q.xyz, cross(q.xyz, diskAxis) + q.w * diskAxis);
    uint source = WorldDomainCatalogSource(domain);
    if (source != 0xffffffffu) diskAxis = CatalogRepresentCompact(WorldSkyRootStar(source)).SpinAxis.xyz;
    vec3 up = length(spin) > 0.0 ? normalize(spin) : diskAxis;
    if (object.Motion != WorldBinaryMemberMotion && dot(up, diskAxis) < 0.0) up = -up;
    vec3 reference = abs(up.x) < 0.9 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 0.0, 1.0);
    vec3 right = normalize(reference - dot(reference, up) * up);
    mat3 orientation = mat3(right, up, cross(right, up));
    vec4 event = WorldBoost(WorldDifference(ray.Event, ray.EventLow, origin, originLow), velocity);
    vec4 momentum = WorldBoost(ray.Momentum, velocity);
    event = vec4(transpose(orientation) * event.xyz, event.w) / unit;
    momentum.xyz = transpose(orientation) * momentum.xyz;

    float dimensionlessSpin = dot(spin, up) / mass;
    float spinA = 0.5 * dimensionlessSpin;
    float chargeSquared = WorldSingleChargeSquared(motion) / (mass * mass);
    float fadeRadius = WorldFadeRadiusRs();
    bool outgoing = true;
    vec4 covector;
    bool camera = WorldSingleCamera(domain) && ray.Crossings == 0;
    if (camera)
    {
        outgoing = Scene.CameraTopology.x < 0;
        event = vec4(Scene.CameraSinglePosition, 0.0);
        covector = WorldSingleCameraCovector(momentum);
    }
    else
    {
        float r = KerrSchildRadius(event.xyz, spinA, float(ray.SpaceSide));
        KerrGeometry geometry;
        vec2 fade = SingleRadialFade(abs(r), fadeRadius);
        momentum.xyz = RadialFrameVector(momentum.xyz, event.xyz, spinA, r, sign(r) * fade.y);
        ComputeGeometryAtRadius(event.xyz, r, spinA, 0.25 * chargeSquared, fade.x, true, geometry);
        covector = vec4(momentum.xyz, -momentum.w)
            + geometry.f * dot(geometry.l_down, momentum) * geometry.l_down;
    }
    BlackHoleRay inputRay = MakeBlackHoleRay(event, covector,
        float(WorldObserverEnergySign()) * ray.ObserverEnergy, float(ray.SpaceSide), outgoing);
    SetWorldMaterial(domain);
    inputRay.Materials = (content & 1) != 0;
    vec2 uv = pixel / Scene.Resolution;
    uv.y = 1.0 - uv.y;
    inputRay.DiskPhase = RandomStep(uv, iTime);
    inputRay.JetPhase = RandomStep(uv.yx, iTime + 0.37);
    inputRay.Debug = WorldSingleDebug();
    inputRay.Extension = (content & 2) != 0 ? 1 : 0;
    inputRay.Grid = NPGS_BH_GRID_MODE;
    inputRay.FadeRadius = fadeRadius;
    inputRay.BoundaryRadius = sqrt(fadeRadius * fadeRadius + spinA * spinA);
    // 网格、盘和喷流共用入射时刻，局部事件的 w 只累计域内时延。
    SingleAnimationTime = WorldAnimationTime(object.AnimationClock,
        (origin.w - Scene.FrameTime) + originLow.w, 1.0 / unit);
    SingleSpin = dimensionlessSpin;
    SingleMassSol = iBlackHoleMassSol * unit;
    PrepareSeparatedOptics(inputRay, camera, pixel, velocity, orientation, chargeSquared);

    WorldPathTurn = vec4(0.0);
    BlackHoleResult result = TraceSingleBlackHole(inputRay, SingleSpin, chargeSquared,
        SingleMassSol, Scene.Quality, -ray.UniverseOffset);

    if (inputRay.Debug == 2 || inputRay.Debug == 3)
        result.AccumColor.rgb *= WorldSingleOverlayScale();
    if (result.End == BH_EXITED)
    {
        // 世界使用 outgoing 图；与哈密顿出口一样成套换回事件和协变动量。
        if (!result.Outgoing)
            TransportChart(result.Event, result.Side, result.Covector,
                0.5, spinA, 0.25 * chargeSquared, false);
        event = unit * vec4(orientation * result.Event.xyz, result.Event.w);
        event = WorldBoost(event, -velocity);
        vec4 exitEvent = origin, exitLow = originLow;
        WorldAddOffset(exitEvent, exitLow, event);
        ray.Event = exitEvent;
        ray.EventLow = exitLow;
        momentum = vec4(orientation * result.Covector.xyz, -result.Covector.w);
        ray.Momentum = WorldBoost(momentum, -velocity);
    }
    ray.PathTurn += vec4(orientation * WorldPathTurn.xyz, WorldPathTurn.w);
    ray.Radiance += ray.Transmittance * result.AccumColor.rgb;
    ray.Transmittance = result.End == BH_EXITED
        ? ray.Transmittance * WorldSingleTransmission(MaterialTransmission) : vec3(0.0);
    ray.Status = result.End;
    ray.UniverseOffset += result.UniverseOffset;
    ray.SpaceSide = int(result.Side);
    ray.EnergySign = result.EnergySign;
    if (direct)
    {
        WriteSingleSky(index, domain, ray);
        return;
    }
    if (result.End == BH_EXITED)
    {
        StoreOpticalEvent(index, ray.Event);
        StoreOpticalEventLow(index, ray.EventLow);
        StoreOpticalMomentum(index, ray.Momentum);
    }
    StoreOpticalObservationSystem(index, ray.ObservationSystem);
    StoreOpticalPathTurn(index, ray.PathTurn);
    StoreOpticalRadiance(index, ray.Radiance);
    StoreOpticalTransmittance(index, ray.Transmittance);
    StoreOpticalStatus(index, ray.Status);
    StoreOpticalTopology(index, ivec4(ray.UniverseOffset, ray.SpaceSide, ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
    Continuation[index].Kind = -1;
}

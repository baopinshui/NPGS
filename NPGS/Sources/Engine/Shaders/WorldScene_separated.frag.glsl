#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_lens.glsl"
#define NPGS_WORLD_TRANSPORT
#include "WorldScene_motion.glsl"
#undef NPGS_WORLD_TRANSPORT
#include "BlackHole/SingleSeparated.glsl"
#undef iSpin
#undef iQ2
#undef iBlackHoleMassSol
#undef iQuality
#undef iWhitehole
#undef iInWhichUniverse
#undef iGrid
#undef iDEBUG
#include "WorldScene_surface.glsl"
#include "WorldScene_state.glsl"

// 在实际入射事件建立单洞共动图；整个域内使用同一个分离变量核心。
void main()
{
    uint index = WorldRayIndex();
    if (Continuation[index].Kind != 3) return;
    WorldRay ray = ReadWorldRay(index);
    int domain = Continuation[index].Domain;
    int content = WorldSingleContent(domain);
    WorldDomain object = WorldReadDomain(domain);
    if (object.Motion == WorldBinaryMotion || (content & 1) != 0)
    {
        StoreOpticalStatus(index, BH_UNSUPPORTED);
        Continuation[index].Kind = -1;
        return;
    }

    TransportDomain = domain;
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
        ComputeGeometryScalars(event.xyz, spinA, 0.25 * chargeSquared, SingleRadialFade(abs(r), fadeRadius).x,
            float(ray.SpaceSide), true, geometry);
        covector = vec4(momentum.xyz, -momentum.w)
            + geometry.f * dot(geometry.l_down, momentum) * geometry.l_down;
    }
    BlackHoleRay inputRay = MakeBlackHoleRay(event, covector,
        float(WorldObserverEnergySign()) * ray.ObserverEnergy, float(ray.SpaceSide), outgoing);
    if (camera && abs(iCameraProjection.w) >= 2.0)
    {
        // 与 WorldInitialRay 使用同一个采样点。粗采样落在对应全分辨率像素的中心。
        vec2 pixel = Tile.Sampling == 1u ? float(WorldGridStride()) * floor(gl_FragCoord.xy) + 0.5
                                        : gl_FragCoord.xy;
        vec3 view = WorldLensDirection(pixel, Scene.Resolution, Scene.FovRadians, Scene.CausalSign);
        vec4 coefficients = Scene.CausalSign < 0 ? vec4(1.0, -view) : vec4(-view.z, -view.xy, 1.0);

        // CPU 已在本洞 KS 系求出每根镜头轴的初值。换域后的光线继续使用实际入射动量。
        vec4 angularEnergy = iCameraRayFrame * coefficients;
        inputRay.Covector.w = -angularEnergy.w;
        inputRay.Observation.RayW = angularEnergy.xyz;
        inputRay.Observation.RayDr = dot(iCameraRadialFrame, coefficients);
        inputRay.Observation.RayReady = true;
    }
    inputRay.Materials = false;
    inputRay.Debug = WorldSingleDebug();
    inputRay.Extension = (content & 2) != 0 ? 1 : 0;
    inputRay.Grid = NPGS_BH_GRID_MODE;
    inputRay.FadeRadius = fadeRadius;
    inputRay.BoundaryRadius = sqrt(fadeRadius * fadeRadius + spinA * spinA);
#if NPGS_BH_GRID_MODE != 0
    // 与哈密顿路径一样，以光线进入单洞时的天体动画时间为网格的时间原点。
    SingleAnimationTime = WorldAnimationTime(object.AnimationClock,
        (origin.w - Scene.FrameTime) + originLow.w, 1.0 / unit);
#endif
    WorldPathTurn = vec4(0.0);
    BlackHoleResult result = TraceSingleBlackHole(inputRay, dimensionlessSpin, chargeSquared,
        iBlackHoleMassSol * unit, Scene.Quality, -ray.UniverseOffset);

    // 分离变量核心只输出网格和调试色，没有盘或喷流的物理辐射。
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
        StoreOpticalEvent(index, exitEvent);
        StoreOpticalEventLow(index, exitLow);
        momentum = vec4(orientation * result.Covector.xyz, -result.Covector.w);
        StoreOpticalMomentum(index, WorldBoost(momentum, -velocity));
    }
    StoreOpticalPathTurn(index, ray.PathTurn + vec4(orientation * WorldPathTurn.xyz, WorldPathTurn.w));
    StoreOpticalRadiance(index, ray.Radiance + ray.Transmittance * result.AccumColor.rgb);
    StoreOpticalTransmittance(index, result.End == BH_EXITED
        ? ray.Transmittance * WorldSingleTransmission(MaterialTransmission) : vec3(0.0));
    StoreOpticalStatus(index, result.End);
    StoreOpticalTopology(index, ivec4(ray.UniverseOffset + result.UniverseOffset,
        int(result.Side), result.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
    Continuation[index].Kind = -1;
}

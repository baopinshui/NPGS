#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;
#define NPGS_WORLD_LOCAL_KIND 0
#include "WorldScene_transport.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_state.glsl"
#include "WorldScene_single_work.glsl"
#include "WorldScene_critical.glsl"

void main()
{
    uint index = WorldRayIndex();
    if (SingleExisting() && Continuation[index].Kind != 0)
    {
        if (!gl_HelperInvocation) StoreSingleRoute(index, ivec4(0));
        return;
    }
    bool coarse = SingleCoarse();
    WorldSourcePixelStride = coarse ? 2.0 : 1.0;
    SingleMaterialPixelStride = WorldSourcePixelStride;
    WorldRay ray = SingleIncoming(index);
    int domain = SingleExisting() ? Continuation[index].Domain : (ray.Status == 1 ? Scene.CameraDomain : 0);
    bool selected = true;
    if (!SingleExisting() && !coarse)
    {
        vec2 critical = WorldCriticalMinimum(ray, Scene.CameraDomain);
        float margin = 4.0 * (abs(dFdxFine(critical.x)) + abs(dFdyFine(critical.x)));
        selected = abs(critical.x) <= 0.25 + margin
            && any(notEqual(uvec2(gl_FragCoord.xy) % 2u, uvec2(0)));
    }
    if (gl_HelperInvocation) return;
    SingleWork work;
    work.Route = ivec4(0, domain, 0, ray.UniverseOffset);
    if ((!SingleExisting() && !selected) || (SingleExisting() && Continuation[index].Kind != 0))
    {
        if (!SingleExisting()) Continuation[index].Kind = -2;
        StoreSingleRoute(index, work.Route);
        return;
    }
    work.Route.x = 4;
    if (domain == 0)
    {
        StoreSingleInput(index, work);
        return;
    }
    // 拆出的双洞成员由推迟轨道状态给出质量/自旋，不能用帧常量覆盖入口读出。
    bool cameraClock = domain == Scene.CameraDomain
        && WorldReadDomain(domain).Motion != WorldBinaryMemberMotion
        && ray.Event.w == Scene.CameraEvent.w && ray.EventLow.w == 0.0;
    SingleToLocal(domain, ray);
    WorldCompactSourceSample compact;
    bool hasCompact = PrepareWorldCompactSource(domain, ray, compact);
    if (hasCompact && compact.Blend >= 1.0)
    {
        work.Route.x = 2;
        StoreSingleInput(index, work);
        return;
    }
    SetWorldMaterial(domain);
    int content = WorldSingleContent(domain);
    work.Route.z = content;
    if (WorldSingleMethod(domain) != 0)
    {
        work.Route.x = 3;
        StoreSingleInput(index, work);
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
    inputRay.Extension = (content & 2) != 0 ? 1 : 0;
    inputRay.Materials = (content & 1) != 0;
    float chargeSquared = 4.0 * WorldSingleChargeSquared(motion) / (unit * unit);
#ifdef NPGS_NO_SINGLE_MATERIALS
    inputRay.Materials = false;
#endif

    PrepareSingleOptics(inputRay, orientation, chargeSquared, ray.Crossings, materialPixel);
    work.Route.x = cameraClock ? 5 : 1;
    work.Event = inputRay.Event;
    work.Covector = inputRay.Covector;
    work.Parameters = vec4(SingleSpin, chargeSquared, SingleMassSol, inputRay.BoundaryRadius);
    work.Observer = vec4(inputRay.Observation.Energy, float(ray.SpaceSide), outgoing ? 0.0 : 1.0, SingleAnimationTime);
    work.Phase = vec4(inputRay.DiskPhase, inputRay.JetPhase, inputRay.FadeRadius, 0.0);
    if (inputRay.Debug == 1)
        work.Phase.w = uintBitsToFloat(packUnorm4x8(vec4(inputRay.AccumColor.rgb / WorldSingleOverlayScale(), 0.0)));
    if (inputRay.Observation.Polarization != 0)
        StoreSingleField(index, 6u, vec4(inputRay.PolarizationX, inputRay.PolarizationY));
    StoreSingleInput(index, work);
}

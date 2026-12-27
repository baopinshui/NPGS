#ifndef NPGS_WORLD_TRANSPORT
#define NPGS_WORLD_TRANSPORT
#extension GL_EXT_control_flow_attributes : enable

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldScene_volume.glsl"
#include "WorldScene_motion.glsl"
#include "BlackHoleSingleParameters.glsl"

WorldSingleMaterial CurrentWorldMaterial;
WorldDenseSurface CurrentDenseSurface;
vec3 SingleSurfaceAxis;
bool SingleHoleOptics;


void SetWorldMaterial(int domain)
{
    WorldDomain object = WorldReadDomain(domain);
    CurrentWorldMaterial = object.Material;
    SingleHoleOptics = object.Motion != WorldBinaryMemberMotion;
    CurrentDenseSurface = WorldDenseSurface(iDensestarsurfaceR, 6000.0, 0.0, 0.0);
    SingleSurfaceAxis = vec3(0.0, 1.0, 0.0);
    uint source = WorldDomainCatalogSource(domain);
    if (source != 0xffffffffu)
    {
        CatalogStar star = CatalogRepresentCompact(WorldSkyRootStar(source));
        SingleHoleOptics = SingleHoleOptics && int(star.Properties.x) != 3;
        CurrentDenseSurface = CatalogMaterials[WorldCatalogMaterialIndex(star)].Surface;
        SingleSurfaceAxis = star.SpinAxis.xyz;
    }
    if (CurrentWorldMaterial.Enabled != 0.0) return;
    CurrentWorldMaterial.InnerRadius = iInterRadiusRs;
    CurrentWorldMaterial.OuterRadius = iOuterRadiusRs;
    CurrentWorldMaterial.Thickness = iThinRs;
    CurrentWorldMaterial.Flare = iHopper;
    CurrentWorldMaterial.AccretionRate = iAccretionRate;
    CurrentWorldMaterial.DiskBrightness = iBrightmut;
    CurrentWorldMaterial.DiskOpacity = iDarkmut;
    CurrentWorldMaterial.DiskSaturation = iSaturation;
    CurrentWorldMaterial.JetBrightness = iJetBrightmut;
    CurrentWorldMaterial.JetSaturation = iJetSaturation;
    CurrentWorldMaterial.MaterialCharge = iMu;
    CurrentWorldMaterial.PhotonRingBoost = iPhotonRingBoost;
    CurrentWorldMaterial.Reddening = iReddening;
    CurrentWorldMaterial.RedshiftColor = iRedShiftColorExponent;
    CurrentWorldMaterial.RedshiftIntensity = iRedShiftIntensityExponent;
}

#define iDensestarsurfaceR CurrentDenseSurface.Radius
#define NPGS_DENSE_SURFACE_TEMPERATURE CurrentDenseSurface.Temperature
#define iInterRadiusRs CurrentWorldMaterial.InnerRadius
#define iOuterRadiusRs CurrentWorldMaterial.OuterRadius
#define iThinRs CurrentWorldMaterial.Thickness
#define iHopper CurrentWorldMaterial.Flare
#define iAccretionRate CurrentWorldMaterial.AccretionRate
#define iBrightmut CurrentWorldMaterial.DiskBrightness
#define iDarkmut CurrentWorldMaterial.DiskOpacity
#define iSaturation CurrentWorldMaterial.DiskSaturation
#define iJetBrightmut CurrentWorldMaterial.JetBrightness
#define iJetSaturation CurrentWorldMaterial.JetSaturation
#define iMu CurrentWorldMaterial.MaterialCharge
#define iPhotonRingBoost CurrentWorldMaterial.PhotonRingBoost
#define iReddening CurrentWorldMaterial.Reddening
#define iRedShiftColorExponent CurrentWorldMaterial.RedshiftColor
#define iRedShiftIntensityExponent CurrentWorldMaterial.RedshiftIntensity
// 只改变材质时间原点；局部运动学与世界光路仍使用原来的事件。
float SingleAnimationTime;
#define NPGS_SINGLE_ANIMATION_TIME SingleAnimationTime
#define NPGS_BH_WORLD_RAY
#define CubicInterpolate SingleMaterialCubicInterpolate
#define WavelengthToRgb SingleMaterialWavelengthToRgb
// 演示的网格与诊断按旧显示值给出，写入 HDR 场景前抵消 DemoDisplay 的曝光。
#define NPGS_BH_OVERLAY_SCALE WorldSingleOverlayScale()
#define NPGS_SIGNED_CAMERA (Scene.CameraTopology.x != 0 || SingleExtension != 0)
#include "BlackHole/SingleHamilton.glsl"
#undef NPGS_SIGNED_CAMERA
#undef NPGS_BH_OVERLAY_SCALE
#undef WavelengthToRgb
#undef CubicInterpolate
#undef NPGS_BH_WORLD_RAY
#undef NPGS_SINGLE_ANIMATION_TIME
#undef iDensestarsurfaceR
#undef NPGS_DENSE_SURFACE_TEMPERATURE
#undef iInterRadiusRs
#undef iOuterRadiusRs
#undef iThinRs
#undef iHopper
#undef iAccretionRate
#undef iBrightmut
#undef iDarkmut
#undef iSaturation
#undef iJetBrightmut
#undef iJetSaturation
#undef iMu
#undef iPhotonRingBoost
#undef iReddening
#undef iRedShiftColorExponent
#undef iRedShiftIntensityExponent
#undef iGrid
#undef iInWhichUniverse
#undef iSpin
#undef iBlackHoleMassSol
#undef iQ2
#undef iBlackHoleTime
#undef iQuality
#undef iDEBUG
#undef iWhitehole
#undef iEnableShadowCulling
#define iQuality Scene.Quality
#include "BlackHole/Geometry.glsl"
#include "BlackHole/HamiltonRK4.glsl"
#include "WorldScene_surface.glsl"

BlackHoleBoundary DomainBoundary(vec4 event, Kinematics motion)
{
    if (WorldReadDomain(TransportDomain).Motion == WorldBinaryMotion)
    {
        // 一个双洞对象始终以质心大球判定；内部淡出由两项各自评价。
        float first = length(motion.X1_up) + (2.0 * WorldFadeRadiusRs()) * motion.M1 * (1.0 + motion.alpha);
        float second = length(motion.X2_up) + (2.0 * WorldFadeRadiusRs()) * motion.M2 * (1.0 + motion.alpha);
        return BlackHoleBoundary(event.xyz, 1.5 * max(first, second));
    }
    bool first = motion.M1 > 0.0;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    float mass = (first ? motion.M1 : motion.M2) * (1.0 + motion.alpha);
    // 单洞判定与共动笛卡尔淡出球一致，世界等 t 面为 Lorentz 收缩椭球。
    vec3 local = WorldBoost(vec4(event.xyz - center, 0.0), velocity).xyz;
    return BlackHoleBoundary(local, WorldSingleBoundary(mass, first ? motion.a1_up : motion.a2_up, TransportDomain));
}

float DomainClearance(vec4 event, Kinematics motion)
{
    BlackHoleBoundary boundary = DomainBoundary(event, motion);
    return length(boundary.Offset) - boundary.Radius;
}

BlackHoleBoundary WorldQueryBoundary(vec4 event, vec4 eventLow, Kinematics motion, vec3 centerLow)
{
    WorldDomain object = WorldReadDomain(TransportDomain);
    if (object.Motion == WorldBinaryMotion)
        return DomainBoundary(WorldDifference(event, eventLow, object.Center, object.CenterLow), motion);
    bool first = motion.M1 > 0.0;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec3 relative = WorldDifference(event, eventLow, vec4(center, event.w), vec4(centerLow, eventLow.w)).xyz;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    float mass = (first ? motion.M1 : motion.M2) * (1.0 + motion.alpha);
    return BlackHoleBoundary(WorldBoost(vec4(relative, 0.0), velocity).xyz,
        WorldSingleBoundary(mass, first ? motion.a1_up : motion.a2_up, TransportDomain));
}

float WorldCenterPixelWidth(vec3 center, vec3 centerLow)
{
    return WorldRelativePixelWidth(WorldDifference(vec4(center, 0.0), vec4(centerLow, 0.0),
        vec4(Scene.CameraEvent.xyz, 0.0), vec4(0.0)).xyz);
}

float WorldDomainClearance(vec4 event)
{
    return DomainClearance(event, GetLienardWiechertKinematics(event));
}

float LocalDomainClearance(vec4 event)
{
    return DomainClearance(event, GetLocalKinematics(event));
}

// Joint proxy queries need only the unfiltered enclosing radius, not member spins or a metric.
BlackHoleBoundary WorldJointBoundary(vec4 event, vec4 eventLow)
{
    EnsureOriginalBinary();
    WorldDomain object = WorldReadDomain(TransportDomain);
    vec4 relative = WorldDifference(event, eventLow, object.Center, object.CenterLow);
    vec4 q = object.Orientation;
    vec3 local = relative.xyz + 2.0 * cross(-q.xyz, cross(-q.xyz, relative.xyz) + q.w * relative.xyz);
    float time = (event.w - Scene.CameraEvent.w) + eventLow.w;
    GetOriginalRetardedKinematics(vec4(local, time), 0);
    return BlackHoleBoundary(relative.xyz, ConicPointBoundaryRadius);
}

bool WorldJointEntry(WorldObservationBinding binding, vec4 event, vec4 eventLow, vec4 momentum, vec3 originOffset, bool allowInside,
                     out float distance, out float distanceLow)
{
    vec4 direction = -momentum / abs(momentum.w);
    distance = distanceLow = 0.0;
    vec4 anchorEvent = event, anchorLow = eventLow;
    BlackHoleBoundary anchor = BlackHoleBoundary(vec3(0.0), 0.0);
    float anchorDistance = max(0.0, -dot(originOffset, direction.xyz) / dot(direction.xyz, direction.xyz));
    float relativeDistance = 0.0;
    vec2 interval = vec2(0.0);
    int stage = allowInside ? 0 : 2, updates = 0;
    // Share the historical boundary read across prediction, origin checks and root updates.
    [[dont_unroll]] while (true)
    {
        vec4 sampleEvent = event, sampleLow = eventLow;
        if (stage == 0)
        {
            if (WorldObservationSystem != WorldDomainSystem(TransportDomain))
            {
                sampleEvent.w = Scene.FrameTime;
                sampleLow.w = 0.0;
            }
        }
        else if (stage == 1 || stage == 4)
            WorldBindObservationEvent(binding, event, eventLow, momentum, sampleEvent, sampleLow);
        else if (stage == 2)
        {
            if (anchorDistance > 0.0)
                WorldLineEvent(event, eventLow, direction, anchorDistance, anchorEvent, anchorLow);
            WorldBindObservationEvent(binding, event, eventLow, momentum, anchorEvent, anchorLow);
            sampleEvent = anchorEvent;
            sampleLow = anchorLow;
        }
        else
            WorldLineEvent(anchorEvent, anchorLow, direction, relativeDistance, sampleEvent, sampleLow);

        BlackHoleBoundary sampled = WorldJointBoundary(sampleEvent, sampleLow);
        if (stage == 0)
        {
            stage = allowInside && length(sampled.Offset) <= sampled.Radius ? 1 : 2;
            continue;
        }
        if (stage == 1 || stage == 4)
        {
            if (length(sampled.Offset) - sampled.Radius < -0.001)
            {
                distance = distanceLow = 0.0;
                return true;
            }
            if (stage == 1)
            {
                stage = 2;
                continue;
            }
            return distance > 0.001;
        }
        if (stage == 2)
        {
            anchor = sampled;
            if (!BlackHoleBoundaryRoots(anchor, BlackHoleBoundary(direction.xyz, 0.0), interval)) return false;
        }
        else
        {
            BlackHoleBoundary slope = BlackHoleBoundary((sampled.Offset - anchor.Offset) / relativeDistance,
                (sampled.Radius - anchor.Radius) / relativeDistance);
            if (!BlackHoleBoundaryRoots(anchor, slope, interval)) return false;
            ++updates;
        }
        relativeDistance = interval.x;
        if (updates < 2 && abs(relativeDistance) >= 0.001)
        {
            stage = 3;
            continue;
        }
        vec4 sum, error;
        WorldSplitAdd(vec4(anchorDistance), vec4(relativeDistance), sum, error);
        distance = sum.x;
        distanceLow = error.x;
        if (allowInside && distance <= 0.0 && anchorDistance + interval.y >= 0.0)
        {
            stage = 4;
            continue;
        }
        return distance > 0.001;
    }
}

bool WorldDomainEntry(vec4 event, vec4 eventLow, vec4 momentum, int domain, bool allowInside, out float distance, out float distanceLow)
{
    TransportDomain = domain;
    if (domain >= WorldCatalogDomainBase)
        CatalogObservationReady(SkySources[domain - WorldCatalogDomainBase].Star.Observation);
    WorldDomain object = WorldReadDomain(domain);
    WorldObservationBinding binding = WorldPrepareObservationBinding(domain, object);
    if (object.Motion == WorldBinaryMotion)
        return WorldJointEntry(binding, event, eventLow, momentum,
            WorldDifference(event, eventLow, object.Center, object.CenterLow).xyz, allowInside, distance, distanceLow);

    vec4 direction = -momentum / abs(momentum.w);
    distance = distanceLow = 0.0;
    bool inertial = object.Motion == WorldInertialMotion;
    bool movingOrbit = object.Motion == WorldKeplerMotion || object.Motion == WorldHierarchicalMotion;
    bool first = true, filtered = false;
    vec3 originalOffset = vec3(0.0), localDirection = vec3(0.0);
    vec4 anchorEvent = event, anchorLow = eventLow;
    BlackHoleBoundary anchor = BlackHoleBoundary(vec3(0.0), 0.0);
    float anchorDistance = 0.0, relativeDistance = 0.0, radius = 0.0, padding = 0.0;
    vec2 interval = vec2(0.0);
    int updates = 0;

    // 一个运动查询调用点：基准预测、必要的原点检查、最近点及两次边界更新。
    // 各阶段只改变查询事件，避免把完整轨迹读出在每个分支重复展开。
    int stage = 0;
    [[dont_unroll]] while (true)
    {
        vec4 sampleEvent = event, sampleLow = eventLow;
        if (stage == 0)
        {
            if (binding.Required)
            {
                sampleEvent.w = Scene.FrameTime;
                sampleLow.w = 0.0;
            }
        }
        else if (stage == 1 || stage == 4)
            WorldBindObservationEvent(binding, event, eventLow, momentum, sampleEvent, sampleLow);
        else if (stage == 2)
        {
            WorldLineEvent(event, eventLow, direction, anchorDistance, anchorEvent, anchorLow);
            WorldBindObservationEvent(binding, event, eventLow, momentum, anchorEvent, anchorLow);
            sampleEvent = anchorEvent;
            sampleLow = anchorLow;
        }
        else
            WorldLineEvent(anchorEvent, anchorLow, direction, relativeDistance, sampleEvent, sampleLow);

        vec3 centerLow;
        Kinematics motion = ReadWorldKinematics(sampleEvent, sampleLow, centerLow);
        BlackHoleBoundary boundary = WorldQueryBoundary(sampleEvent, sampleLow, motion, centerLow);
        if (stage == 0)
        {
            if (!(motion.M1 > 0.0 || motion.M2 > 0.0)) return false;
            first = motion.M1 > 0.0;
            originalOffset = boundary.Offset;
            vec3 center = first ? motion.X1_up : motion.X2_up;
            vec3 relative = WorldDifference(event, eventLow, vec4(center, 0.0), vec4(centerLow, 0.0)).xyz;
            anchorDistance = max(0.0, -dot(relative, direction.xyz) / dot(direction.xyz, direction.xyz));
            if (inertial)
            {
                localDirection = WorldBoost(direction, motion.V1_up).xyz;
                if (!(dot(localDirection, localDirection) > 0.0)) return false;
                // 入射点留在外边界内 1 Rs；小源材质支持域与其他单洞一致。
                radius = WorldSingleBoundary(motion.M1, motion.a1_up, domain) - 2.0 * motion.M1;
                float width = 2.0 * WorldCenterPixelWidth(motion.X1_up, centerLow);
                filtered = radius < width && (WorldSingleContent(domain) & 1) != 0;
                if (filtered) radius += width;
            }
            stage = allowInside && length(boundary.Offset) <= boundary.Radius ? 1 : 2;
            continue;
        }
        if (stage == 1 || stage == 4)
        {
            if (length(boundary.Offset) - boundary.Radius < -0.001)
            {
                distance = distanceLow = 0.0;
                return true;
            }
            if (stage == 1)
            {
                stage = 2;
                continue;
            }
        }
        else
        {
            if (stage == 2)
            {
                anchor = boundary;
                if (inertial) anchor.Radius = radius;
                else
                {
                    vec3 center = first ? motion.X1_up : motion.X2_up;
                    float width = 2.0 * WorldCenterPixelWidth(center, centerLow);
                    padding = movingOrbit && (WorldSingleContent(domain) & 1) != 0 && anchor.Radius < width ? width : 0.0;
                    anchor.Radius += padding;
                    localDirection = WorldBoost(direction, first ? motion.V1_up : motion.V2_up).xyz;
                }
                if (!BlackHoleBoundaryRoots(anchor, BlackHoleBoundary(localDirection, 0.0), interval)) return false;
            }
            else
            {
                boundary.Radius += padding;
                BlackHoleBoundary slope = BlackHoleBoundary((boundary.Offset - anchor.Offset) / relativeDistance,
                    (boundary.Radius - anchor.Radius) / relativeDistance);
                if (!BlackHoleBoundaryRoots(anchor, slope, interval)) return false;
                ++updates;
            }
            relativeDistance = interval.x;
            if (!inertial && updates < 2 && abs(relativeDistance) >= 0.001)
            {
                stage = 3;
                continue;
            }
            vec4 sum, error;
            WorldSplitAdd(vec4(anchorDistance), vec4(relativeDistance), sum, error);
            distance = sum.x;
            distanceLow = error.x;
            if (allowInside && distance <= 0.0 && anchorDistance + interval.y >= 0.0)
            {
                stage = 4;
                continue;
            }
        }
        // 扩大的材质支持域可包含起点；实际引力边界没有扩大。
        if (distance <= 0.001 && (inertial ? filtered && dot(originalOffset, localDirection) < 0.0
            : padding > 0.0 && anchorDistance > 0.0))
        {
            distance = 0.002;
            distanceLow = 0.0;
        }
        return distance > 0.001;
    }
}

// 保留独立查询接口；连续场景传播还会指出刚离开的域。
bool WorldDomainEntry(vec4 event, vec4 momentum, int domain, out float distance)
{
    float distanceLow;
    return WorldDomainEntry(event, vec4(0.0), momentum, domain, true, distance, distanceLow);
}

bool WorldLineDomainEntry(WorldRay ray, int domain, int departedDomain, out float distance, out float distanceLow)
{
    if (domain == departedDomain)
    {
        bool inertial = domain < WorldCatalogDomainBase
            ? Scene.Domains[domain - 1].Motion == WorldInertialMotion
            : SkySources[domain - WorldCatalogDomainBase].Star.Motion == 0u;
        // 固定凸域在惯性图中的直线交集只有一个区间；已出射的这一段不能再次入射。
        // 下一传播域改变光路时 departedDomain 随之更新，仍允许折回原域。
        if (inertial)
        {
            distance = distanceLow = 0.0;
            return false;
        }
    }
    vec4 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin : ray.Event;
    vec4 momentum = ray.FlatLine.Valid ? ray.FlatLine.Momentum : ray.Momentum;
    vec4 originLow = ray.FlatLine.Valid ? ray.FlatLine.OriginLow : ray.EventLow;
    float traversed = WorldDifference(origin, originLow, ray.Event, ray.EventLow).w;
    // One query body serves both anchors; the second is used only for an already traversed entry.
    bool hit = false;
    [[dont_unroll]] for (int query = 0; query < 2; ++query)
    {
        hit = WorldDomainEntry(origin, originLow, momentum, domain, domain != departedDomain, distance, distanceLow);
        if (query == 0)
        {
            if (!hit || distance >= traversed - 0.001) break;
            origin = ray.Event;
            originLow = ray.EventLow;
        }
        else
        {
            vec4 sum, error;
            WorldSplitAdd(vec4(distance), vec4(traversed), sum, error);
            distance = sum.x;
            distanceLow += error.x;
        }
    }
    return hit;
}

int WorldNextDomain(WorldRay ray, int departedDomain, out float distance, out float distanceLow)
{
    // 光线向过去追踪，参数按世界坐标时间差计。先从固定直线起点求交，
    // 仅在该根已经走过时从当前事件找后续根，避免空壳长度改变下一对象的入口。
    int selected = 0;
    distance = 1e30;
    distanceLow = 0.0;
    bool otherUniverse = ray.UniverseOffset != 0 || ray.SpaceSide != 1;
    if (otherUniverse && (Scene.CameraTopology.x == 0 || departedDomain != 0 || ray.Crossings != 0)) return 0;
    WorldSkyQuery catalogQuery;
    // 常驻域和目录候选在同一个求交调用点消费；只在候选枚举时区分存储位置。
    int resident = 1;
    bool catalogPrepared = false;
    [[dont_unroll]] while (true)
    {
        int domain;
        bool catalog = resident > WorldResidentDomainCount;
        if (!catalog)
        {
            domain = resident++;
            // 延拓侧的远处相机只能重新入射本洞，不能命中原世界同坐标的其它天体。
            if (otherUniverse && domain != abs(Scene.CameraTopology.x)) continue;
            WorldDomain object = WorldReadDomain(domain);
            if (object.Active == 0) continue;
            if (object.Motion != WorldBinaryMotion && object.Motion != WorldBinaryMemberMotion
                && CatalogHeader.x != 0u && CatalogHeader.z == 0u && Scene.CameraDomain != domain
                && 12.56637061436 * object.Mass < 0.1 * CatalogPhotometry.z
                    * length(WorldCameraRelativeEvent(object.Center, object.CenterLow).xyz)) continue;
        }
        else
        {
            if (!catalogPrepared)
            {
                if (otherUniverse || CatalogHeader.x == 0u || CatalogHeader.z != 0u || (int(SkySampling.y) & 2) != 0) break;
                vec3 anchorOffset = ray.FlatLine.Valid
                    ? WorldSkyEventOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow)
                    : WorldSkyEventOffset(ray.Event, ray.EventLow);
                vec3 direction = normalize(-ray.Momentum.xyz);
                float angle = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y, WorldSourceAngularWidth);
                // 锚点所有者是独立叶，只有它也被排除时才能整体跳过目录洞组。
                if (SkyDimensions.w == 0xffffffffu || WorldSkyOwner() == CatalogOptions.y)
                {
                    if (SkyDimensions.y >= SkyDimensions.x) break;
                    vec4 span = WorldSkyHotNode(SkyDimensions.y).Distance;
                    float nearest = span.x - CatalogDistance(anchorOffset);
                    if (6.28318530718 * (span.z / 1.135)
                        < 0.1 * min(CatalogPhotometry.z, angle * angle) * nearest) break;
                }
                catalogQuery = BeginWorldSkyQuery(anchorOffset, direction, distance, angle, false, true, false);
                catalogPrepared = true;
            }
            uint nodeIndex;
            bool integrated;
            if (!NextWorldSkySample(catalogQuery, nodeIndex, integrated)) break;
            uint source = SkyNodes[nodeIndex].Links.y;
            if (WorldCatalogOwner(SkySources[source].Star) == CatalogOptions.y) continue;
            domain = WorldCatalogDomainHandle(source);
            // 联合阶段共享系统包围；分离阶段仍各自查询成员。
            if (domain != int(source) + WorldCatalogDomainBase) continue;
        }
        float candidate, candidateLow;
        if (WorldLineDomainEntry(ray, domain, departedDomain, candidate, candidateLow)
            && (candidate < distance || (candidate == distance && candidateLow < distanceLow)))
        {
            distance = candidate;
            distanceLow = candidateLow;
            selected = domain;
        }
        if (catalog) catalogQuery.Maximum = distance / SkyAnchorHigh.w;
    }
    return selected;
}

int WorldNextDomain(WorldRay ray, int departedDomain, out float distance)
{
    float distanceLow;
    return WorldNextDomain(ray, departedDomain, distance, distanceLow);
}

void SetBlackHoleChart(vec4 reference, vec4 referenceLow, vec3 velocity, mat3 worldFromObject)
{
    TransportReference = reference;
    TransportReferenceLow = referenceLow;
    for (int axis = 0; axis < 3; ++axis)
    {
        TransportToWorld[axis] = WorldBoost(vec4(worldFromObject[axis], 0.0), -velocity);
    }
    TransportToWorld[3] = WorldBoost(vec4(0.0, 0.0, 0.0, 1.0), -velocity);
    // Lorentz 图的逆为 eta * transpose(J) * eta，无需数值求逆。
    mat4 eta = mat4(1.0);
    eta[3][3] = -1.0;
    TransportToLocal = eta * transpose(TransportToWorld) * eta;
}

void SetWorldBlackHoleChart(int domain, vec4 event, vec4 eventLow)
{
    vec3 centerLow;
    Kinematics motion = ReadWorldKinematics(event, eventLow, centerLow);
    bool first = motion.M1 > 0.0;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    WorldDomain object = WorldReadDomain(domain);
    // 单洞在入射事件建立固定共动图；域内采用平动近似，轨道只影响入口/出口换系。
    // 联合双洞仍保留完整含时局部传播。
    TransportStationary = object.Motion != WorldBinaryMotion;
    TransportMass = first ? motion.M1 : motion.M2;
    TransportChargeSquared = WorldSingleChargeSquared(motion);
    TransportSpin = first ? motion.a1_up : motion.a2_up;
    TransportBoundaryRadius = WorldSingleBoundary(TransportMass, TransportSpin, domain);
    if (object.Motion == WorldBinaryMotion)
    {
        TransportBoundaryRadius *= 1.5;
    }
    if (object.Motion == WorldBinaryMotion)
    {
        // 双洞全程使用质心惯性图，不在成员附近或平直空隙重新选择积分坐标。
        center = object.Center.xyz;
        centerLow = object.CenterLow.xyz;
        velocity = object.Velocity.xyz;
    }
    mat3 orientation = mat3(1.0);
    vec4 q = object.Orientation;
    for (int axis = 0; axis < 3; ++axis)
        orientation[axis] += 2.0 * cross(q.xyz, cross(q.xyz, orientation[axis]) + q.w * orientation[axis]);
    SetBlackHoleChart(vec4(center, event.w), vec4(centerLow, eventLow.w), velocity, orientation);
    TransportSpin = transpose(orientation) * TransportSpin;
    TransportLocal = true;
}

// 独立传播入口：对象局部事件及逆变四动量，不接收三维相机或镜头旋转矩阵。
// 单洞只启用一个 KN 项；双洞启用解析匹配的两个项，复用相同 RK4 步长反馈。

#include "WorldScene_binary.glsl"

#include "WorldScene_single.glsl"

// 每次进入对象只选择一次传播类型，局部图内直接调用对应核心。
#ifndef NPGS_WORLD_LOCAL_KIND
void TraceLocalBlackHole(int domain, inout WorldRay ray)
{
    TransportDomain = domain;
    if (TransportStationary)
    {
        TraceStationaryBlackHole(ray);
    }
    else
    {
        TraceWorldBinaryBlackHole(ray);
    }
}

// 独立边界查询接口；传播循环内调用已经固定类型的版本。
#endif
float LocalBoundaryFraction(vec4 start, vec4 end)
{
    if (TransportStationary)
    {
        return BlackHoleBoundaryFraction(DomainBoundary(start, GetStationaryLocalKinematics(start)),
                                     DomainBoundary(end, GetStationaryLocalKinematics(end)));
    }
    return BlackHoleBoundaryFraction(BinaryBoundary(start, GetBinaryLocalKinematics(start)),
                                     BinaryBoundary(end, GetBinaryLocalKinematics(end)));
}


void TraceWorldLocalSource(int domain, inout WorldRay ray)
{
#if defined(NPGS_WORLD_LOCAL_KIND) && NPGS_WORLD_LOCAL_KIND == 0
    TraceStationaryBlackHole(ray);
#elif defined(NPGS_WORLD_LOCAL_KIND) && NPGS_WORLD_LOCAL_KIND == 2
    TraceWorldBinaryBlackHole(ray);
#else
    TraceLocalBlackHole(domain, ray);
#endif
}

// 小源在源平面确定性求积，再按接收像素的 tent 面积权重合并。
// 不修改 RK 选步；弯曲入射使用引力域出口估计的像素方向跨度。
struct WorldCompactSourceSample
{
    float Blend;
    vec3 Radiance;
    vec3 Transmittance;
    vec4 Event;
    vec4 Momentum;
    WorldFlatLine FlatLine;
};

bool PrepareWorldCompactSource(int domain, WorldRay ray, out WorldCompactSourceSample compactSample)
{
#if !defined(NPGS_WORLD_LOCAL_KIND) || NPGS_WORLD_LOCAL_KIND == 2
    return false;
#else
    WorldDomain object = WorldReadDomain(domain);
    if (object.Motion == WorldBinaryMemberMotion || object.Motion == WorldBinaryMotion
        || Scene.Debug != 0 || iGrid != 0
        || WorldSingleMethod(domain) != 0 || (WorldSingleContent(domain) & 1) == 0
        || ray.UniverseOffset != 0 || ray.SpaceSide != 1) return false;
    SetWorldMaterial(domain);
    if (CurrentDenseSurface.Radius != 0.0) return false;
    float unit = 2.0 * TransportMass;
    float radius = unit * WorldCompactRadius(CurrentWorldMaterial);
    float pixelWidth = WorldCenterPixelWidth(TransportReference.xyz, TransportReferenceLow.xyz);
    float size = radius / pixelWidth;
    if (!(radius > 0.0) || size >= 2.0) return false;
    WorldRay incoming = ray;
    vec3 direction = normalize(-ray.Momentum.xyz);
    vec3 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin.xyz : ray.Event.xyz;
    // 直视时所有像素共用源朝向，避免采样网格随屏幕像素转动。
    vec3 view = ray.Crossings == 0 ? normalize(-origin) : direction;
    mat3 basis = WorldSourceFrame(view);
    vec4 localCamera = TransportToLocal * WorldDifference(Scene.CameraEvent, vec4(0.0), TransportReference, TransportReferenceLow);
    float denominator = dot(direction, view);
    if (denominator < 0.5) return false;
    vec3 impact = origin - direction * dot(origin, view) / denominator;
    vec2 offset = vec2(dot(impact, basis[0]), dot(impact, basis[1]));
    if (any(greaterThan(abs(offset), vec2(radius + pixelWidth)))) return false;
    // 缓存已包含盘与双向喷流的面积积分和消光；运行时只按观察方向插值。
    // 目录轨道单洞沿用入口共动图的小源近似，不因引力域接管而丢弃未分辨光量。
    vec3 normal = length(TransportSpin) > 0.0 ? normalize(TransportSpin) : vec3(0.0, 1.0, 0.0);
    float cosine = abs(dot(normal, view));
    vec4 average = domain >= WorldCatalogDomainBase ? WorldCatalogDiskMean(WorldSkyStar(uint(domain - WorldCatalogDomainBase)), cosine)
        : WorldCompactMean(domain, cosine);
    vec3 major = basis[0], minor = basis[1];
    float area = kPi * radius * radius;
    float alpha = average.w;
    float shift = clamp(ray.ObserverEnergy / max(abs(ray.Momentum.w), 1e-20), 0.001, 1000.0);
    vec3 meanRadiance = average.rgb * pow(shift, 4.0);
    vec2 halfWidth = vec2(0.88622692545 * radius);
    vec2 shapeWidth = abs(vec2(dot(major, basis[0]), dot(major, basis[1]))) * halfWidth.x
        + abs(vec2(dot(minor, basis[0]), dot(minor, basis[1]))) * halfWidth.y;
    float coverage = area / (pixelWidth * pixelWidth)
        * WorldSourceDistribution(offset / pixelWidth, shapeWidth / pixelWidth);
    if (incoming.Crossings == 0 && Scene.CausalSign < 0)
    {
        vec3 sampleDirection = normalize(-localCamera.xyz);
        vec4 event = vec4(0.0, 0.0, 0.0, localCamera.w - length(localCamera.xyz));
        coverage = WorldSourceDisplacementShapeWeight(TransportToWorld * event
            + WorldCameraRelativeEvent(TransportReference, TransportReferenceLow),
            TransportToWorld * vec4(major, -dot(sampleDirection, major)),
            TransportToWorld * vec4(minor, -dot(sampleDirection, minor)), area, halfWidth);
    }
    compactSample.Blend = 1.0 - smoothstep(1.0, 2.0, size);
    compactSample.Radiance = incoming.Radiance + incoming.Transmittance * meanRadiance * coverage;
    compactSample.Transmittance = incoming.Transmittance * (1.0 - clamp(alpha * coverage, 0.0, 1.0));
    // 缓存读出和传播分开；完整局部追踪只保留一个调用点。
    compactSample.Event = incoming.Event;
    compactSample.Event.xyz = impact + direction * (TransportBoundaryRadius + unit);
    compactSample.Event.w -= length(compactSample.Event.xyz - incoming.Event.xyz);
    compactSample.Momentum = incoming.Momentum;
    compactSample.FlatLine = incoming.FlatLine;
    return true;
#endif
}

void WorldBindDomainRay(int domain, inout WorldRay ray)
{
    uint system = WorldDomainSystem(domain);
    WorldObservationSystem = ray.ObservationSystem;
    if (system != 0u && system == ray.ObservationSystem) return;
    vec4 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin : ray.Event;
    vec4 originLow = ray.FlatLine.Valid ? ray.FlatLine.OriginLow : ray.EventLow;
    vec4 previous = ray.Event, previousLow = ray.EventLow;
    WorldObservationBinding binding = WorldPrepareObservationBinding(domain, WorldReadDomain(domain));
    WorldBindObservationEvent(binding, origin, originLow, ray.Momentum, ray.Event, ray.EventLow);
    // 仅平移时间标签；空间路径和四动量不变，平直锚点仍描述同一入射光线。
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, -previous.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, -previousLow.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, ray.Event.w));
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, vec4(0.0, 0.0, 0.0, ray.EventLow.w));
    ray.ObservationSystem = WorldObservationSystem = system;
}

void TraceWorldDomain(int domain, inout WorldRay ray)
{
    ResetPhotonFilter();
    TransportDomain = domain;
    WorldBindDomainRay(domain, ray);
    SetWorldBlackHoleChart(domain, ray.Event, ray.EventLow);
    ray.Event = TransportToLocal * WorldDifference(ray.Event, ray.EventLow, TransportReference, TransportReferenceLow);
    ray.EventLow = vec4(0.0);
    ray.Momentum = TransportToLocal * ray.Momentum;
    ray.FlatLine.Origin = TransportToLocal * WorldDifference(ray.FlatLine.Origin, ray.FlatLine.OriginLow, TransportReference, TransportReferenceLow);
    ray.FlatLine.OriginLow = vec4(0.0);
    ray.FlatLine.Momentum = TransportToLocal * ray.FlatLine.Momentum;
    WorldCompactSourceSample compact;
    bool hasCompactSource = PrepareWorldCompactSource(domain, ray, compact);
    if (!hasCompactSource || compact.Blend < 1.0)
        TraceWorldLocalSource(domain, ray);
    if (hasCompactSource)
    {
        ray.Radiance = mix(ray.Radiance, compact.Radiance, compact.Blend);
        ray.Transmittance = mix(ray.Transmittance, compact.Transmittance, compact.Blend);
        ray.Event = compact.Event;
        ray.Momentum = compact.Momentum;
        ray.Status = 1;
        ray.FlatLine = compact.FlatLine;
    }
    ResetPhotonFilter();
    vec4 localExit = TransportToWorld * ray.Event;
    ray.Event = TransportReference;
    ray.EventLow = TransportReferenceLow;
    WorldAddOffset(ray.Event, ray.EventLow, localExit);
    ray.Momentum = TransportToWorld * ray.Momentum;
    vec4 localOrigin = TransportToWorld * ray.FlatLine.Origin;
    ray.FlatLine.Origin = TransportReference;
    ray.FlatLine.OriginLow = TransportReferenceLow;
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, localOrigin);
    ray.FlatLine.Momentum = TransportToWorld * ray.FlatLine.Momentum;
    if (ray.FlatLine.Valid && ray.Status == 1)
    {
        ray.Momentum = ray.FlatLine.Momentum;
    }
    TransportReference = vec4(0.0);
    TransportReferenceLow = vec4(0.0);
    TransportToLocal = mat4(1.0);
    TransportToWorld = mat4(1.0);
    TransportLocal = false;
}



#ifndef NPGS_WORLD_LOCAL_KIND
WorldRay TraceWorldScene(WorldRay ray, int initialDomain)
{
    if (ray.Status != 1)
    {
        return ray;
    }
    int departedDomain = 0;
    for (int traversal = 0; traversal < 2; ++traversal)
    {
        float distance, distanceLow;
        int domain = traversal == 0 ? initialDomain : 0;
        if (domain == 0)
        {
            domain = WorldNextDomain(ray, departedDomain, distance, distanceLow);
            if (domain == 0)
            {
                break;
            }
            vec4 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin : ray.Event;
            vec4 momentum = ray.FlatLine.Valid ? ray.FlatLine.Momentum : ray.Momentum;
            vec4 originLow = ray.FlatLine.Valid ? ray.FlatLine.OriginLow : ray.EventLow;
            vec4 entry, entryLow;
            WorldLineEvent(origin, originLow, -momentum / momentum.w, distance, entry, entryLow);
            WorldAddOffset(entry, entryLow, -distanceLow * momentum / momentum.w);
            if (WorldConsumeSegment(ray.Event, ray.EventLow, entry, entryLow, ray.Momentum, ray))
            {
                return ray;
            }
            ray.Event = entry;
            ray.EventLow = entryLow;
        }
        if (ray.FirstObject == 0)
        {
            ray.FirstObject = domain;
        }
        TraceWorldDomain(domain, ray);
        ++ray.Crossings;
        if (ray.Status != 1 || all(lessThanEqual(ray.Transmittance, vec3(0.0))))
        {
            return ray;
        }
        // 刚离开的域只接受下一入射根，不把边界插值残差误作“起点已在域内”。
        // 经过另一个域后即更新此标记，折回时仍可重新进入原域。
        departedDomain = domain;
        WorldAddOffset(ray.Event, ray.EventLow, -0.01 * ray.Momentum / ray.Momentum.w);
    }
    float nextDistance;
    if (ray.Crossings == 2 && WorldNextDomain(ray, departedDomain, nextDistance) != 0)
    {
        ray.Status = 2;
    }
    return ray;
}
#endif

#endif

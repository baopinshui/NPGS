#ifndef NPGS_WORLD_SKY_DATA
#define NPGS_WORLD_SKY_DATA

#include "WorldScene_catalog_data.glsl"

#include "WorldSky_nodes.glsl"
#include "Common/WorldSkyGrid.h"

// 偏移从 -相机宇宙号开始，每向过去跨一层加一。仅天空读出按三层循环。
int WorldSkyUniverse(int offset)
{
    int remainder = abs(offset) % 3;
    return offset > 0 && remainder != 0 ? 3 - remainder : remainder;
}

float WorldSingleOverlayScale()
{
    return CatalogHeader.z != 0u ? exp2(26.58) : 1.0;
}

// 单洞核心只记录标量消光。在出口展开各通道，保留前景累积的 RGB 透射率。
vec3 WorldSingleTransmission(float t)
{
    return vec3(t, pow(t, 1.6), pow(t, 2.5));
}

bool WorldExtendedSky(int side, int offset)
{
    if (CatalogHeader.z == 2u || (CatalogHeader.z == 0u && CatalogHeader.x != 0u)) return side < 0;
    return side < 0 || offset != 0;
}

// 同一出口的星光共用线性滤镜，可先合并点源和光束矩，再对源辐射作一次着色。
vec3 WorldSkyEmission(vec3 emission, int offset)
{
    if (offset == 0) return emission;
    int universe = WorldSkyUniverse(offset);
    if (universe == 0) return emission;
    return emission * (universe == 1 ? vec3(0.25, 1.0, 0.25) : vec3(0.25, 0.25, 1.0));
}

float WorldSkyShift(float observerEnergy, float sourceEnergy, int energySign)
{
    // 限幅同时作用于谱色和四次方亮度，不改写延拓出口的四动量。
    if (energySign != 0)
    {
        float limit = Scene.BackgroundShiftMax;
        return clamp(observerEnergy / max(abs(sourceEnergy), 1e-14), 1.0 / limit, limit);
    }
    return clamp(observerEnergy / max(abs(sourceEnergy), 1e-20), 0.01, 100.0);
}

vec3 WorldSkyEnergyColor(vec3 color, int energySign)
{
    if (energySign >= 0) return color;
    float high = max(color.r, max(color.g, color.b));
    float low = min(color.r, min(color.g, color.b));
    return vec3(high + low) - color;
}

vec3 WorldSkyBackgroundLight(vec3 light, int energySign)
{
    float gain = CatalogHeader.z == 2u ? Scene.BackgroundBrightness : 1.0;
    return gain * WorldSkyEnergyColor(light, energySign);
}

struct WorldSkySource
{
    CatalogStar Star;
    vec3 PositionLow;
    uint Reserved;
    uvec4 PositionWords[3];
};

layout(std430, set = 0, binding = 11) readonly buffer WorldSkySources
{
    vec4 SkyGridLimits[2]; // 排除缓存所属黑洞后的最近距离、最大角半径。
    uint SkyGridRoots[NPGS_SKY_GRID_WORDS];
    WorldSkySource SkySources[];
};

// Form the displacement in index units before rounding away either anchor's low part.
vec3 WorldSkyAnchorOffset(vec3 origin, vec3 originLow)
{
    precise vec3 scaled = origin / SkyAnchorHigh.w;
    vec3 remainder = fma(-scaled, vec3(SkyAnchorHigh.w), origin) + originLow;
    return (scaled - SkyAnchorHigh.xyz) + (remainder / SkyAnchorHigh.w - SkyAnchorLow.xyz);
}

vec3 WorldSkyEventOffset(vec4 event, vec4 low)
{
    WorldAddOffset(event, low, -Scene.CameraEvent);
    return WorldSkyAnchorOffset(event.xyz, low.xyz);
}

void WorldSkyRootPosition(uint index, out vec3 high, out vec3 low)
{
    WorldSkySource source = SkySources[index];
    if (CatalogHeader.z == 2u)
    {
        high = source.Star.PositionRadius.xyz * SkyAnchorHigh.w;
        low = fma(source.Star.PositionRadius.xyz, vec3(SkyAnchorHigh.w), -high)
            + source.PositionLow * SkyAnchorHigh.w;
        return;
    }
    if (!CatalogAddReference(source.Star.Motion, high, low))
        CatalogRelativePosition(source.PositionWords, high, low);
    vec3 scaled = high * SkyAnchorHigh.w;
    low = fma(high, vec3(SkyAnchorHigh.w), -scaled) + low * SkyAnchorHigh.w;
    high = scaled;
}

CatalogStar WorldSkyRootStar(uint index)
{
    WorldSkySource source = SkySources[index];
    CatalogStar star = source.Star;
    vec3 high, low;
    WorldSkyRootPosition(index, high, low);
    star.PositionRadius.xyz = high + low;
    star.PositionRadius.w *= SkyAnchorHigh.w;
    star.Properties.z *= SkyAnchorHigh.w;
    return star;
}

CatalogStar WorldSkyStar(uint index)
{
    if (CatalogHeader.z == 2u) return WorldSkyRootStar(index);
    return CatalogObserved(WorldSkyRootStar(index), vec3(0.0), 0.0);
}

// 窄相位与材质直接读入射事件相对源的位置，不把源恢复成大坐标后再求差。
CatalogStar WorldSkyStarRelative(uint index, vec3 origin, vec3 originLow, float time, float angle)
{
    CatalogStar star = SkySources[index].Star;
    if (CatalogHeader.z != 2u)
    {
        CatalogTouch(star);
        CatalogObservationReady(star.Observation);
    }
    vec3 high, low;
    WorldSkyRootPosition(index, high, low);
    star.PositionRadius.xyz = WorldDifference(vec4(high, 0.0), vec4(low, 0.0),
        vec4(origin, 0.0), vec4(originLow, 0.0)).xyz;
    star.PositionRadius.w *= SkyAnchorHigh.w;
    star.Properties.z *= SkyAnchorHigh.w;
    if (CatalogHeader.z == 2u) return star;
    star = CatalogRepresentCompact(star);
    if (star.Motion != 0u)
    {
        CatalogMotion motion = CatalogMotions[star.Motion];
        if (motion.Timing.w == 0.0 && motion.Timing.z < 0.125 * angle
            * max(0.0, WorldLength(star.PositionRadius.xyz) - motion.Timing.z)) return star;
    }
    return CatalogResolveObserved(star, vec3(0.0), time);
}

CatalogStar WorldSkyStarAt(uint index, vec3 origin, float time, float angle)
{
    CatalogStar star = WorldSkyStarRelative(index, origin, vec3(0.0), time, angle);
    star.PositionRadius.xyz += origin;
    return star;
}

CatalogStar WorldSkyStarAt(uint index, vec3 origin, float time)
{
    return WorldSkyStarAt(index, origin, time, 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y);
}
int WorldSingleMethod(int domain)
{
    if (domain >= WorldCatalogDomainBase)
    {
        CatalogStar star = SkySources[domain - WorldCatalogDomainBase].Star;
        return WorldCatalogMethod(star);
    }
    return domain > 0 ? Scene.Domains[domain - 1].Method : 0;
}

int WorldSingleContent(int domain)
{
    return domain >= WorldCatalogDomainBase ? WorldCatalogContent(SkySources[domain - WorldCatalogDomainBase].Star)
        : domain > 0 ? Scene.Domains[domain - 1].Content : 0;
}

float WorldSingleBoundary(float mass, vec3 spin, int domain)
{
    float radius = 2.0 * WorldFadeRadiusRs() * mass;
    // 分离变量保持径向淡出，过渡球包住其最外层 BL 椭球。
    return WorldSingleMethod(domain) == 1 ? sqrt(radius * radius + dot(spin, spin)) : radius;
}

uint WorldDomainJointSlot(int handle)
{
    uint motion = SkySources[handle - WorldCatalogDomainBase].Star.Motion;
    return floatBitsToUint(CatalogMotions[motion].Padding.x);
}

WorldBinaryData WorldReadBinaryClock(int handle)
{
    if (handle < WorldCatalogDomainBase) return Scene.Domains[handle - 1].Binary;
    WorldBinaryData clock = CatalogJointMotions[WorldDomainJointSlot(handle)].Binary;
    clock.OrbitFilter = Scene.BinaryOrbitFilter;
    clock.MotionTimeOffset = Scene.CameraEvent.w - Scene.FrameTime;
    clock.ConicRange.z -= clock.MotionTimeOffset;
    clock.MergerTime -= clock.MotionTimeOffset;
    return clock;
}

vec4 WorldReadPairOrientation(int handle)
{
    if (handle < WorldCatalogDomainBase) return Scene.Domains[handle - 1].Orientation;
    return CatalogJointMotions[WorldDomainJointSlot(handle)].Orientation;
}

// 常驻小包与流送目录只是存储适配；后续分派不再解释句柄编号。
WorldDomain WorldReadDomain(int handle)
{
    if (handle < WorldCatalogDomainBase)
    {
        WorldDomain object = Scene.Domains[handle - 1];
        return object;
    }
    uint index = uint(handle - WorldCatalogDomainBase);
    CatalogStar star = WorldSkyRootStar(index);
    WorldDomain object;
    vec3 high, low;
    WorldSkyRootPosition(index, high, low);
    WorldSplitAdd(vec4(Scene.CameraEvent.xyz, 0.0), vec4(high, 0.0), object.Center, object.CenterLow);
    WorldAddOffset(object.Center, object.CenterLow, vec4(low, 0.0));
    object.Velocity = vec4(0.0);
    object.Mass = 0.5 * star.Properties.z;
    object.ChargeSquared = 0.0;
    object.Spin = vec4(star.SpinAxis.xyz * (star.Properties.y * object.Mass), 0.0);
    object.Orientation = vec4(0.0, 0.0, 0.0, 1.0);
    object.Motion = star.Motion != 0u ? WorldHierarchicalMotion : WorldInertialMotion;
    object.Member = int(star.Motion);
    object.OrbitMajor = object.OrbitMinor = object.OrbitPhase = vec4(0.0);
    object.Material = WorldCatalogMaterial(star);
    object.AnimationClock = CatalogAnimationClock(star);
    object.Method = WorldSingleMethod(handle);
    object.Content = WorldSingleContent(handle);
    object.Active = object.Mass > 0.0 ? 1 : 0;
    object.Reserved = int(star.ObjectId);
    object.Binary = WorldBinaryData(vec4(0.0), vec4(0.0), vec4(0.0), vec4(0.0), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, vec2(0.0),
        vec2(0.0), 0.0, 0.0, vec2(0.0), 0.0, 0.0, 0.0, 0.0, 0.0, ~0u, vec4(0.0), vec4(0.0), vec4(0.0), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        uint slot = WorldDomainJointSlot(handle);
        CatalogJointMotion joint = CatalogJointMotions[slot];
        int stage = CatalogJointStage(slot, WorldFadeRadiusRs());
        bool first = CatalogMotions[star.Motion].Padding.y > 0.0;
        object.Binary = WorldReadBinaryClock(handle);
        object.Orientation = joint.Orientation;
        object.Reserved = int(stage == 0 ? star.ObjectId : joint.Sources.x);
        object.Mass = stage == 0 ? (first ? joint.Binary.PrimaryMass : joint.Binary.SecondaryMass)
            : stage == 4 ? joint.Binary.RemnantMass : joint.Binary.TotalMass;
        float charge = stage == 0 ? object.Mass * (first ? joint.Binary.PrimaryCharge : joint.Binary.SecondaryCharge)
            : joint.Binary.PrimaryCharge * joint.Binary.PrimaryMass + joint.Binary.SecondaryCharge * joint.Binary.SecondaryMass;
        object.ChargeSquared = charge * charge;
        object.Spin = stage == 0 ? (first ? joint.Binary.PrimarySpin : joint.Binary.SecondarySpin) : vec4(0.0);
        object.Motion = stage == 0 ? WorldBinaryMemberMotion : WorldBinaryMotion;
        object.Member = stage == 0 ? (first ? 1 : 2) : 0;
        object.Active = object.Mass > 0.0 ? 1 : 0;
        if (stage == 4)
        {
            object.Motion = WorldInertialMotion;
            vec4 q = joint.Orientation;
            vec3 velocity = joint.KickVelocity.xyz;
            vec3 center = joint.LengthScale * joint.MergerCenter.xyz - joint.MergerTime * velocity;
            vec3 spin = joint.Binary.RemnantMass * joint.Binary.FinalSpin.xyz;
            velocity += 2.0 * cross(q.xyz, cross(q.xyz, velocity) + q.w * velocity);
            center += 2.0 * cross(q.xyz, cross(q.xyz, center) + q.w * center);
            spin += 2.0 * cross(q.xyz, cross(q.xyz, spin) + q.w * spin);
            WorldAddOffset(object.Center, object.CenterLow, vec4(center, 0.0));
            object.Velocity = vec4(velocity, 0.0);
            object.Spin = vec4(spin, 0.0);
        }
    }
    return object;
}

int WorldCatalogDomainHandle(uint source)
{
    CatalogStar star = SkySources[source].Star;
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        uint slot = floatBitsToUint(CatalogMotions[star.Motion].Padding.x);
        if (CatalogJointStage(slot, WorldFadeRadiusRs()) != 0 && CatalogJointMotions[slot].UnitScale > 0.0)
            source = CatalogJointMotions[slot].Sources.y;
    }
    return int(source) + WorldCatalogDomainBase;
}

uint WorldDomainCatalogSource(int domain)
{
    if (domain >= WorldCatalogDomainBase) return uint(domain - WorldCatalogDomainBase);
    if (domain <= 0) return 0xffffffffu;
    uint source = Scene.CatalogSources[domain - 1];
    // 在途天空可早于目录追加；就绪后同一行自动可用，不扫描或改变对象身份。
    return source < uint(SkySources.length())
        && SkySources[source].Star.ObjectId == uint(Scene.Domains[domain - 1].Reserved)
        ? source : 0xffffffffu;
}

bool WorldCompactSourcesEmit()
{
    if (CatalogMaterialLimits.y != 0.0) return true;
    if (SkyDimensions.y < SkyDimensions.x && any(greaterThan(SkyNodes[SkyDimensions.y].Flux.rgb, vec3(0.0)))) return true;
    return SkyDimensions.w != 0xffffffffu && any(greaterThan(SkyNodes[SkyDimensions.w].Flux.rgb, vec3(0.0)));
}

int WorldDomainKind(int handle)
{
    if (handle == 0) return -1;
    WorldDomain object = WorldReadDomain(handle);
    if (object.Active == 0) return -1;
    if (object.Motion == WorldBinaryMotion) return 2;
    return object.Method == 1 ? 3 : 0;
}

void WorldDomainOffset(WorldDomain object, float time, out vec3 offset, out vec3 velocity)
{
    if (object.Motion == WorldHierarchicalMotion)
    {
        CatalogOrbitState(uint(object.Member), time, offset, velocity);
        return;
    }
    if (object.Motion == WorldKeplerMotion)
    {
        time -= round(time / object.OrbitPhase.y) * object.OrbitPhase.y;
        CatalogKeplerDelta(object.OrbitMajor, object.OrbitMinor, object.OrbitPhase.x,
            object.OrbitPhase.zw, time, offset, velocity);
        return;
    }
    velocity = object.Velocity.xyz;
    offset = time * velocity;
}

void WorldDomainCenter(WorldDomain object, vec4 event, vec4 eventLow,
    out vec4 center, out vec4 centerLow, out vec3 velocity)
{
    center = object.Center;
    centerLow = object.CenterLow;
    velocity = object.Velocity.xyz;
    if (object.Motion == WorldInertialMotion)
        WorldMoveCenter(center, centerLow, velocity, event.w, eventLow.w, Scene.FrameTime);
    else
    {
        vec3 offset;
        WorldDomainOffset(object, (event.w - Scene.FrameTime) + eventLow.w, offset, velocity);
        WorldAddOffset(center, centerLow, vec4(offset, 0.0));
    }
}

uint WorldDomainSystem(int domain)
{
    if (domain >= WorldCatalogDomainBase)
        return CatalogObservations[SkySources[domain - WorldCatalogDomainBase].Star.Observation].System;
    uint joint = Scene.Domains[domain - 1].Binary.CatalogJoint;
    if (joint != 0xffffffffu) return CatalogJointMotions[joint].Sources.x;
    if (Scene.Domains[domain - 1].Motion == WorldHierarchicalMotion)
        return CatalogObservations[CatalogMotions[uint(Scene.Domains[domain - 1].Member)].Observation].System;
    return uint(Scene.Domains[domain - 1].Reserved);
}

void WorldSystemReference(WorldDomain object, out vec4 center, out vec4 low)
{
    center = object.Center;
    low = object.CenterLow;
    if ((object.Motion == WorldBinaryMotion || object.Motion == WorldBinaryMemberMotion)
        && object.Binary.CatalogJoint != 0xffffffffu)
    {
        CatalogJointMotion joint = CatalogJointMotions[object.Binary.CatalogJoint];
        if (object.Motion == WorldBinaryMemberMotion)
        {
            WorldAddOffset(center, low, joint.ObservationMembers[object.Member - 1]);
            WorldAddOffset(center, low, joint.ObservationMembersLow[object.Member - 1]);
        }
        else
        {
            WorldAddOffset(center, low, joint.ObservationCenter);
            WorldAddOffset(center, low, joint.ObservationCenterLow);
        }
    }
}

struct WorldObservationBinding
{
    vec4 Center;
    vec4 CenterLow;
    bool Required;
};

WorldObservationBinding WorldPrepareObservationBinding(int domain, WorldDomain object)
{
    WorldObservationBinding binding;
    binding.Required = WorldObservationSystem == 0u || WorldObservationSystem != WorldDomainSystem(domain);
    binding.Center = binding.CenterLow = vec4(0.0);
    if (binding.Required) WorldSystemReference(object, binding.Center, binding.CenterLow);
    return binding;
}

// 直接在最近点附近读出 D-s。时间只在独立系统入口绑定，域内积分不调用此函数。
void WorldBindObservationEvent(WorldObservationBinding binding, vec4 origin, vec4 originLow, vec4 momentum,
    inout vec4 event, inout vec4 eventLow)
{
    if (!binding.Required) return;
    vec4 center = binding.Center, centerLow = binding.CenterLow;
    vec3 relative = WorldDifference(center, centerLow, origin, originLow).xyz;
    vec3 entry = WorldDifference(event, eventLow, center, centerLow).xyz;
    float norm = WorldLength(momentum.xyz);
    vec3 direction = -momentum.xyz / norm;
    float distance = WorldLength(relative);
    float along = dot(relative, direction);
    float impact = WorldLength(cross(entry, direction));
    float correction = along >= 0.0 && distance > 0.0
        ? impact * (impact / distance) / (1.0 + along / distance) : distance - along;
    float localTime = correction - dot(entry, direction);
    vec4 high, low;
    WorldSplitAdd(vec4(0.0, 0.0, 0.0, Scene.FrameTime), vec4(0.0, 0.0, 0.0, localTime), high, low);
    event.w = high.w;
    eventLow.w = low.w;
}

#endif

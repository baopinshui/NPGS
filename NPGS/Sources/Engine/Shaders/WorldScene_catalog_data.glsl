#ifndef NPGS_CATALOG_DATA
#define NPGS_CATALOG_DATA

#include "WorldScene_parameters.glsl"

struct CatalogNode
{
    vec3 Minimum;
    uint End;
    vec3 Maximum;
    int Star;
};

struct CatalogStar
{
    vec4 PositionRadius;
    vec4 RadianceTemperature;
    vec3 Properties;
    uint SystemPhotometry;
    uint SurfaceIndex;
    float GiantClockRatio;
    uint Motion;
    uint ObjectId;
    vec4 SpinAxis;
    uint Observation;
    float EventTime;
    uint Reserved1, Reserved2;
};

#include "WorldCatalog_motion.glsl"

layout(std430, set = 0, binding = 4) readonly buffer CatalogNodes
{
    uvec4 CatalogHeader;
    CatalogNode CatalogTree[];
};
#ifdef NPGS_CATALOG_WRITE
layout(std430, set = 0, binding = 5) buffer CatalogStars
#else
layout(std430, set = 0, binding = 5) readonly buffer CatalogStars
#endif
{
    CatalogStar CatalogObjects[];
};

struct WorldDenseSurface
{
    float Radius;
    float Temperature;
    float PhysicalSpinA;
    float ApparentRadius;
};

struct CatalogMaterial
{
    WorldSingleMaterial Material;
    vec4 DiskMean[9];
    WorldDenseSurface Surface;
    vec4 SurfaceMean[9];
    int Method, Content;
    uint Owner, Reserved;
    vec4 AnimationEpoch;
};

layout(std430, set = 0, binding = 15) readonly buffer CatalogMaterialBuffer
{
    vec4 CatalogMaterialLimits;
    CatalogMaterial CatalogMaterials[];
};

uint WorldCatalogOwner(CatalogStar star)
{
    return WorldHasCompactSpacetime(int(star.Properties.x))
        ? CatalogMaterials[uint(star.RadianceTemperature.w) - 1u].Owner : star.ObjectId;
}

uint WorldCatalogMaterialIndex(CatalogStar star)
{
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        CatalogMotion motion = CatalogMotions[star.Motion];
        uint slot = floatBitsToUint(motion.Padding.x);
        int stage = CatalogJointStage(slot, WorldFadeRadiusRs());
        uint base = CatalogJointMotions[slot].Sources.w;
        if (stage != 0 && base != 0u)
            return base - 1u + (stage == 4 ? 2u : motion.Padding.y > 0.0 ? 0u : 1u);
    }
    return uint(star.RadianceTemperature.w) - 1u;
}

vec4 CatalogAnimationClock(CatalogStar star)
{
    vec2 delay = CatalogObservationDelay(star);
    if (WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        vec4 clock = CatalogMaterials[WorldCatalogMaterialIndex(star)].AnimationEpoch;
        if (clock.w != 0.0)
        {
            double epoch = (double(clock.x) + double(delay.x)) + (double(clock.y) + double(delay.y));
            float high = float(epoch);
            return vec4(high, float(epoch - double(high)), clock.zw);
        }
    }
    uint hash = star.ObjectId + 0x9e3779b9u;
    hash = (hash ^ (hash >> 16u)) * 0x7feb352du;
    hash = (hash ^ (hash >> 15u)) * 0x846ca68bu;
    hash ^= hash >> 16u;
    return vec4(delay, 32.0 + 96.0 * float(hash >> 8u) / 16777216.0, 1.0);
}

// 致密源保存独立材质表索引；表面温度与自转周期不再混入盘参数。
WorldSingleMaterial WorldCatalogMaterial(CatalogStar star)
{
    return CatalogMaterials[WorldCatalogMaterialIndex(star)].Material;
}

int WorldCatalogPolicyIndex(CatalogStar star)
{
    CatalogMotion motion = CatalogMotions[star.Motion];
    uint slot = floatBitsToUint(motion.Padding.x);
    return CatalogJointStage(slot, WorldFadeRadiusRs()) == 0 ? (motion.Padding.y > 0.0 ? 1 : 2) : 0;
}

int WorldCatalogMethod(CatalogStar star)
{
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
        return CatalogJointMotions[floatBitsToUint(CatalogMotions[star.Motion].Padding.x)].Methods[WorldCatalogPolicyIndex(star)];
    return CatalogMaterials[uint(star.RadianceTemperature.w) - 1u].Method;
}

int WorldCatalogContent(CatalogStar star)
{
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        CatalogMotion motion = CatalogMotions[star.Motion];
        uint slot = floatBitsToUint(motion.Padding.x);
        int stage = CatalogJointStage(slot, WorldFadeRadiusRs());
        if (stage == 4 && motion.Padding.y < 0.0) return 0;
        return CatalogJointMotions[slot].Contents[stage == 0 ? (motion.Padding.y > 0.0 ? 1 : 2) : 0];
    }
    return CatalogMaterials[uint(star.RadianceTemperature.w) - 1u].Content;
}

float WorldCatalogGravityRadius(CatalogStar star)
{
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        uint slot = floatBitsToUint(CatalogMotions[star.Motion].Padding.x);
        int stage = CatalogJointStage(slot, WorldFadeRadiusRs());
        if (stage == 2 || stage == 3) return 2.0 * CatalogJointMotions[slot].Binary.TotalMass;
    }
    return star.Properties.z;
}

float WorldCatalogCompactRadius(CatalogStar star)
{
    CatalogMaterial source = CatalogMaterials[WorldCatalogMaterialIndex(star)];
    float disk = (WorldCatalogContent(star) & 1) != 0 ? WorldCompactRadius(source.Material) : 0.0;
    return max(disk, source.Surface.ApparentRadius);
}

vec4 WorldCatalogDiskMean(CatalogStar star, float cosine)
{
    uint source = WorldCatalogMaterialIndex(star);
    float angle = clamp(cosine, 0.0, 1.0) * 8.0;
    uint index = min(uint(angle), 7u);
    vec4 disk = (WorldCatalogContent(star) & 1) != 0
        ? mix(CatalogMaterials[source].DiskMean[index], CatalogMaterials[source].DiskMean[index + 1u], angle - float(index)) : vec4(0.0);
    float fullRadius = max(WorldCompactRadius(CatalogMaterials[source].Material),
        CatalogMaterials[source].Surface.ApparentRadius);
    float radius = WorldCatalogCompactRadius(star);
    vec4 surface = mix(CatalogMaterials[source].SurfaceMean[index],
        CatalogMaterials[source].SurfaceMean[index + 1u], angle - float(index));
    return radius > 0.0 ? (disk + surface)
        * (fullRadius * fullRadius / (radius * radius)) : vec4(0.0);
}

float WorldCatalogMaximumDiskRadius()
{
    return CatalogMaterialLimits.x;
}

#endif

#ifndef NPGS_CATALOG_BUFFERS
#define NPGS_CATALOG_BUFFERS

#include "WorldScene_catalog_data.glsl"
#include "WorldSystemPhotometry.glsl"

struct CatalogResident
{
    CatalogStar Star;
    vec3 PositionLow;
    uint Page;
    uvec4 PositionWords[3];
};

struct CatalogPage
{
    vec3 AnchorHigh;
    uint Pinned;
    vec3 AnchorLow;
    uint Visible;
    uvec4 Range;
};

layout(std430, set = 0, binding = 6) readonly buffer CatalogFrameBuffer
{
    uvec4 CatalogDimensions; // 详细槽、紧凑远景槽、工作容量、系统测光槽。
    vec4 CatalogPhotometry;
    uvec4 CatalogOptions;
    vec4 CatalogIndexOffset;
    CatalogPage CatalogPages[];
};

layout(std430, set = 0, binding = 7) readonly buffer CatalogResidentBuffer
{
    CatalogResident CatalogResidents[];
};

struct CatalogDrawState
{
    float RepresentationWeight;
    uint Type;
    uint Gravity;
    uint Active;
};

struct CatalogWorkItem
{
    uvec4 Indices; // 三种绘制列表及引力候选，共用运行时槽容量。
    CatalogDrawState State;
    vec4 Bounds;
};

layout(std430, set = 0, binding = 8) buffer CatalogWorkBuffer
{
    uvec4 CatalogDraw[3];
    uvec4 CatalogCounts;
    CatalogWorkItem CatalogWork[];
};

// 六面体方向索引：每个距离层有 64²..1² 七层网格，源只在每层插入一次。
const uint CatalogFaceCells = 5461u;
const uint CatalogBandCells = 6u * CatalogFaceCells;
const uint CatalogHeadCount = 64u * CatalogBandCells;
layout(std430, set = 0, binding = 9) buffer CatalogDirectionBuffer
{
    uvec2 CatalogBands;
    uint CatalogBandRadius[64];
    uint CatalogHeads[2097024];
    uint CatalogNext[];
};

uint CatalogLevelOffset(uint level)
{
    return (4096u - (4096u >> (2u * level))) * 4u / 3u;
}

void CatalogCubeCoordinate(vec3 position, out uint face, out vec2 uv)
{
    vec3 a = abs(position);
    if (a.x >= a.y && a.x >= a.z)
    {
        face = position.x >= 0.0 ? 0u : 1u;
        uv = position.yz / a.x;
    }
    else if (a.y >= a.z)
    {
        face = position.y >= 0.0 ? 2u : 3u;
        uv = position.xz / a.y;
    }
    else
    {
        face = position.z >= 0.0 ? 4u : 5u;
        uv = position.xy / a.z;
    }
}

vec3 CatalogFaceVector(vec3 v, uint face)
{
    vec3 result = face < 2u ? v.yzx : face < 4u ? v.xzy : v;
    result.z *= (face & 1u) == 0u ? 1.0 : -1.0;
    return result;
}

vec3 CatalogPositionMeters(CatalogResident source)
{
    vec3 high, low;
    if (!CatalogAddReference(source.Star.Motion, high, low))
        CatalogRelativePosition(source.PositionWords, high, low);
    return high + low;
}

float CatalogDistance(vec3 position)
{
    return WorldLength(position);
}

bool CatalogPageAggregated(uint pageIndex)
{
    CatalogPage page = CatalogPages[pageIndex];
    if (page.Pinned != 0u) return false;
    CatalogResident proxy = CatalogResidents[page.Range.x + 256u];
    float distance = CatalogDistance(CatalogPositionMeters(proxy) - CatalogIndexOffset.xyz);
    return proxy.Star.PositionRadius.w < 0.1 * sqrt(CatalogPhotometry.z) * distance;
}

#endif

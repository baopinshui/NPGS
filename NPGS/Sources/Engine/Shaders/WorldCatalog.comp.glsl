#version 450
#pragma shader_stage(compute)
#define NPGS_CATALOG_WRITE
#define NPGS_VERTEX_SOURCE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldCatalog_buffers.glsl"
#include "Materials/PlanetData.glsl"

layout(local_size_x = 128) in;

void main()
{
    uint index = gl_GlobalInvocationID.x;
#if NPGS_CATALOG_PASS == 1
    if (index < CatalogHeadCount) CatalogHeads[index] = 0xffffffffu;
    if (index == 0u) CatalogBands = uvec2(0u);
    if (index < 64u) CatalogBandRadius[index] = 0u;
#elif NPGS_CATALOG_PASS == 2
    if (index >= CatalogDimensions.x) return;
    CatalogResident source = CatalogResidents[index];
    if (CatalogPages[CatalogResidents[(index / 257u) * 257u].Page].Range.z == 0u) return;
    uint local = index % 257u;
    if (local >= CatalogPages[CatalogResidents[(index / 257u) * 257u].Page].Range.y && local != 256u) return;
    bool aggregate = CatalogPageAggregated(CatalogResidents[(index / 257u) * 257u].Page);
    if (local == 256u ? !aggregate : aggregate && !WorldHasCompactSpacetime(int(source.Star.Properties.x))
        && source.Star.SystemPhotometry == 0u && int(source.Star.Properties.x) != 5) return;
    vec3 relative = CatalogPositionMeters(source) - CatalogIndexOffset.xyz;
    float distance = CatalogDistance(relative);
    if (!(distance > 0.0)) relative = vec3(0.0, 0.0, 1e-20);
    uint band = uint(clamp(floor(log2(max(distance, 1.0)) * 0.5), 0.0, 63.0));
    atomicOr(CatalogBands[band >> 5u], 1u << (band & 31u));
    float radius = source.Star.PositionRadius.w * 1.135;
    if (WorldHasCompactSpacetime(int(source.Star.Properties.x)))
        radius = source.Star.Properties.z * max(WorldCatalogCompactRadius(source.Star), WorldFadeRadiusRs());
    atomicMax(CatalogBandRadius[band], floatBitsToUint(asin(min(1.0, radius / max(distance, radius)))));
    uint face;
    vec2 uv;
    CatalogCubeCoordinate(relative, face, uv);
    for (uint level = 0u; level < 7u; ++level)
    {
        uint size = 64u >> level;
        uvec2 cell = uvec2(clamp(floor((uv * 0.5 + 0.5) * float(size)), vec2(0.0), vec2(size - 1u)));
        uint address = band * CatalogBandCells + face * CatalogFaceCells
            + CatalogLevelOffset(level) + cell.y * size + cell.x;
        CatalogNext[index * 7u + level] = atomicExchange(CatalogHeads[address], index);
    }
#else
    uint physicalCount = CatalogDimensions.x + CatalogDimensions.y;
    if (index >= physicalCount + CatalogDimensions.w) return;
    bool systemPoint = index >= physicalCount;
    bool unresolved = index >= CatalogDimensions.x && !systemPoint;
    CatalogPage page = CatalogPage(vec3(0.0), 0u, vec3(0.0), 1u, uvec4(0u));
    CatalogStar star;
    if (systemPoint)
    {
        uint slot = index - physicalCount;
        vec3 center = WorldSystemCenter(slot);
        float angle = sqrt(CatalogPhotometry.z);
        if (SystemPhotometries[slot].Identity.w == 0u
            || WorldSystemMergeWeight(slot, CatalogDistance(center), angle) == 0.0)
        {
            CatalogWork[index].State = CatalogDrawState(0.0, 0u, 0u, 0u);
            CatalogObjects[index].PositionRadius = vec4(0.0);
            return;
        }
        star.PositionRadius = vec4(center, SystemPhotometries[slot].CenterHighRadius.w);
        star.RadianceTemperature = vec4(DirectionalPhotometryIntensity(25u * slot,
            -WorldDirection(center)) / 3.14159265359, 0.0);
        star.Properties = vec3(4.0, 0.0, 0.0);
        star.SystemPhotometry = slot + 1u;
        star.SurfaceIndex = 0u;
        star.GiantClockRatio = 0.0;
        star.Motion = 0u;
        star.ObjectId = SystemPhotometries[slot].Identity.x;
        star.SpinAxis = vec4(0.0, 1.0, 0.0, 0.0);
        star.Observation = star.Reserved1 = star.Reserved2 = 0u;
        star.EventTime = 0.0;
    }
    else
    {
        page = CatalogPages[CatalogResidents[unresolved ? index : (index / 257u) * 257u].Page];
        if (!unresolved && (page.Range.z == 0u || (index % 257u >= page.Range.y && index % 257u != 256u)))
        {
            CatalogWork[index].State = CatalogDrawState(0.0, 0u, 0u, 0u);
            CatalogObjects[index].PositionRadius = vec4(0.0);
            return;
        }
        CatalogResident source = CatalogResidents[index];
        star = source.Star;
        star.PositionRadius.xyz = CatalogPositionMeters(source) * CatalogPhotometry.w;
        star.PositionRadius.w *= CatalogPhotometry.w;
        star.Properties.z *= CatalogPhotometry.w;
        star = CatalogObserved(star, vec3(0.0), 0.0);
    }
    bool activeHole = WorldCatalogOwner(star) == CatalogOptions.y;
    bool pinned = activeHole || (CatalogOptions.z != 0u && star.ObjectId == CatalogOptions.z);
    vec3 camera = WorldCameraVector(vec4(star.PositionRadius.xyz, -WorldLength(star.PositionRadius.xyz)));
    float pixelAngle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
    // 远景光量与详细页驻留互斥，亮度调度门槛不再删除可见辐射。
    bool visible = page.Visible != 0u || pinned;
    bool gravity = false;
    if (WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        gravity = 6.28318530718 * WorldCatalogGravityRadius(star) >= 0.1 * CatalogPhotometry.z * WorldLength(star.PositionRadius.xyz);
        visible = gravity || (visible && ((WorldCatalogContent(star) & 1) != 0 || int(star.Properties.x) == 3));
        if (gravity && !activeHole)
        {
            uint hole = atomicAdd(CatalogCounts.x, 1u);
            CatalogWork[hole].Indices.w = index;
        }
    }
    CatalogObjects[index] = star;
    float systemWeight = star.SystemPhotometry != 0u
        ? WorldSystemMergeWeight(star.SystemPhotometry - 1u,
            CatalogDistance(WorldSystemCenter(star.SystemPhotometry - 1u)), sqrt(CatalogPhotometry.z)) : 0.0;
    float representationWeight = systemPoint ? systemWeight : 1.0 - systemWeight;
    CatalogWork[index].State = CatalogDrawState(representationWeight, 0u, gravity ? 1u : 0u, 0u);
    bool aggregate = !systemPoint && !unresolved
        && CatalogPageAggregated(CatalogResidents[(index / 257u) * 257u].Page);
    bool proxy = !systemPoint && !unresolved && index % 257u == 256u;
    if (proxy ? !aggregate : aggregate && !WorldHasCompactSpacetime(int(star.Properties.x))
        && star.SystemPhotometry == 0u && int(star.Properties.x) != 5) return;
    if (activeHole && gravity)
    {
        CatalogObjects[index].PositionRadius.w = 0.0;
        return;
    }
    if (!visible) return;
    if (!systemPoint && representationWeight == 0.0) return;
    vec3 offset = star.PositionRadius.xyz;
    float bound = star.PositionRadius.w * (int(star.Properties.x) == 1 ? 1.135
        : int(star.Properties.x) == 5 && star.SurfaceIndex != 0u ? PlanetBoundRatio(star.SurfaceIndex - 1u) : 1.0);
    if (WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        if (gravity) return;
        if ((WorldCatalogContent(star) & 1) == 0 && int(star.Properties.x) != 3) return;
        bound = star.Properties.z * WorldCatalogCompactRadius(star);
    }
    float depth = -camera.z;
    float focal = 0.5 * Scene.Resolution.y / tan(0.5 * Scene.FovRadians);
    // 光锥位置的四标架投影是 Lipschitz 映射；包含整个球面，不用中心导数猜测边缘。
    vec3 margin = bound * vec3(length(Scene.CameraFrame[1].xyz) + abs(Scene.CameraFrame[1].w),
        length(Scene.CameraFrame[2].xyz) + abs(Scene.CameraFrame[2].w),
        length(Scene.CameraFrame[3].xyz) + abs(Scene.CameraFrame[3].w));
    if (depth + margin.z <= 0.0 && Scene.CausalSign < 0) return;
    vec4 bounds = vec4(vec2(0.0), Scene.Resolution);
    if (depth > margin.z && Scene.CausalSign < 0)
    {
        vec2 projected = vec2(camera.x, -camera.y);
        vec2 a = (projected - margin.xy) / (depth - margin.z);
        vec2 b = (projected - margin.xy) / (depth + margin.z);
        vec2 c = (projected + margin.xy) / (depth - margin.z);
        vec2 d = (projected + margin.xy) / (depth + margin.z);
        bounds = vec4(0.5 * Scene.Resolution + focal * min(min(a, b), min(c, d)) - 2.0,
            0.5 * Scene.Resolution + focal * max(max(a, b), max(c, d)) + 2.0);
    }
    bounds.xy = max(bounds.xy, vec2(0.0));
    bounds.zw = min(bounds.zw, Scene.Resolution);
    if (any(lessThanEqual(bounds.zw, bounds.xy))) return;
    CatalogWork[index].Bounds = bounds;
    float size = bound * focal / max(depth, bound);
    uint type = size >= 2.0 && !WorldHasCompactSpacetime(int(star.Properties.x)) ? 0u : 1u;
    CatalogWork[index].State.Type = type;
    CatalogWork[index].State.Active = 1u;
    if (type == 0u && (int(star.Properties.x) == 1 || int(star.Properties.x) == 5)) return;
    if (type == 0u && int(star.Properties.x) == 0) type = 2u;
    uint slot = atomicAdd(CatalogDraw[type].y, 1u);
    CatalogWork[slot].Indices[type] = index;
#endif
}

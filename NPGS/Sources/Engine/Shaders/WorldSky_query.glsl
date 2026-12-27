#ifndef NPGS_WORLD_SKY_QUERY
#define NPGS_WORLD_SKY_QUERY

#include "WorldCatalog_buffers.glsl"
#include "WorldSky_data.glsl"
#include "WorldSky_cache.glsl"
#include "Common/Spheroid.h"

struct WorldSkyQuery
{
    vec3 Direction;
    vec3 Origin;
    float OriginDistance;
    float Maximum;
    float Minimum;
    float Angle;
    float MinimumAngle;
    uint Next;
    uint End;
    uint Owner;
    bool Grid;
    float GridChord;
    uint GridType;
    uint OverflowType;
    uint GridFace;
    uvec2 GridFirst, GridLast, GridCell;
    bool GridHasCells;
    bool OverflowStarted;
    bool OverflowGrid;
    bool SurfacesOnly;
    bool DomainsOnly;
    bool Integrate;
};

uint WorldSkyNextOverflow(inout WorldSkyQuery query, bool includeHoles)
{
    if (!query.OverflowStarted)
    {
        query.OverflowStarted = true;
        query.OverflowGrid = false;
        query.GridHasCells = false;
    }
    for (;;)
    {
        if (query.GridHasCells)
        {
            uint address = NPGS_SKY_OVERFLOW_CELLS + query.GridType * NPGS_SKY_COARSE_CELLS
                + (query.GridFace - 1u) * 1024u + query.GridCell.y * 32u + query.GridCell.x;
            ++query.GridCell.x;
            if (query.GridCell.x > query.GridLast.x)
            {
                query.GridCell.x = query.GridFirst.x;
                ++query.GridCell.y;
            }
            query.GridHasCells = query.GridCell.y <= query.GridLast.y;
            uint root = SkyGridRoots[address];
            if (root != 0xffffffffu) return root;
            continue;
        }
        if (!query.OverflowGrid || query.GridFace == 6u)
        {
            query.OverflowGrid = false;
            if (query.OverflowType >= (includeHoles ? 2u : 1u)) return 0xffffffffu;
            query.GridType = query.OverflowType++;
            uint root = SkyGridRoots[NPGS_SKY_OVERFLOW_ROOTS + query.GridType];
            if (root == 0xffffffffu) continue;
            WorldSkyBounds node = WorldSkyHotNode(root);
            float nearest = node.Distance.x - query.OriginDistance;
            float extent = WorldSkyAngularExtent(node, query.OriginDistance);
            if (query.DomainsOnly)
                extent = max(extent, node.Distance.z * WorldFadeRadiusRs() / (1.135 * max(nearest, 1e-30)));
            query.GridChord = nearest > 0.0
                ? 2.0 * query.Angle + 2.0 * query.OriginDistance / nearest + 2.0 * extent + 4e-7 : 2.0;
            // 查询规模按格数控制；大视差或大光束仍完整遍历原子树。
            if (query.GridChord > 8.0 / 32.0) return root;
            query.GridFace = 0u;
            query.OverflowGrid = true;
        }
        vec3 direction = CatalogFaceVector(query.Direction, query.GridFace++);
        float chord = query.GridChord;
        if (direction.z + chord <= 0.0
            || max(abs(direction.x), abs(direction.y)) - direction.z > 1.41421356237 * chord) continue;
        vec2 lower = vec2(-1.0), upper = vec2(1.0);
        if (direction.z > chord)
        {
            vec2 a = (direction.xy - chord) / (direction.z - chord);
            vec2 b = (direction.xy - chord) / (direction.z + chord);
            vec2 c = (direction.xy + chord) / (direction.z - chord);
            vec2 d = (direction.xy + chord) / (direction.z + chord);
            lower = max(vec2(-1.0), min(min(a, b), min(c, d)));
            upper = min(vec2(1.0), max(max(a, b), max(c, d)));
        }
        if (any(greaterThan(lower, upper))) continue;
        query.GridFirst = uvec2(clamp(floor((lower * 0.5 + 0.5) * 32.0), vec2(0.0), vec2(31.0)));
        query.GridLast = uvec2(clamp(floor((upper * 0.5 + 0.5) * 32.0), vec2(0.0), vec2(31.0)));
        query.GridCell = query.GridFirst;
        query.GridHasCells = true;
    }
}

uint WorldSkyNextCell(inout WorldSkyQuery query, bool includeHoles)
{
    if (query.OverflowStarted) return WorldSkyNextOverflow(query, includeHoles);
    for (;;)
    {
        if (query.GridHasCells)
        {
            uint address = query.GridType * NPGS_SKY_FINE_CELLS + (query.GridFace - 1u) * 16384u
                + query.GridCell.y * 128u + query.GridCell.x;
            ++query.GridCell.x;
            if (query.GridCell.x > query.GridLast.x)
            {
                query.GridCell.x = query.GridFirst.x;
                ++query.GridCell.y;
            }
            query.GridHasCells = query.GridCell.y <= query.GridLast.y;
            uint root = SkyGridRoots[address];
            if (root != 0xffffffffu) return root;
            continue;
        }
        if (query.GridFace == 6u)
        {
            if (query.GridType == 1u || !includeHoles) return WorldSkyNextOverflow(query, includeHoles);
            query.GridType = 1u;
            query.GridFace = 0u;
        }
        vec3 direction = CatalogFaceVector(query.Direction, query.GridFace++);
        float chord = query.GridChord;
        if (direction.z + chord <= 0.0
            || max(abs(direction.x), abs(direction.y)) - direction.z > 1.41421356237 * chord) continue;
        vec2 lower = vec2(-1.0), upper = vec2(1.0);
        if (direction.z > chord)
        {
            vec2 a = (direction.xy - chord) / (direction.z - chord);
            vec2 b = (direction.xy - chord) / (direction.z + chord);
            vec2 c = (direction.xy + chord) / (direction.z - chord);
            vec2 d = (direction.xy + chord) / (direction.z + chord);
            lower = max(vec2(-1.0), min(min(a, b), min(c, d)));
            upper = min(vec2(1.0), max(max(a, b), max(c, d)));
        }
        if (any(greaterThan(lower, upper))) continue;
        query.GridFirst = uvec2(clamp(floor((lower * 0.5 + 0.5) * 128.0), vec2(0.0), vec2(127.0)));
        query.GridLast = uvec2(clamp(floor((upper * 0.5 + 0.5) * 128.0), vec2(0.0), vec2(127.0)));
        query.GridCell = query.GridFirst;
        query.GridHasCells = true;
    }
}

uint WorldSkyNextCell(inout WorldSkyQuery query)
{
    return WorldSkyNextCell(query, true);
}

WorldSkyQuery BeginWorldSkyQuery(vec3 anchorOffset, vec3 direction, float maximum, float angle,
    bool surfacesOnly, bool domainsOnly, bool integrate)
{
    WorldSkyQuery query;
    query.Direction = direction;
    query.Origin = anchorOffset;
    query.OriginDistance = CatalogDistance(query.Origin);
    query.Maximum = maximum / SkyAnchorHigh.w;
    query.Minimum = 0.0;
    query.Angle = angle;
    // 与现有有限源的标量帐篷过滤核一致；不缩小宽出射光束的积分支持域。
    query.MinimumAngle = angle;
    query.Next = domainsOnly ? SkyDimensions.y : 0u;
    query.End = SkyDimensions.x;
    query.Owner = WorldSkyOwner() != CatalogOptions.y ? SkyDimensions.w : 0xffffffffu;
    vec2 limits = SkyGridLimits[1].xy;
    limits.y = max(SkyGridLimits[1].w, domainsOnly ? limits.y * WorldFadeRadiusRs() / 1.135 : 0.0)
        + SkyGridLimits[1].z;
    if (!domainsOnly)
    {
        limits.x = min(limits.x, SkyGridLimits[0].x);
        limits.y = max(limits.y, SkyGridLimits[0].y + SkyGridLimits[0].z);
    }
    float nearest = limits.x - query.OriginDistance;
    query.GridChord = nearest > 0.0
        ? 2.0 * angle + 2.0 * (query.OriginDistance + limits.y * limits.x) / nearest + 4e-7 : 2.0;
    query.Grid = !surfacesOnly && query.GridChord < 0.0075;
    query.GridType = domainsOnly ? 1u : 0u;
    query.OverflowType = query.GridType;
    query.GridFace = 0u;
    query.GridHasCells = false;
    query.OverflowStarted = false;
    query.OverflowGrid = false;
    if (query.Grid) query.Next = query.End = 0u;
    query.SurfacesOnly = surfacesOnly;
    query.DomainsOnly = domainsOnly;
    query.Integrate = integrate;
    if (domainsOnly && nearest > 0.0
        && 6.28318530718 * (SkyGridLimits[1].y / 1.135) * limits.x / nearest
            < 0.1 * min(CatalogPhotometry.z, angle * angle))
    {
        // 该上界只覆盖网格内对象；大角范围子树仍按原域判据查询。
        uint overflow = SkyGridRoots[NPGS_SKY_OVERFLOW_ROOTS + 1u];
        query.Grid = false;
        query.Next = overflow != 0xffffffffu ? overflow : query.End;
        if (overflow != 0xffffffffu) query.End = WorldSkyHotNode(overflow).Links.x;
    }
    return query;
}

bool NextWorldSkySample(inout WorldSkyQuery query, out uint index, out bool integrated)
{
    if (SkyDimensions.z == 0u) return false;
    for (;;)
    {
        if (query.Next >= query.End)
        {
            uint root = query.Grid
                ? WorldSkyNextCell(query) : 0xffffffffu;
            if (root == 0xffffffffu)
            {
                if (query.Owner == 0xffffffffu) return false;
                root = query.Owner;
                query.Owner = 0xffffffffu;
                query.Grid = false;
            }
            query.Next = root;
            query.End = SkyNodes[root].Links.x;
        }
        index = query.Next;
        WorldSkyBounds node = WorldSkyHotNode(index);
        vec4 cone = node.Cone;
        vec4 distances = node.Distance;
        uvec2 links = node.Links.xy;
        bool hole = index >= SkyDimensions.y;
        float materialRadius = hole ? node.Flux.w : distances.z;
        float radius = hole && query.DomainsOnly
            ? max(materialRadius, distances.z * WorldFadeRadiusRs() / 1.135) : materialRadius;
        radius += distances.w;
        float nearest = max(0.0, distances.x - query.OriginDistance);
        float farthest = distances.y + query.OriginDistance;
        query.Next = links.x;
        if (query.DomainsOnly && 6.28318530718 * (distances.z / 1.135)
            < 0.1 * min(CatalogPhotometry.z, query.Angle * query.Angle) * nearest) continue;
        if (nearest - radius > query.Maximum) continue;
        if (farthest + radius < query.Minimum) continue;
        // 有限段与不可能已分辨的子树在读取叶源之前排除。
        // 轨道包络改变可能位置，不扩大表面。nearest 已包含轨道朝向观者的最小距离。
        if (query.SurfacesOnly && materialRadius < 2.0 * query.Angle * nearest) continue;
        float perpendicular = length(cross(query.Origin, cone.xyz)) + query.OriginDistance * cone.w;
        float parallax = distances.x > query.OriginDistance
            ? min(2.0, 2.0 * perpendicular / nearest) : 2.0;
        float extent = query.DomainsOnly ? (nearest > radius ? 2.0 * radius / nearest : 2.0)
            : min(2.0, 2.0 * WorldSkyAngularExtent(node, query.OriginDistance));
        if (dot(query.Direction, cone.xyz) + cone.w + parallax + extent <= 0.0) continue;
        float support = min(2.0, 2.0 * query.Angle + cone.w + parallax + extent);
        if (support < 2.0 && length(query.Direction - cone.xyz) > support) continue;
        if (query.OriginDistance > 0.001 * distances.x)
        {
            // 径向范围保留为线段；用胶囊包围方向锥，避免长距离层膨胀成巨大的球。
            // 统一缩放后再求垂距，米制星际坐标的平方不能直接放进 FP32。
            float scale = max(distances.y, query.OriginDistance);
            vec3 first = (distances.x / scale) * cone.xyz - query.Origin / scale;
            vec3 span = ((distances.y - distances.x) / scale) * cone.xyz;
            float bound = (distances.y / scale) * cone.w + radius / scale + 4e-7;
            float a = dot(first, query.Direction), b = dot(first + span, query.Direction);
            float last = max(a, b) + bound;
            if (last < 0.0 || min(a, b) - bound > query.Maximum / scale) continue;
            float sine = 2.0 * query.Angle;
            if (sine < 1.0)
            {
                vec3 perpendicular = cross(first, query.Direction);
                vec3 delta = cross(span, query.Direction);
                float squared = dot(delta, delta);
                float parameter = squared > 0.0 ? clamp(-dot(perpendicular, delta) / squared, 0.0, 1.0) : 0.0;
                float width = bound + last * sine / sqrt(1.0 - sine * sine);
                vec3 closest = perpendicular + parameter * delta;
                if (dot(closest, closest) > width * width) continue;
            }
        }
        // 不把扩展天区收缩为光量中心。整片位于帐篷核同一双线性分片时，
        // 直接使用 RGB 光量的一、二阶方向矩，解析积分其中所有点源。
        float firstAlong = distances.x * (dot(query.Direction, cone.xyz) - cone.w)
            - dot(query.Direction, query.Origin) - radius;
        integrated = query.Integrate && !hole && farthest <= query.Maximum && firstAlong >= query.Minimum
            && query.OriginDistance < 0.001 * distances.x
            && parallax + extent < SkySampling.x * query.MinimumAngle;
        if (integrated)
        {
            mat3 basis = WorldSourceFrame(query.Direction);
            vec2 offset = vec2(dot(cone.xyz, basis[0]), dot(cone.xyz, basis[1])) / query.Angle;
            float margin = (cone.w + parallax + extent) / query.Angle;
            if (any(greaterThan(abs(offset), vec2(1.0 + margin)))) continue;
            bool singlePiece = all(greaterThan(abs(offset), vec2(margin)))
                && all(lessThan(abs(offset), vec2(1.0 - margin)));
            integrated = (singlePiece || margin < 0.015625)
                && dot(cone.xyz, query.Direction) > cone.w + parallax;
        }
        if (integrated) return true;
        if (links.y != 0xffffffffu) return true;
        query.Next = index + 1u;
    }
}

struct WorldCatalogSurfaceHit
{
    int Source;
    float Distance;
    bool Known;
};

WorldCatalogSurfaceHit WorldFindCatalogSurfaceAfter(vec3 origin, vec3 originLow, vec3 direction, float maximum, float angle, float time,
    float afterDistance, int afterSource)
{
    WorldCatalogSurfaceHit result = WorldCatalogSurfaceHit(-1, maximum, true);
    WorldSkyQuery query = BeginWorldSkyQuery(WorldSkyAnchorOffset(origin, originLow), direction, maximum, angle, true, false, false);
    uint node;
    bool integrated;
    while (NextWorldSkySample(query, node, integrated))
    {
        uint source = WorldSkyHotNode(node).Links.y;
        CatalogStar star = WorldSkyStarRelative(source, origin, originLow, time, angle);
        vec3 relative = star.PositionRadius.xyz;
        float distance = CatalogDistance(relative);
        float along = dot(relative, direction);
        int kind = int(star.Properties.x);
        if (WorldHasCompactSpacetime(kind) && 6.28318530718 * WorldCatalogGravityRadius(star)
            >= 0.1 * min(CatalogPhotometry.z, angle * angle) * distance) continue;
        float radius = WorldHasCompactSpacetime(kind) ? star.Properties.z * WorldCatalogCompactRadius(star)
            : star.PositionRadius.w;
        float bound = radius * (kind == 1 ? 1.135 : 1.0);
        if (!(bound > 0.0) || bound < 2.0 * max(1e-8, WorldLength(relative) * angle)) continue;
        float impact = length(cross(direction, cross(relative, direction)));
        if (impact > bound) continue;
        float halfChord = sqrt(max(0.0, (bound - impact) * (bound + impact)));
        if (along + halfChord < 0.0) continue;
        float hit = along - halfChord;
        if (hit < 0.0) hit = kind == 1 ? 0.0 : along + halfChord;
        if (kind == 0 && star.SpinAxis.w != 0.0)
        {
            vec3 roots = SpheroidInterval(-relative, direction, radius, star.SpinAxis);
            if (roots.z == 0.0 || roots.y < 0.0) continue;
            hit = roots.x < 0.0 ? roots.y : roots.x;
        }
        if (hit < afterDistance || (hit == afterDistance && int(source) <= afterSource)) continue;
        if (hit > result.Distance) continue;
        result.Source = int(source);
        result.Distance = hit;
        query.Maximum = hit / SkyAnchorHigh.w;
    }
    return result;
}

WorldCatalogSurfaceHit WorldFindCatalogSurface(vec3 origin, vec3 originLow, vec3 direction, float maximum, float angle, float time)
{
    return WorldFindCatalogSurfaceAfter(origin, originLow, direction, maximum, angle, time, -1.0, -1);
}

WorldCatalogSurfaceHit WorldFindCatalogSurface(vec3 origin, vec3 direction, float maximum, float angle, float time)
{
    return WorldFindCatalogSurface(origin, vec3(0.0), direction, maximum, angle, time);
}

vec3 WorldSkyIntegratedLight(uint index, vec3 direction, float angle)
{
    mat3 basis = WorldSourceFrame(direction);
    vec3 u = basis[0] / angle, v = basis[1] / angle;
    vec3 center = SkyNodes[index].Cone.xyz;
    vec2 offset = vec2(dot(center, u), dot(center, v));
    float margin = SkyNodes[index].Cone.w / angle;
    if (any(lessThanEqual(abs(offset), vec2(margin)))
        || any(greaterThanEqual(abs(offset), vec2(1.0 - margin))))
    {
        // 跨帐篷折线的小天区按小于 1/64 光束宽度的缓存精度结束细分。
        // 只近似核在该小天区内的变化，仍分配整个节点的积分光量。
        vec2 weight = max(vec2(0.0), 1.0 - abs(offset));
        return SkyNodes[index].Flux.rgb * (weight.x * weight.y) / (angle * angle);
    }
    vec2 weight = 1.0 - abs(offset), side = sign(offset);
    vec3 firstU = SkyNodes[index].First[0].rgb * u.x + SkyNodes[index].First[1].rgb * u.y + SkyNodes[index].First[2].rgb * u.z;
    vec3 firstV = SkyNodes[index].First[0].rgb * v.x + SkyNodes[index].First[1].rgb * v.y + SkyNodes[index].First[2].rgb * v.z;
    vec3 second = SkyNodes[index].Second[0].rgb * (u.x * v.x) + SkyNodes[index].Second[1].rgb * (u.y * v.y)
        + SkyNodes[index].Second[2].rgb * (u.z * v.z) + SkyNodes[index].Second[3].rgb * (u.x * v.y + u.y * v.x)
        + SkyNodes[index].Second[4].rgb * (u.x * v.z + u.z * v.x) + SkyNodes[index].Second[5].rgb * (u.y * v.z + u.z * v.y);
    vec3 flux = SkyNodes[index].Flux.rgb * (weight.x * weight.y) - firstU * (side.x * weight.y)
        - firstV * (side.y * weight.x) + second * (side.x * side.y);
    return max(vec3(0.0), flux) / (angle * angle);
}

#endif

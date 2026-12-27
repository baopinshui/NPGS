#ifndef NPGS_CATALOG_QUERY
#define NPGS_CATALOG_QUERY
#ifndef NPGS_VERTEX_SOURCE
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_arithmetic : require
#extension GL_KHR_shader_subgroup_ballot : require
#endif
#include "WorldCatalog_buffers.glsl"

struct CatalogQuery
{
    vec3 Direction;
    float OriginDistance;
    float Angle;
    uvec2 Bands;
    uint Band;
    uint Face;
    uint Level;
    uvec2 First;
    uvec2 Last;
    uvec2 Cell;
    uint Next;
    bool HasCells;
    float Footprint;
    uint Expand;
    uint ExpandEnd;
};

CatalogQuery BeginCatalogQuery(vec3 origin, vec3 direction, float angle)
{
    CatalogQuery query;
    query.Direction = direction;
    query.OriginDistance = CatalogDistance(origin / CatalogPhotometry.w - CatalogIndexOffset.xyz);
    query.Angle = angle;
    query.Footprint = WorldSourceAngularMinimum > 0.0 ? min(angle, WorldSourceAngularMinimum) : angle;
#ifndef NPGS_VERTEX_SOURCE
    // 一个实际活跃 subgroup 共用光束界和索引遍历；所有像素的出口均纳入界，不以四角猜测。
    vec3 center = subgroupBroadcastFirst(direction);
    float separation = atan(length(cross(center, direction)), dot(center, direction));
    query.Direction = center;
    query.Angle = subgroupMax(angle + separation);
    query.OriginDistance = subgroupMax(query.OriginDistance);
    query.Footprint = subgroupMin(query.Footprint);
#endif
    query.Bands = CatalogBands;
    query.Band = 0u;
    query.Face = 6u;
    query.Next = 0xffffffffu;
    query.HasCells = false;
    query.Expand = query.ExpandEnd = 0u;
    return query;
}

bool NextCatalogCandidateSerial(inout CatalogQuery query, out uint index)
{
    for (;;)
    {
        while (query.Expand < query.ExpandEnd)
        {
            index = query.Expand++;
            if (!WorldHasCompactSpacetime(int(CatalogObjects[index].Properties.x))) return true;
        }
        if (query.Next != 0xffffffffu)
        {
            index = query.Next;
            query.Next = CatalogNext[index * 7u + query.Level];
            if (int(CatalogObjects[index].Properties.x) == 4)
            {
                CatalogResident source = CatalogResidents[index];
                float distance = CatalogDistance(CatalogPositionMeters(source) - CatalogIndexOffset.xyz) - query.OriginDistance;
                if (distance <= 0.0 || source.Star.PositionRadius.w > 0.125 * query.Footprint * distance)
                {
                    CatalogPage page = CatalogPages[source.Page];
                    query.Expand = page.Range.x;
                    query.ExpandEnd = page.Range.x + page.Range.y;
                    continue;
                }
            }
            return true;
        }
        if (query.HasCells)
        {
            uint size = 64u >> query.Level;
            uint address = query.Band * CatalogBandCells + (query.Face - 1u) * CatalogFaceCells
                + CatalogLevelOffset(query.Level) + query.Cell.y * size + query.Cell.x;
            query.Next = CatalogHeads[address];
            ++query.Cell.x;
            if (query.Cell.x > query.Last.x)
            {
                query.Cell.x = query.First.x;
                ++query.Cell.y;
            }
            query.HasCells = query.Cell.y <= query.Last.y;
            continue;
        }
        if (query.Face == 6u)
        {
            uint word = query.Bands.x != 0u ? 0u : 1u;
            if (query.Bands[word] == 0u) return false;
            uint bit = uint(findLSB(query.Bands[word]));
            query.Bands[word] &= ~(1u << bit);
            query.Band = bit + 32u * word;
            query.Face = 0u;
        }
        float minimumDistance = exp2(2.0 * float(query.Band));
        float parallax = query.OriginDistance < minimumDistance
            ? asin(query.OriginDistance / minimumDistance) : 3.14159265359;
        float angle = min(3.14159265359, 2.0 * query.Angle + parallax
            + uintBitsToFloat(CatalogBandRadius[query.Band]));
        // 单位方向弦长界包含整束光线；有限源的位置视差不会被当成无穷远忽略。
        float chord = 2.0 * sin(0.5 * angle);
        vec3 direction = CatalogFaceVector(query.Direction, query.Face++);
        if (direction.z + chord <= 0.0) continue;
        if (max(abs(direction.x), abs(direction.y)) - direction.z > 1.41421356237 * chord) continue;
        vec2 lower = vec2(-1.0), upper = vec2(1.0);
        if (direction.z > chord)
        {
            vec2 a = (direction.xy - chord) / (direction.z - chord);
            vec2 b = (direction.xy - chord) / (direction.z + chord);
            vec2 c = (direction.xy + chord) / (direction.z - chord);
            vec2 d = (direction.xy + chord) / (direction.z + chord);
            lower = max(vec2(-1.0), min(min(a,b),min(c,d)));
            upper = min(vec2(1.0), max(max(a,b),max(c,d)));
        }
        if (any(greaterThan(lower, upper))) continue;
        float cells = max(upper.x - lower.x, upper.y - lower.y) * 32.0;
        query.Level = uint(clamp(ceil(log2(max(cells, 1.0))), 0.0, 6.0));
        uint size = 64u >> query.Level;
        query.First = uvec2(clamp(floor((lower * 0.5 + 0.5) * float(size)), vec2(0.0), vec2(size - 1u)));
        query.Last = uvec2(clamp(floor((upper * 0.5 + 0.5) * float(size)), vec2(0.0), vec2(size - 1u)));
        query.Cell = query.First;
        query.HasCells = true;
    }
}

bool NextCatalogCandidate(inout CatalogQuery query, out uint index)
{
#ifdef NPGS_VERTEX_SOURCE
    return NextCatalogCandidateSerial(query, index);
#else
    bool found = false;
    index = 0u;
    if (subgroupElect()) found = NextCatalogCandidateSerial(query, index);
    index = subgroupBroadcastFirst(index);
    return subgroupBroadcastFirst(found);
#endif
}
#endif

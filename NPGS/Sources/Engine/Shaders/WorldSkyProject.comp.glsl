#version 450
#extension GL_KHR_shader_subgroup_basic : require
#extension GL_KHR_shader_subgroup_ballot : require
#ifdef NPGS_SKY_BATCHED
#extension GL_KHR_shader_subgroup_arithmetic : require
#endif
#pragma shader_stage(compute)
#define NPGS_VERTEX_SOURCE
#define NPGS_SKY_COMPUTE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_unresolved.glsl"
#include "WorldScene_state.glsl"
#include "WorldSkyProjection.glsl"
#include "WorldSkyQueue.glsl"

#ifndef NPGS_SKY_PATCH_SIZE
#define NPGS_SKY_PATCH_SIZE 16
#endif
const uint PatchSize = NPGS_SKY_PATCH_SIZE;
const uint PatchPixels = PatchSize * PatchSize;
layout(local_size_x = NPGS_SKY_PATCH_SIZE, local_size_y = NPGS_SKY_PATCH_SIZE) in;
shared vec3 PatchDirection[PatchPixels];
shared vec4 PatchTurn[PatchPixels];
shared ivec4 PatchRoutes[PatchPixels];
shared vec4 PatchBounds[PatchPixels];
shared vec4 PatchExtent[PatchPixels];
shared vec3 PatchOriginLower[PatchPixels], PatchOriginUpper[PatchPixels];
shared vec3 PatchU[PatchPixels / 4u], PatchV[PatchPixels / 4u];
shared uint PatchRejected[PatchPixels / 4u];
shared bool PatchComplete[PatchPixels / 4u];
shared bool PatchCovered[PatchPixels];
shared uint PatchPending;
#ifdef NPGS_SKY_BATCHED
shared uint PatchBatchSources[PatchPixels];
shared vec4 PatchBatchBounds[PatchPixels];
shared uint PatchBatchCount[PatchPixels / 4u];
shared uint PatchBatchPending;
shared vec4 PatchFootprint[PatchPixels];
shared vec3 PacketLower[PatchPixels], PacketUpper[PatchPixels];
shared float PacketTravel[PatchPixels];
shared uint PacketSources[256];
shared uint PacketCount;
shared uint PacketStack[1024];
shared uint PacketStackCount, PacketStackBase, PacketStackBatch;
#endif

// 反投影只生成保守屏幕包围；实际光量仍使用该像素的完整二维出射映射。
bool WorldProjectSkyBounds(uint index, WorldSkyBounds node, WorldSkyBeam beam,
    float travel, vec3 origin, float originRadius, vec4 support, vec2 reference, vec4 clip, out vec4 bounds)
{
    bounds = vec4(0.0);
    if (travel > 0.001 * node.Distance.x
        && !WorldSkyCapsuleTouchesBeam(index, node, origin, originRadius, beam.Direction, beam.Radius)) return false;
    bool hole = index >= SkyDimensions.y;
    float nearest = node.Distance.x - travel;
    float radius = (hole ? node.Flux.w : node.Distance.z) + node.Distance.w;
    float margin = node.Cone.w + (nearest > 0.0 ? 2.0 * travel / nearest : 2.0)
        + WorldSkyAngularExtent(node, travel);
    if (dot(node.Cone.xyz, beam.Direction) + margin <= 0.0) return false;
    vec2 center = vec2(dot(node.Cone.xyz - beam.Direction, beam.U),
        dot(node.Cone.xyz - beam.Direction, beam.V)) + reference;
    vec2 bound = margin * beam.InverseWidth;
    vec2 lower = max(clip.xy, floor(center - bound - support.zw));
    vec2 upper = min(clip.zw, ceil(center + bound - support.xy));
    if (any(greaterThanEqual(lower, upper))) return false;
    if (node.Links.y == 0xffffffffu && any(greaterThan(bound, vec2(0.5)))) return true;

    bounds = vec4(lower, upper);
    return false;
}

#ifndef NPGS_SKY_BATCHED
bool WorldProjectSkyNode(uint index, WorldSkyBounds node, WorldSkyBeam beam,
    float travel, vec3 origin, float originRadius, vec4 support, vec2 reference, vec4 clip, inout bool overflow)
{
    vec4 bounds;
    bool descend = WorldProjectSkyBounds(index, node, beam, travel, origin, originRadius, support, reference, clip, bounds);
    if (descend || any(greaterThanEqual(bounds.xy, bounds.zw))) return descend;
    uint slot = atomicAdd(SkyImageCount, 1u);
    if (slot >= SkyImages.length())
    {
        overflow = true;
        return false;
    }
    SkyImages[slot] = WorldSkyImage(bounds, uvec4(index, 0u, 0u, 0u));
    atomicMax(SkyImageDraw.y, slot + 1u);
    return false;
}
#endif

void WorldFinishSkyPixel(uint pixel, bool covered, vec3 dx, vec3 dy,
    bool validX, bool validY, vec2 turn)
{
    if (!covered || Continuation[pixel].Kind != -2) return;
    WorldRay ray = ReadWorldSkyRay(pixel);
    WorldSkyArcWidth = LoadOpticalSkyArcWidth(pixel);
    WorldSkyBeam beam = WorldMakeSkyBeam(WorldDirection(-ray.Momentum.xyz), dx, dy, validX, validY);
    if (max(beam.Radius, length(WorldSkyPeriodicSpan(WorldDirection(-ray.Momentum.xyz),
        validX ? dx : vec3(0.0), validY ? dy : vec3(0.0), ray.PathTurn, turn))) > 0.02)
    {
        uint slot = atomicAdd(SkyWorkCount, 1u);
        atomicMax(SkyDispatch.x,slot/256u+1u);
        SkyWork[slot] = WorldSkyWork(vec4(dx, uintBitsToFloat(pixel)),
            vec4(dy, uintBitsToFloat(uint(validX) | (uint(validY) << 1u))), vec4(turn, 0.0, 0.0));
    }
    else
    {
        float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
        vec3 light = WorldSkyEmission(WorldSkyBeamLight(ray, beam, shift), ray.UniverseOffset) * pow(shift, 4.0);
        StoreOpticalRadiance(pixel, ray.Radiance + ray.Transmittance * WorldSkyBackgroundLight(light, ray.EnergySign));
    }
    Continuation[pixel].Kind = -3;
}

#ifndef NPGS_SKY_BATCHED
void main()
{
    uvec2 first = gl_WorkGroupID.xy * PatchSize;
    uvec2 local = gl_LocalInvocationID.xy;
    uint lane = gl_LocalInvocationIndex;
    uint pixel = (first.y + local.y) * Tile.TileWidth + first.x + local.x;
    bool covered = first.x + local.x < Tile.TileWidth && first.y + local.y < Tile.CoarseOrigin.x;
    bool pendingPixel = covered && Continuation[pixel].Kind == -2;
    WorldOpticalState ray;
    ray.Event = ray.EventLow = vec4(0.0);
    ray.Momentum = vec4(0.0, 0.0, 1.0, 1.0);
    ray.PathTurn = vec4(0.0);
    ray.Status = -1;
    ray.Topology = ivec4(0);
    ray.FirstObject = 0;
    ray.ObservationSystem = 0u;
    if (covered)
    {
        ray = LoadWorldOptical(pixel);
        if (CatalogHeader.z == 2u || ray.Topology.x != 0)
        {
            ray.Event = vec4(Scene.CameraEvent.xyz, Scene.FrameTime);
            ray.EventLow = vec4(0.0);
        }
        WorldObservationSystem = ray.ObservationSystem;
        WorldSkyArcWidth = LoadOpticalSkyArcWidth(pixel);
    }
    PatchDirection[lane] = WorldDirection(-ray.Momentum.xyz);
    PatchTurn[lane] = ray.PathTurn;
    PatchRoutes[lane] = ivec4(ray.Status, ray.Topology.xy, ray.FirstObject);
    PatchCovered[lane] = covered;
    barrier();

    vec3 direction = PatchDirection[lane];
    uint left = lane & ~1u, top = lane & ~PatchSize;
    vec3 dx = PatchDirection[left + 1u] - PatchDirection[left];
    vec3 dy = PatchDirection[top + PatchSize] - PatchDirection[top];
    bool validX = PatchCovered[left] && PatchCovered[left + 1u]
        && all(equal(PatchRoutes[left], PatchRoutes[left + 1u]));
    bool validY = PatchCovered[top] && PatchCovered[top + PatchSize]
        && all(equal(PatchRoutes[top], PatchRoutes[top + PatchSize]));
    vec2 turn = vec2(validX ? PatchTurn[left + 1u].w - PatchTurn[left].w : 0.0,
        validY ? PatchTurn[top + PatchSize].w - PatchTurn[top].w : 0.0);
    vec3 anchorOffset = WorldSkyEventOffset(ray.Event, ray.EventLow);
    float travel = CatalogDistance(anchorOffset);

    // 先尝试整块；只细分不连续的片。已完成像素不再查询，差分仍固定在原始 2×2 邻域。
    for (uint size = PatchSize; size >= 2u; size >>= 1u)
    {
        uvec2 base = local & uvec2(~(size - 1u));
        uvec2 cell = local - base;
        uint group = (base.y / size) * (PatchSize / size) + base.x / size;
        uint baseLane = base.y * PatchSize + base.x;
        uint localLane = cell.y * size + cell.x;
        PatchOriginLower[lane] = PatchOriginUpper[lane] = anchorOffset;
        uint center = size / 2u - 1u;
        uint referenceLane = baseLane + center * (PatchSize + 1u);
        if (localLane == 0u)
        {
            PatchRejected[group] = 0u;
            PatchComplete[group] = false;
        }
        if (lane == 0u) PatchPending = 0u;
        barrier();
        if (!pendingPixel || any(notEqual(PatchRoutes[lane], PatchRoutes[referenceLane])))
            atomicOr(PatchRejected[group], 1u);
        vec3 tangentX = dx - direction * dot(direction, dx);
        vec3 tangentY = dy - direction * dot(direction, dy);
        float radiusSquared = max(dot(tangentX + tangentY, tangentX + tangentY),
            dot(tangentX - tangentY, tangentX - tangentY));
        if (pendingPixel && (max(radiusSquared, dot(turn, turn)) > 0.0004
            || abs(dot(cross(dx, dy), direction)) < 1e-24)) atomicOr(PatchRejected[group], 1u);
        if (lane == referenceLane)
        {
            WorldSkyBeam beam = WorldMakeSkyGeometricBeam(direction, dx, dy, true, true);
            PatchU[group] = beam.U;
            PatchV[group] = beam.V;
        }
        barrier();
        if (PatchRejected[group] == 0u)
        {
            vec2 offset = vec2(dot(direction - PatchDirection[referenceLane], PatchU[group]),
                dot(direction - PatchDirection[referenceLane], PatchV[group]));
            vec2 error = offset - (vec2(cell) - float(center));
            if (any(greaterThan(abs(error), vec2(0.5)))) atomicOr(PatchRejected[group], 1u);
            WorldSkyBeam footprint = WorldMakeSkyBeam(direction, dx, dy, true, true);
            float inverseArea = dot(cross(footprint.U, footprint.V), direction);
            tangentX = cross(footprint.V, direction) / inverseArea;
            tangentY = cross(direction, footprint.U) / inverseArea;
            radiusSquared = footprint.Radius * footprint.Radius;
            float sagitta = radiusSquared / (1.0 + sqrt(max(0.0, 1.0 - radiusSquared)));
            vec2 support = abs(vec2(dot(tangentX, PatchU[group]), dot(tangentX, PatchV[group])))
                + abs(vec2(dot(tangentY, PatchU[group]), dot(tangentY, PatchV[group])))
                + sagitta * abs(vec2(dot(direction, PatchU[group]), dot(direction, PatchV[group]))) + 1e-3;
            PatchBounds[lane] = vec4(error - support, error + support);
            PatchExtent[lane] = vec4(abs(direction - PatchDirection[referenceLane])
                + abs(tangentX) + abs(tangentY) + abs(direction) * sagitta, travel);
        }
        barrier();
        for (uint stride = size * size / 2u; stride > 0u; stride >>= 1u)
        {
            if (PatchRejected[group] == 0u && localLane < stride)
            {
                uint other = localLane + stride;
                uint source = baseLane + (other / size) * PatchSize + other % size;
                PatchBounds[lane].xy = min(PatchBounds[lane].xy, PatchBounds[source].xy);
                PatchBounds[lane].zw = max(PatchBounds[lane].zw, PatchBounds[source].zw);
                PatchExtent[lane] = max(PatchExtent[lane], PatchExtent[source]);
                PatchOriginLower[lane] = min(PatchOriginLower[lane], PatchOriginLower[source]);
                PatchOriginUpper[lane] = max(PatchOriginUpper[lane], PatchOriginUpper[source]);
            }
            barrier();
        }

        if (localLane == 0u && PatchRejected[group] == 0u)
        {
            WorldSkyBeam beam;
            beam.Direction = PatchDirection[referenceLane];
            beam.U = PatchU[group];
            beam.V = PatchV[group];
            beam.InverseWidth = vec2(length(PatchU[group]), length(PatchV[group]));
            beam.Extent = PatchExtent[baseLane].xyz;
            beam.Radius = length(beam.Extent);
            travel = PatchExtent[baseLane].w;
            vec3 patchOrigin = 0.5 * PatchOriginLower[baseLane] + 0.5 * PatchOriginUpper[baseLane];
            float originRadius = 0.5 * CatalogDistance(PatchOriginUpper[baseLane] - PatchOriginLower[baseLane]);
            bool disks = WorldCompactSourcesEmit();
            WorldSkyQuery query = BeginWorldSkyQuery(patchOrigin, beam.Direction, 1e30, beam.Radius, false, false, false);
            query.OriginDistance = travel;
            // 大范围、跨面区域直接走树；单面区域只检查覆盖格。
            query.Grid = false;
            bool grid = WorldSkyBeamGrid(query, beam, disks);
            vec2 corner = vec2(Tile.TileOrigin + first + base);
            vec4 clip = vec4(corner, corner + float(size));
            vec2 reference = corner + float(center) + 0.5;
            bool overflow = false;
            uint next = 0u;
            uint end = grid ? 0u : (disks ? SkyDimensions.x : SkyDimensions.y);
            for (;;)
            {
                if (next >= end)
                {
                    if (!grid) break;
                    next = WorldSkyNextBeamCell(query, disks, true);
                    if (next == 0xffffffffu) break;
                    end = WorldSkyHotNode(next).Links.x;
                }
                WorldSkyBounds node = WorldSkyHotNode(next);
                bool descend = WorldProjectSkyNode(next, node, beam, travel, patchOrigin, originRadius, PatchBounds[baseLane], reference, clip, overflow);
                if (overflow) break;
                next = descend ? next + 1u : node.Links.x;
            }
            if (!overflow && disks && query.Owner != 0xffffffffu)
            {
                uint ownerEnd = WorldSkyHotNode(query.Owner).Links.x;
                for (uint nodeIndex = query.Owner; nodeIndex < ownerEnd && !overflow;)
                {
                    WorldSkyBounds node = WorldSkyHotNode(nodeIndex);
                    bool descend = WorldProjectSkyNode(nodeIndex, node, beam, travel, patchOrigin, originRadius,
                        PatchBounds[baseLane], reference, clip, overflow);
                    nodeIndex = descend ? nodeIndex + 1u : node.Links.x;
                }
            }
            PatchComplete[group] = !overflow;
            if (overflow) PatchRejected[group] = 2u;
            if (overflow) atomicAdd(SkyPatchOverflow, 1u);
            else atomicAdd(SkyPatchCount, 1u);
        }
        barrier();
        if (pendingPixel)
        {
            if (PatchComplete[group])
            {
                Continuation[pixel].Kind = -4;
                pendingPixel = false;
            }
            else if (size == 2u || PatchRejected[group] == 2u)
            {
                // 溢出的片不再细分；其已生成实例因 Kind != -4 被排除，不能重复加光。
                WorldFinishSkyPixel(pixel, covered, dx, dy, validX, validY, turn);
                pendingPixel = false;
            }
            else atomicOr(PatchPending, 1u);
        }
        barrier();
        bool morePatches = PatchPending != 0u;
        barrier();
        if (!morePatches) break;
    }
}

#endif

#ifdef NPGS_SKY_BATCHED
bool WorldSkyNodeTouchesPatch(vec4 cone, float margin, vec3 lower, vec3 upper, uint size, uint baseLane)
{
    if (any(lessThan(cone.xyz + margin, lower)) || any(greaterThan(cone.xyz - margin, upper))) return false;
    if (size != 2u) return true;
    // 分支缝两侧可能相距很远；末级用四个真实支持域的并集，避免遍历中间大片空方向。
    for (uint y = 0u; y < 2u; ++y)
    {
        for (uint x = 0u; x < 2u; ++x)
        {
            uint pixelLane = baseLane + y * PatchSize + x;
            if (PatchCovered[pixelLane]
                && all(lessThanEqual(abs(cone.xyz - PatchDirection[pixelLane]), PatchFootprint[pixelLane].xyz + margin)))
                return true;
        }
    }
    return false;
}

void main()
{
    uvec2 first = gl_WorkGroupID.xy * PatchSize;
    uvec2 local = gl_LocalInvocationID.xy;
    uint lane = gl_LocalInvocationIndex;
    uint pixel = (first.y + local.y) * Tile.TileWidth + first.x + local.x;
    bool covered = first.x + local.x < Tile.TileWidth && first.y + local.y < Tile.CoarseOrigin.x;
    bool pending = covered && Continuation[pixel].Kind == -2;
    WorldOpticalState ray;
    ray.Event = ray.EventLow = vec4(0.0);
    ray.Momentum = vec4(0.0, 0.0, 1.0, 1.0);
    ray.PathTurn = vec4(0.0);
    ray.Status = -1;
    ray.Topology = ivec4(0);
    ray.FirstObject = 0;
    ray.ObservationSystem = 0u;
    if (covered)
    {
        ray = LoadWorldOptical(pixel);
        if (CatalogHeader.z == 2u || ray.Topology.x != 0)
        {
            ray.Event = vec4(Scene.CameraEvent.xyz, Scene.FrameTime);
            ray.EventLow = vec4(0.0);
        }
        WorldObservationSystem = ray.ObservationSystem;
        WorldSkyArcWidth = LoadOpticalSkyArcWidth(pixel);
    }
    // 与 ReadWorldRay 的材质分流状态一致；光束经透镜放大后不能重新按原相机像素判为近表面。
    WorldSourceAngularWidth = intBitsToFloat(ray.Topology.w);
    vec3 direction = WorldDirection(-ray.Momentum.xyz);
    PatchDirection[lane] = direction;
    PatchTurn[lane] = ray.PathTurn;
    PatchRoutes[lane] = ivec4(ray.Status, ray.Topology.xy, ray.FirstObject);
    PatchCovered[lane] = covered;
    barrier();

    uint left = lane & ~1u, top = lane & ~PatchSize;
    vec3 dx = PatchDirection[left + 1u] - PatchDirection[left];
    vec3 dy = PatchDirection[top + PatchSize] - PatchDirection[top];
    bool validX = PatchCovered[left] && PatchCovered[left + 1u]
        && all(equal(PatchRoutes[left], PatchRoutes[left + 1u]));
    bool validY = PatchCovered[top] && PatchCovered[top + PatchSize]
        && all(equal(PatchRoutes[top], PatchRoutes[top + PatchSize]));
    vec2 turn = vec2(validX ? PatchTurn[left + 1u].w - PatchTurn[left].w : 0.0,
        validY ? PatchTurn[top + PatchSize].w - PatchTurn[top].w : 0.0);
    WorldSkyBeam beam;
    bool wide = false;
    bool independent = false;
    if (pending)
    {
        beam = WorldMakeSkyBeam(direction, dx, dy, validX, validY);
        float width=max(beam.Radius,length(WorldSkyPeriodicSpan(direction,
            validX ? dx : vec3(0.0),validY ? dy : vec3(0.0),ray.PathTurn,turn)));
        // Four cells in the 128-wide cube-face index still have useful
        // independent traversals. Larger footprints share a whole workgroup.
        independent=width>0.02 && width<=8.0/128.0;
        wide=width>8.0/128.0;
    }
    uvec4 wideMask = subgroupBallot(wide);
    uint wideCount = subgroupBallotBitCount(wideMask);
    uvec4 independentMask=subgroupBallot(independent);
    uint independentCount=subgroupBallotBitCount(independentMask);
    uint wideBase=0u,independentBase=0u;
    if (subgroupElect())
    {
        if(wideCount!=0u)
        {
            wideBase=atomicAdd(SkyWorkCount,wideCount);
            atomicMax(SkyDispatch.x,(wideBase+wideCount+255u)/256u);
        }
        if(independentCount!=0u)
        {
            independentBase=atomicAdd(SkyIndependentCount,independentCount);
            atomicMax(SkyIndependentDispatch.x,(independentBase+independentCount+8191u)/8192u);
        }
    }
    wideBase = subgroupBroadcastFirst(wideBase);
    independentBase=subgroupBroadcastFirst(independentBase);
    if (wide || independent)
    {
        uint slot=wide ? wideBase+subgroupBallotExclusiveBitCount(wideMask)
            : uint(SkyWork.length())-1u-independentBase-subgroupBallotExclusiveBitCount(independentMask);
        SkyWork[slot] = WorldSkyWork(vec4(dx, uintBitsToFloat(pixel)),
            vec4(dy, uintBitsToFloat(uint(validX) | (uint(validY) << 1u))), vec4(turn, 0.0, 0.0));
        Continuation[pixel].Kind = -3;
        pending = false;
    }
    // 同一图块共享候选源；每个像素仍使用自己的完整二维过滤核。
    vec3 lower = subgroupMin(pending ? direction - beam.Extent : vec3(1e30));
    vec3 upper = subgroupMax(pending ? direction + beam.Extent : vec3(-1e30));
    vec4 relative = ray.Event, relativeLow = ray.EventLow;
    WorldAddOffset(relative, relativeLow, -Scene.CameraEvent);
    vec3 anchorOffset = WorldSkyAnchorOffset(relative.xyz, relativeLow.xyz);
    float travelMax = subgroupMax(pending ? CatalogDistance(anchorOffset) : 0.0);
    if (subgroupElect())
    {
        PacketLower[gl_SubgroupID] = lower;
        PacketUpper[gl_SubgroupID] = upper;
        PacketTravel[gl_SubgroupID] = travelMax;
    }
    barrier();
    if (lane == 0u)
    {
        for (uint group = 1u; group < gl_NumSubgroups; ++group)
        {
            PacketLower[0] = min(PacketLower[0], PacketLower[group]);
            PacketUpper[0] = max(PacketUpper[0], PacketUpper[group]);
            PacketTravel[0] = max(PacketTravel[0], PacketTravel[group]);
        }
        PacketCount = 0u;
        PacketStackCount = 0u;
        if (all(lessThanEqual(PacketLower[0], PacketUpper[0])))
        {
            bool disks = WorldCompactSourcesEmit();
            WorldSkyBeam patchBeam;
            patchBeam.Direction = WorldDirection(0.5 * PacketLower[0] + 0.5 * PacketUpper[0]);
            patchBeam.Extent = max(abs(PacketLower[0] - patchBeam.Direction), abs(PacketUpper[0] - patchBeam.Direction));
            patchBeam.Radius = length(patchBeam.Extent);
            WorldSkyQuery query;
            query.Direction = patchBeam.Direction;
            query.OriginDistance = PacketTravel[0];
            query.Angle = patchBeam.Radius;
            query.DomainsOnly = false;
            bool indexed = WorldSkyBeamGrid(query, patchBeam, disks);
            if (indexed)
            {
                for (;;)
                {
                    uint root = WorldSkyNextBeamCell(query, disks, true);
                    if (root == 0xffffffffu) break;
                    if (PacketStackCount >= 896u)
                    {
                        indexed = false;
                        PacketStackCount = 0u;
                        break;
                    }
                    PacketStack[PacketStackCount++] = root;
                }
            }
            if (!indexed)
            {
                if (SkyDimensions.y > 0u) PacketStack[PacketStackCount++] = 0u;
                if (disks && SkyDimensions.x > SkyDimensions.y)
                    PacketStack[PacketStackCount++] = SkyDimensions.y;
            }
        }
    }
    barrier();
    for (;;)
    {
        if (lane == 0u)
        {
            PacketStackBatch = min(PatchPixels, PacketStackCount);
            PacketStackCount -= PacketStackBatch;
            PacketStackBase = PacketStackCount;
        }
        barrier();
        if (PacketStackBatch == 0u || PacketCount > 256u) break;
        uint current = lane < PacketStackBatch ? PacketStack[PacketStackBase + lane] : 0xffffffffu;
        barrier();
        if (current != 0xffffffffu)
        {
            uint root = current;
            uint end = WorldSkyHotNode(current).Links.x;
            do
            {
                WorldSkyBounds node = WorldSkyHotNode(current);
                float nearest = node.Distance.x - PacketTravel[0];
                float parallax = nearest > 0.0 ? 2.0 * PacketTravel[0] / nearest : 2.0;
                float margin = node.Cone.w + parallax + WorldSkyAngularExtent(node, PacketTravel[0]);
                bool hit = all(greaterThanEqual(node.Cone.xyz + margin, PacketLower[0]))
                    && all(lessThanEqual(node.Cone.xyz - margin, PacketUpper[0]));
                bool descend = hit && node.Links.y == 0xffffffffu;
                // Small contiguous subtrees can be exhausted by their owner without
                // redistributing two children and synchronizing the whole patch.
                if (descend && current == root && end - root > 15u
                    && PacketStackBase <= 1024u - 2u * PatchPixels)
                {
                    uint slot = atomicAdd(PacketStackCount, 2u);
                    PacketStack[slot] = current + 1u;
                    PacketStack[slot + 1u] = node.Links.z;
                    break;
                }
                if (hit && !descend)
                {
                    uint slot = atomicAdd(PacketCount, 1u);
                    if (slot < 256u) PacketSources[slot] = current;
                }
                current = descend ? current + 1u : node.Links.x;
            }
            while (current < end);
        }
        barrier();
    }
    barrier();
    if (pending)
    {
        float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.Topology.z);
        vec3 light = vec3(0.0);
        if (PacketCount > 256u)
            light = WorldSkyBeamLight(relative.xyz, relativeLow.xyz,
                (ray.Event.w - Scene.FrameTime) + ray.EventLow.w, beam, shift);
        else
        {
            float travel = CatalogDistance(anchorOffset);
            float time = (ray.Event.w - Scene.FrameTime) + ray.EventLow.w;
            uint owner = WorldSkyOwner() != CatalogOptions.y ? SkyDimensions.w : 0xffffffffu;
            if (WorldCompactSourcesEmit() && owner != 0xffffffffu)
                WorldSkyBeamSubtree(owner, relative.xyz, relativeLow.xyz, time, travel, beam, shift, light);
            for (uint slot = 0u; slot < PacketCount; ++slot)
            {
                uint source = PacketSources[slot];
                WorldSkyBeamNode(source, WorldSkyHotNode(source), relative.xyz, relativeLow.xyz,
                    time, travel, beam, shift, light);
            }
        }
        light = WorldSkyEmission(light, ray.Topology.x) * pow(shift, 4.0);
        StoreOpticalRadiance(pixel, ray.Radiance + ray.Transmittance * WorldSkyBackgroundLight(light, ray.Topology.z));
        Continuation[pixel].Kind = -3;
    }

}

#endif

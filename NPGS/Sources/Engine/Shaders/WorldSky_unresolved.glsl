#ifndef NPGS_WORLD_SKY_UNRESOLVED
#define NPGS_WORLD_SKY_UNRESOLVED

#include "WorldSky_query.glsl"
#include "WorldSky_cache.glsl"
#include "WorldScene_disk.glsl"
// Optional historical source-plane kernel; zero keeps the geometric footprint.
float WorldSkyArcWidth = 0.0;

bool WorldSkyCachedContent(WorldRay ray)
{
    return false;
}

bool WorldSkyUnresolved(WorldRay ray, out WorldCatalogSurfaceHit surface)
{
    surface = WorldCatalogSurfaceHit(-1, 1e30, false);
    // 固定光栅星空覆盖三个正侧宇宙，负侧仍交给独立天空盒。
    if (WorldExtendedSky(ray.SpaceSide, ray.UniverseOffset))
    {
        surface.Known = true;
        return false;
    }
    if (CatalogHeader.z != 0u || ray.UniverseOffset != 0)
    {
        surface.Known = true;
        bool raster = CatalogHeader.z == 2u || ray.UniverseOffset != 0;
        if (raster)
        {
            float pixelAngle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
            float width = max(pixelAngle, ray.SourceAngularWidth);
            float minimum = WorldSourceAngularMinimum > 0.0 ? min(width, WorldSourceAngularMinimum) : width;
            if (Scene.LensedStarArcs != 0 && minimum <= Scene.LensedStarArcThreshold)
                WorldSkyArcWidth = width;
        }
        return raster && SkyDimensions.y != 0u
            && Scene.Debug != 7 && (Scene.Debug != 4 || ray.EnergySign == 0)
            && (int(SkySampling.y) & 1) == 0 && (ray.Status == 1 || ray.Status == 2)
            && any(greaterThan(ray.Transmittance, vec3(0.0)));
    }
    if (CatalogHeader.x == 0u || SkyDimensions.y == 0u || Scene.Debug == 7
        || (Scene.Debug == 4 && ray.EnergySign != 0)
        || (int(SkySampling.y) & 1) != 0 || ray.Crossings == 0
        || (ray.Status != 1 && ray.Status != 2) || all(lessThanEqual(ray.Transmittance, vec3(0.0)))) return false;
    float angle = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y, ray.SourceAngularWidth);
    if (WorldSourceAngularMinimum > 0.0) angle = min(angle, WorldSourceAngularMinimum);
    vec3 origin = WorldSkyEventOffset(ray.Event, ray.EventLow);
    vec4 distances = SkyNodes[0].Distance;
    float nearest = distances.x - CatalogDistance(origin);
    // 可选增强以固定角尺度触发；星表的保守包围只用于后续材质分流。
    if (Scene.LensedStarArcs != 0 && angle <= Scene.LensedStarArcThreshold)
        WorldSkyArcWidth = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y,
            ray.SourceAngularWidth);

    // 所有普通源均未分辨时，独立轻量阶段读取天空；近景材质仍由原路径处理。
    // 此盘尺寸条件保证任何已分辨盘同时满足引力入口判据。
    // 不满足时仍查实际表面，不能仅凭光束变宽就退回整个目录的逐像素积分。
    bool unresolvedDisks = WorldCatalogMaximumDiskRadius() * angle < 125.663706144;
    // 根节点的未分辨判定与实际表面查询使用同一材质光束宽度。
    float materialAngle = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y, WorldSourceAngularWidth);
    if (unresolvedDisks && nearest > 0.0 && distances.z < 2.0 * materialAngle * nearest)
    {
        surface.Known = true;
        return true;
    }
    // 近源不能使整片天空退出方向映射；只有真正覆盖当前光束的已分辨源接管。
    vec4 relativeEvent = ray.Event, relativeLow = ray.EventLow;
    WorldAddOffset(relativeEvent, relativeLow, -Scene.CameraEvent);
    vec3 start = relativeEvent.xyz;
    vec3 direction = WorldDirection(-ray.Momentum.xyz);
    // 与近表面消费使用同一命中条件。仅落在扩张包围界里不能禁用远天空映射。
    surface = WorldFindCatalogSurface(start, relativeLow.xyz, direction, 1e30, materialAngle, ((ray.Event.w - Scene.FrameTime) + ray.EventLow.w));
    return surface.Source < 0;
}


struct WorldSkyBeam
{
    vec3 Direction;
    vec3 U; // 世界方向差 -> 屏幕像素 x、y，保留剪切与像的朝向。
    vec3 V;
    vec2 InverseWidth;
    float Area;
    float Radius;
    vec3 Extent;
};

void WorldSkyTangentFootprint(vec3 direction, inout vec3 dx, inout vec3 dy, bool validX, bool validY)
{
    dx -= direction * dot(direction, dx);
    dy -= direction * dot(direction, dy);
    // 捕获边界只使用同分支的切向差分，缺失的法向由当前像素尺度补齐。
    float pixel = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
    mat3 basis = WorldSourceFrame(direction);
    if (!validX) dx = validY && dot(dy, dy) > 0.0 ? normalize(cross(dy, direction)) * pixel : basis[0] * pixel;
    if (!validY) dy = dot(dx, dx) > 0.0 ? normalize(cross(direction, dx)) * pixel : basis[1] * pixel;
    float area = dot(WorldPreciseCross(dx, dy), direction);
    if (abs(area) < 1e-24)
    {
        dx = basis[0] * pixel;
        dy = basis[1] * pixel;
    }
}

WorldSkyBeam WorldSkyBeamFromTangents(vec3 direction, vec3 dx, vec3 dy)
{
    float area = dot(WorldPreciseCross(dx, dy), direction);
    WorldSkyBeam beam;
    beam.Direction = direction;
    beam.U = cross(dy, direction) / area;
    beam.V = cross(direction, dx) / area;
    beam.InverseWidth = vec2(WorldLength(beam.U), WorldLength(beam.V));
    beam.Area = abs(area);
    beam.Radius = max(length(dx + dy), length(dx - dy));
    float radiusSquared = beam.Radius * beam.Radius;
    float sagitta = min(radiusSquared, 1.0) / (1.0 + sqrt(max(0.0, 1.0 - radiusSquared)));
    beam.Extent = abs(dx) + abs(dy) + abs(direction) * sagitta;
    return beam;
}

WorldSkyBeam WorldMakeSkyGeometricBeam(vec3 direction, vec3 dx, vec3 dy, bool validX, bool validY)
{
    WorldSkyTangentFootprint(direction, dx, dy, validX, validY);
    return WorldSkyBeamFromTangents(direction, dx, dy);
}

// The terminal stage selects the historical kernel once, before sky work is batched.
WorldSkyBeam WorldMakeSkyBeam(vec3 direction, vec3 dx, vec3 dy,
    bool validX, bool validY)
{
    if (WorldSkyArcWidth == 0.0)
        return WorldMakeSkyGeometricBeam(direction, dx, dy, validX, validY);
    mat3 basis = WorldSourceFrame(direction);
    return WorldMakeSkyGeometricBeam(direction,
        WorldSkyArcWidth * basis[0], WorldSkyArcWidth * basis[1], true, true);
}

bool WorldSkyBeamGrid(inout WorldSkyQuery query, WorldSkyBeam beam, bool disks)
{
    if (SkyDimensions.z == 0u) return false;
    vec2 limits = vec2(SkyGridLimits[0].x, SkyGridLimits[0].y + SkyGridLimits[0].z);
    if (disks)
    {
        limits.x = min(limits.x, SkyGridLimits[1].x);
        limits.y = max(limits.y, SkyGridLimits[1].w + SkyGridLimits[1].z);
    }
    float nearest = limits.x - query.OriginDistance;
    if (nearest <= 0.0) return false;
    float margin = 2.0 * (query.OriginDistance + limits.y * limits.x) / nearest + 4e-7;
    vec3 extent = beam.Extent + vec3(margin);
    if (max(extent.x, max(extent.y, extent.z)) > 0.25) return false;
    vec3 a = abs(beam.Direction);
    uint axis = a.x >= a.y && a.x >= a.z ? 0u : (a.y >= a.z ? 1u : 2u);
    uint face = 2u * axis + uint(beam.Direction[axis] < 0.0);
    vec3 d = CatalogFaceVector(beam.Direction, face);
    vec3 e = abs(CatalogFaceVector(extent, face));
    // 光束完全落在单个面内时，按真实二维包围范围查格，不用最长轴的圆包围。
    if (d.z - e.z <= 0.0 || any(greaterThan(abs(d.xy) + e.xy, vec2(d.z - e.z)))) return false;
    vec2 p = (d.xy - e.xy) / (d.z - e.z);
    vec2 q = (d.xy - e.xy) / (d.z + e.z);
    vec2 r = (d.xy + e.xy) / (d.z - e.z);
    vec2 s = (d.xy + e.xy) / (d.z + e.z);
    vec2 lower = min(min(p, q), min(r, s));
    vec2 upper = max(max(p, q), max(r, s));
    query.GridFirst = uvec2(clamp(floor((lower * 0.5 + 0.5) * 128.0), vec2(0.0), vec2(127.0)));
    query.GridLast = uvec2(clamp(floor((upper * 0.5 + 0.5) * 128.0), vec2(0.0), vec2(127.0)));
    uvec2 gridSpan = query.GridLast - query.GridFirst + 1u;
    if (gridSpan.x * gridSpan.y > 64u) return false;
    query.GridCell = query.GridFirst;
    query.GridFace = face;
    query.GridHasCells = true;
    query.GridType = 0u;
    query.OverflowType = 0u;
    query.OverflowStarted = false;
    query.OverflowGrid = false;
    query.Grid = true;
    query.Next = query.End = 0u;
    return true;
}

uint WorldSkyNextBeamCell(inout WorldSkyQuery query, bool disks, bool singleFace)
{
    if (query.OverflowStarted) return WorldSkyNextOverflow(query, disks);
    if (!singleFace) return WorldSkyNextCell(query, disks);
    while (query.GridHasCells)
    {
        uint address = query.GridType * NPGS_SKY_FINE_CELLS + query.GridFace * 16384u
            + query.GridCell.y * 128u + query.GridCell.x;
        if (!disks || query.GridType == 1u)
        {
            query.GridType = 0u;
            ++query.GridCell.x;
            if (query.GridCell.x > query.GridLast.x)
            {
                query.GridCell.x = query.GridFirst.x;
                ++query.GridCell.y;
            }
            query.GridHasCells = query.GridCell.y <= query.GridLast.y;
        }
        else query.GridType = 1u;
        uint root = SkyGridRoots[address];
        if (root != 0xffffffffu) return root;
    }
    return WorldSkyNextOverflow(query, disks);
}

vec3 WorldSkyBeamMoment(uint index, WorldSkyBeam beam, vec2 offset, bool singlePiece)
{
    vec2 weight = max(vec2(0.0), 1.0 - abs(offset));
    vec3 flux = SkyNodes[index].Flux.rgb * (weight.x * weight.y);
    if (singlePiece)
    {
        vec3 u = beam.U, v = beam.V;
        vec2 side = sign(offset);
        vec3 firstU = SkyNodes[index].First[0].rgb * u.x
            + SkyNodes[index].First[1].rgb * u.y + SkyNodes[index].First[2].rgb * u.z;
        vec3 firstV = SkyNodes[index].First[0].rgb * v.x
            + SkyNodes[index].First[1].rgb * v.y + SkyNodes[index].First[2].rgb * v.z;
        vec3 second = SkyNodes[index].Second[0].rgb * (u.x * v.x)
            + SkyNodes[index].Second[1].rgb * (u.y * v.y)
            + SkyNodes[index].Second[2].rgb * (u.z * v.z)
            + SkyNodes[index].Second[3].rgb * (u.x * v.y + u.y * v.x)
            + SkyNodes[index].Second[4].rgb * (u.x * v.z + u.z * v.x)
            + SkyNodes[index].Second[5].rgb * (u.y * v.z + u.z * v.y);
        flux += second * (side.x * side.y)
            - firstU * (side.x * weight.y) - firstV * (side.y * weight.x);
    }
    return max(vec3(0.0), flux) * max(0.0, dot(SkyNodes[index].Cone.xyz, beam.Direction)) / beam.Area;
}

float WorldSkyGridMargin(bool disks,float travel)
{
    vec2 limits=vec2(SkyGridLimits[0].x,SkyGridLimits[0].y+SkyGridLimits[0].z);
    if(disks)
    {
        limits.x=min(limits.x,SkyGridLimits[1].x);
        limits.y=max(limits.y,SkyGridLimits[1].w+SkyGridLimits[1].z);
    }
    float nearest=limits.x-travel;
    return nearest>0.0 ? 2.0*(travel+limits.y*limits.x)/nearest+4e-7 : 2.0;
}

uvec4 WorldSkyFaceCells(vec3 direction,vec3 extent,uint face)
{
    vec3 d=CatalogFaceVector(direction,face),e=abs(CatalogFaceVector(extent,face));
    if(d.z+e.z<=0.0 || any(greaterThan(abs(d.xy)-e.xy,vec2(d.z+e.z)))) return uvec4(0u);
    vec2 lower=vec2(-1.0),upper=vec2(1.0);
    if(d.z>e.z)
    {
        vec2 lo=d.xy-e.xy,hi=d.xy+e.xy;
        lower=max(lower,min(lo/(d.z-e.z),lo/(d.z+e.z)));
        upper=min(upper,max(hi/(d.z-e.z),hi/(d.z+e.z)));
        if(any(greaterThan(lower,upper))) return uvec4(0u);
    }
    uvec2 first=uvec2(clamp(floor(lower*16.0+16.0),vec2(0.0),vec2(31.0)));
    uvec2 last=uvec2(clamp(floor(upper*16.0+16.0),vec2(0.0),vec2(31.0)));
    return uvec4(first,last-first+1u);
}

#ifdef NPGS_SKY_PARALLEL
shared uint WorldSkyStack[1024];
shared uint WorldSkyStackCount;

void WorldSkyStartStack()
{
    if (gl_LocalInvocationID.x == 0u)
    {
        WorldSkyStackCount = 0u;
        if (SkyDimensions.y > 0u) WorldSkyStack[WorldSkyStackCount++] = 0u;
        if (WorldCompactSourcesEmit())
        {
            if (SkyDimensions.x > SkyDimensions.y) WorldSkyStack[WorldSkyStackCount++] = SkyDimensions.y;
            if (SkyDimensions.w != 0xffffffffu && WorldSkyOwner() != CatalogOptions.y)
                WorldSkyStack[WorldSkyStackCount++] = SkyDimensions.w;
        }
    }
    barrier();
}

shared uvec4 WorldSkySeedCells[6];
shared uint WorldSkySeedCellCount;

void WorldSkyAppendSeed(uint root)
{
    uint slot=atomicAdd(WorldSkyStackCount,1u);
    if(slot<896u) WorldSkyStack[slot]=root;
}

void WorldSkyAppendRange(uint cell,uint type)
{
    uint address=NPGS_SKY_INDEXED_CELLS+NPGS_SKY_COARSE_CELLS*type+cell;
    uint root=SkyGridRoots[address];
    if(root!=0xffffffffu) WorldSkyAppendSeed(root);
}

// Append each directional overflow chain and the detached owner once.
void WorldSkyFinishSeeds(vec3 direction,float radius,float travel,bool disks,bool fullTree)
{
    barrier();
    if(gl_LocalInvocationID.x==0u)
    {
        if(!fullTree && WorldSkyStackCount<=896u)
        {
            WorldSkyQuery query;
            query.Direction=direction;
            query.OriginDistance=travel;
            query.Angle=radius;
            query.DomainsOnly=false;
            query.OverflowStarted=false;
            query.OverflowType=0u;
            for(;;)
            {
                uint root=WorldSkyNextOverflow(query,disks);
                if(root==0xffffffffu) break;
                WorldSkyAppendSeed(root);
            }
        }
        if(fullTree || WorldSkyStackCount>896u)
        {
            WorldSkyStackCount=0u;
            if(SkyDimensions.y>0u) WorldSkyStack[WorldSkyStackCount++]=0u;
            if(disks && SkyDimensions.x>SkyDimensions.y) WorldSkyStack[WorldSkyStackCount++]=SkyDimensions.y;
        }
        if(disks && SkyDimensions.w!=0xffffffffu && WorldSkyOwner()!=CatalogOptions.y)
            WorldSkyStack[WorldSkyStackCount++]=SkyDimensions.w;
    }
    barrier();
}

// On a cube face a spherical band |n·d|<=h satisfies
// |nx*u + ny*v + nz| <= sqrt(3)*h. Each lane clips one full row to
// this strip; the narrow phase retains the true spherical tent.
void WorldSkyStartStripStack(vec3 direction,vec3 extent,float radius,float travel,vec3 normal,float halfWidth)
{
    uint lane=gl_LocalInvocationID.x;
    bool disks=WorldCompactSourcesEmit();
    float margin=WorldSkyGridMargin(disks,travel);
    if(lane==0u) WorldSkyStackCount=0u;
    barrier();
    for(uint face=0u;face<6u;++face)
    {
        uvec4 rect=WorldSkyFaceCells(direction,extent+vec3(margin),face);
        vec3 n=CatalogFaceVector(normal,face);
        bool swapAxes=abs(n.y)>abs(n.x);
        if(swapAxes)
        {
            n.xy=n.yx;
            rect=rect.yxwz;
        }
        if(lane<rect.w)
        {
            uint row=rect.y+lane;
            float rowCenter=(float(row)+0.5)/16.0-1.0;
            float bias=fma(n.y,rowCenter,n.z);
            float support=1.732051*(halfWidth+margin)+abs(n.y)/32.0;
            int first=int(rect.x),last=int(rect.x+rect.z)-1;
            if(abs(bias)>abs(n.x)+support) continue;
            if(abs(n.x)>0.0)
            {
                vec2 roots=(vec2(-support,support)-bias)/n.x;
                vec2 uv=clamp(vec2(min(roots.x,roots.y),max(roots.x,roots.y)),-1.0,1.0);
                first=max(first,min(31,int(floor(16.0*(uv.x+1.0)))));
                last=min(last,int(floor(16.0*(uv.y+1.0))));
            }
            for(int col=first;col<=last;++col)
            {
                uint address=face*1024u+(swapAxes ? uint(col)*32u+row : row*32u+uint(col));
                WorldSkyAppendRange(address,0u);
                if(disks) WorldSkyAppendRange(address,1u);
            }
        }
    }
    WorldSkyFinishSeeds(direction,radius,travel,disks,false);
}

void WorldSkyStartBeamStack(vec3 direction,vec3 extent,float radius,float travel)
{
    bool disks=WorldCompactSourcesEmit();
    uint lane=gl_LocalInvocationID.x;
    if(lane==0u)
    {
        WorldSkyStackCount=0u;
        WorldSkySeedCellCount=0u;
    }
    barrier();
    if(lane<6u)
    {
        float margin=WorldSkyGridMargin(disks,travel);
        uvec4 cells=WorldSkyFaceCells(direction,extent+vec3(margin),lane);
        WorldSkySeedCells[lane]=cells;
        atomicAdd(WorldSkySeedCellCount,cells.z*cells.w);
    }
    barrier();
    if(WorldSkySeedCellCount<=192u)
    {
        for(uint face=0u;face<6u;++face)
        {
            uvec4 cells=WorldSkySeedCells[face];
            for(uint cell=lane;cell<cells.z*cells.w;cell+=32u)
            {
                uvec2 xy=cells.xy+uvec2(cell%cells.z,cell/cells.z);
                uint address=face*1024u+xy.y*32u+xy.x;
                WorldSkyAppendRange(address,0u);
                if(disks) WorldSkyAppendRange(address,1u);
            }
        }
    }
    WorldSkyFinishSeeds(direction,radius,travel,disks,WorldSkySeedCellCount>192u);
}

// In a single subgroup the stack height is uniform register state. A prefix
// sum reserves both children without serializing atomic increments.
uint WorldSkyPopNode(inout uint count)
{
    uint batch=min(32u,count);
    count-=batch;
    uint index=gl_LocalInvocationID.x<batch
        ? WorldSkyStack[count+gl_LocalInvocationID.x] : 0xffffffffu;
    barrier();
    return index;
}

void WorldSkyPushBatch(uvec2 child,inout uint count)
{
    uint children=child.x==0xffffffffu ? 0u : 2u;
    if(gl_NumSubgroups==1u)
    {
        uint slot=count+subgroupExclusiveAdd(children);
        count+=subgroupAdd(children);
        if(children!=0u)
        {
            WorldSkyStack[slot]=child.x;
            WorldSkyStack[slot+1u]=child.y;
        }
        barrier();
    }
    else
    {
        if(gl_LocalInvocationID.x==0u) WorldSkyStackCount=count;
        barrier();
        if(children!=0u)
        {
            uint slot=atomicAdd(WorldSkyStackCount,2u);
            WorldSkyStack[slot]=child.x;
            WorldSkyStack[slot+1u]=child.y;
        }
        barrier();
        count=WorldSkyStackCount;
    }
}
#endif

bool WorldSkyDescend(bool value)
{
#ifdef NPGS_SKY_COHERENT
    return subgroupAny(value);
#else
    return value;
#endif
}

float WorldSkyDiskDistribution(vec2 offset, float radius, vec3 direction, WorldSkyBeam beam, vec4 shape)
{
    // Oblate projection is a contraction. This is the existing point limit of
    // WorldDiskDistribution, evaluated before building the projected ellipse.
    if(shape.w>=0.0 && radius*max(beam.InverseWidth.x,beam.InverseWidth.y)<0.001)
        return WorldTent(offset);
    mat3 basis = WorldSourceFrame(direction);
    mat2 mapping = radius * mat2(vec2(dot(basis[0], beam.U), dot(basis[0], beam.V)),
        vec2(dot(basis[1], beam.U), dot(basis[1], beam.V)));
    return WorldDiskDistribution(offset, mapping * SpheroidProjectedDisk(direction, basis[0], basis[1], shape));
}

void WorldSkyBeamResolved(CatalogStar star, bool hole,
    float resolvedAngle, WorldSkyBeam beam, float shift, inout vec3 light)
{
    vec3 relative = star.PositionRadius.xyz;
    float distance = CatalogDistance(relative);
    vec3 direction = relative / distance;
    if (dot(direction, beam.Direction) <= 0.0) return;
    float angularRadius = star.PositionRadius.w / distance;
    // 已分辨源由其覆盖光束的表面路径消费；不能在旁边的远景像素再按方形点核分配一次。
#ifndef NPGS_REFLECTION_SKY
    if (!hole && angularRadius * (int(star.Properties.x) == 1 ? 1.135 : 1.0) >= 2.0 * resolvedAngle)
        return;
#endif
    vec3 emission = star.RadianceTemperature.rgb;
    if (hole)
    {
        if (6.28318530718 * WorldCatalogGravityRadius(star) >= 0.1 * CatalogPhotometry.z * distance) return;
        angularRadius = star.Properties.z * WorldCatalogCompactRadius(star) / distance;
        emission = WorldCatalogDiskRadiance(star, direction, shift);
    }
    vec3 delta = direction - beam.Direction;
    vec2 offset = vec2(dot(delta, beam.U), dot(delta, beam.V));
    vec2 halfWidth = 0.88622692545 * angularRadius * beam.InverseWidth;
    float weight = hole ? WorldSourceDistribution(offset, halfWidth)
        : WorldSkyDiskDistribution(offset, angularRadius, direction, beam,
            int(star.Properties.x) == 0 ? star.SpinAxis : vec4(0.0));
    if (int(star.Properties.x) == 0 || int(star.Properties.x) == 5) emission *= SpheroidProjectedRatio(direction, star.SpinAxis);
    light += emission * (3.14159265359 * angularRadius * angularRadius / beam.Area)
        * (weight * dot(direction, beam.Direction));
    return;
}
void WorldSkyBeamSource(uint source, bool hole, vec3 origin, vec3 originLow, float time,
    float resolvedAngle, WorldSkyBeam beam, float shift, inout vec3 light)
{
    CatalogStar star=WorldSkyStarRelative(source,origin,originLow,time,1.0/max(beam.InverseWidth.x,beam.InverseWidth.y));
    WorldSkyBeamResolved(star,hole,resolvedAngle,beam,shift,light);
}

bool WorldSkyBeamNode(uint index, WorldSkyBounds node, vec3 origin, vec3 originLow, float time, float originDistance,
    WorldSkyBeam beam, float shift, inout vec3 light)
{
    vec4 cone = node.Cone;
    vec4 distances = node.Distance;
    uvec2 links = node.Links.xy;
    bool hole = index >= SkyDimensions.y;
    if (hole && CatalogOptions.w == 0u && !any(greaterThan(node.Flux.rgb, vec3(0.0)))) return false;
    if (originDistance > 0.001 * distances.x)
    {
        vec3 relativeOrigin = WorldSkyAnchorOffset(origin, originLow);
        if (!WorldSkyCapsuleTouchesBeam(index, node, relativeOrigin, 0.0, beam.Direction, beam.Radius)) return false;
    }
    float nearest = distances.x - originDistance;
    float radius = distances.z;
    if (hole) radius = node.Flux.w;
    radius += distances.w;
    float parallax = nearest > 0.0 ? 2.0 * originDistance / nearest : 2.0;
    float extent = WorldSkyAngularExtent(node, originDistance);
    float margin = cone.w + parallax + extent;
    if (dot(cone.xyz, beam.Direction) + margin <= 0.0) return false;
    vec2 offset = vec2(dot(cone.xyz - beam.Direction, beam.U), dot(cone.xyz - beam.Direction, beam.V));
    vec2 bound = margin * beam.InverseWidth;
    if (any(greaterThan(abs(offset), 1.0 + bound))) return false;
    bool singlePiece = all(greaterThan(abs(offset), bound))
        && all(lessThan(abs(offset), 1.0 - bound));
    bool tiny = all(lessThan(bound, vec2(1.0 / 128.0)));
    float inverseWidth = max(beam.InverseWidth.x, beam.InverseWidth.y);
    float resolvedAngle = max(2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y, WorldSourceAngularWidth);
    bool pointLimit = (parallax + extent) * inverseWidth < SkySampling.x;
    float motionExtent = nearest > distances.w ? distances.w / nearest : 2.0;
    // 同一核分片内，有限圆盘已由二阶矩精确积分；位移、轨道和已分辨源仍须单独限制。
    bool finitePiece = singlePiece && (hole || distances.z < 2.0 * resolvedAngle * nearest)
        && (parallax + motionExtent) * inverseWidth < SkySampling.x;
    bool surfaceCache = hole && SkyNodes[index].Second[5].w
        == (CatalogOptions.w != 0u ? 2.0 : 1.0)
        && nearest > 0.0 && SkyNodes[index].Second[4].w * (distances.x / nearest)
            < 0.1 * CatalogPhotometry.z / 6.28318530718;
    bool cached = (!hole || surfaceCache) && nearest > 0.0 && originDistance < 0.001 * distances.x
        && (pointLimit || finitePiece);
    if (cached && (singlePiece || tiny))
    {
        if (links.y != 0xffffffffu)
        {
            // 叶源的一阶矩是精确方向相对 FP32 中心的余量，不把中心量化误差带入窄 FOV。
            vec3 flux = node.Flux.rgb;
            int channel = flux.y > flux.x ? 1 : 0;
            if (flux.z > flux[channel]) channel = 2;
            if (flux[channel] == 0.0) return false;
            vec3 correction = vec3(SkyNodes[index].First[0][channel],
                SkyNodes[index].First[1][channel], SkyNodes[index].First[2][channel]) / flux[channel];
            offset += vec2(dot(correction, beam.U), dot(correction, beam.V));
            float angularRadius = distances.z / (1.135 * distances.x);
            float distribution = surfaceCache ? WorldTent(offset)
                : WorldSkyDiskDistribution(offset, angularRadius, normalize(cone.xyz + correction), beam,
                    int(SkySources[links.y].Star.Properties.x) == 0 ? SkySources[links.y].Star.SpinAxis : vec4(0.0));
            light += flux * (distribution * max(0.0, dot(cone.xyz + correction, beam.Direction)) / beam.Area);
        }
        else light += WorldSkyBeamMoment(index, beam, offset, singlePiece && !tiny);
        return false;
    }
    if (links.y == 0xffffffffu)
    {
        return true;
    }
    WorldSkyBeamSource(links.y,hole,origin,originLow,time,resolvedAngle,beam,shift,light);
    return false;
}

void WorldSkyBeamSubtree(uint root, vec3 origin, vec3 originLow, float time, float travel,
    WorldSkyBeam beam, float shift, inout vec3 light)
{
    uint end = WorldSkyHotNode(root).Links.x;
    for (uint index = root; index < end;)
    {
        WorldSkyBounds node = WorldSkyHotNode(index);
        bool descend = WorldSkyBeamNode(index, node, origin, originLow, time, travel, beam, shift, light);
        index = descend ? index + 1u : node.Links.x;
    }
}

#ifdef NPGS_SKY_INDEPENDENT
uint WorldSkyNextCoarseRoot(inout WorldSkyQuery query, vec3 extent, bool disks)
{
    if (query.OverflowStarted) return WorldSkyNextOverflow(query, disks);
    for (;;)
    {
        if (query.GridHasCells)
        {
            uint cell = ((query.GridFace - 1u) * 32u + query.GridCell.y) * 32u + query.GridCell.x;
            uint root = SkyGridRoots[NPGS_SKY_INDEXED_CELLS + query.GridType * NPGS_SKY_COARSE_CELLS + cell];
            if (disks && query.GridType == 0u) query.GridType = 1u;
            else
            {
                query.GridType = 0u;
                if (++query.GridCell.x > query.GridLast.x)
                {
                    query.GridCell.x = query.GridFirst.x;
                    ++query.GridCell.y;
                }
                query.GridHasCells = query.GridCell.y <= query.GridLast.y;
            }
            if (root != 0xffffffffu) return root;
        }
        else
        {
            if (query.GridFace == 6u) return WorldSkyNextOverflow(query, disks);
            uvec4 rect = WorldSkyFaceCells(query.Direction, extent, query.GridFace++);
            query.GridHasCells = all(greaterThan(rect.zw, uvec2(0u)));
            query.GridFirst = rect.xy;
            query.GridLast = rect.xy + rect.zw - 1u;
            query.GridCell = rect.xy;
        }
    }
}
#endif

vec3 WorldSkyBeamLight(vec3 origin, vec3 originLow, float time, WorldSkyBeam beam, float shift)
{
#ifdef NPGS_SKY_PARALLEL
    vec3 light = vec3(0.0);
    vec3 anchorOffset = WorldSkyAnchorOffset(origin, originLow);
    float travel = CatalogDistance(anchorOffset);
    bool narrowU=beam.InverseWidth.x>=beam.InverseWidth.y;
    float width=narrowU ? beam.InverseWidth.x : beam.InverseWidth.y;
    if(beam.Radius>0.24 && width>24.0 && WorldSkyGridMargin(WorldCompactSourcesEmit(),travel)<0.04)
    {
        vec3 normal=(narrowU ? beam.U : beam.V)/width;
        WorldSkyStartStripStack(beam.Direction,beam.Extent,beam.Radius,travel,
            normal,1.0/width+abs(dot(beam.Direction,normal)));
    }
    else WorldSkyStartBeamStack(beam.Direction,beam.Extent,beam.Radius,travel);
    uint count=WorldSkyStackCount;
    while(count!=0u)
    {
        uint index=WorldSkyPopNode(count);
        uvec2 split=uvec2(0xffffffffu);
        uint localEnd = 0u;
        bool localTraversal = false;
        while (index != 0xffffffffu)
        {
            WorldSkyBounds node = WorldSkyHotNode(index);
            bool descend = WorldSkyBeamNode(index, node, origin, originLow, time, travel, beam, shift, light);
            if (localTraversal)
            {
                index = descend ? index + 1u : node.Links.x;
                if (index >= localEnd) break;
            }
            else if (descend && (count > 960u || (count>=32u && node.Links.x-index==3u)))
            {
                localTraversal = true;
                localEnd = node.Links.x;
                ++index;
            }
            else
            {
                if (descend) split=uvec2(index+1u,node.Links.z);
                break;
            }
        }
        WorldSkyPushBatch(split,count);
    }
    return light;
#else
    WorldSkyQuery query = BeginWorldSkyQuery(WorldSkyAnchorOffset(origin, originLow), beam.Direction, 1e30,
        beam.Radius, false, false, false);
    bool disks = WorldCompactSourcesEmit();
    bool singleFace = WorldSkyBeamGrid(query, beam, disks);
    vec3 light = vec3(0.0);
#ifdef NPGS_SKY_INDEPENDENT
    vec3 extent = beam.Extent + WorldSkyGridMargin(disks, query.OriginDistance);
    bool coarse = !query.Grid && max(extent.x, max(extent.y, extent.z)) <= 0.18;
#else
    const bool coarse = false;
#endif
    uint forestEnd = query.Grid || coarse ? 0u : (disks ? SkyDimensions.x : SkyDimensions.y);
    uint index = 0u, end = 0u;
    if (disks && query.Owner != 0xffffffffu)
    {
        index = query.Owner;
        end = WorldSkyHotNode(index).Links.x;
    }
    for (;;)
    {
        if (index >= end)
        {
            if (forestEnd != 0u)
            {
                index = 0u;
                end = forestEnd;
                forestEnd = 0u;
            }
            else
            {
#ifdef NPGS_SKY_INDEPENDENT
                if (coarse) index = WorldSkyNextCoarseRoot(query, extent, disks);
                else
#endif
                if (query.Grid) index = WorldSkyNextBeamCell(query, disks, singleFace);
                else break;
                if (index == 0xffffffffu) break;
                end = WorldSkyHotNode(index).Links.x;
            }
        }
        WorldSkyBounds node = WorldSkyHotNode(index);
        bool descend = WorldSkyBeamNode(index, node, origin, originLow, time,
            query.OriginDistance, beam, shift, light);
        index = descend ? index + 1u : node.Links.x;
    }
    return light;
#endif
}

// 周期帐篷核的所有圈数用等差数列求和；宽度增加时光量不随绕行次数增加。
float WorldSkyPeriodicTent(float angle, float width)
{
    const float period = 6.28318530718;
    if (width < 0.5 * period) return max(0.0, 1.0 - abs(angle) / width) / width;
    if (width > 128.0 * period) return 1.0 / period;
    float first = ceil((-width - angle) / period);
    float last = floor((width - angle) / period);
    float split = clamp(floor(-angle / period), first - 1.0, last);
    float left = split - first + 1.0;
    float right = last - split;
    float absoluteSum = -(left * angle + 0.5 * period * left * (first + split))
        + right * angle + 0.5 * period * right * (split + 1.0 + last);
    return max(0.0, left + right - absoluteSum / width) / width;
}

float WorldSkyPeriodicSlope(float angle, float width)
{
    const float period = 6.28318530718;
    if (width < 0.5 * period)
        return abs(angle) > width ? 0.0 : (angle <= 0.0 ? 1.0 : -1.0) / (width * width);
    if (width > 128.0 * period) return 0.0;
    float first = ceil((-width - angle) / period);
    float last = floor((width - angle) / period);
    float split = clamp(floor(-angle / period), first - 1.0, last);
    return (2.0 * split - first - last + 1.0) / (width * width);
}

vec3 WorldSkyProductMoment(uint index, vec2 weight, vec3 u, vec3 v)
{
    vec3 firstU = SkyNodes[index].First[0].rgb * u.x
        + SkyNodes[index].First[1].rgb * u.y + SkyNodes[index].First[2].rgb * u.z;
    vec3 firstV = SkyNodes[index].First[0].rgb * v.x
        + SkyNodes[index].First[1].rgb * v.y + SkyNodes[index].First[2].rgb * v.z;
    vec3 second = SkyNodes[index].Second[0].rgb * (u.x * v.x)
        + SkyNodes[index].Second[1].rgb * (u.y * v.y)
        + SkyNodes[index].Second[2].rgb * (u.z * v.z)
        + SkyNodes[index].Second[3].rgb * (u.x * v.y + u.y * v.x)
        + SkyNodes[index].Second[4].rgb * (u.x * v.z + u.z * v.x)
        + SkyNodes[index].Second[5].rgb * (u.y * v.z + u.z * v.y);
    return max(vec3(0.0), SkyNodes[index].Flux.rgb * (weight.x * weight.y)
        + firstU * weight.y + firstV * weight.x + second);
}

bool WorldSkyBandNode(uint current, WorldSkyBounds node, vec3 origin, vec3 originLow, float time, float travel,
    vec3 direction, vec3 tangent, vec3 normal, float longitudeWidth,
    float height, float latitudeIntegral, vec2 longitudeBoundary, float shift, inout vec3 light)
{
    vec4 cone = node.Cone;
    uvec2 links = node.Links.xy;
    bool hole = current >= SkyDimensions.y;
    if (hole && CatalogOptions.w == 0u && !any(greaterThan(node.Flux.rgb, vec3(0.0)))) return false;
    float nearest = node.Distance.x - travel;
    float parallax = nearest > 0.0 ? 2.0 * travel / nearest : 2.0;
    float extent = WorldSkyAngularExtent(node, travel);
    float bound = cone.w + parallax + extent;
    float z = dot(cone.xyz, normal);
    if (abs(z) > height + bound) return false;
    // 经度扇区的两条边界是过球心的平面；直接用平面距离拒绝，避免节点级 atan。
    float along = dot(cone.xyz, direction), across = dot(cone.xyz, tangent);
    if (longitudeWidth < 3.14159265359
        && abs(across) * longitudeBoundary.x - along * longitudeBoundary.y > bound) return false;
    bool compactCache = hole && SkyNodes[current].Second[5].w == (CatalogOptions.w != 0u ? 2.0 : 1.0)
        && nearest > 0.0 && SkyNodes[current].Second[4].w * (node.Distance.x / nearest)
            < 0.1 * CatalogPhotometry.z / 6.28318530718;
    bool cached = (!hole || compactCache) && travel < 0.001 * node.Distance.x
        && (parallax + extent) < SkySampling.x * min(height, longitudeWidth);
    if (!cached && links.y == 0xffffffffu) return true;
    float radial = sqrt(max(1e-20, 1.0 - z * z));
    float angularBound = bound / max(radial - bound, 1e-10);
    float longitude = 0.0;
    bool small = bound / height + angularBound / longitudeWidth < 1.0 / 128.0;
    if (cached && (small || (abs(z) > bound && abs(z) < height - bound
        && angularBound * angularBound < longitudeWidth / 256.0)))
        longitude = atan(across, along);
    float slope = 0.0;
    bool piece = false;
    if (cached && !small && abs(z) > bound && abs(z) < height - bound
        && angularBound * angularBound < longitudeWidth / 256.0)
    {
        slope = WorldSkyPeriodicSlope(longitude, longitudeWidth);
        piece = slope == WorldSkyPeriodicSlope(longitude - angularBound, longitudeWidth)
            && slope == WorldSkyPeriodicSlope(longitude + angularBound, longitudeWidth);
    }
    float latitudeWeight = 0.0, longitudeWeight = 0.0;
    if (cached && (small || piece))
    {
        latitudeWeight = max(0.0, 1.0 - abs(z) / height) / latitudeIntegral;
        longitudeWeight = WorldSkyPeriodicTent(longitude, longitudeWidth);
        if (small) light += node.Flux.rgb * (latitudeWeight * longitudeWeight);
        else
        {
            vec3 gradient = (dot(cone.xyz, direction) * tangent
                - dot(cone.xyz, tangent) * direction) / (radial * radial);
            light += WorldSkyProductMoment(current, vec2(longitudeWeight, latitudeWeight),
                slope * gradient, -sign(z) * normal / (height * latitudeIntegral));
        }
    }
    else if (links.y == 0xffffffffu) return true;
    else
    {
        CatalogStar star = WorldSkyStarRelative(links.y, origin, originLow, time, min(height, longitudeWidth));
        vec3 relative = star.PositionRadius.xyz;
        float distance = CatalogDistance(relative);
        vec3 sourceDirection = relative / distance;
        float angularRadius = star.PositionRadius.w / distance;
        vec3 emission = star.RadianceTemperature.rgb;
        if (hole)
        {
            if (6.28318530718 * WorldCatalogGravityRadius(star) >= 0.1 * CatalogPhotometry.z * distance) return false;
            angularRadius = star.Properties.z * WorldCatalogCompactRadius(star) / distance;
            emission = WorldCatalogDiskRadiance(star, sourceDirection, shift);
        }
        z = dot(sourceDirection, normal);
        longitude = atan(dot(sourceDirection, tangent), dot(sourceDirection, direction));
        latitudeWeight = WorldSourceAxisDistribution(z / height,
            0.88622692545 * angularRadius / height) / latitudeIntegral;
        longitudeWeight = WorldSkyPeriodicTent(longitude, longitudeWidth);
        light += emission * (3.14159265359 * angularRadius * angularRadius * latitudeWeight * longitudeWeight);
    }
    return false;
}

vec3 WorldSkyBandLight(vec3 origin, vec3 originLow, float time, vec3 direction, vec3 tangent,
    float longitudeWidth, float latitudeWidth, float shift)
{
    vec3 normal = WorldDirection(cross(direction, tangent));
    float height = latitudeWidth;
    float latitudeIntegral = height <= 1.0 ? height : 2.0 - 1.0 / height;
    vec2 longitudeBoundary = vec2(cos(longitudeWidth), sin(longitudeWidth));
    vec3 light = vec3(0.0);
    vec3 anchorOffset = WorldSkyAnchorOffset(origin, originLow);
    float travel = CatalogDistance(anchorOffset);
    // 球面面积元为 d(longitude) d(sin(latitude))；全天或细环均不以最大轴平方归一。
#ifdef NPGS_SKY_PARALLEL
    if(longitudeWidth<0.65 && height<0.5)
    {
        // z=sin(latitude); tangential longitude and latitude bound each
        // Cartesian component even when the band crosses a cube face seam.
        float sagitta=1.0-cos(longitudeWidth)*sqrt(1.0-height*height);
        vec3 extent=abs(tangent)*sin(longitudeWidth)+abs(normal)*height+abs(direction)*sagitta;
        WorldSkyStartBeamStack(direction,extent,sqrt(2.0*sagitta),travel);
    }
    else if(height<0.05 && WorldSkyGridMargin(WorldCompactSourcesEmit(),travel)<0.04)
        WorldSkyStartStripStack(direction,vec3(2.0),2.0,travel,normal,height);
    else WorldSkyStartStack();
    uint count=WorldSkyStackCount;
    while(count!=0u)
    {
        uint index=WorldSkyPopNode(count);
        uvec2 split=uvec2(0xffffffffu);
        uint localEnd = 0u;
        bool localTraversal = false;
        while (index != 0xffffffffu)
        {
            WorldSkyBounds node = WorldSkyHotNode(index);
            bool descend = WorldSkyBandNode(index, node, origin, originLow, time, travel, direction, tangent,
                normal, longitudeWidth, height, latitudeIntegral, longitudeBoundary, shift, light);
            if (localTraversal)
            {
                index = descend ? index + 1u : node.Links.x;
                if (index >= localEnd) break;
            }
            else if (descend && (count > 960u || (count>=32u && node.Links.x-index==3u)))
            {
                localTraversal = true;
                localEnd = node.Links.x;
                ++index;
            }
            else
            {
                if (descend) split=uvec2(index+1u,node.Links.z);
                break;
            }
        }
        WorldSkyPushBatch(split,count);
    }
    return light;
#else
    uint index = 0u, skipUntil = 0u;
    uint end = WorldCompactSourcesEmit() ? SkyDimensions.x : SkyDimensions.y;
    while (index < end)
    {
        WorldSkyBounds node = WorldSkyHotNode(index);
        bool descend = false;
        if (index >= skipUntil)
        {
            descend = WorldSkyBandNode(index, node, origin, originLow, time, travel, direction, tangent,
                normal, longitudeWidth, height, latitudeIntegral, longitudeBoundary, shift, light);
            if (!descend) skipUntil = node.Links.x;
        }
        index = WorldSkyDescend(descend) ? index + 1u : node.Links.x;
    }
    return light;
#endif
}

vec3 WorldSkyBeamLight(WorldRay ray, WorldSkyBeam beam, float shift)
{
    vec4 origin = ray.Event, originLow = ray.EventLow;
    WorldAddOffset(origin, originLow, -Scene.CameraEvent);
    return WorldSkyBeamLight(origin.xyz, originLow.xyz,
        (ray.Event.w - Scene.FrameTime) + ray.EventLow.w, beam, shift);
}

vec3 WorldSkyBandLight(WorldRay ray, vec3 direction, vec3 tangent,
    float longitudeWidth, float latitudeWidth, float shift)
{
    vec4 origin = ray.Event, originLow = ray.EventLow;
    WorldAddOffset(origin, originLow, -Scene.CameraEvent);
    return WorldSkyBandLight(origin.xyz, originLow.xyz,
        (ray.Event.w - Scene.FrameTime) + ray.EventLow.w,
        direction, tangent, longitudeWidth, latitudeWidth, shift);
}

// 实际出射方向给出主值角；路径扫角只提供像素间完整绕行的整数部分。
vec2 WorldSkyPeriodicSpan(vec3 direction, vec3 dx, vec3 dy, vec4 turn, vec2 gradient)
{
    vec3 tangent = cross(turn.xyz, direction);
    float tangentSquared = dot(tangent, tangent);
    vec2 angle = 2.0 * asin(min(0.5 * vec2(length(dx), length(dy)), vec2(1.0)));
    if (tangentSquared == 0.0)
    {
        vec2 cycles = round(gradient / 6.28318530718);
        return mix(vec2(0.0), abs(gradient), notEqual(cycles, vec2(0.0)));
    }
    vec2 phaseSign = sign(vec2(dot(dx, tangent), dot(dy, tangent)));
    vec2 phase = angle * phaseSign;
    const float period = 6.28318530718;
    vec2 cycles = round((gradient - phase) / period);
    // 没跨整圈时，使用真实二维映射；非共面性不能把已识别的跨圈覆盖清零。
    return abs(cycles) * period + sign(cycles) * phase;
}

vec3 WorldSkyAngularDifference(vec3 direction, vec3 difference, vec3 orbitAxis)
{
    vec3 tangent = difference - direction * dot(direction, difference);
    float chordSquared = dot(difference, difference);
    if (chordSquared <= 0.0004) return tangent;
    float angle = 2.0 * asin(min(0.5 * sqrt(chordSquared), 1.0));
    float tangentSquared = dot(tangent, tangent);
    if (tangentSquared > 0.0) return tangent * (angle * inversesqrt(tangentSquared));
    tangent = cross(orbitAxis, direction);
    if (dot(tangent, tangent) == 0.0) tangent = WorldSourceFrame(direction)[0];
    return normalize(tangent) * angle;
}

vec3 WorldSkyPointLight(WorldRay ray, vec3 dx, vec3 dy, bool validX, bool validY, vec2 turnGradient)
{
    vec3 direction = WorldDirection(-ray.Momentum.xyz);
    if (!validX) turnGradient.x = 0.0;
    if (!validY) turnGradient.y = 0.0;
    vec2 span = WorldSkyPeriodicSpan(direction, validX ? dx : vec3(0.0),
        validY ? dy : vec3(0.0), ray.PathTurn, turnGradient);
    if (validX) dx = WorldSkyAngularDifference(direction, dx, ray.PathTurn.xyz);
    if (validY) dy = WorldSkyAngularDifference(direction, dy, ray.PathTurn.xyz);
    // 周期带和像素核必须使用同一有效切向差分，不能重新跨捕获边界求宽轴。
    WorldSkyTangentFootprint(direction, dx, dy, validX, validY);
    WorldSkyBeam beam = WorldSkyArcWidth==0.0 ? WorldSkyBeamFromTangents(direction,dx,dy)
        : WorldMakeSkyBeam(direction,dx,dy,true,true);
    float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
    float xx = dot(dx, dx), yy = dot(dy, dy), xy = dot(dx, dy);
    float largest = 0.5 * (xx + yy + length(vec2(xx - yy, 2.0 * xy)));
    vec2 axis = abs(xy) > 1e-20 ? normalize(vec2(xy, largest - xx))
        : (xx >= yy ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
    vec3 tangent = dx * axis.x + dy * axis.y;
    float major = sqrt(largest);
    float area=WorldSkyArcWidth==0.0 ? beam.Area : abs(dot(WorldPreciseCross(dx,dy),direction));
    float minor=area/max(major,1e-20);
    if (!validX) turnGradient.x = 0.0;
    if (!validY) turnGradient.y = 0.0;
    float winding = length(span);
    float width = max(major, winding);
    float band = smoothstep(0.125, 0.25, width);
    vec3 light = vec3(0.0);
    if (band < 1.0) light = WorldSkyBeamLight(ray, beam, shift);
    if (band > 0.0)
    {
        if (winding > major && length(ray.PathTurn.xyz) > 0.9 * ray.PathTurn.w)
        {
            vec3 orbitTangent = cross(ray.PathTurn.xyz, direction);
            if (dot(orbitTangent, orbitTangent) > 0.0) tangent = orbitTangent;
        }
        vec3 wide = WorldSkyBandLight(ray,
            direction, WorldDirection(tangent), width, minor, shift);
        light = mix(light, wide, band);
    }
    return WorldSkyEmission(light, ray.UniverseOffset) * pow(shift, 4.0);
}

#endif

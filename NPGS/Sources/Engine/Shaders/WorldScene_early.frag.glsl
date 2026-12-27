#version 450
#pragma shader_stage(fragment)
#ifndef NPGS_WORLD_LOCAL_KIND
#define NPGS_WORLD_LOCAL_KIND 0
// The camera-domain dispatcher uses this program only for a grid-free,
// disk-free Hamilton domain. Dense surfaces and extension are independent.
#define NPGS_NO_SINGLE_MATERIALS
#define NPGS_SINGLE_PRECOMPUTE
#endif
#include "WorldScene_transport.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_state.glsl"
#if NPGS_WORLD_LOCAL_KIND == 0
#include "WorldScene_critical.glsl"
#endif

#include "WorldScene_coarse_grid.glsl"

#if NPGS_WORLD_LOCAL_KIND == 2
// Adjacent raster quads consume consecutive queue slots. The trailing
// blocks have their actual width and height, including odd framebuffers.
uint WorldPackedInvocation(uvec2 pixel,uvec2 grid)
{
    uvec2 base=pixel & ~uvec2(7u,3u);
    uvec2 span=min(grid-base,uvec2(8u,4u));
    uvec2 offset=pixel-base;
    return base.y*grid.x + base.x*span.y + offset.y*span.x + offset.x;
}
#endif

void main()
{
    bool coarse = Tile.Sampling == 1u || Tile.Sampling == 12u;
    uint stride = Tile.Domain & 255u;
    if (stride==0u) stride=2u;
    bool hierarchy=(Tile.Domain & 0x80000000u)!=0u;
    uint parent=(Tile.Domain>>8u)&255u;
    uvec2 size=uvec2(Scene.Resolution);
    uint parentBase=WorldCoarseBase(parent);
    uint childBase=WorldCoarseBase(stride);
    WorldSourcePixelStride = coarse ? float(stride) : 1.0;
#if NPGS_WORLD_LOCAL_KIND == 0
    SingleMaterialPixelStride = WorldSourcePixelStride;
#endif
    vec2 pixel = WorldSourcePixelStride * floor(gl_FragCoord.xy) + 0.5;
    uint index = WorldRayIndex();
    bool packed=false;
#if NPGS_WORLD_LOCAL_KIND == 2
    bool packedAnchor=Tile.Sampling==12u;
    packed=packedAnchor || Tile.Sampling==10u;
    if(packed)
    {
        uvec2 grid=packedAnchor ? (size+stride-1u)/stride : size;
        index=WorldPackedInvocation(uvec2(gl_FragCoord.xy)-Tile.TileOrigin,grid);
    }
    if(packedAnchor)
    {
        if(gl_HelperInvocation) return;
        uint queue=WorldResidualQueue(stride);
        if(index>=CoarseCellAccepted[queue]) return;
        index=CoarseCellAccepted[queue+1u+index];
        pixel=vec2(stride*uvec2(index%Tile.TileWidth,index/Tile.TileWidth))+0.5;
    }
    else if(packed)
    {
        if(gl_HelperInvocation) return;
        uvec2 grid=size/stride;
        uint queue=WorldResidualQueue(stride);
        uint perCell=stride*stride-1u;
        uint slot=index/perCell;
        if(slot>=CoarseCellAccepted[queue]) return;
        uint cell=CoarseCellAccepted[queue+1u+slot];
        uint offset=1u+index%perCell;
        uvec2 target=stride*uvec2(cell%grid.x,cell/grid.x)+uvec2(offset%stride,offset/stride);
        pixel=vec2(target)+0.5;
        index=target.y*size.x+target.x;
    }
#endif
    uint parentIndex=0u;
    if(hierarchy && !packed)
    {
        uvec2 cell=uvec2(pixel)/parent;
        uint width=(size.x+parent-1u)/parent;
        parentIndex=parentBase+cell.y*width+cell.x;
        if(coarse && stride<parent)
        {
            if(gl_HelperInvocation) return;
            if (!WorldNeedsChildTrace(uvec2(pixel),index,stride,parent,parentIndex,childBase,size,cell,width)) return;
        }
    }
    WorldRay ray = WorldInitialRay(pixel);
#if NPGS_WORLD_LOCAL_KIND == 0
    bool cameraFrame = hierarchy && (Tile.Domain & 0x10000000u) != 0u;
    if (cameraFrame && coarse && stride == parent && index == 0u && !gl_HelperInvocation)
        CameraCriticalFrame = WorldPrepareCriticalFrame(ray, Scene.CameraDomain);
#endif
    int domain = ray.Status == 1 ? Scene.CameraDomain : 0;
    if (domain != 0 && ray.FirstObject == 0) ray.FirstObject = domain;
    if (!coarse && !packed)
    {
#if NPGS_WORLD_LOCAL_KIND == 0
        vec2 critical = cameraFrame ? WorldCriticalAtMomentum(CameraCriticalFrame, ray.Momentum)
            : WorldCriticalMinimum(ray, Scene.CameraDomain);
        float margin = 4.0 * (abs(dFdxFine(critical.x)) + abs(dFdyFine(critical.x)));
        bool selected = abs(critical.x) <= 0.25 + margin
            && any(notEqual(uvec2(pixel) % (hierarchy ? parent : stride), uvec2(0)));
#else
        bool selected=false;
#endif
        if(hierarchy && CoarseCellAccepted[parentIndex]==0u
            && any(notEqual(uvec2(pixel)%stride,uvec2(0))))
        {
            uvec2 cell=uvec2(pixel)/stride;
            uint childWidth=(size.x+stride-1u)/stride;
            selected=selected || CoarseCellAccepted[childBase+cell.y*childWidth+cell.x]==0u;
        }
        if (gl_HelperInvocation) return;
        if (!selected)
        {
            Continuation[index].Kind = -2;
            return;
        }
    }
    else if (gl_HelperInvocation) return;
    if (domain != 0) TraceWorldDomain(domain, ray);
    WorldOpticalState optical = WorldOpticalState(ray.Event, ray.EventLow, ray.Momentum,
        ray.Radiance, ray.Transmittance, ray.ObserverEnergy, ray.Status, ray.Crossings,
        ray.FirstObject, ray.ObservationSystem, ray.PathTurn, ivec4(ray.UniverseOffset, ray.SpaceSide,
        ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
    if (coarse)
        Coarse[childBase+index] = WorldCoarseSample(optical,
            ivec4(domain, ray.FirstObject, ray.Crossings, WorldDomainKind(domain)));
    else
    {
        StoreWorldOptical(index, optical);
        // 无效平直状态由读取端生成，不写入未使用的三个四维向量。
        Continuation[index] = WorldContinuationState(false, domain, 0, -1);
    }
}

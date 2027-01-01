#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;

#if NPGS_WORLD_PASS == 1 || NPGS_WORLD_PASS == 3
#define NPGS_WORLD_LOCAL_KIND (NPGS_WORLD_PASS - 1)
#endif

#include "WorldScene_transport.glsl"

#if NPGS_WORLD_PASS == 0
#include "WorldScene_camera.glsl"
#include "WorldScene_proxy.glsl"
#endif
#if NPGS_WORLD_PASS == 5
#define NPGS_CATALOG_RASTER_BACKGROUND
#include "WorldScene_background.glsl"
#include "WorldSky_unresolved.glsl"
#include "Common/WorldOrbitDepth.glsl"

// Orbit guides use straight screen projection. The single-hole adapters
// retain the incident ray on capture, not a hit event. Never use that entry
// point as depth, even when the solver reports a non-escaping trajectory.
void WorldCompactOrbitDepth(WorldRay ray)
{
    if (ray.UniverseOffset != 0 || ray.SpaceSide != 1 || Scene.Debug != 0) return;
    if (ray.Status != BH_CAPTURED && ray.Status != BH_OPAQUE) return;
    if (any(notEqual(ray.Transmittance, vec3(0.0)))) return;
    if (!WorldNeedsOrbitDepth()) return;
    if (!TransportStationary)
    {
        // BinaryCaptured terminates on the actual state written by the integrator.
        if (ray.Status == BH_CAPTURED)
            WorldStoreOrbitDepth(WorldDepthEncode(length(WorldCameraRelativeEvent(ray.Event, ray.EventLow).xyz)));
        return;
    }

    vec3 centerLow;
    Kinematics motion = ReadWorldKinematics(ray.Event, ray.EventLow, centerLow);
    bool first = motion.M1 > 0.0;
    float mass = first ? motion.M1 : motion.M2;
    if (!(mass > 0.0)) return;
    vec3 spin = (first ? motion.a1_up : motion.a2_up) / mass;
    float a2 = dot(spin, spin);
    float discriminant = (1.0 - a2) - WorldSingleChargeSquared(motion) / mass / mass;
    float polar;
    if (ray.Status == BH_CAPTURED)
    {
        if (!(discriminant >= 0.0)) return;
        polar = 1.0 + sqrt(discriminant);
    }
    else
    {
        // An opaque disk/debug result alone does not imply a stellar surface.
        SetWorldMaterial(TransportDomain);
        polar = 2.0 * CurrentDenseSurface.Radius;
        if (!(polar > 0.0) || (discriminant >= 0.0 && polar <= 1.0 + sqrt(discriminant))) return;
    }

    // Constant Kerr r is an oblate spheroid in the comoving chart. Rationalize
    // its axis scale so that the zero-spin limit needs no axis normalization.
    float equator = sqrt(polar * polar + a2);
    vec4 shape = vec4(spin, 1.0 / (polar * (equator + polar)));
    vec3 center = first ? motion.X1_up : motion.X2_up;
    vec3 velocity = first ? motion.V1_up : motion.V2_up;
    vec4 relative = WorldDifference(ray.Event, ray.EventLow,
        vec4(center, ray.Event.w), vec4(centerLow, ray.EventLow.w));
    float speed = length(ray.Momentum.xyz);
    if (!(speed > 0.0)) return;
    vec4 tangent = -ray.Momentum / speed;
    vec3 roots = SpheroidInterval(WorldBoost(relative, velocity).xyz,
        WorldBoost(tangent, velocity).xyz, mass * equator, shape);
    if (roots.z == 0.0 || !(roots.x >= 0.0)) return;
    vec4 hit, low;
    WorldLineEvent(ray.Event, ray.EventLow, tangent, roots.x, hit, low);
    WorldStoreOrbitDepth(WorldDepthEncode(length(WorldCameraRelativeEvent(hit, low).xyz)));
}
#endif

#if NPGS_WORLD_PASS == 0 || NPGS_WORLD_PASS == 5
#define NPGS_WORLD_QUEUE_WRITE
#include "WorldLocalQueue.glsl"
#endif
#include "WorldScene_state.glsl"

bool WorldSampleFlatSegments = true;

int EnterNextWorldDomain(inout WorldRay ray, int departedDomain)
{
    float distance, distanceLow;
    int domain = WorldNextDomain(ray, departedDomain, distance, distanceLow);
    if (domain == 0)
    {
        // 无下一引力域时保留真实出口，终端背景由天空缓存消费。
        return 0;
    }
    vec4 origin = ray.FlatLine.Valid ? ray.FlatLine.Origin : ray.Event;
    vec4 momentum = ray.FlatLine.Valid ? ray.FlatLine.Momentum : ray.Momentum;
    vec4 originLow = ray.FlatLine.Valid ? ray.FlatLine.OriginLow : ray.EventLow;
    vec4 entry, entryLow;
    WorldLineEvent(origin, originLow, -momentum / momentum.w, distance, entry, entryLow);
    WorldAddOffset(entry, entryLow, -distanceLow * momentum / momentum.w);
#if NPGS_WORLD_PASS == 0
    // 所有平直代理体积在代理深度后的同一光栅阶段合成。
#else
    // 平直段材质在下一局部域的入射阶段消费；恢复阶段只负责几何调度。
#endif
    ray.Event = entry;
    ray.EventLow = entryLow;
    return domain;
}

void ResumeWorldRay(inout WorldRay ray)
{
    // 黑洞返回真实出口事件与四动量；后续直线由世界层建立。
    ray.FlatLine.Origin = ray.Event;
    ray.FlatLine.OriginLow = ray.EventLow;
    ray.FlatLine.Momentum = ray.Momentum;
    ray.FlatLine.Valid = true;
    WorldAddOffset(ray.Event, ray.EventLow, -0.01 * ray.Momentum / ray.Momentum.w);
}

#if NPGS_WORLD_PASS >= 4 && NPGS_WORLD_PASS <= 6
float WorldExitAngularWidth(WorldRay ray, int domain)
{
    // 在任何逐像素分支和 SSBO 写入前计算 quad 导数；不读取正在改写的邻点缓冲。
    vec3 direction = WorldDirection(ray.Momentum.xyz);
    vec3 dx = dFdxFine(direction);
    vec3 dy = dFdyFine(direction);
    vec4 route = vec4(float(domain), float(ray.Status), float(ray.UniverseOffset), float(ray.SpaceSide));
    if (gl_HelperInvocation) route.x = -1.0;
    vec4 routeDx = dFdxFine(route);
    vec4 routeDy = dFdyFine(route);
    // 不跨捕获边界、不同引力域或不同宇宙拼接光束。
    if (any(notEqual(routeDx, vec4(0.0)))) dx = vec3(0.0);
    if (any(notEqual(routeDy, vec4(0.0)))) dy = vec3(0.0);
    vec2 widths = WorldDifferentialWidths(dx, dy) / WorldSourcePixelStride;
    WorldSourceAngularMinimum = widths.y;
    float width = widths.x;
    return isnan(width) || isinf(width) ? ray.SourceAngularWidth : max(ray.SourceAngularWidth, width);
}
#endif

#if NPGS_WORLD_PASS == 0
#include "WorldScene_coarse_grid.glsl"
uint CoarseCellIndex(uvec2 pixel, uint stride)
{
    if ((Tile.Domain & 0x40000000u) != 0u)
    {
        uvec2 local = pixel - Tile.CoarseOrigin;
        return local.y * Tile.CoarseWidth + local.x;
    }
    uint width = (uint(Scene.Resolution.x) + stride - 1u) / stride;
    return WorldCoarseBase(stride) + pixel.y * width + pixel.x;
}
WorldCoarseSample ReadCoarseSample(uvec2 pixel, uint stride)
{
    uvec2 local = pixel - Tile.CoarseOrigin;
    uint width = WorldHierarchicalGrid() ? (uint(Scene.Resolution.x) + stride - 1u) / stride : Tile.CoarseWidth;
    return Coarse[WorldCoarseBase(stride) + local.y * width + local.x];
}

// Compare flat rays at a shared transverse plane; motion along the ray is a parameter choice.
float AlignCoarseExit(inout WorldCoarseSample value, WorldCoarseSample anchor, vec3 normal)
{
    vec4 delta = WorldDifference(value.Optical.Event, value.Optical.EventLow, anchor.Optical.Event, anchor.Optical.EventLow);
    vec4 tangent = value.Optical.Momentum / value.Optical.Momentum.w;
    float shift = dot(delta.xyz, normal) / dot(tangent.xyz, normal);
    WorldAddOffset(value.Optical.Event, value.Optical.EventLow, -shift * tangent);
    return shift;
}

// A straight outgoing ray may be labelled at any point on its line. Remove
// free flight to the aperture plane when measuring curvature of the exit map.
vec4 WorldImpactDifference(WorldCoarseSample sampleRay,WorldCoarseSample anchor,vec3 normal,float lever)
{
    vec4 delta=WorldDifference(sampleRay.Optical.Event,sampleRay.Optical.EventLow,
        anchor.Optical.Event,anchor.Optical.EventLow);
    vec3 v=WorldDirection(sampleRay.Optical.Momentum.xyz);
    float cosine=dot(v,normal);
    vec3 slope=(v-cosine*normal)/cosine;
    float delay=0.5*dot(v-normal,v-normal)/cosine*sign(sampleRay.Optical.Momentum.w);
    return delta-lever*vec4(slope,delay);
}

// Squared displacement in pixels of an outgoing direction error. The two
// nonzero image differentials define its anisotropic angular footprint.
float WorldPencilError(vec3 error,vec3 normal,vec3 dx,vec3 dy,float angle)
{
    error-=normal*dot(error,normal);
    float area=dot(cross(dx,dy),normal);
    vec2 side=vec2(dot(cross(dx,error),normal),dot(cross(dy,error),normal));
    float p=angle*angle;
    return (p*dot(error,error)+dot(side,side))/(area*area+p*(dot(dx,dx)+dot(dy,dy)+p));
}

vec3 WorldEdgeCurvature(uvec2 base,uvec2 axis,uint stride,WorldCoarseSample first,vec3 next)
{
    WorldCoarseSample previous=ReadCoarseSample(base-axis,stride);
    if(any(notEqual(previous.Route,first.Route)) || previous.Optical.Status!=1
        || previous.Optical.ObservationSystem!=first.Optical.ObservationSystem
        || any(notEqual(previous.Optical.Topology.xyz,first.Optical.Topology.xyz))) return vec3(0.0);
    vec3 a=WorldDirection(previous.Optical.Momentum.xyz);
    vec3 b=WorldDirection(first.Optical.Momentum.xyz);
    vec3 left=b-a,right=next-b;
    return dot(a,b)>0.96 && dot(left,right)>0.0 ? right-left : vec3(0.0);
}

bool WorldUsesRayPencil(int kind)
{
    return kind == 2 || (Tile.Domain & 0x10000000u) != 0u;
}

// The bilinear patch reproduces a constant gradient. Estimate its missing
// pure-axis curvature using the preceding real samples, including the mixed
// difference to detect a sharp change of optical response inside the patch.
bool WorldMaterialSmooth(vec3 a, vec3 b, vec3 c, vec3 d, vec3 left, vec3 up, float tolerance)
{
    vec3 upper = max(max(a, b), max(c, d));
    vec3 error = abs(left - a + (b - a)) + abs(up - a + (c - a))
        + 2.0 * abs((d - c) - (b - a));
    return all(lessThanEqual(error, (8.0 * tolerance) * upper));
}

bool CompatibleCoarseSamples(WorldCoarseSample a, WorldCoarseSample b,float lever,bool pencil)
{
    if (any(notEqual(a.Optical.Topology.xyz, b.Optical.Topology.xyz))) return false;
    if (a.Optical.ObservationSystem != b.Optical.ObservationSystem) return false;
    if (a.Optical.Status != b.Optical.Status || any(notEqual(a.Route, b.Route))) return false;
    if (a.Optical.Status < 0 || a.Optical.Status == 2) return false;
    float minimumDot=pencil ? 0.96 : (a.Route.w==2 ? 0.9995 : 0.99995);
    vec3 normal=WorldDirection(a.Optical.Momentum.xyz);
    if (dot(normal,WorldDirection(b.Optical.Momentum.xyz))<minimumDot) return false;
    float exitDistance = max(1.0, min(length(WorldCameraRelativeEvent(a.Optical.Event, a.Optical.EventLow).xyz),
        length(WorldCameraRelativeEvent(b.Optical.Event, b.Optical.EventLow).xyz)));
    vec4 delta=pencil ? WorldImpactDifference(b,a,normal,lever)
        : WorldDifference(b.Optical.Event,b.Optical.EventLow,a.Optical.Event,a.Optical.EventLow);
    float separation=length(delta.xyz);
    if (separation > (a.Route.w == 2 ? 0.05 : 0.02) * exitDistance) return false;
    if (abs(delta.w) > separation + 0.002 * exitDistance) return false;
    float shiftA = a.Optical.ObserverEnergy / max(abs(a.Optical.Momentum.w), 1e-20);
    float shiftB = b.Optical.ObserverEnergy / max(abs(b.Optical.Momentum.w), 1e-20);
    if (abs(shiftA - shiftB) > 0.02 * max(max(shiftA, shiftB), 1e-20)) return false;
    return true;
}

// 本域本身就是小发光源时，不能从粗点的材质结果推断其像素覆盖率。
bool WorldRequiresFineLocalSource(int domain)
{
    if (WorldDomainKind(domain) == 2) return false;
    TransportDomain = domain;
    SetWorldMaterial(domain);
    bool disk = (WorldSingleContent(domain) & 1) != 0;
    float radius = max(disk ? WorldCompactRadius(CurrentWorldMaterial) : 0.0,
        max(CurrentDenseSurface.Radius, CurrentDenseSurface.ApparentRadius));
    if (!(radius > 0.0)) return false;
    vec3 centerLow;
    Kinematics motion = ReadWorldKinematics(Scene.CameraEvent, vec4(0.0), centerLow);
    bool first = motion.M1 > 0.0;
    float mass = first ? motion.M1 : motion.M2;
    vec3 center = first ? motion.X1_up : motion.X2_up;
    return mass > 0.0 && 2.0 * mass * radius < 12.0 * WorldCenterPixelWidth(center, centerLow);
}

bool WorldCoarseRouteEligible(WorldCoarseSample coarse, int domain)
{
    bool emptyOwner=(Tile.Domain&0x18000000u)==0x10000000u && domain==Scene.CameraDomain;
    if(coarse.Route.x!=domain || (!emptyOwner && WorldRequiresFineLocalSource(domain))) return false;
    if (coarse.Optical.Status != 0 && coarse.Optical.Status != 1) return false;
    if (any(notEqual(coarse.Route.yzw, ivec3(domain, 0, WorldDomainKind(domain))))) return false;
    return true;
}

// A direct, fully absorbed trajectory has no outgoing direction, arrival
// time or redshift to resolve. A surrounding ring of traced rays excludes
// the observed shadow boundary; winding images retain full resolution.
bool WorldDirectAbsorption(WorldCoarseSample sampleRay, WorldCoarseSample anchor)
{
    return sampleRay.Optical.Status == 0 && sampleRay.Optical.PathTurn.w < 3.14159265
        && all(equal(sampleRay.Route, anchor.Route))
        && all(equal(sampleRay.Optical.Topology.xyz, anchor.Optical.Topology.xyz))
        && sampleRay.Optical.ObservationSystem == anchor.Optical.ObservationSystem
        && all(equal(sampleRay.Optical.Transmittance, vec3(0.0)))
        && all(equal(sampleRay.Optical.Radiance, vec3(0.0)));
}

bool WorldDirectAbsorptionCell(uvec2 base, uint stride, WorldCoarseSample a,
    WorldCoarseSample b, WorldCoarseSample c, WorldCoarseSample d)
{
    if (!WorldHierarchicalGrid() || a.Route.w != 2
        || !WorldDirectAbsorption(a,a) || !WorldDirectAbsorption(b,a)
        || !WorldDirectAbsorption(c,a) || !WorldDirectAbsorption(d,a)) return false;
    if (any(equal(base,uvec2(0))) || any(greaterThanEqual(stride*(base+2u),uvec2(Scene.Resolution))))
        return false;
    for (int y = -1; y <= 2; ++y)
        for (int x = -1; x <= 2; ++x)
            if (x == -1 || x == 2 || y == -1 || y == 2)
            {
                WorldCoarseSample neighbor = ReadCoarseSample(uvec2(ivec2(base)+ivec2(x,y)),stride);
                if (!WorldDirectAbsorption(neighbor,a)) return false;
            }
    return true;
}

// Validation terminates on the stored rays. It requires no camera ray or transport output.
bool WorldCoarseCellCorners(uvec2 base, uint stride, uint cellState, WorldCoarseSample coarse,
    out WorldCoarseSample b, out WorldCoarseSample c, out WorldCoarseSample d,
    out bool aligned, out bool pencil, out vec4 planeShifts)
{
    // 此处只插值局部出口；后续小源查询尚未发生，不复用粗点的命中结论。
    if (Scene.Debug != 0 || iGrid != 0) return false;
    if (any(greaterThanEqual(stride * (base + uvec2(1)), uvec2(Scene.Resolution)))) return false;
    b = ReadCoarseSample(base + uvec2(1, 0), stride);
    c = ReadCoarseSample(base + uvec2(0, 1), stride);
    d = ReadCoarseSample(base + uvec2(1), stride);
    bool cached = cellState != 0u;
    if (!cached && WorldDirectAbsorptionCell(base,stride,coarse,b,c,d))
    {
        pencil = aligned = false;
        planeShifts = vec4(0.0);
        return true;
    }
    pencil = cached ? (cellState == 2u || cellState == 3u) : WorldUsesRayPencil(coarse.Route.w);
    if (!cached && (Tile.Domain & 0x08000000u) != 0u)
    {
        vec3 ra=coarse.Optical.Radiance, rb=b.Optical.Radiance, rc=c.Optical.Radiance, rd=d.Optical.Radiance;
        vec3 ta=coarse.Optical.Transmittance, tb=b.Optical.Transmittance;
        vec3 tc=c.Optical.Transmittance, td=d.Optical.Transmittance;
        vec3 rMax=max(max(ra,rb),max(rc,rd)), tMax=max(max(ta,tb),max(tc,td));
        if (any(greaterThan(rMax-min(min(ra,rb),min(rc,rd)),0.025*rMax))
            || any(greaterThan(tMax-min(min(ta,tb),min(tc,td)),0.01*tMax)))
        {
            if (any(lessThanEqual(base,Tile.CoarseOrigin))) return false;
            WorldCoarseSample left=ReadCoarseSample(base-uvec2(1,0),stride);
            WorldCoarseSample up=ReadCoarseSample(base-uvec2(0,1),stride);
            if (any(notEqual(left.Route,coarse.Route)) || any(notEqual(up.Route,coarse.Route))
                || left.Optical.Status!=coarse.Optical.Status || up.Optical.Status!=coarse.Optical.Status
                || !WorldMaterialSmooth(ra,rb,rc,rd,left.Optical.Radiance,up.Optical.Radiance,0.018)
                || !WorldMaterialSmooth(ta,tb,tc,td,left.Optical.Transmittance,up.Optical.Transmittance,0.008))
            {
                // A bright textured disk can still use its established two-pixel
                // linear rule. The extended angular footprint needs a smooth response.
                if (stride != 2u) return false;
                pencil=false;
            }
        }
    }
    planeShifts = vec4(0.0);
    aligned = coarse.Optical.Status == 1 && b.Optical.Status == 1
        && c.Optical.Status == 1 && d.Optical.Status == 1;
    if (aligned)
    {
        vec3 normal = WorldDirection(coarse.Optical.Momentum.xyz);
        float minimumDot = pencil ? 0.96 : 0.99995;
        // A shared transverse plane is well conditioned throughout this angular range.
        if (!cached && (dot(normal, WorldDirection(b.Optical.Momentum.xyz)) < minimumDot
            || dot(normal, WorldDirection(c.Optical.Momentum.xyz)) < minimumDot
            || dot(normal, WorldDirection(d.Optical.Momentum.xyz)) < minimumDot)) return false;
        planeShifts.y = AlignCoarseExit(b, coarse, normal);
        planeShifts.z = AlignCoarseExit(c, coarse, normal);
        planeShifts.w = AlignCoarseExit(d, coarse, normal);
    }
    pencil = pencil && aligned;
    vec3 centerDirection=WorldDirection(coarse.Optical.Momentum.xyz);
    vec3 observerOffset=WorldCameraRelativeEvent(coarse.Optical.Event,coarse.Optical.EventLow).xyz;
    float lever=dot(observerOffset,centerDirection);
    if (!cached && (!CompatibleCoarseSamples(coarse,b,lever,pencil) || !CompatibleCoarseSamples(coarse,c,lever,pencil)
        || !CompatibleCoarseSamples(coarse,d,lever,pencil))) return false;
    if (!cached && coarse.Optical.Status == 1)
    {
        // 四角混合差分用于识别弯曲过快的出口映射，不将其当作严格误差上界。
        float angle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
        vec3 bend = WorldDirection(coarse.Optical.Momentum.xyz) + WorldDirection(d.Optical.Momentum.xyz)
            - WorldDirection(b.Optical.Momentum.xyz) - WorldDirection(c.Optical.Momentum.xyz);
        vec4 eventBend = WorldDifference(coarse.Optical.Event, coarse.Optical.EventLow, b.Optical.Event, b.Optical.EventLow)
            + WorldDifference(d.Optical.Event, d.Optical.EventLow, c.Optical.Event, c.Optical.EventLow);
        float distance = max(1.0, length(WorldCameraRelativeEvent(coarse.Optical.Event, coarse.Optical.EventLow).xyz));
        float curvatureLimit = (coarse.Route.w == 2 ? 0.5 : 0.05) * angle;
        // Bilinear interpolation reproduces the mixed quadratic term. Its pure-axis
        // midpoint error is h² f''/8 on each axis. Reserve half the budget for
        // variation of curvature within the cell; topology checks stay independent.
        if (coarse.Route.w != 2 && stride > 2u) curvatureLimit *= 2.0;
        vec3 dx=WorldDirection(b.Optical.Momentum.xyz)-centerDirection;
        vec3 dy=WorldDirection(c.Optical.Momentum.xyz)-centerDirection;
        if(pencil)
        {
            // Bilinear reconstruction reproduces the xy term. Reject a fold
            // when the four one-sided Jacobians disagree on orientation.
            vec3 oppositeX=WorldDirection(d.Optical.Momentum.xyz)-WorldDirection(c.Optical.Momentum.xyz);
            vec3 oppositeY=WorldDirection(d.Optical.Momentum.xyz)-WorldDirection(b.Optical.Momentum.xyz);
            vec4 jacobian=vec4(dot(cross(dx,dy),centerDirection),dot(cross(dx,oppositeY),centerDirection),
                dot(cross(oppositeX,dy),centerDirection),dot(cross(oppositeX,oppositeY),centerDirection));
            if(any(lessThanEqual(jacobian*sign(jacobian.x),vec4(0.0)))) return false;
        }
        else if (length(bend)>curvatureLimit || length(eventBend.xyz)>curvatureLimit*distance
            || abs(eventBend.w)>curvatureLimit*distance) return false;
        if (pencil || stride > 2u)
        {
            // First differences measure magnification; pure and mixed second differences measure interpolation error.
            // These are local estimates, not a global bound across an unresolved caustic.
            if (any(lessThanEqual(base, Tile.CoarseOrigin))) return false;
            vec3 normal = WorldDirection(coarse.Optical.Momentum.xyz);
            for (int axis = 0; axis < 2; ++axis)
            {
                uvec2 delta = axis == 0 ? uvec2(1, 0) : uvec2(0, 1);
                WorldCoarseSample previous = ReadCoarseSample(base - delta, stride);
                WorldCoarseSample next = axis == 0 ? b : c;
                if (any(notEqual(previous.Route, coarse.Route))
                    || previous.Optical.Status != 1
                    || any(notEqual(previous.Optical.Topology.xyz, coarse.Optical.Topology.xyz))) return false;
                if (dot(normal, WorldDirection(previous.Optical.Momentum.xyz))
                    < (pencil ? 0.96 : 0.99995)) return false;
                AlignCoarseExit(previous, coarse, normal);
                vec3 second = WorldDirection(previous.Optical.Momentum.xyz) - 2.0 * normal
                    + WorldDirection(next.Optical.Momentum.xyz);
                vec4 secondEvent = WorldDifference(previous.Optical.Event, previous.Optical.EventLow,
                    coarse.Optical.Event, coarse.Optical.EventLow)
                    + WorldDifference(next.Optical.Event, next.Optical.EventLow,
                        coarse.Optical.Event, coarse.Optical.EventLow);
                if(pencil)
                {
                    vec4 impact=WorldImpactDifference(previous,coarse,normal,lever)
                        +WorldImpactDifference(next,coarse,normal,lever);
                    float budget=1.2*angle*distance;
                    if(WorldPencilError(second,normal,dx/float(stride),dy/float(stride),angle)>1.44
                        || length(impact.xyz)>budget || abs(impact.w)>budget) return false;
                }
                else if (length(second)>curvatureLimit || length(secondEvent.xyz)>curvatureLimit*distance
                    || abs(secondEvent.w)>curvatureLimit*distance) return false;
            }
        }
    }
    return true;
}

// Binding 42 stores local single-hole work after camera-cell expansion.
// Validation writes only accepted pencils here and the draw barrier publishes their coefficients.
layout(std430,set=1,binding=42) buffer WorldExitPatchBuffer { vec4 ExitPatch[]; };
const uint WorldExitPatchWords=15u;

bool WorldPrepareExitPatch(uint cell,uvec2 base,uint stride,WorldCoarseSample a,
    WorldCoarseSample b,WorldCoarseSample c,WorldCoarseSample d,vec4 shifts)
{
    if(!(WorldThreeGridLevels() || (Tile.Domain&0x10000000u)!=0u)
        || cell>=uint(ExitPatch.length())/WorldExitPatchWords) return false;
    if(b.Optical.Radiance!=a.Optical.Radiance || c.Optical.Radiance!=a.Optical.Radiance
        || d.Optical.Radiance!=a.Optical.Radiance || b.Optical.Transmittance!=a.Optical.Transmittance
        || c.Optical.Transmittance!=a.Optical.Transmittance || d.Optical.Transmittance!=a.Optical.Transmittance)
        return false;
    uint slot=cell*WorldExitPatchWords;
    ExitPatch[slot]=WorldDifference(b.Optical.Event,b.Optical.EventLow,a.Optical.Event,a.Optical.EventLow);
    ExitPatch[slot+1u]=WorldDifference(c.Optical.Event,c.Optical.EventLow,a.Optical.Event,a.Optical.EventLow);
    ExitPatch[slot+2u]=WorldDifference(d.Optical.Event,d.Optical.EventLow,a.Optical.Event,a.Optical.EventLow);
    ExitPatch[slot+3u]=shifts;
    vec3 left=WorldDirection(a.Optical.Momentum.xyz),right=WorldDirection(b.Optical.Momentum.xyz);
    vec3 bottom=WorldDirection(c.Optical.Momentum.xyz),corner=WorldDirection(d.Optical.Momentum.xyz);
    ExitPatch[slot+4u]=vec4(left,a.Optical.Momentum.w);
    ExitPatch[slot+5u]=vec4(right,b.Optical.Momentum.w);
    ExitPatch[slot+6u]=vec4(bottom,c.Optical.Momentum.w);
    ExitPatch[slot+7u]=vec4(corner,d.Optical.Momentum.w);
    const uvec2 x=uvec2(1,0),y=uvec2(0,1);
    ExitPatch[slot+8u]=vec4(WorldEdgeCurvature(base,x,stride,a,right),0.0);
    ExitPatch[slot+9u]=vec4(WorldEdgeCurvature(base+y,x,stride,c,corner),0.0);
    ExitPatch[slot+10u]=vec4(WorldEdgeCurvature(base,y,stride,a,bottom),0.0);
    ExitPatch[slot+11u]=vec4(WorldEdgeCurvature(base+x,y,stride,b,corner),0.0);
    ExitPatch[slot+12u]=b.Optical.PathTurn;
    ExitPatch[slot+13u]=c.Optical.PathTurn;
    ExitPatch[slot+14u]=d.Optical.PathTurn;
    return true;
}

void WorldEvaluateExitPatch(uint cell,vec2 f,inout WorldOpticalState value)
{
    uint slot=cell*WorldExitPatchWords;
    vec2 complement=1.0-f;
    vec4 w=vec4(complement.x*complement.y,f.x*complement.y,complement.x*f.y,f.x*f.y);
    vec4 delta=w.y*ExitPatch[slot]+w.z*ExitPatch[slot+1u]+w.w*ExitPatch[slot+2u];
    WorldAddOffset(value.Event,value.EventLow,delta);
    value.Momentum=w.x*ExitPatch[slot+4u]+w.y*ExitPatch[slot+5u]
        +w.z*ExitPatch[slot+6u]+w.w*ExitPatch[slot+7u];
    vec2 correction=0.5*f*complement;
    value.Momentum.xyz-=correction.x*mix(ExitPatch[slot+8u].xyz,ExitPatch[slot+9u].xyz,f.y);
    value.Momentum.xyz-=correction.y*mix(ExitPatch[slot+10u].xyz,ExitPatch[slot+11u].xyz,f.x);
    vec4 tangent=vec4(sign(value.Momentum.w)*WorldDirection(value.Momentum.xyz),1.0);
    WorldAddOffset(value.Event,value.EventLow,dot(ExitPatch[slot+3u],w)*tangent);
    value.PathTurn=w.x*value.PathTurn+w.y*ExitPatch[slot+12u]+w.z*ExitPatch[slot+13u]+w.w*ExitPatch[slot+14u];
}

// 粗格共用同一组权重。动量先线性插值，是否需要修正方向由出口类型决定。
vec4 WorldCoarseWeights(vec2 f)
{
    return vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y),
                (1.0 - f.x) * f.y, f.x * f.y);
}

void WorldBlendExit(inout WorldOpticalState a, WorldOpticalState b, WorldOpticalState c,
                    WorldOpticalState d, vec4 weights)
{
    a.Momentum = weights.x * a.Momentum + weights.y * b.Momentum
        + weights.z * c.Momentum + weights.w * d.Momentum;
    a.Radiance = weights.x * a.Radiance + weights.y * b.Radiance
        + weights.z * c.Radiance + weights.w * d.Radiance;
    a.Transmittance = weights.x * a.Transmittance + weights.y * b.Transmittance
        + weights.z * c.Transmittance + weights.w * d.Transmittance;
}

// 出口处已恢复平直世界四动量，混合后按光子能量还原空间分量。
bool WorldNormalizeExit(inout WorldOpticalState value)
{
    if (value.Status != 1) return true;
    if (!(WorldVectorScale(value.Momentum.xyz) > 0.0) || value.Momentum.w == 0.0) return false;
    value.Momentum.xyz = abs(value.Momentum.w) * WorldDirection(value.Momentum.xyz);
    return true;
}

bool ReconstructWorldRay(uint index, WorldRay incoming, int domain, uvec2 pixel, uint stride)
{
    uvec2 base = pixel / stride;
    uvec2 offset = pixel % stride;
    bool interior = any(notEqual(offset, uvec2(0)));
    bool cached = interior && (Tile.Domain & 0xc0000000u) != 0u;
    uint cellState = cached ? CoarseCellAccepted[CoarseCellIndex(base, stride)] : 0u;
    if (cached && (cellState == 0u || cellState == 4u)) return false;
    WorldCoarseSample coarse = ReadCoarseSample(base, stride);
    // The validator already checked source size, route and optical status for this cell.
    // The incoming ray still has to belong to the same domain.
    if (cached ? coarse.Route.x != domain : !WorldCoarseRouteEligible(coarse, domain)) return false;
    if(cellState==3u && Tile.Sampling==3u)
        WorldEvaluateExitPatch(CoarseCellIndex(base,stride),vec2(offset)/float(stride),coarse.Optical);
    else if (interior)
    {
        WorldCoarseSample b,c,d;
        bool aligned,pencil;
        vec4 planeShifts;
        if (!WorldCoarseCellCorners(base,stride,cellState,coarse,b,c,d,aligned,pencil,planeShifts)) return false;
        vec3 centerDirection=WorldDirection(coarse.Optical.Momentum.xyz);
        // A parent-accepted child is only a missing-child marker, never another interpolation anchor.
        if (WorldHierarchicalGrid() && Tile.Sampling == 1u)
        {
            // Keep a child-width halo: adjacent rejected cells also read a previous sample for curvature.
            uint halo = WorldGridStride();
            uvec2 size = (uvec2(Scene.Resolution) + stride - 1u) / stride;
            if (offset.x <= halo && base.x > 0u
                && CoarseCellAccepted[CoarseCellIndex(base - uvec2(1, 0), stride)] == 0u) return false;
            if (offset.y <= halo && base.y > 0u
                && CoarseCellAccepted[CoarseCellIndex(base - uvec2(0, 1), stride)] == 0u) return false;
            if (offset.x + halo >= stride && base.x + 1u < size.x
                && CoarseCellAccepted[CoarseCellIndex(base + uvec2(1, 0), stride)] == 0u) return false;
            if (offset.y + halo >= stride && base.y + 1u < size.y
                && CoarseCellAccepted[CoarseCellIndex(base + uvec2(0, 1), stride)] == 0u) return false;
            Continuation[index] = WorldContinuationState(false, domain, 0, -3);
            return true;
        }
        vec2 fraction = vec2(offset) / float(stride);
        vec4 weights = WorldCoarseWeights(fraction);
        vec4 displacement = weights.y * WorldDifference(b.Optical.Event, b.Optical.EventLow, coarse.Optical.Event, coarse.Optical.EventLow)
            + weights.z * WorldDifference(c.Optical.Event, c.Optical.EventLow, coarse.Optical.Event, coarse.Optical.EventLow)
            + weights.w * WorldDifference(d.Optical.Event, d.Optical.EventLow, coarse.Optical.Event, coarse.Optical.EventLow);
        WorldAddOffset(coarse.Optical.Event, coarse.Optical.EventLow, displacement);
        // 曲率需要原始角点的动量，算完四条边后再插值。
        vec3 curvedDirection;
        if (pencil)
        {
            vec3 endX=WorldDirection(b.Optical.Momentum.xyz),endY=WorldDirection(c.Optical.Momentum.xyz);
            vec3 corner=WorldDirection(d.Optical.Momentum.xyz);
            curvedDirection = weights.x * centerDirection + weights.y * endX + weights.z * endY + weights.w * corner;
            // Each shared edge has one quadratic through three traced directions.
            // Blending the four edge corrections reproduces pure and mixed
            // quadratics and gives adjacent cells the same boundary direction.
            const uvec2 x=uvec2(1,0),y=uvec2(0,1);
            vec2 correction=0.5*fraction*(1.0-fraction);
            if(correction.x>0.0)
                curvedDirection -= correction.x * mix(WorldEdgeCurvature(base,x,stride,coarse,endX),
                    WorldEdgeCurvature(base+y,x,stride,c,corner),fraction.y);
            if(correction.y>0.0)
                curvedDirection -= correction.y * mix(WorldEdgeCurvature(base,y,stride,coarse,endY),
                    WorldEdgeCurvature(base+x,y,stride,b,corner),fraction.x);
        }
        WorldBlendExit(coarse.Optical, b.Optical, c.Optical, d.Optical, weights);
        if (pencil) coarse.Optical.Momentum.xyz = curvedDirection;
        if (aligned)
        {
            vec4 tangent = vec4(sign(coarse.Optical.Momentum.w) * WorldDirection(coarse.Optical.Momentum.xyz), 1.0);
            WorldAddOffset(coarse.Optical.Event, coarse.Optical.EventLow, dot(planeShifts, weights) * tangent);
        }
        coarse.Optical.PathTurn = weights.x * coarse.Optical.PathTurn + weights.y * b.Optical.PathTurn
            + weights.z * c.Optical.PathTurn + weights.w * d.Optical.PathTurn;
        coarse.Optical.ObserverEnergy = weights.x * coarse.Optical.ObserverEnergy + weights.y * b.Optical.ObserverEnergy
            + weights.z * c.Optical.ObserverEnergy + weights.w * d.Optical.ObserverEnergy;

    }
    if (!WorldNormalizeExit(coarse.Optical)) return false;
    coarse.Optical.Radiance = incoming.Radiance + incoming.Transmittance * coarse.Optical.Radiance;
    coarse.Optical.Transmittance *= incoming.Transmittance;
    coarse.Optical.ObserverEnergy = incoming.ObserverEnergy;
    coarse.Optical.PathTurn += incoming.PathTurn;
    coarse.Optical.Topology.w = floatBitsToInt(incoming.SourceAngularWidth);
    StoreWorldOptical(index, coarse.Optical);
    // 只跳过首个局部积分；恢复阶段仍逐像素建立射线并查询下一个对象。
    // 无效平直状态由读取端生成，不写入未使用的三个四维向量。
    Continuation[index] = WorldContinuationState(false, domain, 0, -1);
    return true;
}
#endif

#ifdef NPGS_WORLD_CAMERA_CELL
#include "WorldScene_camera_sky.glsl"

// 单洞出射后直接采天空盒。一个片元处理一个 2×2 单元，四个像素共用一次出口相容性检查。
void main()
{
    uvec2 base = Tile.CoarseOrigin + uvec2(gl_FragCoord.xy) - Tile.TileOrigin;
    uvec2 corner = base * 2u;
    uvec2 limit = LocalRegion.xy + LocalRegion.zw;
    if (any(greaterThanEqual(corner, limit)) || gl_HelperInvocation) return;

    WorldCoarseSample a = ReadCoarseSample(base, 2u), b, c, d;
    bool anchor = WorldCoarseRouteEligible(a, Scene.CameraDomain);
    bool aligned, pencil;
    vec4 shifts;
    bool cell = anchor && WorldCoarseCellCorners(base, 2u, 0u, a, b, c, d, aligned, pencil, shifts);
    bool solve = false;
    for (uint i = 0u; i < 4u; ++i)
    {
        uvec2 offset = uvec2(i & 1u, i >> 1u);
        uvec2 pixel = corner + offset;
        if (any(lessThan(pixel, Tile.TileOrigin)) || any(greaterThanEqual(pixel, limit))) continue;
        uvec2 local = pixel - Tile.TileOrigin;
        uint index = local.y * Tile.TileWidth + local.x;
        bool useSample = i == 0u ? anchor : cell;
        if (useSample)
        {
            WorldRay camera = WorldCameraRay(vec2(pixel) + 0.5);
            WorldOpticalState value = a.Optical;
            if (i != 0u)
                WorldBlendExit(value, b.Optical, c.Optical, d.Optical, WorldCoarseWeights(0.5 * vec2(offset)));
            useSample = camera.Status == 1 && WorldNormalizeExit(value);
            if (useSample)
            {
                value.ObserverEnergy = camera.ObserverEnergy;
                StoreWorldBackground(index, value);
            }
        }
        Continuation[index].Kind = useSample ? -1 : 3;
        solve = solve || !useSample;
    }
    // 单元与 8×8 调度块都从偶像素开始，同一个单元的补算只需登记一次。
    if (solve) WorldQueueLocal(3, corner);
}
#else
void main()
{
#if NPGS_WORLD_PASS == 0
    if (Tile.Sampling == 11u)
    {
        if (gl_HelperInvocation) return;
        uvec2 size=uvec2(Scene.Resolution);
        uint stride=WorldGridStride(), parent=WorldParentStride();
        uvec2 grid=uvec2(gl_FragCoord.xy);
        uint index=grid.y*Tile.TileWidth+grid.x;
        uvec2 pixel=grid*stride, cell=pixel/parent;
        uint width=(size.x+parent-1u)/parent;
        uint parentIndex=WorldCoarseBase(parent)+cell.y*width+cell.x;
        if (WorldNeedsChildTrace(pixel,index,stride,parent,parentIndex,WorldCoarseBase(stride),size,cell,width))
        {
            uint queue=WorldResidualQueue(stride);
            uint slot=atomicAdd(CoarseCellAccepted[queue],1u);
            CoarseCellAccepted[queue+1u+slot]=index;
        }
        return;
    }
    if (Tile.Sampling == 9u)
    {
        if (gl_HelperInvocation) return;
        uint stride = WorldGridStride();
        uvec2 cell = uvec2(gl_FragCoord.xy);
        uint parent=WorldParentStride();
        uint cellIndex=CoarseCellIndex(cell,stride);
        if (WorldThreeGridLevels() && stride<parent
            && CoarseCellAccepted[CoarseCellIndex(cell*stride/parent,parent)]!=0u)
        {
            // An accepted ancestor owns these pixels. Its interpolated children
            // never become propagation anchors for a different cell.
            CoarseCellAccepted[cellIndex]=4u;
            return;
        }
        WorldCoarseSample cellSample = ReadCoarseSample(cell, stride);
        WorldCoarseSample b,c,d;
        bool aligned,pencil;
        vec4 shifts;
        bool accepted = cellSample.Route.x > 0 && WorldCoarseRouteEligible(cellSample,cellSample.Route.x)
            && WorldCoarseCellCorners(cell,stride,0u,cellSample,b,c,d,aligned,pencil,shifts);
        uint state=accepted ? (pencil ? 2u : 1u) : 0u;
        if(accepted && pencil && WorldPrepareExitPatch(cellIndex,cell,stride,cellSample,b,c,d,shifts))
            state=3u;
        CoarseCellAccepted[cellIndex]=state;
        if((Tile.Domain&0x20000000u)!=0u && stride<parent && !accepted)
        {
            uvec2 parentCell=cell*stride/parent;
            if(CoarseCellAccepted[CoarseCellIndex(parentCell,parent)]==0u)
            {
                uint queue=WorldResidualQueue(stride);
                uint slot=atomicAdd(CoarseCellAccepted[queue],1u);
                CoarseCellAccepted[queue+1u+slot]=cellIndex;
            }
        }
        return;
    }
#endif
    WorldSourcePixelStride = Tile.Sampling == 1u ? float(WorldGridStride()) : 1.0;
    WorldSampleFlatSegments = Tile.Sampling != 1u;
    uint index = WorldRayIndex();
#if NPGS_WORLD_PASS == 4
    if (Tile.Sampling == 1u)
    {
        if (gl_HelperInvocation) return;
        uint target = WorldCoarseBase(WorldGridStride()) + index;
        if (WorldHierarchicalGrid() && Continuation[index].Kind == -3)
        {
            Coarse[target].Route = ivec4(-1, 0, 0, 256);
            return;
        }
        WorldOpticalState optical = LoadWorldOptical(index);
        int domain = Continuation[index].Domain;
        Coarse[target] = WorldCoarseSample(optical,
            ivec4(domain, optical.FirstObject, optical.Crossings, WorldDomainKind(domain)));
        return;
    }
#endif
#if NPGS_WORLD_PASS >= 4 && NPGS_WORLD_PASS <= 6
#if NPGS_WORLD_PASS == 5
    bool firstExit = Tile.Sampling == 12u;
    if (!firstExit && LocalViewport.z != 0u)
    {
        if (LocalDraw[1].y == 0u) discard;
        uvec2 block = uvec2(gl_FragCoord.xy) / 8u - LocalRegion.xy / 8u;
        if ((LocalWork[block.y * LocalViewport.z + block.x] & 2u) == 0u) discard;
    }
#endif
    // helper 不拥有状态缓冲槽，使用本地占位，不能读到其他 tile 或正在写入的槽。
    int departed = 0;
    WorldRay ray = WorldRay(vec4(0.0), vec4(0.0), vec4(0.0, 0.0, 1.0, 1.0), vec3(0.0),
        vec3(0.0), 1.0, 0, 0, 0, 0u, 0, 1, 1, 0.0, vec4(0.0), WorldFlatLine(vec4(0.0), vec4(0.0), vec4(0.0), false));
    if (!gl_HelperInvocation)
    {
        departed = Continuation[index].Domain;
        ray = ReadWorldRay(index);
    }
    ray.SourceAngularWidth = WorldExitAngularWidth(ray, departed);
    if (gl_HelperInvocation) return;
    WorldSourceAngularWidth = ray.SourceAngularWidth;
#endif
#if NPGS_WORLD_PASS == 0
    vec2 pixel = Tile.Sampling == 1u ? float(WorldGridStride()) * floor(gl_FragCoord.xy) + 0.5 : gl_FragCoord.xy;
    WorldRay ray = WorldInitialRay(pixel);
    int domain = 0;
    if (ray.Status == 1 && WorldProxyCovered(pixel))
    {
        domain = Scene.CameraDomain;
        if (domain == 0) domain = EnterNextWorldDomain(ray, 0);
        if (ray.FirstObject == 0) ray.FirstObject = domain;
    }
    float entryDepth = domain == 0 ? 1.0
        : WorldDepthEncode(length(WorldCameraRelativeEvent(ray.Event, ray.EventLow).xyz));
    if (Tile.Sampling != 1u)
        CoverageBits[WorldProxyIndex(pixel)] = floatBitsToUint(min(entryDepth, 1.0));
    if(Tile.Sampling==3u && domain!=0)
    {
        if((Tile.Domain&0x20000000u)!=0u)
        {
            // Only non-anchor rays in twice-rejected cells belong to the
            // compact solve. Other pixels may still hold last frame's status.
            uint child=WorldGridStride(),parent=WorldParentStride();
            if(any(notEqual(uvec2(pixel)%child,uvec2(0)))
                && CoarseCellAccepted[CoarseCellIndex(uvec2(pixel)/parent,parent)]==0u
                && CoarseCellAccepted[CoarseCellIndex(uvec2(pixel)/child,child)]==0u) return;
        }
        else if(Continuation[index].Kind==-1) return;
    }
    if (domain != 0)
    {
        if (WorldThreeGridLevels() && Tile.Sampling==3u
            && ReconstructWorldRay(index,ray,domain,uvec2(pixel),8u)) return;
        if (WorldHierarchicalGrid() && WorldGridStride() < WorldParentStride()
            && ReconstructWorldRay(index, ray, domain, uvec2(pixel), WorldParentStride())) return;
        if ((Tile.Sampling == 2u || Tile.Sampling == 3u)
            && ReconstructWorldRay(index, ray, domain, uvec2(pixel), WorldGridStride())) return;
    }
    WriteWorldRay(index, ray, domain, 0);
#elif NPGS_WORLD_PASS == 1 || NPGS_WORLD_PASS == 3
    if (Continuation[index].Kind != NPGS_WORLD_LOCAL_KIND) return;
    WorldRay ray = ReadWorldRay(index);
#if NPGS_WORLD_LOCAL_KIND == 2
    TraceWorldDomain(Continuation[index].Domain, ray);
#else
    SingleMaterialPixelStride = Tile.Sampling == 1u ? float(WorldGridStride()) : 1.0;
    TraceWorldDomain(Continuation[index].Domain, ray);
    StoreOpticalRadiance(index, ray.Radiance);
#endif
    StoreOpticalEvent(index, ray.Event);
    StoreOpticalEventLow(index, ray.EventLow);
    StoreOpticalMomentum(index, ray.Momentum);
    StoreOpticalObservationSystem(index, ray.ObservationSystem);
    StoreOpticalPathTurn(index, ray.PathTurn);
    StoreOpticalTransmittance(index, ray.Transmittance);
    StoreOpticalStatus(index, ray.Status);
#if NPGS_WORLD_LOCAL_KIND != 2
    // 双洞沿用入射拓扑；只有单洞传播会更新延拓状态。
    StoreOpticalTopology(index, ivec4(ray.UniverseOffset, ray.SpaceSide, ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth)));
#endif
    Continuation[index].Kind = -1;
#elif NPGS_WORLD_PASS == 5 || NPGS_WORLD_PASS == 6
#if NPGS_WORLD_PASS == 5
    if (!firstExit && departed == 0) discard;
#endif
    if (departed != 0)
    {
        ++ray.Crossings;
        if (ray.Status == 1 && any(greaterThan(ray.Transmittance, vec3(0.0))))
        {
            ResumeWorldRay(ray);
#if NPGS_WORLD_PASS == 5
            if (firstExit)
            {
                int next = EnterNextWorldDomain(ray, departed);
                if (next != 0)
                {
                    if (ray.FirstObject == 0) ray.FirstObject = next;
                    StoreOpticalEvent(index, ray.Event);
                    StoreOpticalEventLow(index, ray.EventLow);
                    StoreOpticalCrossings(index, ray.Crossings);
                    StoreOpticalFirstObject(index, ray.FirstObject);
                    StoreOpticalWidth(index, floatBitsToInt(ray.SourceAngularWidth));
                    StoreOpticalSegmentWidth(index, WorldSourceAngularMinimum);
                    FlatLines[index] = WorldFlatState(ray.FlatLine.Origin, ray.FlatLine.OriginLow, ray.FlatLine.Momentum);
                    int kind = WorldDomainKind(next);
                    Continuation[index] = WorldContinuationState(true, next, departed, kind);
                    WorldQueueLocal(kind);
                    WorldQueueLocal(1);
                    discard;
                }
                ray.FlatLine.Valid = false;
            }
            else
#endif
            {
                float nextDistance;
                if (ray.Crossings == 2 && WorldNextDomain(ray, departed, nextDistance) != 0) ray.Status = 2;
            }
        }
    }
    // 恢复最后一个传播对象的诊断上下文，保留合并缝涂黑规则。
    TransportDomain = departed != 0 ? departed : Continuation[index].DepartedDomain;
    TransportStationary = WorldDomainKind(TransportDomain) == 0 || WorldDomainKind(TransportDomain) == 3;
#if NPGS_WORLD_PASS == 6
    Coarse[WorldCoarseBase(WorldGridStride()) + index] = WorldCoarseSample(WorldOpticalState(ray.Event, ray.EventLow, ray.Momentum, ray.Radiance,
        ray.Transmittance, ray.ObserverEnergy, ray.Status, ray.Crossings, ray.FirstObject, ray.ObservationSystem, ray.PathTurn,
        ivec4(ray.UniverseOffset, ray.SpaceSide, ray.EnergySign, floatBitsToInt(ray.SourceAngularWidth))),
        ivec4(TransportDomain, ray.FirstObject, ray.Crossings, 0));
#else
    if (ray.Crossings == 0 && Scene.CameraDomain == 0 && CatalogHeader.z != 2u
        && ray.UniverseOffset == 0 && ray.SpaceSide == 1)
    {
        // 未进入引力域的像素保留已有直达光结果；不能从相机位置重查所属黑洞的天空。
        Continuation[index].Kind = -1;
        discard;
    }
    WorldCatalogSurfaceHit surface;
    if (departed != 0) WorldCompactOrbitDepth(ray);
    bool pointSky = WorldSkyUnresolved(ray, surface);
    float contentLow = 0.0, contentEnd = 0.0;
    if (pointSky && ray.UniverseOffset == 0 && WorldSurfaceCount() > 0)
    {
        contentEnd = WorldContentDistance(ray, contentLow);
        vec3 origin = WorldSkyEventOffset(ray.Event, ray.EventLow);
        vec4 span = SkyNodes[0].Distance;
        float nearest = (span.x - length(origin) - span.z - span.w) * SkyAnchorHigh.w;
        // 只有整片天空都在本地内容之后，才可将其交给独立背景阶段。
        if (contentEnd + contentLow > max(0.0, nearest)) pointSky = false;
    }
    int exitStatus = ray.Status;
    // Both terminal cases share one material traversal. The point-sky case
    // clips resident contents; the other case also resolves catalog surfaces.
    bool resolveCatalog = !pointSky;
    vec3 opticalRadiance = ray.Radiance;
    vec3 opticalTransmission = ray.Transmittance;
    if ((ray.Status == 1 || ray.Status == 2)
        && (resolveCatalog || (contentEnd > 0.0 && !WorldSkyCachedContent(ray))))
    {
        float maximum = resolveCatalog ? 1e30 : contentEnd;
        vec4 tangent = -ray.Momentum / length(ray.Momentum.xyz);
        vec4 endpoint, endpointLow;
        WorldLineEvent(ray.Event, ray.EventLow, tangent, maximum, endpoint, endpointLow);
        if (!resolveCatalog)
        {
            WorldAddOffset(endpoint, endpointLow, contentLow * tangent);
            maximum = length(WorldDifference(endpoint, endpointLow, ray.Event, ray.EventLow).xyz);
        }
        if (maximum > 0.0)
            TraceFlatSegment(ray.Event, ray.EventLow, endpoint, endpointLow, maximum,
                resolveCatalog, true,
                resolveCatalog ? surface : WorldCatalogSurfaceHit(-1, maximum, false), ray);
    }
    // 终端内容只改变颜色/透射率，出口位置不变，无需重查同一批近源。
    pointSky = pointSky && (ray.Status == 1 || ray.Status == 2) && any(greaterThan(ray.Transmittance, vec3(0.0)));
    // 终端内容恢复原出口；只有最后一个局部域尚未恢复时才改变事件。
    if (departed != 0)
    {
        StoreOpticalEvent(index, ray.Event);
        StoreOpticalEventLow(index, ray.EventLow);
    }
    if (WorldSurfaceCount() > 0)
    {
        // Catalog-resolved pixels were historically traced after optical writeback.
        StoreOpticalRadiance(index, resolveCatalog ? opticalRadiance : ray.Radiance);
        StoreOpticalTransmittance(index, resolveCatalog ? opticalTransmission : ray.Transmittance);
    }
    // 先在同一个像素组上读出放大率。光栅星空在后续阶段消费同样的背景透射率。
    vec3 skyTransmission = WorldSkyTransmission(ray);
    if (Scene.Debug == 6 && pointSky) StoreOpticalTransmittance(index, skyTransmission);
    StoreOpticalCrossings(index, ray.Crossings);
    StoreOpticalSkyArcWidth(index, WorldSkyArcWidth);
    StoreOpticalWidth(index, floatBitsToInt(ray.SourceAngularWidth));
    Continuation[index].FlatValid = false;
    Continuation[index].Domain = 0;
    Continuation[index].DepartedDomain = TransportDomain;
    // 天空差分描述出口光路；终端表面的遮挡由透射率与 Kind 表示。
    StoreOpticalStatus(index, exitStatus);
    // 终端阶段只决定一次分工；天空阶段不以另一组差分重新决定是否接手。
    Continuation[index].Kind = pointSky ? -2 : -1;
    FragColor = vec4(pointSky ? ray.Radiance : WorldRayColor(ray, skyTransmission), 1.0);
#endif
#endif
}
#endif

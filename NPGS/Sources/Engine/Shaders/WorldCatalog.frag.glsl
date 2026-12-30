#version 450
#define NPGS_PLANET_FUSED_MEDIUM
#pragma shader_stage(fragment)
layout(location = 0) flat in uint CatalogIndex;
#ifdef NPGS_PLANET_MEDIUM_PREPARE
#define NPGS_MATERIAL_COORD vec4(2.0*gl_FragCoord.xy-0.5,gl_FragCoord.zw)
#else
#define NPGS_MATERIAL_COORD gl_FragCoord
#endif
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_catalog.glsl"
#include "WorldScene_volume.glsl"
#include "WorldScene_proxy.glsl"
#ifndef NPGS_STAR_MESH
#include "Common/WorldOrbitDepth.glsl"
#endif
#define NPGS_REFLECTION_SKY
#include "WorldSky_unresolved.glsl"
#ifdef NPGS_PLANET_FULL_SEGMENTS
const bool CatalogPartialAtmosphere = false;
#else
const bool CatalogPartialAtmosphere = true;
#endif
#include "Materials/PlanetMaterial.glsl"
#include "Materials/PlanetReflection.glsl"
#include "Materials/PlanetReflectionSurface.glsl"
#include "Materials/PlanetReflectionQueue.glsl"
#ifndef NPGS_STAR_MESH
layout(location=1) flat in uint ReflectionSource;
layout(location=2) flat in uint ReflectionSlot;
#else
const uint ReflectionSource=0xffffffffu;
const uint ReflectionSlot=0xffffffffu;
#endif

#if defined(NPGS_STAR_MESH) || defined(NPGS_PLANET_EARLY_FALLBACK)
layout(early_fragment_tests) in;
#endif
#ifndef NPGS_STAR_MESH
layout(push_constant) uniform CatalogLayerArgs
{
    vec4 LayerSphere;
    vec4 LayerBounds;
    uint LayerSource;
} Layer;
#endif
invariant gl_FragDepth;
precise gl_FragDepth;

layout(location = 0, index = 0) out vec4 FragColor;
layout(location = 0, index = 1) out vec4 FragTransmission;

#ifndef NPGS_STAR_MESH
#if defined(NPGS_CATALOG_POINT_SOURCE) || defined(NPGS_CATALOG_PLANET_LAYER) || defined(NPGS_CATALOG_SURFACE_DRAW)
const bool CatalogReflectionOnly=false;
const bool CatalogReflectionPrepare=false;
#elif defined(NPGS_CATALOG_REFLECTION_DRAW)
const bool CatalogReflectionOnly=true;
#ifdef NPGS_CATALOG_REFLECTION_PREPARE
const bool CatalogReflectionPrepare=true;
#else
const bool CatalogReflectionPrepare=false;
#endif
#else
layout(constant_id=0) const bool CatalogReflectionOnly=false;
layout(constant_id=1) const bool CatalogReflectionPrepare=false;
#endif
// 背景星点和随后写深度的透明层必须使用同一实际入口，包围球只作候选筛选。
bool WorldCatalogLayerEntry(WorldRay ray, vec3 direction, float pixelAngle, out float first)
{
    if ((Layer.LayerSource & 0x80000000u) != 0u)
    {
        WorldSurface surface = WorldGetSurface(int(Layer.LayerSource & 0x7fffffffu));
        if (any(lessThan(NPGS_MATERIAL_COORD.xy, surface.ScreenBounds.xy))
            || any(greaterThanEqual(NPGS_MATERIAL_COORD.xy, surface.ScreenBounds.zw))) return false;
        float low;
        return WorldFlatIntersection(surface, ray.Event, ray.EventLow,
            -ray.Momentum / length(ray.Momentum.xyz), WorldProxyDistance(NPGS_MATERIAL_COORD.xy), first, low);
    }
    uint source = Layer.LayerSource;
    if (CatalogWork[source].State.Active == 0u || CatalogWork[source].State.Type != 0u) return false;
    vec4 bounds = CatalogWork[source].Bounds;
    if (any(lessThan(NPGS_MATERIAL_COORD.xy, bounds.xy))
        || any(greaterThanEqual(NPGS_MATERIAL_COORD.xy, bounds.zw))) return false;
    CatalogStar star = CatalogObjects[source];
    vec3 relative = star.PositionRadius.xyz;
    float along = dot(relative, direction);
    int kind = int(star.Properties.x);
    float radius = star.PositionRadius.w;
    float bound = kind == 1 ? GiantStarBoundRadius(radius)
        : kind == 5 && star.SurfaceIndex != 0u ? radius * PlanetBoundRatio(star.SurfaceIndex - 1u) : radius;
    if (along <= 0.0 && WorldLength(relative) > bound) return false;
    if (kind == 5 && star.SurfaceIndex != 0u)
    {
        uint index = star.SurfaceIndex - 1u;
        PlanetData planet = Planets[index].Surface;
        vec4 photon = PlanetCameraPhoton(index, direction);
        float energy = abs(photon.w);
        PlanetLocalRay local = PlanetCameraRay(index, photon.xyz / energy);
        float unit = PlanetFrames[index].PositionHigh.w;
        float nearWeight = smoothstep(2.0, 6.0, bound / (WorldLength(relative) * pixelAngle));
        float firstMeters = PlanetMaterialFirst(planet, local, photon.xyz / energy,
            WorldProxyDistance(NPGS_MATERIAL_COORD.xy) * unit * energy);
        if (firstMeters < 0.0 && nearWeight >= 1.0) return false;
        first = firstMeters >= 0.0 ? firstMeters / (unit * energy) : max(0.0, along);
        return true;
    }
    float impact = length(cross(direction, cross(relative, direction)));
    if (impact > bound) return false;
    first = max(0.0, along - sqrt(max(0.0, (bound - impact) * (bound + impact))));
    return true;
}

void WorldDrawCatalogReflection()
{
    uint pixel=uint(NPGS_MATERIAL_COORD.y)*uint(Scene.Resolution.x)+uint(NPGS_MATERIAL_COORD.x);
    if (!CatalogReflectionPrepare)
    {
        vec4 response=ReadReflectionPixel(5u,pixel);
        if (!any(notEqual(response.rgb,vec3(0.0)))) discard;
        vec4 first=ReadReflectionPixel(0u,pixel), second=ReadReflectionPixel(1u,pixel);
        vec4 directionDepth=ReadReflectionPixel(2u,pixel);
        vec4 u=ReadReflectionPixel(3u,pixel), v=ReadReflectionPixel(4u,pixel);
        WorldSkyBeam beam;
        beam.Direction=directionDepth.xyz;
        beam.U=u.xyz; beam.V=v.xyz;
        beam.InverseWidth=vec2(u.w,v.w); beam.Area=response.w;
        beam.Radius=0.0; beam.Extent=vec3(0.0);
        vec3 light=vec3(0.0);
        bool hole=WorldHasCompactSpacetime(int(SkySources[ReflectionSource].Star.Properties.x));
        CatalogStar star=SkySources[ReflectionSource].Star;
        CatalogTouch(star);
        CatalogObservationReady(star.Observation);
        vec3 high=uintBitsToFloat(ReflectionWork[4u*ReflectionSlot+2u].xyz);
        vec3 low=uintBitsToFloat(ReflectionWork[4u*ReflectionSlot+3u].xyz);
        star.PositionRadius.xyz=WorldDifference(vec4(high,0.0),vec4(low,0.0),
            vec4(first.xyz,0.0),vec4(second.xyz,0.0)).xyz;
        star.PositionRadius.w*=SkyAnchorHigh.w;
        star.Properties.z*=SkyAnchorHigh.w;
        star=CatalogRepresentCompact(star);
        bool resolve=true;
        if (star.Motion!=0u)
        {
            CatalogMotion motion=CatalogMotions[star.Motion];
            float angle=1.0/max(beam.InverseWidth.x,beam.InverseWidth.y);
            resolve=!(motion.Timing.w==0.0 && motion.Timing.z<0.125*angle
                *max(0.0,WorldLength(star.PositionRadius.xyz)-motion.Timing.z));
        }
        if(resolve) star=CatalogResolveObserved(star,vec3(0.0),first.w);
        WorldSkyBeamResolved(star,hole,0.0,beam,second.w,light);
        if (!any(notEqual(light,vec3(0.0)))) discard;
        FragColor=vec4(response.rgb*light,0.0);
        FragTransmission=vec4(1.0);
        gl_FragDepth=directionDepth.w;
        return;
    }
    WriteReflectionPixel(5u,pixel,vec4(0.0));
    CatalogStar star = CatalogObjects[CatalogIndex];
    WorldRay ray = WorldFlatCameraRay(NPGS_MATERIAL_COORD.xy);
    vec3 direction = normalize(-ray.Momentum.xyz);
    vec3 directionDx=dFdx(direction),directionDy=dFdy(direction);
    if (ray.Status != 1) discard;
    vec3 relative = star.PositionRadius.xyz;
    float along = dot(relative, direction);
    vec3 impact = cross(direction, cross(relative, direction));
    float impactRadius = length(impact);
    int kind = int(star.Properties.x);
    float radius = star.PositionRadius.w;
    if (WorldHasCompactSpacetime(kind)) radius = star.Properties.z * WorldCatalogCompactRadius(star);
    float bound = kind == 1 ? GiantStarBoundRadius(radius) : kind == 5 && star.SurfaceIndex != 0u
        ? radius * PlanetBoundRatio(star.SurfaceIndex - 1u) : radius;
    if (along <= 0.0 && WorldLength(relative) > bound) discard;
    float shift = ray.ObserverEnergy / abs(ray.Momentum.w);
    float pixelAngle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
    float size = bound / (WorldLength(relative) * pixelAngle);
    bool resolved = CatalogWork[CatalogIndex].State.Type == 0u;
    float planetNearWeight = resolved ? smoothstep(2.0, 6.0, size) : 0.0;
#ifndef NPGS_STAR_MESH
    if (Layer.LayerSphere.w > 0.0 && !resolved)
    {
        float first;
        if (!WorldCatalogLayerEntry(ray, direction, pixelAngle, first)) discard;
        float pointHit = max(0.0, along - sqrt(max(0.0,
            (bound - impactRadius) * (bound + impactRadius))));
        // 相等深度留给前景一遍，避免深度量化后两遍都通过 LessOrEqual。
        if (WorldDepthEncode(pointHit) <= WorldDepthEncode(first)) discard;
    }
#endif
    float representationWeight = CatalogWork[CatalogIndex].State.RepresentationWeight;
        uint planetIndex = star.SurfaceIndex - 1u;
        PlanetData planet = Planets[planetIndex].Surface;
        vec4 photon = PlanetCameraPhoton(planetIndex, direction);
        float localEnergy = abs(photon.w);
        vec3 localDirection = photon.xyz / localEnergy;
        PlanetLocalRay local = PlanetCameraRay(planetIndex, localDirection);
        shift /= localEnergy;
        float unit = PlanetFrames[planetIndex].PositionHigh.w;
            float maximumMeters = WorldProxyDistance(NPGS_MATERIAL_COORD.xy)*unit*localEnergy;
            vec2 advance;
            local = PlanetReanchorMaterialRay(planet, local, localDirection, maximumMeters, advance);
            float footprint = pixelAngle * max(0.0, length(PlanetFrames[planetIndex].CameraEventHigh.xyz) - planet.Shape.x) / planet.Shape.x;
            PlanetTerrainHit ground = PlanetIntersectGround(planetIndex, local, maximumMeters, footprint);
            if (!ground.Found) discard;
            vec4 segment = PlanetClipSegment(planet.Shape.x, planet.Shape.z, local.Altitude, local.Mu,
                maximumMeters * local.MetricLength, false);
            segment = PlanetGroundSegment(segment, local.MetricLength, ground);
            PlanetLocalRay surfaceRay = PlanetAdvanceLocalRay(planet, local, localDirection, ground.Distance);
            vec3 radial = surfaceRay.Radial;
            float distance = advance.x + (advance.y + ground.Distance.x + ground.Distance.y);
            float water=PlanetWaterCoverage(planetIndex,radial);
            if(water<=0.0) discard;
            vec4 photonDx=PlanetBoost(vec4(directionDx,0.0),PlanetFrames[planetIndex].Velocity.xyz);
            vec4 photonDy=PlanetBoost(vec4(directionDy,0.0),PlanetFrames[planetIndex].Velocity.xyz);
            vec3 localDx=(photonDx.xyz-localDirection*sign(photon.w)*photonDx.w)/localEnergy;
            vec3 localDy=(photonDy.xyz-localDirection*sign(photon.w)*photonDy.w)/localEnergy;
            vec3 origin,originLow;
            float sourceTime,sourceShift;
            WorldSkyBeam beam;
            float surfaceFootprint = pixelAngle * distance / max(abs(dot(PlanetSurfaceNormal(planet,radial),localDirection)),pixelAngle);
            vec3 normal;
            vec3 reflected=PlanetPrepareReflection(planetIndex,surfaceRay,localDirection,radial,distance,surfaceFootprint,localDx,localDy,
                normal,origin,originLow,sourceTime,sourceShift,beam);
            vec3 trans=PlanetSegmentTransmittance(planet,local,segment.x,segment.z)
                * PlanetCloudSegmentTransmission(planetIndex, local, 0.0,
                    ground.Distance.x + ground.Distance.y, footprint * planet.Shape.x);
            PlanetRingSegments ringPath = PlanetRingIntervals(planet, local.OriginHigh, local.OriginLow,
                localDirection, 0.0, ground.Distance.x + ground.Distance.y);
            if (planet.RingShape.w > 0.0)
                trans *= exp(-planet.RingShape.w * PlanetRingPathLength(ringPath, 1.0) / (2.0 * planet.RingShape.z));
            float fresnel=PlanetDielectricFresnel(max(0.0,dot(normal,-localDirection)),planet.Ocean.z);
            FragColor=vec4(planetNearWeight*water*fresnel*trans*reflected*pow(shift,4.0),0.0);
            FragTransmission=vec4(1.0);
            float firstMeters=advance.x + (advance.y + segment.x/local.MetricLength);
            gl_FragDepth=WorldDepthEncode(firstMeters/(unit*localEnergy));
            WriteReflectionPixel(0u,pixel,vec4(origin,sourceTime));
            WriteReflectionPixel(1u,pixel,vec4(originLow,sourceShift));
            WriteReflectionPixel(2u,pixel,vec4(beam.Direction,gl_FragDepth));
            WriteReflectionPixel(3u,pixel,vec4(beam.U,beam.InverseWidth.x));
            WriteReflectionPixel(4u,pixel,vec4(beam.V,beam.InverseWidth.y));
            WriteReflectionPixel(5u,pixel,vec4(FragColor.rgb,beam.Area));
            return;
}

#endif
void main()
{
#ifndef NPGS_STAR_MESH
    if(CatalogReflectionOnly)
    {
        WorldDrawCatalogReflection();
        return;
    }
#endif
    CatalogStar star = CatalogObjects[CatalogIndex];
    WorldRay ray = WorldFlatCameraRay(NPGS_MATERIAL_COORD.xy);
    vec3 direction = normalize(-ray.Momentum.xyz);
    vec3 directionDx=dFdx(direction),directionDy=dFdy(direction);
    if (ray.Status != 1) discard;
    vec3 relative = star.PositionRadius.xyz;
    float along = dot(relative, direction);
    vec3 impact = cross(direction, cross(relative, direction));
    float impactRadius = length(impact);
#ifdef NPGS_STAR_MESH
    // CatalogDraw[2] is populated only by resolved kind-0 photospheres.
    const int kind = 0;
    star.Properties.x = 0.0;
#elif defined(NPGS_CATALOG_PLANET_LAYER)
    const int kind = 5;
#else
    int kind = int(star.Properties.x);
#endif
    float radius = star.PositionRadius.w;
    if (WorldHasCompactSpacetime(kind)) radius = star.Properties.z * WorldCatalogCompactRadius(star);
    float bound = kind == 1 ? GiantStarBoundRadius(radius) : kind == 5 && star.SurfaceIndex != 0u
        ? radius * PlanetBoundRatio(star.SurfaceIndex - 1u) : radius;
    if (along <= 0.0 && WorldLength(relative) > bound) discard;
    float shift = ray.ObserverEnergy / abs(ray.Momentum.w);
    float pixelAngle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
    float size = bound / (WorldLength(relative) * pixelAngle);
#ifdef NPGS_CATALOG_POINT_SOURCE
    const bool resolved = false;
#elif defined(NPGS_CATALOG_PLANET_LAYER) || defined(NPGS_STAR_MESH) || defined(NPGS_CATALOG_NONPLANET_SURFACE)
    const bool resolved = true;
#else
    bool resolved = CatalogWork[CatalogIndex].State.Type == 0u;
#endif
    float planetNearWeight = resolved ? smoothstep(2.0, 6.0, size) : 0.0;
#ifndef NPGS_STAR_MESH
    float groundDepth = -1.0;
    if (Layer.LayerSphere.w > 0.0 && !resolved)
    {
        float first;
        if (!WorldCatalogLayerEntry(ray, direction, pixelAngle, first)) discard;
        float pointHit = max(0.0, along - sqrt(max(0.0,
            (bound - impactRadius) * (bound + impactRadius))));
        // 相等深度留给前景一遍，避免深度量化后两遍都通过 LessOrEqual。
        if (WorldDepthEncode(pointHit) <= WorldDepthEncode(first)) discard;
    }
#endif
    float representationWeight = CatalogWork[CatalogIndex].State.RepresentationWeight;
    vec3 emission = star.RadianceTemperature.rgb;
    float coverage = 1.0;
    vec3 surfaceTransmission = vec3(0.0);
    float halfChord = sqrt(max(0.0, (bound - impactRadius) * (bound + impactRadius)));
    float hit = max(0.0, along - halfChord);
    if (resolved && kind == 0 && star.SpinAxis.w != 0.0)
    {
        vec3 roots = SpheroidInterval(-relative, direction, radius, star.SpinAxis);
        if (roots.z == 0.0 || roots.y < 0.0) discard;
        hit = roots.x < 0.0 ? roots.y : roots.x;
    }
    // Resolved planets leave CatalogDraw[0] in WorldCatalog.comp and use the planet layer.
#ifndef NPGS_CATALOG_NONPLANET_SURFACE
#ifdef NPGS_CATALOG_PLANET_LAYER
    // RecordWorldScene selects this pipeline only for kind 5 with a valid
    // material index. Do not retain the general stellar material fallback.
    {
#else
    if (resolved && kind == 5 && star.SurfaceIndex != 0u)
    {
#endif
        uint planetIndex = star.SurfaceIndex - 1u;
        PlanetData planet = Planets[planetIndex].Surface;
        vec4 photon = PlanetCameraPhoton(planetIndex, direction);
        float localEnergy = abs(photon.w);
        vec3 localDirection = photon.xyz / localEnergy;
        PlanetLocalRay local = PlanetCameraRay(planetIndex, localDirection);
        shift /= localEnergy;
        float unit = PlanetFrames[planetIndex].PositionHigh.w;
        float first;
        WorldVolumeResult material;
        bool reconstructed=false;
#ifdef NPGS_PLANET_MEDIUM_RECONSTRUCT
        PlanetReconstructionBounds=CatalogWork[CatalogIndex].Bounds;
        vec4 groundRecord=ReadMaterialPixel(0u,PlanetMaterialPixel());
        vec4 groundRadiance=ReadMaterialPixel(1u,PlanetMaterialPixel());
        if(groundRadiance.w>0.0)
            reconstructed=PlanetReconstructMedium(groundRecord,
                pixelAngle/localEnergy*length(local.OriginHigh),material.Radiance,material.Transmission);
        if(reconstructed)
        {
            first=groundRecord.w;
            if(groundRecord.z>0.0)
            {
                material.Radiance+=material.Transmission*groundRadiance.rgb;
                material.Transmission=vec3(0.0);
            }
        }
#endif
#ifdef NPGS_PLANET_MEDIUM_RECONSTRUCT
        if(!reconstructed) discard;
#else
        float groundMeters;
        material=PlanetEvaluateMaterial(planetIndex,local,localDirection,
            WorldProxyDistance(NPGS_MATERIAL_COORD.xy)*unit*localEnergy,
            CatalogPartialAtmosphere,pixelAngle/localEnergy,first,groundMeters);
#ifndef NPGS_STAR_MESH
        if (WorldNeedsOrbitDepth() && planet.Shape.w == 0.0 && all(equal(material.Transmission, vec3(0.0))))
            groundMeters = PlanetGasReferenceDistance(planetIndex, local, localDirection,
                WorldProxyDistance(gl_FragCoord.xy) * unit * localEnergy);
        if (groundMeters >= 0.0) groundDepth = groundMeters / (unit * localEnergy);
#endif
#endif
        if (first < 0.0 && planetNearWeight >= 1.0) discard;
        emission = material.Radiance;
        surfaceTransmission = material.Transmission;
        hit = first >= 0.0 ? first / (unit * localEnergy) : max(0.0, along);
    }
#ifndef NPGS_CATALOG_PLANET_LAYER
    else
#endif
#endif
#ifndef NPGS_CATALOG_PLANET_LAYER
    if (resolved)
    {
        if (impactRadius > bound) discard;
        if (WorldHasCompactSpacetime(kind))
        {
            vec4 mean = WorldCatalogDiskMean(star, abs(dot(direction, star.SpinAxis.xyz)));
            emission = mean.rgb;
            surfaceTransmission = vec3(1.0 - mean.a);
        }
        else
        {
            WorldVolumeResult material = WorldCatalogFlat(star, ray.Event, ray.EventLow, direction, size,
                WorldProxyDistance(NPGS_MATERIAL_COORD.xy), true);
            emission = material.Radiance;
            surfaceTransmission = material.Transmission;
        }
    }
    else
    {
        vec3 view = WorldDirection(relative);
        coverage = WorldHasCompactSpacetime(kind) ? WorldRelativeSourceShapeWeight(relative, view,
            3.14159265359 * radius * radius, vec2(0.88622692545 * radius))
            : WorldRelativeSpheroidWeight(relative, view, radius, (kind == 0 || kind == 5) ? star.SpinAxis : vec4(0.0));
        if (!(coverage > 0.0)) discard;
        if (kind == 5)
        {
            if (star.SurfaceIndex == 0u) discard;
            emission = PlanetFrames[star.SurfaceIndex - 1u].FarRadiance.rgb;
            shift /= abs(PlanetCameraPhoton(star.SurfaceIndex - 1u, direction).w);
        }
        else if (WorldHasCompactSpacetime(kind))
        {
            emission = WorldCatalogDiskRadiance(star, direction, shift);
            surfaceTransmission = vec3(1.0 - WorldCatalogDiskMean(star, abs(dot(direction, star.SpinAxis.xyz))).a);
        }
    }
#endif
    if (!resolved && kind != 5 && star.SurfaceIndex != 0u && size < 6.0)
        emission = mix(starDiskRadiance(star.SurfaceIndex - 1u, -WorldDirection(relative),
            star.EventTime, CatalogObservationDelay(star)), emission, resolved ? smoothstep(2.0, 6.0, size) : 0.0);
    FragColor = vec4(emission * coverage * pow(shift, 4.0), 1.0);
    vec3 opacity = resolved || WorldHasCompactSpacetime(kind) || kind == 5
        ? clamp((1.0 - surfaceTransmission) * coverage, 0.0, 1.0) : vec3(0.0);
    FragTransmission = vec4(1.0 - opacity, 0.0);
#ifndef NPGS_CATALOG_NONPLANET_SURFACE
    if (resolved && kind == 5 && star.SurfaceIndex != 0u && planetNearWeight < 1.0)
    {
        float farCoverage = WorldRelativeSpheroidWeight(relative, WorldDirection(relative), radius, star.SpinAxis);
        vec3 farLight = PlanetFrames[star.SurfaceIndex - 1u].FarRadiance.rgb * farCoverage;
        FragColor.rgb = mix(farLight, emission * coverage, planetNearWeight) * pow(shift, 4.0);
        FragTransmission.rgb = 1.0 - mix(vec3(clamp(farCoverage,0.0,1.0)), opacity, planetNearWeight);
    }
#endif
    FragColor.rgb *= representationWeight;
    FragTransmission.rgb = mix(vec3(1.0), FragTransmission.rgb, representationWeight);
#ifndef NPGS_STAR_MESH
    if (resolved && WorldNeedsOrbitDepth() && all(equal(FragTransmission.rgb, vec3(0.0))))
    {
        if (kind == 1 && impactRadius <= radius)
        {
            float reference = along - sqrt((radius - impactRadius) * (radius + impactRadius));
            if (reference >= 0.0 && reference <= WorldProxyDistance(gl_FragCoord.xy))
                WorldStoreOrbitDepth(WorldDepthEncode(reference));
        }
        else if (groundDepth >= 0.0)
            WorldStoreOrbitDepth(WorldDepthEncode(groundDepth));
    }
#endif
    // 对数距离避免 1e7 Rs 后常规 z/(1+z) 深度全部舍入成 1。
#ifndef NPGS_STAR_MESH
    gl_FragDepth = WorldDepthEncode(hit);
#endif
}

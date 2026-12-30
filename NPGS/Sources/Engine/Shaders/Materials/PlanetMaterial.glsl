#ifndef NPGS_PLANET_MATERIAL
#define NPGS_PLANET_MATERIAL
#include "PlanetSkyView.glsl"
#include "PlanetBrdf.h"
#include "PlanetCloudDensity.glsl"
#include "PlanetOcean.glsl"
#include "PlanetGround.glsl"
#include "PlanetCloudIllumination.glsl"
#include "PlanetRingMaterial.glsl"
#include "PlanetCloudMaterial.glsl"
#include "PlanetAurora.glsl"
#include "PlanetAirglow.glsl"
#if defined(NPGS_PLANET_SURFACE_PREPARE) || defined(NPGS_PLANET_SURFACE_CONSUME)
#include "WorldMaterialScratch.glsl"
#endif
#ifdef NPGS_PLANET_MEDIUM_RECONSTRUCT
#include "PlanetMediumReconstruction.glsl"
#endif
#include "../Common/Radiometry.h"
layout(std430,set=0,binding=45) readonly buffer PlanetGroundBoundsBuffer { vec4 GroundBounds[]; };

#if defined(NPGS_PLANET_VOLUME_SPECIALIZATION) && !defined(NPGS_PLANET_VIEW_CAPABILITY)
// Only the direct catalog layer can prove that the surface has no gas, clouds,
// rings, aurora, airglow or reflected sky. Clipping and depth remain common.
layout(constant_id=7) const bool PlanetBareTerrain=false;
#else
const bool PlanetBareTerrain=false;
#endif

vec3 PlanetSurfaceRadiance(uint index, vec3 radial, float altitude, vec3 outgoing, vec3 reflectedSky, vec3 groundLight, bvec3 groundSmooth, PlanetGroundSample ground, PlanetWaveSurface waves, float footprintMeters)
{
    PlanetData planet = Planets[index].Surface;
    vec3 normal = PlanetSurfaceNormal(planet, radial);
#ifdef NPGS_PLANET_MATTE_LAYER
    const float water = 0.0;
    const vec3 specular = vec3(0.0);
#else
    float water = !PlanetBareTerrain && PlanetHasWaterReflection(planet) ? ground.Water : 0.0;
    vec3 specular = planet.Ocean.w > 0.0 && water > 0.0
        ? PlanetOceanLighting(index,radial,altitude,outgoing,reflectedSky,waves)
        : PlanetDielectricFresnel(max(0.0,dot(normal,outgoing)),planet.Ocean.z)*reflectedSky;
#endif
    vec3 diffuse = vec3(0.0);
    if (water < 1.0 && any(notEqual(ground.Albedo,vec3(0.0))))
    {
        if (!PlanetBareTerrain && planet.State.w > 0u)
            groundLight = PlanetCloudGroundLight(index, radial, altitude, ground.Normal, footprintMeters);
        else if (ground.DetailNormal || altitude != 0.0)
        {
            groundLight = PlanetGroundIncidentAt(index, radial, altitude, ground.Normal, bvec3(true));
            if(PlanetHasDiffuseField(planet)) groundLight+=PlanetCloudFluxSample(index,radial,0u,false);
        }
        else if (!all(groundSmooth))
        {
            vec3 resolved=PlanetGroundIncidentChannels(index,radial,not(groundSmooth));
            if(PlanetHasDiffuseField(planet)) resolved+=PlanetCloudFluxSample(index,radial,0u,false);
            groundLight=mix(resolved,groundLight,groundSmooth);
        }
        diffuse=PlanetMatteBrdf(ground.Albedo)*groundLight;
    }
    vec3 thermal = planet.Thermal.z * ThermalRadiance(ground.Temperature);
    return mix(diffuse, specular, water) + thermal + PlanetFrames[index].Emission.rgb;
}
WorldVolumeResult PlanetEvaluateLocalMaterial(uint index, PlanetLocalRay ray, vec3 direction,
    float maximumMeters, bool partialAtmosphere, bool cachedCamera, float angularWidth,
    float initialFootprintMeters, out float firstMeters, out float groundMeters)
{
    PlanetData planet = Planets[index].Surface;
    PlanetLocalRay cacheRay = ray;
    vec2 advance;
    ray = PlanetReanchorMaterialRay(planet, ray, direction, maximumMeters, advance);
    float groundFootprint = (initialFootprintMeters
        + angularWidth * max(0.0, length(cacheRay.OriginHigh) - planet.Shape.x)) / planet.Shape.x;
#ifdef NPGS_PLANET_SURFACE_CONSUME
    PlanetTerrainHit groundHit=PlanetTerrainHit(vec2(0.0),0.0,0u,false);
    if(!PlanetIndependentGiant)
    {
        vec4 storedHit=ReadMaterialPixel(0u,PlanetMaterialPixel());
        groundHit=PlanetTerrainHit(storedHit.xy,0.0,0u,storedHit.z>0.0);
    }
#elif defined(NPGS_PLANET_SURFACE_PREPARE)
    PlanetTerrainHit groundHit = PlanetTerrainHit(vec2(0.0), 0.0, 0u, false);
    if (!(cacheRay.Mu > GroundCone.LayerSphere.x && groundFootprint < GroundCone.LayerSphere.y))
        groundHit = PlanetIntersectGround(index, ray, maximumMeters, groundFootprint);
#else
    PlanetTerrainHit groundHit = PlanetIntersectGround(index, ray, maximumMeters, groundFootprint);
#endif
    // One top-shell chord serves the terrain, the finite foreground and the complete atmosphere.
    vec2 shell = PlanetShellInterval(planet.Shape.x, planet.Shape.z, ray.Altitude, ray.Mu);
    float maximum = maximumMeters * ray.MetricLength;
    vec4 segment = PlanetGroundSegment(PlanetLimitSegment(shell, maximum, -1.0), ray.MetricLength, groundHit);
    vec4 complete = PlanetLimitSegment(shell, 1e30, PlanetOpaqueBoundDistance(planet, ray));
    PlanetRingSegments rings = PlanetRingSegments(vec2(0.0),vec2(0.0),vec2(0.0),vec2(0.0),0);
    if (PlanetMediumAllowsRings && !PlanetBareTerrain)
        rings = PlanetMaterialRingIntervals(planet, ray, direction, maximumMeters);
    firstMeters = PlanetFirstOnSegments(segment, ray.MetricLength, rings);
    // Restore the camera anchor for the real, clipped terrain hit independently
    // of the first atmosphere or ring segment used to order visible layers.
    groundMeters = groundHit.Found
        ? advance.x + (advance.y + (groundHit.Distance.x + groundHit.Distance.y)) : -1.0;
#ifdef NPGS_PLANET_SURFACE_PREPARE
    // A ridge can be the first surface after the tangent. Distinguish
    // that hit from a near-side one when reconstructing the medium.
    float surfaceSide=groundHit.Found ? 1.0 : 0.0;
    WriteMaterialPixel(3u,PlanetMaterialPixel(),vec4(0.0));
#endif
    if (firstMeters < 0.0)
    {
#ifdef NPGS_PLANET_SURFACE_PREPARE
        WriteMaterialPixel(0u,PlanetMaterialPixel(),vec4(groundHit.Distance,surfaceSide,-1.0));
        WriteMaterialPixel(1u,PlanetMaterialPixel(),vec4(0.0));
#endif
        return WorldVolume(vec3(0.0), 1.0);
    }
    vec3 light = vec3(0.0), transmission = vec3(1.0), reflection = vec3(0.0), groundLight = vec3(0.0);
    bvec3 groundSmooth = bvec3(false);
    bool cachedAtmosphere = cachedCamera && planet.Terrain.x == 0.0 && planet.Terrain.z == 0.0;
#ifdef NPGS_PLANET_VIEW_CAPABILITY
    // Host selection also guarantees terrain/cloud consumers and no legacy
    // sky reflection. Keep the unused reconstruction out of this executable.
    const bool integrateMedium=true;
#else
    bool integrateMedium = planet.State.w > 0u || rings.Count > 0
        || (segment.w != 0.0 && (!cachedAtmosphere || (partialAtmosphere && segment.y < complete.y)));
#endif
    bool cachedGround=planet.State.w==0u && planet.Terrain.x==0.0;
    bool cachedReflection=PlanetHasWaterReflection(planet)
        && !(planet.Shape.w>0.0 && planet.Ocean.w>0.0 && PlanetHasDiffuseField(planet));
#ifdef NPGS_PLANET_MATTE_LAYER
    cachedReflection=false;
#endif
    // Reconstructed gas, terrain illumination and diffuse ocean reflection
    // supersede all three old sky outputs. Do not reconstruct discarded values.
#ifndef NPGS_PLANET_VIEW_CAPABILITY
    if(!PlanetBareTerrain && cachedCamera && segment.w!=0.0 && (!integrateMedium || cachedGround || cachedReflection))
        PlanetReadSkyView(index,cacheRay,light,reflection,groundLight,groundSmooth);
#endif
#ifndef NPGS_PLANET_SURFACE_PREPARE
    if (!PlanetBareTerrain)
    {
        if (integrateMedium)
        {
            // Cone width at this reanchored origin, followed by angular growth.
            // Finite/lensed chords supply their already propagated beam width.
            vec2 footprintCone=vec2(initialFootprintMeters+angularWidth*max(0.0,advance.x+advance.y),angularWidth);
            float cloudVisibility=1.0;
            if(!PlanetVolumeCloudsEnabled())
            {
                float top=0.0,thickness=0.0;
                for(uint layer=0u;layer<4u;++layer)
                {
                    PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
                    if(cloud.Shape.z>0.0)
                    {
                        top=max(top,cloud.Shape.y);
                        thickness=max(thickness,cloud.Shape.y-cloud.Shape.x);
                    }
                }
                // Use the incoming observer/finite-segment origin, before the
                // numerical reanchor moves it to the atmosphere's near boundary.
                cloudVisibility=thickness>0.0
                    ? smoothstep(top+thickness,top+4.0*thickness,cacheRay.Altitude) : 0.0;
            }
            WorldVolumeResult medium = PlanetLayeredMedium(index, ray, direction, segment, rings,
                maximumMeters, footprintCone, cachedCamera,cloudVisibility);
            light = medium.Radiance;
            transmission = medium.Transmission;
        }
        else if (segment.w != 0.0)
            transmission = PlanetSegmentTransmittance(planet, ray, segment.x, segment.y);
#ifdef NPGS_PLANET_VOLUME_SPECIALIZATION
        if (PlanetMediumEmission && segment.w != 0.0)
#else
        if (segment.w != 0.0)
#endif
        {
            light += PlanetIntegrateAurora(index, ray, direction, segment, rings,
                initialFootprintMeters+angularWidth * max(0.0, advance.x + (advance.y + segment.x / ray.MetricLength)));
            light += PlanetIntegrateAirglow(index, ray, segment, rings,
                initialFootprintMeters+angularWidth * max(0.0, advance.x + (advance.y + segment.x / ray.MetricLength)));
        }
    }
#endif
#ifdef NPGS_PLANET_MEDIUM_PREPARE
    float guide=-1.0;
    if(PlanetMayHaveGiantClouds && MediumGrid.LayerBounds.z>0.0 && planet.Shape.w==0.0)
    {
        // The guide lives on the reference ellipsoid. A tangent ray that
        // misses that ellipsoid retains the existing limb reconstruction.
        float mapped=PlanetGroundDistance(planet.Shape.x,ray.Altitude,ray.Mu);
        if(mapped>=0.0)
        {
            vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
            guide=PlanetGiantGuide(index,radial);
        }
    }
    // Hard planets do not need the gas-giant guide. Reuse its 32 bits
    // for normalized cloud height moment and visible scattering weight.
    if(planet.Shape.w>0.0 && MediumGrid.LayerBounds.y>0.0)
        guide=uintBitsToFloat(packHalf2x16(vec2(PlanetCloudMoment.x/MediumGrid.LayerBounds.y,PlanetCloudMoment.y)));
    WriteMaterialPixel(2u,PlanetMaterialPixel(),vec4(light,guide));
    // Zero still denotes an incomplete ray. All consumers test positivity.
    // Store the conditional range from the camera in the valid value.
    float valid=1.0;
    if(planet.Shape.w>0.0 && PlanetCloudMoment.y>0.0)
        valid+=advance.x+(advance.y+PlanetCloudMoment.z/PlanetCloudMoment.y);
    WriteMaterialPixel(3u,PlanetMaterialPixel(),vec4(transmission,
        maximumMeters>=complete.y/ray.MetricLength ? valid : 0.0));
    firstMeters=advance.x+(advance.y+firstMeters);
    return WorldVolumeResult(light,transmission);
#endif
    if (segment.w != 0.0 && segment.z >= 0.0)
    {
#ifdef NPGS_PLANET_SURFACE_CONSUME
        light+=transmission*ReadMaterialPixel(1u,PlanetMaterialPixel()).rgb;
#else
        // Bound interpolation error after the outgoing atmosphere and matte BRDF.
        // A steep but invisible ground signal does not require a per-pixel light loop.
#ifndef NPGS_PLANET_VIEW_CAPABILITY
        if (!PlanetBareTerrain && cachedCamera && planet.Terrain.x == 0.0 && !all(groundSmooth))
        {
            vec2 limits=PlanetSkyLimits(planet,cacheRay.Altitude);
            vec3 local=transpose(PlanetSkyBasis(cacheRay.Radial))*cacheRay.Direction;
            float longitude=mod(atan(local.y,local.x)/6.28318530718,1.0)*64.0;
            float latitude=63.0*(1.0-sqrt(1.0-sqrt(clamp(PlanetSkyRayGap(cacheRay)/PlanetSkyAngularGaps(planet,cacheRay.Altitude).x,0.0,1.0))));
            uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride * PlanetLightCells);
            vec4 bound=GroundBounds[(slot*64u+min(uint(latitude),63u))*64u+min(uint(longitude),63u)];
            if (bound.w>0.0)
            {
                vec3 transfer=transmission*PlanetMatteBrdf(planet.Ground.rgb);
                vec3 tolerance=1e-5*(light+transfer*groundLight);
                bvec3 negligible=lessThanEqual(transfer*bound.rgb,tolerance);
                groundSmooth=bvec3(groundSmooth.x || negligible.x,groundSmooth.y || negligible.y,
                    groundSmooth.z || negligible.z);
            }
        }

#endif

        PlanetLocalRay surfaceRay = PlanetAdvanceLocalRay(planet, ray, direction, groundHit.Distance);
#ifdef NPGS_PLANET_SURFACE_PREPARE
        if(surfaceRay.Mu>0.0) surfaceSide=2.0;
#endif
        vec3 radial = surfaceRay.Radial;
        float distance = groundHit.Distance.x + groundHit.Distance.y;
        float footprintMeters = (initialFootprintMeters+angularWidth * (advance.x + (advance.y + distance)))
            / max(abs(dot(PlanetSurfaceNormal(planet, radial), direction)),
                max(angularWidth,initialFootprintMeters/planet.Shape.x));
        float footprint = footprintMeters / planet.Shape.x;
        PlanetGroundSample ground = PlanetReadGround(index, radial, groundFootprint, footprint);
        PlanetWaveSurface waves = PlanetWaveSurface(PlanetSurfaceNormal(planet, radial), planet.Ocean.w);
        if (!PlanetBareTerrain && PlanetHasWaterReflection(planet) && ground.Water > 0.0)
            waves = PlanetReadWaves(index, surfaceRay, direction, 0.0, radial, footprintMeters);
        float shadingAltitude = planet.Terrain.x > 0.0 ? surfaceRay.Altitude : PlanetGroundLevel(planet);
        light += transmission * PlanetSurfaceRadiance(index, radial, shadingAltitude, -direction, reflection, groundLight, groundSmooth, ground, waves, footprintMeters);
#endif
        transmission = vec3(0.0);
    }
    firstMeters = advance.x + (advance.y + firstMeters);
#ifdef NPGS_PLANET_SURFACE_PREPARE
    WriteMaterialPixel(0u,PlanetMaterialPixel(),vec4(groundHit.Distance,surfaceSide,firstMeters));
    WriteMaterialPixel(1u,PlanetMaterialPixel(),vec4(light,
        maximumMeters>=complete.y/ray.MetricLength ? 1.0 : 0.0));
#endif
    return WorldVolumeResult(light, transmission);
}
WorldVolumeResult PlanetEvaluateLocalMaterial(uint index, PlanetLocalRay ray, vec3 direction,
    float maximumMeters, bool partialAtmosphere, bool cachedCamera, float angularWidth,
    float initialFootprintMeters, out float firstMeters)
{
    float groundMeters;
    return PlanetEvaluateLocalMaterial(index, ray, direction, maximumMeters, partialAtmosphere,
        cachedCamera, angularWidth, initialFootprintMeters, firstMeters, groundMeters);
}
// A completely opaque gas column can cover a screen guide at the reference
// ellipsoid. A clipped chord, ring-only hit or atmospheric limb cannot.
float PlanetGasReferenceDistance(uint index, PlanetLocalRay ray, vec3 direction, float maximumMeters)
{
    PlanetData planet = Planets[index].Surface;
    vec2 advance;
    ray = PlanetReanchorMaterialRay(planet, ray, direction, maximumMeters, advance);
    if (ray.Altitude < 0.0) return -1.0;
    float distance = PlanetGroundDistance(planet.Shape.x, ray.Altitude, ray.Mu) / ray.MetricLength;
    return distance >= 0.0 && distance <= maximumMeters ? advance.x + (advance.y + distance) : -1.0;
}

WorldVolumeResult PlanetEvaluateMaterial(uint index, PlanetLocalRay ray, vec3 direction,
    float maximumMeters, bool partialAtmosphere, float angularWidth, out float firstMeters, out float groundMeters)
{
    return PlanetEvaluateLocalMaterial(index, ray, direction, maximumMeters, partialAtmosphere,
        true, angularWidth, 0.0, firstMeters, groundMeters);
}
#endif

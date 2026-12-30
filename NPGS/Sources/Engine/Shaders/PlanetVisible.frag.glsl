#version 450
#pragma shader_stage(fragment)
#define NPGS_PLANET_FUSED_MEDIUM
#define NPGS_PLANET_PRIMARY_MEDIUM
// The host selects this only for the existing supported finite gas cache.
// Specialization removes the unrelated general-atmosphere integrator from
// these material pipelines while keeping the same module and resources.
layout(constant_id=2) const bool PlanetCachedGasOnly=false;
#define NPGS_PLANET_VOLUME_SPECIALIZATION
layout(constant_id=3) const bool PlanetVolumeClouds=true;
layout(constant_id=5) const bool PlanetMediumEmission=true;
#if defined(NPGS_PLANET_MEDIUM_PREPARE) && !defined(NPGS_PLANET_COLUMN_PREPARE)
#define NPGS_PLANET_LIGHT_GRID_CONSUMER
layout(constant_id=4) const bool PlanetSharedCloudLighting=false;
#endif
#if defined(NPGS_PLANET_MEDIUM_PREPARE) || defined(NPGS_PLANET_MEDIUM_RECONSTRUCT)
layout(push_constant) uniform MediumGridArgs
{
    vec4 LayerSphere; // cloud-cell budget and half-open row range of the current scratch strip
    vec4 LayerBounds; // medium stride, upper cloud altitude and orbital gas-guide flag
    uint LayerSource;
} MediumGrid;
#elif defined(NPGS_PLANET_SURFACE_PREPARE)
layout(push_constant) uniform PlanetGroundArgs
{
    vec4 LayerSphere; // Minimum outward cosine and maximum angular footprint in xy.
    vec4 LayerBounds;
    uint LayerSource;
} GroundCone;
#endif
#ifdef NPGS_PLANET_MEDIUM_PREPARE
float PlanetMediumSamplingWidth(bool hardSurface)
{
    if (!hardSurface) return 2.0;
    return MediumGrid.LayerBounds.x * (MediumGrid.LayerBounds.w > 0.0 ? 0.70710678 : 1.0);
}

vec2 PlanetGridPixel()
{
    float spacing=MediumGrid.LayerBounds.x;
    float phase=MediumGrid.LayerBounds.w==2.0 ? 0.5*spacing : 0.0;
    return floor(gl_FragCoord.xy)*spacing+phase+0.5;
}
#define NPGS_MATERIAL_COORD vec4(PlanetGridPixel(),gl_FragCoord.zw)
#else
#define NPGS_MATERIAL_COORD gl_FragCoord
#endif
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_catalog_data.glsl"
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_proxy.glsl"
#include "Common/WorldOrbitDepth.glsl"
#include "WorldScene_footprint.glsl"
#include "Materials/PlanetMaterial.glsl"

layout(location=0) flat in uint CatalogIndex;
layout(location=0,index=0) out vec4 FragColor;
layout(location=0,index=1) out vec4 FragTransmission;
invariant gl_FragDepth;
precise gl_FragDepth;
#ifdef NPGS_PLANET_EARLY_FALLBACK
layout(early_fragment_tests) in;
#endif

void main()
{
#if defined(NPGS_PLANET_MEDIUM_PREPARE) && !defined(NPGS_PLANET_COLUMN_PREPARE)
    // GroundPrepare clears this slot for every current layer and strip. A
    // successful column pass has already supplied the complete finite medium.
    if(ReadMaterialPixel(3u,PlanetMaterialPixel()).w>0.0) discard;
#endif
    CatalogStar star=CatalogObjects[CatalogIndex];
    WorldRay ray=WorldFlatCameraRay(NPGS_MATERIAL_COORD.xy);
#ifndef NPGS_PLANET_MEDIUM_RECONSTRUCT
    if(ray.Status!=1) discard;
#endif
    vec3 direction=normalize(-ray.Momentum.xyz);
    uint index=star.SurfaceIndex-1u;
    float bound=star.PositionRadius.w*PlanetBoundRatio(index);
    float along=dot(star.PositionRadius.xyz,direction);
#ifndef NPGS_PLANET_MEDIUM_RECONSTRUCT
    if(along<=0.0 && WorldLength(star.PositionRadius.xyz)>bound) discard;
#endif
    float pixelAngle=2.0*tan(0.5*Scene.FovRadians)/Scene.Resolution.y;
    float size=bound/(WorldLength(star.PositionRadius.xyz)*pixelAngle);
    float nearWeight=smoothstep(2.0,6.0,size);
    vec4 photon=PlanetCameraPhoton(index,direction);
    float energy=abs(photon.w),unit=PlanetFrames[index].PositionHigh.w;
    vec3 localDirection=photon.xyz/energy;
    PlanetLocalRay local=PlanetCameraRay(index,localDirection);
#ifdef NPGS_PLANET_MEDIUM_RECONSTRUCT
    // Neighbouring fragments must still participate in the ray differential.
    vec3 dx=dFdx(local.Direction),dy=dFdy(local.Direction);
    if(ray.Status!=1 || (along<=0.0 && WorldLength(star.PositionRadius.xyz)>bound)) discard;
#endif
    float shift=ray.ObserverEnergy/(abs(ray.Momentum.w)*energy);
    WorldVolumeResult material;
    float first;
#ifdef NPGS_PLANET_MEDIUM_RECONSTRUCT
    PlanetReconstructionStride=int(MediumGrid.LayerBounds.x);
    PlanetDiamondGrid=MediumGrid.LayerBounds.w>0.0;
    PlanetReconstructionBounds=CatalogWork[CatalogIndex].Bounds;
    vec4 ground=ReadMaterialPixel(0u,PlanetMaterialPixel());
    vec4 light=ReadMaterialPixel(1u,PlanetMaterialPixel());
    if(!(light.w>0.0)) discard;
    bool reconstructed=false;
    vec4 moment=vec4(0.0);
    if(MediumGrid.LayerBounds.z>0.0)
    {
        PlanetData planet=Planets[index].Surface;
        // In ellipsoidal density coordinates |origin × unit direction| is
        // the tangent radius. Compensated products retain a small impact
        // parameter for distant near-parallel inputs.
        PlanetSplitVector origin=PlanetDensityCoordinates(local.OriginHigh,local.OriginLow,
            planet.SpinAxis.xyz,planet.Geometry.zw);
        vec3 impact=WorldPreciseCross(origin.High,local.Direction);
        vec3 impactLow=WorldPreciseCross(origin.Low,local.Direction);
        float tangentHeight=PlanetPreciseAltitude(impact,impactLow,planet.Shape.x,planet.Geometry.x);
        if(tangentHeight<0.0 && size>64.0 && !PlanetDiamondGrid && planet.Shape.w==0.0)
        {
            float ratio=tangentHeight/planet.Shape.x;
            float cosine2=-ratio*(2.0+ratio);
            float blend=smoothstep(0.03,0.12,cosine2)*smoothstep(64.0,192.0,size);
            if(blend>0.0)
            {
                vec3 closest=cross(local.Direction,impact/planet.Shape.x+impactLow/planet.Shape.x);
                vec3 radial=normalize(closest-sqrt(cosine2)*local.Direction);
                reconstructed=PlanetReconstructFiltered(index,radial,blend,true,vec3(0.0),ground,0.0,local,pixelAngle/energy,
                    material.Radiance,material.Transmission,moment);
            }
        }
        if(!reconstructed)
            reconstructed=PlanetReconstructMedium(ground,pixelAngle/energy*length(local.OriginHigh),
                material.Radiance,material.Transmission);
        if(!reconstructed) discard;
        if(tangentHeight>MediumGrid.LayerBounds.y)
        {
            // GroundPrepare admitted the full chord. Its two halves have
            // identical extinction and a finite root at the atmosphere top.
            float halfChord=sqrt(max(0.0,(planet.Shape.z-tangentHeight)
                *(2.0*planet.Shape.x+planet.Shape.z+tangentHeight)));
            vec3 tau=2.0*PlanetGasOpticalDepth(planet,tangentHeight,0.0,halfChord,local.MetricLength);
            vec3 exact=exp(-tau);
            vec3 coarseOpacity=vec3(1.0)-material.Transmission;
            for(int channel=0;channel<3;++channel)
            {
                float t=tau[channel];
                float opacity=t<0.01 ? t*(1.0-t*(0.5-t/6.0)) : 1.0-exact[channel];
                if(coarseOpacity[channel]>0.0)
                    material.Radiance[channel]*=opacity/coarseOpacity[channel];
            }
            material.Transmission=exact;
        }
    }
    else
    {
        float footprint=pixelAngle/energy*length(local.OriginHigh);
        // At the limb, an entire scale height can lie between two rays.
        // The cloud-free chord's attenuation is then unresolved even on
        // the same side of the silhouette. Keep native nodes and leave
        // the missing samples for the existing finite-segment pass.
        if(ground.z==0.0 && ground.w>=0.0 && !PlanetDiamondGrid)
        {
            PlanetData planet=Planets[index].Surface;
            if(planet.Shape.w>0.0 && local.Altitude>planet.Shape.z
                && planet.Rayleigh.w>0.0 && footprint*float(PlanetReconstructionStride)>planet.Rayleigh.w
                && any(notEqual(ivec2(gl_FragCoord.xy)%PlanetReconstructionStride,ivec2(0)))) discard;
        }
        vec4 bank=vec4(0.0);
        int radius=PlanetReconstructionStride==2 ? 8 : 2*PlanetReconstructionStride;
        bool contour=!PlanetDiamondGrid && PlanetReconstructionStride>=2
            && MediumGrid.LayerBounds.y>0.0 && Scene.PlanetVolumetricClouds!=0
            && MaterialPixelCapacity()/uint(Scene.Resolution.x)>=uint(2*radius+PlanetReconstructionStride);
        if(contour && ground.z==0.0 && local.Mu<0.0
            && local.Altitude>MediumGrid.LayerBounds.y && local.Altitude<Planets[index].Surface.Shape.z
            && Planets[index].Surface.Shape.w>0.0 && Planets[index].Surface.State.w==2u
            && PlanetWeatherQuadrants(index))
        {
            vec2 gradient=vec2(dot(dx,local.Radial),dot(dy,local.Radial));
            reconstructed=PlanetGrazingMedium(ground,footprint,gradient,radius,
                material.Radiance,material.Transmission);
        }
        if(!reconstructed && !PlanetDiamondGrid && Planets[index].Surface.Shape.w>0.0)
        {
            vec3 guide=vec3(0.0);
            if(ground.z>0.0) guide=PlanetWaterGuide(index,local,pixelAngle/energy,bank);
            float blend=PlanetReconstructionStride>=3 ? 1.0 : guide.y;
            if(blend>0.0 && PlanetReconstructionStride>1)
                reconstructed=PlanetReconstructFiltered(index,vec3(0.0),blend,false,guide,ground,footprint,
                    local,pixelAngle/energy,
                    material.Radiance,material.Transmission,moment);
            if(!reconstructed) bank=vec4(0.0);
        }
        if(!reconstructed)
            reconstructed=PlanetReconstructMedium(ground,footprint,material.Radiance,material.Transmission);
        if(!reconstructed && ground.z==1.0 && contour)
        {
            PlanetData planet=Planets[index].Surface;
            float relief=planet.TerrainBounds.y-PlanetOpaqueHeight(planet);
            bool thin=PlanetReconstructionStride==2 && relief<=footprint && MediumGrid.LayerBounds.y<=footprint;
            bool water=planet.State.w==2u && PlanetWeatherQuadrants(index);
            // The ground tangent can cross the whole plume from inside the atmosphere.
            float ceiling=water ? MediumGrid.LayerBounds.y : planet.Shape.z;
            if(planet.Shape.w>0.0 && local.Altitude>ceiling && (water || thin))
                reconstructed=PlanetGrazingMedium(ground,footprint,vec2(0.0),radius,
                    material.Radiance,material.Transmission);
        }
        if(!reconstructed) discard;
        // Bound the angular correction by the radiance of the solved
        // column. A native or unfiltered solve has the same cloud surface.
        vec3 change=PlanetBankLighting(index,local,bank,moment,dx,dy);
        vec3 capacity=0.57*material.Radiance;
        for(int c=0;c<3;++c)
            if(capacity[c]>0.0)
                material.Radiance[c]+=change[c]*capacity[c]/(capacity[c]+abs(change[c]));
    }
    first=ground.w;
    if(ground.z>0.0)
    {
        material.Radiance+=material.Transmission*light.rgb;
        material.Transmission=vec3(0.0);
    }
#else
#ifdef NPGS_PLANET_FULL_SEGMENTS
    const bool partial=false;
#else
    const bool partial=true;
#endif
    float materialAngle=pixelAngle/energy;
#ifdef NPGS_PLANET_MEDIUM_PREPARE
    // Set the sampling cone for this grid. Resolved droplet morphology
    // uses the camera pixel's own angular footprint inside the material.
    materialAngle *= PlanetMediumSamplingWidth(Planets[index].Surface.Shape.w > 0.0);
#endif
    float groundMeters;
    material=PlanetEvaluateMaterial(index,local,localDirection,
        WorldProxyDistance(NPGS_MATERIAL_COORD.xy)*unit*energy,partial,materialAngle,first,groundMeters);
#endif
    if(first<0.0 && nearWeight>=1.0) discard;
    vec3 opacity=clamp(1.0-material.Transmission,0.0,1.0);
    if(nearWeight<1.0)
    {
        float coverage=WorldRelativeSpheroidWeight(star.PositionRadius.xyz,
            WorldDirection(star.PositionRadius.xyz),star.PositionRadius.w,star.SpinAxis);
        material.Radiance=mix(PlanetFrames[index].FarRadiance.rgb*coverage,material.Radiance,nearWeight);
        opacity=mix(vec3(clamp(coverage,0.0,1.0)),opacity,nearWeight);
    }
    float weight=CatalogWork[CatalogIndex].State.RepresentationWeight;
    FragColor=vec4(weight*material.Radiance*pow(shift,4.0),1.0);
    FragTransmission=vec4(1.0-weight*opacity,0.0);
#ifndef NPGS_PLANET_MEDIUM_PREPARE
    if (WorldNeedsOrbitDepth() && all(equal(FragTransmission.rgb, vec3(0.0))))
    {
#ifndef NPGS_PLANET_SURFACE_CONSUME
        // The prepare pass or the single-pass path owns the full-resolution hit.
        if (groundMeters >= 0.0)
            WorldStoreOrbitDepth(WorldDepthEncode(groundMeters / (unit * energy)));
#endif
#ifndef NPGS_PLANET_SURFACE_PREPARE
        // Gas opacity is only available after the medium has been resolved.
        if (Planets[index].Surface.Shape.w == 0.0)
        {
            float gasMeters = PlanetGasReferenceDistance(index, local, localDirection,
                WorldProxyDistance(gl_FragCoord.xy) * unit * energy);
            if (gasMeters >= 0.0)
                WorldStoreOrbitDepth(WorldDepthEncode(gasMeters / (unit * energy)));
        }
#endif
    }
#endif
    gl_FragDepth=WorldDepthEncode(first>=0.0 ? first/(unit*energy) : max(0.0,along));
}

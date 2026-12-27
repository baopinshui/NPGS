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
    if(ray.Status!=1) discard;
    vec3 direction=normalize(-ray.Momentum.xyz);
    uint index=star.SurfaceIndex-1u;
    float bound=star.PositionRadius.w*PlanetBoundRatio(index);
    float along=dot(star.PositionRadius.xyz,direction);
    if(along<=0.0 && WorldLength(star.PositionRadius.xyz)>bound) discard;
    float pixelAngle=2.0*tan(0.5*Scene.FovRadians)/Scene.Resolution.y;
    float size=bound/(WorldLength(star.PositionRadius.xyz)*pixelAngle);
    float nearWeight=smoothstep(2.0,6.0,size);
    vec4 photon=PlanetCameraPhoton(index,direction);
    float energy=abs(photon.w),unit=PlanetFrames[index].PositionHigh.w;
    vec3 localDirection=photon.xyz/energy;
    PlanetLocalRay local=PlanetCameraRay(index,localDirection);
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
                reconstructed=PlanetReconstructGiant(index,radial,blend,material.Radiance,material.Transmission);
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
    else if(!PlanetReconstructMedium(ground,pixelAngle/energy*length(local.OriginHigh),
        material.Radiance,material.Transmission)) discard;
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
    material=PlanetEvaluateMaterial(index,local,localDirection,
        WorldProxyDistance(NPGS_MATERIAL_COORD.xy)*unit*energy,partial,materialAngle,first);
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
    gl_FragDepth=WorldDepthEncode(first>=0.0 ? first/(unit*energy) : max(0.0,along));
}

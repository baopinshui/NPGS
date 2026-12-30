#ifndef NPGS_PLANET_CLOUD_SHADOW_QUERY
#define NPGS_PLANET_CLOUD_SHADOW_QUERY
#include "PlanetCloudShadowStorage.glsl"
#include "PlanetCloudShadowCube.glsl"

#include "PlanetDeepShadow.glsl"

vec4 PlanetDeepTexel(vec3 cell,vec3 origin,vec3 inverseSize,uint flags,uvec2 tiles)
{
    vec2 step=vec2(PlanetDeepSize-1u);
    uvec2 tile=min(uvec2(cell.xy/step),tiles-1u);
    uint slot=tile.x+tiles.x*tile.y;
    cell.xy=cell.xy-vec2(tile)*step+0.5;
    float depth=float(PlanetDeepShoulder)+cell.z;
    uint page=uint(depth)/16u;
    cell.z=depth-float(16u*page)+float(PlanetDeepPage(flags+(slot<<PlanetDeepRankShift),page));
    return textureLod(PlanetCloudShadowTexture,(origin+cell)*inverseSize,0.0);
}

vec4 PlanetDeepTransmission(uint index,uint source,vec3 radial,float altitude)
{
    uint receiver=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint map=(receiver*PlanetAnalyticCapacity+source)*4u;
#if !defined(NPGS_PLANET_VIEW_CAPABILITY) && !defined(NPGS_PLANET_SKY_WRITE)
    if(map>=CloudShadowStates.length() || CloudShadowStates[map].Identity.x!=index)
        return vec4(0.0);
#endif
    if((CloudShadowStates[map].Dispatch.w&PlanetDeepActive)==0u) return vec4(0.0);
    PlanetDeepFrame frame=PlanetReadDeepFrame(map);
    vec3 delta=(radial-frame.Radial)*(Planets[index].Surface.Shape.x+frame.Height)
        +radial*(altitude-frame.Height);
    vec3 position=vec3(dot(delta,frame.Across),dot(delta,frame.Rise),
        -dot(delta,frame.Toward));
    uint flags=CloudShadowStates[map].Dispatch.w;
    uvec2 tiles=PlanetDeepTiles(flags);
    vec2 extent=PlanetDeepLattice(tiles);
    vec2 st=position.xy/frame.HalfSize.xy;
    vec2 q=st/(1.0-PlanetDeepBend+PlanetDeepBend*abs(st));
    vec3 pitch=PlanetDeepPitch(frame,q,extent);
    vec3 cell=vec3((0.5*q+0.5)*extent,(position.z+frame.HalfSize.z)/pitch.z);
    vec3 span=min(cell,vec3(extent,PlanetDeepLayers-PlanetDeepShoulder)-cell);
    float edge=min(min(span.x,span.y),span.z);
    if(!(edge>0.5)) return vec4(0.0);
    ivec3 size=textureSize(PlanetCloudShadowTexture,0);
    uint columns=uint(size.x)/PlanetDeepSize.x;
    vec3 inverseSize=1.0/vec3(size);
    vec3 origin=vec3(PlanetShadowTile(CloudShadowStates[map].Identity.z,columns,0u),0.0);
    vec4 depth=PlanetDeepTexel(cell,origin,inverseSize,flags,tiles);
    vec3 light=exp(-depth.rgb);
    float radius=depth.y>0.0 ? frame.Disc*(depth.w/depth.y) : 0.0;
    vec2 penumbra=radius/pitch.xy;
    float widest=max(penumbra.x,penumbra.y);
    if(widest>0.36)
    {
        // Four positive samples over the disk, E[x^2]=E[y^2]=R^2/4.
        // Stay inside the owner's texel centres even along tile edges.
        vec2 halfWidth=min(0.5*penumbra,span.xy-0.5);
        vec3 disk=vec3(0.0);
        for(uint i=0u;i<4u;++i)
        {
            vec2 side=vec2((i&1u)==0u ? -1.0 : 1.0,i<2u ? -1.0 : 1.0);
            vec3 tap=cell+vec3(side*halfWidth,0.0);
            disk+=exp(-PlanetDeepTexel(tap,origin,inverseSize,flags,tiles).rgb);
        }
        light=mix(light,0.25*disk,smoothstep(0.36,0.80,widest));
    }
    return vec4(light,smoothstep(0.5,3.0,edge));
}

vec3 PlanetCloudCachedTransmission(uint index,uint source,vec3 radial,float altitude,
    vec3 position,vec3 incoming,float footprintMeters)
{
    if(Planets[index].Surface.State.w==0u) return vec3(1.0);
    uint receiver=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
    uint map=(receiver*PlanetAnalyticCapacity+source)*4u;
#if !defined(NPGS_PLANET_VIEW_CAPABILITY) && !defined(NPGS_PLANET_SKY_WRITE)
    if(map>=CloudShadowStates.length() || CloudShadowStates[map].Identity.x!=index
        || CloudShadowStates[map].Identity.w==0u)
        return PlanetCloudTransmission(index,position,incoming,footprintMeters);
#endif
    // ViewSource admits only resident candidates. RecordWorldScene builds
    // every active source's map and barriers it before these material draws.
    // Other consumers retain the unprepared finite-chord fallback above.
    return PlanetCloudCubeTransmission(index,source,CloudShadowStates[map].Identity.z,radial,altitude);
}

// A normalized chord turns by at most its length divided by the smaller
// endpoint radius. Bound the terrain on that cone before sampling the cloud.
// A failed bound leaves the original pointwise surface tests intact.
bool PlanetCloudShadowNeedsGround(uint index,vec3 radial,float bottom,float lengthMapped)
{
    PlanetData planet=Planets[index].Surface;
    if(planet.Ocean.x>0.0 && bottom<planet.Terrain.z) return true;
    if(!(planet.Terrain.x>0.0)) return planet.Ocean.x<=0.0 && bottom<0.0;
    if(bottom>=planet.TerrainBounds.y) return false;
    float minimumRadius=planet.Shape.x+bottom;
    if(!(planet.Geology.x>0.0 && planet.Geology.z>0.0 && planet.TerrainBounds.z>=0.0
        && minimumRadius>0.0)) return true;

    vec3 axis=normalize(planet.SpinAxis.xyz);
    vec4 rotation=PlanetFrames[index].SurfaceRotation;
    vec3 parallel=axis*dot(axis,radial);
    vec3 rock=parallel+(rotation.x+rotation.z)*(radial-parallel)
        -(rotation.y+rotation.w)*cross(axis,radial);
    // Same 1.3 * 3.75 continental slope limit and FP32 allowance as PlanetTerrainRay.
    float sweep=lengthMapped/minimumRadius;
    float field=PlanetContinentField(rock,planet.State.z).w+4.875*(sweep+1.90734863e-6);
    float upper=planet.Terrain.x*PlanetTerrainBroadUpper(field,planet.Geology,1.0)-planet.Terrain.y;
    float load=upper<planet.Terrain.z ? planet.TerrainBounds.z : 1.0;
    upper=planet.Terrain.z+load*(upper-planet.Terrain.z);
    return upper>bottom;
}

vec3 PlanetCloudLocalShadow(uint index,uint source,vec3 radial,float altitude,
    vec3 position,vec3 incoming,float footprint,float referenceDistance,float maximumDistance,
    float sineRadius,float weight,float opaqueDepth)
{
    PlanetData planet=Planets[index].Surface;
    vec4 resolved=PlanetDeepTransmission(index,source,radial,altitude);
    if(resolved.w==1.0)
    {
        if(weight==1.0) return resolved.rgb;
        vec3 distant=PlanetCloudCachedTransmission(index,source,radial,altitude,position,incoming,footprint);
        return mix(distant,resolved.rgb,weight);
    }
    vec3 densityDirection=PlanetDensityPosition(planet,incoming);
    float metric=length(densityDirection);
    densityDirection/=metric;
    float mu=dot(radial,densityDirection);
    float top=altitude,bottom=altitude;
    uint enabled=0u;
    for(uint layer=0u;layer<4u;++layer)
        if(PlanetClouds[4u*index+layer].Shape.z>0.0)
        {
            enabled|=1u<<layer;
            top=max(top,PlanetClouds[4u*index+layer].Shape.y);
            bottom=min(bottom,PlanetClouds[4u*index+layer].Shape.x);
        }
    float outerDistance=PlanetClipSegment(planet.Shape.x,top,altitude,mu,
        maximumDistance*metric,false).y/metric;
    if(!(outerDistance>0.0)) return vec3(1.0);
    // A downward ray can leave the shell toward the interior. Do not spread
    // twelve local samples across a planetary diameter and skip the near cloud.
    vec4 inner=PlanetClipSegment(planet.Shape.x,bottom,altitude,mu,
        outerDistance*metric,false);
    float distance=inner.w!=0.0 ? min(outerDistance,inner.x/metric) : outerDistance;
    bool coarseOnly=!(distance>0.0);
    vec3 depth=vec3(0.0);
    float first=0.0;
    if(!coarseOnly)
    {
#ifdef NPGS_CLOUD_LIGHT_GRID_BUILD
    distance=min(distance,referenceDistance);
    float firstStep=max(footprint,referenceDistance/63.0);
    uint samples=uint(clamp(ceil(log2(1.0+distance/firstStep)),2.0,6.0));
#else
    float firstStep=max(footprint,referenceDistance/255.0);
    uint samples=uint(clamp(ceil(log2(1.0+distance/firstStep)),2.0,12.0));
#endif
    // Water specialization has a liquid plume and at most its linked
    // ice layer. Include both even if the view ray lies in only one.
    uint low=0u,high=0u,families=0u;
    vec2 a=vec2(0.0),b=vec2(0.0);
    bool clipGround=true;
    if(PlanetHasWaterCloudPair)
    {
        low=uint(findLSB(enabled));
        high=uint(findMSB(enabled));
        a=PlanetClouds[4u*index+low].Shape.xy;
        b=PlanetClouds[4u*index+high].Shape.xy;
        families=PlanetCloudFamilies(index,enabled);
        clipGround=PlanetCloudShadowNeedsGround(index,radial,bottom,distance*metric);
    }
    float normalization=1.0/(exp2(float(samples))-1.0);
    // Fine near the receiver, wider cells farther away. The stellar cone and
    // cell width filter density together, rather than jittering a sparse ray.
    for(uint cell=0u;cell<samples;++cell)
    {
        float last=cell+1u==samples ? distance
            : distance*(exp2(float(cell+1u))-1.0)*normalization;
        float step=last-first;
        float along=0.5*(first+last);
        float mapped=along*metric;
        float height=PlanetAltitude(planet.Shape.x,altitude,mu,mapped);
        vec3 normal=normalize(radial+mapped/(planet.Shape.x+altitude)*densityDirection);
        float width=max(max(footprint,along*sineRadius),0.5*step);
        uint layers=0u;
        if(PlanetHasWaterCloudPair)
        {
            if(height>a.x && height<a.y) layers|=1u<<low;
            if(height>b.x && height<b.y) layers|=1u<<high;
        }
        else
        {
            for(uint layer=0u;layer<4u;++layer)
            {
                vec3 shape=PlanetClouds[4u*index+layer].Shape.xyz;
                if(shape.z>0.0 && height>shape.x && height<shape.y) layers|=1u<<layer;
            }
        }
        if(layers!=0u)
        {
            uint roots=PlanetHasWaterCloudPair
                ? (bitCount(families&15u)==1 ? families : layers)
                : PlanetCloudFamilies(index,layers);
            vec4 amounts=PlanetCloudFamilyDensities(index,normal,height,width,layers,roots,
                clipGround,false,-1,vec4(0.0));
            // Preserve the slot order used in the RGB optical depth sum.
            for(uint bits=layers;bits!=0u;bits&=bits-1u)
            {
                uint layer=uint(findLSB(bits));
                float amount=amounts[layer];
                if(amount>0.0) depth+=step*amount*PlanetLocalCloudOptics(index,layer,normal).Extinction.rgb;
            }
        }
        first=last;
        // Only actual accumulated RGB depth can hide the unresolved suffix.
        // Nominal extinction cannot declare a thin billow or a gap opaque.
        if(all(greaterThan(depth,vec3(opaqueDepth)))) break;
    }
    }
    // The cached suffix starts at the end of the detailed prefix. Never
    // multiply detailed attenuation by a cache that already contains it.
    vec3 result=exp(-depth);
    vec3 coarse=vec3(1.0);
    // Prefix suffix and coarse blend use one cached/fallback query body.
    [[dont_unroll]] for(uint query=0u;query<(coarseOnly || weight==1.0 ? 1u : 2u);++query)
    {
        bool suffix=!coarseOnly && query==0u;
        if(suffix && first>=outerDistance) continue;
        vec3 queryRadial=radial,queryPosition=position;
        float queryAltitude=altitude,queryFootprint=footprint;
        if(suffix)
        {
            float mapped=first*metric;
            queryAltitude=PlanetAltitude(planet.Shape.x,altitude,mu,mapped);
            queryRadial=normalize(radial+mapped/(planet.Shape.x+altitude)*densityDirection);
            queryPosition=position+first*incoming;
            queryFootprint=footprint+first*sineRadius;
        }
        vec3 value=PlanetCloudCachedTransmission(index,source,queryRadial,queryAltitude,
            queryPosition,incoming,queryFootprint);
        if(suffix) result*=value;
        else coarse=value;
    }
    vec3 shadow=coarseOnly ? coarse : mix(coarse,result,weight);
    return mix(shadow,mix(coarse,resolved.rgb,weight),resolved.w);
}
#endif

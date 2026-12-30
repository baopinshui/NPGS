#ifndef NPGS_PLANET_CLOUD_LIGHT_GRID
#define NPGS_PLANET_CLOUD_LIGHT_GRID
#include "WorldMaterialScratch.glsl"
#include "PlanetLightLayout.h"

uvec2 PlanetCloudLightGridSize()
{
    return (uvec2(Scene.Resolution) + (CloudLightGridStep - 1u)) / CloudLightGridStep;
}

float PlanetCloudLightGridAngularWidth()
{
    return (2.0*float(CloudLightGridStep))*tan(0.5*Scene.FovRadians)/Scene.Resolution.y;
}

uint PlanetCloudLightGridAddress(uvec2 pixel)
{
    uint width=PlanetCloudLightGridSize().x;
    uint rows=4u*MaterialPixelCapacity()/(width*CloudLightGridStride);
    return 4u*MaterialPixelCapacity()+((pixel.y%rows)*width+pixel.x)*CloudLightGridStride;
}

float PlanetCloudLightGridDistance(vec4 span,float fraction)
{
    return span.x+span.z*(exp2(fraction*log2(1.0+(span.y-span.x)/span.z))-1.0);
}

bool PlanetCloudGridDirectionResolved(uint index,uint layers,vec3 outgoing)
{
    float angularCell=PlanetCloudLightGridAngularWidth();
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        vec4 sphere=PlanetLightValues[base+1u+4u*source];
        vec3 incoming=PlanetLightValues[base+3u+4u*source].xyz;
        float radius=asin(min(1.0,sphere.w/length(sphere.xyz)));
        float cosine=dot(incoming,-outgoing);
        for(uint slot=0u;slot<4u;++slot)
        {
            if((layers&(1u<<slot))==0u) continue;
            PlanetCloudLayer cloud=PlanetClouds[4u*index+slot];
            if(cloud.State.w==0u)
            {
                float width=max(radius,4e-7/(6.2831853*cloud.Microphysics.x));
                if(width<angularCell && cosine>cos(4.0*width+angularCell)) return false;
            }
            else
            {
                // The same disk-filtered HG parameter as PlanetCloudLayerPhase.
                // Its half-power chord squared is (2^(2/3)-1)*(1-|g|)^2/|g|.
                float g=cloud.Extinction.w*0.5*(1.0+cos(radius));
                float magnitude=abs(g);
                float halfChord2=0.587401052*(1.0-magnitude)*(1.0-magnitude);
                if(halfChord2>=16.0*angularCell*angularCell*magnitude) continue;
                float width=2.0*asin(min(1.0,0.5*sqrt(halfChord2/magnitude)));
                if(sign(g)*cosine>cos(min(3.14159265,4.0*width+angularCell))) return false;
            }
        }
    }
    return true;
}

struct PlanetCloudGridRay
{
    float First;
    float Last;
    vec3 FirstClouds[PlanetCloudGridFields];
    vec3 LastClouds[PlanetCloudGridFields];
    vec3 FirstDifference;
    vec3 LastDifference;
    vec3 FirstGas;
    vec3 LastGas;
    vec3 FirstDiffuse;
    vec3 LastDiffuse;
};

bool PlanetCloudLightSegment(float distance,uint layers,inout PlanetCloudGridRay cache)
{
    vec2 coordinate=NPGS_MATERIAL_COORD.xy*vec2(PlanetCloudLightGridSize())/Scene.Resolution-0.5;
    ivec2 first=ivec2(floor(coordinate));
    vec2 fraction=fract(coordinate);
    uvec4 addresses;
    vec4 weights=vec4(0.0),firstT,depthScale,toLog;
    float nextDistance=1e30,total=0.0;
    for(uint corner=0u;corner<4u;++corner)
    {
        ivec2 offset=ivec2(corner&1u,corner>>1u);
        vec2 axis=mix(1.0-fraction,fraction,bvec2(offset));
        float weight=axis.x*axis.y;
        if(weight==0.0) continue;
        uvec2 pixel=uvec2(clamp(first+offset,ivec2(0),ivec2(PlanetCloudLightGridSize())-1));
        uint address=PlanetCloudLightGridAddress(pixel);
        vec4 span=uintBitsToFloat(MaterialPixels[address]);
        if(span.w==0.0 || distance>=span.y) continue;
        if(distance<span.x)
        {
            // A previously absent corner can enter before any current depth knot.
            nextDistance=min(nextDistance,span.x);
            continue;
        }
        float bands=float(CloudLightGridNodes-1u);
        float logSpan=log2(1.0+(span.y-span.x)/span.z);
        toLog[corner]=bands/logSpan;
        float z=clamp(log2(1.0+(distance-span.x)/span.z)*toLog[corner],0.0,bands);
        uint node=min(uint(z),CloudLightGridNodes-2u);
        firstT[corner]=z-float(node);
        depthScale[corner]=span.z+(distance-span.x);
        nextDistance=min(nextDistance,min(span.y,span.x+span.z*(exp2(float(node+1u)*logSpan/bands)-1.0)));
        addresses[corner]=address+1u+6u*node;
        weights[corner]=weight;
        total+=weight;
    }
    if(total<0.5) return false;
    cache.First=distance;
    cache.Last=max(nextDistance,distance+max(0.01,abs(distance)*1e-6));
    cache.FirstGas=cache.LastGas=cache.FirstDiffuse=cache.LastDiffuse=vec3(0.0);
    for(uint member=0u;member<PlanetCloudGridFields;++member)
    {
        cache.FirstClouds[member]=vec3(0.0);
        cache.LastClouds[member]=vec3(0.0);
    }
    cache.FirstDifference=cache.LastDifference=vec3(0.0);
    weights/=total;
    // Both endpoints occupy the same two depth nodes in each contributing
    // angular column. Fetch each RGB pair once and apply the two log-depth weights.
    for(uint corner=0u;corner<4u;++corner)
    {
        float weight=weights[corner];
        if(weight==0.0) continue;
        uint address=addresses[corner];
        float left=firstT[corner];
        float right=min(1.0,left+toLog[corner]*log2(1.0+(cache.Last-distance)/depthScale[corner]));
        vec4 gasLow=uintBitsToFloat(MaterialPixels[address]);
        vec4 gasHigh=uintBitsToFloat(MaterialPixels[address+6u]);
        cache.FirstGas+=weight*mix(gasLow.rgb,gasHigh.rgb,left);
        cache.LastGas+=weight*mix(gasLow.rgb,gasHigh.rgb,right);
        vec4 diffuseLow=uintBitsToFloat(MaterialPixels[address+5u]);
        vec4 diffuseHigh=uintBitsToFloat(MaterialPixels[address+11u]);
        cache.FirstDiffuse+=weight*mix(diffuseLow.rgb,diffuseHigh.rgb,left);
        cache.LastDiffuse+=weight*mix(diffuseLow.rgb,diffuseHigh.rgb,right);
        vec3 differenceLow=vec3(gasLow.w,diffuseLow.w,0.0);
        vec3 differenceHigh=vec3(gasHigh.w,diffuseHigh.w,0.0);
        uint remaining=layers;
        for(uint member=0u;remaining!=0u;++member)
        {
            uint layer=uint(findLSB(remaining));
            remaining&=remaining-1u;
            vec4 low=uintBitsToFloat(MaterialPixels[address+1u+layer]);
            vec4 high=uintBitsToFloat(MaterialPixels[address+7u+layer]);
            cache.FirstClouds[member]+=weight*mix(low.rgb,high.rgb,left);
            cache.LastClouds[member]+=weight*mix(low.rgb,high.rgb,right);
            differenceLow.b=low.w;
            differenceHigh.b=high.w;
        }
        cache.FirstDifference+=weight*mix(differenceLow,differenceHigh,left);
        cache.LastDifference+=weight*mix(differenceLow,differenceHigh,right);
    }
    return true;
}

bool PlanetCloudGridEmission(uint index,vec3 direction,float fromCamera,
    vec3 radial,float altitude,vec3 gasWeight,vec4 density,mat4x2 boundaries,vec3 thermal,float footprint,
    float visibility,uint layers,inout PlanetCloudGridRay cache,out vec3 emission)
{
    vec3 gas,diffuse;
    if(fromCamera>=cache.Last)
    {
        if(cache.Last<0.0 && !PlanetCloudGridDirectionResolved(index,layers,-direction)) return false;
        if(!PlanetCloudLightSegment(fromCamera,layers,cache)) return false;
    }
    // Fine density cells share the same coarse illumination segment. Only
    // angular-grid knot crossings fetch its fields; density is not cached here.
    float fraction=clamp((fromCamera-cache.First)/(cache.Last-cache.First),0.0,1.0);
    gas=mix(cache.FirstGas,cache.LastGas,fraction);
    diffuse=mix(cache.FirstDiffuse,cache.LastDiffuse,fraction);
    emission=gasWeight*(gas+diffuse)+thermal;
    uint remaining=layers;
    for(uint member=0u;remaining!=0u;++member)
    {
        uint layer=uint(findLSB(remaining));
        remaining&=remaining-1u;
        if(!(density[layer]>0.0)) continue;
        PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
        float feature=max(0.6*(cloud.Shape.y-cloud.Shape.x),0.002*cloud.Shape.w);
        float resolved=visibility*(1.0-smoothstep(0.125,0.5,footprint/feature));
        vec3 transport=max(vec3(0.0),cloud.Extinction.rgb-cloud.Scattering.rgb*PlanetCloudFirstMoment(cloud));
        vec3 difference=mix(cache.FirstDifference,cache.LastDifference,fraction);
        vec3 incident=PlanetResolvedCloudDiffuse(diffuse,difference,boundaries[layer],
            (0.25*feature*density[layer])*transport,0.25*feature,resolved);
        vec3 light=cache.FirstClouds[member]*(1.0-fraction)+cache.LastClouds[member]*fraction;
        emission+=density[layer]*cloud.Scattering.rgb*(light+incident);
    }
    return true;
}
#endif

#ifndef NPGS_PLANET_CLOUD_PROJECTION
#define NPGS_PLANET_CLOUD_PROJECTION
#include "PlanetCloudShadowQuery.glsl"

// Project the sun towards the same water column as the viewing ray. The
// atmosphere is an ellipsoid, so distances here are in density coordinates.
vec4 PlanetWaterShadow(uint index,vec3 radial,float altitude,vec3 incoming,
    float footprint,float sineRadius,float toDisk,uint families)
{
    PlanetData planet=Planets[index].Surface;
    uint parent=uint(findLSB(families&15u));
    PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
    if(layer.State.w!=0u || !(layer.Shape.z>0.0 && layer.Extinction.y>0.0)) return vec4(0.0);

    vec3 direction=PlanetDensityPosition(planet,incoming);
    float metric=length(direction);
    direction/=metric;
    float start=dot(radial,direction);
    if(!(start>0.0)) return vec4(0.0);

    uint child=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
    PlanetCloudLayer ice=child<4u ? PlanetClouds[4u*index+child] : layer;
    PlanetCloudLayer plume=layer;
    plume.Shape.y=ice.Shape.y;
    float span=plume.Shape.y-layer.Shape.x;
    if(altitude>=plume.Shape.y) return vec4(1.0);
    float h=mix(max(altitude,layer.Shape.x),max(altitude,layer.Shape.y),0.36);
    float d=PlanetTopDistance(planet.Shape.x,h,altitude,start);
    float inverseRadius=1.0/(planet.Shape.x+altitude);
    vec3 center=normalize(radial+direction*(d*inverseRadius));
    // A single weather profile cannot represent a ray running through many
    // different fronts. Hand the long chords to the angular shadow map.
    float entry=PlanetTopDistance(planet.Shape.x,max(altitude,layer.Shape.x),altitude,start);
    float exitDistance=PlanetTopDistance(planet.Shape.x,plume.Shape.y,altitude,start);
    float drift=(exitDistance-entry)*sqrt(max(0.0,1.0-start*start));
    float cell=planet.Shape.x/float(PlanetWeatherSize-1u);
    float reliability=1.0-smoothstep(cell,3.0*cell,drift);
    if(!(reliability>0.0)) return vec4(0.0);

    vec3 body=PlanetCloudBodyRadial(index,center);
    vec4 field=PlanetReadWeather(index,parent,body);
    if(max(field.x,field.w)<=0.0) return vec4(vec3(1.0),reliability);
    uint seed=planet.State.z^(0x68bc21ebu*(parent+1u));
    float extent=min(exitDistance,metric*toDisk);
    float penumbra=2.0*sineRadius*min(d,extent)/metric;
    float width=sqrt(footprint*footprint+penumbra*penumbra);
    vec2 cover=PlanetCloudBanks(index,planet,body,seed,width,field.xw,field.y,layer.Shape.y-layer.Shape.x);
    float resolved=1.0-smoothstep(0.08,0.48,width/span);
    float stable=1.0-smoothstep(0.60,0.90,field.y);
    vec3 transmission=vec3(1.0);
    vec2 limits=PlanetPlumeHeights(field.y);
    float base=layer.Shape.x+span*limits.x;
    float depth=span*(limits.y-limits.x);
    float lower=max(altitude,base);
    float first=PlanetTopDistance(planet.Shape.x,lower,altitude,start);
    if(field.x>0.0 && lower<base+depth && first<extent)
    {
        // Integrate distances on the finite chord. Parametrising by height
        // would introduce 1/mu at tangency. Keep a nearby stellar endpoint in
        // distance coordinates even if its altitude rounds to the receiver's.
        float cosine=((planet.Shape.x+altitude)*start+first)/(planet.Shape.x+lower);
        float chord=min(extent-first,PlanetTopDistance(planet.Shape.x,base+depth,lower,cosine));
        float radialStart=planet.Shape.x+lower;
        float firstU=(lower-base)/depth;
        vec3 local=vec3(0.0);
        if(resolved>0.0)
        {
            const vec4 nodes=vec4(0.0694318442,0.3300094782,0.6699905218,0.9305681558);
            const vec4 weights=vec4(0.1739274226,0.3260725774,0.3260725774,0.1739274226);
            vec4 weather=vec4(cover.x,field.y,limits);
            float scale=field.z/field.x;
            for(int i=0;i<4;++i)
            {
                float along=nodes[i]*chord;
                float rise=PlanetAltitude(radialStart,0.0,cosine,along);
                float height=lower+rise;
                float u=firstU+rise/depth;
                float distance=first+along;
                vec3 sampleRadial=normalize(radial+direction*(distance*inverseRadius));
                vec3 parcel=PlanetCloudBodyRadial(index,sampleRadial);
                vec2 boundary;
                float n=PlanetLiquidCloudDensity(planet,plume,parcel,weather,u,
                    width,seed,scale,false,boundary);
                float phase=child>=4u ? 0.0 : layer.Shape.y>ice.Shape.x
                    ? smoothstep(ice.Shape.x,layer.Shape.y,height) : float(height>=ice.Shape.x);
                vec3 extinction=(1.0-phase)*layer.Extinction.rgb+phase*(1.0-stable*phase)*ice.Extinction.rgb;
                local+=weights[i]*n*extinction;
            }
            local*=chord;
        }
        // Average transmitted flux. Mixing optical depths darkens the
        // unresolved edge as soon as one dense lobe enters the pixel.
        if(resolved==1.0) transmission=exp(-local/metric);
        else
        {
            // The filtered unit-mass parabolic profile integrates to
            // u²(3-2u). Factor its difference before dividing by the span.
            float lastU=firstU+PlanetAltitude(radialStart,0.0,cosine,chord)/depth;
            float profile=firstU*(1.0-firstU)+lastU*(1.0-lastU)
                +(firstU+lastU)*(2.0-firstU-lastU);
            float column=PlanetPlumeColumnDepth(field,cover.x)*profile*(chord/depth);
            transmission=exp(-column*layer.Extinction.rgb/(layer.Extinction.y*metric));
            if(resolved>0.0) transmission=mix(transmission,exp(-local/metric),resolved);
        }
    }
    if(child<4u)
    {
        float low=max(altitude,ice.Shape.x);
        float startIce=PlanetTopDistance(planet.Shape.x,low,altitude,start);
        if(extent>startIce)
        {
            float chord=extent-startIce;
            transmission*=exp(-0.022*ice.Extinction.rgb*chord*stable*cover.y/metric);
        }
    }
    return vec4(transmission,reliability);
}

vec3 PlanetBeamTransmission(uint index,uint source,uint families,vec3 radial,float altitude,
    vec3 point,vec3 incoming,float footprint,vec4 sphere)
{
    vec4 resolved=PlanetDeepTransmission(index,source,radial,altitude);
    if(resolved.w==1.0) return resolved.rgb;
    vec4 shadow=vec4(0.0);
    if(bitCount(families&15u)==1)
    {
        PlanetData planet=Planets[index].Surface;
        float distance=WorldLength(sphere.xyz-point/planet.Shape.x);
        float sineRadius=min(1.0,sphere.w/distance);
        float toDisk=planet.Shape.x*max(0.0,distance-sphere.w);
        shadow=PlanetWaterShadow(index,radial,altitude,incoming,footprint,sineRadius,toDisk,families);
    }
    if(shadow.w<1.0)
    {
        vec3 cache=PlanetCloudCachedTransmission(index,source,radial,altitude,point,incoming,footprint);
        shadow.rgb=mix(cache,shadow.rgb,shadow.w);
    }
    return mix(shadow.rgb,resolved.rgb,resolved.w);
}
#endif

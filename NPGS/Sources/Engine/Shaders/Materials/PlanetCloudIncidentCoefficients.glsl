#ifndef NPGS_PLANET_CLOUD_INCIDENT_COEFFICIENTS
#define NPGS_PLANET_CLOUD_INCIDENT_COEFFICIENTS

struct PlanetCloudIncidentCoefficients
{
    vec3 Gas;
    vec3 Diffuse;
    vec3 HemisphericDifference;
    vec3 Clouds[4];
};

// Shared illumination coefficients; material density, absorption, local
// colour and emission remain at the fine geometry samples, including mixed phase.
PlanetCloudIncidentCoefficients PlanetCloudIncidentCoefficientsAt(uint index,uint layers,
    PlanetLocalRay ray,vec3 outgoing,float distance,float footprint,float visibility,uint candidates)
{
    PlanetData planet=Planets[index].Surface;
    float mapped=distance*ray.MetricLength;
    vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    PlanetCloudAmbient ambient=PlanetReadCloudAmbient(index,radial,altitude,outgoing,layers);
    float depolarization=planet.Chemistry.y;
    PlanetCloudIncidentCoefficients result;
    result.Gas=0.75/(1.0+2.0*depolarization)
        *((1.0+3.0*depolarization)*ambient.Trace+(1.0-depolarization)*ambient.Quadratic);
    float detailDistance=1e30,feature=1e30;
    vec3 up,down;
    PlanetReadCloudFlux(index,radial,altitude,up,down);
    vec3 diffuse=(up+down)*0.159154943091895;
    result.Diffuse=diffuse;
    result.HemisphericDifference=(down-up)*0.159154943091895;
    vec3 background=vec3(0.0);
    for(uint layer=0u;layer<4u;++layer) result.Clouds[layer]=vec3(0.0);
    for(uint bits=layers;bits!=0u;bits&=bits-1u)
    {
        uint layer=uint(findLSB(bits));
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        vec3 first=PlanetCloudFirstMoment(cloud);
        vec3 second=cloud.State.w!=0u ? first*first
            : PlanetDropletValues[PlanetDropletStride*cloud.State.y+517u].rgb;
        result.Clouds[layer]=ambient.Trace+1.5*first*ambient.Linear
            +0.25*second*(3.0*ambient.Quadratic-ambient.Trace);
        background=max(background,result.Clouds[layer]+diffuse);
        float thickness=cloud.Shape.y-cloud.Shape.x;
        float extinction=max(cloud.Extinction.x,max(cloud.Extinction.y,cloud.Extinction.z));
        detailDistance=min(detailDistance,min(0.5*thickness,8.0/extinction));
        feature=min(feature,max(0.6*thickness,0.002*cloud.Shape.w));
    }
    vec3 point=planet.Shape.x*PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    uint base=PlanetAnalyticBase(index);
    for(;candidates!=0u;candidates&=candidates-1u)
    {
        uint source=uint(findLSB(candidates));
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy=PlanetAnalyticEnergy(planet,light,at,radial,altitude,incoming);
        if(!any(greaterThan(energy,vec3(0.0)))) continue;
        vec3 delta=light.PositionRadius.xyz-point/planet.Shape.x;
        float sourceDistance=WorldLength(delta);
        float sineRadius=min(1.0,light.PositionRadius.w/sourceDistance);
        bool cached=source<CloudRayCachedSources && (CloudRayPhaseMask&(1u<<source))!=0u;
        float theta=0.0,radius=0.0;
        if(layers!=0u && !(cached && layers==(1u<<CloudRayLayer)))
        {
            // Finite nearby disks and any unmatched phase use the live
            // visible-centroid direction, even if another layer was cached.
            theta=atan(length(cross(incoming,outgoing)),-dot(incoming,outgoing));
            radius=asin(sineRadius);
        }
        // Compact active members, preserving physical slot order. Read the
        // same disk-filtered response for importance and final RGB scattering.
        vec3 phases[PlanetCloudGridFields];
        vec3 strongest=vec3(0.0);
        uint bits=layers;
        for(uint member=0u;bits!=0u;++member)
        {
            uint layer=uint(findLSB(bits));
            bits&=bits-1u;
            vec3 phase=cached && CloudRayLayer==layer ? CloudRayResponse[source]
                : PlanetCloudLayerPhase(PlanetClouds[4u*index+layer],theta,radius);
            phases[member]=phase;
            strongest=max(strongest,energy*phase);
        }
        float score=max(light.Energy.x,max(light.Energy.y,light.Energy.z));
        float importance=0.0,detail=0.0;
        if(score>CloudRayDetailThreshold && visibility>0.0)
        {
            for(uint channel=0u;channel<3u;++channel)
                if(strongest[channel]>0.0)
                    importance=max(importance,strongest[channel]/(strongest[channel]+background[channel]));
            detail=visibility*(1.0-smoothstep(0.125,0.5,footprint/feature))*smoothstep(0.005,0.05,importance);
            if(detail>0.0 && CloudRayDetailThreshold>0.0)
                detail*=smoothstep(CloudRayDetailThreshold,2.0*CloudRayDetailThreshold,score);
        }
        vec3 shadow;
        if(detail>0.0)
        {
            float opaqueDepth=importance<1.0
                ? max(8.0,log(1000.0*importance/(1.0-importance))) : 1e30;
            shadow=PlanetCloudLocalShadow(index,source,radial,altitude,point,incoming,
                footprint,detailDistance,planet.Shape.x*max(0.0,sourceDistance-light.PositionRadius.w),
                sineRadius,detail,opaqueDepth);
        }
        else shadow=PlanetCloudCachedTransmission(index,source,radial,altitude,point,incoming,footprint);
        energy*=shadow;
        result.Gas+=energy*PlanetRayleighDisk(incoming,light.Direction.w,outgoing,planet.Chemistry.y);
        bits=layers;
        for(uint member=0u;bits!=0u;++member)
        {
            uint layer=uint(findLSB(bits));
            bits&=bits-1u;
            result.Clouds[layer]+=energy*phases[member];
        }
    }
    return result;
}

PlanetCloudIncidentCoefficients PlanetCloudIncidentCoefficientsAt(uint index,uint layers,
    PlanetLocalRay ray,vec3 outgoing,float distance,float footprint,float visibility)
{
    uint count=floatBitsToUint(PlanetLightValues[PlanetAnalyticBase(index)].x);
    return PlanetCloudIncidentCoefficientsAt(index,layers,ray,outgoing,distance,footprint,visibility,(1u<<count)-1u);
}

float PlanetCloudIncidentCoefficientStep(uint index,uint layers,PlanetLocalRay ray,vec2 interval,out uint visible)
{
    PlanetData planet=Planets[index].Surface;
    float step=interval.y-interval.x,angularScale=1.0;
    for(uint bits=layers;bits!=0u;bits&=bits-1u)
    {
        uint layer=uint(findLSB(bits));
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        float feature=max(0.6*(cloud.Shape.y-cloud.Shape.x),0.002*cloud.Shape.w);
        float extinction=max(cloud.Extinction.x,max(cloud.Extinction.y,cloud.Extinction.z));
        step=min(step,min(feature/16.0,2.0/extinction));
        if(cloud.State.w==0u) angularScale=min(angularScale,4e-7/(6.2831853*cloud.Microphysics.x));
    }
    float mapped=0.5*(interval.x+interval.y)*ray.MetricLength;
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    vec3 point=PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    // For a point within halfSpan of the midpoint the unit radial
    // changes by at most halfSpan/(radius-halfSpan). The mapped light
    // vector changes by at most halfSpan/R. Bound the deepest horizon
    // and largest apparent disk over the entire clipped chord.
    float halfSpan=0.5*(interval.y-interval.x)*ray.MetricLength;
    float radius=planet.Shape.x+altitude;
    float endHeight=max(0.0,altitude+halfSpan-PlanetOpaqueHeight(planet));
    float dip=sqrt(endHeight*(2.0*(radius+halfSpan)-endHeight))/(radius+halfSpan);
    float pivot=halfSpan/planet.Shape.x;
    float sweep=halfSpan<0.5*radius ? halfSpan/(radius-halfSpan) : 2.0;
    float stretch=max(1.0,1.0/planet.Shape.y);
    visible=0u;
    for(uint source=0u;source<count;++source)
    {
        vec4 sphere=PlanetLightValues[base+1u+4u*source];
        vec3 delta=PlanetDensityPosition(planet,sphere.xyz-point);
        float lengthMid=length(delta);
        float margin=sweep*lengthMid+pivot+dip*(lengthMid+pivot)+stretch*sphere.w;
        if(dot(radial,delta)+margin+0.000002*(1.0+lengthMid)>=0.0) visible|=1u<<source;
        float distance=length(sphere.xyz-point);
        float nearDistance=max(0.0,planet.Shape.x*distance-0.5*(interval.y-interval.x));
        float angle=max(asin(min(1.0,sphere.w/distance)),angularScale);
        step=min(step,0.005*angle*nearDistance);
    }
    return step;
}

#endif

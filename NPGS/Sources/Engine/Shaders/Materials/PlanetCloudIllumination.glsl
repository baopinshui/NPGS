#ifndef NPGS_PLANET_CLOUD_ILLUMINATION
#define NPGS_PLANET_CLOUD_ILLUMINATION
#include "PlanetCloudDensity.glsl"
#include "PlanetCloudFlux.glsl"
#include "PlanetCloudProjection.glsl"

// Per invocation; prepared once for this finite cloud interval. Finite nearby
// stars retain the original position-dependent angular response.
// This is a bounded per-ray reuse cache, not a limit on the light set.
// Uncached sources still evaluate their original finite-disk response.
const uint CloudRayCachedSources=4u;
vec3 CloudRayResponse[CloudRayCachedSources];
uint CloudRayPhaseMask=0u;
uint CloudRayLayer=4u;
float CloudRayDetailThreshold=0.0;

void PlanetPrepareCloudRay(uint index,PlanetLocalRay ray,vec3 outgoing,vec2 interval)
{
    PlanetData planet=Planets[index].Surface;
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    float span=interval.y-interval.x;
    float mapped=0.5*(interval.x+interval.y)*ray.MetricLength;
    vec3 middle=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    vec3 position=PlanetPhysicalPosition(planet,middle*(1.0+altitude/planet.Shape.x));
    uint layers=0u;
    float largestParticle=0.0;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(!(cloud.Shape.z>0.0)) continue;
        largestParticle=max(largestParticle,cloud.Microphysics.x);
        if(altitude>cloud.Shape.x && altitude<cloud.Shape.y) layers|=1u<<layer;
    }
    float narrowest=largestParticle>0.0 ? 4e-7/(6.2831853*largestParticle) : 1.0;
    CloudRayLayer=bitCount(layers)==1 ? uint(findLSB(layers)) : 4u;
    CloudRayPhaseMask=0u;
    vec4 brightest=vec4(0.0);
    CloudRayDetailThreshold=0.0;
    // The fifth energy order statistic is zero for up to four sources.
    if(count>4u)
    {
        for(uint source=0u;source<count;++source)
        {
            vec3 energy=PlanetLightValues[base+2u+4u*source].rgb;
            float score=max(energy.x,max(energy.y,energy.z));
            for(uint rank=0u;rank<4u;++rank)
            {
                float previous=brightest[rank];
                brightest[rank]=max(previous,score);
                score=min(previous,score);
            }
            CloudRayDetailThreshold=max(CloudRayDetailThreshold,score);
        }
    }
    for(uint source=0u;source<min(count,CloudRayCachedSources);++source)
    {
        uint at=base+1u+4u*source;
        vec4 light=PlanetLightValues[at];
        vec3 delta=light.xyz-position;
        float distance=length(delta),radius=asin(min(1.0,light.w/distance));
        float angularVariation=span/(planet.Shape.x*distance);
        vec3 incoming=delta/distance;
        if(!PlanetIndependentGiant && planet.Shape.w>0.0)
        {
            // A partially occulted stellar disk uses the visible disk's
            // centroid in PlanetAnalyticEnergy. Cache only when the whole
            // finite chord sees the disk above its local tangent plane.
            // The radial cone encloses every point on this chord; this is a
            // sufficient condition, so horizon/dip cases use their exact query.
            float radialRatio=0.5*span*ray.MetricLength/(planet.Shape.x+altitude);
            if(radialRatio>=1.0) continue;
            float radialCone=asin(radialRatio);
            vec3 densityIncoming=PlanetDensityPosition(planet,incoming);
            float metric=length(densityIncoming);
            float condition=max(planet.Shape.y,1.0/planet.Shape.y);
            float width=sin(radius)*max(1.0,1.0/planet.Shape.y)/metric;
            float margin=width+2.0*sin(0.5*radialCone)+condition*angularVariation;
            if(dot(middle,densityIncoming/metric)<=margin) continue;
        }
        // min_i(max(r,w_i)) = max(r,min_i(w_i)). All layers, including
        // the linked ice, participate in the original resolution test.
        float smallest=min(1.0,max(radius,narrowest));
        if(angularVariation>0.005*smallest) continue;
        CloudRayPhaseMask|=1u<<source;
        float theta=atan(length(cross(incoming,outgoing)),-dot(incoming,outgoing));
        // LayeredMedium has cut every layer boundary. A single active layer
        // can cache its RGB phase response, not just repeat its table lookup
        // from the same angles at each density step. Overlaps retain angles.
        CloudRayResponse[source]=CloudRayLayer<4u
            ? PlanetCloudLayerPhase(PlanetClouds[4u*index+CloudRayLayer],theta,radius)
            : vec3(theta,radius,0.0);
    }
}

struct PlanetCloudAmbient
{
    vec3 Trace;
    vec3 Linear;
    vec3 Quadratic;
};

PlanetCloudAmbient PlanetReadCloudAmbient(uint index,vec3 radial,float altitude,vec3 outgoing,uint layers)
{
    PlanetIncidentMoments residual;
    vec3 irradiance;
    PlanetFirstMoment first;
    PlanetIncidentFieldMoments(index,radial,altitude,false,layers!=0u,residual,irradiance,first);
    PlanetCloudAmbient ambient;
    // With a fixed outgoing direction every phase contraction depends only
    // on these three RGB values. Do not carry a separate vector per layer.
    ambient.Trace=(residual.XX+residual.YY+residual.ZZ)*0.07957747154594767;
    ambient.Linear=-(first.X*outgoing.x+first.Y*outgoing.y+first.Z*outgoing.z)*0.07957747154594767;
    ambient.Quadratic=(residual.XX*(outgoing.x*outgoing.x)+residual.YY*(outgoing.y*outgoing.y)
        +residual.ZZ*(outgoing.z*outgoing.z)+2.0*(residual.XY*(outgoing.x*outgoing.y)
        +residual.XZ*(outgoing.x*outgoing.z)+residual.YZ*(outgoing.y*outgoing.z)))*0.07957747154594767;
    return ambient;
}

PlanetCloudAmbient PlanetMixCloudAmbient(PlanetCloudAmbient a,PlanetCloudAmbient b,float fraction)
{
    PlanetCloudAmbient result;
    result.Trace=mix(a.Trace,b.Trace,fraction);
    result.Linear=mix(a.Linear,b.Linear,fraction);
    result.Quadratic=mix(a.Quadratic,b.Quadratic,fraction);
    return result;
}

vec3 PlanetResolvedCloudDiffuse(vec3 mean,vec3 difference,vec2 boundary,
    vec3 transportDepth,float extent,float resolved)
{
    // Projecting an isotropic upper and lower hemisphere onto a tilted boundary
    // gives weights (1 +/- n.z)/2. The conservative two-stream slab has affine
    // irradiance and optical extrapolation distance 1/sqrt(3) at its boundary.
    float surface=1.0-clamp(boundary.x/extent,0.0,1.0);
    vec3 contrast=transportDepth/(transportDepth+vec3(0.5773502692));
    vec3 incident=mean+difference*(resolved*surface*boundary.y)*contrast;
    return incident*mix(vec3(1.0),vec3(1.0)-exp(-transportDepth),resolved);
}

vec3 PlanetCloudEmissionAmbient(uint index, vec3 radial, float altitude, vec3 outgoing,
    vec3 gasWeight,vec4 cloudDensity,vec3 isotropicWeight,PlanetCloudAmbient ambient,vec3 diffuse,
    vec3 diffuseDifference,mat4x2 boundaries,float footprint,float detailVisibility)
{
    PlanetData planet=Planets[index].Surface;
    float depolarization=planet.Chemistry.y;
    vec3 rayleigh=0.75/(1.0+2.0*depolarization)
        *((1.0+3.0*depolarization)*ambient.Trace+(1.0-depolarization)*ambient.Quadratic);
    vec3 result=gasWeight*(rayleigh+diffuse)+isotropicWeight*(ambient.Trace+diffuse);
    vec3 scattering[4];
    float detailDistance=1e30,detailScale=1e30;
    for (uint layer = 0u; layer < 4u; ++layer)
    {
        scattering[layer]=vec3(0.0);
        if (cloudDensity[layer] > 0.0)
        {
            PlanetCloudLayer cloud = PlanetLocalCloudOptics(index,layer,radial);
            scattering[layer]=cloudDensity[layer]*cloud.Scattering.rgb;
            float thickness=cloud.Shape.y-cloud.Shape.x;
            float extinction=max(cloud.Extinction.x,max(cloud.Extinction.y,cloud.Extinction.z));
            detailDistance=min(detailDistance,min(0.5*thickness,8.0/extinction));
            detailScale=min(detailScale,max(0.6*thickness,0.002*cloud.Shape.w));
            vec3 firstMoment=PlanetCloudFirstMoment(cloud);
            vec3 secondMoment=cloud.State.w!=0u ? firstMoment*firstMoment
                : PlanetDropletValues[PlanetDropletStride*cloud.State.y+517u].rgb;
            vec3 filtered=ambient.Trace+1.5*firstMoment*ambient.Linear
                +0.25*secondMoment*(3.0*ambient.Quadratic-ambient.Trace);
            // The global diffuse field represents the average cloud column.
            // Near a resolved billow's boundary, fewer transport interactions
            // can build that field. Use the existing local density/optics;
            // unresolved columns retain their original closure and energy.
            float feature=max(0.6*thickness,0.002*cloud.Shape.w);
            float resolved=detailVisibility*(1.0-smoothstep(0.125,0.5,footprint/feature));
            vec3 transport=max(vec3(0.0),cloud.Extinction.rgb-cloud.Scattering.rgb*firstMoment);
            vec3 localDiffuse=PlanetResolvedCloudDiffuse(diffuse,diffuseDifference,boundaries[layer],
                (0.25*feature*cloudDensity[layer])*transport,0.25*feature,resolved);
            result+=scattering[layer]*(filtered+localDiffuse);
            result += cloudDensity[layer]*PlanetCloudThermalSource(index,cloud,altitude);
        }
    }
    vec3 point = planet.Shape.x * PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    uint base = PlanetAnalyticBase(index);
    uint count = floatBitsToUint(PlanetLightValues[base].x);
    vec3 background=max(result,vec3(0.0));
    for (uint source = 0u; source < count; ++source)
    {
        uint at = base + 1u + 4u * source;
        PlanetLight light = PlanetLight(PlanetLightValues[at], PlanetLightValues[at+1u], PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy = PlanetAnalyticEnergy(planet, light, at, radial, altitude, incoming);
        if (!any(greaterThan(energy, vec3(0.0)))) continue;
        vec3 response=gasWeight*PlanetRayleighDisk(incoming,light.Direction.w,outgoing,planet.Chemistry.y)
            +isotropicWeight*0.07957747154595;
        bool hasCloud=any(greaterThan(cloudDensity,vec4(0.0)));
        bool cachedPhase=(CloudRayPhaseMask&(1u<<source))!=0u;
        vec2 geometry=vec2(0.0);
        if(hasCloud && !cachedPhase)
        {
            // atan preserves the forward lobe when cos(theta) rounds to one.
            geometry.x=atan(length(cross(incoming,outgoing)),-dot(incoming,outgoing));
            vec3 sourceDelta=light.PositionRadius.xyz-point/planet.Shape.x;
            geometry.y=asin(min(1.0,light.PositionRadius.w/WorldLength(sourceDelta)));
        }
        else if(hasCloud && cachedPhase && CloudRayLayer==4u) geometry=CloudRayResponse[source].xy;
        for (uint layer = 0u; layer < 4u; ++layer)
        {
            if (cloudDensity[layer] > 0.0)
            {
                // Weather-dependent optical colour was evaluated once above.
                // Phase metadata is independent of the local colour and source.
                PlanetCloudLayer cloud = PlanetClouds[4u*index+layer];
                vec3 phase;
                if(cachedPhase && layer==CloudRayLayer) phase=CloudRayResponse[source];
                else
                {
                    // At a cut shared by two layers, the reconstructed sample
                    // altitude can lie on the other side of the rounded cut.
                    // That layer must use its actual angles, never (0,0).
                    if(cachedPhase && CloudRayLayer<4u)
                    {
                        geometry.x=atan(length(cross(incoming,outgoing)),-dot(incoming,outgoing));
                        vec3 sourceDelta=light.PositionRadius.xyz-point/planet.Shape.x;
                        geometry.y=asin(min(1.0,light.PositionRadius.w/WorldLength(sourceDelta)));
                    }
                    phase=PlanetCloudLayerPhase(cloud,geometry.x,geometry.y);
                }
                response+=scattering[layer]*phase;
            }
        }
        energy*=response;
        if(!any(greaterThan(energy,vec3(0.0)))) continue;
        // Bound the possible local-shadow correction before spending density
        // queries. The unshadowed source bounds every transmission in [0,1].
        // Keep RGB channels separate so a coloured weak source is not hidden
        // by an unrelated bright channel. This never removes the source itself.
        float importance=0.0;
        for(uint channel=0u;channel<3u;++channel)
            if(energy[channel]>0.0)
                importance=max(importance,energy[channel]/(energy[channel]+background[channel]));
        float score=max(light.Energy.x,max(light.Energy.y,light.Energy.z));
        float detail=score>CloudRayDetailThreshold && detailDistance<1e30 ? detailVisibility
            *(1.0-smoothstep(0.125,0.5,footprint/detailScale))
            *smoothstep(0.005,0.05,importance) : 0.0;
        if(detail>0.0 && CloudRayDetailThreshold>0.0)
            detail*=smoothstep(CloudRayDetailThreshold,2.0*CloudRayDetailThreshold,score);
        if(detail>0.0)
        {
            vec3 sourceDelta=light.PositionRadius.xyz-point/planet.Shape.x;
            float sourceDistance=WorldLength(sourceDelta);
            float sineRadius=min(1.0,light.PositionRadius.w/sourceDistance);
            float maximumDistance=planet.Shape.x*max(0.0,sourceDistance-light.PositionRadius.w);
            // Below this remaining direct-source bound, the distant cached
            // suffix can alter at most 0.1% of the local background per source.
            // With no background, trace the cloud exit instead of hiding light.
            float opaqueDepth=importance<1.0
                ? max(8.0,log(1000.0*importance/(1.0-importance))) : 1e30;
            energy*=PlanetCloudLocalShadow(index,source,radial,altitude,point,incoming,
                footprint,detailDistance,maximumDistance,sineRadius,detail,opaqueDepth);
        }
        else energy*=PlanetCloudCachedTransmission(index,source,radial,altitude,point,incoming,footprint);
        result+=energy;
    }
    return result;
}

vec3 PlanetCloudEmission(uint index,vec3 radial,float altitude,vec3 outgoing,
    vec3 gasWeight,vec4 cloudDensity,vec3 isotropicWeight)
{
    uint layers=0u;
    for(uint layer=0u;layer<4u;++layer)
        if(cloudDensity[layer]>0.0) layers|=1u<<layer;
    PlanetCloudAmbient ambient=PlanetReadCloudAmbient(index,radial,altitude,outgoing,layers);
    vec3 upward,downward;
    PlanetReadCloudFlux(index,radial,altitude,upward,downward);
    return PlanetCloudEmissionAmbient(index,radial,altitude,outgoing,gasWeight,cloudDensity,isotropicWeight,
        ambient,(upward+downward)*0.159154943091895,vec3(0.0),mat4x2(0.0),0.0,0.0);
}

vec3 PlanetCloudGroundLight(uint index, vec3 radial, float altitude, vec3 normal, float footprint)
{
    PlanetData planet = Planets[index].Surface;
    vec3 point = planet.Shape.x * PlanetPhysicalPosition(planet, radial * (1.0 + altitude / planet.Shape.x));
    PlanetIncidentMoments residual;
    PlanetFirstMoment first;
    vec3 background;
    PlanetReadIncidentFieldMoments(index,radial,altitude,false,false,true,residual,background,first);
    vec3 irradiance=PlanetCloudFluxSample(index,radial,0u,false);
    uint families=Scene.PlanetVolumetricClouds!=0 && PlanetWeatherQuadrants(index)
        ? PlanetCloudFamilies(index,15u) : 0u;
    uint base = PlanetAnalyticBase(index);
    uint count = floatBitsToUint(PlanetLightValues[base].x);
    for (uint source = 0u; source < count; ++source)
    {
        uint at = base + 1u + 4u * source;
        PlanetLight light = PlanetLight(PlanetLightValues[at], PlanetLightValues[at+1u], PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy = PlanetAnalyticEnergy(planet, light, at, radial, altitude, incoming);
        float cosine = max(0.0, dot(normal, incoming));
        if (cosine > 0.0 && any(greaterThan(energy, vec3(0.0))))
        {
            vec3 shadow=PlanetBeamTransmission(index,source,families,radial,altitude,
                point,incoming,footprint,light.PositionRadius);
            irradiance+=energy*cosine*shadow;
        }
    }
    // Cloud visibility is bounded by one, so the unoccluded background
    // bounds every possible correction. Do not trace an extra vertical
    // column for light below the rounding scale of this irradiance.
    if(any(greaterThan(background,irradiance*5.96046448e-8)))
    {
        vec3 vertical=PlanetCloudTransmission(index,point,normal,0.0);
        const vec4 cosine=vec4(0.069431844203,0.330009478208,0.669990521792,0.930568155797);
        const vec4 weight=2.0*cosine*vec4(0.173927422569,0.326072577431,0.326072577431,0.173927422569);
        vec3 averageTransmission=vec3(0.0);
        for(int j=0;j<4;++j) averageTransmission+=weight[j]*pow(vertical,vec3(1.0/cosine[j]));
        irradiance+=background*averageTransmission;
    }
    return irradiance;
}
#endif

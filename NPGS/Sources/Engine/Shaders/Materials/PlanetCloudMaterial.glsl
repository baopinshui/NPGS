#ifndef NPGS_PLANET_CLOUD_MATERIAL
#define NPGS_PLANET_CLOUD_MATERIAL

#include "PlanetOpticalQuadrature.glsl"
#include "PlanetCloudSurface.glsl"
#include "PlanetCloudSampling.glsl"
#include "PlanetCloudQuality.glsl"
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
#include "PlanetCloudLightGrid.glsl"
#endif

#ifdef NPGS_PLANET_MEDIUM_PREPARE
// Green cloud interactions visible to this ray. x is their first height
// moment (metres), y their probability. Gas and rings only attenuate them.
// Height, weight, and path distance of visible green cloud scattering.
// Distance stays well defined at the horizon and discriminates both crossings.
vec3 PlanetCloudMoment=vec3(0.0);
#endif

float PlanetCloudRayPhase(uint seed)
{
#ifdef NPGS_SKY_CONTENT_BUILD
    return PlanetCloudSamplePhase(uvec2(gl_GlobalInvocationID.x,0u),seed);
#elif defined(NPGS_WORLD_FOOTPRINT) && !defined(NPGS_VERTEX_SOURCE)
    // Stratify on the actual invocation grid. Full-resolution coordinates
    // give only even indices in the half-resolution pass and lose its strata.
    uvec2 pixel=uvec2(floor(gl_FragCoord.xy));
#ifdef NPGS_PLANET_MEDIUM_PREPARE
    if(MediumGrid.LayerBounds.w>0.0)
    {
        uint phase=uint(MediumGrid.LayerBounds.w==2.0);
        pixel=uvec2(pixel.x+pixel.y+phase,pixel.y-pixel.x);
    }
#endif
    // No frame seed until a cloud-specific temporal reconstruction exists.
    // Static views must not acquire independent illumination noise each frame.
    return PlanetCloudSamplePhase(pixel,seed);
#else
    return 0.5;
#endif
}

vec3 PlanetCloudOpticalCell(uint index,PlanetLocalRay ray,float distance,float footprintMeters,uint activeLayers,uint families,bool meanOnly,
    out vec3 radial,out float altitude,out vec3 gasDensity,out vec4 cloudDensity)
{
    PlanetData planet=Planets[index].Surface;
    float mapped=distance*ray.MetricLength;
    altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    gasDensity=PlanetDensity(planet,altitude);
    vec3 extinction=PlanetOpticalDepth(planet,gasDensity);
    cloudDensity=PlanetCloudFamilyDensities(index,radial,altitude,footprintMeters,
        activeLayers,families,false,meanOnly,-1,vec4(0.0));
    for(uint layer=0u;layer<4u;++layer)
    {
        if(cloudDensity[layer]>0.0)
            extinction+=cloudDensity[layer]*PlanetLocalCloudOptics(index,layer,radial).Extinction.rgb;
    }
    return extinction;
}

#include "PlanetCloudIncidentCoefficients.glsl"

// Each spectral channel integrates extinction at the original finite cells.
// Lighting is sampled at the scattering-weighted mean distance in each
// subcolumn. The expectation inside a homogeneous cell uses its exponential
// attenuation, including the optically thick entrance skin.
WorldVolumeResult PlanetOpticalSingleFamily(uint index,PlanetLocalRay ray,vec3 direction,vec2 interval,
    vec2 cone,uint samples,uint layers,uint families,bool meanOnly,bool paired,out bool cloudy)
{
    PlanetData planet=Planets[index].Surface;
    uint layer=uint(findLSB(paired ? families&15u : layers));
    uint child=paired ? bitfieldExtract(families,int(4u+3u*layer),3)-1u : layer;
    PlanetCloudLayer ice=PlanetClouds[4u*index+child];
    float step=(interval.y-interval.x)/float(samples);
    uint bankStride=1u;
    if(paired)
    {
        // Dense vertical extinction needs more nodes than horizontal
        // weather. Project the segment on the tangent plane, splitting
        // a lighting interval when its traversal can resolve another feature.
        float mapped=(interval.x+0.5*(interval.y-interval.x))*ray.MetricLength;
        vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
        float mu=dot(radial,ray.Direction);
        float across=(interval.y-interval.x)*ray.MetricLength*sqrt(max(0.0,1.0-mu*mu));
        float bins=clamp(ceil(across/cone.x),1.0,float(samples));
        bankStride=max(1u,(samples/2u)/uint(bins));
    }
    WorldVolumeResult result=WorldVolume(vec3(0.0),1.0);
    cloudy=false;
    CloudRayPhaseMask=0u;
    // A linked liquid/ice column spans up to three distinct phase ranges.
    // Retain the two lighting centroids per range of the split solution.
    uint parts=paired ? 6u : 2u;
    for(uint part=0u;part<parts;++part)
    {
        vec3 gasWeight=vec3(0.0),cloudWeight=vec3(0.0);
        vec3 iceWeight=vec3(0.0);
        float firstMoment=0.0,weight=0.0;
        uint first=part*samples/parts,last=(part+1u)*samples/parts;
        uint nextBank=first;
        vec4 bank=vec4(0.0);
        for(uint cell=first;cell<last;++cell)
        {
            float distance=interval.x+(float(cell)+0.5)*step;
            float mapped=distance*ray.MetricLength;
            float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
            vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
            vec3 gasDensity=PlanetDensity(planet,altitude);
            float width=max(cone.x+cone.y*distance,0.5*step);
            PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
            float amount,frozen=0.0;
            if(paired)
            {
                if(cell==nextBank)
                {
                    nextBank=min(last,cell+bankStride);
                    float at=interval.x+0.5*float(cell+nextBank)*step;
                    vec3 center=normalize(ray.Radial+at*ray.MetricLength/(planet.Shape.x+ray.Altitude)*ray.Direction);
                    vec3 body=PlanetCloudBodyRadial(index,center);
                    bank=PlanetReadWeather(index,layer,body);
                    // Keep the mass ratio separate from the redistributed
                    // coverage. Only this local record has been divided.
                    bank.z=bank.x>0.0 ? bank.z/bank.x : 0.0;
                    bank.xw=PlanetCloudBanks(index,planet,body,planet.State.z^(0x68bc21ebu*(layer+1u)),
                        max(cone.x+cone.y*at,0.5*step),bank.xw,bank.y,cloud.Shape.y-cloud.Shape.x);
                }
                mat4x2 boundaries;
                vec4 beam;
                vec4 density=PlanetCloudFamilyDensities(index,radial,altitude,width,layers,families,
                    false,false,int(layer),bank,boundaries,false,beam,true,false);
                amount=density[layer];
                frozen=density[child];
            }
            else if(cloud.State.w==1u || cloud.State.w==3u)
            {
                vec3 body=PlanetCloudBodyRadial(index,radial);
                vec4 weather=PlanetReadWeather(index,layer,body);
                float nominal=cloud.Shape.y-cloud.Shape.x;
                float thickness=nominal*(weather.w-weather.z);
                amount=0.0;
                if(thickness>0.0)
                {
                    float height=(altitude-cloud.Shape.x-nominal*weather.z)/thickness;
                    float halfSpan=0.5*step*ray.MetricLength*abs(dot(ray.Direction,radial))/thickness;
                    uint seed=planet.State.z^(0x68bc21ebu*(layer+1u));
                    bool inside=height>0.0 && height<1.0;
                    if(cloud.State.w==1u)
                    {
                        float convection=smoothstep(0.15,0.85,weather.y);
                        float scale=max(0.6*nominal,0.004*cloud.Shape.w);
                        float blend=meanOnly ? 1.0 : smoothstep(0.125,0.75,width/scale);
                        amount=blend*PlanetPhotosphereCellDensity(height,halfSpan,convection);
                        if(blend<1.0 && inside)
                            amount+=(1.0-blend)*PlanetGiantCloudShape(planet,cloud,body,weather,
                                height,width,seed,convection,scale);
                    }
                    else
                    {
                        float scale=max(0.65*nominal,0.002*cloud.Shape.w);
                        float blend=meanOnly ? 1.0 : smoothstep(0.15,0.8,width/scale);
                        float mass=PlanetCrystalColumnFraction(cloud,weather.x);
                        amount=blend*mass*PlanetSolidProfileAverage(height,halfSpan);
                        if(blend<1.0 && inside)
                            amount+=(1.0-blend)*PlanetSolidCloudShape(planet,cloud,body,weather,
                                height,width,seed,scale);
                        amount/=weather.w-weather.z;
                    }
                }
                if(cloud.State.w==1u) cloud=PlanetAerosolOptics(cloud,planet.Thermal.x,weather);
            }
            else
            {
                vec4 suspended=PlanetCloudFamilyDensities(index,radial,altitude,width,layers,families,false,meanOnly,-1,vec4(0.0));
                amount=suspended[layer];
            }
            cloudy=cloudy || amount>0.0 || frozen>0.0;
            vec3 extinction=PlanetOpticalDepth(planet,gasDensity)+amount*cloud.Extinction.rgb;
            if(paired) extinction+=frozen*ice.Extinction.rgb;
            vec3 tau=step*extinction,transmission=exp(-tau);
            vec3 integral,location;
            for(int c=0;c<3;++c)
            {
                float t=tau[c];
                integral[c]=t<0.001 ? step*(1.0-t*(0.5-t/6.0)) : (1.0-transmission[c])/extinction[c];
                location[c]=t<0.2 ? 0.5-t*(1.0/12.0-t*t/720.0) : 1.0/t-transmission[c]/(1.0-transmission[c]);
            }
            integral*=result.Transmission;
            vec3 gas=integral*(gasDensity.x*planet.Rayleigh.rgb);
            vec3 aerosol=integral*(amount*cloud.Scattering.rgb);
            gasWeight+=gas;
            cloudWeight+=aerosol;
            result.Radiance+=integral*(amount*PlanetCloudThermalSource(index,cloud,altitude));
            vec3 scattering=gas+aerosol;
            if(paired)
            {
                vec3 crystals=integral*(frozen*ice.Scattering.rgb);
                iceWeight+=crystals;
                scattering+=crystals;
            }
#ifdef NPGS_PLANET_MEDIUM_PREPARE
            // Evaluate the entrance skin at the exponential centroid, not
            // at the middle of a long, nearly opaque cell.
            float interaction=scattering.y-gas.y;
            float centerDistance=mapped+step*ray.MetricLength*(location.y-0.5);
            float level=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,centerDistance);
            PlanetCloudMoment+=interaction*vec3(level,1.0,centerDistance/ray.MetricLength);
#endif
            float mass=dot(scattering,vec3(1.0));
            firstMoment+=mass*float(cell)+dot(scattering,location);
            weight+=mass;
            result.Transmission*=transmission;
        }
        if(weight>0.0)
        {
            float at=interval.x+step*(firstMoment/weight);
            uint visible=any(greaterThan(cloudWeight,vec3(0.0))) ? 1u<<layer : 0u;
            if(paired && any(greaterThan(iceWeight,vec3(0.0)))) visible|=1u<<child;
            PlanetCloudIncidentCoefficients field=PlanetCloudIncidentCoefficientsAt(index,visible,
                ray,-direction,at,0.0,0.0);
            result.Radiance+=gasWeight*(field.Gas+field.Diffuse)+cloudWeight*(field.Clouds[layer]+field.Diffuse);
            if(paired) result.Radiance+=iceWeight*(field.Clouds[child]+field.Diffuse);
        }
    }
    return result;
}

WorldVolumeResult PlanetOpticalCloudInterval(uint index,PlanetLocalRay ray,vec3 direction,
    vec2 interval,vec2 footprintCone,bool cachedCamera,uint samples,uint activeLayers,uint families,bool meanOnly,out bool cloudy)
{
    PlanetData planet=Planets[index].Surface;
    bool paired=false;
#ifdef NPGS_PLANET_PRIMARY_MEDIUM
    // Two active phases with one parent share a single mass and weather
    // field. Only the fully filtered limit may reuse the bank samples.
    if(!PlanetIndependentGiant && !meanOnly && planet.Shape.w>0.0
        && bitCount(activeLayers)==2 && bitCount(families&15u)==1)
    {
        uint parent=uint(findLSB(families&15u));
        uint child=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
        PlanetCloudLayer root=PlanetClouds[4u*index+parent];
        PlanetCloudLayer ice=PlanetClouds[4u*index+child];
        float liquidScale=max(0.65*(ice.Shape.y-root.Shape.x),0.002*root.Shape.w);
        float iceScale=max(0.15*(ice.Shape.y-ice.Shape.x),0.0001*ice.Shape.w);
        paired=root.State.w==0u && footprintCone.x>=0.8*max(liquidScale,iceScale);
    }
#endif
    if(paired || (PlanetMayHaveGiantClouds && bitCount(activeLayers)==1u && planet.Shape.w==0.0))
        return PlanetOpticalSingleFamily(index,ray,direction,interval,footprintCone,samples,
            activeLayers,families,meanOnly,paired,cloudy);
    float step=(interval.y-interval.x)/float(samples);
    // This branch only sees vertically unresolved, filtered columns. Keep
    // deterministic quadrature here; randomizing a smooth profile adds variance.
    const float phase=0.5;
    vec3 total=vec3(0.0);
    cloudy=false;
    for(uint cell=0u;cell<samples;++cell)
    {
        vec3 radial,gasDensity;
        float altitude;
        vec4 cloudDensity;
        float distance=interval.x+(float(cell)+phase)*step;
        total+=step*PlanetCloudOpticalCell(index,ray,distance,
            max(footprintCone.x+footprintCone.y*distance,0.5*step),activeLayers,families,meanOnly,radial,altitude,gasDensity,cloudDensity);
        cloudy=cloudy || any(greaterThan(cloudDensity,vec4(0.0)));
    }
    if(!cloudy) return WorldVolume(vec3(0.0), 1.0);
    vec4 red=PlanetOpticalQuadrature(total.r);
    vec4 green=PlanetOpticalQuadrature(total.g);
    vec4 blue=PlanetOpticalQuadrature(total.b);
    vec3 firstNode=vec3(red.x,green.x,blue.x),lastNode=vec3(red.y,green.y,blue.y);
    vec3 firstWeight=vec3(red.z,green.z,blue.z),lastWeight=vec3(red.w,green.w,blue.w);
    vec3 accumulated=vec3(0.0),radiance=vec3(0.0);
    uint evaluated=0u;
    PlanetPrepareCloudRay(index,ray,-direction,interval);
    for(uint cell=0u;cell<samples && evaluated!=63u;++cell)
    {
        float start=interval.x+float(cell)*step;
        vec3 radial,gasDensity;
        float altitude;
        vec4 cloudDensity;
        float distance=start+phase*step;
        vec3 extinction=PlanetCloudOpticalCell(index,ray,distance,
            max(footprintCone.x+footprintCone.y*distance,0.5*step),activeLayers,families,meanOnly,
            radial,altitude,gasDensity,cloudDensity);
        vec3 optical=step*extinction;
        for(uint node=0u;node<2u;++node)
        {
            vec3 target=node==0u ? firstNode : lastNode;
            vec3 weight=node==0u ? firstWeight : lastWeight;
            vec3 emission=vec3(0.0);
            bool ready=false;
            for(uint channel=0u;channel<3u;++channel)
            {
                uint bit=1u<<(3u*node+channel);
                if((evaluated&bit)!=0u) continue;
                if(weight[channel]==0.0) { evaluated|=bit;continue; }
                if(!(optical[channel]>0.0 && target[channel]<=accumulated[channel]+optical[channel])) continue;
                float fraction=(target[channel]-accumulated[channel])/optical[channel];
                // Reuse only within this original density cell and this
                // Gaussian node. Coloured absorption weights remain distinct.
                if(!ready)
                {
                    float mapped=(start+fraction*step)*ray.MetricLength;
                    float sourceAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
                    vec3 sourceRadial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
                    // Density remains the original piecewise-constant cell. Only
                    // the incident source function is sampled in optical measure.
                    emission=PlanetCloudEmission(index,sourceRadial,sourceAltitude,-direction,
                        planet.Rayleigh.rgb*gasDensity.x,cloudDensity,vec3(0.0));
                    ready=true;
                }
#ifdef NPGS_PLANET_MEDIUM_PREPARE
                if(channel==1u)
                {
                    float amount=0.0;
                    for(uint i=0u;i<4u;++i)
                        if(cloudDensity[i]>0.0)
                            amount+=cloudDensity[i]*PlanetClouds[4u*index+i].Scattering.y;
                    float mapped=(start+fraction*step)*ray.MetricLength;
                    float level=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
                    PlanetCloudMoment+=(weight.y*amount/extinction.y)*vec3(level,1.0,start+fraction*step);
                }
#endif
                radiance[channel]+=weight[channel]*emission[channel]/extinction[channel];
                evaluated|=bit;
            }
        }
        accumulated+=optical;
    }
    return WorldVolumeResult(radiance,exp(-total));
}

PlanetCloudAmbient PlanetCloudAmbientAt(uint index,PlanetLocalRay ray,vec3 outgoing,float distance,uint layers)
{
    PlanetData planet=Planets[index].Surface;
    float mapped=distance*ray.MetricLength;
    vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    return PlanetReadCloudAmbient(index,radial,altitude,outgoing,layers);
}

float PlanetCloudAmbientStep(uint index,PlanetLocalRay ray,float distance)
{
    PlanetData planet=Planets[index].Surface;
    // This is the residual sky field only. Cloud flux keeps its original
    // height knots separately, so cloud thickness must not set this spacing.
    float heightStep=planet.Shape.x/128.0;
    if(planet.Rayleigh.w>0.0) heightStep=min(heightStep,planet.Rayleigh.w/4.0);
    float mapped=distance*ray.MetricLength;
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
    float radius=planet.Shape.x+altitude;
    float slope=abs(((planet.Shape.x+ray.Altitude)*ray.Mu+mapped)/radius);
    // Stable positive root for |mu|*s+s^2/(2*r)=heightStep. Tangent rays
    // still advance across curved height nodes instead of dividing by zero.
    float step=2.0*heightStep/(slope+sqrt(slope*slope+2.0*heightStep/radius));
    float angularStep=1.0/128.0;
    if(PlanetHasIncidentVolume(planet))
    {
        vec4 region=PlanetStoredFieldRegion(PlanetFrames[index].State.w);
        float cells=float(PlanetLightLatitude-1u);
        angularStep=min(angularStep,region.w/(4.0*cells*cells));
    }
    return min(step,planet.Shape.x*angularStep)/ray.MetricLength;
}

struct PlanetCloudFluxRay
{
    uvec2 Nodes;
    float First;
    float Last;
    vec4 FirstLow;
    vec4 FirstHigh;
    vec4 LastLow;
    vec4 LastHigh;
    mat2x3 FirstDifference;
    mat2x3 LastDifference;
};

void PlanetCloudFluxPair(uint index,vec3 radial,uvec2 nodes,
    out vec4 low,out vec4 high,out mat2x3 difference)
{
    low=PlanetCloudFluxNode(index,radial,nodes.x,true);
    vec3 down=PlanetCloudFluxSample(index,radial,nodes.x,false);
    difference[0]=down-low.rgb;
    low.rgb+=down;
    high=low;
    difference[1]=difference[0];
    if(nodes.x!=nodes.y)
    {
        high=PlanetCloudFluxNode(index,radial,nodes.y,true);
        down=PlanetCloudFluxSample(index,radial,nodes.y,false);
        difference[1]=down-high.rgb;
        high.rgb+=down;
    }
}

vec3 PlanetCloudRayDiffuse(uint index,PlanetLocalRay ray,vec3 radial,float altitude,
    float distance,float end,inout PlanetCloudFluxRay cache,out vec3 difference)
{
    difference=vec3(0.0);
    if(!PlanetHasDiffuseField(Planets[index].Surface)) return vec3(0.0);
    uvec2 nodes=PlanetCloudFluxBracket(index,altitude);
    if(any(notEqual(nodes,cache.Nodes)) || distance>=cache.Last)
    {
        cache.Nodes=nodes;
        cache.First=distance;
        cache.Last=end;
        PlanetCloudFluxPair(index,radial,nodes,cache.FirstLow,cache.FirstHigh,cache.FirstDifference);
        float radius=Planets[index].Surface.Shape.x;
        vec3 lastRadial=normalize(ray.Radial+end*ray.MetricLength/(radius+ray.Altitude)*ray.Direction);
        PlanetCloudFluxPair(index,lastRadial,nodes,cache.LastLow,cache.LastHigh,cache.LastDifference);
    }
    float along=cache.Last>cache.First ? (distance-cache.First)/(cache.Last-cache.First) : 0.0;
    vec4 low=mix(cache.FirstLow,cache.LastLow,along);
    vec4 high=mix(cache.FirstHigh,cache.LastHigh,along);
    // Keep the field's original height knots, including nearly coincident
    // gas/cloud nodes. Only angular variation is reconstructed along the ray.
    float vertical=high.w>low.w ? clamp((altitude-low.w)/(high.w-low.w),0.0,1.0) : 0.0;
    vec3 lowDifference=mix(cache.FirstDifference[0],cache.LastDifference[0],along);
    vec3 highDifference=mix(cache.FirstDifference[1],cache.LastDifference[1],along);
    difference=mix(lowDifference,highDifference,vertical)*0.159154943091895;
    return mix(low.rgb,high.rgb,vertical)*0.159154943091895;
}

vec3 PlanetCloudRayEmission(uint index,vec3 radial,vec3 gasWeight,vec4 density,
    mat4x2 boundaries,vec3 thermal,float footprint,float visibility,uint layers,
    PlanetCloudIncidentCoefficients field)
{
    vec3 emission=gasWeight*(field.Gas+field.Diffuse)+thermal;
    while(layers!=0u)
    {
        uint layer=uint(findLSB(layers));
        layers&=layers-1u;
        if(!(density[layer]>0.0)) continue;
        PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
        float feature=max(0.6*(cloud.Shape.y-cloud.Shape.x),0.002*cloud.Shape.w);
        float resolved=visibility*(1.0-smoothstep(0.125,0.5,footprint/feature));
        vec3 incident=field.Diffuse;
        if(resolved>0.0)
        {
            vec3 transport=max(vec3(0.0),cloud.Extinction.rgb-cloud.Scattering.rgb*PlanetCloudFirstMoment(cloud));
            incident=PlanetResolvedCloudDiffuse(field.Diffuse,field.HemisphericDifference,
                boundaries[layer],(0.25*feature*density[layer])*transport,0.25*feature,resolved);
        }
        emission+=density[layer]*cloud.Scattering.rgb*(field.Clouds[layer]+incident);
    }
    return emission;
}

// A water cell contains the parent plume (including its frozen mass)
// and optional cellular/cirrus ice. Bound both before marching. A
// projected straight weather chord stays inside the four atlas corners.
vec2 PlanetWaterSampleSupport(PlanetCloudLayer ice,float width,vec2 convection)
{
    float thickness=ice.Shape.y-ice.Shape.x;
    float scale=max(0.15*thickness,0.0001*ice.Shape.w);
    float w=width/thickness;
    // The cellular field is restricted to [.22,.78], its mean to
    // [.34038,.65602] expanded by w. The independent trail begins
    // above .511-w, even after accounting for regional displacement.
    float low=convection.y<0.25 ? max(0.406,0.511-w) : min(0.22,0.340-w);
    float high=max(0.78,0.657+w);
    if(convection.x<=0.60)
    {
        // Regional vertical offset plus the last turbulent octaves
        // contribute <.039. The filtered mean can extend past the head.
        float reach=max(0.477*scale/thickness,min(0.10,w));
        high=max(high,0.839+reach);
        if(width>=0.15*scale) high=max(high,0.847+min(w,0.154));
    }
    return ice.Shape.x+thickness*vec2(max(0.0,low),min(1.0,high));
}

// A long chord will often cross several weather cells. Its first projected
// cell alone can contain dozens of fine foreground samples. For signed face
// coordinate u, u(s)-u(0) = s*du/(1+s*b); solve both crossings directly.
float PlanetWaterCellReach(vec3 body,vec3 rate,float maximum)
{
    vec3 cube=PlanetCubeCoordinate(body);
    uint axis=uint(cube.z)>>1u;
    vec3 normalized=rate/body[axis];
    vec2 other=axis==0u ? vec2(-normalized.z,normalized.y)
        : axis==1u ? vec2(normalized.x,-normalized.z) : normalized.xy;
    float b=normalized[axis];
    float extent=float(PlanetWeatherSize-1u);
    vec2 speed=extent*(other-b*(2.0*cube.xy-1.0));
    vec2 f=fract((2.0*extent)*cube.xy);
    // Reserve one four-bit subtexel and room for the normalized atlas
    // address and body transform. Near a cell edge keep the original path.
    const float guard=0.070;
    if(any(lessThanEqual(min(f,1.0-f),vec2(guard)))) return 0.0;
    vec2 gap=mix(f,1.0-f,greaterThanEqual(speed,vec2(0.0)))-guard;
    vec2 outward=abs(speed)-b*gap;
    if(outward.x>0.0) maximum=min(maximum,gap.x/outward.x);
    if(outward.y>0.0) maximum=min(maximum,gap.y/outward.y);
    return maximum;
}

WorldVolumeResult PlanetCloudVolumeInterval(uint index, PlanetLocalRay ray, vec3 direction, vec2 interval,
    bool ringActive, vec2 footprintCone, bool cachedCamera, uint activeLayers)
{
    PlanetData planet = Planets[index].Surface;
    if (!(interval.y > interval.x)) return WorldVolume(vec3(0.0), 1.0);
    float footprintMeters=footprintCone.x+footprintCone.y*interval.x;
    float stepScale = interval.y - interval.x;
    bool evaluateCloud=activeLayers!=0u;
    uint families=PlanetCloudFamilies(index,activeLayers);
    for (uint layer=0u;layer<4u;++layer)
    {
        if((activeLayers&(1u<<layer))==0u) continue;
        vec2 heights=PlanetClouds[4u*index+layer].Shape.xy;
        stepScale=min(stepScale,(heights.y-heights.x)/24.0);
    }
    float nearStep=3.0*stepScale;
    // A vertically unresolved shell has smooth source variation across
    // its footprint. Keep dense extinction sampling but only six light queries.
    if (!PlanetCloudSharedGridEnabled() && evaluateCloud && !ringActive && footprintMeters>=24.0*stepScale)
    {
        float mapped=0.5*(interval.x+interval.y)*ray.MetricLength;
        vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
        float transverse=(interval.y-interval.x)*sqrt(max(0.0,1.0-pow(dot(radial,ray.Direction),2.0)));
        // Unresolved vertical structure is a small stack of relightable
        // optical layers. Tangential structure still receives extra samples.
        // Four density nodes per scattering centroid resolve the joint vertical
        // profile. Oblique columns also retain their transverse samples.
        float vertical=bitCount(activeLayers)>1 && bitCount(families&15u)==1 ? 24.0 : 4.0;
        uint columnSamples=uint(min(ceil(vertical+transverse/max(footprintMeters,24.0*stepScale)),32.0));
        bool cloudy;
        WorldVolumeResult optical = PlanetOpticalCloudInterval(index,ray,direction,interval,
            footprintCone,cachedCamera,columnSamples,activeLayers,families,false,cloudy);
        if (cloudy) return optical;
        evaluateCloud = false;
    }
    if(evaluateCloud)
    {
        for(uint layer=0u;layer<4u;++layer)
        {
            if((activeLayers&(1u<<layer))==0u) continue;
            PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
            float extinction=max(cloud.Extinction.x,max(cloud.Extinction.y,cloud.Extinction.z));
            if(cloud.State.w==1u) extinction*=2.0; // Bound of the normalized RGB absorption model.
            nearStep=min(nearStep,min(0.025*(cloud.Shape.y-cloud.Shape.x),0.35/extinction));
            // The optical step is a ceiling, not a floor on resolved geometry.
            // Eight octaves reach 64*16 cells per scale; half that period
            // keeps their cell filter at the four-sample end of the fade.
            // The pixel cone and the finite total budget still control cost.
            nearStep=min(nearStep,PlanetCloudFractalScale(index,layer)/2048.0);
        }
    }
    uint parentBits=families&15u;
    bool resolvedPlume=false;
#ifdef NPGS_PLANET_PRIMARY_MEDIUM
    if(!ringActive && bitCount(parentBits)==1)
    {
        uint parent=uint(findLSB(parentBits));
        resolvedPlume=PlanetClouds[4u*index+parent].State.w==0u
            && footprintMeters<0.125*PlanetCloudFractalScale(index,parent);
    }
#endif
    float capacity=256.0;
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
    if(PlanetSharedCloudLighting)
        capacity=MediumGrid.LayerSphere.x*(resolvedPlume && bitCount(activeLayers)>1 ? 2.0 : 1.0);
#endif
    PlanetCloudCells cells=PlanetCloudMakeCells(interval.y-interval.x,nearStep,
        vec2(footprintMeters,footprintCone.y),capacity,resolvedPlume);
    // Short, nearly unresolved slices still need enough vertical nodes
    // to see cloud base and plume top. The analytic far column uses four.
    float phase=PlanetCloudRayPhase(planet.State.z);
    if(evaluateCloud && !PlanetIndependentGiant && planet.Shape.w>0.0 && !ringActive)
    {
        cells.Count=max(min(4u,uint(capacity)),cells.Count);
        float smoothColumn=smoothstep(3.0,12.0,footprintMeters/stepScale);
        if(bitCount(parentBits)==1 && PlanetClouds[4u*index+uint(findLSB(parentBits))].State.w==0u)
        {
            // Measure the cloud height crossed per cell from squared
            // radii. A whole-ray phase shift through a thin cloud sheet
            // would otherwise reproduce the screen strata in its opacity.
            float midpoint=0.5*(interval.x+interval.y)*ray.MetricLength;
            float projection=(planet.Shape.x+ray.Altitude)*ray.Mu+midpoint;
            float span=(interval.y-interval.x)*ray.MetricLength;
            float heightStep=(abs(projection)/planet.Shape.x)*(span/float(cells.Count));
            smoothColumn=max(smoothColumn,smoothstep(0.38,1.32,heightStep/stepScale));
        }
        phase=mix(phase,0.5,smoothColumn);
    }
    uint samples=evaluateCloud ? cells.Count : 0u;
    vec2 densityCone = footprintCone;
#ifdef NPGS_PLANET_MEDIUM_PREPARE
    // The work-grid stride selects which rays to trace. The nonlinear
    // droplet surface on each resolved ray sees its native camera pixel.
    if (resolvedPlume) densityCone /= PlanetMediumSamplingWidth(planet.Shape.w > 0.0);
#endif
    PlanetWeatherChord weatherChord;
    weatherChord.Parent=-1;
    uvec2 firstCells=uvec2(0u,samples),lastCells=uvec2(samples);
    if(samples!=0u && !ringActive && bitCount(parentBits)==1)
    {
        uint parent=uint(findLSB(parentBits));
        vec3 slope=ray.MetricLength/(planet.Shape.x+ray.Altitude)*ray.Direction;
        vec4 low,high;
        vec3 firstBody=PlanetCloudBodyRadial(index,ray.Radial+interval.x*slope);
        weatherChord=PlanetMakeWeatherChord(index,parent,firstBody,
            PlanetCloudBodyRadial(index,ray.Radial+interval.y*slope),low,high);
        bool prefix=false;
        float end=interval.y;
        uint ice=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
        if(PlanetHasWaterCloudPair && resolvedPlume && planet.Shape.w>0.0
            && weatherChord.Parent<0 && ice<4u && (activeLayers&(1u<<ice))!=0u
            && PlanetWeatherQuadrants(index))
        {
            end=interval.x+PlanetWaterCellReach(firstBody,PlanetCloudBodyRadial(index,slope),
                interval.y-interval.x);
            if(end>interval.x)
            {
                // Use all four corner extrema. Retained samples continue to
                // use the hardware-filtered weather of the original long ray.
                weatherChord=PlanetMakeWeatherChord(index,parent,firstBody,firstBody,low,high);
                prefix=true;
            }
        }
        if(weatherChord.Parent>=0)
        {
            PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
            if(PlanetMayHaveGiantClouds && planet.Shape.w==0.0)
            {
                // Lift monotonically lowers the base and raises the top.
                high=PlanetGiantWeatherLayer(layer,high);
                low.z=high.z;
            }
            float top=ice<4u ? PlanetClouds[4u*index+ice].Shape.y : layer.Shape.y;
            vec2 heights=mix(vec2(layer.Shape.x),vec2(top),vec2(low.z,high.w));
            vec2 gap=vec2(0.0);
            if(ice<4u && (activeLayers&(1u<<ice))!=0u)
            {
                vec2 iceSpan=PlanetClouds[4u*index+ice].Shape.xy;
                if(PlanetHasWaterCloudPair && resolvedPlume && planet.Shape.w>0.0)
                {
                    // Clamp the corner extrema by the endpoint line and
                    // the maximum quadratic excursion along the actual ray.
                    float a=weatherChord.Start.y;
                    float b=a+weatherChord.Change.y;
                    float q=0.25*weatherChord.Quadratic.y;
                    float upper=prefix ? high.y+0.002 : min(high.y,max(a,b)-min(q,0.0))+0.000001;
                    float lower=prefix ? low.y-0.002 : max(low.y,min(a,b)-max(q,0.0))-0.000001;
                    heights=mix(vec2(layer.Shape.x),vec2(top),PlanetPlumeHeights(upper));
                    bool liquid=weatherChord.Start.x!=0.0 || weatherChord.Change.x!=0.0
                        || weatherChord.Quadratic.x!=0.0;
                    bool veil=lower<0.90 && (weatherChord.Start.w!=0.0
                        || weatherChord.Change.w!=0.0 || weatherChord.Quadratic.w!=0.0);
                    if(veil)
                    {
                        float width=densityCone.x+densityCone.y*end;
                        iceSpan=PlanetWaterSampleSupport(PlanetClouds[4u*index+ice],width,vec2(lower,upper));
                        if(!liquid) heights=iceSpan;
                        else
                        {
                            gap=vec2(heights.y,iceSpan.x);
                            heights=vec2(min(heights.x,iceSpan.x),max(heights.y,iceSpan.y));
                        }
                    }
                    else if(!liquid) high.x=0.0;
                }
                else heights=vec2(min(heights.x,iceSpan.x),max(heights.y,iceSpan.y));
            }
            firstCells=uvec2(samples);
            if(high.x>0.0 || layer.State.w==1u)
            {
                PlanetRingSegments support=PlanetCloudIntervals(planet,ray,heights,end);
                // Reuse the second range only when the primary shell has
                // not already used it for a far-side crossing. Empty space
                // is still integrated by the pending gas segment.
                if(PlanetHasWaterCloudPair && gap.y>gap.x && support.Count==1)
                {
                    PlanetRingSegments empty=PlanetCloudIntervals(planet,ray,gap,end);
                    if(empty.Count>0)
                    {
                        vec2 span=clamp(empty.Near,support.Near.xx,support.Near.yy);
                        if(span.x<=support.Near.x) support.Near.x=span.y;
                        else
                        {
                            support.Far=vec2(span.y,support.Near.y);
                            support.Near.y=span.x;
                            support.Count=2;
                        }
                    }
                }
                for(int side=0;side<support.Count;++side)
                {
                    vec2 segment=side==0 ? support.Near : support.Far;
                    uint first=PlanetCloudBoundaryIndex(cells,segment.x-interval.x);
                    // Keep a neighbouring cell on either side of the geometric root.
                    uvec2 range=uvec2(first>0u ? first-1u : 0u,
                        min(samples,PlanetCloudBoundaryIndex(cells,segment.y-interval.x)+2u));
                    if(side==0) firstCells=range;
                    else lastCells=range;
                }
            }
            if(prefix)
            {
                // No assumptions about the next atlas cell. Only the leading
                // run before the first possible cloud or texel edge is empty.
                uint first=PlanetCloudBoundaryIndex(cells,end-interval.x);
                firstCells=uvec2(min(firstCells.x,first>0u ? first-1u : 0u),samples);
                lastCells=uvec2(samples);
                weatherChord.Parent=-1;
            }
        }
    }
    WorldVolumeResult result = WorldVolume(vec3(0.0), 1.0);
    bool phaseReady = false;
    vec3 tailSource=vec3(0.0);
    bool tailReady=false;
    float ambientStart=interval.x,ambientEnd=interval.x;
    PlanetCloudAmbient firstAmbient,lastAmbient;
    PlanetCloudFluxRay fluxCache;
    fluxCache.Nodes=uvec2(0xffffffffu);
    fluxCache.Last=interval.x;
    float clearStart = interval.x;
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
    bool reuseGas=PlanetSharedCloudLighting && (PlanetCachedGasOnly || (cachedCamera && planet.Shape.w==0.0));
    PlanetViewGasRay gasRay;
    bool gasRayValid=false;
    if(reuseGas) gasRayValid=PlanetPrepareViewGasRay(index,ray,direction,gasRay);
#endif
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
    PlanetCloudIncidentCoefficients field;
    float lightEnd=-1.0;
    uint candidates=0u;
    float span=0.0;
    PlanetCloudGridRay gridCache;
    gridCache.Last=-1.0;
    float originDistance=0.0;
    if(PlanetSharedCloudLighting && PlanetHasWaterCloudPair)
    {
        span=PlanetCloudIncidentCoefficientStep(index,activeLayers,ray,interval,candidates);
    }
    else if(PlanetSharedCloudLighting)
    {
        PlanetLocalRay camera=PlanetCameraRay(index,direction);
        originDistance=dot((ray.OriginHigh-camera.OriginHigh)+(ray.OriginLow-camera.OriginLow),direction);
    }
#endif
    float previousEnd=interval.y;
    for (uint sampleIndex = firstCells.x; sampleIndex <= samples; ++sampleIndex)
    {
        bool firstCell=sampleIndex==firstCells.x;
        if(sampleIndex>=firstCells.y && sampleIndex<lastCells.x)
        {
            sampleIndex=lastCells.x;
            firstCell=true;
        }
        if(sampleIndex>=lastCells.y) sampleIndex=samples;
        bool tail = sampleIndex == samples;
        // Only consecutive cells share a face. Evaluate a fresh left face
        // after a skipped weather gap and keep the clipped endpoint exact.
        float cellStart=tail ? interval.y : previousEnd;
        if(firstCell && !tail) cellStart=interval.x+PlanetCloudCellBoundary(cells,sampleIndex);
        float cellEnd=tail ? interval.y : interval.x+PlanetCloudCellBoundary(cells,sampleIndex+1u);
        previousEnd=cellEnd;
        float step=cellEnd-cellStart;
        float altitude = 0.0;
        vec3 radial = vec3(0.0);
        mat4x2 boundaries=mat4x2(0.0);
        vec4 cloudDensity = vec4(0.0);
        bool cloudy = false;
        float distance=mix(cellStart,cellEnd,phase);
        if (!tail)
        {
            // Shift evaluation inside every cell, not its integration bounds.
            // The first and last finite segments keep their complete extinction.
            float mapped = distance * ray.MetricLength;
            altitude = PlanetAltitude(planet.Shape.x, ray.Altitude, ray.Mu, mapped);
            radial = normalize(ray.Radial + mapped / (planet.Shape.x + ray.Altitude) * ray.Direction);
            // A long view cell does not widen the transverse pixel cone.
            // Removing turbulent bands before finding the droplet surface
            // changes the plume's location and can even create false opacity.
            float angularFootprint=densityCone.x+densityCone.y*distance;
            float sampleFootprint=resolvedPlume ? angularFootprint : max(angularFootprint,0.5*step);
            vec4 weather=vec4(0.0);
            if(weatherChord.Parent>=0)
                weather=PlanetChordWeather(weatherChord,(distance-interval.x)/(interval.y-interval.x));
            // The existing diffuse visibility is exactly zero at and below
            // this point. Any pending clear segment can only attenuate it.
            // Keep sampling extinction for every finite cell of the tail.
            bool shadeBoundary=any(greaterThan(result.Transmission,vec3(0.0001)));
            vec4 unused;
            cloudDensity=PlanetCloudFamilyDensities(index,radial,altitude,sampleFootprint,
                activeLayers,families,false,false,weatherChord.Parent,weather,boundaries,
                false,unused,false,shadeBoundary);
            cloudy = any(greaterThan(cloudDensity,vec4(0.0))) || ringActive;
        }
        if (!cloudy && !tail) continue;
        if (cellStart>clearStart)
        {
            WorldVolumeResult clear=WorldVolume(vec3(0.0),1.0);
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
            bool transported=reuseGas && gasRayValid && PlanetViewGasPortion(index,gasRay,ray.MetricLength,
                vec2(clearStart,cellStart),clear.Radiance,clear.Transmission);
            if(!transported)
#endif
                clear=PlanetAtmospherePath(index,ray,direction,
                    PlanetPathInterval(vec2(clearStart,0.0),vec2(cellStart,0.0)),cachedCamera);
            result.Radiance+=result.Transmission*clear.Radiance;
            result.Transmission*=clear.Transmission;
            if(all(equal(result.Transmission,vec3(0.0)))) break;
        }
        if (tail) break;
        clearStart=cellEnd;
        if (!PlanetCloudSharedGridEnabled() && !phaseReady)
        {
            PlanetPrepareCloudRay(index,ray,-direction,interval);
            phaseReady=true;
        }
        vec3 density = PlanetDensity(planet, altitude);
        vec3 extinction = PlanetOpticalDepth(planet, density);
        vec3 isotropicWeight=vec3(0.0);
        vec3 thermal=vec3(0.0);
#ifdef NPGS_PLANET_MEDIUM_PREPARE
        float cloudScattering=0.0;
#endif
        for(uint remaining=activeLayers;remaining!=0u;remaining&=remaining-1u)
        {
            uint layer=uint(findLSB(remaining));
            float amount = cloudDensity[layer];
            if(amount>0.0)
            {
                PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
                extinction+=amount*cloud.Extinction.rgb;
                thermal+=amount*PlanetCloudThermalSource(index,cloud,altitude);
#ifdef NPGS_PLANET_MEDIUM_PREPARE
                cloudScattering+=amount*cloud.Scattering.y;
#endif
            }
        }
        if (ringActive)
        {
            float ringExtinction = planet.RingShape.w / (2.0 * planet.RingShape.z);
            extinction += vec3(ringExtinction);
            isotropicWeight=ringExtinction*planet.RingOptics.rgb;
        }
        vec3 emission;
        if(tailReady && all(lessThan(result.Transmission,vec3(1e-5))))
        {
            // Opaque-tail closure: reuse the last scattering source function,
            // not opacity. RGB transmission and local thermal emission still
            // traverse the complete finite chord, including bright backlights.
            // This is a visual approximation, not a bound on arbitrary changes
            // in the unseen light field. It is reset for each layer interval.
            emission=extinction*tailSource+thermal;
        }
        else
        {
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
            if(PlanetSharedCloudLighting && PlanetHasWaterCloudPair)
            {
                float width=max(footprintCone.x+footprintCone.y*distance,0.5*step);
                float visibility=smoothstep(0.0001,0.01,max(result.Transmission.x,max(result.Transmission.y,result.Transmission.z)));
                if(distance>=lightEnd)
                {
                    if(!phaseReady)
                    {
                        PlanetPrepareCloudRay(index,ray,-direction,interval);
                        phaseReady=true;
                    }
                    // Keep the original maximum receiver-to-lighting displacement.
                    // On a uniform sequence of cells with constant extinction, the
                    // weighted mean of the sample positions is the exponential
                    // centroid of the covered interval minus that of one cell.
                    float reach=max(span,width);
                    float available=interval.y-distance;
                    float advance=0.0;
                    // Preserve every first occupied face and restart after a weather gap.
                    if(lightEnd>=0.0 && distance-lightEnd<=step && available>reach && 2.0*span>step)
                    {
                        float rate=max(extinction.x,max(extinction.y,extinction.z));
                        vec2 lengthPair=vec2(step,min(2.0*span,available+step));
                        vec2 center;
                        for(int i=0;i<2;++i)
                        {
                            float t=rate*lengthPair[i];
                            float transmission=exp(-t);
                            center[i]=t<0.2 ? 0.5-t*(1.0/12.0-t*t/720.0)
                                : 1.0/t-transmission/(1.0-transmission);
                        }
                        advance=max(0.0,lengthPair.y*center.y-lengthPair.x*center.x);
                    }
                    float at=distance+advance;
                    float lightWidth=max(footprintCone.x+footprintCone.y*at,0.5*step);
                    field=PlanetCloudIncidentCoefficientsAt(index,activeLayers,ray,-direction,at,lightWidth,visibility,candidates);
                    lightEnd=at+reach;
                }
                emission=PlanetCloudRayEmission(index,radial,planet.Rayleigh.rgb*density.x,cloudDensity,
                    boundaries,thermal,width,visibility,activeLayers,field);
            }
            else if(PlanetSharedCloudLighting)
            {
                if(!PlanetCloudGridEmission(index,direction,originDistance+distance,radial,altitude,
                    planet.Rayleigh.rgb*density.x,cloudDensity,boundaries,thermal,
                    max(footprintCone.x+footprintCone.y*distance,0.5*step),
                    smoothstep(0.0001,0.01,max(result.Transmission.x,max(result.Transmission.y,result.Transmission.z))),
                    activeLayers,gridCache,emission))
                    discard; // The existing full-resolution fallback owns this pixel.
            }
            else
#endif
            {
            if(distance>=ambientEnd)
            {
                // Empty gaps can skip many light cells. Restart at the actual
                // next occupied sample; never illuminate the skipped cells.
                ambientStart=distance;
                ambientEnd=min(interval.y,distance+PlanetCloudAmbientStep(index,ray,distance));
                firstAmbient=PlanetCloudAmbientAt(index,ray,-direction,ambientStart,activeLayers);
                lastAmbient=PlanetCloudAmbientAt(index,ray,-direction,ambientEnd,activeLayers);
            }
            float ambientFraction=ambientEnd>ambientStart ? (distance-ambientStart)/(ambientEnd-ambientStart) : 0.0;
            PlanetCloudAmbient ambient=PlanetMixCloudAmbient(firstAmbient,lastAmbient,ambientFraction);
            vec3 difference;
            vec3 diffuse=PlanetCloudRayDiffuse(index,ray,radial,altitude,distance,ambientEnd,fluxCache,difference);
            emission=PlanetCloudEmissionAmbient(index,radial,altitude,-direction,
                planet.Rayleigh.rgb*density.x,cloudDensity,isotropicWeight,ambient,diffuse,difference,boundaries,
                max(footprintCone.x+footprintCone.y*distance,0.5*step),
                smoothstep(0.0001,0.01,max(result.Transmission.x,max(result.Transmission.y,result.Transmission.z))));
            }
            for(uint channel=0u;channel<3u;++channel)
                tailSource[channel]=extinction[channel]>0.0
                    ? max(0.0,emission[channel]-thermal[channel])/extinction[channel] : 0.0;
            tailReady=true;
        }
        vec3 optical = extinction * step;
        vec3 transmission = exp(-optical);
        vec3 integral;
        for (int channel = 0; channel < 3; ++channel)
            integral[channel] = optical[channel] < 0.001
                ? step * (1.0 - optical[channel] * (0.5 - optical[channel] / 6.0))
                : (1.0 - transmission[channel]) / extinction[channel];
#ifdef NPGS_PLANET_MEDIUM_PREPARE
        PlanetCloudMoment+=(result.Transmission.y*integral.y*cloudScattering)*vec3(altitude,1.0,distance);
#endif
        result.Radiance += result.Transmission * integral * emission;
        result.Transmission *= transmission;
        if (all(equal(result.Transmission, vec3(0.0)))) break;
    }
    return result;
}

WorldVolumeResult PlanetCloudInterval(uint index,PlanetLocalRay ray,vec3 direction,vec2 interval,
    bool ringActive,vec2 footprintCone,bool cachedCamera,uint activeLayers)
{
    WorldVolumeResult surface;
    float weight=0.0;
    if(PlanetMayHaveGiantClouds && activeLayers!=0u && !ringActive
        && !PlanetCloudSharedGridEnabled() && interval.y>interval.x)
    {
        float radius=Planets[index].Surface.Shape.x;
        vec2 heights=vec2(PlanetAltitude(radius,ray.Altitude,ray.Mu,interval.x*ray.MetricLength),
            PlanetAltitude(radius,ray.Altitude,ray.Mu,interval.y*ray.MetricLength));
        weight=PlanetPhotosphereSurface(index,ray,direction,interval,heights,footprintCone,cachedCamera,surface);
    }
    if(weight==1.0) return surface;
    WorldVolumeResult volume=PlanetCloudVolumeInterval(index,ray,direction,interval,
        ringActive,footprintCone,cachedCamera,activeLayers);
    if(weight==0.0) return volume;
    return WorldVolumeResult(mix(volume.Radiance,surface.Radiance,weight),
        mix(volume.Transmission,surface.Transmission,weight));
}

// Quality-off representation: integrate only the filtered height profiles.
// It never evaluates the 3-D shape or local shadow marches. Weather, RGB
// optics, finite clipping and the shared multi-source lighting remain active.
WorldVolumeResult PlanetCloudProfileInterval(uint index,PlanetLocalRay ray,vec3 direction,
    vec2 interval,bool ringActive,float visibility,bool cachedCamera,uint activeLayers)
{
    PlanetData planet=Planets[index].Surface;
    WorldVolumeResult result=WorldVolume(vec3(0.0),1.0);
    const uint samples=16u;
    float step=(interval.y-interval.x)/float(samples);
    if(!(step>0.0)) return result;
    bool clearOnly=false;
    uint families=PlanetCloudFamilies(index,activeLayers);
    if(!ringActive)
    {
        bool cloudy;
        result=PlanetOpticalCloudInterval(index,ray,direction,interval,vec2(0.0),
            cachedCamera,samples,activeLayers,families,true,cloudy);
        clearOnly=!cloudy;
    }
    else
    {
    PlanetPrepareCloudRay(index,ray,-direction,interval);
    for(uint cell=0u;cell<samples;++cell)
    {
        float distance=interval.x+(float(cell)+0.5)*step;
        vec3 radial,gasDensity;
        float altitude;
        vec4 cloudDensity;
        vec3 extinction=PlanetCloudOpticalCell(index,ray,distance,planet.Shape.x,activeLayers,families,true,
            radial,altitude,gasDensity,cloudDensity);
        vec3 isotropic=vec3(0.0);
        if(ringActive)
        {
            float ringExtinction=planet.RingShape.w/(2.0*planet.RingShape.z);
            extinction+=vec3(ringExtinction);
            isotropic=ringExtinction*planet.RingOptics.rgb;
        }
        vec3 emission=PlanetCloudEmission(index,radial,altitude,-direction,
            planet.Rayleigh.rgb*gasDensity.x,cloudDensity,isotropic);
        vec3 optical=step*extinction;
        vec3 transmission=exp(-optical);
        vec3 integral;
        for(uint channel=0u;channel<3u;++channel)
            integral[channel]=optical[channel]<0.001
                ? step*(1.0-optical[channel]*(0.5-optical[channel]/6.0))
                : (1.0-transmission[channel])/extinction[channel];
        result.Radiance+=result.Transmission*integral*emission;
        result.Transmission*=transmission;
    }
    }
    if((clearOnly || visibility<1.0) && !ringActive)
    {
        WorldVolumeResult clear=PlanetAtmospherePath(index,ray,direction,
            PlanetPathInterval(vec2(interval.x,0.0),vec2(interval.y,0.0)),cachedCamera);
        if(clearOnly) return clear;
        result.Radiance=mix(clear.Radiance,result.Radiance,visibility);
        result.Transmission=mix(clear.Transmission,result.Transmission,visibility);
    }
    return result;
}

// Reconstruct excludes rings at dispatch. Each active hollow cloud shell
// contributes at most two intervals. The gas contributes one more interval.
#if defined(NPGS_PLANET_MEDIUM_PREPARE) || defined(NPGS_PLANET_EARLY_FALLBACK)
const bool PlanetMediumAllowsRings=false;
const uint PlanetMediumCutCount=2u+4u*PlanetCloudGridFields;
#else
const bool PlanetMediumAllowsRings=true;
const uint PlanetMediumCutCount=24u;
#endif

WorldVolumeResult PlanetLayeredMedium(uint index, PlanetLocalRay ray, vec3 direction, vec4 gas,
    PlanetRingSegments rings, float maximumMeters, vec2 footprintCone, bool cachedCamera,
    float cloudVisibility)
{
#ifdef NPGS_PLANET_COLUMN_PREPARE
    if(!PlanetVolumeCloudsEnabled()) discard;
    WorldVolumeResult column;
    if(!PlanetPhotosphereOpaquePath(index,ray,direction,gas,maximumMeters,footprintCone,cachedCamera,column)) discard;
    return column;
#else
    PlanetData planet = Planets[index].Surface;
    float end = gas.z >= 0.0 ? gas.z / ray.MetricLength : maximumMeters;
    if(PlanetMayHaveGiantClouds && gas.w!=0.0 && planet.Shape.w==0.0)
    {
        float cap=min(gas.y,end*ray.MetricLength);
        float visible=PlanetGasVisibleEnd(planet,ray,vec2(gas.x,cap));
        if(visible<cap) end=visible/ray.MetricLength;
    }
    // Clipped shell intersections already identify their material on entry
    // and exit. Sweep them once in physical distance, including tied endpoints.
    const uint gasBit=32u,ringBit=16u;
    vec2 cuts[PlanetMediumCutCount];
    uint toggles[PlanetMediumCutCount];
    uint count=0u;
    if(gas.w!=0.0)
    {
        toggles[count]=gasBit;
        cuts[count++]=vec2(gas.x/ray.MetricLength,0.0);
        toggles[count]=gasBit;
        cuts[count++]=vec2(min(end,gas.y/ray.MetricLength),0.0);
    }
    for(int side=0;PlanetMediumAllowsRings && side<rings.Count;++side)
    {
        PlanetPathInterval path=PlanetRingIntervalAt(rings,side);
        toggles[count]=ringBit;
        cuts[count++]=PlanetPathMinimum(vec2(end,0.0),path.First);
        toggles[count]=ringBit;
        cuts[count++]=PlanetPathMinimum(vec2(end,0.0),path.Last);
    }
    uint joinedChildren=0u;
    uvec4 masks=uvec4(1u,2u,4u,8u);
    vec4 joinedTops=vec4(0.0);
#ifdef NPGS_PLANET_PRIMARY_MEDIUM
    if(!PlanetIndependentGiant && cloudVisibility>0.0 && PlanetVolumeCloudsEnabled())
    {
        // The liquid and its frozen child occupy one physical plume. Their
        // phase weights vanish outside their original, nested-height bounds.
        for(uint child=0u;child<4u;++child)
        {
            PlanetCloudLayer ice=PlanetClouds[4u*index+child];
            if(ice.State.w!=2u || ice.State.y>=4u || !(ice.Shape.z>0.0)) continue;
            uint parent=ice.State.y;
            PlanetCloudLayer liquid=PlanetClouds[4u*index+parent];
            if(liquid.State.w!=0u || !(liquid.Shape.z>0.0)
                || liquid.Shape.x>ice.Shape.x || ice.Shape.x>liquid.Shape.y || liquid.Shape.y>ice.Shape.y) continue;
            float scale=max(0.65*(ice.Shape.y-liquid.Shape.x),0.002*liquid.Shape.w);
            // Vertical detail is unresolved once the footprint at entry covers
            // both phases. Near an observer inside the cloud, retain the
            // original joined volume solver and its resolved density field.
            float thickness=max(liquid.Shape.y-liquid.Shape.x,ice.Shape.y-ice.Shape.x);
            if(footprintCone.x>=0.125*scale && footprintCone.x<thickness)
            {
                // At every point of both phases the cone is at least as
                // wide as at the outer entry, even after a numerical reanchor.
                float enter=PlanetShellInterval(planet.Shape.x,ice.Shape.y,ray.Altitude,ray.Mu).x;
                float width=footprintCone.x+footprintCone.y*(enter/ray.MetricLength);
                float iceScale=max(0.15*(ice.Shape.y-ice.Shape.x),0.0001*ice.Shape.w);
                if(width<max(thickness,0.8*max(scale,iceScale))) continue;
            }
            masks[parent]|=1u<<child;
            joinedTops[parent]=ice.Shape.y;
            joinedChildren|=1u<<child;
        }
    }
#endif
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(!(cloud.Shape.z>0.0) || cloudVisibility==0.0 || (joinedChildren&(1u<<layer))!=0u) continue;
        vec2 shell=cloud.Shape.xy;
        if(masks[layer]!=(1u<<layer)) shell.y=joinedTops[layer];
        PlanetRingSegments intervals=PlanetCloudIntervals(planet,ray,shell,end);
        for(int side=0;side<intervals.Count;++side)
        {
            vec2 span=side==0 ? intervals.Near : intervals.Far;
            toggles[count]=masks[layer];
            cuts[count++]=vec2(span.x,0.0);
            toggles[count]=masks[layer];
            cuts[count++]=vec2(span.y,0.0);
        }
    }
    for(uint i=1u;i<count;++i)
    {
        vec2 point=cuts[i];
        uint toggle=toggles[i],j=i;
        while(j>0u && PlanetSplitDifference(cuts[j-1u],point)>0.0)
        {
            cuts[j]=cuts[j-1u];
            toggles[j]=toggles[j-1u];
            --j;
        }
        cuts[j]=point;
        toggles[j]=toggle;
    }
    WorldVolumeResult result=WorldVolume(vec3(0.0),1.0);
    uint coverage=0u;
    for(uint i=1u;i<count;++i)
    {
        coverage^=toggles[i-1u];
        PlanetPathInterval path=PlanetPathInterval(cuts[i-1u],cuts[i]);
        float distance=PlanetSplitDifference(path.Last,path.First);
        if(!(distance>0.0) || coverage==0u) continue;
        uint clouds=coverage&15u;
        bool ringActive=PlanetMediumAllowsRings && (coverage&ringBit)!=0u;
        WorldVolumeResult material;
        if(clouds==0u && ringActive)
            material=PlanetRingInterval(index,ray,direction,path);
        else if(clouds==0u)
            material=PlanetAtmospherePath(index,ray,direction,path,cachedCamera);
        else
        {
            PlanetLocalRay local=PlanetAdvanceLocalRay(planet,ray,direction,path.First);
            vec2 cone=vec2(footprintCone.x+footprintCone.y*(path.First.x+path.First.y),footprintCone.y);
            vec2 interval=vec2(0.0,distance);
            if(PlanetVolumeCloudsEnabled())
            {
#ifdef NPGS_PLANET_MEDIUM_PREPARE
                vec3 accumulated=PlanetCloudMoment;
                PlanetCloudMoment=vec3(0.0);
#endif
                material=PlanetCloudInterval(index,local,direction,interval,ringActive,cone,cachedCamera,clouds);
#ifdef NPGS_PLANET_MEDIUM_PREPARE
                PlanetCloudMoment.z+=PlanetCloudMoment.y*(path.First.x+path.First.y);
                PlanetCloudMoment=accumulated+result.Transmission.y*PlanetCloudMoment;
#endif
            }
            else
                material=PlanetCloudProfileInterval(index,local,direction,interval,ringActive,cloudVisibility,cachedCamera,clouds);
        }
        result.Radiance += result.Transmission * material.Radiance;
        result.Transmission *= material.Transmission;
        if (all(equal(result.Transmission, vec3(0.0)))) break;
    }
    return result;
#endif
}
#endif

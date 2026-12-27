#ifndef NPGS_PLANET_CLOUD_MATERIAL
#define NPGS_PLANET_CLOUD_MATERIAL

#include "PlanetOpticalQuadrature.glsl"
#include "PlanetCloudSurface.glsl"
#include "PlanetCloudSampling.glsl"
#include "PlanetCloudQuality.glsl"
#ifdef NPGS_PLANET_LIGHT_GRID_CONSUMER
#include "PlanetCloudLightGrid.glsl"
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
// half-column. The expectation inside a homogeneous cell uses its exponential
// attenuation, including the optically thick entrance skin.
WorldVolumeResult PlanetOpticalSingleSpecies(uint index,PlanetLocalRay ray,vec3 direction,vec2 interval,
    vec2 cone,uint samples,uint layers,uint families,bool meanOnly,out bool cloudy)
{
    PlanetData planet=Planets[index].Surface;
    uint layer=uint(findLSB(layers));
    float step=(interval.y-interval.x)/float(samples);
    WorldVolumeResult result=WorldVolume(vec3(0.0),1.0);
    cloudy=false;
    CloudRayPhaseMask=0u;
    for(uint part=0u;part<2u;++part)
    {
        vec3 gasWeight=vec3(0.0),cloudWeight=vec3(0.0);
        float firstMoment=0.0,weight=0.0;
        for(uint cell=part*samples/2u;cell<(part+1u)*samples/2u;++cell)
        {
            float distance=interval.x+(float(cell)+0.5)*step;
            float mapped=distance*ray.MetricLength;
            float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,mapped);
            vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
            vec3 gasDensity=PlanetDensity(planet,altitude);
            float width=max(cone.x+cone.y*distance,0.5*step);
            PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
            float amount;
            if(cloud.State.w==1u || cloud.State.w==3u)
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
            cloudy=cloudy || amount>0.0;
            vec3 extinction=PlanetOpticalDepth(planet,gasDensity)+amount*cloud.Extinction.rgb;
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
            float mass=dot(scattering,vec3(1.0));
            firstMoment+=mass*float(cell)+dot(scattering,location);
            weight+=mass;
            result.Transmission*=transmission;
        }
        if(weight>0.0)
        {
            float at=interval.x+step*(firstMoment/weight);
            uint visible=any(greaterThan(cloudWeight,vec3(0.0))) ? layers : 0u;
            PlanetCloudIncidentCoefficients field=PlanetCloudIncidentCoefficientsAt(index,visible,
                ray,-direction,at,0.0,0.0);
            result.Radiance+=gasWeight*(field.Gas+field.Diffuse)+cloudWeight*(field.Clouds[layer]+field.Diffuse);
        }
    }
    return result;
}

WorldVolumeResult PlanetOpticalCloudInterval(uint index,PlanetLocalRay ray,vec3 direction,
    vec2 interval,vec2 footprintCone,bool cachedCamera,uint samples,uint activeLayers,uint families,bool meanOnly,out bool cloudy)
{
    if(bitCount(activeLayers)==1u && Planets[index].Surface.Shape.w==0.0)
        return PlanetOpticalSingleSpecies(index,ray,direction,interval,footprintCone,samples,activeLayers,families,meanOnly,cloudy);
    PlanetData planet=Planets[index].Surface;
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
    if (evaluateCloud && !ringActive && !PlanetCloudSharedGridEnabled() && footprintMeters>=24.0*stepScale)
    {
        float mapped=0.5*(interval.x+interval.y)*ray.MetricLength;
        vec3 radial=normalize(ray.Radial+mapped/(planet.Shape.x+ray.Altitude)*ray.Direction);
        float transverse=(interval.y-interval.x)*sqrt(max(0.0,1.0-pow(dot(radial,ray.Direction),2.0)));
        // Unresolved vertical structure is a small stack of relightable
        // optical layers. Tangential structure still receives extra samples.
        uint columnSamples=uint(clamp(ceil(4.0+transverse/max(footprintMeters,24.0*stepScale)),4.0,32.0));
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
    uint samples=evaluateCloud ? cells.Count : 0u;
    PlanetWeatherChord weatherChord;
    weatherChord.Parent=-1;
    uvec2 firstCells=uvec2(0u,samples),lastCells=uvec2(samples);
    if(samples!=0u && !ringActive && bitCount(parentBits)==1)
    {
        uint parent=uint(findLSB(parentBits));
        vec3 slope=ray.MetricLength/(planet.Shape.x+ray.Altitude)*ray.Direction;
        vec4 low,high;
        weatherChord=PlanetMakeWeatherChord(index,parent,
            PlanetCloudBodyRadial(index,ray.Radial+interval.x*slope),
            PlanetCloudBodyRadial(index,ray.Radial+interval.y*slope),low,high);
        if(weatherChord.Parent>=0)
        {
            PlanetCloudLayer layer=PlanetClouds[4u*index+parent];
            uint ice=bitfieldExtract(families,int(4u+3u*parent),3)-1u;
            if(planet.Shape.w==0.0)
            {
                // Lift monotonically lowers the base and raises the top.
                high=PlanetGiantWeatherLayer(layer,high);
                low.z=high.z;
            }
            float top=ice<4u ? PlanetClouds[4u*index+ice].Shape.y : layer.Shape.y;
            vec2 heights=mix(vec2(layer.Shape.x),vec2(top),vec2(low.z,high.w));
            if(ice<4u && (activeLayers&(1u<<ice))!=0u)
            {
                vec2 iceSpan=PlanetClouds[4u*index+ice].Shape.xy;
                heights=vec2(min(heights.x,iceSpan.x),max(heights.y,iceSpan.y));
            }
            firstCells=uvec2(samples);
            if(high.x>0.0 || layer.State.w==1u)
            {
                PlanetRingSegments support=PlanetCloudIntervals(planet,ray,heights,interval.y);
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
        }
    }
    vec2 densityCone = footprintCone;
#ifdef NPGS_PLANET_MEDIUM_PREPARE
    // The work-grid stride selects which rays to trace. The nonlinear
    // droplet surface on each resolved ray sees its native camera pixel.
    if (resolvedPlume) densityCone /= PlanetMediumSamplingWidth(planet.Shape.w > 0.0);
#endif
    float phase=PlanetCloudRayPhase(planet.State.z);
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
    PlanetCloudGridRay gridCache;
    gridCache.Last=-1.0;
    float originDistance=0.0;
    if(PlanetSharedCloudLighting)
    {
        PlanetLocalRay camera=PlanetCameraRay(index,direction);
        originDistance=dot((ray.OriginHigh-camera.OriginHigh)+(ray.OriginLow-camera.OriginLow),direction);
    }
#endif
    for (uint sampleIndex = firstCells.x; sampleIndex <= samples; ++sampleIndex)
    {
        if(sampleIndex>=firstCells.y && sampleIndex<lastCells.x) sampleIndex=lastCells.x;
        if(sampleIndex>=lastCells.y) sampleIndex=samples;
        bool tail = sampleIndex == samples;
        float cellStart=tail ? interval.y : interval.x+PlanetCloudCellBoundary(cells,sampleIndex);
        float cellEnd=tail ? interval.y : interval.x+PlanetCloudCellBoundary(cells,sampleIndex+1u);
        float step=cellEnd-cellStart;
        float altitude = 0.0;
        vec3 radial = vec3(0.0);
        mat4x2 boundaries=mat4x2(0.0);
        vec4 cloudDensity = vec4(0.0);
        bool cloudy = false;
        if (!tail)
        {
            // Shift evaluation inside every cell, not its integration bounds.
            // The first and last finite segments keep their complete extinction.
            float distance=mix(cellStart,cellEnd,phase);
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
            cloudDensity=PlanetCloudFamilyDensities(index,radial,altitude,sampleFootprint,
                activeLayers,families,false,false,weatherChord.Parent,weather,boundaries);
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
        }
        if (tail) break;
        clearStart=cellEnd;
        if (!phaseReady && !PlanetCloudSharedGridEnabled())
        {
            PlanetPrepareCloudRay(index,ray,-direction,interval);
            phaseReady=true;
        }
        vec3 density = PlanetDensity(planet, altitude);
        vec3 extinction = PlanetOpticalDepth(planet, density);
        vec3 isotropicWeight=vec3(0.0);
        vec3 thermal=vec3(0.0);
        for (uint layer = 0u; layer < 4u; ++layer)
        {
            float amount = cloudDensity[layer];
            if(amount>0.0)
            {
                PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
                extinction+=amount*cloud.Extinction.rgb;
                thermal+=amount*PlanetCloudThermalSource(index,cloud,altitude);
            }
        }
        if (ringActive)
        {
            float ringExtinction = planet.RingShape.w / (2.0 * planet.RingShape.z);
            extinction += vec3(ringExtinction);
            isotropicWeight=ringExtinction*planet.RingOptics.rgb;
        }
        float distance=mix(cellStart,cellEnd,phase);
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
            if(PlanetSharedCloudLighting)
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
    if(activeLayers!=0u && !ringActive && !PlanetCloudSharedGridEnabled() && interval.y>interval.x)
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
    if(gas.w!=0.0 && planet.Shape.w==0.0)
    {
        float cap=min(gas.y,end*ray.MetricLength);
        float visible=PlanetGasVisibleEnd(planet,ray,vec2(gas.x,cap));
        if(visible<cap) end=visible/ray.MetricLength;
    }
    // Clipped shell intersections already identify their material on entry
    // and exit. Sweep them once in physical distance, including tied endpoints.
    const uint gasBit=32u,ringBit=16u;
    vec2 cuts[24];
    uint toggles[24];
    uint count=0u;
    if(gas.w!=0.0)
    {
        toggles[count]=gasBit;
        cuts[count++]=vec2(gas.x/ray.MetricLength,0.0);
        toggles[count]=gasBit;
        cuts[count++]=vec2(min(end,gas.y/ray.MetricLength),0.0);
    }
    for(int side=0;side<rings.Count;++side)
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
    if(cloudVisibility>0.0 && PlanetVolumeCloudsEnabled())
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
            if(footprintCone.x>=0.125*scale) continue;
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
        bool ringActive=(coverage&ringBit)!=0u;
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
                material=PlanetCloudInterval(index,local,direction,interval,ringActive,cone,cachedCamera,clouds);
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

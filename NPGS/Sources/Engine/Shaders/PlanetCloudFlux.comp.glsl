#version 450
#pragma shader_stage(compute)
#define NPGS_PLANET_CLOUD_FLUX_WRITE
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetCloudDensity.glsl"
#include "Materials/PlanetCloudShadowQuery.glsl"
#include "Materials/PlanetWaves.glsl"
#include "Materials/PlanetGround.glsl"
#include "Materials/PlanetCloudFlux.glsl"
#include "Materials/PlanetSphericalGasField.glsl"
#include "Materials/PlanetUniformSource.h"
#include "Materials/PlanetBeamClosed.h"
#include "Materials/PlanetEmissionData.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetCloudFluxArgs { uint PlanetIndex; } FluxArgs;

// Normalize the smaller coefficient first. Both probabilities stay positive,
// and an exactly conservative material has exactly zero absorption on the GPU.
vec2 PlanetCloudProbabilities(float scattering,float absorption)
{
    if(absorption<=scattering)
    {
        float ratio=absorption/scattering;
        float albedo=1.0/(1.0+ratio);
        return vec2(albedo,ratio*albedo);
    }
    float ratio=scattering/absorption;
    float loss=1.0/(1.0+ratio);
    return vec2(ratio*loss,loss);
}

shared float Heights[64];
shared uint Ids[64];
shared vec3 ColumnGroundAlbedo;
shared float ColumnGroundHeight;
shared PlanetLayerResponse Below[64];
shared PlanetLayerResponse Above[64];
shared vec3 GasUpAtHeight[64];
shared vec3 GasDownAtHeight[64];
shared vec3 GasThroughUp[64];
shared vec3 GasThroughDown[64];
shared vec3 DepthUp[64];
shared vec3 DepthDown[64];
shared vec3 BeamUp[64];
shared vec3 BeamDown[64];
shared vec3 FloorLoss;

float PlanetAirglowCumulative(float x)
{
    x=clamp(x,-1.0,1.0);
    float square=x*x;
    return 0.5+(15.0/16.0)*x*(1.0+square*(-2.0/3.0+square/5.0));
}

vec3 PlanetAirglowCellEmission(uint index,float lo,float hi)
{
    vec3 column=vec3(0.0);
    for(uint lineIndex=0u;lineIndex<3u;++lineIndex)
    {
        PlanetAirglowLine line=PlanetEmissions[index].Airglow[lineIndex];
        if(!(line.Profile.y>0.0 && hi>line.Profile.z && lo<line.Profile.w)) continue;
        float first=(lo-line.Profile.x)/line.Profile.y;
        float last=(hi-line.Profile.x)/line.Profile.y;
        column+=line.Spectrum.rgb*(PlanetAirglowCumulative(last)-PlanetAirglowCumulative(first));
    }
    return column/(hi-lo);
}

PlanetLayerResponse PlanetEmptyCloudResponse()
{
    return PlanetLayerResponse(1.0,0.0,0.0,0.0,0.0);
}

vec3 PlanetCloudMeanTransmission(uint index,vec3 position,vec3 normal)
{
    mat3 basis=PlanetFieldBasis(normal);
    vec3 average=vec3(0.0);
    for (uint sampleIndex=0u;sampleIndex<6u;++sampleIndex)
    {
        float r=sqrt((float(sampleIndex)+0.5)/6.0);
        float phi=2.39996322973*float(sampleIndex);
        vec3 incoming=basis*vec3(r*cos(phi),r*sin(phi),sqrt(1.0-r*r));
        average+=PlanetCloudTransmission(index,position,incoming,0.0)/6.0;
    }
    return average;
}

void PlanetCloudResidualSources(uint index, vec3 radial, float altitude,
    vec3 cloudAmount, float fourthAmount, vec3 rayleigh,vec3 cloudDepthAbove,
    out vec3 upSource, out vec3 downSource)
{
    PlanetData planet = Planets[index].Surface;
    vec3 normal = PlanetSurfaceNormal(planet,radial);
    PlanetIncidentMoments moments;
    PlanetFirstMoment first;
    vec3 irradiance;
    PlanetIncidentFieldMoments(index,radial,altitude,false,true,moments,irradiance,first);
    vec3 total=moments.XX+moments.YY+moments.ZZ;
    vec3 odd=first.X*normal.x+first.Y*normal.y+first.Z*normal.z;
    upSource=0.5*rayleigh*total;
    downSource=upSource;
    // The weak field uses the same positive angular filter as explicit cloud
    // single scattering. Its hemisphere integrals need only l=0 and l=1.
    for (uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
        float amount=layer<3u ? cloudAmount[layer] : fourthAmount;
        vec3 g=PlanetCloudFirstMoment(cloud);
        vec3 asymmetry=0.375*g*odd;
        upSource+=amount*cloud.Scattering.rgb*(0.5*total-asymmetry);
        downSource+=amount*cloud.Scattering.rgb*(0.5*total+asymmetry);
    }
    // The broad remainder uses the same column's positive hemispheric average.
    // No repeated spherical shadow march is needed at every column node.
    const vec4 cosine=vec4(0.069431844203,0.330009478208,0.669990521792,0.930568155797);
    const vec4 weight=2.0*cosine*vec4(0.173927422569,0.326072577431,0.326072577431,0.173927422569);
    vec3 average=vec3(0.0);
    for(uint sampleIndex=0u;sampleIndex<4u;++sampleIndex)
        average+=weight[sampleIndex]*exp(-cloudDepthAbove/cosine[sampleIndex]);
    upSource*=average;
    downSource*=average;
}

// A direct beam is integrated from its illuminated boundary. Sampling at the
// middle would erase the entire source in an optically thick cloud skin.
void PlanetCloudBeamSources(uint index,vec3 radial,float lo,float hi,float metric,
    vec3 extinction,vec3 scattering,vec3 absorption,vec3 moment,vec4 amount,vec3 rayleigh,
    vec3 cloudDepthBelow,vec3 cloudDepthAbove,
    out vec3 sourceUp,out vec3 sourceDown)
{
    PlanetData planet=Planets[index].Surface;
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    vec3 middle=PlanetPhysicalPosition(planet,radial*(1.0+0.5*(lo+hi)/planet.Shape.x));
    sourceUp=sourceDown=vec3(0.0);
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 relative=light.PositionRadius.xyz-middle;
        bool fromTop=dot(normal,relative)>=0.0;
        float boundary=fromTop ? hi : lo;
        vec3 incoming;
        vec3 energy=PlanetAnalyticEnergy(planet,light,at,radial,boundary,incoming);
        if(!any(greaterThan(energy,vec3(0.0)))) continue;
        float mu=abs(dot(normal,incoming));
        if(!(mu>0.0)) continue;
        // The column solver must attenuate its beam with the same cell mass
        // that it scatters. Interpolated external shadow visibility at every
        // deep boundary can inject the same incident energy repeatedly.
        energy*=exp(-(fromTop ? cloudDepthAbove : cloudDepthBelow)/mu);
        vec3 fraction=0.5*rayleigh;
        float theta=atan(length(cross(normal,incoming)),-dot(normal,incoming));
        for(uint layer=0u;layer<4u;++layer)
        {
            PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
            if(amount[layer]>0.0)
                fraction+=amount[layer]*cloud.Scattering.rgb
                    *PlanetCloudHemisphereProbability(cloud,theta);
        }
        for(int channel=0;channel<3;++channel)
        {
            if(!(scattering[channel]>0.0 && energy[channel]>0.0)) continue;
            vec2 probability=PlanetCloudProbabilities(scattering[channel],absorption[channel]);
            float g=moment[channel]/scattering[channel];
            float upward=fraction[channel]/scattering[channel];
            vec4 response=PlanetBeamLayerClosedLoss((hi-lo)*metric*extinction[channel],probability.x,probability.y,g,
                mu,fromTop ? upward : 1.0-upward);
            vec2 flux=energy[channel]*mu*response.zw;
            sourceUp[channel]+=fromTop ? flux.x : flux.y;
            sourceDown[channel]+=fromTop ? flux.y : flux.x;
        }
    }
}

// Keep the diffuse-column solve coherent from top to ground. The outer
// transport reads a differently filtered straight beam. At each interface
// reclassify just that signed difference, once per analytic illuminant.
void PlanetCloudBeamPartition(uint index,vec3 radial,float altitude,
    vec3 diffuseAbove,vec3 directAbove,vec3 diffuseBelow,vec3 directBelow,
    out vec3 upward,out vec3 downward)
{
    upward=downward=vec3(0.0);
    if(all(equal(diffuseAbove,directAbove)) && all(equal(diffuseBelow,directBelow))) return;
    PlanetData planet=Planets[index].Surface;
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy=PlanetAnalyticEnergy(planet,light,at,radial,altitude,incoming);
        float mu=dot(normal,incoming);
        if(mu>0.0)
            downward+=energy*mu*(exp(-directAbove/mu)-exp(-diffuseAbove/mu));
        else if(mu<0.0)
            upward+=energy*(-mu)*(exp(directBelow/mu)-exp(diffuseBelow/mu));
    }
}

vec3 PlanetCloudGroundLight(uint index,vec3 radial,float altitude,vec3 diffuseDepth)
{
    PlanetData planet=Planets[index].Surface;
    vec3 normal=PlanetSurfaceNormal(planet,radial);
    vec3 position=planet.Shape.x*PlanetPhysicalPosition(planet,radial*(1.0+altitude/planet.Shape.x));
    PlanetIncidentMoments unused;
    vec3 irradiance;
    PlanetIncidentFieldInternal(index,radial,altitude,false,unused,irradiance);
    irradiance*=PlanetCloudMeanTransmission(index,position,normal);
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for(uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        vec3 incoming;
        vec3 energy=PlanetAnalyticEnergy(planet,light,at,radial,altitude,incoming);
        float mu=dot(normal,incoming);
        if(mu>0.0) irradiance+=energy*mu*exp(-diffuseDepth/mu);
    }
    return irradiance;
}

struct PlanetGasLeg
{
    vec3 Filter;
    vec3 Source;
    vec3 Direct;
};

// Separate attenuation of incident sky light from new gas scattering.
// When the angular field falls faster than mu=1/2 transport can explain,
// the deficit is extra loss on entry, never negative volume emission.
PlanetGasLeg PlanetGasThroughCloud(vec3 start,vec3 end,vec3 airTransmission,
    vec3 airIntegral,vec3 fullIntegral)
{
    vec3 expected=start*airTransmission;
    bvec3 loss=lessThan(end,expected);
    vec3 entryFilter=mix(vec3(1.0),end,loss)/mix(vec3(1.0),expected,loss);
    vec3 source=max(end-expected,vec3(0.0))/airIntegral;
    return PlanetGasLeg(entryFilter,source,source*fullIntegral);
}

void main()
{
    uint index=FluxArgs.PlanetIndex;
    uint lane=gl_LocalInvocationID.x;
    uint longitude=gl_WorkGroupID.x;
    uint latitude=gl_WorkGroupID.y;
    vec3 radial=PlanetParaboloidNormal(vec2(longitude%32u,latitude),
        vec2(31,32),longitude/32u);
    PlanetData planet=Planets[index].Surface;
    float top=-1e30,bottom=1e30;
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(cloud.Shape.z>0.0) { top=max(top,cloud.Shape.y); bottom=min(bottom,cloud.Shape.x); }
    }
    bool gas=PlanetHasDiffuseGas(planet);
    if(gas) { top=max(top,planet.Shape.z); bottom=min(bottom,PlanetOpaqueHeight(planet)); }
    for(uint lineIndex=0u;lineIndex<3u;++lineIndex)
        top=max(top,PlanetEmissions[index].Airglow[lineIndex].Profile.w);
    if (!(top>bottom)) return;
    if(lane==0u)
    {
        ColumnGroundHeight=bottom;
        ColumnGroundAlbedo=vec3(0.0);
        if(planet.Shape.w>0.0)
        {
            PlanetGroundSample ground=PlanetReadGround(index,radial,0.0,0.0);
            ColumnGroundHeight=planet.Ocean.x>0.0 ? max(ground.Height,planet.Terrain.z) : ground.Height;
            ColumnGroundAlbedo=PlanetHasWaterReflection(planet) ? ground.Albedo*(1.0-ground.Water) : ground.Albedo;
        }
    }
    barrier();
    bottom=ColumnGroundHeight;
    top=max(top,bottom);
    float height=top;
    if(lane==0u) height=bottom;
    else if(lane<PlanetCloudHeightNodes)
    {
        uint layer=(lane-1u)/9u,node=(lane-1u)%9u;
        PlanetCloudLayer cloud=PlanetClouds[4u*index+layer];
        if(cloud.Shape.z>0.0) height=max(bottom,mix(cloud.Shape.x,cloud.Shape.y,float(node)/8.0));
    }
    else if(lane<PlanetCloudFluxNodes && gas)
        height=max(bottom,PlanetDiffuseGasHeight(planet,lane-PlanetCloudHeightNodes));
    Heights[lane]=height;
    Ids[lane]=lane;
    barrier();
    for(uint width=2u;width<=64u;width*=2u)
        for(uint step=width/2u;step>0u;step/=2u)
        {
            uint other=lane^step;
            bool ascending=((lane&width)==0u)==((lane&step)==0u);
            bool less=Heights[lane]<Heights[other] || (Heights[lane]==Heights[other] && Ids[lane]<Ids[other]);
            float h=less==ascending ? Heights[lane] : Heights[other];
            uint id=less==ascending ? Ids[lane] : Ids[other];
            barrier();
            Heights[lane]=h;
            Ids[lane]=id;
            barrier();
        }
    float lo=Heights[lane],hi=Heights[min(lane+1u,63u)];
    float middle=0.5*(lo+hi);
    // Exact cell average of each exponential species. A high last interval
    // has little mass; its midpoint density must not erase that mass.
    vec3 scales=vec3(planet.Rayleigh.w,planet.MieScattering.w,planet.Absorption.w);
    vec3 density=PlanetDensity(planet,lo);
    for(int component=0;component<3;++component)
        if(scales[component]>0.0)
            density[component]*=PlanetSegmentIntegral(vec3((hi-lo)/scales[component])).x;
    vec3 gasExtinction=PlanetOpticalDepth(planet,density);
    vec3 scattering=gas ? vec3(0.0) : planet.Rayleigh.rgb*density.x+planet.MieScattering.rgb*density.y;
    vec3 absorption=(planet.MieExtinction.rgb-planet.MieScattering.rgb)*density.y
        +planet.Absorption.rgb*density.z;
    if(gas) absorption=gasExtinction;
    vec3 moment=gas ? vec3(0.0) : planet.MieScattering.rgb*(density.y*planet.MieExtinction.w);
    // One filtered query shares mixed-phase plume, weather and ground clipping.
    vec4 straight;
    vec4 amount=PlanetCloudDensities(index,radial,middle,planet.Shape.x/32.0,15u,true,false,true,straight);
    vec3 cloudExtinction=vec3(0.0),beamExtinction=vec3(0.0);
    for(uint layer=0u;layer<4u;++layer)
    {
        PlanetCloudLayer cloud=PlanetLocalCloudOptics(index,layer,radial);
        // The diffuse grid cannot resolve individual towers. Sampling their
        // point density aliases fine geometry into kilometre-scale lighting.
        cloudExtinction+=amount[layer]*cloud.Extinction.rgb;
        beamExtinction+=straight[layer]*cloud.Extinction.rgb;
        absorption+=amount[layer]*(cloud.Extinction.rgb-cloud.Scattering.rgb);
        scattering+=amount[layer]*cloud.Scattering.rgb;
        moment+=amount[layer]*cloud.Scattering.rgb
            *PlanetCloudFirstMoment(cloud);
    }
    // A plane-parallel column follows the physical isodensity normal.
    // For density coordinate S*x, dh/ds=|S^T*radial|; S is symmetric here.
    vec3 extinction=scattering+absorption;
    float metric=1.0/length(PlanetDensityPosition(planet,radial));
    vec3 cellDepth=(hi-lo)*metric*cloudExtinction;
    // One spherical lighting query per distinct height. The last lane
    // at a height owns its values, plus lane zero for the lower boundary.
    if(gas && (hi>lo || lane==0u || lane==63u))
        PlanetSphericalGasField(index,radial,lo,bottom,GasUpAtHeight[lane],GasDownAtHeight[lane]);
    barrier();

    PlanetGasLeg rising=PlanetGasLeg(vec3(1.0),vec3(0.0),vec3(0.0));
    PlanetGasLeg falling=rising;
    vec3 floorLight=vec3(0.0),skyLight=vec3(0.0);
    vec3 through=vec3(1.0);
    if(gas)
    {
        floorLight=GasUpAtHeight[0];
        skyLight=GasDownAtHeight[63];
        if(hi>lo)
        {
            uint next=lane+1u;
            while(next<63u && Heights[next+1u]==hi) ++next;
            vec3 air=2.0*(hi-lo)*metric*gasExtinction;
            vec3 total=air+2.0*cellDepth;
            vec3 airT=exp(-air);
            vec3 airIntegral=PlanetSegmentIntegral(air);
            vec3 fullIntegral=PlanetSegmentIntegral(total);
            through=exp(-total);
            rising=PlanetGasThroughCloud(GasUpAtHeight[lane],GasUpAtHeight[next],
                airT,airIntegral,fullIntegral);
            falling=PlanetGasThroughCloud(GasDownAtHeight[next],GasDownAtHeight[lane],
                airT,airIntegral,fullIntegral);
        }
    }
    barrier();

    // An unscattered interval carries F -> a F + b. Compose both directions
    // alongside the depth scans. The clear endpoints can now store b.
    if(gas)
    {
        GasThroughUp[lane]=through*rising.Filter;
        GasThroughDown[lane]=through*falling.Filter;
        GasUpAtHeight[lane]=rising.Direct;
        GasDownAtHeight[lane]=falling.Direct;
    }
    DepthUp[lane]=cellDepth;
    DepthDown[lane]=cellDepth;
    BeamUp[lane]=BeamDown[lane]=(hi-lo)*metric*beamExtinction;
    barrier();
    for(uint step=1u;step<64u;step*=2u)
    {
        vec3 forward=DepthUp[lane],reverse=DepthDown[lane];
        vec3 beamForward=BeamUp[lane],beamReverse=BeamDown[lane];
        vec3 a,b,c,d;
        if(gas)
        {
            a=GasThroughUp[lane];
            b=GasUpAtHeight[lane];
            c=GasThroughDown[lane];
            d=GasDownAtHeight[lane];
        }
        if(lane>=step)
        {
            forward+=DepthUp[lane-step];
            beamForward+=BeamUp[lane-step];
            if(gas)
            {
                b+=a*GasUpAtHeight[lane-step];
                a*=GasThroughUp[lane-step];
            }
        }
        if(lane+step<64u)
        {
            reverse+=DepthDown[lane+step];
            beamReverse+=BeamDown[lane+step];
            if(gas)
            {
                d+=c*GasDownAtHeight[lane+step];
                c*=GasThroughDown[lane+step];
            }
        }
        barrier();
        DepthUp[lane]=forward;
        DepthDown[lane]=reverse;
        BeamUp[lane]=beamForward;
        BeamDown[lane]=beamReverse;
        if(gas)
        {
            GasThroughUp[lane]=a;
            GasUpAtHeight[lane]=b;
            GasThroughDown[lane]=c;
            GasDownAtHeight[lane]=d;
        }
        barrier();
    }
    vec3 cloudBelow=lane>0u ? DepthUp[lane-1u] : vec3(0.0);
    vec3 cloudAbove=lane<63u ? DepthDown[lane+1u] : vec3(0.0);
    vec3 gasUp=vec3(0.0),gasDown=vec3(0.0);
    vec3 incidentUp=vec3(0.0),incidentDown=vec3(0.0);
    if(gas)
    {
        gasUp=lane>0u ? GasThroughUp[lane-1u]*floorLight+GasUpAtHeight[lane-1u] : floorLight;
        gasDown=GasThroughDown[lane]*skyLight+GasDownAtHeight[lane];
        incidentUp=gasUp*rising.Filter;
        if(lane<63u)
            incidentDown=(GasThroughDown[lane+1u]*skyLight+GasDownAtHeight[lane+1u])*falling.Filter;
    }

    vec3 upSource=vec3(0.0),downSource=vec3(0.0);
    vec3 beamUp=vec3(0.0),beamDown=vec3(0.0);
    if(hi>lo)
    {
        PlanetCloudResidualSources(index,radial,middle,amount.xyz,amount.w,
            gas ? vec3(0.0) : planet.Rayleigh.rgb*density.x,cloudAbove+0.5*cellDepth,upSource,downSource);
        PlanetCloudBeamSources(index,radial,lo,hi,metric,extinction,scattering,absorption,moment,
            amount,gas ? vec3(0.0) : planet.Rayleigh.rgb*density.x,cloudBelow,cloudAbove,beamUp,beamDown);
        vec3 thermal=vec3(0.0);
        for(uint layer=0u;layer<4u;++layer)
            if(amount[layer]>0.0)
                thermal+=amount[layer]*PlanetCloudThermalSource(index,PlanetLocalCloudOptics(index,layer,radial),middle);
        vec3 intrinsic=thermal+PlanetAirglowCellEmission(index,lo,hi);
        upSource+=6.283185307179586*intrinsic;
        downSource+=6.283185307179586*intrinsic;
    }
    // The output plane is lo, including any coincident height nodes.
    vec3 splitUp=vec3(0.0),splitDown=vec3(0.0);
    if(lane==0u || Ids[lane]<PlanetCloudFluxNodes)
        PlanetCloudBeamPartition(index,radial,lo,DepthDown[lane],BeamDown[lane],
            cloudBelow,lane>0u ? BeamUp[lane-1u] : vec3(0.0),splitUp,splitDown);
    vec3 surfaceLight=vec3(0.0);
    if(lane==0u && planet.Shape.w>0.0) surfaceLight=PlanetCloudGroundLight(index,radial,bottom,DepthDown[0])+gasDown;
    vec3 up=vec3(0.0),down=vec3(0.0);
    for(int channel=0;channel<3;++channel)
    {
        PlanetLayerResponse slab=PlanetEmptyCloudResponse();
        if(hi>lo && extinction[channel]>0.0)
        {
            vec2 probability=PlanetCloudProbabilities(scattering[channel],absorption[channel]);
            float g=scattering[channel]>0.0 ? moment[channel]/scattering[channel] : 0.0;
            float depth=(hi-lo)*metric*extinction[channel];
            vec2 sources=vec2(upSource[channel],downSource[channel])/extinction[channel];
            bool illuminated=gas && cellDepth[channel]>0.0;
            if(illuminated)
                sources+=vec2(rising.Source[channel],falling.Source[channel])/depth;
            slab=PlanetUniformLayerLoss(depth,probability.x,probability.y,g,sources.x,sources.y);
            // For the hemispheric closure mu=1/2 and the backscatter fraction
            // (1-g)/2 give R and T-exp(-2*tau), without subtracting two bright
            // through beams. Only scattered energy enters the local stack.
            if(illuminated)
            {
                vec2 feedback=PlanetBeamLayerClosedLoss(depth,
                    probability.x,probability.y,g,0.5,0.5*(1.0-g)).zw;
                slab.SourceUp+=feedback.x*incidentDown[channel]+feedback.y*incidentUp[channel]
                    -rising.Direct[channel];
                slab.SourceDown+=feedback.x*incidentUp[channel]+feedback.y*incidentDown[channel]
                    -falling.Direct[channel];
            }
            slab.SourceUp+=beamUp[channel];
            slab.SourceDown+=beamDown[channel];
        }
        else if(hi>lo)
        {
            slab.SourceUp=(hi-lo)*metric*upSource[channel];
            slab.SourceDown=(hi-lo)*metric*downSource[channel];
        }
        PlanetLayerResponse boundary=PlanetEmptyCloudResponse();
        boundary.Transmission=0.0;
        float albedo=ColumnGroundAlbedo[channel];
        boundary.AbsorptionTop=boundary.AbsorptionBottom=1.0-albedo;
        boundary.SourceUp=albedo*surfaceLight[channel];
        Below[lane]=lane==0u ? PlanetJoinLayerResponses(slab,boundary) : slab;
        Above[lane]=slab;
        barrier();
        for(uint step=1u;step<64u;step*=2u)
        {
            PlanetLayerResponse lower=Below[lane],upper=Above[lane];
            if(lane>=step) lower=PlanetJoinLayerResponses(lower,Below[lane-step]);
            if(lane+step<64u) upper=PlanetJoinLayerResponses(Above[lane+step],upper);
            barrier();
            Below[lane]=lower;
            Above[lane]=upper;
            barrier();
        }
        vec2 flux=PlanetLayerInterfaceFlux(Above[lane],lane>0u ? Below[lane-1u] : boundary);
        up[channel]=flux.x;
        down[channel]=flux.y;
        // If the inferred holes carry more than all forward scatter,
        // the newly exposed surface absorbs a fraction of that excess.
        if(lane==0u)
            FloorLoss[channel]=(1.0-albedo)*max(0.0,splitDown[channel]-flux.y-gasDown[channel]);
        barrier();
    }
    up+=gasUp-splitUp-FloorLoss;
    down+=gasDown-splitDown;
    // The smallest equal increment keeps both hemispheres nonnegative
    // while leaving net irradiance, hence each slab's absorption, intact.
    vec3 deficit=min(vec3(0.0),min(up,down));
    up-=deficit;
    down-=deficit;
    if(Ids[lane]<PlanetCloudFluxNodes)
    {
        uint columns=uint(imageSize(PlanetCloudFluxImage).x)/65u;
        uint slot=PlanetFrames[index].State.w/(PlanetLightCellStride*PlanetLightCells);
        ivec3 at=ivec3(65u*(slot%columns)+longitude,33u*(slot/columns)+latitude,Ids[lane]);
        imageStore(PlanetCloudFluxImage,at,vec4(up,lo));
        imageStore(PlanetCloudFluxImage,at+ivec3(0,0,PlanetCloudFluxNodes),vec4(down,lo));
        if(longitude==63u)
        {
            imageStore(PlanetCloudFluxImage,at+ivec3(1,0,0),vec4(up,lo));
            imageStore(PlanetCloudFluxImage,at+ivec3(1,0,PlanetCloudFluxNodes),vec4(down,lo));
        }
    }
}

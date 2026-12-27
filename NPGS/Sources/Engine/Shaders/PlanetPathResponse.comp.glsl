#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetAtmosphere.glsl"
#include "Materials/PlanetTransferModel.glsl"
#include "Materials/PlanetPathLayout.h"

layout(local_size_x=64) in;
layout(push_constant) uniform PlanetPathArgs { uint PlanetIndex; uint ResponseSlot; } PathArgs;
layout(std430,set=0,binding=41) readonly buffer PlanetPathGeometryBuffer { vec4 PathGeometry[]; };
layout(rgba16f,set=0,binding=42) uniform writeonly image3D PathResponse;

const float PathWeights[8]=float[8](0.0506142681451881,0.111190517226687,
    0.156853322938944,0.181341891689181,0.181341891689181,0.156853322938944,
    0.111190517226687,0.0506142681451881);
shared vec3 PathLog[64];
shared vec3 PathOut[64];
shared vec3 PathIn[64];

void main()
{
    uint light=gl_WorkGroupID.x,view=gl_WorkGroupID.y,lane=gl_LocalInvocationIndex;
    PlanetData planet=PlanetTransferModel(Planets[PathArgs.PlanetIndex].Surface);
    vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
    uint header=(PathArgs.ResponseSlot*PlanetPathViews+view)*PlanetPathGeometryStride;
    uint cell=header+1u+9u*lane;
    vec4 range=PathGeometry[cell];
    float reference=3.402823466e38;
    for(int channel=0;channel<3;++channel)
        if(beta[channel]>0.0) reference=min(reference,beta[channel]);
    float solar=PlanetTransferSun(float(light%64u)/63.0);
    float cosineAzimuth=2.0*float(light/64u)/15.0-1.0;
    float tangent=sqrt(max(0.0,1.0-solar*solar))*cosineAzimuth;
    vec3 sum=vec3(0),outSum=vec3(0),inSum=vec3(0);
    for(uint sampleIndex=0u;sampleIndex<8u;++sampleIndex)
    {
        vec4 point=PathGeometry[cell+1u+sampleIndex];
        float mu=point.y*solar+point.z*tangent;
        float length=PlanetTopDistance(planet.Shape.x,planet.Shape.z,point.x,mu);
        // Smooth auxiliary gas continuation. The opaque body's shadow is
        // intersected analytically by the query, outside the angular table.
        vec2 column=PlanetScaledColumn(planet.Shape.x,point.x,mu,length,planet.Rayleigh.w);
        vec3 transmission=exp(-PlanetScaledOpticalDepth(beta,column,1.0));
        vec3 weight=PathWeights[sampleIndex]*exp(-(beta-reference)*(point.w-range.x));
        vec3 contribution=weight*transmission;
        sum+=contribution;
        outSum+=contribution*(beta*point.w);
        inSum+=contribution*(-log(max(transmission,vec3(1.1754943508222875e-38))));
    }
    vec3 logMass=vec3(-3.402823466e38),outMean=vec3(0),inMean=vec3(0);
    for(int channel=0;channel<3;++channel)
        if(sum[channel]>0.0 && range.z>0.0 && planet.Rayleigh[channel]>0.0)
        {
            logMass[channel]=log(planet.Rayleigh[channel]*range.z*sum[channel])-beta[channel]*range.x;
            outMean[channel]=outSum[channel]/sum[channel];
            inMean[channel]=inSum[channel]/sum[channel];
        }
    PathLog[lane]=logMass;
    PathOut[lane]=outMean;
    PathIn[lane]=inMean;
    barrier();
    // A positive reverse prefix sum makes every stored tail share one measure.
    // Moments are conditional expectations under that same positive measure.
    for(uint offset=1u;offset<64u;offset*=2u)
    {
        if(lane+offset<64u)
        {
            vec3 other=PathLog[lane+offset];
            vec3 scale=max(logMass,other);
            vec3 a=exp(logMass-scale),b=exp(other-scale);
            vec3 inverse=1.0/(a+b);
            outMean=(a*outMean+b*PathOut[lane+offset])*inverse;
            inMean=(a*inMean+b*PathIn[lane+offset])*inverse;
            logMass=scale+log(a+b);
        }
        barrier();
        PathLog[lane]=logMass;
        PathOut[lane]=outMean;
        PathIn[lane]=inMean;
        barrier();
    }
    // Different parallel reduction trees can reverse equal tails by one ULP.
    // Restore the exact ordering law before storage, never clamp a queried ray.
    for(uint offset=1u;offset<64u;offset*=2u)
    {
        if(lane+offset<64u) logMass=max(logMass,PathLog[lane+offset]);
        barrier();
        PathLog[lane]=logMass;
        barrier();
    }
    vec3 dark=-beta*PathGeometry[header].x-100.0;
    uint slotOffset=PathArgs.ResponseSlot*PlanetPathSlotDepth;
    ivec3 at=ivec3(light,view,slotOffset+lane);
    imageStore(PathResponse,at,vec4(max(logMass,dark),0));
    imageStore(PathResponse,at+ivec3(0,0,65),vec4(outMean,0));
    imageStore(PathResponse,at+ivec3(0,0,130),vec4(inMean,0));
    if(lane==63u)
    {
        imageStore(PathResponse,ivec3(light,view,slotOffset+64u),vec4(dark,0));
        imageStore(PathResponse,ivec3(light,view,slotOffset+129u),vec4(0));
        imageStore(PathResponse,ivec3(light,view,slotOffset+194u),vec4(0));
    }
}

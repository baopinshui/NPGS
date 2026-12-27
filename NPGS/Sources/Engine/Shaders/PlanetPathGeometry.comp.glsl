#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetAtmosphere.glsl"
#include "Materials/PlanetColumnInverse.h"
#include "Materials/PlanetTransferModel.glsl"
#include "Materials/PlanetPathLayout.h"

layout(local_size_x=64) in;
layout(push_constant) uniform PlanetPathGeometryArgs { uint PlanetIndex; uint ResponseSlot; } GeometryArgs;
layout(std430,set=0,binding=41) buffer PlanetPathGeometryBuffer { vec4 PathGeometry[]; };
const float PathNodes[8]=float[8](0.0198550717512319,0.101666761293187,
    0.237233795041836,0.408282678752175,0.591717321247825,0.762766204958164,
    0.898333238706813,0.980144928248768);

void main()
{
    uint view=gl_WorkGroupID.x,lane=gl_LocalInvocationIndex;
    PlanetData planet=PlanetTransferModel(Planets[GeometryArgs.PlanetIndex].Surface);
    float radius=planet.Shape.x,height=planet.Rayleigh.w,span=planet.Shape.z;
    float minimum=0.0,impact=radius,alongMinimum=0.0;
    vec2 anchor=vec2(1,0);
    if(view<64u)
    {
        float scale=sqrt(2.0*height/radius);
        float cosine=scale*sinh((1.0-float(view%32u)/31.0)*asinh(1.0/scale));
        alongMinimum=radius*cosine;
        impact=radius*sqrt(max(0.0,(1.0-cosine)*(1.0+cosine)));
        anchor=vec2(impact/radius,(view<32u ? -1.0 : 1.0)*cosine);
    }
    else
    {
        minimum=PlanetTransferHeight(span,height,float(view-64u)/63.0);
        impact=radius+minimum;
    }
    float minimumRadius=radius+minimum;
    float alongTop=sqrt(alongMinimum*alongMinimum+(span-minimum)*(2.0*radius+span+minimum));
    float logBase=log(PlanetOutwardLookup(minimumRadius,height,alongMinimum/minimumRadius))-minimum/height;
    float logTop=log(PlanetOutwardLookup(radius+span,height,alongTop/(radius+span)))-span/height;
    float base=exp(logBase),topRatio=exp(logTop-logBase);
    uint header=(GeometryArgs.ResponseSlot*PlanetPathViews+view)*PlanetPathGeometryStride;
    uint cell=header+1u+9u*lane;
    if(!(alongTop>alongMinimum) || !(base>0.0))
    {
        if(lane==0u) PathGeometry[header]=vec4(0,0,0,minimum);
        PathGeometry[cell]=vec4(0);
        for(uint node=0u;node<8u;++node) PathGeometry[cell+1u+node]=vec4(minimum,1,0,0);
        return;
    }
    float halfColumn=base*(1.0-topRatio);
    float total=(view>=64u ? 2.0 : 1.0)*halfColumn;
    float start=view<32u || view>=64u ? -alongTop : alongMinimum;
    float end=view<32u ? -alongMinimum : alongTop;
    if(lane==0u) PathGeometry[header]=vec4(total,start,end,impact-radius);
    float begin=total*0.5*(1.0-cos(3.141592653589793*float(lane)/64.0));
    float finish=total*0.5*(1.0-cos(3.141592653589793*float(lane+1u)/64.0));
    vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
    float reference=3.402823466e38;
    for(int channel=0;channel<3;++channel)
        if(beta[channel]>0.0) reference=min(reference,beta[channel]);
    float depth=reference*(finish-begin);
    float mass=depth*PlanetSegmentIntegral(vec3(depth)).x;
    PathGeometry[cell]=vec4(begin,finish,mass/reference,0);
    vec2 tangent=vec2(-anchor.y,anchor.x);
    for(uint node=0u;node<8u;++node)
    {
        float fraction=PathNodes[node]*mass;
        float change=fraction<0.001 ? fraction*(1.0+fraction*(0.5+fraction/3.0)) : -log(1.0-fraction);
        float column=begin+change/reference;
        bool inward=view<32u || (view>=64u && column<=halfColumn);
        float remaining=inward ? column : total-column;
        float ratio=topRatio+remaining/base;
        float logarithmicDrop=-log(ratio);
        vec2 point=PlanetInverseTail(radius,minimum,alongMinimum,height,logarithmicDrop);
        float altitude=minimum+point.y;
        float along=(inward ? -1.0 : 1.0)*(alongMinimum+point.x);
        vec2 radial=vec2(impact,along)/(radius+altitude);
        PathGeometry[cell+1u+node]=vec4(altitude,dot(radial,anchor),dot(radial,tangent),column);
    }
}

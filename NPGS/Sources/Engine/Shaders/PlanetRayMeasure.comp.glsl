#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetResponseGeometry.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetMeasureArgs { uint PlanetIndex; } Args;
layout(std430,set=0,binding=43) buffer PlanetRayMeasureBuffer { vec4 RayMeasure[]; };
shared vec3 Weights[64];
void main()
{
    uint row=gl_WorkGroupID.x, lane=gl_LocalInvocationIndex;
    vec3 physical; vec4 segment;
    PlanetLocalRay ray=PlanetResponseRay(Args.PlanetIndex,uvec2(0,row),physical,segment);
    PlanetData planet=Planets[Args.PlanetIndex].Surface;
    ray.MetricLength=2.0/(1.0+planet.Shape.y);
    PlanetMeasureGeometry geometry=PlanetMakeMeasureGeometry(planet,ray,segment);
    float begin=lane<32u ? segment.x : geometry.Closest;
    float end=lane<32u ? geometry.Closest : segment.y;
    PlanetMeasureSample pointSample;
    pointSample.Distance=begin; pointSample.Altitude=0.0; pointSample.Weight=vec3(0.0);
    vec3 mass=vec3(0.0);
    if (end>begin)
    {
        PlanetMeasureInterval interval=PlanetMakeMeasureInterval(planet,ray,segment,geometry,begin,end);
        pointSample=PlanetReadMeasureSample(planet,ray,geometry,interval,lane%32u);
        mass=interval.ColumnMass*planet.Rayleigh.rgb;
    }
    Weights[lane]=pointSample.Weight;
    barrier();
    for (uint step=16u;step>0u;step>>=1u)
    {
        if (lane%32u<step) Weights[lane]+=Weights[lane+step];
        barrier();
    }
    vec3 sum=Weights[(lane/32u)*32u], weight=vec3(0.0);
    for (int channel=0;channel<3;++channel)
        if (sum[channel]>0.0) weight[channel]=pointSample.Weight[channel]*mass[channel]/sum[channel];
    uint at=2u*(row*64u+lane);
    float entryAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,segment.x);
    float entryMu=((planet.Shape.x+ray.Altitude)*ray.Mu+segment.x)/(planet.Shape.x+entryAltitude);
    float column=PlanetFiniteColumn(planet.Shape.x,entryAltitude,entryMu,
        pointSample.Distance-segment.x,planet.Rayleigh.w);
    RayMeasure[at]=vec4(pointSample.Distance,pointSample.Altitude,column,0);
    RayMeasure[at+1u]=vec4(weight,0);
}

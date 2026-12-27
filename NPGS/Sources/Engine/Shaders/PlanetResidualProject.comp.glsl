#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetResponseGeometry.glsl"
#include "Materials/PlanetCloudFlux.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetResidualArgs { uint PlanetIndex; } Args;
layout(std430,set=0,binding=43) readonly buffer PlanetRayMeasureBuffer { vec4 RayMeasure[]; };
layout(std430,set=0,binding=44) buffer PlanetResidualBuffer { vec4 ResidualMoments[]; };
shared vec3 Samples[6*64];
shared vec3 MeasureWeights[64],MeasureMass[2];

void main()
{
    uint column=gl_WorkGroupID.x,row=gl_WorkGroupID.y,lane=gl_LocalInvocationIndex;
    vec3 physical; vec4 segment;
    PlanetLocalRay ray=PlanetResponseRay(Args.PlanetIndex,uvec2(column*8u,row),physical,segment);
    uint at=2u*(row*64u+lane);
    vec3 point=RayMeasure[at].xyz;
    vec3 weight=RayMeasure[at+1u].rgb;
    PlanetData planet=Planets[Args.PlanetIndex].Surface;
    if (planet.Shape.y<1.0)
    {
        float centerScale=0.5*(1.0+planet.Shape.y),scale=1.0/ray.MetricLength;
        vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
        weight*=scale/centerScale*exp(-(scale-centerScale)*beta*point.z);
        MeasureWeights[lane]=weight;
        if (lane%32u==0u)
        {
            PlanetMeasureGeometry geometry=PlanetMakeMeasureGeometry(planet,ray,segment);
            float first=lane==0u ? segment.x : geometry.Closest;
            float last=lane==0u ? geometry.Closest : segment.y;
            MeasureMass[lane/32u]=vec3(0.0);
            if (last>first)
            {
                PlanetMeasureInterval interval=PlanetMakeMeasureInterval(planet,ray,segment,geometry,first,last);
                MeasureMass[lane/32u]=interval.ColumnMass*planet.Rayleigh.rgb;
            }
        }
        barrier();
        for (uint step=16u;step>0u;step>>=1u)
        {
            if (lane%32u<step) MeasureWeights[lane]+=MeasureWeights[lane+step];
            barrier();
        }
        vec3 sum=MeasureWeights[(lane/32u)*32u],mass=MeasureMass[lane/32u];
        for (int channel=0;channel<3;++channel)
            if (sum[channel]>0.0) weight[channel]*=mass[channel]/sum[channel];
    }
    PlanetIncidentMoments moments=PlanetZeroIncident();
    if (any(greaterThan(weight,vec3(0))))
    {
        vec3 radial=normalize(ray.Radial+point.x/(Planets[Args.PlanetIndex].Surface.Shape.x+ray.Altitude)*ray.Direction);
        vec3 irradiance;
        PlanetIncidentFieldInternal(Args.PlanetIndex,radial,point.y,false,moments,irradiance);
        // Constant hemispheric radiance has isotropic even second moments.
        vec3 diagonal=PlanetDiffuseGasIncident(Args.PlanetIndex,radial,point.y)*4.18879020478639;
        moments.XX+=diagonal;
        moments.YY+=diagonal;
        moments.ZZ+=diagonal;
    }
    Samples[lane]=weight*moments.XX;
    Samples[64u+lane]=weight*moments.YY;
    Samples[128u+lane]=weight*moments.ZZ;
    Samples[192u+lane]=weight*moments.XY;
    Samples[256u+lane]=weight*moments.XZ;
    Samples[320u+lane]=weight*moments.YZ;
    barrier();
    for (uint step=32u;step>0u;step>>=1u)
    {
        if (lane<step)
            for (uint k=0u;k<6u;++k) Samples[k*64u+lane]+=Samples[k*64u+lane+step];
        barrier();
    }
    if (lane<6u) ResidualMoments[6u*(row*64u+column)+lane]=vec4(Samples[lane*64u],0);
}

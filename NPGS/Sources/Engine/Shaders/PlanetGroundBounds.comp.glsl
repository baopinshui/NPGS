#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetResponseGeometry.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetGroundArgs { uint PlanetIndex; } Args;
layout(std430,set=0,binding=45) buffer PlanetGroundBoundsBuffer { vec4 GroundBounds[]; };
shared vec3 Samples[128];
vec3 GroundCellNormal(PlanetData planet, PlanetLocalRay ray, vec4 segment)
{
    return normalize(ray.Radial+segment.z/(planet.Shape.x+ray.Altitude)*ray.Direction);
}

vec3 GroundSourceRange(PlanetData planet, uint at, vec3 radial, float angle)
{
    vec2 source=PlanetLightValues[at+3u].xy;
    float surface=PlanetOpaqueHeight(planet),radiusRatio=1.0+surface/planet.Shape.x;
    vec3 point=PlanetPhysicalPosition(planet,radial*radiusRatio);
    vec3 relative=PlanetLightValues[at+2u].xyz-point*source.x;
    float distance=length(relative);
    float displacement=2.0*sin(0.5*angle)*source.x*radiusRatio;
    float nearest=distance-displacement;
    if (!(nearest>source.y)) return vec3(3.402823466e38);
    float farthest=distance+displacement;
    float incomingAngle=asin(min(1.0,displacement/distance))+asin(source.y/nearest);
    vec3 incoming=relative/distance;
    vec3 mapped=PlanetDensityPosition(planet,incoming);
    float metric=length(mapped), stretch=max(1.0,1.0/planet.Shape.y);
    // Normalization of the ellipsoid's linear map amplifies angular distances by at most its condition number.
    float densitySpread=2.0*sin(0.5*min(3.141592653589793,angle+stretch*incomingAngle));
    float normalSpread=2.0*sin(0.5*min(3.141592653589793,stretch*angle+incomingAngle));
    float metricSpread=stretch*2.0*sin(0.5*min(3.141592653589793,incomingAngle));
    float minimumMetric=max(1.0,metric-metricSpread),maximumMetric=min(stretch,metric+metricSpread);
    float centerMu=dot(radial,mapped/metric);
    float lowerMu=max(-1.0,centerMu-densitySpread),upperMu=min(1.0,centerMu+densitySpread);
    float centerCosine=dot(PlanetSurfaceNormal(planet,radial),incoming);
    float lowerCosine=max(0.0,centerCosine-normalSpread),upperCosine=min(1.0,centerCosine+normalSpread);
    vec3 maximum=upperMu>0.0 && upperCosine>0.0
        ? upperCosine*PlanetTransmittanceToSpace(planet,surface,upperMu,maximumMetric)/(nearest*nearest) : vec3(0.0);
    vec3 minimum=lowerMu>0.0 && lowerCosine>0.0
        ? lowerCosine*PlanetTransmittanceToSpace(planet,surface,lowerMu,minimumMetric)/(farthest*farthest) : vec3(0.0);
    return PlanetLightValues[at+1u].rgb*(maximum-minimum);
}

void main()
{
    // Terrain illumination is evaluated at its actual hit; it never consumes
    // the zero-height cached-ground interpolation bound.
    if(Planets[Args.PlanetIndex].Surface.Terrain.x>0.0) return;
    uint column=gl_WorkGroupID.x,row=gl_WorkGroupID.y,lane=gl_LocalInvocationIndex;
    uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
    vec3 physical; vec4 segment;
    PlanetLocalRay ray=PlanetResponseRay(Args.PlanetIndex,uvec2(column*8u,row),physical,segment);
    if (!(Planets[Args.PlanetIndex].Surface.Shape.w>0.0 && ray.Altitude>=PlanetOpaqueHeight(Planets[Args.PlanetIndex].Surface)))
    {
        if (lane==0u) GroundBounds[(slot*64u+row)*64u+column]=vec4(0.0);
        return;
    }
    PlanetData planet=Planets[Args.PlanetIndex].Surface;
    vec3 first=PlanetSkyGroundRadial(planet,ray,uvec2(column*8u,row),segment.z);
    vec3 unusedDirection; vec4 nextSegment;
    PlanetLocalRay nextRay=PlanetResponseRay(Args.PlanetIndex,uvec2(column*8u,min(row+1u,63u)),unusedDirection,nextSegment);
    vec3 last=PlanetSkyGroundRadial(planet,nextRay,uvec2(column*8u,min(row+1u,63u)),nextSegment.z);
    vec3 middle=normalize(first+last);
    float halfAzimuth=3.141592653589793/64.0;
    vec3 axis=ray.Radial;
    vec3 radial=middle*cos(halfAzimuth)+cross(axis,middle)*sin(halfAzimuth)
        +axis*dot(axis,middle)*(1.0-cos(halfAzimuth));
    float halfPolar=0.5*atan(length(cross(first,last)),dot(first,last));
    float transverse=max(length(cross(axis,first)),length(cross(axis,last)));
    float angle=halfPolar+halfAzimuth*transverse;
    uint base=PlanetAnalyticBase(Args.PlanetIndex), count=floatBitsToUint(PlanetLightValues[base].x);
    vec3 range=vec3(0.0);
    for (uint source=lane;source<count;source+=64u)
        range+=GroundSourceRange(planet,base+1u+4u*source,radial,angle);
    vec3 residualMaximum=vec3(0.0);
    uint field=PlanetFrames[Args.PlanetIndex].State.w;
    uint groundCells=PlanetLightLongitude*PlanetLightLatitude;
    uint charts=planet.Shape.z>0.0 && PlanetStoredFieldRegion(field).w<3.14159265359 ? 2u : 1u;
    for (uint sampleIndex=lane;sampleIndex<charts*groundCells;sampleIndex+=64u)
    {
        uint cell=(sampleIndex/groundCells)*PlanetLightChartCells+sampleIndex%groundCells;
        residualMaximum=max(residualMaximum,PlanetLightValues[field+PlanetLightCellStride*cell+6u].rgb
            +PlanetLightValues[field+PlanetLightCellStride*cell+PlanetIncidentFields+6u].rgb);
    }
    Samples[lane]=range;
    Samples[64u+lane]=residualMaximum;
    barrier();
    for (uint step=32u;step>0u;step>>=1u)
    {
        if (lane<step)
        {
            Samples[lane]+=Samples[lane+step];
            Samples[64u+lane]=max(Samples[64u+lane],Samples[64u+lane+step]);
        }
        barrier();
    }
    if (lane==0u)
    {
        uint slot=field/(PlanetLightCellStride * PlanetLightCells);
        GroundBounds[(slot*64u+row)*64u+column]=vec4(Samples[0]+Samples[64u],1.0);
    }

}

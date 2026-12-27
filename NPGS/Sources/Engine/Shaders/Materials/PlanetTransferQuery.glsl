#ifndef NPGS_PLANET_TRANSFER_QUERY
#define NPGS_PLANET_TRANSFER_QUERY
#include "PlanetTransferModel.glsl"
layout(set=0,binding=40) uniform sampler3D ResponseTexture;

vec3 PlanetTransferCoefficients(uint slot,uint field,float height,float view,float sun,float azimuth)
{
    uint azimuthCell=min(uint(azimuth),PlanetTransferAzimuths-2u);
    float fraction=azimuth-float(azimuthCell);
    vec3 size=vec3(PlanetTransferSuns*PlanetTransferAzimuths,PlanetTransferViews,
        3u*PlanetTransferHeights*PlanetTransferSlots);
    vec3 position=vec3(float(azimuthCell*PlanetTransferSuns)+sun,view,
        float(PlanetTransferHeights*(slot+PlanetTransferSlots*field))+height)+0.5;
    vec3 first=textureLod(ResponseTexture,position/size,0.0).rgb;
    position.x+=float(PlanetTransferSuns);
    return mix(first,textureLod(ResponseTexture,position/size,0.0).rgb,fraction);
}

// All vectors are in density coordinates, except metric ratios explicitly
// supplied by the caller. No observer/camera state enters the response query.
vec3 PlanetTransferBoundary(uint slot,PlanetData model,vec3 radial,float altitude,
    vec3 direction,vec3 incoming,float outgoingRatio,float incomingRatio)
{
    float mu=dot(radial,direction);
    vec2 angle=vec2(mu,length(cross(radial,direction)));
    float radius=model.Shape.x+altitude;
    float horizon=-sqrt(max(0.0,altitude*(2.0*model.Shape.x+altitude)))/radius;
    bool ground=mu<horizon;
    float v=PlanetTransferViewCoordinate(model.Shape.x,model.Shape.z,altitude,angle,ground);
    float view=(ground ? 0.0 : float(PlanetTransferViews/2u))
        +clamp(v,0.0,1.0)*float(PlanetTransferViews/2u-1u);
    float height=clamp(PlanetTransferHeightCoordinate(model.Shape.z,model.Rayleigh.w,altitude),0.0,1.0)
        *float(PlanetTransferHeights-1u);
    vec4 segment=PlanetClipSegment(model.Shape.x,model.Shape.z,altitude,mu,1e30,ground);
    float closest=clamp(-radius*mu,0.0,segment.y);
    vec3 anchor=normalize(radial+closest/radius*direction);
    float solar=clamp(dot(anchor,incoming),-1.0,1.0);
    float sun=PlanetTransferSunCoordinate(solar)*float(PlanetTransferSuns-1u);
    vec3 viewTangent=direction-dot(anchor,direction)*anchor;
    vec3 sunTangent=incoming-solar*anchor;
    float denominator=length(viewTangent)*length(sunTangent);
    float cosine=denominator>0.0 ? clamp(dot(viewTangent,sunTangent)/denominator,-1.0,1.0) : 0.0;
    float azimuth=0.5*(1.0+cosine)*float(PlanetTransferAzimuths-1u);
    vec3 meanRoot=PlanetTransferCoefficients(slot,0u,height,view,sun,azimuth);
    vec3 correction=vec3(0.0);
    if(outgoingRatio!=1.0)
        correction-=(outgoingRatio-1.0)*PlanetTransferCoefficients(slot,1u,height,view,sun,azimuth);
    if(incomingRatio!=1.0)
        correction-=(incomingRatio-1.0)*PlanetTransferCoefficients(slot,2u,height,view,sun,azimuth);
    float column=PlanetFiniteColumn(model.Shape.x,altitude,mu,segment.y,model.Rayleigh.w);
    vec3 beta=model.Rayleigh.rgb+model.MieExtinction.rgb+model.Absorption.rgb;
    vec3 mass=column*model.Rayleigh.rgb*PlanetSegmentIntegral(beta*column);
    return outgoingRatio*mass*meanRoot*meanRoot*exp(correction);
}
#endif

#ifndef NPGS_PLANET_PATH_QUERY
#define NPGS_PLANET_PATH_QUERY
#include "PlanetTransferGeometry.h"
#include "PlanetPathLayout.h"
// Only the transport profile crosses function boundaries. Terrain, waves,
// climate and frame state are not arguments of the cumulative gas operator.
struct PlanetPathMedium
{
    float Radius;
    float Span;
    float Scale;
    vec3 Extinction;
};

PlanetPathMedium PlanetMakePathMedium(PlanetData planet)
{
    float lower=PlanetOpaqueHeight(planet);
    vec3 density=PlanetDensity(planet,lower);
    vec3 beta=(planet.Rayleigh.rgb*density.x+planet.MieExtinction.rgb*density.y
        +planet.Absorption.rgb*density.z)*0.5*(1.0+planet.Shape.y);
    return PlanetPathMedium(planet.Shape.x+lower,planet.Shape.z-lower,planet.Rayleigh.w,beta);
}

layout(set=0,binding=40) uniform sampler3D PathResponseTexture;
layout(std430,set=0,binding=41) readonly buffer PlanetPathGeometryBuffer { vec4 PathGeometry[]; };

vec3 PlanetPathLogMix(vec3 first,vec3 last,float fraction)
{
    vec3 scale=max(first,last);
    return scale+log((1.0-fraction)*exp(first-scale)+fraction*exp(last-scale));
}

struct PlanetPathSample
{
    vec3 Logarithm;
    vec3 Outgoing;
    vec3 Incoming;
};

PlanetPathSample PlanetPathReadAt(ivec3 at,bool metrics)
{
    PlanetPathSample samplePoint;
    samplePoint.Logarithm=texelFetch(PathResponseTexture,at,0).rgb;
    samplePoint.Outgoing=samplePoint.Incoming=vec3(0);
    if(metrics)
    {
        samplePoint.Outgoing=texelFetch(PathResponseTexture,at+ivec3(0,0,65),0).rgb;
        samplePoint.Incoming=texelFetch(PathResponseTexture,at+ivec3(0,0,130),0).rgb;
    }
    return samplePoint;
}

PlanetPathSample PlanetPathMix(PlanetPathSample first,PlanetPathSample last,float fraction)
{
    vec3 scale=max(first.Logarithm,last.Logarithm);
    vec3 a=(1.0-fraction)*exp(first.Logarithm-scale);
    vec3 b=fraction*exp(last.Logarithm-scale);
    vec3 inverse=1.0/(a+b);
    return PlanetPathSample(scale+log(a+b),
        (a*first.Outgoing+b*last.Outgoing)*inverse,
        (a*first.Incoming+b*last.Incoming)*inverse);
}

PlanetPathSample PlanetPathTail(uint slot,uint view,uint node,float sun,float azimuth,bool metrics)
{
    uvec2 cell=min(uvec2(sun,azimuth),uvec2(62,14));
    vec2 fraction=vec2(sun,azimuth)-vec2(cell);
    ivec3 at=ivec3(cell.x+PlanetPathSuns*cell.y,view,slot*PlanetPathSlotDepth+node);
    PlanetPathSample first=PlanetPathMix(PlanetPathReadAt(at,metrics),
        PlanetPathReadAt(at+ivec3(1,0,0),metrics),fraction.x);
    PlanetPathSample last=PlanetPathMix(PlanetPathReadAt(at+ivec3(64,0,0),metrics),
        PlanetPathReadAt(at+ivec3(65,0,0),metrics),fraction.x);
    return PlanetPathMix(first,last,fraction.y);
}

float PlanetPathNode(uint node)
{
    return 0.5*(1.0-cos(3.141592653589793*float(node)/64.0));
}

vec3 PlanetPathOneMinusExp(vec3 depth)
{
    vec3 value=depth*(1.0-depth*(0.5-depth/6.0));
    return mix(1.0-exp(-depth),value,lessThan(abs(depth),vec3(0.001)));
}

vec3 PlanetPathCell(vec3 first,vec3 last,vec3 depth,
    float cellBegin,float cellEnd,float begin,float amount,float observer)
{
    vec3 delta=PlanetPathOneMinusExp(first-last);
    vec3 numerator=PlanetPathOneMinusExp(depth*amount);
    vec3 denominator=PlanetPathOneMinusExp(depth*(cellEnd-cellBegin));
    vec3 weight=vec3(0);
    for(int channel=0;channel<3;++channel)
        weight[channel]=depth[channel]>0.0 ? numerator[channel]/denominator[channel] : amount/(cellEnd-cellBegin);
    return exp(depth*(observer-begin+cellBegin)+first)*delta*weight;
}

float PlanetPathLineColumn(uint slot,uint view)
{
    return PathGeometry[(slot*PlanetPathViews+view)*PlanetPathGeometryStride].x;
}

vec3 PlanetPathConditionalMoment(vec3 first,vec3 last,vec3 fraction,vec3 lower,vec3 upper)
{
    vec3 mean=vec3(0);
    for(int channel=0;channel<3;++channel)
        if(fraction[channel]>0.0)
        {
            // The exact conditional expectation belongs to this physical
            // interval; nearly equal stored moments can lose it in FP32.
            mean[channel]=clamp(last[channel]+(first[channel]-last[channel])/fraction[channel],
                lower[channel],upper[channel]);
        }
    return mean;
}

vec3 PlanetPathExponentialMean(vec3 depth)
{
    vec3 series=depth*(0.5-depth/12.0);
    vec3 denominator=PlanetPathOneMinusExp(depth);
    vec3 value=vec3(0);
    for(int channel=0;channel<3;++channel)
        value[channel]=depth[channel]<0.01 ? series[channel]
            : 1.0-depth[channel]*exp(-depth[channel])/denominator[channel];
    return value;
}

vec3 PlanetPathMetricCell(PlanetPathSample first,PlanetPathSample last,vec3 depth,
    float lo,float hi,float begin,float amount,float observer,vec2 ratios,vec3 incomingBound)
{
    vec3 light=PlanetPathCell(first.Logarithm,last.Logarithm,depth,lo,hi,begin,amount,observer);
    if(any(notEqual(ratios,vec2(1))))
    {
        vec3 fraction=PlanetPathOneMinusExp(first.Logarithm-last.Logarithm);
        vec3 incident=PlanetPathConditionalMoment(first.Incoming,last.Incoming,fraction,vec3(0),incomingBound);
        vec3 outgoing=depth*(begin-observer)+PlanetPathExponentialMean(depth*amount);
        light*=exp(-(ratios.x-1.0)*outgoing-(ratios.y-1.0)*incident);
    }
    return ratios.x*light;
}

vec3 PlanetPathLineSegment(PlanetPathMedium model,uint slot,uint view,float sun,float azimuth,float begin,float amount,vec2 ratios)
{
    float total=PlanetPathLineColumn(slot,view);
    if(!(total>0.0) || !(amount>0.0)) return vec3(0);
    vec3 beta=model.Extinction;
    vec3 depth=total*beta;
    bool metrics=any(notEqual(ratios,vec2(1)));
    vec3 incomingBound=metrics ? 2.0*PlanetOutwardLookup(model.Radius,model.Scale,0.0)*beta : vec3(0);
    float end=min(1.0,begin+amount);
    uint first=min(uint(acos(clamp(1.0-2.0*begin,-1.0,1.0))*20.371832715762604),63u);
    uint last=min(uint(acos(clamp(1.0-2.0*end,-1.0,1.0))*20.371832715762604),63u);
    PlanetPathSample a=PlanetPathTail(slot,view,first,sun,azimuth,metrics);
    PlanetPathSample b=PlanetPathTail(slot,view,first+1u,sun,azimuth,metrics);
    float lo=PlanetPathNode(first),hi=PlanetPathNode(first+1u);
    if(first==last) return PlanetPathMetricCell(a,b,depth,lo,hi,begin,amount,begin,ratios,incomingBound);
    PlanetPathSample c=PlanetPathTail(slot,view,last,sun,azimuth,metrics);
    PlanetPathSample d=PlanetPathTail(slot,view,last+1u,sun,azimuth,metrics);
    float next=PlanetPathNode(last),finish=PlanetPathNode(last+1u);
    vec3 startPiece=PlanetPathMetricCell(a,b,depth,lo,hi,begin,hi-begin,begin,ratios,incomingBound);
    vec3 endPiece=PlanetPathMetricCell(c,d,depth,next,finish,next,end-next,begin,ratios,incomingBound);
    vec3 fraction=PlanetPathOneMinusExp(b.Logarithm-c.Logarithm);
    vec3 middle=ratios.x*exp(depth*begin+b.Logarithm)*fraction;
    if(metrics)
    {
        vec3 outgoing=PlanetPathConditionalMoment(b.Outgoing-depth*begin,c.Outgoing-depth*begin,
            fraction,depth*(hi-begin),depth*(next-begin));
        vec3 incoming=PlanetPathConditionalMoment(b.Incoming,c.Incoming,fraction,vec3(0),incomingBound);
        middle*=exp(-(ratios.x-1.0)*outgoing-(ratios.y-1.0)*incoming);
    }
    return startPiece+middle+endPiece;
}

// The endpoints share the same line and angular interpolation weights. Only
// their positive optical-column increment changes, including sub-ULP lengths.
vec3 PlanetPathUnoccludedSegment(PlanetPathMedium model,uint slot,vec3 radial,float altitude,vec3 direction,
    float distance,vec3 incoming,vec2 ratios)
{
    if(!(distance>0.0)) return vec3(0);
    float radius=model.Radius,r=radius+altitude,mu=dot(radial,direction);
    float sine=length(cross(radial,direction));
    float minimum=altitude-r*mu*mu/(1.0+sine);
    float along=r*mu,impact=r*sine;
    float view,baseAltitude,baseAlong;
    vec3 anchor;
    bool ground=minimum<0.0;
    bool inward=along<0.0;
    if(ground)
    {
        baseAltitude=0.0;
        baseAlong=sqrt(max(0.0,-minimum*(2.0*radius+minimum)));
        float scale=sqrt(2.0*model.Scale/radius);
        view=(1.0-asinh(baseAlong/(radius*scale))/asinh(1.0/scale))*31.0+(inward ? 0.0 : 32.0);
        float at=inward ? -baseAlong : baseAlong;
        anchor=normalize(radial+(at-along)/r*direction);
    }
    else
    {
        baseAltitude=minimum;baseAlong=0.0;
        view=64.0+63.0*PlanetTransferHeightCoordinate(model.Span,model.Scale,minimum);
        anchor=normalize(radial-mu*direction);
    }
    float topAlong=sqrt(baseAlong*baseAlong+(model.Span-baseAltitude)*(2.0*radius+model.Span+baseAltitude));
    float base=PlanetOutwardLookup(radius+baseAltitude,model.Scale,baseAlong/(radius+baseAltitude))
        *exp(-baseAltitude/model.Scale);
    float top=PlanetOutwardLookup(radius+model.Span,model.Scale,topAlong/(radius+model.Span))
        *exp(-model.Span/model.Scale);
    float total=(ground ? 1.0 : 2.0)*(base-top);
    if(!(total>0.0)) return vec3(0);
    float local=PlanetOutwardLookup(r,model.Scale,abs(mu))*exp(-altitude/model.Scale);
    float prefix=inward ? local-top : total-(local-top);
    float begin=clamp(prefix/total,0.0,1.0);
    float amount=PlanetFiniteColumn(radius,altitude,mu,distance,model.Scale)/total;
    float solar=clamp(dot(anchor,incoming),-1.0,1.0);
    vec3 tangent=direction-dot(anchor,direction)*anchor;
    float denominator=length(tangent)*sqrt(max(0.0,1.0-solar*solar));
    float cosine=denominator>0.0 ? clamp(dot(tangent,incoming)/denominator,-1.0,1.0) : 0.0;
    float sun=PlanetTransferSunCoordinate(solar)*63.0,azimuth=7.5*(1.0+cosine);
    view=clamp(view,ground ? (inward ? 0.0 : 32.0) : 64.0,ground ? (inward ? 31.0 : 63.0) : 127.0);
    uint first=uint(view),last=min(first+1u,ground ? (inward ? 31u : 63u) : 127u);
    float fraction=view-float(first);
    vec3 result=vec3(0);
    for(uint corner=0u;corner<2u;++corner)
    {
        float weight=corner==0u ? 1.0-fraction : fraction;
        if(weight>0.0)
            result+=weight*PlanetPathLineSegment(model,slot,corner==0u ? first : last,
                sun,azimuth,begin,amount,ratios);
    }
    return result;
}

// The intersection of the back half-space and the shadow cylinder is a
// single interval. Its complement contains at most two illuminated pieces.
vec2 PlanetPathShadow(PlanetPathMedium model,vec3 radial,float altitude,vec3 direction,float distance,vec3 incoming)
{
    float ratio=1.0+altitude/model.Radius;
    vec3 origin=ratio*radial;
    vec3 transverse=cross(origin,incoming),slope=cross(direction,incoming);
    float a=dot(slope,slope),b=dot(transverse,slope);
    float z=dot(origin,incoming),dz=dot(direction,incoming);
    float h=altitude/model.Radius;
    float c=h*(2.0+h)-z*z;
    vec2 interval=vec2(0.0,distance/model.Radius);
    if(a>0.0)
    {
        float determinant=b*b-a*c;
        if(determinant<0.0) return vec2(0);
        float root=sqrt(determinant);
        float q=-b-(b>=0.0 ? root : -root);
        vec2 roots=vec2(q/a,q!=0.0 ? c/q : -b/a);
        interval.x=max(interval.x,min(roots.x,roots.y));
        interval.y=min(interval.y,max(roots.x,roots.y));
    }
    else if(c>=0.0) return vec2(0);
    if(dz>0.0) interval.y=min(interval.y,-z/dz);
    else if(dz<0.0) interval.x=max(interval.x,-z/dz);
    else if(z>=0.0) return vec2(0);
    return interval.y>interval.x ? interval*model.Radius : vec2(0);
}

vec3 PlanetPathSegment(PlanetPathMedium model,uint slot,vec3 radial,float altitude,vec3 direction,
    float distance,vec3 incoming,vec2 ratios)
{
    vec2 shadow=PlanetPathShadow(model,radial,altitude,direction,distance,incoming);
    bool occluded=shadow.y>shadow.x;
    uint pieces=occluded ? 2u : 1u;
    vec3 light=vec3(0);
    for(uint piece=0u;piece<pieces;++piece)
    {
        float begin=piece==0u ? 0.0 : shadow.y;
        float end=piece==0u && occluded ? shadow.x : distance;
        if(!(end>begin)) continue;
        float nextAltitude=altitude;
        vec3 nextRadial=radial,transmission=vec3(1);
        if(begin>0.0)
        {
            float mu=dot(radial,direction);
            nextAltitude=PlanetAltitude(model.Radius,altitude,mu,begin);
            nextRadial=normalize(radial+begin/(model.Radius+altitude)*direction);
            float column=PlanetFiniteColumn(model.Radius,altitude,mu,begin,model.Scale);
            transmission=exp(-ratios.x*model.Extinction*column);
        }
        light+=transmission*PlanetPathUnoccludedSegment(model,slot,nextRadial,nextAltitude,
            direction,end-begin,incoming,ratios);
    }
    return light;
}

vec3 PlanetPathSegment(PlanetPathMedium model,uint slot,vec3 radial,float altitude,vec3 direction,float distance,vec3 incoming)
{
    return PlanetPathSegment(model,slot,radial,altitude,direction,distance,incoming,vec2(1));
}
#endif

#ifndef NPGS_PLANET_TRANSPORT
#define NPGS_PLANET_TRANSPORT
#include "PlanetLighting.glsl"
#include "PlanetCloudFlux.glsl"

vec3 PlanetIncidentScattering(uint index, vec3 radial, float altitude, vec3 view)
{
    PlanetData planet = Planets[index].Surface;
    vec3 scattered = PlanetScatteredField(index, radial, altitude, view)
        +PlanetDiffuseGasIncident(index,radial,altitude);
    vec3 density = PlanetDensity(planet, altitude);
    return density.x * planet.Rayleigh.rgb * scattered;
}
vec3 PlanetGasSource(uint index, PlanetLocalRay ray, vec3 direction, float distance)
{
    PlanetData planet=Planets[index].Surface;
    float altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,distance);
    vec3 radial=normalize(ray.Radial+distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
    vec3 source=PlanetScatteredField(index,radial,altitude,-direction)
        +PlanetDiffuseGasIncident(index,radial,altitude);
    // 当前气体模型的Rayleigh源函数；非散射通道保持零。
    for (int channel=0;channel<3;++channel)
        if (!(planet.Rayleigh[channel]>0.0)) source[channel]=0.0;
    return source;
}
#include "PlanetSourceIntegral.glsl"
vec3 PlanetIntegrateGas(uint index,PlanetLocalRay ray,vec3 direction,vec4 segment)
{
    PlanetData planet=Planets[index].Surface;
    float height=planet.Rayleigh.w;
    float startAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,segment.x);
    float startMu=((planet.Shape.x+ray.Altitude)*ray.Mu+segment.x)/(planet.Shape.x+startAltitude);
    float a=-startAltitude/height;
    float b=log(PlanetGasColumnRange(planet)*ray.MetricLength);
    float endAltitude=-height*(max(a,b)+log(1.0+exp(-abs(a-b))));
    if (planet.Shape.x+endAltitude>0.0)
    {
        float end=PlanetGroundDistance(planet.Shape.x+endAltitude,startAltitude-endAltitude,startMu);
        if (end>=0.0) segment.y=min(segment.y,segment.x+end);
    }
    float closest=clamp(-(planet.Shape.x+ray.Altitude)*ray.Mu,segment.x,segment.y);
    vec3 light=vec3(0.0),depth=vec3(0.0);
    vec3 previousSource=PlanetGasSource(index,ray,direction,segment.x);
    for (int side=0;side<2;++side)
    {
        float begin=side==0?segment.x:closest;
        float end=side==0?closest:segment.y;
        if (!(end>begin)) continue;
        float previous=begin;
        for (int sampleIndex=0;sampleIndex<48;++sampleIndex)
        {
            float t=float(sampleIndex+1)/48.0;
            float f=side==0?1.0-(1.0-t)*(1.0-t):t*t;
            float next=mix(begin,end,f);
            float localAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,previous);
            float localMu=((planet.Shape.x+ray.Altitude)*ray.Mu+previous)/(planet.Shape.x+localAltitude);
            vec3 delta=PlanetGasOpticalDepth(planet,localAltitude,localMu,next-previous,ray.MetricLength);
            vec3 source=PlanetGasSource(index,ray,direction,next);
            light+=PlanetSourceIntegral(depth,delta,previousSource,source);
            depth+=delta;
            previousSource=source;
            previous=next;
        }
    }
    return light;
}
// Split each direct source at its central shadow and enclosing penumbra cones.
// The source sphere in density coordinates is enclosed by its largest semiaxis;
// cone roots only place quadrature boundaries, never discard radiance.
struct PlanetIntegrationCuts
{
    vec4 Lower;
    vec4 Upper;
};
void PlanetOrderCuts(inout float first,inout float last)
{
    float lower=min(first,last);
    last=max(first,last);
    first=lower;
}
vec2 PlanetShadowConeRoots(float radius,PlanetLocalRay ray,vec3 origin,
    float z,float dz,float k,vec4 segment)
{
    if (abs(k)>=1.0) return vec2(segment.y);
    float scale=(1.0-k)*(1.0+k);
    float a=scale-dz*dz;
    float b=scale*dot(origin,ray.Direction)-z*dz+k*dz;
    float c=scale*dot(origin,origin)-z*z+2.0*k*z-1.0;
    float determinant=b*b-a*c;
    if (determinant<0.0) return vec2(segment.y);
    float root=sqrt(determinant);
    float q=-b-(b>=0.0 ? root : -root);
    vec2 roots=a!=0.0 ? vec2(q/a,q!=0.0 ? c/q : -b/a)
        : vec2(b!=0.0 ? -0.5*c/b : segment.y/radius);
    // The algebraic cone has a sunward continuation. The actual shadow
    // begins at its sphere tangent plane z=k; discard only that continuation.
    for(int side=0;side<2;++side)
        if(z+dz*roots[side]>k) roots[side]=segment.y/radius;
    return clamp(roots*radius,vec2(segment.x),vec2(segment.y));
}
PlanetIntegrationCuts PlanetShadowIntervals(PlanetData planet,PlanetLocalRay ray,
    PlanetLight source,vec4 segment,float closest)
{
    float opaqueRadius=planet.Shape.x+PlanetOpaqueHeight(planet);
    float scale=planet.Shape.x/opaqueRadius;
    vec3 light=PlanetDensityPosition(planet,source.PositionRadius.xyz)*scale;
    float distance=length(light);
    vec3 axis=light/distance;
    vec3 origin=ray.Radial*((planet.Shape.x+ray.Altitude)/opaqueRadius);
    float z=dot(origin,axis),dz=dot(ray.Direction,axis);
    float radius=source.PositionRadius.w*scale*max(1.0,1.0/planet.Shape.y);
    vec2 umbra=PlanetShadowConeRoots(opaqueRadius,ray,origin,z,dz,(1.0-radius)/distance,segment);
    vec2 center=PlanetShadowConeRoots(opaqueRadius,ray,origin,z,dz,1.0/distance,segment);
    vec2 penumbra=PlanetShadowConeRoots(opaqueRadius,ray,origin,z,dz,(1.0+radius)/distance,segment);
    PlanetIntegrationCuts cuts=PlanetIntegrationCuts(vec4(closest,umbra,center.x),vec4(center.y,penumbra,segment.y));
    PlanetOrderCuts(cuts.Lower.x,cuts.Lower.y);
    PlanetOrderCuts(cuts.Lower.z,cuts.Lower.w);
    PlanetOrderCuts(cuts.Upper.x,cuts.Upper.y);
    PlanetOrderCuts(cuts.Upper.z,cuts.Upper.w);
    PlanetOrderCuts(cuts.Lower.x,cuts.Lower.z);
    PlanetOrderCuts(cuts.Lower.y,cuts.Lower.w);
    PlanetOrderCuts(cuts.Upper.x,cuts.Upper.z);
    PlanetOrderCuts(cuts.Upper.y,cuts.Upper.w);
    PlanetOrderCuts(cuts.Lower.y,cuts.Lower.z);
    PlanetOrderCuts(cuts.Upper.y,cuts.Upper.z);
    PlanetOrderCuts(cuts.Lower.x,cuts.Upper.x);
    PlanetOrderCuts(cuts.Lower.w,cuts.Upper.w);
    PlanetOrderCuts(cuts.Lower.y,cuts.Upper.y);
    PlanetOrderCuts(cuts.Lower.z,cuts.Upper.z);
    PlanetOrderCuts(cuts.Lower.y,cuts.Upper.x);
    PlanetOrderCuts(cuts.Lower.w,cuts.Upper.z);
    PlanetOrderCuts(cuts.Lower.z,cuts.Upper.x);
    PlanetOrderCuts(cuts.Lower.w,cuts.Upper.y);
    PlanetOrderCuts(cuts.Lower.w,cuts.Upper.x);
    return cuts;
}
float PlanetIntegrationCut(PlanetIntegrationCuts cuts,int index)
{
    vec4 values=index<4 ? cuts.Lower : cuts.Upper;
    int component=index&3;
    return component==0 ? values.x : component==1 ? values.y : component==2 ? values.z : values.w;
}
#include "PlanetOpacityIntegral.glsl"
vec3 PlanetIntegrateSolidSourceData(uint index, PlanetLocalRay ray, vec3 direction,
    vec4 segment, PlanetLight source, vec2 sourceGeometry, bool direct,
    int quadraturePanels, bool normalizeTransmission)
{
    PlanetData planet = Planets[index].Surface;
    float closest = clamp(-(planet.Shape.x+ray.Altitude)*ray.Mu, segment.x, segment.y);
    PlanetIntegrationCuts cuts=PlanetIntegrationCuts(vec4(closest,segment.y,segment.y,segment.y),vec4(segment.y));
    if (direct) cuts=PlanetShadowIntervals(planet,ray,source,segment,closest);
    const vec4 nodes=vec4(0.06943184420297371,0.33000947820757187,0.6699905217924281,0.9305681557970262);
    const vec4 weights=vec4(0.17392742256872693,0.32607257743127307,0.32607257743127307,0.17392742256872693);
    float hmin=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,closest);
    float rmin=planet.Shape.x+hmin;
    float alongMinimum=abs((planet.Shape.x+ray.Altitude)*ray.Mu+closest);
    float height=planet.Rayleigh.w;
    float shift=alongMinimum/sqrt(2.0*height*rmin);
    float qscale=1.0/(sqrt(1.0+shift*shift)+shift);
    vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
    float reference=3.402823466e38;
    if(normalizeTransmission)
        for(int channel=0;channel<3;++channel)
            if(beta[channel]>0.0) reference=min(reference,beta[channel]);
    vec3 result=vec3(0.0);
    float previous=segment.x, cumulative=0.0;
    for (int interval=0; interval<8; ++interval)
    {
        float begin=previous, end=PlanetIntegrationCut(cuts,interval);
        previous=end;
        if (!(end>begin)) continue;
        float altitude=0.0,mu=0.0,column=0.0,normalizedColumn=0.0,depth=0.0,mass=0.0;
        float ta=0.0,step=0.0;
        float side=end<=closest ? -1.0 : 1.0;
        if(normalizeTransmission)
        {
            float nearestOffset=min(abs(begin-closest),abs(end-closest));
            float nearestSquare=nearestOffset*(2.0*alongMinimum+nearestOffset);
            float nearestHeight=nearestSquare/(sqrt(rmin*rmin+nearestSquare)+rmin);
            altitude=hmin+nearestHeight;
            mu=(alongMinimum+nearestOffset)/(rmin+nearestHeight);
            normalizedColumn=PlanetFiniteColumn(planet.Shape.x+altitude,0.0,mu,end-begin,height);
            column=exp(-altitude/height)*normalizedColumn;
            depth=reference*column/ray.MetricLength;
            mass=depth<0.01 ? depth*PlanetSegmentIntegral(vec3(depth)).x : 1.0-exp(-depth);
            if(!(mass>0.0)) continue;
        }
        else
        {
            vec2 offset=abs(vec2(begin,end)-closest);
            vec2 square=offset*(2.0*alongMinimum+offset);
            vec2 gap=square/(sqrt(rmin*rmin+square)+rmin)/height;
            vec2 qedge=gap/(sqrt(shift*shift+gap)+shift);
            if (shift==0.0) qedge=sqrt(gap);
            vec2 tedge=qedge/(qedge+qscale);
            ta=min(tedge.x,tedge.y);
            float tb=max(tedge.x,tedge.y);
            if (!(tb>ta)) continue;
            step=(tb-ta)/float(quadraturePanels);
        }
        vec3 integral=vec3(0.0);
        float densityIntegral=0.0;
        int panels=normalizeTransmission ? 1 : quadraturePanels;
        int nodeCount=normalizeTransmission ? PlanetOpacityNodes : 4;
        // Both quadratures prepare their original point and measure, then
        // evaluate the same finite-source/incident-field body exactly once.
        for (int panel=0;panel<panels;++panel)
            for (int node=0;node<nodeCount;++node)
            {
                vec2 point;
                float target=0.0,weight=0.0;
                if(normalizeTransmission)
                {
                    float fraction=PlanetOpacityNode[node]*mass;
                    float tau=fraction<0.01 ? fraction*(1.0+fraction*(0.5+fraction/3.0)) : -log(1.0-fraction);
                    target=tau*ray.MetricLength/reference;
                    float cdf=depth<0.01 ? PlanetOpacityNode[node]*PlanetSegmentIntegral(vec3(depth)).x
                        *(1.0+fraction*(0.5+fraction/3.0)) : tau/depth;
                    point=PlanetOpacityPoint(planet,end>closest,begin,end,altitude,mu,normalizedColumn,cdf);
                }
                else
                {
                    float t=ta+(float(panel)+nodes[node])*step;
                    float q=qscale*t/(1.0-t);
                    float delta=height*q*(q+2.0*shift);
                    float square=delta*(2.0*rmin+delta);
                    float along=sqrt(alongMinimum*alongMinimum+square);
                    point=vec2(closest+side*square/(along+alongMinimum),hmin+delta);
                    float jacobian=2.0*height*(q+shift)*(rmin+delta)/along*qscale/((1.0-t)*(1.0-t));
                    weight=exp(-point.y/height)*weights[node]*step*jacobian;
                    densityIntegral+=weight;
                }
                vec3 radial=normalize(ray.Radial+point.x/(planet.Shape.x+ray.Altitude)*ray.Direction);
                vec3 scattering;
                if (direct)
                {
                    vec3 incident;
                    scattering=PlanetAnalyticEnergyData(planet,source,sourceGeometry,radial,point.y,incident)
                        *PlanetRayleighDisk(incident,source.Direction.w,-direction,planet.Chemistry.y);
                }
                else
                {
#ifdef NPGS_PLANET_FUSED_MEDIUM
                    scattering=PlanetScatteredField(index,radial,point.y,-direction)
                        +PlanetDiffuseGasIncident(index,radial,point.y);
#else
                    PlanetIncidentMoments residual;
                    vec3 irradiance;
                    PlanetIncidentFieldInternal(index,radial,point.y,false,residual,irradiance);
                    scattering=PlanetRayleighIncident(residual,-direction,planet.Chemistry.y)
                        +PlanetDiffuseGasIncident(index,radial,point.y);
#endif
                }
                if(normalizeTransmission)
                    integral+=PlanetOpacityWeight[node]*exp(-max(vec3(0.0),beta-vec3(reference))
                        *((cumulative+target)/ray.MetricLength))*scattering;
                else if(any(notEqual(scattering,vec3(0.0))))
                    integral+=PlanetSegmentTransmittance(planet,ray,segment.x,point.x)*weight*scattering;
            }
        if(normalizeTransmission)
        {
            result+=exp(-reference*cumulative/ray.MetricLength)*mass*(planet.Rayleigh.rgb/reference)*integral;
            cumulative+=column;
        }
        else if(densityIntegral>0.0)
        {
            altitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,begin);
            mu=((planet.Shape.x+ray.Altitude)*ray.Mu+begin)/(planet.Shape.x+altitude);
            column=PlanetFiniteColumn(planet.Shape.x,altitude,mu,end-begin,height);
            result+=integral*(column/densityIntegral/ray.MetricLength)*planet.Rayleigh.rgb;
        }
    }
    return result;
}
vec3 PlanetIntegrateSolidSource(uint index, PlanetLocalRay ray, vec3 direction,
    vec4 segment, uint sourceIndex, bool direct, int quadraturePanels, bool normalizeTransmission)
{
    PlanetLight source;
    vec2 geometry=vec2(0);
    if(direct)
    {
        uint at=PlanetAnalyticBase(index)+1u+4u*sourceIndex;
        source=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        geometry=PlanetLightValues[at+3u].xy;
    }
    return PlanetIntegrateSolidSourceData(index,ray,direction,segment,source,geometry,
        direct,quadraturePanels,normalizeTransmission);
}
#ifdef NPGS_PLANET_FUSED_MEDIUM
vec3 PlanetIntegrateSharedGas(uint index,PlanetLocalRay ray,vec3 direction,
    vec4 segment,int panels,bool normalizeTransmission)
{
    PlanetData planet=Planets[index].Surface;
    float closest=clamp(-(planet.Shape.x+ray.Altitude)*ray.Mu,segment.x,segment.y);
    // Two endpoints, one closest point, and at most six cone roots per source.
    // Only strict interior, distinct roots enter the ordered list.
    float boundaries[3+6*PlanetAnalyticCapacity];
    boundaries[0]=segment.x;
    uint used=1u;
    if (closest>segment.x && closest<segment.y) boundaries[used++]=closest;
    boundaries[used++]=segment.y;
    uint base=PlanetAnalyticBase(index);
    uint count=floatBitsToUint(PlanetLightValues[base].x);
    for (uint source=0u;source<count;++source)
    {
        uint at=base+1u+4u*source;
        PlanetLight light=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
        PlanetIntegrationCuts cuts=PlanetShadowIntervals(planet,ray,light,segment,closest);
        for (int item=0;item<8;++item)
        {
            float root=PlanetIntegrationCut(cuts,item);
            if (!(root>segment.x && root<segment.y)) continue;
            uint place=0u;
            while (place<used && boundaries[place]<root) ++place;
            if (place<used && boundaries[place]==root) continue;
            for (uint j=used;j>place;--j) boundaries[j]=boundaries[j-1u];
            boundaries[place]=root;
            ++used;
        }
    }
    vec3 result=vec3(0.0);
    for (uint interval=1u;interval<used;++interval)
    {
        vec4 part=vec4(boundaries[interval-1u],boundaries[interval],segment.zw);
        vec3 value=PlanetIntegrateSolidSource(index,ray,direction,part,0u,false,panels,normalizeTransmission);
        result+=PlanetSegmentTransmittance(planet,ray,segment.x,part.x)*value;
    }
    return result;
}
#endif
#include "PlanetPathLighting.glsl"
vec3 PlanetIntegrateAtmosphere(uint index, PlanetLocalRay ray, vec3 direction, vec4 segment)
{
    PlanetData planet=Planets[index].Surface;
    bool deep=planet.Shape.w==0.0 && planet.Rayleigh.w>0.0
        && !any(greaterThan(planet.MieExtinction.rgb+planet.Absorption.rgb,vec3(0.0)));
    if (deep)
    {
        // The same deep boundary as the incident field, expressed relative to
        // this segment. Optical quadrature resolves the visible outer mass;
        // uniform geometric samples waste almost all work in opaque gas.
        float height=planet.Rayleigh.w;
        float startAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,segment.x);
        float startMu=((planet.Shape.x+ray.Altitude)*ray.Mu+segment.x)/(planet.Shape.x+startAltitude);
        float a=-startAltitude/height,b=log(PlanetGasColumnRange(planet)*ray.MetricLength);
        float endAltitude=-height*(max(a,b)+log(1.0+exp(-abs(a-b))));
        if(planet.Shape.x+endAltitude>0.0)
        {
            float end=PlanetGroundDistance(planet.Shape.x+endAltitude,startAltitude-endAltitude,startMu);
            if(end>=0.0) segment.y=min(segment.y,segment.x+end);
        }
    }
    else if (!(planet.Shape.z>0.0 && planet.Rayleigh.w>0.0 && segment.y>segment.x)) return vec3(0.0);
    int panels=2;
    bool commonProfile=true, normalizeTransmission=true;
    if(!deep)
    {
        vec3 tangentDepth=2.0*PlanetOpticalDepth(planet,PlanetColumnLookup(planet,0.0,0.0))
            /min(1.0,1.0/planet.Shape.y);
        panels=max(1,int(ceil(sqrt(max(tangentDepth.r,max(tangentDepth.g,tangentDepth.b))))));
        commonProfile=(!any(notEqual(planet.MieExtinction.rgb,vec3(0.0))) || planet.MieScattering.w==planet.Rayleigh.w)
            && (!any(notEqual(planet.Absorption.rgb,vec3(0.0))) || planet.Absorption.w==planet.Rayleigh.w);
        normalizeTransmission=commonProfile && max(tangentDepth.r,max(tangentDepth.g,tangentDepth.b))>1.0;
    }
    if(planet.Shape.w==0.0 && commonProfile && !deep)
        segment.y=PlanetGasVisibleEnd(planet,ray,segment.xy);
#ifdef NPGS_PLANET_FUSED_MEDIUM
    // All incident directions share one positive outgoing measure. A thick
    // common profile uses eight optical-depth nodes per closest-point side;
    // heterogeneous scale heights retain the physical-profile quadrature.
    return PlanetIntegrateSolidSource(index,ray,direction,segment,0u,false,
        commonProfile ? 2 : panels,normalizeTransmission);
#else
    vec3 result=vec3(0.0);
    uint base=PlanetAnalyticBase(index);
    uint count=deep ? 0u : floatBitsToUint(PlanetLightValues[base].x);
    bool cachedSources=false;
    uint slot=PlanetPathSlots;
#ifndef NPGS_PLANET_UNCACHED_ATMOSPHERE
    if(!deep) slot=PlanetFiniteResponseSlot(index);
    cachedSources=slot<PlanetPathSlots;
#endif
    // Deep gas, residual light and finite sources share one integration body.
    // Keep residual-first accumulation and each cached source's local chord.
    [[dont_unroll]] for (uint item=0u; item<1u+count; ++item)
    {
        PlanetLocalRay local=ray;
        vec4 localSegment=segment;
        PlanetLight source=PlanetLight(vec4(0),vec4(0),vec4(0));
        vec2 geometry=vec2(0);
        int localPanels=panels;
        bool localNormalize=normalizeTransmission;
        if(item>0u)
        {
            uint at=base+1u+4u*(item-1u);
            source=PlanetLight(PlanetLightValues[at],PlanetLightValues[at+1u],PlanetLightValues[at+2u]);
            geometry=PlanetLightValues[at+3u].xy;
#ifndef NPGS_PLANET_UNCACHED_ATMOSPHERE
            if(cachedSources)
            {
                PlanetResponseView view=PlanetMakeResponseView(index,slot,uvec2(0),ray,direction,segment);
                if(!(view.Distance>0.0)) continue;
                if(!PlanetResponseNeedsIntegration(view,PlanetLightValues[at+3u]))
                {
                    result+=PlanetResponseCachedSource(view,PlanetLightValues[at+1u],
                        PlanetLightValues[at+2u],PlanetLightValues[at+3u]);
                    continue;
                }
                PlanetResponseIntegration(view,PlanetLightValues[at+1u],PlanetLightValues[at+2u],
                    PlanetLightValues[at+3u],local,source,localPanels,localNormalize);
                localSegment=vec4(0,view.Distance,-1,1);
            }
#endif
        }
        result+=PlanetIntegrateSolidSourceData(index,local,direction,localSegment,source,geometry,
            item!=0u,localPanels,localNormalize);
    }
    return result;
#endif
}
#endif

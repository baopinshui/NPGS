#version 450
#pragma shader_stage(compute)
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetTransport.glsl"
#include "Materials/PlanetRadiativeMeasure.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetResponseArgs { uint PlanetIndex; uint ResponseSlot; uint Phase; } Args;
layout(rgba32f, set=0, binding=41) coherent uniform image3D ResponseWork;
layout(rgba16f, set=0, binding=42) uniform image3D ResponseCoefficients;

vec3 UnitResponse(PlanetData planet, PlanetLocalRay ray, vec4 segment, vec3 incoming,out vec3 outgoingMean,out vec3 incomingMean)
{
    PlanetMeasureGeometry geometry = PlanetMakeMeasureGeometry(planet, ray, segment);
    vec3 origin = ray.Radial * (1.0 + ray.Altitude / planet.Shape.x);
    vec2 roots = PlanetShadowConeRoots(planet, ray, origin, dot(origin,incoming),
        dot(ray.Direction,incoming), 0.0, segment);
    vec4 cuts = vec4(geometry.Closest, roots, segment.y);
    PlanetOrderCuts(cuts.x,cuts.y);
    PlanetOrderCuts(cuts.z,cuts.w);
    PlanetOrderCuts(cuts.x,cuts.z);
    PlanetOrderCuts(cuts.y,cuts.w);
    PlanetOrderCuts(cuts.y,cuts.z);
    vec3 sum = vec3(0.0), totalMass = vec3(0.0);
    outgoingMean=vec3(0.0); incomingMean=vec3(0.0);
    float firstAltitude=PlanetAltitude(planet.Shape.x,ray.Altitude,ray.Mu,segment.x);
    float firstMu=((planet.Shape.x+ray.Altitude)*ray.Mu+segment.x)/(planet.Shape.x+firstAltitude);
    vec3 beta=planet.Rayleigh.rgb+planet.MieExtinction.rgb+planet.Absorption.rgb;
    float previous = segment.x;
    for (int piece=0; piece<4; ++piece)
    {
        float begin = previous, end = cuts[piece];
        previous = end;
        if (!(end > begin)) continue;
        PlanetMeasureInterval interval = PlanetMakeMeasureInterval(planet,ray,segment,geometry,begin,end);
        vec3 weighted=vec3(0.0),weights=vec3(0.0),momentOut=vec3(0.0),momentIn=vec3(0.0);
        for (uint node=0u; node<32u; ++node)
        {
            PlanetMeasureSample pointSample = PlanetReadMeasureSample(planet,ray,geometry,interval,node);
            vec3 radial = normalize(ray.Radial + pointSample.Distance / (planet.Shape.x + ray.Altitude) * ray.Direction);
            vec3 transmission = PlanetTransmittanceToSpace(planet, max(0.0,pointSample.Altitude), dot(radial,incoming), 1.0);
            vec3 contribution=pointSample.Weight*transmission;
            weighted+=contribution;
            if (planet.Shape.y<1.0)
            {
                vec3 outgoing=beta*PlanetFiniteColumn(planet.Shape.x,firstAltitude,firstMu,
                    pointSample.Distance-segment.x,planet.Rayleigh.w);
                vec3 incident=-log(max(transmission,vec3(1.1754943508222875e-38)));
                momentOut+=contribution*outgoing;
                momentIn+=contribution*incident;
            }
            weights += pointSample.Weight;
        }
        for (int channel=0; channel<3; ++channel)
            if (weights[channel]>0.0)
            {
                float factor=interval.ColumnMass[channel]/weights[channel];
                sum[channel]+=factor*weighted[channel];
                outgoingMean[channel]+=factor*momentOut[channel];
                incomingMean[channel]+=factor*momentIn[channel];
            }
        totalMass += interval.ColumnMass;
    }
    for (int channel=0;channel<3;++channel)
    {
        outgoingMean[channel]=sum[channel]>0.0 ? outgoingMean[channel]/sum[channel] : 0.0;
        incomingMean[channel]=sum[channel]>0.0 ? incomingMean[channel]/sum[channel] : 0.0;
    }
    for (int channel=0; channel<3; ++channel)
        sum[channel] = totalMass[channel]>0.0 ? sum[channel]/totalMass[channel] : 0.0;
    return sum;
}

ivec3 ResponseBoundCell(ivec3 cell, ivec3 offset)
{
    int viewBase=128*(cell.x/128), fieldBase=64*(cell.z/64);
    return clamp(cell+offset,ivec3(viewBase,0,fieldBase),ivec3(viewBase+127,127,fieldBase+63));
}
float ResponseMaximum(vec3 value) { return max(value.x,max(value.y,value.z)); }
void BuildResponseBounds(uint id)
{
    if (id>=384u*128u*64u) return;
    ivec3 cell=ivec3(id%384u,(id/384u)%128u,id/(384u*128u));
    PlanetData planet=Planets[Args.PlanetIndex].Surface;
    uint fields=planet.Shape.y<1.0 ? 3u : 1u;
    float metricRange=(1.0-planet.Shape.y)/(1.0+planet.Shape.y);
    if (Args.Phase==3u)
    {
        // Derivatives of a B-spline are convex sums of adjacent coefficient differences.
        float gradient=0.0, incoming=0.0;
        for (uint field=0u;field<fields;++field)
        {
            ivec3 point=cell+ivec3(0,0,64u*field);
            vec3 value=imageLoad(ResponseWork,point).rgb;
            vec3 ds=abs(imageLoad(ResponseWork,ResponseBoundCell(point,ivec3(0,1,0))).rgb-value);
            vec3 da=abs(imageLoad(ResponseWork,ResponseBoundCell(point,ivec3(0,0,1))).rgb-value);
            gradient+=(field==0u ? 1.0 : metricRange)*ResponseMaximum(max(ds,da));
            if (field==2u) incoming=ResponseMaximum(abs(value));
        }
        // Round outward before the half-float store, including its subnormal spacing.
        gradient=gradient*1.001+6.0e-8;
        incoming=incoming*1.001+6.0e-8;
        for (uint field=0u;field<fields;++field)
        {
            ivec3 point=cell+ivec3(0,0,64u*field);
            imageStore(ResponseCoefficients,point+ivec3(0,0,64u*Args.ResponseSlot+192u*field),
                vec4(imageLoad(ResponseWork,point).rgb,field==0u ? gradient : incoming));
        }
        return;
    }
    if (Args.Phase==4u)
    {
        // Covers the spline footprint and a displacement of at most one sun/azimuth cell.
        float gradient=0.0,incoming=0.0;
        for(int z=-1;z<=2;++z)
            for(int y=-2;y<=3;++y)
                for(int x=-1;x<=2;++x)
                {
                    ivec3 point=ResponseBoundCell(cell,ivec3(x,y,z))+ivec3(0,0,64u*Args.ResponseSlot);
                    gradient=max(gradient,imageLoad(ResponseCoefficients,point).w);
                    if(fields>1u) incoming=max(incoming,imageLoad(ResponseCoefficients,point+ivec3(0,0,256)).w);
                }
        for(uint field=0u;field<fields;++field)
        {
            ivec3 point=cell+ivec3(0,0,64u*field);
            imageStore(ResponseWork,point,vec4(imageLoad(ResponseWork,point).rgb,field==0u ? gradient : incoming));
        }
        return;
    }
    for(uint field=0u;field<fields;++field)
    {
        ivec3 point=cell+ivec3(0,0,64u*field);
        imageStore(ResponseCoefficients,point+ivec3(0,0,64u*Args.ResponseSlot+192u*field),imageLoad(ResponseWork,point));
    }
}

void main()
{
    uint id = gl_GlobalInvocationID.x;
    if (Args.Phase>=3u) { BuildResponseBounds(id); return; }
    if (Args.Phase==0u)
    {
        if (id>=384u*128u*64u) return;
        PlanetData planet = Planets[Args.PlanetIndex].Surface;
        float centerScale=0.5*(1.0+planet.Shape.y);
        planet.Rayleigh.rgb*=centerScale;
        planet.MieScattering.rgb*=centerScale;
        planet.MieExtinction.rgb*=centerScale;
        planet.Absorption.rgb*=centerScale;
        uint view=id%384u, sun=(id/384u)%128u, azimuth=id/(384u*128u);
        bool ground=view<128u, upward=view>=256u;
        float u=float(view%128u)/127.0;
        float impact=(ground || upward) ? planet.Shape.x*sin(1.5707963267948966*u)
            : planet.Shape.x+planet.Shape.z*u*u;
        float top=planet.Shape.x+planet.Shape.z;
        float entry=sqrt(max(0.0,(top-impact)*(top+impact)));
        float stop=(ground || upward) ? sqrt(max(0.0,(planet.Shape.x-impact)*(planet.Shape.x+impact))) : 0.0;
        vec3 minimum=(ground || upward) ? vec3(impact,0.0,-stop)/planet.Shape.x : vec3(1,0,0);
        vec3 tangent=(ground || upward) ? vec3(stop,0.0,impact)/planet.Shape.x : vec3(0,0,1);
        if (upward) tangent=-tangent;
        float x=4.0*(2.0*float(sun)/127.0-1.0);
        float mu=sinh(x)/sinh(4.0);
        float phi=3.141592653589793*float(azimuth)/63.0;
        float azimuthCosine=upward ? 2.0*float(azimuth)/63.0-1.0 : cos(phi);
        float azimuthSine=upward ? sqrt(max(0.0,1.0-azimuthCosine*azimuthCosine)) : sin(phi);
        vec3 incoming=mu*minimum+sqrt(max(0.0,1.0-mu*mu))
            *(azimuthCosine*tangent+azimuthSine*vec3(0,1,0));
        PlanetLocalRay ray;
        ray.Radial=vec3(impact,0.0,-entry)/top;
        ray.Altitude=planet.Shape.z;
        ray.Mu=ray.Radial.z;
        ray.Direction=vec3(0,0,1);
        ray.MetricLength=1.0;
        float distance=(ground || upward) ? entry-stop : 2.0*entry;
        if (upward)
        {
            ray.Radial=minimum;
            ray.Altitude=0.0;
            ray.Direction=vec3(0,0,-1);
            ray.Mu=stop/planet.Shape.x;
        }
        vec4 segment=vec4(0,distance,ground?distance:-1.0,1);
        vec3 outgoingMean=vec3(0.0),incomingMean=vec3(0.0);
        vec3 response=distance>0.0 ? UnitResponse(planet,ray,segment,incoming,outgoingMean,incomingMean)
            : PlanetTransmittanceToSpace(planet,planet.Shape.z,dot(minimum,incoming),1.0);
        // Optical depths beyond the FP32 radiance range have no representable contribution.
        vec3 depth=-log(max(response,vec3(1.1754943508222875e-38)));
        if (upward)
        {
            depth=vec3(unpackHalf2x16(packHalf2x16(depth.xy)),unpackHalf2x16(packHalf2x16(depth.zz)).x);
            outgoingMean=vec3(unpackHalf2x16(packHalf2x16(outgoingMean.xy)),unpackHalf2x16(packHalf2x16(outgoingMean.zz)).x);
            incomingMean=vec3(unpackHalf2x16(packHalf2x16(incomingMean.xy)),unpackHalf2x16(packHalf2x16(incomingMean.zz)).x);
        }
        imageStore(ResponseWork,ivec3(view,sun,azimuth),vec4(depth,0));
        if (planet.Shape.y<1.0)
        {
            imageStore(ResponseWork,ivec3(view,sun,azimuth+64u),vec4(outgoingMean,0));
            imageStore(ResponseWork,ivec3(view,sun,azimuth+128u),vec4(incomingMean,0));
        }
        return;
    }
    // Interpolating cubic B-splines: solve the independent tridiagonal systems.
    // Endpoint coefficients use constant extension, separately on the three view charts.
    uint lines=Args.Phase==1u ? 128u*64u*3u : 384u*64u;
    uint fields=Planets[Args.PlanetIndex].Surface.Shape.y<1.0 ? 3u : 1u;
    if (id>=lines*fields) return;
    uint field=id/lines;
    id%=lines;
    ivec3 cell=Args.Phase==1u ? ivec3(128u*(id/(128u*64u)),id%128u,(id/128u)%64u)
        : ivec3(id%384u,0,id/384u);
    cell.z+=int(64u*field);
    // The outward chart is a positive log response sampled directly by the GPU.
    // Keep nodal values here; the two camera charts retain their cubic coefficients.
    if (cell.x>=256) return;
    ivec3 step=Args.Phase==1u ? ivec3(1,0,0) : ivec3(0,1,0);
    float diagonal=5.0;
    vec3 value=6.0*imageLoad(ResponseWork,cell).rgb;
    imageStore(ResponseWork,cell,vec4(value,diagonal));
    for (int i=1;i<128;++i)
    {
        ivec3 point=cell+i*step;
        value=6.0*imageLoad(ResponseWork,point).rgb-value/diagonal;
        diagonal=(i==127 ? 5.0 : 4.0)-1.0/diagonal;
        imageStore(ResponseWork,point,vec4(value,diagonal));
    }
    memoryBarrierImage();
    vec3 next=vec3(0.0);
    for (int i=127;i>=0;--i)
    {
        ivec3 point=cell+i*step;
        vec4 stored=imageLoad(ResponseWork,point);
        next=(stored.rgb-next)/stored.a;
        if (Args.Phase==1u) imageStore(ResponseWork,point,vec4(next,0));
        else
        {
            vec3 value=field==0u ? max(next,vec3(0)) : next;
            // Bounds must describe the coefficients actually used by the sampler.
            value=vec3(unpackHalf2x16(packHalf2x16(value.xy)),unpackHalf2x16(packHalf2x16(value.zz)).x);
            imageStore(ResponseWork,point,vec4(value,0));
            imageStore(ResponseCoefficients,point+ivec3(0,0,64u*Args.ResponseSlot+192u*field),vec4(value,0));
        }
    }
}

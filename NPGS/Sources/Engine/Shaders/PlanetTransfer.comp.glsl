#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetTransport.glsl"
#include "Materials/PlanetRadiativeMeasure.glsl"
#include "Materials/PlanetTransferModel.glsl"

layout(local_size_x=64) in;
layout(push_constant) uniform PlanetTransferArgs { uint PlanetIndex; uint ResponseSlot; } TransferArgs;
layout(rgba16f,set=0,binding=42) uniform writeonly image3D TransferImage;

// Phase-free single-scattering transport to the next radial boundary. The
// two optical-depth moments permit first-order metric changes for oblateness.
vec3 PlanetTransferIntegral(PlanetData planet, PlanetLocalRay ray, vec4 segment,
    vec3 incoming, out vec3 outgoingMoment, out vec3 incomingMoment)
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
    vec3 result = vec3(0.0), loss = vec3(0.0), totalMass = vec3(0.0);
    outgoingMoment = incomingMoment = vec3(0.0);
    float previous = 0.0;
    for (int piece=0;piece<4;++piece)
    {
        float begin=previous,end=cuts[piece];
        previous=end;
        if (!(end>begin)) continue;
        PlanetMeasureInterval interval=PlanetMakeMeasureInterval(planet,ray,segment,geometry,begin,end);
        vec3 sum=vec3(0.0),removed=vec3(0.0),weights=vec3(0.0),outSum=vec3(0.0),inSum=vec3(0.0);
        for (uint node=0u;node<32u;++node)
        {
            PlanetMeasureSample samplePoint=PlanetReadMeasureSample(planet,ray,geometry,interval,node);
            vec3 radial=normalize(ray.Radial+samplePoint.Distance/(planet.Shape.x+ray.Altitude)*ray.Direction);
            vec3 incident=PlanetTransmittanceToSpace(planet,samplePoint.Altitude,dot(radial,incoming),1.0);
            vec3 contribution=samplePoint.Weight*incident;
            sum+=contribution;
            removed+=samplePoint.Weight*(1.0-incident);
            weights+=samplePoint.Weight;
            if (planet.Shape.y<1.0)
            {
                vec3 outgoingDepth=-log(max(PlanetSegmentTransmittance(planet,ray,0.0,samplePoint.Distance),
                    vec3(1.1754943508222875e-38)));
                vec3 incomingDepth=-log(max(incident,vec3(1.1754943508222875e-38)));
                outSum+=contribution*outgoingDepth;
                inSum+=contribution*incomingDepth;
            }
        }
        for (int c=0;c<3;++c)
            if (weights[c]>0.0)
            {
                float factor=interval.ColumnMass[c]*planet.Rayleigh[c]/weights[c];
                result[c]+=factor*sum[c];
                loss[c]+=factor*removed[c];
                totalMass[c]+=interval.ColumnMass[c]*planet.Rayleigh[c];
                outgoingMoment[c]+=factor*outSum[c];
                incomingMoment[c]+=factor*inSum[c];
            }
    }
    for (int c=0;c<3;++c)
    {
        outgoingMoment[c]=result[c]>0.0 ? outgoingMoment[c]/result[c] : 0.0;
        incomingMoment[c]=result[c]>0.0 ? incomingMoment[c]/result[c] : 0.0;
        if(totalMass[c]>0.0)
            result[c]=result[c]<0.5*totalMass[c] ? result[c]/totalMass[c] : 1.0-loss[c]/totalMass[c];
    }
    return result;
}

void main()
{
    uint id=gl_GlobalInvocationID.x;
    uint width=PlanetTransferSuns*PlanetTransferAzimuths;
    if (id>=width*PlanetTransferViews*PlanetTransferHeights) return;
    uint x=id%width,view=(id/width)%PlanetTransferViews,height=id/(width*PlanetTransferViews);
    uint sun=x%PlanetTransferSuns,azimuth=x/PlanetTransferSuns;
    PlanetData planet=PlanetTransferModel(Planets[TransferArgs.PlanetIndex].Surface);
    float altitude=PlanetTransferHeight(planet.Shape.z,planet.Rayleigh.w,
        float(height)/float(PlanetTransferHeights-1u));
    bool ground=view<PlanetTransferViews/2u;
    float u=float(view%(PlanetTransferViews/2u))/float(PlanetTransferViews/2u-1u);
    vec2 angle=PlanetTransferView(planet.Shape.x,planet.Shape.z,altitude,ground,u);
    float solar=PlanetTransferSun(float(sun)/float(PlanetTransferSuns-1u));
    float cosineAzimuth=2.0*float(azimuth)/float(PlanetTransferAzimuths-1u)-1.0;
    PlanetLocalRay ray;
    ray.Radial=vec3(0,0,1);
    ray.Altitude=altitude;
    ray.Direction=vec3(angle.y,0,angle.x);
    ray.Mu=angle.x;
    ray.MetricLength=1.0;
    // The chart owns the boundary choice, including the grazing limit.
    vec4 segment=PlanetClipSegment(planet.Shape.x,planet.Shape.z,altitude,ray.Mu,1e30,ground);
    float closest=clamp(-(planet.Shape.x+altitude)*ray.Mu,0.0,segment.y);
    vec3 anchor=normalize(ray.Radial+closest/(planet.Shape.x+altitude)*ray.Direction);
    vec3 tangent=vec3(anchor.z,0.0,-anchor.x);
    float transverse=sqrt(max(0.0,1.0-solar*solar));
    vec3 incoming=solar*anchor+transverse*(cosineAzimuth*tangent
        +sqrt(max(0.0,1.0-cosineAzimuth*cosineAzimuth))*vec3(0,1,0));
    vec3 outgoingMoment=vec3(0),incomingMoment=vec3(0),response=vec3(0);
    if (segment.y>segment.x)
        response=PlanetTransferIntegral(planet,ray,segment,incoming,outgoingMoment,incomingMoment);
    // The zero-length limit is local incident transmission. Nonzero intervals
    // use their same positive quadrature masses for numerator and denominator.
    if(!(segment.y>segment.x)) response=PlanetTransmittanceToSpace(planet,altitude,solar,1.0);
    uint fieldStride=PlanetTransferHeights*PlanetTransferSlots;
    ivec3 at=ivec3(x,view,height+PlanetTransferHeights*TransferArgs.ResponseSlot);
    imageStore(TransferImage,at,vec4(sqrt(response),0));
    imageStore(TransferImage,at+ivec3(0,0,fieldStride),vec4(outgoingMoment,0));
    imageStore(TransferImage,at+ivec3(0,0,2u*fieldStride),vec4(incomingMoment,0));
}

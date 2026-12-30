#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetAtmosphere.glsl"
#include "Materials/PlanetTransferModel.glsl"
#include "Materials/PlanetFrame.glsl"
#include "Materials/PlanetLightLayout.h"

// Experimental spherical gas closure. This does not include heterogeneous
// clouds and must not be installed as a replacement for their illumination.
layout(local_size_x=512) in;
layout(push_constant) uniform GasEscapeArgs { uint PlanetIndex; } Args;
layout(rgba32f,set=0,binding=58) uniform writeonly image3D GasResponseImage;
shared vec3 FirstOrder[512];
shared vec3 Loss[512];

#include "Materials/PlanetGasDiffuse.glsl"

// Black-boundary, conservative Rayleigh column. The hemispheric closure
// has 3/4 exchange per optical depth so J follows the D=1/3 diffusion law.
// Join the upper and lower slabs analytically before evaluating in FP32.
// Direct sunlight is excluded. Curvature still matters at grazing angles.
void GasDiffuseColumn(PlanetData planet,float height,float solar,
    out vec3 upward,out vec3 downward,out vec3 weight)
{
    upward=downward=weight=vec3(0.0);
    if(!(solar>0.0)) return;
    float scale=planet.Rayleigh.w;
    vec3 total=planet.Rayleigh.rgb*scale;
    vec3 above=total*exp(-height/scale);
    vec3 below=total*GasEscapeRemoved(vec3(height/scale));
    vec3 beam,down;
    GasDiffuseUpper(above,solar,beam,down);
    GasDiffuseJoin(above,below,solar,beam,down,upward,downward);
    vec3 denominator=1.0+0.75*total;
    upward*=below/denominator;
    downward*=above/denominator;

    // Vertical collision probability times the ratio of spherical to flat
    // path lengths across one scale height. At twilight use the angular field.
    float h=scale/(planet.Shape.x+height);
    float ray=sqrt(solar*solar+h*(2.0+h));
    float planar=solar/(solar+h*(1.0-solar*solar)/(ray+(1.0+h)*solar));
    weight=planar*GasEscapeRemoved(total);
}

void main()
{
    uint lane=gl_LocalInvocationIndex;
    PlanetData planet=PlanetTransferModel(Planets[Args.PlanetIndex].Surface);
    planet.Ground.rgb=vec3(0.0);
    float u=float(gl_WorkGroupID.x)/float(32u-1u);
    float height=GasDiffuseHeight(GasDiffuseAxis(planet),u);
    float solar=PlanetTransferSun(float(gl_WorkGroupID.y)/float(64u-1u));
    vec3 sun=vec3(sqrt(max(0.0,1.0-solar*solar)),0.0,solar);
    const float Nodes[16]=float[16](-0.989400935,-0.9445750231,-0.8656312024,-0.7554044084,-0.6178762444,-0.4580167777,-0.2816035508,-0.09501250984,0.09501250984,0.2816035508,0.4580167777,0.6178762444,0.7554044084,0.8656312024,0.9445750231,0.989400935);
    const float Weights[16]=float[16](0.02715245941,0.06225352394,0.09515851168,0.1246289713,0.1495959888,0.1691565194,0.182603415,0.1894506105,0.1894506105,0.182603415,0.1691565194,0.1495959888,0.1246289713,0.09515851168,0.06225352394,0.02715245941);
    uint radialNode=lane%16u;
    uint azimuthNode=(lane/16u)%16u;
    bool ground=lane>=256u;
    float horizon=-sqrt(height*(2.0*planet.Shape.x+height))/(planet.Shape.x+height);
    float lower=ground ? -1.0 : horizon;
    float upper=ground ? horizon : 1.0;
    float mu=mix(lower,upper,0.5*(Nodes[radialNode]+1.0));
    float phi=3.141592653589793*(float(azimuthNode)+0.5)/16.0;
    float angularWeight=Weights[radialNode]*(upper-lower)/(4.0*16.0);
    vec3 direction=vec3(sqrt(1.0-mu*mu)*vec2(cos(phi),sin(phi)),mu);
    vec4 chord=PlanetClipSegment(planet.Shape.x,planet.Shape.z,height,mu,1e30,true);
    float closest=clamp(-(planet.Shape.x+height)*mu,0.0,chord.y);
    float cosine=dot(direction,sun);
    float depolarization=planet.Chemistry.y;
    float rayPhase=3.0/(16.0*3.141592653589793)
        *((1.0+3.0*depolarization)+(1.0-depolarization)*cosine*cosine)/(1.0+2.0*depolarization);
    float g=planet.MieExtinction.w;
    float miePhase=(1.0-g*g)/(12.566370614359172*pow(1.0+g*g-2.0*g*cosine,1.5));
    vec3 first=vec3(0.0),lost=vec3(0.0),transmission=vec3(1.0);
    float cuts[5];
    cuts[0]=0.0;
    cuts[1]=closest;
    cuts[2]=chord.y;
    uint count=3u;
    float relativeHeight=height/planet.Shape.x;
    float z=(1.0+relativeHeight)*solar;
    float a=1.0-cosine*cosine;
    float b=(1.0+relativeHeight)*mu-z*cosine;
    float c=relativeHeight*(2.0+relativeHeight)-z*z;
    float determinant=b*b-a*c;
    if (a>0.0 && determinant>=0.0)
    {
        float q=-b-(b>=0.0 ? sqrt(determinant) : -sqrt(determinant));
        vec2 roots=planet.Shape.x*vec2(q/a,q!=0.0 ? c/q : -b/a);
        for (int side=0;side<2;++side)
            if (roots[side]>0.0 && roots[side]<chord.y) cuts[count++]=roots[side];
    }
    for (uint i=1u;i<count;++i)
    {
        float value=cuts[i];
        uint place=i;
        while (place>0u && cuts[place-1u]>value)
        {
            cuts[place]=cuts[place-1u];
            --place;
        }
        cuts[place]=value;
    }
    for (uint part=1u;part<count;++part)
    {
        float begin=cuts[part-1u],end=cuts[part];
        if (!(end>begin)) continue;
        for (uint sampleIndex=0u;sampleIndex<48u;++sampleIndex)
        {
            vec2 t=vec2(sampleIndex,sampleIndex+1u)/float(48u);
            vec2 f=end<=closest ? 1.0-(1.0-t)*(1.0-t) : t*t;
            vec2 interval=mix(vec2(begin),vec2(end),f);
            float distance=0.5*(interval.x+interval.y);
            float altitude=PlanetAltitude(planet.Shape.x,height,mu,distance);
            vec3 radial=normalize(vec3(0,0,1)+distance/(planet.Shape.x+height)*direction);
            vec3 density=PlanetDensity(planet,altitude);
            vec3 extinction=PlanetOpticalDepth(planet,density);
            vec3 absorption=(planet.MieExtinction.rgb-planet.MieScattering.rgb)*density.y
                +planet.Absorption.rgb*density.z;
            vec3 source=planet.Rayleigh.rgb*density.x*rayPhase+planet.MieScattering.rgb*density.y*miePhase;
            vec3 sunTransmission=PlanetTransmittanceToSpace(planet,altitude,dot(radial,sun),1.0);
            float startAltitude=PlanetAltitude(planet.Shape.x,height,mu,interval.x);
            float startMu=((planet.Shape.x+height)*mu+interval.x)/(planet.Shape.x+startAltitude);
            vec3 depth=PlanetGasOpticalDepth(planet,startAltitude,startMu,interval.y-interval.x,1.0);
            vec3 removed=GasEscapeRemoved(depth);
            for (int channel=0;channel<3;++channel)
                if (extinction[channel]>0.0)
                {
                    float weight=transmission[channel]*removed[channel]/extinction[channel];
                    first[channel]+=weight*source[channel]*sunTransmission[channel];
                    lost[channel]+=weight*absorption[channel];
                }
            transmission*=exp(-depth);
        }
    }
    if (chord.z>=0.0)
    {
        vec3 radial=normalize(vec3(0,0,1)+chord.z/(planet.Shape.x+height)*direction);
        float sunCosine=dot(radial,sun);
        vec3 energy=PlanetTransmittanceToSpace(planet,0.0,sunCosine,1.0);
        first+=transmission*planet.Ground.rgb*(max(0.0,sunCosine)/3.141592653589793)*energy;
        lost+=transmission*(1.0-planet.Ground.rgb);
    }
    else lost+=transmission;
    FirstOrder[lane]=first*angularWeight;
    Loss[lane]=lost*angularWeight;
    barrier();
    for (uint offset=256u;offset>0u;offset>>=1u)
    {
        if (lane<offset)
        {
            FirstOrder[lane]+=FirstOrder[lane+offset];
            Loss[lane]+=Loss[lane+offset];
        }
        barrier();
    }
    // Keep the first two terms of the local escape series. Close the
    // scattered tail by column transport. In an optically buried cell
    // both first order and boundary escape may vanish simultaneously.
    vec3 diffuseUp,diffuseDown,weight;
    GasDiffuseColumn(planet,height,solar,diffuseUp,diffuseDown,weight);
    vec3 diffuse=(diffuseUp+diffuseDown)*0.159154943091895;
    vec3 scatter=vec3(1.0)-Loss[0];
    vec3 average=(1.0+scatter)*FirstOrder[0]+scatter*scatter*diffuse;
    barrier();
    // Reconstruct hemisphere irradiance from the same positive escape closure.
    // Directions point from the sample toward incoming radiance: mu<0 is upward flux.
    vec3 radiance=first+(vec3(1.0)-lost)*average;
    FirstOrder[lane]=radiance*(angularWeight*max(-mu,0.0)*12.566370614359172);
    Loss[lane]=radiance*(angularWeight*max(mu,0.0)*12.566370614359172);
    barrier();
    for(uint offset=256u;offset>0u;offset>>=1u)
    {
        if(lane<offset)
        {
            FirstOrder[lane]+=FirstOrder[lane+offset];
            Loss[lane]+=Loss[lane+offset];
        }
        barrier();
    }
    if(lane==0u)
    {
        uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride*PlanetLightCells);
        uint columns=uint(imageSize(GasResponseImage).x)/65u;
        ivec3 at=ivec3(65u*(slot%columns)+gl_WorkGroupID.y,
            33u*(slot/columns)+gl_WorkGroupID.x,2u*PlanetCloudFluxNodes);
        imageStore(GasResponseImage,at,vec4(mix(average,diffuse,weight),0.0));
        imageStore(GasResponseImage,at+ivec3(0,0,1),vec4(mix(FirstOrder[0],diffuseUp,weight),0.0));
        imageStore(GasResponseImage,at+ivec3(0,0,2),vec4(mix(Loss[0],diffuseDown,weight),0.0));
    }
}

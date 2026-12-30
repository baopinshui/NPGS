#ifndef NPGS_PLANET_CLOUD_FLUX
#define NPGS_PLANET_CLOUD_FLUX

const uint PlanetCloudFluxLongitude = 64u;
const uint PlanetCloudFluxLatitude = 33u;
#include "PlanetCloudDensity.glsl"
#include "PlanetTransferModel.glsl"
#include "PlanetGasDiffuse.glsl"
layout(set=0,binding=57) uniform sampler3D PlanetCloudFluxTexture;
#ifdef NPGS_PLANET_CLOUD_FLUX_WRITE
layout(rgba32f,set=0,binding=58) uniform writeonly image3D PlanetCloudFluxImage;
#endif

// The global field is defined in world axes, independent of camera residency
// and valid at a lens exit. Each layer contributes nine physical height nodes;
// coincident/overlapping layers are solved together, not composited twice.
vec4 PlanetCloudFluxChart(uint index,vec3 radial,uint node,bool upward,uint chart)
{
    ivec3 size = textureSize(PlanetCloudFluxTexture,0);
    uint columns = uint(size.x) / 65u;
    uint slot = PlanetFrames[index].State.w / (PlanetLightCellStride * PlanetLightCells);
    vec2 coordinate=PlanetParaboloidCoordinate(radial,vec2(31,32),chart);
    vec2 base=floor(coordinate);
    vec2 f=coordinate-base;
    vec2 one=vec2(1.0)-f;
    vec2 w0=one*one*one/6.0;
    vec2 w1=(3.0*f*f*f-6.0*f*f+4.0)/6.0;
    vec2 w2=(-3.0*f*f*f+3.0*f*f+3.0*f+1.0)/6.0;
    vec2 w3=f*f*f/6.0;
    vec2 firstWeight=w0+w1,lastWeight=w2+w3;
    vec2 first=base-1.0+w1/firstWeight;
    vec2 last=base+1.0+w3/lastWeight;
    first=clamp(first,vec2(0),vec2(31,32));
    last=clamp(last,vec2(0),vec2(31,32));
    vec3 origin=vec3(65u*(slot%columns)+32u*chart,33u*(slot/columns),
        node+(upward ? 0u : PlanetCloudFluxNodes))+0.5;
    // Positive cubic B-spline reconstruction of a deliberately low-frequency
    // multiple-scattering field. Four hardware-linear fetches preserve energy
    // sign and remove the derivative jumps of the coarse bilinear columns.
    vec4 a=textureLod(PlanetCloudFluxTexture,(origin+vec3(first,0.0))/vec3(size),0.0);
    vec4 b=textureLod(PlanetCloudFluxTexture,(origin+vec3(last.x,first.y,0.0))/vec3(size),0.0);
    vec4 c=textureLod(PlanetCloudFluxTexture,(origin+vec3(first.x,last.y,0.0))/vec3(size),0.0);
    vec4 d=textureLod(PlanetCloudFluxTexture,(origin+vec3(last,0.0))/vec3(size),0.0);
    return firstWeight.y*(firstWeight.x*a+lastWeight.x*b)
        +lastWeight.y*(firstWeight.x*c+lastWeight.x*d);
}

vec4 PlanetCloudFluxNode(uint index,vec3 radial,uint node,bool upward)
{
    float blend=smoothstep(-0.15,0.15,radial.z);
    vec4 result=vec4(0.0);
    if(blend>0.0) result+=blend*PlanetCloudFluxChart(index,radial,node,upward,0u);
    if(blend<1.0) result+=(1.0-blend)*PlanetCloudFluxChart(index,radial,node,upward,1u);
    return result;
}

vec3 PlanetCloudFluxSample(uint index, vec3 radial, uint node, bool upward)
{
    return PlanetCloudFluxNode(index,radial,node,upward).rgb;
}

// Both grids resolve the same optical layer. The gas table is relative
// to the opaque sphere, but flux heights are physical elevations.
float PlanetDiffuseGasHeight(GasDiffuseGrid grid,float bottom,float top,uint node)
{
    if(node==PlanetGasHeightNodes-1u) return top;
    float fraction=float(node)/float(PlanetGasHeightNodes-1u);
    return bottom+GasDiffuseHeight(grid,fraction);
}

float PlanetDiffuseGasHeight(PlanetData planet,uint node)
{
    GasDiffuseGrid grid=GasDiffuseAxis(PlanetTransferModel(planet));
    return PlanetDiffuseGasHeight(grid,PlanetOpaqueHeight(planet),planet.Shape.z,node);
}

uvec2 PlanetCloudFluxBracket(uint index,float altitude)
{
    PlanetData planet=Planets[index].Surface;
    uint lower = 0u, upper = 0u;
    float lowerHeight = -1e30, upperHeight = 1e30;
    if(PlanetHasDiffuseGas(planet))
    {
        float bottom=PlanetOpaqueHeight(planet);
        GasDiffuseGrid grid=GasDiffuseAxis(PlanetTransferModel(planet));
        float fraction=GasDiffuseCoordinate(grid,altitude-bottom);
        uint first=min(uint(clamp(fraction,0.0,1.0)*float(PlanetGasHeightNodes-1u)),
            PlanetGasHeightNodes-2u);
        lower=PlanetCloudHeightNodes+first;
        upper=lower+1u;
        lowerHeight=PlanetDiffuseGasHeight(grid,bottom,planet.Shape.z,first);
        upperHeight=PlanetDiffuseGasHeight(grid,bottom,planet.Shape.z,first+1u);
    }
    for (uint layer = 0u; layer < 4u; ++layer)
    {
        PlanetCloudLayer cloud = PlanetClouds[4u*index+layer];
        if (!(cloud.Shape.z > 0.0)) continue;
        float t = clamp((altitude-cloud.Shape.x)/(cloud.Shape.y-cloud.Shape.x),0.0,1.0)*8.0;
        uint first = min(uint(t),7u);
        float a = mix(cloud.Shape.x,cloud.Shape.y,float(first)/8.0);
        float b = mix(cloud.Shape.x,cloud.Shape.y,float(first+1u)/8.0);
        if (a <= altitude && a > lowerHeight) { lowerHeight=a; lower=1u+9u*layer+first; }
        if (b >= altitude && b < upperHeight) { upperHeight=b; upper=2u+9u*layer+first; }
        if (cloud.Shape.x > altitude && cloud.Shape.x < upperHeight)
            { upperHeight=cloud.Shape.x; upper=1u+9u*layer; }
        if (cloud.Shape.y < altitude && cloud.Shape.y > lowerHeight)
            { lowerHeight=cloud.Shape.y; lower=9u+9u*layer; }
    }
    if (lowerHeight == -1e30) lower=upper;
    if (upperHeight == 1e30) upper=lower;
    if (!(upperHeight>lowerHeight)) upper=lower;
    return uvec2(lower,upper);
}

void PlanetReadCloudFlux(uint index, vec3 radial, float altitude, out vec3 upward, out vec3 downward)
{
    if (!PlanetHasDiffuseField(Planets[index].Surface))
    {
        upward=downward=vec3(0.0);
        return;
    }
    uvec2 nodes=PlanetCloudFluxBracket(index,altitude);
    // Terrain can clip several nominal nodes to the same physical height.
    // Interpolate the stored locations, not buried nominal cloud boundaries.
    vec4 lo=PlanetCloudFluxNode(index,radial,nodes.x,true);
    vec4 hi=PlanetCloudFluxNode(index,radial,nodes.y,true);
    float weight=hi.w>lo.w ? clamp((altitude-lo.w)/(hi.w-lo.w),0.0,1.0) : 0.0;
    upward=mix(lo.rgb,hi.rgb,weight);
    downward=mix(PlanetCloudFluxSample(index,radial,nodes.x,false),
        PlanetCloudFluxSample(index,radial,nodes.y,false),weight);
}

vec3 PlanetDiffuseGasIncident(uint index, vec3 radial, float altitude)
{
    vec3 up,down;
    PlanetReadCloudFlux(index,radial,altitude,up,down);
    // An even Rayleigh phase integrates to one half on either hemisphere.
    return (up+down)*0.159154943091895;
}

vec3 PlanetCloudHemisphereProbability(PlanetCloudLayer cloud, float theta)
{
    vec3 up=PlanetCloudLayerPhase(cloud,theta,1.5707963267949);
    vec3 down=PlanetCloudLayerPhase(cloud,3.1415926535898-theta,1.5707963267949);
    return up/(up+down);
}

vec3 PlanetCloudDiffuseIncident(uint index, uint layer, vec3 radial, vec3 outgoing,
    vec3 upward, vec3 downward)
{
    // Higher cloud orders are represented by isotropic radiance. The direct
    // source keeps its finite-disc phase and cloud extinction separately.
    return (upward + downward) * 0.159154943091895;
}
#endif

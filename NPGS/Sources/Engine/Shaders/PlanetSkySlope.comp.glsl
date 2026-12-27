#version 450
#pragma shader_stage(compute)
#define NPGS_PLANET_SKY_SLOPE_WRITE
float WorldLength(vec3 value) { return length(value); }
#include "Materials/PlanetSkyView.glsl"
layout(local_size_x=8,local_size_y=8) in;
layout(push_constant) uniform PlanetSkySlopeArgs { uint PlanetIndex; } Args;

void main()
{
    uvec2 pixel=gl_GlobalInvocationID.xy;
    PlanetData planet=Planets[Args.PlanetIndex].Surface;
    bool gas=planet.Shape.w==0.0 && planet.Rayleigh.w>0.0;
    uint width=gas ? 256u : PlanetSkyWidth;
    if (pixel.x>=width || pixel.y>=PlanetSkyHeight) return;
    uint slot=PlanetFrames[Args.PlanetIndex].State.w/(PlanetLightCellStride * PlanetLightCells);
    uint center=slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+pixel.x;
    uint left=slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+(pixel.x+width-1u)%width;
    uint right=slot*PlanetSkyPixels+pixel.y*PlanetSkyWidth+(pixel.x+1u)%width;
    for (uint channel=0u;channel<2u;++channel)
    {
        vec4 a=PlanetSkyValues[3u*left+channel];
        vec4 b=PlanetSkyValues[3u*center+channel];
        vec4 c=PlanetSkyValues[3u*right+channel];
        vec3 before=b.rgb-a.rgb,after=c.rgb-b.rgb;
        vec3 slope;
        for (int component=0;component<3;++component)
            slope[component]=PlanetSkySlope(before[component],after[component]);
        uint positive=floatBitsToUint(a.w)&floatBitsToUint(b.w)&floatBitsToUint(c.w);
        PlanetSkySlopes[2u*center+channel]=vec4(slope,uintBitsToFloat(positive));
    }
}

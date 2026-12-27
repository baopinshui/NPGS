#version 450
#pragma shader_stage(vertex)
#include "WorldScene_parameters.glsl"
#include "Common/WorldCriticalFrame.h"

layout(std430,set=1,binding=44) readonly buffer WorldCoarseCellBuffer
{
    WorldCriticalFrame CameraCriticalFrame;
    uint CoarseCellAccepted[];
};

uint gridArea(uvec2 size,uint stride)
{
    uvec2 grid=(size+stride-1u)/stride;
    return grid.x*grid.y;
}

void main()
{
    uint mode=uint(gl_InstanceIndex);
    if (mode==0u)
    {
        const vec2 triangle[3]=vec2[](vec2(-1,-1),vec2(3,-1),vec2(-1,3));
        gl_Position=vec4(triangle[gl_VertexIndex-6],0,1);
        return;
    }
    uint stride=mode&255u;
    bool anchor=(mode&256u)!=0u;
    uvec2 size=uvec2(Scene.Resolution);
    uvec2 grid=anchor ? (size+stride-1u)/stride : size;
    uint queue=(mode&512u)!=0u ? gridArea(size,2u)+gridArea(size,4u)+gridArea(size,8u)
        : gridArea(size,stride);
    uint count=CoarseCellAccepted[queue]*(anchor ? 1u : stride*stride-1u);
    // Fragment invocation IDs are contiguous across each complete four-row band.
    uint bands=count==0u ? 0u : 1u+(count-1u)/(4u*grid.x);
    uvec2 extent=uvec2(grid.x,min(grid.y,4u*bands));
    const vec2 corners[6]=vec2[](vec2(0,0),vec2(1,0),vec2(1,1),
                                 vec2(0,0),vec2(1,1),vec2(0,1));
    vec2 ndc=2.0*corners[gl_VertexIndex]*vec2(extent)/vec2(size)-1.0;
    gl_Position=vec4(ndc.x,-ndc.y,0,1);
}

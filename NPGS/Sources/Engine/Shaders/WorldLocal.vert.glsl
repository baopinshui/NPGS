#version 450
#pragma shader_stage(vertex)
#include "WorldLocalQueue.glsl"

void main()
{
    if (LocalViewport.z == 0u)
    {
        const vec2 triangle[3] = vec2[](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
        gl_Position = vec4(triangle[gl_VertexIndex], 0.0, 1.0);
        return;
    }
    uint block = LocalWork[(1u + NPGS_LOCAL_QUEUE_KIND) * LocalViewport.w + uint(gl_InstanceIndex)];
    uvec2 cell = uvec2(block % LocalViewport.z, block / LocalViewport.z) + LocalRegion.xy / 8u;
    const vec2 corners[6] = vec2[](vec2(0,0), vec2(1,0), vec2(1,1), vec2(0,0), vec2(1,1), vec2(0,1));
    // 对齐绝对屏幕 quad；scissor 只裁剪条带边缘，不重排像素或改变核心的邻域。
    vec2 pixel = (vec2(cell) + corners[gl_VertexIndex]) * 8.0;
    vec2 ndc = pixel / vec2(LocalViewport.xy) * 2.0 - 1.0;
    gl_Position = vec4(ndc.x, -ndc.y, 0.0, 1.0);
}

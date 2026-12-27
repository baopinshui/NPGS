#version 450
#pragma shader_stage(vertex)
#include "WorldLocalQueue.glsl"

void main()
{
    const vec2 triangle[3] = vec2[](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
    // 入口预计算用6起始的三角形，普通补算保留原有8x8局部工作队列。
    if (gl_VertexIndex >= 6)
    {
        gl_Position = vec4(triangle[gl_VertexIndex - 6], 0.0, 1.0);
        return;
    }
    if (LocalViewport.z == 0u)
    {
        gl_Position = vec4(triangle[gl_VertexIndex], 0.0, 1.0);
        return;
    }
    uint block = LocalWork[LocalViewport.w + uint(gl_InstanceIndex)];
    uvec2 cell = uvec2(block % LocalViewport.z, block / LocalViewport.z) + LocalRegion.xy / 8u;
    const vec2 corners[6] = vec2[](vec2(0,0), vec2(1,0), vec2(1,1), vec2(0,0), vec2(1,1), vec2(0,1));
    vec2 pixel = (vec2(cell) + corners[gl_VertexIndex]) * 8.0;
    vec2 ndc = pixel / vec2(LocalViewport.xy) * 2.0 - 1.0;
    gl_Position = vec4(ndc.x, -ndc.y, 0.0, 1.0);
}

#version 450
#pragma shader_stage(vertex)
layout(location=0) flat out uint CatalogIndex;
void main()
{
    const vec2 corners[6]=vec2[6](vec2(-1,-1),vec2(1,-1),vec2(-1,1),vec2(-1,1),vec2(1,-1),vec2(1,1));
    CatalogIndex=uint(gl_InstanceIndex)&0x7fffffffu;
    gl_Position=vec4(corners[gl_VertexIndex],0,1);
}

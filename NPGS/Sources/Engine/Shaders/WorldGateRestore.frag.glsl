#version 450
#pragma shader_stage(fragment)
#include "WorldScene_parameters.glsl"
#include "WorldScene_proxy.glsl"
layout(location = 0) out vec4 FragColor;
void main()
{
    gl_FragDepth = WorldProxyDepth(gl_FragCoord.xy);
}

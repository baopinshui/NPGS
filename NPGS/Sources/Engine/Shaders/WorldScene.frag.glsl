#version 450
#pragma shader_stage(fragment)

#include "WorldScene_transport.glsl"
#include "WorldScene_background.glsl"

#include "WorldScene_camera.glsl"

layout(location = 0) out vec4 FragColor;

void main()
{
    WorldRay ray = TraceWorldCamera(gl_FragCoord.xy);
    vec3 color = WorldRayColor(ray);
    FragColor = vec4(color, 1.0);
}

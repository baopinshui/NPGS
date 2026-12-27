#version 450
#pragma shader_stage(vertex)
#include "WorldScene_parameters.glsl"
#include "WorldSkyProjection.glsl"
layout(location = 0) flat out uint SkyImageNode;

void main()
{
    const vec2 corners[6] = vec2[6](vec2(0, 0), vec2(1, 0), vec2(0, 1),
        vec2(0, 1), vec2(1, 0), vec2(1, 1));
    WorldSkyImage instance = SkyImages[gl_InstanceIndex];
    vec2 pixel = mix(instance.Bounds.xy, instance.Bounds.zw, corners[gl_VertexIndex]);
    SkyImageNode = instance.Source.x;
    gl_Position = vec4(2.0 * pixel.x / Scene.Resolution.x - 1.0,
        1.0 - 2.0 * pixel.y / Scene.Resolution.y, 0.0, 1.0);
}

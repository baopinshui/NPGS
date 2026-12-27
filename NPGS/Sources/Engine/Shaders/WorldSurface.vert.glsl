#version 450
#pragma shader_stage(vertex)
#define NPGS_VERTEX_SOURCE

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_volume.glsl"
#include "WorldScene_surface.glsl"

layout(location = 0) flat out int SurfaceIndex;

void main()
{
    const vec2 corners[6] = vec2[6](vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(0.0, 1.0),
                                   vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0, 1.0));
    SurfaceIndex = gl_InstanceIndex;
    vec4 bounds = WorldGetSurface(SurfaceIndex).ScreenBounds;
    vec2 pixel = mix(bounds.xy, bounds.zw, corners[gl_VertexIndex]);
    vec2 ndc = vec2(2.0 * pixel.x / Scene.Resolution.x - 1.0, 1.0 - 2.0 * pixel.y / Scene.Resolution.y);
    gl_Position = vec4(ndc, 0.0, 1.0);
}

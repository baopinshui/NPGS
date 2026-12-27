#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_state.glsl"

void main()
{
    if (any(greaterThanEqual(gl_FragCoord.xy, Scene.Resolution))) discard;
    uint index = WorldRayIndex();
    if (Continuation[index].Kind != -3) discard;
    FragColor = vec4(LoadWorldOptical(index).Radiance, 1.0);
}

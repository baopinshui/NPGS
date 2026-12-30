#version 450
#pragma shader_stage(fragment)
#include "WorldScene_parameters.glsl"
#include "Common/WorldOrbitDepth.glsl"

void main()
{
    if (WorldNeedsOrbitDepth()) WorldStoreOrbitDepth(gl_FragCoord.z);
}

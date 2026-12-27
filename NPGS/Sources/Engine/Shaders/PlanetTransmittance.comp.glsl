#version 450
#pragma shader_stage(compute)
#define NPGS_PLANET_OPTICAL_WRITE
#include "Materials/PlanetAtmosphere.glsl"

layout(local_size_x = 8, local_size_y = 8) in;

void main()
{
    uvec2 pixel = gl_GlobalInvocationID.xy;
    if (pixel.x >= PlanetOpticalWidth || pixel.y >= PlanetOpticalHeight) return;
    vec2 uv = vec2(pixel) / vec2(PlanetOpticalWidth - 1u, PlanetOpticalHeight - 1u);
    vec2 geometry = PlanetChapmanCoordinates(uv);
    PlanetChapmanTable[pixel.y * PlanetOpticalWidth + pixel.x] = PlanetChapmanValue(geometry.x, geometry.y);
}

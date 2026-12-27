#version 450
#pragma shader_stage(fragment)

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_volume.glsl"
#define NPGS_CATALOG_RASTER_BACKGROUND
#include "WorldScene_background.glsl"

#include "WorldScene_camera.glsl"

layout(location = 0) out vec4 FragColor;

void main()
{
    WorldRay ray = WorldFlatCameraRay(gl_FragCoord.xy);
    FragColor = vec4(WorldRayColor(ray), 1.0);
}

#version 450
#pragma shader_stage(fragment)

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_volume.glsl"
#define NPGS_CATALOG_RASTER_BACKGROUND
#include "WorldScene_background.glsl"

#include "WorldScene_camera.glsl"

#ifdef NPGS_WORLD_CAMERA_SKY
#include "WorldScene_state.glsl"
#include "WorldScene_camera_sky.glsl"
#else
layout(location = 0) out vec4 FragColor;
#endif

void main()
{
#ifdef NPGS_WORLD_CAMERA_SKY
    // 出口和重建像素在同一个完整分辨率的 quad 内求天空纹理导数。
    WorldRay ray;
    if (gl_HelperInvocation)
    {
        ray.Momentum = vec4(0.0, 0.0, 1.0, 1.0);
        ray.Status = 0;
        ray.Radiance = ray.Transmittance = vec3(0.0);
        ray.UniverseOffset = ray.EnergySign = 0;
        ray.SpaceSide = 1;
    }
    else
        ray = ReadWorldBackground(WorldRayIndex());
#else
    WorldRay ray = WorldFlatCameraRay(gl_FragCoord.xy);
#endif
    FragColor = vec4(WorldRayColor(ray), 1.0);
}

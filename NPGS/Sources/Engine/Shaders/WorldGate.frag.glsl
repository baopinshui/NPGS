#version 450
#pragma shader_stage(fragment)
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
layout(location = 0) flat in uint GateSampling;
layout(location = 1) flat in float MinimumEntry;
layout(location = 2) flat in vec4 EntrySphere;
layout(location = 3) flat in vec3 EntryVelocity;
layout(location = 0) out vec4 FragColor;
void main()
{
    vec2 pixel = GateSampling == 1u ? 2.0 * floor(gl_FragCoord.xy) + 0.5 : gl_FragCoord.xy;
    WorldRay ray = WorldFlatCameraRay(pixel);
    if (ray.Status != 1) discard;
    float distance = 0.0;
    if (EntrySphere.w > 0.0)
    {
        // 入口只求保守包围球；精确域选择仍由初始化阶段完成。
        vec3 origin = WorldBoost(vec4(ray.Event.xyz - EntrySphere.xyz, 0.0), EntryVelocity).xyz;
        vec3 direction = WorldBoost(-ray.Momentum / abs(ray.Momentum.w), EntryVelocity).xyz;
        vec2 interval;
        if (!WorldSphereInterval(origin, direction, EntrySphere.w, interval)) discard;
        distance = max(0.0, interval.x);
    }
    if (GateSampling == 1u) distance = min(distance, MinimumEntry);
    gl_FragDepth = WorldDepthEncode(distance);
}

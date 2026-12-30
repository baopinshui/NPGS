#version 450
#pragma shader_stage(fragment)

#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_volume.glsl"
#include "WorldScene_surface.glsl"
#include "WorldScene_background.glsl"

#include "WorldScene_camera.glsl"
#include "WorldScene_proxy.glsl"
#include "Common/WorldOrbitDepth.glsl"

layout(location = 0) flat in int SurfaceIndex;
layout(location = 0, index = 0) out vec4 FragColor;
layout(location = 0, index = 1) out vec4 FragTransmission;

void main()
{
    WorldRay ray = WorldFlatCameraRay(gl_FragCoord.xy);
    if (ray.Status != 1)
    {
        discard;
    }
    vec4 direction = -ray.Momentum / length(ray.Momentum.xyz);
    // 直视和透镜出口共用实际内容范围；远处巨星不能受固定追踪距离截断。
    float maximumLow;
    float maximum = WorldContentDistance(ray, maximumLow);
    float proxyDistance = WorldProxyDistance(gl_FragCoord.xy);
    if (proxyDistance < maximum)
    {
        maximum = proxyDistance;
        maximumLow = 0.0;
    }
    if (!(maximum > 0.0)) discard;
    float distance, distanceLow;
    if (!WorldSurfaceIntersection(SurfaceIndex, ray.Event, ray.EventLow, direction, maximum, distance, distanceLow))
    {
        discard;
    }
    // 背景已经按深度分层绘制；当前实例只积分自己的体积。
    vec4 end, endLow;
    WorldLineEvent(ray.Event, ray.EventLow, direction, maximum, end, endLow);
    WorldAddOffset(end, endLow, maximumLow * direction);
    vec4 entry, entryLow;
    WorldLineEvent(ray.Event, ray.EventLow, direction, distance, entry, entryLow);
    WorldAddOffset(entry, entryLow, distanceLow * direction);
    WorldFinishSurface(SurfaceIndex, Scene.CameraEvent, vec4(0.0), entry, entryLow, end, endLow, ray.Momentum, ray);
    gl_FragDepth = WorldDepthEncode(distance);
    if (WorldNeedsOrbitDepth() && all(equal(ray.Transmittance, vec3(0.0))))
    {
        WorldSurface surface = WorldGetSurface(SurfaceIndex);
        if (!WorldSurfaceIsVolume(surface)) WorldStoreOrbitDepth(gl_FragDepth);
        else if (surface.Material == WorldGiantMaterial)
        {
            vec3 localDirection;
            float anchor, anchorLow;
            vec3 origin = WorldSurfaceClosest(surface, Scene.CameraEvent, vec4(0.0), direction,
                localDirection, anchor, anchorLow);
            vec3 roots = SpheroidInterval(origin, localDirection, surface.Radius, surface.ShapeAxis);
            float reference = anchor + (anchorLow + roots.x);
            if (roots.z > 0.0 && reference >= 0.0 && reference <= maximum)
                WorldStoreOrbitDepth(WorldDepthEncode(reference));
        }
    }
    FragColor = vec4(ray.Radiance, 1.0);
    FragTransmission = vec4(ray.Transmittance, 0.0);
    if (Scene.Debug == 7)
    {
        FragColor = vec4(0.0, 0.0, 0.0, 1.0);
        FragTransmission = vec4(0.0);
    }
}

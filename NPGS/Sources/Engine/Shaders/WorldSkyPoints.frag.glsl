#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_unresolved.glsl"
#include "WorldScene_state.glsl"
layout(location = 0) flat in uint SkyImageNode;

void main()
{
    uint pixel = WorldRayIndex();
    // 包围框按完整像素对齐；helper 仍读取同一条带中的真实出口用于差分。
    WorldRay ray = ReadWorldSkyRay(pixel);
    vec3 direction = WorldDirection(-ray.Momentum.xyz);
    vec3 dx = dFdxFine(direction);
    vec3 dy = dFdyFine(direction);
    if (gl_HelperInvocation) return;
    if (Continuation[pixel].Kind != -4) discard;
    WorldSkyArcWidth = LoadOpticalSkyArcWidth(pixel);
    WorldSkyBeam beam = WorldMakeSkyBeam(direction, dx, dy, true, true);
    vec4 relativeEvent = ray.Event, relativeLow = ray.EventLow;
    WorldAddOffset(relativeEvent, relativeLow, -Scene.CameraEvent);
    vec3 origin = relativeEvent.xyz;
    float travel = CatalogDistance(WorldSkyAnchorOffset(origin, relativeLow.xyz));
    float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
    vec3 light = vec3(0.0);
    uint end = WorldSkyHotNode(SkyImageNode).Links.x;
    for (uint index = SkyImageNode; index < end;)
    {
        WorldSkyBounds node = WorldSkyHotNode(index);
        bool descend = WorldSkyBeamNode(index, node, origin, relativeLow.xyz, ((ray.Event.w - Scene.FrameTime) + ray.EventLow.w), travel, beam, shift, light);
        index = descend ? index + 1u : node.Links.x;
    }
    light = WorldSkyEmission(light, ray.UniverseOffset);
    FragColor = vec4(ray.Transmittance * WorldSkyBackgroundLight(light, ray.EnergySign) * pow(shift, 4.0), 0.0);
}

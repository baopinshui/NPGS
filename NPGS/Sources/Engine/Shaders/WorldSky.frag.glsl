#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_unresolved.glsl"
#include "WorldScene_state.glsl"
#include "WorldSkyQueue.glsl"

void main()
{
    uint index = WorldRayIndex();
    if (!gl_HelperInvocation && Continuation[index].Kind == -4) discard;
    // helper 没有 SSBO 槽；边缘差分由有效同分支轴补齐。
    WorldRay ray;
    ray.Momentum = vec4(0.0, 0.0, 1.0, 1.0);
    ray.PathTurn = vec4(0.0);
    ray.Status = -1;
    ray.UniverseOffset = 0;
    ray.SpaceSide = 0;
    ray.FirstObject = 0;
    if (!gl_HelperInvocation) ray = ReadWorldSkyRay(index);
    vec3 direction = WorldDirection(-ray.Momentum.xyz);
    vec3 dx = dFdxFine(direction);
    vec3 dy = dFdyFine(direction);
    vec2 turnGradient = vec2(dFdxFine(ray.PathTurn.w), dFdyFine(ray.PathTurn.w));
    vec4 route = vec4(ray.Status, ray.UniverseOffset, ray.SpaceSide, ray.FirstObject);
    bool validX = all(equal(dFdxFine(route), vec4(0.0)));
    bool validY = all(equal(dFdyFine(route), vec4(0.0)));
    turnGradient = vec2(validX ? turnGradient.x : 0.0, validY ? turnGradient.y : 0.0);
    if (gl_HelperInvocation) return;
    if (Continuation[index].Kind != -2) discard;
    WorldSkyArcWidth = LoadOpticalSkyArcWidth(index);
    WorldSkyBeam beam = WorldMakeSkyBeam(direction, dx, dy, validX, validY);
    if (max(beam.Radius, length(turnGradient)) > 0.02)
    {
        uint slot = atomicAdd(SkyWorkCount, 1u);
        atomicMax(SkyDispatch.x,slot/256u+1u);
        SkyWork[slot] = WorldSkyWork(vec4(dx, uintBitsToFloat(index)),
            vec4(dy, uintBitsToFloat(uint(validX) | (uint(validY) << 1u))), vec4(turnGradient, 0.0, 0.0));
        Continuation[index].Kind = -3;
        FragColor = vec4(ray.Radiance, 1.0);
        return;
    }
    float shift = WorldSkyShift(ray.ObserverEnergy, ray.Momentum.w, ray.EnergySign);
    vec3 light = WorldSkyEmission(WorldSkyBeamLight(ray, beam, shift), ray.UniverseOffset) * pow(shift, 4.0);
    FragColor = vec4(ray.Radiance + ray.Transmittance * WorldSkyBackgroundLight(light, ray.EnergySign), 1.0);
}

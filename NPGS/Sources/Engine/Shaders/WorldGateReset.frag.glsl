#version 450
#pragma shader_stage(fragment)
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_camera.glsl"
#include "WorldScene_state.glsl"
void main()
{
    if (any(greaterThanEqual(gl_FragCoord.xy, Scene.Resolution))) discard;
    uint index = WorldRayIndex();
    vec2 pixel = Tile.Sampling == 1u ? 2.0 * floor(gl_FragCoord.xy) + 0.5 : gl_FragCoord.xy;
    WorldRay ray = WorldFlatCameraRay(pixel);
    Continuation[index].Kind = -1;
    // 天空计算会读取相邻槽的方向和拓扑；被剔除的槽也必须有确定的平直射线。
    StoreOpticalMomentum(index, ray.Momentum);
    StoreOpticalStatus(index, ray.Status);
    StoreOpticalPathTurn(index, vec4(0.0));
    StoreOpticalTopology(index, ivec4(0, 1, 1, 0));
    StoreOpticalFirstObject(index, 0);
    if (Tile.Sampling == 1u) Coarse[index].Route = ivec4(-1);
}

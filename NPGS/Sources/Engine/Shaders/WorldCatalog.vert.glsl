#version 450
#pragma shader_stage(vertex)
#define NPGS_VERTEX_SOURCE
#include "WorldCatalog_buffers.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
#include "WorldSky_data.glsl"
#include "Materials/PlanetLighting.glsl"
#include "Materials/PlanetReflectionQueue.glsl"
layout(push_constant) uniform CatalogLayerArgs { vec4 LayerSphere; vec4 LayerBounds; uint LayerSource; } Layer;
layout(location=1) flat out uint ReflectionSource;
layout(location=2) flat out uint ReflectionSlot;
#include "WorldScene_parameters.glsl"
layout(location = 0) flat out uint CatalogIndex;
void main()
{
    const vec2 corners[6] = vec2[6](vec2(0,0),vec2(1,0),vec2(0,1),vec2(0,1),vec2(1,0),vec2(1,1));
    ReflectionSource=0xffffffffu;
    ReflectionSlot=0xffffffffu;
    if((uint(gl_InstanceIndex)&0x40000000u)!=0u)
    {
        CatalogIndex=Layer.LayerSource;
        uint slot = uint(gl_InstanceIndex) & 0x3fffffffu;
        ReflectionSlot=slot;
        vec4 bounds;
        if (slot == 0x3fffffffu)
            bounds = CatalogWork[CatalogIndex].Bounds;
        else
        {
            ReflectionSource = ReflectionWork[4u * slot + 1u].x;
            bounds = uintBitsToFloat(ReflectionWork[4u * slot]);
        }
        gl_Position=vec4(2,2,0,1);
        if(any(lessThanEqual(bounds.zw,bounds.xy))) return;
        vec2 pixel=mix(bounds.xy,bounds.zw,corners[gl_VertexIndex]);
        gl_Position=vec4(2.0*pixel.x/Scene.Resolution.x-1.0,1.0-2.0*pixel.y/Scene.Resolution.y,0,1);
        return;
    }
    bool direct = (uint(gl_InstanceIndex) & 0x80000000u) != 0u;
    CatalogIndex = direct ? uint(gl_InstanceIndex) & 0x7fffffffu : CatalogWork[uint(gl_InstanceIndex) % CatalogDimensions.z].Indices[uint(gl_InstanceIndex) / CatalogDimensions.z];
    if (direct && (CatalogWork[CatalogIndex].State.Active == 0u || CatalogWork[CatalogIndex].State.Type != 0u))
    {
        gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
        return;
    }
    vec4 bounds = CatalogWork[CatalogIndex].Bounds;
    if (!direct && Layer.LayerSphere.w > 0.0 && uint(gl_InstanceIndex) / CatalogDimensions.z == 1u)
    {
        vec4 layerBounds = Layer.LayerBounds;
        if ((Layer.LayerSource & 0x80000000u) == 0u)
        {
            CatalogDrawState state = CatalogWork[Layer.LayerSource].State;
            if (state.Active == 0u || state.Type != 0u)
            {
                gl_Position = vec4(2,2,0,1);
                return;
            }
            layerBounds = CatalogWork[Layer.LayerSource].Bounds;
        }
        bounds.xy = max(bounds.xy, layerBounds.xy);
        bounds.zw = min(bounds.zw, layerBounds.zw);
        if (any(lessThanEqual(bounds.zw,bounds.xy)))
        {
            gl_Position = vec4(2,2,0,1);
            return;
        }
    }
    vec2 pixel = mix(bounds.xy, bounds.zw, corners[gl_VertexIndex]);
    gl_Position = vec4(2.0 * pixel.x / Scene.Resolution.x - 1.0,
        1.0 - 2.0 * pixel.y / Scene.Resolution.y, 0.0, 1.0);
}

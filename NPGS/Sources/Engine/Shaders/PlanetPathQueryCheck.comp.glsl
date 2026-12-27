#version 450
#pragma shader_stage(compute)
#include "Common/ScaledVector.glsl"
#include "Materials/PlanetAtmosphere.glsl"
#include "Materials/PlanetPathQuery.glsl"
layout(local_size_x=64) in;
layout(push_constant) uniform PlanetPathCheckArgs { uint PlanetIndex; uint Count; } CheckArgs;
struct PathQuery { vec4 RadialAltitude; vec4 DirectionDistance; vec4 Incoming; vec4 Result; };
layout(std430,set=0,binding=43) buffer PathQueries { PathQuery Queries[]; };
void main()
{
    uint index=gl_GlobalInvocationID.x;
    if(index>=CheckArgs.Count) return;
    PlanetPathMedium model=PlanetMakePathMedium(Planets[CheckArgs.PlanetIndex].Surface);
    PathQuery query=Queries[index];
    vec3 result=PlanetPathSegment(model,0u,query.RadialAltitude.xyz,query.RadialAltitude.w,
        query.DirectionDistance.xyz,query.DirectionDistance.w,query.Incoming.xyz,
        vec2(query.Incoming.w,query.Result.w));
    Queries[index].Result=vec4(result,1);
}

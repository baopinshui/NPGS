#version 450
#pragma shader_stage(fragment)
layout(early_fragment_tests) in;

#include "WorldScene_transport.glsl"
#include "WorldScene_state.glsl"

// The resume stage queues only tiles containing a second domain entry.
void main()
{
    if (gl_HelperInvocation) return;
    uint index = WorldRayIndex();
    int domain = Continuation[index].Domain;
    if (domain == 0 || Continuation[index].Kind < 0) return;
    WorldRay ray = ReadWorldRay(index);
    WorldSourceAngularMinimum = LoadOpticalSegmentWidth(index);
    vec4 start = ray.FlatLine.Origin, startLow = ray.FlatLine.OriginLow;
    WorldAddOffset(start, startLow, -0.01 * ray.Momentum / ray.Momentum.w);
    bool stopped = WorldConsumeSegment(start, startLow, ray.Event, ray.EventLow, ray.Momentum, ray);
    WriteWorldRay(index, ray, stopped ? 0 : domain, Continuation[index].DepartedDomain);
}

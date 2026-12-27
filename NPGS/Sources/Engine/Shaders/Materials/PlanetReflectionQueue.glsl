#ifndef NPGS_PLANET_REFLECTION_QUEUE
#define NPGS_PLANET_REFLECTION_QUEUE
// One frame-local queue, rebuilt before each visible reflective layer.
layout(std430, set = 0, binding = 35) buffer PlanetReflectionQueue
{
    uvec4 ReflectionDraw;
    uvec4 ReflectionWork[]; // bounds, source metadata, then camera-relative position high/low; one record per source.
};
#endif

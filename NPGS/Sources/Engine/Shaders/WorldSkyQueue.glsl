#ifndef NPGS_WORLD_SKY_QUEUE
#define NPGS_WORLD_SKY_QUEUE

struct WorldSkyWork
{
    vec4 DxIndex;
    vec4 DyFlags;
    vec4 Turn;
};

layout(std430, set = 0, binding = 13) buffer WorldSkyWorkBuffer
{
    uvec3 SkyDispatch;
    uint SkyWorkCount;
    uvec3 SkyIndependentDispatch;
    uint SkyIndependentCount;
    WorldSkyWork SkyWork[];
};

#endif

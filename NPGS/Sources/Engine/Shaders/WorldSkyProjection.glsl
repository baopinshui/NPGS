#ifndef NPGS_WORLD_SKY_PROJECTION
#define NPGS_WORLD_SKY_PROJECTION

struct WorldSkyImage
{
    vec4 Bounds;
    uvec4 Source;
};

layout(std430, set = 0, binding = 14) buffer WorldSkyProjectionBuffer
{
    uvec4 SkyImageDraw;
    uint SkyImageCount;
    uint SkyPatchCount;
    uint SkyPatchOverflow;
    uint SkyProjectionReserved;
    WorldSkyImage SkyImages[];
};

#endif

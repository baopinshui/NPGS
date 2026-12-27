#ifndef NPGS_WORLD_SKY_NODES
#define NPGS_WORLD_SKY_NODES

struct WorldSkyNode
{
    vec4 Cone;
    vec4 Flux; // RGB 光量；w 为实际材质支持半径，避免全局最大盘扩大每棵子树。
    vec4 Distance;
    uvec4 Links;
    vec4 First[3]; // First[0].w 为子树 max((材质半径 + 轨道包络) / 最近距离)。
    vec4 Second[6]; // 包含有限圆盘的切平面协方差；聚合不再将全部圆源压成点。
};

layout(std430, set = 0, binding = 10) readonly buffer WorldSkyNodes
{
    uvec4 SkyDimensions; // 查询节点数、黑洞树根、源数、所属物理系统的独立子树。
    vec4 SkyAnchorHigh;  // 相机相对锚点，米；w 为每米的世界单位数。
    vec3 SkyAnchorLow;
    uint SkyOwner; // 缓存所属物理系统；0 表示相机缓存。
    vec4 SkySampling;
    WorldSkyNode SkyNodes[];
};

uint WorldSkyOwner()
{
    return SkyOwner;
}

#endif

#ifndef NPGS_WORLD_PROXY
#define NPGS_WORLD_PROXY

layout(std430, set = 1, binding = 16) buffer WorldCoverageBuffer
{
    uvec4 CoverageGrid; // 列数、行数、格尺寸、覆盖位图的 uint 数。
    uint CoverageBits[]; // 位图后是完整分辨率的代理对数深度，前景合成时只读。
};

bool WorldProxyCovered(vec2 pixel)
{
    uvec2 cell = uvec2(pixel) / CoverageGrid.z;
    uint index = cell.y * CoverageGrid.x + cell.x;
    return (CoverageBits[index / 32u] & (1u << (index % 32u))) != 0u;
}

uint WorldProxyIndex(vec2 pixel)
{
    return CoverageGrid.w + uint(pixel.y) * uint(Scene.Resolution.x) + uint(pixel.x);
}

float WorldProxyDepth(vec2 pixel)
{
    // In a frame without transport the descriptor ends after the coverage mask.
    if (uint(CoverageBits.length()) == CoverageGrid.w) return 1.0;
    return uintBitsToFloat(CoverageBits[WorldProxyIndex(pixel)]);
}

float WorldProxyDistance(vec2 pixel)
{
    float depth = WorldProxyDepth(pixel);
    return depth < 1.0 ? WorldDepthDecode(depth) : 1e30;
}

#endif

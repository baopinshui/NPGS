#ifndef NPGS_WORLD_LOCAL_QUEUE
#define NPGS_WORLD_LOCAL_QUEUE

// 四类传播队列共用一份逐块位图；每类每块只登记一次，容量由块数严格限定。
// Queue kinds: 0 Hamilton single, 1 flat segment, 2 binary, 3 separated single.
layout(std430, set = 1, binding = 19) buffer WorldLocalQueueBuffer
{
    uvec4 LocalDraw[4]; // VkDrawIndirectCommand: vertexCount, instanceCount, firstVertex, firstInstance。
    uvec4 LocalRegion; // 当前条带的原点和宽高。
    uvec4 LocalViewport; // 完整 viewport 宽高、全局对齐后的块列数、块容量；列数为零时使用密集绘制。
    uint LocalWork[]; // masks[capacity], indices[4][capacity]。
};

#ifdef NPGS_WORLD_QUEUE_WRITE
void WorldQueueLocal(int kind, uvec2 pixel)
{
    if (kind < 0 || LocalViewport.z == 0u || gl_HelperInvocation) return;
    uvec2 cell = pixel / 8u - LocalRegion.xy / 8u;
    uint block = cell.y * LocalViewport.z + cell.x;
    uint bit = 1u << uint(kind);
    uint previous = atomicOr(LocalWork[block], bit);
    if ((previous & bit) != 0u) return;
    uint slot = atomicAdd(LocalDraw[kind].y, 1u);
    LocalWork[(1u + uint(kind)) * LocalViewport.w + slot] = block;
}

void WorldQueueLocal(int kind)
{
    WorldQueueLocal(kind, uvec2(gl_FragCoord.xy));
}
#endif

#endif

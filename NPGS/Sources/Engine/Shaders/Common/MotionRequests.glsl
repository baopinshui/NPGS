#ifndef NPGS_MOTION_REQUESTS
#define NPGS_MOTION_REQUESTS

#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require
#extension GL_EXT_shader_atomic_int64 : require

struct MotionRequest
{
    uint64_t Identity; // 对象槽32位、时间桶13位、种类3位；0为空。
    uvec2 Range; // 最小时间排序位的补码、最大时间排序位。
};
#ifdef NPGS_MOTION_REQUESTS_READ_ONLY
layout(std430, set = 0, binding = 32) readonly buffer MotionRequests
#else
layout(std430, set = 0, binding = 32) coherent buffer MotionRequests
#endif
{
    uvec4 MotionRequestStatus;
    MotionRequest MotionRequestRanges[];
};

bool MotionFrameComplete() { return MotionRequestStatus.x == 0u; }

#ifndef NPGS_MOTION_REQUESTS_READ_ONLY
void RequestMotionData(uint key, uint kind, float time)
{
    if (kind < 3u)
    {
        if (MotionRequestStatus.x == 0u) atomicOr(MotionRequestStatus.x, 1u);
    }
    else if (MotionRequestStatus.w == 0u) atomicOr(MotionRequestStatus.w, 1u);
    if (isnan(time) || isinf(time))
    {
        atomicOr(MotionRequestStatus.z, 1u);
        return;
    }
    uint bits = floatBitsToUint(time);
    uint ordered = (bits & 0x80000000u) != 0u ? ~bits : bits ^ 0x80000000u;
    // 每个二进制数量级保留 16 个区间；只控制请求合并，不量化查询时间。
    uint bucket = (kind == 1u || kind == 4u) ? bits >> 19u : 0u;
    uint64_t identity = (uint64_t(key) << 16u) | uint64_t((bucket << 3u) | kind);
    uint count = uint(MotionRequestRanges.length());
    // 时间桶在高位；取表掩码前必须将它们混入低位。
    uint hash = (key * 2654435761u) ^ (bucket * 2246822519u) ^ kind;
    hash = (hash ^ (hash >> 16u)) * 0x7feb352du;
    hash = (hash ^ (hash >> 15u)) * 0x846ca68bu;
    hash ^= hash >> 16u;
    uint slot = hash & (count - 1u);
    bool published = false;
    for (uint probe = 0u; probe < min(count, 32u) && !published; ++probe)
    {
        // 完整身份一次发布，竞争失败者直接合并，没有发布中状态或忙等。
        uint64_t found = atomicCompSwap(MotionRequestRanges[slot].Identity, uint64_t(0), identity);
        if (found == uint64_t(0) || found == identity)
        {
            atomicMax(MotionRequestRanges[slot].Range.x, ~ordered);
            atomicMax(MotionRequestRanges[slot].Range.y, ordered);
            published = true;
        }
        slot = (slot + 1u) & (count - 1u);
    }
    // 探测预算耗尽沿用溢出反馈扩容、下一帧重试，不在满表上逐请求扫描容量。
    if (!published) atomicOr(MotionRequestStatus.y, 1u);
}
void RequestMotionTime(uint joint, float time) { RequestMotionData(joint + 1u, 1u, time); }
void RequestObservation(uint slot) { RequestMotionData(slot, 2u, 0.0); }
void TouchObservation(uint slot) { RequestMotionData(slot, 3u, 0.0); }
void TouchMotionTime(uint joint, float time) { RequestMotionData(joint + 1u, 4u, time); }
#endif
#endif

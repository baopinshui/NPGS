#ifndef NPGS_BINARY_STAGE
#define NPGS_BINARY_STAGE
#ifdef __cplusplus
namespace Npgs::World
{
inline int BinaryRepresentation(double timeAfterMerger, double separation, double totalMass, double fade)
#else
int BinaryRepresentation(float timeAfterMerger, float separation, float totalMass, float fade)
#endif
{
    // 表示由本帧物理阶段决定；光路查询仍保留自身的事件时刻。
    if (timeAfterMerger >= 6.0 * fade + 200.0) return 4;
    if (separation > 2.2 * totalMass * fade) return 0;
    return timeAfterMerger >= 0.0 ? 3 : 2;
}
#ifdef __cplusplus
inline double BinaryObservationMemberWeight(double separation, double totalMass, double fade)
#else
float BinaryObservationMemberWeight(float separation, float totalMass, float fade)
#endif
{
    // 淡出作用域接合前完成共同时间基准；远端仍用各自成员。两端 C2 连续。
#ifdef __cplusplus
    double extent = 2.2 * totalMass * fade;
    double u = separation / extent - 1.0;
#else
    float extent = 2.2 * totalMass * fade;
    float u = separation / extent - 1.0;
#endif
    if (u <= 0.0) return 0.0;
    if (u >= 1.0) return 1.0;
    bool upper = u > 0.5;
    if (upper) u = 1.0 - u;
#ifdef __cplusplus
    double weight = u * u * u * (10.0 + u * (-15.0 + 6.0 * u));
#else
    float weight = u * u * u * (10.0 + u * (-15.0 + 6.0 * u));
#endif
    return upper ? 1.0 - weight : weight;
}
#ifdef __cplusplus
}
#endif
#endif

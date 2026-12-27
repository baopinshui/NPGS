// 阶段边界只存单洞局部数据；世界入射状态保留在原有缓冲中。
struct SingleWork
{
    vec4 Event;
    vec4 Covector;
    vec4 Parameters; // 自旋、电荷平方、太阳质量、边界半径。
    vec4 Observer; // 能量、空间侧、ingoing 标志、动画时间。
    vec4 Phase; // 盘、喷流、渐隐半径、热扰动诊断色。
    ivec4 Route; // 活动状态、域、内容能力、宇宙偏移。
    vec4 Radiance;
    vec4 Transmission;
    ivec4 End; // 终态、出射图、宇宙偏移、能量符号。
    vec4 Turn; // 积分前该槽暂存两根屏幕偏振轴的 WP 常数。
};
#ifndef NPGS_SINGLE_FINE_STORAGE
#define NPGS_SINGLE_FINE_STORAGE
layout(std430, set = 1, binding = 42) buffer SingleFineWork { vec4 FineWork[]; };
#endif
layout(std430, set = 1, binding = 43) buffer SingleCoarseWork { vec4 CoarseWork[]; };

bool SingleCoarse() { return (Tile.Sampling & 7u) == 1u; }
bool SingleExisting() { return (Tile.Sampling & 8u) != 0u; }
vec4 ReadSingleField(uint index, uint field)
{
    if (SingleCoarse()) return CoarseWork[field * (CoarseWork.length() / 7u) + index];
    return FineWork[field * (FineWork.length() / 7u) + index];
}
void StoreSingleField(uint index, uint field, vec4 value)
{
    if (SingleCoarse()) CoarseWork[field * (CoarseWork.length() / 7u) + index] = value;
    else FineWork[field * (FineWork.length() / 7u) + index] = value;
}
ivec4 ReadSingleRoute(uint index) { return floatBitsToInt(ReadSingleField(index, 5u)); }
void StoreSingleRoute(uint index, ivec4 route) { StoreSingleField(index, 5u, intBitsToFloat(route)); }
SingleWork ReadSingleWork(uint index)
{
    SingleWork work;
    work.Event = ReadSingleField(index, 0u);
    work.Covector = ReadSingleField(index, 1u);
    work.Parameters = ReadSingleField(index, 2u);
    work.Observer = ReadSingleField(index, 3u);
    work.Phase = ReadSingleField(index, 4u);
    work.Route = floatBitsToInt(ReadSingleField(index, 5u));
    work.Radiance = ReadSingleField(index, 3u);
    work.Transmission = vec4(ReadSingleField(index, 2u).w);
    work.End = floatBitsToInt(ReadSingleField(index, 4u));
    work.Turn = ReadSingleField(index, 6u);
    return work;
}
void ReadSingleOptics(SingleWork work, inout BlackHoleRay ray)
{
    if (!SingleHoleOptics) return;
    ray.Debug = WorldSingleDebug();
    if (ray.Debug == 1)
        ray.AccumColor.rgb = WorldSingleOverlayScale() * unpackUnorm4x8(floatBitsToUint(work.Phase.w)).rgb;
    ray.Observation.Polarization = WorldSinglePolarization();
    if (ray.Observation.Polarization != 0)
    {
        ray.PolarizationX = work.Turn.xy;
        ray.PolarizationY = work.Turn.zw;
    }
}

void StoreSingleInput(uint index, SingleWork work)
{
    StoreSingleField(index, 0u, work.Event);
    StoreSingleField(index, 1u, work.Covector);
    StoreSingleField(index, 2u, work.Parameters);
    StoreSingleField(index, 3u, work.Observer);
    StoreSingleField(index, 4u, work.Phase);
    StoreSingleField(index, 5u, intBitsToFloat(work.Route));
}
void StoreSingleOutput(uint index, SingleWork work)
{
    StoreSingleField(index, 0u, work.Event);
    StoreSingleField(index, 1u, work.Covector);
    // 输入的观者/相位在积分结束后已消费；原地交给辐射与终态，几何参数只保留 x/y。
    StoreSingleField(index, 3u, work.Radiance);
    if (SingleCoarse()) CoarseWork[2u * (CoarseWork.length() / 7u) + index].w = work.Transmission.x;
    else FineWork[2u * (FineWork.length() / 7u) + index].w = work.Transmission.x;
    StoreSingleField(index, 4u, intBitsToFloat(work.End));
    StoreSingleField(index, 6u, work.Turn);
}
WorldRay SingleIncoming(uint index)
{
    if (SingleExisting()) return ReadWorldRay(index);
    vec2 pixel = (SingleCoarse() ? 2.0 : 1.0) * floor(gl_FragCoord.xy) + 0.5;
    WorldRay ray = WorldInitialRay(pixel);
    if (ray.Status == 1 && ray.FirstObject == 0) ray.FirstObject = Scene.CameraDomain;
    return ray;
}
void SingleToLocal(int domain, inout WorldRay ray)
{
    ResetPhotonFilter();
    TransportDomain = domain;
    WorldBindDomainRay(domain, ray);
    SetWorldBlackHoleChart(domain, ray.Event, ray.EventLow);
    ray.Event = TransportToLocal * WorldDifference(ray.Event, ray.EventLow, TransportReference, TransportReferenceLow);
    ray.EventLow = vec4(0.0);
    ray.Momentum = TransportToLocal * ray.Momentum;
    ray.FlatLine.Origin = TransportToLocal * WorldDifference(ray.FlatLine.Origin, ray.FlatLine.OriginLow, TransportReference, TransportReferenceLow);
    ray.FlatLine.OriginLow = vec4(0.0);
    ray.FlatLine.Momentum = TransportToLocal * ray.FlatLine.Momentum;
}
void SingleToWorld(inout WorldRay ray)
{
    ResetPhotonFilter();
    vec4 localExit = TransportToWorld * ray.Event;
    ray.Event = TransportReference;
    ray.EventLow = TransportReferenceLow;
    WorldAddOffset(ray.Event, ray.EventLow, localExit);
    ray.Momentum = TransportToWorld * ray.Momentum;
    vec4 localOrigin = TransportToWorld * ray.FlatLine.Origin;
    ray.FlatLine.Origin = TransportReference;
    ray.FlatLine.OriginLow = TransportReferenceLow;
    WorldAddOffset(ray.FlatLine.Origin, ray.FlatLine.OriginLow, localOrigin);
    ray.FlatLine.Momentum = TransportToWorld * ray.FlatLine.Momentum;
    if (ray.FlatLine.Valid && ray.Status == 1)
    {
        ray.Momentum = ray.FlatLine.Momentum;
    }
    TransportReference = vec4(0.0);
    TransportReferenceLow = vec4(0.0);
    TransportToLocal = mat4(1.0);
    TransportToWorld = mat4(1.0);
    TransportLocal = false;
}

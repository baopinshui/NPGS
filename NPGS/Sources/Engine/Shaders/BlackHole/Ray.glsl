#ifndef NPGS_BLACK_HOLE_RAY
#define NPGS_BLACK_HOLE_RAY

// 与协变动量采用同一尺度。RayW/RayDr 是相机适配层消去相消误差后的
// 可选初态读出，并非另一套需要输运的相机标架。
struct RayObservation
{
    float Energy;
    bool RayReady;
    vec3 RayW;
    float RayDr;
    bool SignedFrequency;
    int Polarization;
};

// 每次传播显式设置；仅供旧材质的无额外参数接口读取。
RayObservation TransportObservation;

bool UsesSignedRayEnergy()
{
    return TransportObservation.SignedFrequency;
}

int RayPolarization()
{
    return TransportObservation.Polarization;
}

struct BlackHoleRay
{
    vec4 Event;             // 物体 KS 图，xyz,t；长度 Rs、时间 Rs/c。
    vec4 Covector;          // 同一图内的 P_mu，不归一化空间分量。
    RayObservation Observation;
    vec4 AccumColor;        // 已累积的预乘辐射和不透明度。
    vec2 PolarizationX;     // 两根屏幕偏振轴的 Walker-Penrose 常数。
    vec2 PolarizationY;
    float DiskPhase;
    float JetPhase;
    float Side;
    bool Outgoing;
    bool Active;
    bool Sky;
    vec3 FallbackDirection; // 未入域/无有效初态时的兼容背景方向。
    bool CorrectInitialNull;
    float TerminationRadius;
    bool HasTerminationRadius;
    bool DeferredCapture;
    float BoundaryRadius;  // 0 沿用独立演示的包围球；场景入口传实际物体边界。
    float FadeRadius;      // 0 使用包围球；额外平直外壳不延长引力淡出。
    bool Materials;
    int Extension;
    int Grid;
    int Debug;
};

// 非相机调用者从实际入射事件开始；特殊延拓和偏振状态可在此基础上设置。
BlackHoleRay MakeBlackHoleRay(vec4 event, vec4 covector, float observerEnergy,
                             float side, bool outgoing)
{
    BlackHoleRay ray;
    ray.Event = event;
    ray.Covector = covector;
    ray.Observation.Energy = observerEnergy;
    ray.Observation.RayReady = false;
    ray.Observation.RayW = vec3(0.0);
    ray.Observation.RayDr = 0.0;
    ray.Observation.SignedFrequency = true;
    ray.Observation.Polarization = 0;
    ray.AccumColor = vec4(0.0);
    ray.PolarizationX = vec2(0.0);
    ray.PolarizationY = vec2(0.0);
    ray.DiskPhase = 0.5;
    ray.JetPhase = 0.5;
    ray.Side = side;
    ray.Outgoing = outgoing;
    ray.Active = true;
    ray.Sky = true;
    ray.FallbackDirection = vec3(0.0);
    ray.CorrectInitialNull = false;
    ray.TerminationRadius = -1.0;
    ray.HasTerminationRadius = false;
    ray.DeferredCapture = false;
    ray.BoundaryRadius = 0.0;
    ray.FadeRadius = 0.0;
    ray.Materials = true;
    ray.Extension = 0;
    ray.Grid = 0;
    ray.Debug = 0;
    return ray;
}

const int BH_EXITED = 1;
const int BH_BACKGROUND = 2; // 仅终端天空显示，不允许恢复世界传播。
const int BH_CAPTURED = 0;
const int BH_OPAQUE = 3;
const int BH_EXHAUSTED = -1;
const int BH_INVALID_NULL = -2;
const int BH_FAILED = -4;
const int BH_UNSUPPORTED = -5;
const int BH_TIME_REVERSED = -6; // 双洞正常区的时间方向与入口相反。

// 三种传播共用必要出口信息；不包含相机、天空采样或球外搜索缓存。
struct BlackHoleResult
{
    vec4 Event;
    vec4 Covector;
    vec4 AccumColor;
    float Side;
    bool Outgoing;
    int UniverseOffset;
    int EnergySign;
    int End;
};

BlackHoleResult MakeBlackHoleResult(BlackHoleRay ray, int end)
{
    return BlackHoleResult(ray.Event, ray.Covector, ray.AccumColor, ray.Side,
        ray.Outgoing, 0, 1, end);
}

#endif

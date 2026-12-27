#pragma once

namespace Npgs { struct FSceneSnapshotAccess; }

#include "WorldSceneGpu.h"
#include "GeodesicCamera.h"
#include <array>

namespace Npgs::World
{
// GPU 时钟以本帧相机事件为参考；物理常量和大相位在 CPU 准备。
void PrepareBinaryReference(TWorldDomain<float>& Object, const TWorldDomain<double>& Source,
                            double ReferenceTime, const FConicHistory& History);

struct FWorldMetric
{
    glm::dmat4 Inverse{1.0};
    glm::dmat4 Covariant{1.0};
    std::array<glm::dmat4, 4> InverseDerivative{};
    double NearestRing = 1.0e30;
    int Domain = 0;
    bool Valid = true;
    bool Ready = true;
    bool DynamicField = false;
    double DynamicStep = 0.0; // 场景单位下实际参与叠加的双洞质量尺度。
};

// 坐标使用场景原点、参考 Rs 与 Rs/c；全局位置只在接口处做 double 平移。
FWorldMetric EvaluateWorldMetric(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                                bool CompleteDerivatives = false, bool ApproximateBinary = false,
                                glm::dmat4* Field = nullptr);
// 单洞按共动淡出椭球；一个双洞对象按质心含时大球。与局部场强是否为零分开。
double EvaluateWorldDomainClearance(const FWorldSceneCpu& Parameters, const glm::dvec4& Event, int Domain);
int LocateWorldDomain(const FWorldSceneCpu& Parameters, const glm::dvec4& Event);
// SpatialSeeds 为世界系欧氏正交单位种子，按列顺序正交化；输出以该系方向分量驱动镜头。
bool BuildWorldObserver(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                        const glm::dvec4& Velocity, FWorldObserver& Observer,
                        const glm::dmat3& SpatialSeeds = glm::dmat3(1.0));

// 绕转种子在目标瞬时共动系定义，先整体 Lorentz 换系，再按当地度规正交化。
bool BuildWorldOrbitObserver(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                            const glm::dvec3& ReferenceBeta, FWorldObserver& Observer,
                            const glm::dmat3& SpatialSeeds);

glm::dmat4 ComposeWorldLens(const FWorldObserver& Observer, const glm::dquat& Orientation);
FWorldObserver ComposeWorldObserver(const FWorldObserver& Observer, const glm::dquat& Orientation);

// 自由导航沿等全局时间切片的类时辅助标架移动；实际切向只决定成像。
class FWorldFreeFrame
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    FWorldObserver Observer;
    bool Initialized = false;

    void Inherit(const FWorldObserver& Source);
    bool SetKerrObserver(const FWorldEvent& Event, const glm::dvec4& Direction,
                         const glm::dvec3& Null, double F);
    bool SetBinaryObserver(const FWorldSceneCpu& Parameters, const FWorldEvent& Event,
                           const glm::dvec4& Direction);
    bool Advance(const FWorldSceneCpu& Parameters, const FWorldEvent& Event,
                 const glm::dvec4& Direction, double LengthUnit, double TimeUnit,
                 const glm::dvec3& Origin, double Epoch);
    glm::dvec3 NavigationDisplacement(const glm::dvec3& Input) const;
    FWorldObserver View(const glm::dquat& Orientation) const;
    glm::dmat3 LensRotation(const glm::dquat& Orientation) const;
    bool AlignNavigation(const FWorldMetric& Metric);

private:
    glm::dmat4 _Anchor{glm::dvec4(0, 0, 0, 1), glm::dvec4(1, 0, 0, 0),
                       glm::dvec4(0, 1, 0, 0), glm::dvec4(0, 0, 1, 0)};
    glm::dmat3 _OpticalBasis{1.0};
    bool SetOpticalFrame(const FWorldEvent& Event, const glm::dvec4& Direction,
                         double Time, const glm::dvec3& Space);
    void RestoreNavigationAxes();
    bool BuildOptics(const FWorldMetric& Metric, const glm::dvec4& Direction);
};

bool ConfigureWorldGeometry(FGeodesicCamera& Camera, const FWorldSceneCpu& Parameters,
    bool RebindObserver = false);
void RebaseWorldGeometryTime(FGeodesicCamera& Camera, double Offset);
FWorldObserver ReadWorldGeodesic(const FGeodesicCamera& Camera, const FWorldScene& Scene);
}

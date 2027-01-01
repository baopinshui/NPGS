#pragma once

namespace Npgs { struct FSceneSnapshotAccess; }

#include <cstdint>
#include <array>
#include <functional>
#include <optional>
#include <string>
#include <vector>

#include <glm/glm.hpp>
#include <glm/gtc/quaternion.hpp>
#include "StellarCatalog.h"
#include "ConicSettings.h"
#include "ConicExamples.h"

namespace Npgs::World
{
constexpr double SpeedOfLight = 299792458.0;
using FObjectId = std::uint32_t;
constexpr FObjectId NoObject = 0;
constexpr FObjectId FlybyId = 1;
constexpr FObjectId PrimaryId = 2;
constexpr FObjectId SecondaryId = 3;
constexpr FObjectId PairId = 4;
constexpr FObjectId CloudId = 5;
constexpr FObjectId StaticSurfaceId = 6;
constexpr FObjectId MovingSurfaceId = 7;

enum class EObjectKind
{
    SingleBlackHole,
    BinaryBlackHole,
    RedCloud,
    OpaqueSphere
};

enum class EFlatMaterial : int { Opaque, Giant, Nebula, Photosphere, DenseStar, DiffuseSurface };

enum class EObjectMotion { Inertial, Catalog, Binary };

struct FBinaryObjectData
{
    double PrimaryMass = 0.5, SecondaryMass = 0.5;
    glm::dvec3 PrimarySpin{0.0, 0.15, 0.0}, SecondarySpin{0.0, 0.15, 0.0};
    double PrimaryCharge = 0.0, SecondaryCharge = 0.0;
    double Separation = 8.0;
    std::array<FObjectId, 2> Members{};
    glm::ivec2 Methods{SeparatedMethod}, Contents{1};
    FConicSettings Conic;
};

enum class EPairStage
{
    Separate,
    Joining,
    Binary,
    Settling,
    Remnant
};

struct FWorldEvent
{
    glm::dvec3 PositionMeters{0.0};
    double TimeSeconds = 0.0;
};

struct FOrbitSurface
{
    double Radius = 0.0;
    double PolarRatio = 1.0;
    glm::dvec3 Axis{0.0, 1.0, 0.0};
    std::function<double(const glm::dvec3&)> RelativeHeight;
};

struct FWorldMotion
{
    glm::dvec3 PositionMeters{0.0};
    glm::dvec3 VelocityMetersPerSecond{0.0};
};

// 交互层级独立于引力域的单洞/双洞表示；Parent 指向系统质心。
struct FSelectionNode
{
    FObjectId Id = NoObject;
    FObjectId Parent = NoObject;
    std::string Name;
    EObjectKind Kind = EObjectKind::SingleBlackHole;
    FWorldMotion Motion;
    double RadiusMeters = 0.0;
    double PickRadiusMeters = 0.0;
    bool IsSystem = false;
    bool Selectable = true;
};

const FSelectionNode* FindSelectionNode(const std::vector<FSelectionNode>& Nodes, FObjectId Id);
FObjectId ResolveSelection(const std::vector<FSelectionNode>& Nodes, FObjectId Id,
                           const glm::dvec3& CameraPosition, double DistanceFactor = 8.0);

struct FWorldObject
{
    FObjectId Id = NoObject;
    FObjectId Parent = NoObject;
    std::string Name;
    EObjectKind Kind = EObjectKind::SingleBlackHole;
    FWorldMotion Motion;
    glm::dquat WorldFromLocal{1.0, 0.0, 0.0, 0.0};
    double LengthUnitMeters = 1.0;
    double FadeRadiusMeters = 0.0;
    double QueryRadiusMeters = 0.0;
    double BinaryWeight = 0.0;
    double RemnantWeight = 0.0;
    glm::dvec3 Emission{0.0};
    double ExtinctionPerMeter = 0.0;
    double Temperature = 0.0;
    double Density = 1e-4;
    EFlatMaterial Material = EFlatMaterial::Opaque;
    double Mass = 0.0;
    glm::dvec3 Spin{0.0};
    double Charge = 0.0;
    double MagneticCharge = 0.0;
    bool ImaginaryCharges = false;
    double ChargeSquared() const
    {
        double Square = Charge * Charge + MagneticCharge * MagneticCharge;
        return ImaginaryCharges ? -Square : Square;
    }
    int Method = SeparatedMethod, Content = 1;
    int Member = 0;
    bool BinaryMember = false;
    FBinaryObjectData Binary;
    FConicHistory History; // 派生对象持有目录历史，物理编辑仍通过目录。
    double EpochSeconds = 0.0;
    double ObservationTimeSeconds = 0.0; // 派生读出：所选系统基准相对物理历元。
    glm::dvec3 SystemCenterMeters{0.0};
    glm::dvec3 ObservationOffsetMeters{0.0}; // 观测基准相对系统固定原点，世界轴。
    bool ObservationReady = true;
    FObjectId MotionSource = NoObject;
    double CoordinateUnitMeters = 1.0;
    bool Enabled = true;
};

// 数据来源只构造描述；运动、表示选择和交互读取同一对象描述。
struct FWorldObjectDefinition
{
    FWorldObject Object;
    EObjectMotion Motion = EObjectMotion::Inertial;
    double LengthUnitMeters = 1.0;
};

void AppendSceneObjects(FStellarCatalog& Catalog, const std::vector<FWorldObjectDefinition>& Objects,
    const FPosition& Origin, const FInstant& Reference);

struct FSceneSnapshot
{
    bool Ready = true;
    double FrameTimeSeconds = 0.0;
    double EventTimeSeconds = 0.0;
    EPairStage PairStage = EPairStage::Separate;
    std::vector<FWorldObject> Objects;
    std::vector<FSelectionNode> Nodes;
    FWorldMotion Primary;
    FWorldMotion Secondary;
};

struct FTestSceneParameters
{
    glm::dvec3 OriginMeters{0.0};
    double EpochSeconds = 0.0;
    double HoleRadiusMeters = 1.0e9;
    double FadeRadiusRs = 501.0;
    double InitialSeparationRs = 8.0;
    FConicSettings Conic;
    double JoiningSeparationRs = 1200.0;
    double JoinBegin = 0.0;
    double JoinEnd = 0.0;
    double MergeEnd = 320.0;
    double SettleEnd = 3526.0;
    double AngularRate = 0.0; // 旧导出布局兼容字段；轨道由原双洞公式决定。
    double FlybyBeta = 0.7;
    glm::dvec3 FlybyPosition{-4000.0, 4000.0, -1000.0};
    double FlybyMass = 0.25;
    double FlybySpin = 0.3;
    double PrimaryMass = 0.5;
    double SecondaryMass = 0.5;
    double PrimarySpin = 0.3;
    double SecondarySpin = 0.3;
    double PrimaryCharge = 0.0; // 带符号的 Q/M。
    double SecondaryCharge = 0.0;
    double CloudRadius = 600.0;
    double CloudOpticalDepth = 1.0;
    double CloudBrightness = 1.0;
    std::array<double, 2> SurfaceRadius{80.0, 50.0};
    std::array<double, 2> SurfaceBeta{0.0, 0.2};
    std::array<double, 2> SurfaceBrightness{1.0, 1.0};
    std::array<double, 2> SurfaceTemperature{6500.0, 3500.0};
    std::array<double, 2> SurfaceDensity{1e-4, 1e-4};
    std::array<glm::dvec3, 2> SurfacePosition{glm::dvec3(1400.0, 50.0, -1000.0), glm::dvec3(-1000.0, 300.0, 2500.0)};
    glm::dquat PairOrientation{1.0, 0.0, 0.0, 0.0};
    bool EnableSurfaceTest = false;
    bool SingleOnly = false;
    bool SingleSurface = false;
    glm::ivec4 SingleMethods{SeparatedMethod};
    glm::ivec4 SingleContent{1};
};

struct FEditableParameter
{
    std::string Key;
    std::string Label;
    double Value;
    double Minimum;
    double Maximum;
    bool Logarithmic = false;
    bool ClampInput = true;
    std::vector<std::string> Choices;
};

struct FShowcaseSite
{
    FPosition Center;
    double ClearanceMeters = 0.0;
};
std::vector<FShowcaseSite> FindShowcaseSites(const FStellarCatalog& Catalog, double FadeRadiusRs, std::size_t Count = 9);
glm::dquat ShowcaseOrientation(FObjectId Id);

struct FWorldBookmark
{
    std::string Name;
    FObjectId Target = NoObject;
    FObjectId Companion = NoObject;
    double ViewDistance = 40.0;
    float Fov = 60.0f;
};

// 当前帧决定表示类型，事件时间决定该表示内的位置；不回溯切换历史。
// 场景天体与场查询共用原双洞的准圆旋近模型。
class FWorldScene
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    explicit FWorldScene(const FTestSceneParameters& Parameters = {});

    bool FilterBinaryOrbit = true; // 旋近双洞的远区轨道按空间尺度平滑。

    FSceneSnapshot Evaluate(double FrameTimeSeconds, double EventTimeSeconds) const;
    std::optional<FWorldMotion> FindTarget(FObjectId Id, double FrameTimeSeconds) const;
    FOrbitSurface OrbitSurface(FObjectId Id, FInstant SurfaceTime) const;
    std::optional<FPosition> GlobalTargetPosition(FObjectId Id, double FrameTimeSeconds) const;
    std::vector<FSelectionNode> SelectionNodes(double FrameTimeSeconds, double EventTimeSeconds) const;
    FObjectId Pick(const glm::dvec3& OriginMeters, const glm::dvec3& Direction,
                   double FrameTimeSeconds, double MinimumAngleRadians = 0.0) const;
    std::vector<FSelectionNode> SelectionNodes(double FrameTimeSeconds, double EventTimeSeconds, FObjectId OnlyId) const;
    void UpdateCameraDomain(const FWorldEvent& Camera);
    void SetCatalog(FStellarCatalog* Catalog, const FPosition& Origin, FObjectId ActiveBlackHole);
    void SetShowcase(const FPosition& Origin, bool Binary, double GiantDiameterRadians, double HoleRadiusMeters = 1e8,
                     const FConicExample* Orbit = nullptr);
    std::vector<FWorldObjectDefinition> DescribeObjects() const;
    std::vector<FWorldObjectDefinition> DefinitionsForObject(FObjectId Id) const;
    void SetTimeReference(const FInstant& Reference) { _TimeReference = Reference; }
    void SetCatalogRegion(FStellarCatalog* Catalog, const FPosition& Origin, double UnitMeters)
    {
        _Catalog=Catalog;
        _GlobalOrigin=Origin;
        _Parameters.HoleRadiusMeters=UnitMeters;
        _Parameters.OriginMeters=glm::dvec3(0.0);
        SetObjects({});
    }
    void SetObjects(std::vector<FWorldObjectDefinition> Objects);
    // 目录属于世界，独立于当前采用哪个天体的局部引力表示。
    const FStellarCatalog* Catalog() const { return _Catalog; }
    const FPosition& GlobalOrigin() const { return _GlobalOrigin; }
    FObjectId ActiveBlackHole() const { return _ActiveBlackHole; }
    const FTestSceneParameters& GetParameters() const { return _Parameters; }
    double TimeUnitSeconds() const;
    void SetMaterialBoundary(double RadiusRs);
    void SetSinglePolicy(FObjectId Id, int Method, int Content);
    void SetSurfaceTestEnabled(bool Enabled);
    // 驻留场源的无量纲荷参数，按对象绑定，不随选中目标或镜头改变。
    void SetCompactCharges(FObjectId Id, double Electric, double Magnetic, bool Imaginary)
    {
        _CompactCharges = {Id, Electric, Magnetic, Imaginary};
    }
    std::vector<FEditableParameter> EditableParameters(FObjectId Id) const;
    bool SetParameter(FObjectId Id, const std::string& Key, double Value);
    bool SetObjectEpoch(FObjectId Id, double EpochSeconds);

private:
    std::vector<FWorldObjectDefinition> DescribeLocalObjects() const;
    FSceneSnapshot EvaluateObjects(const std::vector<FWorldObjectDefinition>& Objects,
        double FrameTimeSeconds, double EventTimeSeconds) const;
    bool StoreJointDefinition(const FWorldObjectDefinition& Definition);
    struct
    {
        FObjectId Id = NoObject;
        double Electric = 0.0, Magnetic = 0.0;
        bool Imaginary = false;
    } _CompactCharges;
    FInstant _TimeReference;
    FTestSceneParameters _Parameters;
    FStellarCatalog* _Catalog = nullptr;
    FPosition _GlobalOrigin;
    FObjectId _ActiveBlackHole = 0;
    std::optional<std::vector<FWorldObjectDefinition>> _Objects;
};

// 匀速、固定朝向局部系的参考实现。局部事件为 (xyz/L, ct/L)，动量不作单位缩放。
struct FInertialTransform
{
    FWorldEvent Reference;
    glm::dvec3 VelocityMetersPerSecond{0.0};
    glm::dquat WorldFromLocal{1.0, 0.0, 0.0, 0.0};
    double LengthUnitMeters = 1.0;

    bool IsValid() const;
    glm::dvec4 ToLocalEvent(const FWorldEvent& Event) const;
    FWorldEvent ToWorldEvent(const glm::dvec4& Event) const;
    glm::dvec3 PositionAtWorldTime(const glm::dvec3& LocalPosition, double TimeSeconds) const;
    glm::dvec4 ToLocalMomentum(const glm::dvec4& Momentum) const;
    glm::dvec4 ToWorldMomentum(const glm::dvec4& Momentum) const;
};

struct FWorldObserver
{
    FWorldEvent Event;
    bool Ready = true;
    glm::dmat4 Frame{glm::dvec4(0.0, 0.0, 0.0, 1.0), glm::dvec4(1.0, 0.0, 0.0, 0.0),
                     glm::dvec4(0.0, 1.0, 0.0, 0.0), glm::dvec4(0.0, 0.0, 1.0, 0.0)};
    // 按列存 U,e1,e2,e3，四维分量 xyz,ct。
    int CausalSign = -1;
    double OpticalScale = 1.0; // Frame 可共乘有限尺度；接收能量必须采用同一尺度。
    glm::dmat4 Carrier{glm::dvec4(0, 0, 0, 1), glm::dvec4(1, 0, 0, 0),
                       glm::dvec4(0, 1, 0, 0), glm::dvec4(0, 0, 1, 0)};
    bool HasCarrier = false; // 类光光学列退化时仍保留可继承的非退化载体。
    // 自由导航的解析光线分解：辅助标架的 n±h、横轴、镜头旋转及 boost 系数。
    glm::dmat4 RayBasis{0.0};
    glm::dmat4 RayRotation{1.0};
    glm::dvec4 RayBoost{0.0};
};

struct FLocalObserver
{
    glm::dvec4 Event{0.0};
    glm::dmat4 Frame{glm::dvec4(0.0, 0.0, 0.0, 1.0), glm::dvec4(1.0, 0.0, 0.0, 0.0),
                     glm::dvec4(0.0, 1.0, 0.0, 0.0), glm::dvec4(0.0, 0.0, 1.0, 0.0)};
    int CausalSign = -1;
    double OpticalScale = 1.0;
    glm::dmat4 Carrier{1.0};
    bool HasCarrier = false;
};

struct FBoundaryCrossing
{
    double ParameterMeters = 0.0;
    bool Entering = false;
};

// 沿 Tangent 查询正参数交点；反向积分由调用者反转 Tangent，类空时间分量不必为正。
std::optional<FBoundaryCrossing> FindInertialBoundary(const FInertialTransform& Transform,
    double RadiusMeters, const FWorldEvent& Event, const glm::dvec4& Tangent, double MinimumParameterMeters);
// 全局等 t 面为圆球的调度外包边界；不同于上面的共动系球形物理边界。
std::optional<FBoundaryCrossing> FindWorldSphereBoundary(const FInertialTransform& Transform,
    double RadiusMeters, const FWorldEvent& Event, const glm::dvec4& Tangent, double MinimumParameterMeters);
FLocalObserver ToLocalObserver(const FInertialTransform& Transform, const FWorldObserver& Observer);
FWorldObserver ToWorldObserver(const FInertialTransform& Transform, const FLocalObserver& Observer);
void AdvanceFlatObserver(FWorldObserver& Observer, double ParameterMeters);

// 参数为向过去追光的世界距离 s：X(s)=X0-s*P/P.w，P 为未来指向零四动量。
std::optional<double> IntersectMovingSphere(const FInertialTransform& Transform,
                                          double RadiusMeters, const FWorldEvent& Event,
                                          const glm::dvec4& Momentum, double MinimumDistanceMeters);

glm::dvec3 CameraRelativePosition(const glm::dvec3& ObjectMeters, const glm::dvec3& CameraMeters);
double MinkowskiNorm(const glm::dvec4& Vector);
}

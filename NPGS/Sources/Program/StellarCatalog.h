#pragma once

#include <map>
#include <tuple>
#include "CatalogSystemPhotometry.h"
#include "CatalogPersistentData.h"

namespace Npgs { struct FSceneSnapshotAccess; }

#include "WorldCoordinates.h"
#include "Engine/Core/Math/NumericConstants.h"
#include <vector>
#include <span>
#include <stdexcept>
#include <future>
#include <filesystem>
#include <array>
#include <memory>
#include <deque>
#include <utility>
#include <unordered_map>
#include <unordered_set>
#include "WorldMaterial.h"
#include "DenseSurfaceParameters.h"
#include "StarSurface.h"
#include "PlanetSurface.h"
#include "StellarSystems.h"
#include "Observation.h"
#include "WorldGuides.h"
#include "AnimationClock.h"
#include <glm/glm.hpp>

namespace Npgs::World
{
enum class EStellarAppearance : std::uint32_t { Disk, Giant, BlackHole, NeutronStar, Aggregate, Planet };

inline bool HasCompactSpacetime(EStellarAppearance Appearance)
{
    return Appearance == EStellarAppearance::BlackHole || Appearance == EStellarAppearance::NeutronStar;
}

inline int CompactMethod(EStellarAppearance Appearance)
{
    return Appearance == EStellarAppearance::BlackHole ? SeparatedMethod : HamiltonMethod;
}

struct FCatalogStar
{
    std::uint32_t Id = 0;
    FPosition Position;
    double MassKg = 0.0;
    double RadiusMeters = 0.0;
    double AgeYears = 0.0;
    float Temperature = 0.0f;
    float Spin = 0.0f; // 黑洞为 a*，普通恒星及生成器中子星为自转周期（s）。
    glm::vec3 SpinAxis{0.0f, 0.0f, 1.0f}; // 生成器自转轴，世界轴方向。
    float FeH = 0.0f;
    int EvolutionPhase = 0;
    EStellarAppearance Appearance = EStellarAppearance::Disk;
    glm::vec3 Radiance{0.0f};
    double VisualIntensity = 0.0; // CIE Y 辐亮度乘投影面积；除距离平方得到接收光量。
    std::uint32_t System = 0, ParentId = 0, Motion = 0;
    double OrbitBound = 0.0;
    double PlanetaryBound = 0.0;
    float KerrSpin = 0.0f; // 中子星外场的 a*；表面转速由同一 Kerr 参数确定。
    float Oblateness = 0.0f; // 普通恒星扁率，来自生成器。
};

inline glm::vec4 CatalogShapeAxis(const FCatalogStar& Star)
{
    float F = (Star.Appearance == EStellarAppearance::Disk || Star.Appearance == EStellarAppearance::Planet) ? Star.Oblateness : 0.0f;
    if (!(F >= 0.0f && F < 1.0f)) throw std::runtime_error("Invalid stellar oblateness");
    double AxisSquare = glm::dot(glm::dvec3(Star.SpinAxis), glm::dvec3(Star.SpinAxis));
    if (F != 0.0f && !(AxisSquare > 0.0)) throw std::runtime_error("Oblate star requires a spin axis");
    return glm::vec4(Star.SpinAxis, F != 0.0f ? float(F / ((1.0 - F) * AxisSquare)) : 0.0f);
}

inline double CatalogProjectedRatio(const FCatalogStar& Star, const glm::dvec3& Direction)
{
    if ((Star.Appearance != EStellarAppearance::Disk && Star.Appearance != EStellarAppearance::Planet) || Star.Oblateness == 0.0f) return 1.0;
    double Polar = 1.0 - Star.Oblateness;
    auto Axis = glm::normalize(glm::dvec3(Star.SpinAxis));
    double Cosine = glm::dot(Direction, Axis);
    return std::sqrt(Polar * Polar + (1.0 - Polar * Polar) * Cosine * Cosine);
}

inline double CompactGravityRadius(const FCatalogStar& Star)
{
    return 2953.339382 * Star.MassKg / kSolarMass;
}

inline float CompactSpacetimeSpin(const FCatalogStar& Star)
{
    return Star.Appearance == EStellarAppearance::NeutronStar ? Star.KerrSpin : Star.Spin;
}

// 9.18 表面模型 Omega=a/(R^2+a^2)，仅在导入旧周期数据时取连续的小 a 根。
inline float DenseKerrSpinFromPeriod(const FCatalogStar& Star)
{
    if (Star.Spin == 0.0f) return 0.0f;
    double Radius = Star.RadiusMeters / CompactGravityRadius(Star);
    double Omega = 6.2831853071795864769 * CompactGravityRadius(Star) / (kSpeedOfLight * Star.Spin);
    // 用户指定的旧数据兼容规则：超过可解范围时只截断频率，保留旋转方向。
    double SurfaceSpeed = std::clamp(Omega * Radius, -0.5, 0.5);
    double Discriminant = std::max(0.0, 1.0 - 4.0 * SurfaceSpeed * SurfaceSpeed);
    return float(4.0 * SurfaceSpeed * Radius / (1.0 + std::sqrt(Discriminant)));
}

inline float DenseRotationPeriod(const FCatalogStar& Star)
{
    double A = 0.5 * Star.KerrSpin;
    if (A == 0.0) return 0.0f;
    double Rs = CompactGravityRadius(Star);
    double Radius = Star.RadiusMeters / Rs;
    return float(6.2831853071795864769 * Rs * (Radius * Radius + A * A) / (kSpeedOfLight * A));
}

inline float CompactSurfaceApparentRadius(const FCatalogStar& Star)
{
    if (Star.Appearance != EStellarAppearance::NeutronStar) return 0.0f;
    double Radius = Star.RadiusMeters / CompactGravityRadius(Star);
    return float(DenseSurfaceBound(Radius, 0.5 * CompactSpacetimeSpin(Star)));
}

inline float CatalogCompactRadius(const FCatalogStar& Star, const TWorldSingleMaterial<float>& Material)
{
    return std::max(CompactSourceRadius(Material), CompactSurfaceApparentRadius(Star));
}

struct alignas(16) FCatalogNodeGpu
{
    glm::vec3 Minimum{0.0f};
    std::uint32_t End = 0;
    glm::vec3 Maximum{0.0f};
    int Star = -1;
};

struct alignas(16) FCatalogStarGpu
{
    glm::vec4 PositionRadius{0.0f};
    glm::vec4 RadianceTemperature{0.0f};
    glm::vec3 Properties{0.0f}; // 类型、致密星 a*（普通恒星为周期）、Rs / world unit。
    std::uint32_t SystemPhotometry = 0; // Derived photometry slot + 1; identity stays in ObjectId.
    std::uint32_t SurfaceIndex = 0; // 类型对应材质表的索引加一；0 表示无描述。
    float GiantClockRatio = 0.0f; // 巨星输入时间 / (R/c)，在 CPU 按物理尺寸与温度标定。
    std::uint32_t Motion = 0, ObjectId = 0;
    glm::vec4 SpinAxis{0.0f, 1.0f, 0.0f, 0.0f}; // 世界轴下的自转方向，近远景共用。
    std::uint32_t Observation = 0;
    float EventTime = 0.0f;
    glm::uvec2 Reserved{0};
};

static_assert(sizeof(FCatalogStarGpu) == 96);
static_assert(offsetof(FCatalogStarGpu, SystemPhotometry) == 44);

struct alignas(16) FCatalogResidentGpu
{
    FCatalogStarGpu Star;
    glm::vec3 PositionLow{0.0f};
    std::uint32_t Page = 0;
    std::array<glm::uvec4, 3> PositionWords{}; // Q32 世界位置，先整数求差再转局部浮点。
};

struct alignas(16) FCatalogPageGpu
{
    glm::vec3 AnchorHigh{0.0f};
    std::uint32_t Pinned = 0;
    glm::vec3 AnchorLow{0.0f};
    std::uint32_t Visible = 0;
    glm::uvec4 Range{0}; // 固定槽起点、数量、驻留状态（0无/1详细/2预取）、内容版本。
};

struct FUnresolvedCatalogPage
{
    std::uint32_t Offset = 0;
    std::shared_ptr<const std::vector<FCatalogResidentGpu>> Sources;
};

struct FCatalogUpload
{
    std::uint32_t Page = 0;
    std::vector<FCatalogResidentGpu> Stars;
};

// 自适应天空的光量层次；实体仍是独立恒星。子树只在小于查询光束时合并。
struct alignas(16) FCatalogSkyNodeGpu
{
    glm::vec4 Cone{0.0f};             // 单位中心方向、包含所有源方向的弦长半径。
    glm::vec4 Flux{0.0f};             // RGB 为锚点接收光量，w 为子树真实材质支持半径（米）。
    glm::vec4 Distance{0.0f};         // 最近/最远轨道范围、最大物理半径、最大轨道包络。
    glm::uvec4 Links{0};              // 子树末尾、叶源索引（内部节点为 UINT_MAX）。
    std::array<glm::vec4, 3> First{}; // sum(F * deltaDirection)，分别保留 RGB。
    std::array<glm::vec4, 6> Second{};// xx, yy, zz, xy, xz, yz；包含有限圆盘协方差的帐篷核分片二阶矩。
};

struct FCatalogSky
{
    FPosition Origin;
    std::uint32_t Owner = 0, HoleRoot = 0;
    std::uint32_t OwnerRoot = 0xffffffffu;
    static constexpr unsigned GridSize = 512, GridCells = 6 * GridSize * GridSize;
    std::array<glm::vec4, 2> GridLimits{};
    std::array<glm::uvec2, 2> GridRanges{}; // 可索引子树的 [root, end)。
    std::array<std::uint32_t, 2> GridOverflow{0xffffffffu, 0xffffffffu};
    std::vector<std::uint32_t> Grid;
    double ReferenceDistance = 0.0;
    std::vector<FCatalogSkyNodeGpu> Nodes;
    std::vector<FCatalogResidentGpu> Sources;
    std::vector<std::uint32_t> Parents, SourceLeaves;
    struct FUpdate
    {
        std::uint64_t Version;
        std::uint32_t Source;
        std::vector<std::uint32_t> Nodes;
        bool EmissionOnly = false;
        glm::vec3 PreviousRadiance{0.0f};
    };
    std::uint64_t Version = 0;
    std::deque<FUpdate> Updates;
    std::vector<std::uint64_t> SourceVersions, NodeVersions;
    double DirectionIndexTravelBudget() const
    {
        double Reference = ReferenceDistance;
        for (const auto& Limits : GridLimits)
            if (Limits.x > 0.0f) Reference = std::min(Reference, double(Limits.x));
        // 四分之一方向格：后台重建与渲染等待使用同一位移界限。
        return (0.25 / 128) * Reference;
    }
    void RecordUpdate(FUpdate Update)
    {
        if (Update.Source != 0xffffffffu) SourceVersions[Update.Source] = Update.Version;
        for (auto Index : Update.Nodes) NodeVersions[Index] = Update.Version;
        Updates.push_back(std::move(Update));
        if (Updates.size() > 1024) Updates.pop_front();
    }
};

struct alignas(16) FCatalogMaterialGpu
{
    TWorldSingleMaterial<float> Material;
    std::array<glm::vec4, 9> DiskMean{};
    struct FDenseSurface
    {
        float Radius = 0.0f;
        float Temperature = 0.0f;
        float PhysicalSpinA = 0.0f;
        float ApparentRadius = 0.0f;
    } Surface;
    std::array<glm::vec4, 9> SurfaceMean{};
    int Method = 0, Content = 1; // 逐对象传播算法与内容；联合成员由物理组件派生。
    std::uint32_t Owner = 0, Reserved = 0; // 普通致密源自身，联合成员所属物理系统。
    glm::vec4 AnimationEpoch{0.0f}; // 动画历元秒高/低位、初相位、有效标记；不含观测延迟。
};

static_assert(sizeof(FCatalogMaterialGpu) == 400);

struct FCatalogMaterialTable
{
    std::vector<FCatalogMaterialGpu> Entries;
    std::vector<std::uint32_t> Versions;
    std::uint64_t Generation = 0;
    std::array<std::uint32_t, 2> MethodCounts{};
    std::uint32_t StagedCount = 0;
    // 按既有Joint槽映射到同一材质表：系统参数及两成员/残骸的派生辐射。
    std::vector<std::uint32_t> JointEntries;
    std::vector<glm::dvec2> JointRemnants; // 缓存键：残骸kg、自旋a*；不拥有轨道状态。

    FCatalogMaterialGpu& AddEntry(int Method)
    {
        auto& Entry = Entries.emplace_back();
        Entry.Method = Method;
        Versions.push_back(0);
        ++MethodCounts.at(Method);
        StagedCount += Method == HamiltonMethod && (Entry.Content & 1) != 0;
        return Entry;
    }

    void SetPolicy(std::size_t Index, int Method, int Content)
    {
        auto& Entry = Entries[Index];
        if (Entry.Method == Method && Entry.Content == Content) return;
        --MethodCounts.at(Entry.Method);
        StagedCount -= Entry.Method == HamiltonMethod && (Entry.Content & 1) != 0;
        Entry.Method = Method;
        Entry.Content = Content;
        ++MethodCounts.at(Method);
        StagedCount += Method == HamiltonMethod && (Content & 1) != 0;
    }
};

// 光源固有功率的接收区域查询；方向锥保留给材质响应细化，不当作已完成遮挡的照明。
struct FRadiantSample
{
    glm::dvec3 RelativePosition{0.0};
    glm::dvec3 Intensity{0.0}; // RGB 辐射强度，除距离平方为小角源的接收辐照度。
    glm::dvec3 Velocity{0.0};
    double Radius = 0.0;
    double ConeRadius = 0.0;
    std::uint32_t Source = 0xffffffffu;
    std::uint32_t Node = 0;
};

struct FRadiantQuery
{
    std::vector<FRadiantSample> Samples;
    std::size_t Visited = 0;
};

struct FCatalogJointQuery
{
    std::uint32_t System = 0;
    double BeginSeconds = 0.0, EndSeconds = 0.0; // 相对 Reference 的实际查询闭区间。
    FInstant Reference;
    std::uint64_t Generation = 0;
    std::uint32_t Version = 0; // 0 仅用于 CPU 本帧直接查询；GPU 反馈必须携带发布版本。
    bool ReferenceValid = true;
};

struct FCatalogFrame
{
    std::uint64_t Generation = 0; // 数据集或页拓扑替换时退休全部 GPU 镜像。
    FPosition Camera;
    std::vector<FCatalogPageGpu> Pages;
    std::vector<FCatalogUpload> Uploads;
    std::vector<FUnresolvedCatalogPage> UnresolvedPages; // 页聚合与未合并成员；与详细绘制互斥。
    std::uint32_t UnresolvedSourceCount() const
    {
        if (UnresolvedPages.empty()) return 0;
        const auto& Last = UnresolvedPages.back();
        return Last.Offset + static_cast<std::uint32_t>(Last.Sources->size());
    }
    std::vector<std::pair<std::uint32_t, glm::vec3>> EmissionUpdates;
    glm::vec4 Photometry{0.0f}; // 显示/预取像素亮度、像素角元、每米对应世界单位。
    glm::uvec4 Options{0}; // 筛选、活动黑洞、选中对象、黑洞自发光。
    std::vector<FCatalogStarGpu> Holes; // 当前相机可能需要的域包围与动画候选。
    glm::uvec2 HoleCounts{0}; // 完整目录的静止/运动能力；不受相机候选筛选影响。
    struct FTransparentSource
    {
        glm::vec4 Sphere;
        std::uint32_t ResidentIndex;
    };
    std::vector<FTransparentSource> Transparent;
    std::uint32_t StarCount = 0;
    std::shared_ptr<const FCatalogSky> Sky;
    FPosition SkyOrigin;
    std::uint32_t SkyOwner = 0;
    std::shared_ptr<const FCatalogMaterialTable> Materials = std::make_shared<FCatalogMaterialTable>();
    float MaximumDiskRadius = 0.0f;
    double MaximumDiskIntensity = 0.0;
    std::shared_ptr<FStarSurfaceTable> Surfaces;
    std::shared_ptr<FPlanetTable> Planets;
    std::vector<std::uint32_t> PlanetCandidates;
    std::vector<glm::uvec2> PlanetFarReceivers; // Planet index and shared system-photometry reference.
    std::vector<FPlanetFrameGpu> PlanetFrames;
    std::vector<FPosition> PlanetPositions; // 同一推迟参考事件的精确位置，供接收者照明依赖比较。
    std::vector<FCatalogSystemPhotometryGpu> SystemPhotometries;
    std::vector<std::shared_ptr<const FCatalogSystemPhotometry>> SystemPhotometryModels;
    std::shared_ptr<std::vector<FCatalogObservationGpu>> Observations;
    std::shared_ptr<std::vector<std::uint32_t>> ObservationVersions;
    std::shared_ptr<std::vector<std::uint64_t>> ObservationBlockVersions;
    std::uint64_t ObservationRevision = 0;
    std::shared_ptr<const std::vector<std::uint32_t>> ObservationSystems;
    std::shared_ptr<std::vector<FCatalogMotionGpu>> Motions;
    std::shared_ptr<std::vector<std::uint32_t>> MotionVersions;
    std::uint64_t MotionRevision = 0; // 物理运动包发布轮次，不含公共相机/时钟行。
    std::shared_ptr<const std::vector<FCatalogJointMotionGpu>> JointMotions;
    std::shared_ptr<const FCatalogWorldlineBlocks> MotionWorldlines;
    bool JointMotionsReady = true;
    std::shared_ptr<const std::vector<std::uint32_t>> JointSystems; // 派生的联合槽到物理系统ID映射。
    double MotionUnitMeters = 1.0;
    std::shared_ptr<const std::vector<FInstant>> JointReferences;
    std::shared_ptr<const std::vector<std::uint32_t>> MotionSystems;
    std::shared_ptr<const std::vector<std::uint32_t>> JointVersions;
};

// 平坦独立天体目录；BVH 只是查询加速结构，不代表星团或河系层级。
class FStellarCatalog
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    struct FSkyView
    {
        FPosition Center;
        double RadiusMeters = 0.0; // 当前联合双洞的查询范围，只用于选择公共远天空锚点。
    };
    struct FVisibility
    {
        bool Enabled = true; // 亮度调度优先级，不删除可见辐射。
        float PixelBrightness = 1e-8f; // 曝光前线性 CIE Y；未分辨源为接收光量 / 像素立体角。
        float Hysteresis = 0.7f;
        bool LensQueries = false;
        double DomainRadius = 501.0;
        std::array<std::array<double, 4>, 5> FrustumPlanes{};
        double PixelSolidAngle = 0.0;
        bool BlackHolesEmit = true;
        double DiskIntensityPerRadiusSquared = 0.0;
        bool Conservative = false;
        std::uint32_t Selected = 0;
    };
    FVisibility Visibility;
    std::size_t VisitedNodes = 0;
    std::size_t ActiveCount = 0;
    void Generate(); // 双星团演示数据提供方，数量不决定渲染容量。
    std::shared_ptr<const FCatalogSky> MakeFixedSky(const FPosition& Origin) const;
    void Load(const std::filesystem::path& CatalogPath);
    void SetTime(FInstant Time, double LocalSeconds);
    void SetObservation(const FObservationContext& Context);
    const FObservationContext& Observation() const { return _Observation; }
    FSystemObservation ResolveObservedSystem(std::uint32_t Id) const;
    FCatalogState EvaluateAvailable(std::uint32_t Id, FInstant Time) const;
    FKinematicHistorySample ReadKinematicHistory(std::uint32_t Id, FInstant Time) const;
    bool ObservationReady() const { return _ObservationReady; }
    void RequestObservedSystems(std::span<const std::uint32_t> Systems);
    void RequestObservedSystems(std::span<const FCatalogObservationQuery> Queries);
    FCatalogState Observed(std::uint32_t Id, const FPosition& View, double LocalSeconds = 0.0,
        double AngularTolerance = -1.0, FInstant* EmissionTime = nullptr) const;
    FCatalogState Evaluate(std::uint32_t Id, double Seconds) const;
    FCatalogState Evaluate(std::uint32_t Id, FInstant Time) const;
    FRadiantQuery QueryRadiantSources(const FPosition& Receiver, double RegionRadius, double Seconds,
        double MaximumAngle, double RelativeDistanceError) const;
    bool MotionOrbit(std::uint32_t Id, FKeplerOrbit& Orbit, double Seconds) const;
    std::uint32_t SystemAt(const FPosition& Camera) const;
    glm::dvec3 OrbitAxis(std::uint32_t Id) const;
    std::vector<FGuideSegment> OrbitGuides(const FPosition& Camera, double UnitMeters,
        double Seconds, const FGuideView& View, const FGuideSettings& Settings);
    std::size_t GuideOrbitCount = 0, GuideVisitedNodes = 0;
    const std::vector<FCatalogSystem>& Systems() const { return _Systems; }
    std::shared_ptr<const FCatalogSystemPhotometry> SystemPhotometry(std::uint32_t Id, double Seconds);
    std::shared_ptr<const FCatalogSystemPhotometry> SystemPhotometry(std::uint32_t Id, FInstant Event);
    const FCatalogSystem* FindSystem(std::uint32_t Id) const;
    const FCatalogJointOrbit* JointOrbit(std::uint32_t Id) const;
    FConicHistory JointHistory(std::uint32_t Id) const;
    std::uint32_t JointSlot(std::uint32_t Id) const;
    std::vector<FCatalogJointQuery> PredictJointQueries(std::span<const FCatalogJointQuery> Requests,
        std::span<const std::uint32_t> RequiredSystems = {}) const;
    bool UpdateJointOrbit(std::uint32_t Id, const FCatalogJointOrbit& Orbit);
    bool SetObjectEpoch(std::uint32_t Id, FInstant Epoch);
    FCatalogJointMotionGpu PrepareJointMotion(std::uint32_t Id, FInstant Reference,
        double BeginSeconds, double EndSeconds, double UnitMeters,
        std::shared_ptr<const FCatalogWorldlineBlock>& Worldline)
    {
        glm::dvec2 Interval(BeginSeconds, EndSeconds);
        return PrepareJointMotion(Id, Reference, std::span(&Interval, 1), UnitMeters, Worldline);
    }
    FCatalogJointMotionGpu PrepareJointMotion(std::uint32_t Id, FInstant Reference,
        std::span<const glm::dvec2> Intervals, double UnitMeters,
        std::shared_ptr<const FCatalogWorldlineBlock>& Worldline);
    void AddSystem(FCatalogSystem System, std::span<const std::uint32_t> Members);
    void AddBinarySystem(FCatalogSystem System, const FCatalogJointOrbit& Orbit,
        std::array<FCatalogStar, 2> Members);
    void EnsureSystem(std::uint32_t Id);
    void RequestSystem(std::uint32_t Id);
    std::vector<std::uint32_t> Members(std::uint32_t Id) const;
    const FCatalogFrame& PrepareFrame(const FPosition& Camera, double UnitMeters, double RealSeconds,
                                     std::uint32_t ActiveBlackHole, const FSkyView* SkyView = nullptr, double MaterialSeconds = 0.0,
                                     std::span<const FCatalogJointQuery> JointQueries = {}, bool LocalDomainsOnly = false);
    glm::vec4 AnimationClock(std::uint32_t Id) const;
    const std::vector<FCatalogStar>& Stars() const { return _Stars; }
    const FCatalogStar* Find(std::uint32_t Id) const;
    // 当前真值组件；非 NPC 观测接口。返回指针不可跨组件替换/目录重载长期持有。
    const FBodyPersistentData* BodyPersistentData(std::uint32_t Id) const;
    const FSystemPersistentData* SystemPersistentData(std::uint32_t Id) const;
    bool SetBodyPersistentData(std::uint32_t Id, FBodyPersistentData Value);
    bool SetSystemPersistentData(std::uint32_t Id, FSystemPersistentData Value);
    const FCatalogPersistentData& PersistentData() const { return _PersistentData; }
    void RestorePersistentData(FCatalogPersistentData Value);
    const FPlanetPhysical* PlanetPhysical(std::uint32_t Id) const;
    const FPlanetGpu* PlanetSurface(std::uint32_t Id) const;
    double PlanetRotation(const FCatalogStar& Star, FInstant SurfaceTime) const;
    bool SetPlanetPhysical(std::uint32_t Id, const FPlanetPhysical& Physical);
    bool UpdateStar(const FCatalogStar& Star, double MaterialSeconds = 0.0);
    std::size_t UpdateStars(std::span<const FCatalogStar> Stars, double MaterialSeconds = 0.0);
    struct FRadianceUpdate { std::uint32_t Id; glm::vec3 Radiance; };
    // 普通发光表面的绝对线性 RGB 辐亮度；引力源仍通过其盘/喷流材质更新。
    std::size_t UpdateRadiances(std::span<const FRadianceUpdate> Changes);
    void AddStars(const std::vector<FCatalogStar>& Stars);
    std::vector<std::uint32_t> AllocateObjectIds(std::size_t Count);
    void ReserveObjectId(std::uint32_t Id);
    double CompactIntensityBound() const { return _Frame.MaximumDiskIntensity; }
    void SetDefaultMaterial(const TWorldSingleMaterial<float>& Material, float BlackbodyExponent,
        const FDenseSurfaceRadiometry& DenseRadiometry = {});
    const TWorldSingleMaterial<float>* Material(std::uint32_t Id) const;
    bool SetMaterial(std::uint32_t Id, const TWorldSingleMaterial<float>& Material);
    glm::ivec2 CompactPolicy(std::uint32_t Id) const; // Method, Content。
    bool SetCompactPolicy(std::uint32_t Id, int Method, int Content);
    const FCatalogStar& InitialBlackHole() const;
    std::uint32_t Pick(const FPosition& Origin, const glm::dvec3& Direction, double MinimumAngle,
                       double Seconds = 0.0) const;
    // 自由导航的有限位移；使用当前观测和材质的实体表面，允许从旧快照内部退出。
    FPosition ConstrainNavigation(const FPosition& Start, const FPosition& Destination) const;
    // 初始数据选址：相对材质包围与已存运动包络的净空。
    double SpatialClearance(const FPosition& Position, double DomainRadiusRs) const;
    std::vector<std::uint32_t> CompactDomainsAt(const FPosition& Position, double FadeRadiusRs) const;
    std::uint32_t NearestBlackHole(const FPosition& Origin, double MaximumDistance, std::uint32_t Fallback) const;
private:
    FCatalogPersistentData _PersistentData;
    std::unordered_map<std::uint32_t, FGuideArcCache> _GuideArcs;
    struct FSystemPlanet { FCatalogStar Star; FKeplerOrbit Orbit; FPlanetPhysical Physical; };
    struct FPreparedPlanet
    {
        FPlanetGpu Surface;
        std::array<FPlanetCloudLayerGpu, 4> Clouds;
        FPlanetEmissionGpu Emission;
    };
    struct FPreparedSystem
    {
        std::vector<FSystemPlanet> Planets;
        std::vector<FPreparedPlanet> Materials;
        FPlanetDropletTable Droplets;
    };
    std::unordered_map<std::uint32_t, FPlanetPhysical> _PlanetPhysical;
    std::unordered_map<std::uint32_t, std::uint32_t> _PlanetIndices;
    static glm::vec3 GeneratePlanetSpinAxis(const FCatalogStar& Planet, const FKeplerOrbit& Orbit, bool Synchronous);
    void RefreshPlanet(const FCatalogStar& Star);
    static FPreparedPlanet PreparePlanet(const FCatalogStar& Star, const FPlanetPhysical* Physical,
        const FKeplerOrbit* StellarOrbit, bool DirectOrbit, FPlanetDropletTable& Droplets);
    void PublishPlanet(const FCatalogStar& Star, const FPreparedPlanet& Prepared);
    double SourceBound(const FCatalogStar& Star) const;
    void PreparePlanetModels(const FPosition& Camera, double PixelWidth, double UnitMeters);
    double SystemRadiometryRadius(std::uint32_t SystemIndex);
    std::vector<std::uint32_t> SelectPlanetRadiometry(const FPosition& Camera, double PixelWidth,
        std::size_t* Visited = nullptr) const;
    std::unordered_map<std::uint32_t, std::shared_ptr<const FCatalogSystemPhotometry>> _SystemPhotometry;
    std::uint64_t _SystemPhotometryVersion = 0;
    std::unordered_map<std::uint32_t, std::uint32_t> _SystemPhotometrySlots;
    std::vector<std::uint32_t> _SystemPhotometryIds;
    std::vector<bool> _SystemPhotometryCompact;
    std::uint32_t SystemPhotometryReference(const FCatalogStar& Star) const;
    void RefreshSystemPhotometryReferences(std::span<const std::uint32_t> Sources);
    bool CanMergeSystemPhotometry(const FCatalogStar& Star) const;
    void PrepareSystemPhotometryFrame(const FPosition& Camera, double UnitMeters);
    std::vector<double> _SystemRadiometryRadii; // Derived geometry; invalidated by member edits.
    std::vector<std::uint32_t> _PreparedPlanetRadiometry;
    std::uint32_t SurfaceIndex(std::uint32_t Source) const;
    static std::vector<FSystemPlanet> LoadSystem(const FCatalogSystem& Stored, const std::vector<FCatalogStar>& Parents);
    static FPreparedSystem PrepareSystem(const FCatalogSystem& Stored, const std::vector<FCatalogStar>& Parents);
    void CommitSystem(std::uint32_t SystemIndex, FPreparedSystem Prepared);
    void PrepareSystems();
    std::deque<std::uint32_t> _SystemRequests;
    std::uint32_t _PendingSystemIndex = 0;
    std::future<FPreparedSystem> _PendingSystem;
    void EnsureNearbySystems(const FPosition& Camera);
    void AppendStars(const std::vector<FCatalogStar>& Stars, std::span<const FPreparedPlanet> Materials = {});
    std::uint32_t ObservationSlot(std::uint32_t Id);
    void PrepareObservedSystem(std::uint32_t Id);
    void TouchObservedSystem(std::uint32_t Slot);
    bool ObservedSystemPrepared(std::uint32_t Slot) const;
    void PublishObservedSystem(std::uint32_t Slot, const FSystemObservation& Binding);
    void PrepareMotions(const FPosition& Camera, double UnitMeters);
    void PrepareJointQueries(std::span<const FCatalogJointQuery> Queries, double UnitMeters);
    std::uint32_t RegisterSystem(FCatalogSystem System, std::span<const std::uint32_t> Members);
    std::vector<std::uint32_t> _AddedSystemIds; // Persistence provenance; ownership stays in _Systems.
    std::vector<FCatalogSystem> _Systems;
    std::vector<FCatalogOrbit> _Orbits;
    std::vector<FCatalogJointOrbit> _JointOrbits;
    std::vector<FConicHistory> _JointHistories;
    FCatalogWorldlineBlocks _JointWorldlines;
    std::map<std::tuple<unsigned, double, double>, std::weak_ptr<const FCatalogWorldlineBlock>> _WorldlineBlocks;
    std::vector<FInstant> _JointPreparedTimes;
    double _JointObservationRadius = 0.0;
    std::vector<std::size_t> _PreparedJointSlots;
    std::vector<std::uint32_t> _OrbitSystems;
    std::size_t _OrbitSystemsSourceCount = 0;
    std::vector<std::uint32_t> _ObservationWorkingSet;
    std::vector<std::uint64_t> _ObservationLastUsed;
    std::uint64_t _ObservationFrame = 0;
    std::uint32_t _ObservationStamp = 1;
    std::uint32_t _ObservationContextStamp = 1, _PreparedObservationContextStamp = 0;
    std::vector<std::uint32_t> _PendingObservations, _DynamicObservationSlots;
    std::unordered_map<std::uint32_t, std::uint32_t> _SystemIds;
    FOrbitState EvaluateOrbit(std::uint32_t Orbit, double Scale, FInstant Time, bool Wait = true,
        FKinematicCoverage* Coverage = nullptr) const;
    FCatalogState EvaluateState(std::uint32_t Id, FInstant Time, bool Wait,
        FKinematicCoverage* Coverage = nullptr) const;
    FCatalogState EvaluateRetardedState(std::uint32_t Id, FInstant ReferenceTime,
        const FPosition& View, const FPosition& Center, double LocalSeconds, double AngularTolerance,
        FInstant* EmissionTime = nullptr) const;
    bool UpdateJointMember(const FCatalogStar& Member);
    std::vector<FCatalogMotion> _Motions;
    std::vector<std::uint32_t> _DirtyMotions;
    double _MotionUnit = 0.0;
    bool _MotionPrepared = false;
    FInstant _MotionPreparedTime;
    struct FMotionSelection
    {
        bool Valid = false, SkyEnabled = false;
        double Angle = 0.0, CameraClearance = 0.0, SkyClearance = 0.0;
        double FrustumClearance = 0.0;
        FPosition Camera, Sky;
        std::array<std::array<double, 4>, 5> Frustum{};
        bool Conservative = false;
        std::vector<bool> Active;
        std::vector<std::uint32_t> Indices, JointIndices, ObservationSlots;
    } _MotionSelection;
    struct FOrbitReference
    {
        double Mean = 0.0, Anomaly = 0.0;
        FOrbitState State;
        std::uint32_t Orbit = 0, FirstMotion = UINT32_MAX, Observation = 0;
        FInstant Time;
    };
    std::vector<std::uint32_t> _OrbitMotionNext;
    std::vector<std::uint32_t> _OrbitReferenceSlots;
    std::vector<FOrbitReference> _OrbitReferences;
    std::vector<FPosition> _MotionOffsets;
    std::vector<std::uint8_t> _SharedMotionOffsets;
    std::vector<std::vector<std::uint32_t>> _SystemMembers;
    std::unordered_map<std::uint32_t, std::uint32_t> _IdToIndex;
    std::uint32_t _NextDynamicObjectId = 0;
    FObservationContext _Observation;
    struct FObservedSystemTime
    {
        FPosition Anchor;
        FDuration LightTime;
        FInstant Time;
        std::uint64_t ReceptionRevision = UINT64_MAX;
        std::uint32_t Stamp = 0;
    };
    // 公共光行时只依赖两端位置；时间推进不使这份精确几何结果失效。
    std::uint64_t _ReceptionRevision = 0;
    mutable std::unordered_map<std::uint32_t, FObservedSystemTime> _ObservedSystemTimes;
    mutable bool _ObservationReady = true;
    double _LocalSeconds = 0.0;
    std::unordered_map<std::uint32_t, std::uint32_t> _ObservationSlots;
    void LoadCatalog(const std::filesystem::path& CatalogPath, bool GenerateMissing);
    std::filesystem::path _SourcePath;
    void BuildPages(const std::vector<std::uint32_t>& Order);
    FCatalogResidentGpu MakePageSource(std::uint32_t Page, std::uint32_t Source, glm::dvec3 Offset,
        std::uint32_t Observation, std::uint32_t Photometry) const;
    std::vector<FCatalogResidentGpu> MakePagePayload(std::uint32_t Page);
    void RebuildPage(std::uint32_t Page);
    void RefitBounds(std::uint32_t Node);
    void RefitPageEmission(std::uint32_t Page, std::span<const std::uint32_t> Sources);
    void RefitSky(FCatalogSky& Sky, std::span<const std::uint32_t> Sources, bool EmissionOnly = false);
    void RefitSkyMaterialBounds(FCatalogSky& Sky);
    std::unordered_map<std::uint32_t, FAnimationClock> _AnimationClocks;
    std::uint64_t _AnimationFrame = 0;
    void PrepareAnimationClocks(std::span<const std::pair<std::uint32_t, double>> Sources, double Seconds);
    FCatalogMaterialTable& EditMaterials();
    void RebuildDefaultMaterials();
    void SetMaterialOwner(FCatalogMaterialTable& Table, std::uint32_t Index, const FCatalogStar& Star) const;
    void UpdateMaterial(std::uint32_t Source);
    void UpdateMaterialRadiometry(std::uint32_t Index, const FCatalogStar& Star);
    void UpdateJointMaterials(std::uint32_t Id, glm::dvec2 Remnant);
    float MaterialSupportRadius(std::uint32_t Source) const;
    struct FSkySourceInput
    {
        FCatalogStar Star;
        double Bound = 0.0;
        std::uint32_t Surface = 0, Material = 0xffffffffu, Owner = 0, Photometry = 0, Observation = 0;
    };
    using FSkyInputPage = std::array<FSkySourceInput, 256>;
    struct FSkyBuildInput
    {
        std::vector<std::shared_ptr<const FSkyInputPage>> Pages;
        std::size_t Count = 0;
        std::vector<float> MaterialRadii;
        const FSkySourceInput& Read(std::size_t Index) const { return (*Pages[Index / 256])[Index % 256]; }
    };
    FSkyBuildInput SnapshotSky();
    std::vector<std::shared_ptr<const FSkyInputPage>> _SkyInputPages;
    std::vector<std::uint32_t> _SkyInputDirtyPages;
    std::size_t _SkyInputCount = 0;
    static std::shared_ptr<FCatalogSky> BuildSky(const FPosition& Origin, std::uint32_t Owner,
        const FSkyBuildInput& Input);
    void CollectSky();
    bool ApplyStar(const FCatalogStar& Star, double MaterialSeconds);
    void RefitSources(std::span<const std::uint32_t> Sources, bool EmissionOnly = false);
    void PrepareSky(const FPosition& Camera, std::uint32_t ActiveBlackHole, const FSkyView* SkyView);
    struct FPage
    {
        FPosition Origin;
        glm::dvec3 Minimum{0.0}, Maximum{0.0};
        double OpaqueRadius = 0.0, MaximumVolumeRadius = 0.0;
        double TotalIntensity = 0.0, MaximumHoleRadius = 0.0, HoleRadiusSquaredSum = 0.0;
        std::vector<std::uint32_t> Indices;
        std::vector<std::uint8_t> VolumeSlots; // 实体槽 0..255；页聚合槽不属于对象。
        std::shared_ptr<std::vector<FCatalogResidentGpu>> UnresolvedPayload;
        std::vector<std::uint32_t> UnresolvedSlots; // 对应原页槽；辐射更新沿同一失效链。
        std::unordered_map<std::uint32_t, glm::vec3> EmissionOverrides;
        std::uint32_t Version = 0;
        bool Resident = false;
        bool PlanetPage = false;
        std::vector<std::uint32_t> PhotometrySlots;
        double LastWanted = 0.0;
    };
    std::vector<FPage> _Pages;
    std::vector<std::uint32_t> _PendingEmissionPages;
    std::vector<std::uint32_t> _StarPages, _Holes, _Parents, _StarLeaves, _StarMaterials;
    TWorldSingleMaterial<float> _DefaultMaterial;
    float _BlackbodyExponent = -1.0f;
    FDenseSurfaceRadiometry _DenseRadiometry;
    std::vector<bool> _MaterialOverrides;
    std::vector<float> _CompactRadii;
    FCatalogFrame _Frame;
    FPosition _PreviousCamera;
    double _PreviousRealTime = 0.0;
    std::uint32_t Build(std::vector<std::uint32_t>& Order, std::size_t Begin, std::size_t End);
    std::unordered_map<std::uint32_t, FCatalogStar> _SnapshotOriginalStars;
    std::vector<std::uint32_t> _AddedStarIds;
    std::vector<FCatalogStar> _Stars;
    std::vector<std::uint32_t> _SurfaceIndices;
    std::vector<FCatalogNodeGpu> _Topology;
    struct FNodeBounds
    {
        FPosition Origin;
        glm::dvec3 Minimum{0.0}, Maximum{0.0};
        double MaximumIntensity = 0.0;
        double MaximumHoleRadius = 0.0;
        double MaximumPlanetaryBound = 0.0;
        double MaximumPlanetRadiometryRadius = 0.0;
        double MaximumOrbitBound = 0.0;
        glm::dvec3 RadiantPower{0.0}, RadiantCenter{0.0};
    };
    std::vector<FNodeBounds> _Bounds;
    std::vector<glm::dvec3> _BuildPositions;
    std::uint32_t _InitialBlackHole = 0;
    std::vector<std::shared_ptr<FCatalogSky>> _Skies;
    // 后台构建拥有独立输入；提交前重放构建期间发生的源更新。
    std::vector<std::uint32_t> _PendingSkyChanges;
    std::future<std::shared_ptr<FCatalogSky>> _PendingSky;
};
static_assert(sizeof(FCatalogNodeGpu) == 32 && sizeof(FCatalogStarGpu) == 96);
static_assert(sizeof(FCatalogResidentGpu) == 160 && sizeof(FCatalogPageGpu) == 48);
static_assert(sizeof(FCatalogSkyNodeGpu) == 208);
}

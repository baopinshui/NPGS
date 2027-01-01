#pragma once

#include "KeplerOrbit.h"
#include <memory>
#include <optional>
#include <cstddef>
#include <vector>
#include "ConicSettings.h"
#include "WorldBinaryData.h"
#include <glm/gtc/quaternion.hpp>
#include "Engine/Core/Types/Entries/Astro/Star.h"

namespace Npgs::World
{
constexpr std::size_t CatalogObservationBlockSize = 256;

struct FStoredStar
{
    Astro::AStar::FExtendedProperties Extended;
    glm::vec2 Normal{0.0f};
    double Age = 0.0;
    float Radius = 0.0f, Spin = 0.0f, Oblateness = 0.0f, EscapeVelocity = 0.0f, MagneticField = 0.0f;

    static FStoredStar Store(const Astro::AStar& Star)
    {
        return {Star.GetExtendedProperties(), Star.GetNormal(), Star.GetAge(), Star.GetRadius(),
            Star.GetSpin(), Star.GetOblateness(), Star.GetEscapeVelocity(), Star.GetMagneticField()};
    }
    Astro::AStar Restore() const
    {
        return Astro::AStar({"", Normal, Age, Radius, Spin, Oblateness, EscapeVelocity, MagneticField}, Extended);
    }
};

struct FCatalogSystem
{
    std::uint32_t Id = 0, Seed = 0;
    std::array<std::uint32_t, 2> Members{};
    std::array<FStoredStar, 2> Stars{};
    FPosition Center;
    glm::vec2 Normal{0.0f};
    bool PlanetsGenerated = false;
};

enum class ECatalogOrbitKind : std::uint32_t { Kepler, Joint };

// 单洞传播方法，编号与 WorldDomain.Method 一致。双洞共用时空时由运动类型分派。
constexpr int HamiltonMethod = 0;
constexpr int SeparatedMethod = 1;

// 数值联合运动的固有数据；身份、成员、位置及索引仍由目录和 FCatalogSystem 持有。
struct FCatalogJointOrbit
{
    std::array<double, 2> Mass{0.5, 0.5};
    std::array<glm::dvec3, 2> Spin{glm::dvec3(0.0, 0.15, 0.0), glm::dvec3(0.0, 0.15, 0.0)};
    std::array<double, 2> Charge{};
    double Separation = 8.0;
    double LengthUnitMeters = 1.0;
    FInstant Epoch;
    glm::dquat Orientation{1.0, 0.0, 0.0, 0.0};
    FConicSettings Conic;
    glm::ivec3 Methods{SeparatedMethod}, Contents{1}; // 合并后的单洞、分离时的主洞和伴洞。
};

struct FCatalogOrbit
{
    FKeplerOrbit Elements;
    FPosition Center;
    ECatalogOrbitKind Kind = ECatalogOrbitKind::Kepler;
    std::uint32_t Joint = 0;
};

struct FCatalogMotion
{
    std::uint32_t Orbit = 0, Parent = 0;
    double Scale = 1.0;
    double Bound = 0.0;
};

// 反馈携带发布时的槽；消费者核对稳定身份后直接访问，避免身份来回转换。
struct FCatalogObservationQuery
{
    std::uint32_t System = 0, Slot = 0;
    bool operator==(const FCatalogObservationQuery&) const = default;
};

// 同一观测上下文中每个物理系统只有一个按需时间绑定；GPU 槽不是物理身份。
struct alignas(16) FCatalogObservationGpu
{
    glm::uvec4 LightTime{0}; // 接收时刻减发射时刻，完整 Q40；时间推进只改公共时钟。
    // Stamp 低位区分依赖：0 为固定质心的上下文版本，1 为动态质心的帧版本。
    std::uint32_t System = 0, Stamp = 0;
    glm::vec2 Delay{0.0f};
};
static_assert(sizeof(FCatalogObservationGpu) == 32);

struct alignas(16) FCatalogMotionGpu
{
    glm::vec4 Major{0.0f};    // 缩放后的半长轴，w=1-e，保留近抛物端有效位。
    glm::vec4 Minor{0.0f};    // 缩放后的半短轴，w=平均角速度（每场景时间单位）。
    std::array<glm::uvec4, 3> Position{}; // 完整层级的 Q32 全局参考位置，与相机无关。
    glm::vec4 Timing{0.0f};  // 参考事件相对帧时刻、周期、包络、活动标志。
    glm::vec4 Anomaly{0.0f}; // sin(E0), cos(E0), 参考时间低位，保留。
    std::uint32_t Parent = 0;
    std::uint32_t Kind = 0; // ECatalogOrbitKind；上传版本仅由 FCatalogFrame::MotionVersions 持有。
    glm::vec2 Padding{0.0f}; // Kepler 周期尾数；Joint 为 uint 槽位原始位及成员权重。
    glm::vec3 SystemOffset{0.0f}; // 系统质心相对本条参考位置，场景 L。
    std::uint32_t Observation = 0;
    float Mean = 0.0f;
    std::int32_t PeriodExponent = 0;
    glm::uvec2 Reserved{0}; // 第 0 行 x 为固定质心观测上下文 Stamp；Padding.x 为动态质心帧 Stamp。
};
static_assert(sizeof(FCatalogMotionGpu) == 160);
static_assert(offsetof(FCatalogMotionGpu, Position) == 32);
static_assert(offsetof(FCatalogMotionGpu, Timing) == 80);
static_assert(offsetof(FCatalogMotionGpu, Anomaly) == 96);
static_assert(offsetof(FCatalogMotionGpu, Parent) == 112);
static_assert(offsetof(FCatalogMotionGpu, SystemOffset) == 128);
static_assert(offsetof(FCatalogMotionGpu, Mean) == 144);

// 目录数值运动的只读 GPU 适配包；不持有对象身份、可编辑状态或独立时钟。
struct alignas(16) FCatalogJointMotionGpu
{
    glm::vec4 Orientation{0.0f, 0.0f, 0.0f, 1.0f};
    glm::vec4 Range{0.0f};
    glm::vec4 MergerCenter{0.0f};
    glm::vec4 KickVelocity{0.0f};
    glm::vec2 Coverage{1.0f, -1.0f}; // 相对参考事件的场景 L/c 时间，闭区间。
    float LengthScale = 1.0f; // 数值轨道 M 到场景 L 的换算。
    float MergerTime = 0.0f;
    std::uint32_t Stride = 0;
    std::array<float, 3> BoundRadii{}; // 根、主成员、伴成员：覆盖区间内相对系统固定原点的场景 L 包络。
    TWorldBinaryData<float> Binary; // 与常驻域共用的传播参数；参考时刻为本帧目录时刻。
    glm::uvec4 Sources{0}; // 系统ID、两个成员source索引、系统材质首行+1；不是新的身份表。
    glm::ivec4 Methods{0}, Contents{1}; // 系统、主成员、伴成员。
    float FrameSeparation = 0.0f;
    float UnitScale = 0.0f;
    glm::vec2 WorldlineTimeOffset{0.0f}; // 帧参考事件相对不可变轨迹块历元的高低位，轨道 M/c。
    glm::vec4 ObservationCenter{0.0f}, ObservationCenterLow{0.0f};
    std::array<glm::vec4, 2> ObservationMembers{}, ObservationMembersLow{};
};
static_assert(sizeof(FCatalogJointMotionGpu) == 480);

// 目录派生的不可变曲线块；相机、帧时间和对象朝向不参与系数身份。
struct FCatalogWorldlineBlock
{
    unsigned Model = 0;
    double Begin = 0.0, End = 0.0, Reference = 0.0;
    glm::vec4 Range{0.0f};
    unsigned Stride = 0;
    std::array<double, 3> Bounds{};
    std::vector<glm::vec4> Coefficients;
    std::vector<std::shared_ptr<const FCatalogWorldlineBlock>> Children;

    std::size_t WordCount() const
    {
        std::size_t Count = Coefficients.size();
        for (const auto& Child : Children) Count += Child->Coefficients.size();
        return Count;
    }
};
using FCatalogWorldlineBlocks = std::vector<std::shared_ptr<const FCatalogWorldlineBlock>>;

// 当前运动模型已生成的时间覆盖；空端点表示该方向可解析读出。
// 不描述恒星形成、属性演化或历史成员关系；这些尚没有事件存储。
struct FKinematicCoverage
{
    std::optional<FInstant> Begin, End;
    bool Contains(FInstant Time) const
    {
        return (!Begin || Time >= *Begin) && (!End || Time <= *End);
    }
    void Intersect(const FKinematicCoverage& Other)
    {
        if (Other.Begin && (!Begin || *Other.Begin > *Begin)) Begin = Other.Begin;
        if (Other.End && (!End || *Other.End < *End)) End = Other.End;
    }
};

struct FCatalogState
{
    FPosition Position;
    glm::dvec3 Velocity{0.0};
    bool Ready = true; // false 为明确的临时读出，不能提交为物理历史。
};

struct FKinematicHistorySample
{
    FInstant Requested;
    FCatalogState State;
    FKinematicCoverage Coverage;
};
}

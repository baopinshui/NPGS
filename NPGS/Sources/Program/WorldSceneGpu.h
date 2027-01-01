#pragma once

#include "WorldScene.h"
#include "WorldBinaryData.h"
#include <cstddef>

namespace Npgs::World
{
// 对象句柄只负责寻址；运动模型和局部算法由数据决定。
enum class EDomainMotion : int { Inertial, Kepler, Hierarchical, BinaryMember, Binary };
constexpr int MaximumResidentDomains = 4;

template <typename Scalar>
struct alignas(sizeof(Scalar) * 4) TWorldDomain
{
    glm::vec<4, Scalar> Center{0.0};
    glm::vec<4, Scalar> CenterLow{0.0};
    glm::vec<4, Scalar> Velocity{0.0};
    glm::vec<4, Scalar> Spin{0.0};
    glm::vec<4, Scalar> Orientation{0.0, 0.0, 0.0, 1.0};
    Scalar Mass = 0.0;
    Scalar ChargeSquared = 0.0; // ±(Q² + P²)，以场景长度单位的平方计。
    EDomainMotion Motion = EDomainMotion::Inertial;
    int Member = 0;
    alignas(sizeof(Scalar) * 4) glm::vec<4, Scalar> OrbitMajor{0.0};
    glm::vec<4, Scalar> OrbitMinor{0.0};
    glm::vec<4, Scalar> OrbitPhase{0.0};
    TWorldSingleMaterial<Scalar> Material;
    glm::vec<4, Scalar> AnimationClock{0.0};
    int Method = 0;
    int Content = 0;
    int Active = 0;
    int Reserved = 0;
    TWorldBinaryData<Scalar> Binary;
};

static_assert(sizeof(TWorldDomain<float>) == 464);

template <typename Scalar, typename Other>
TWorldDomain<Scalar> DomainParameterCast(const TWorldDomain<Other>& Source)
{
    TWorldDomain<Scalar> Result;
    Result.Center = Source.Center;
    Result.CenterLow = Source.CenterLow;
    Result.Velocity = Source.Velocity;
    Result.Spin = Source.Spin;
    Result.Orientation = Source.Orientation;
    Result.Mass = Scalar(Source.Mass);
    Result.ChargeSquared = Scalar(Source.ChargeSquared);
    Result.Motion = Source.Motion;
    Result.Member = Source.Member;
    Result.OrbitMajor = Source.OrbitMajor;
    Result.OrbitMinor = Source.OrbitMinor;
    Result.OrbitPhase = Source.OrbitPhase;
    Result.AnimationClock = Source.AnimationClock;
    Result.Method = Source.Method;
    Result.Content = Source.Content;
    Result.Active = Source.Active;
    Result.Reserved = Source.Reserved;
    Result.Binary.ConicParameters = Source.Binary.ConicParameters;
    Result.Binary.ConicRange = Source.Binary.ConicRange;
    Result.Binary.PrimarySpin = Source.Binary.PrimarySpin;
    Result.Binary.SecondarySpin = Source.Binary.SecondarySpin;
    Result.Binary.PrimaryMass = Scalar(Source.Binary.PrimaryMass);
    Result.Binary.SecondaryMass = Scalar(Source.Binary.SecondaryMass);
    Result.Binary.InitialSeparation = Scalar(Source.Binary.InitialSeparation);
    Result.Binary.PrimaryCharge = Scalar(Source.Binary.PrimaryCharge);
    Result.Binary.SecondaryCharge = Scalar(Source.Binary.SecondaryCharge);
    Result.Binary.RemnantMass = Scalar(Source.Binary.RemnantMass);
    Result.Binary.MergerCenter = Source.Binary.MergerCenter;
    Result.Binary.KickVelocity = Source.Binary.KickVelocity;
    Result.Binary.FinalSpin = Source.Binary.FinalSpin;
    Result.Binary.TotalMass = Source.Binary.TotalMass;
    Result.Binary.SymmetricMassRatio = Source.Binary.SymmetricMassRatio;
    Result.Binary.MassDifference = Source.Binary.MassDifference;
    Result.Binary.EffectiveSpin = Source.Binary.EffectiveSpin;
    Result.Binary.EffectiveGravity = Source.Binary.EffectiveGravity;
    Result.Binary.IscoRadius = Source.Binary.IscoRadius;
    Result.Binary.PrecessionRate = Source.Binary.PrecessionRate;
    Result.Binary.InitialTimeRoot = Source.Binary.InitialTimeRoot;
    Result.Binary.WorldlineTimeOffset = Source.Binary.WorldlineTimeOffset;
    Result.Binary.WorldlineTimeScale = Source.Binary.WorldlineTimeScale;
    Result.Binary.MotionTimeOffset = Source.Binary.MotionTimeOffset;
    Result.Binary.ClockPrepared = Source.Binary.ClockPrepared;
    Result.Binary.OrbitalCoefficients = Source.Binary.OrbitalCoefficients;
    Result.Binary.MotionBegin = Source.Binary.MotionBegin;
    Result.Binary.MotionEnd = Source.Binary.MotionEnd;
    Result.Binary.MergerTime = Source.Binary.MergerTime;
    Result.Binary.MinimumLag = Source.Binary.MinimumLag;
    Result.Binary.OrbitFilter = Scalar(Source.Binary.OrbitFilter);
    Result.Binary.CatalogJoint = Source.Binary.CatalogJoint;

    Result.Material.InnerRadius = Scalar(Source.Material.InnerRadius);
    Result.Material.OuterRadius = Scalar(Source.Material.OuterRadius);
    Result.Material.Thickness = Scalar(Source.Material.Thickness);
    Result.Material.Flare = Scalar(Source.Material.Flare);
    Result.Material.AccretionRate = Scalar(Source.Material.AccretionRate);
    Result.Material.DiskBrightness = Scalar(Source.Material.DiskBrightness);
    Result.Material.DiskOpacity = Scalar(Source.Material.DiskOpacity);
    Result.Material.DiskSaturation = Scalar(Source.Material.DiskSaturation);
    Result.Material.JetBrightness = Scalar(Source.Material.JetBrightness);
    Result.Material.JetSaturation = Scalar(Source.Material.JetSaturation);
    Result.Material.MaterialCharge = Scalar(Source.Material.MaterialCharge);
    Result.Material.PhotonRingBoost = Scalar(Source.Material.PhotonRingBoost);
    Result.Material.Reddening = Scalar(Source.Material.Reddening);
    Result.Material.RedshiftColor = Scalar(Source.Material.RedshiftColor);
    Result.Material.RedshiftIntensity = Scalar(Source.Material.RedshiftIntensity);
    Result.Material.Enabled = Scalar(Source.Material.Enabled);
    return Result;
}

template <typename Scalar>
struct alignas(sizeof(Scalar) * 4) TWorldSceneParameters
{
    glm::mat<4, 4, Scalar> CameraFrame{1.0};
    glm::vec<4, Scalar> CameraEvent{0.0};
    Scalar FrameTime = 0.0; // 观测状态在光线坐标图中的时间标签，不是权威世界时钟。
    Scalar CatalogTimeScale = 1.0;
    Scalar Quality = 1.0;
    Scalar FovRadians = Scalar(1.0471975512);
    glm::vec<2, Scalar> Resolution{1920.0, 1080.0};
    int CausalSign = -1;
    int CameraDomain = 0;
    int MaxSteps = 2048;
    int Debug = 0;
    Scalar FadeRadiusRs = 501.0;
    Scalar CameraEnergyScale = 1.0;
    int LensedStarArcs = 1;
    Scalar BinaryOrbitFilter = 1.0;
    Scalar VolumeJitterTime = 0.0;
    Scalar BackgroundBrightness = 1.0;
    glm::mat<4, 4, Scalar> CameraRayBasis{0.0};
    glm::mat<4, 4, Scalar> CameraRayRotation{1.0};
    glm::vec<4, Scalar> CameraRayBoost{0.0};
    Scalar MaterialSecondsHigh = 0.0;
    Scalar MaterialSecondsLow = 0.0;
    Scalar LensedStarArcThreshold = Scalar(50e-6);
    int PlanetVolumetricClouds = 1;
    alignas(16) glm::uvec4 CatalogSources{0xffffffffu}; // 驻留域到目录源行，按帧派生。
    std::array<TWorldDomain<Scalar>, MaximumResidentDomains> Domains{};
    // Signed KS domain (+ ingoing, - outgoing, 0 world), sheet, universe, sign of -g(U,k).
    glm::ivec4 CameraTopology{0, 1, 0, 1};
    glm::vec<3, Scalar> CameraSinglePosition{0.0};
    Scalar BackgroundShiftMax = 100.0;
    glm::vec<4, Scalar> CameraKerr{0.0};
    glm::mat<3, 4, Scalar> CameraPenrose{0.0}; // 相机标架中 (0i, jk) 的实部和虚部。

    bool OtherUniverse() const { return CameraTopology.y < 0 || CameraTopology.z != 0; }
};

template <typename Scalar, typename Other>
TWorldSceneParameters<Scalar> SceneParameterCast(const TWorldSceneParameters<Other>& Source)
{
    TWorldSceneParameters<Scalar> Result;
    for (int Index = 0; Index < MaximumResidentDomains; ++Index)
        Result.Domains[Index] = DomainParameterCast<Scalar>(Source.Domains[Index]);
    Result.CameraFrame = Source.CameraFrame;
    Result.CameraEvent = Source.CameraEvent;
    Result.FrameTime = Scalar(Source.FrameTime);
    Result.CatalogTimeScale = Scalar(Source.CatalogTimeScale);
    Result.Quality = Scalar(Source.Quality);
    Result.FovRadians = Scalar(Source.FovRadians);
    Result.Resolution = Source.Resolution;
    Result.CausalSign = Source.CausalSign;
    Result.CameraDomain = Source.CameraDomain;
    Result.MaxSteps = Source.MaxSteps;
    Result.Debug = Source.Debug;
    Result.FadeRadiusRs = Scalar(Source.FadeRadiusRs);
    Result.CameraEnergyScale = Scalar(Source.CameraEnergyScale);
    Result.LensedStarArcs = Source.LensedStarArcs;
    Result.LensedStarArcThreshold = Scalar(Source.LensedStarArcThreshold);
    Result.PlanetVolumetricClouds = Source.PlanetVolumetricClouds;
    Result.BinaryOrbitFilter = Scalar(Source.BinaryOrbitFilter);
    Result.VolumeJitterTime = Scalar(Source.VolumeJitterTime);
    Result.BackgroundBrightness = Scalar(Source.BackgroundBrightness);
    Result.CameraRayBasis = Source.CameraRayBasis;
    Result.CameraRayRotation = Source.CameraRayRotation;
    Result.CameraRayBoost = Source.CameraRayBoost;
    Result.CameraTopology = Source.CameraTopology;
    Result.CameraSinglePosition = Source.CameraSinglePosition;
    Result.BackgroundShiftMax = Scalar(Source.BackgroundShiftMax);
    Result.CameraKerr = Source.CameraKerr;
    Result.CameraPenrose = Source.CameraPenrose;
    Result.MaterialSecondsHigh = Scalar(Source.MaterialSecondsHigh);
    Result.MaterialSecondsLow = Scalar(Source.MaterialSecondsLow);
    Result.CatalogSources = Source.CatalogSources;
    return Result;
}

using FWorldSceneGpu = TWorldSceneParameters<float>;
struct FWorldSceneCpu : TWorldSceneParameters<double>
{
    FWorldSceneCpu() = default;
    FWorldSceneCpu(TWorldSceneParameters<double> Parameters)
        : TWorldSceneParameters<double>(std::move(Parameters)) {}

    // 仅带电观者需要区分 Q 和 P；光线只读取合并后的度规项。
    std::array<glm::dvec2, MaximumResidentDomains> FieldCharges{};
    std::array<FConicHistory, MaximumResidentDomains> Histories;
    std::array<glm::dvec3, MaximumResidentDomains> ObservationOffsets{};
    std::array<bool, MaximumResidentDomains> ObservationReady{};
};

static_assert(offsetof(FWorldSceneGpu, FrameTime) == 80);
static_assert(offsetof(FWorldSceneGpu, Resolution) == 96);
static_assert(offsetof(FWorldSceneGpu, CameraRayBasis) == 144);
static_assert(offsetof(FWorldSceneGpu, MaterialSecondsHigh) == 288);
static_assert(offsetof(FWorldSceneGpu, LensedStarArcThreshold) == 296);
static_assert(offsetof(FWorldSceneGpu, PlanetVolumetricClouds) == 300);
static_assert(offsetof(FWorldSceneGpu, CatalogSources) == 304);
static_assert(offsetof(FWorldSceneGpu, Domains) == 320);
static_assert(offsetof(FWorldSceneGpu, CameraTopology) == 2176);
static_assert(offsetof(FWorldSceneGpu, CameraSinglePosition) == 2192);
static_assert(offsetof(FWorldSceneGpu, BackgroundShiftMax) == 2204);
static_assert(offsetof(FWorldSceneGpu, CameraKerr) == 2208);
static_assert(offsetof(FWorldSceneGpu, CameraPenrose) == 2224);
static_assert(sizeof(FWorldSceneGpu) == 2272);

void SetMaterialTime(FWorldSceneGpu& Parameters, double Seconds);

FWorldSceneCpu MakeCpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds);
// 显式空间原点只改变表示；单位、时间参考和世界轴保持不变。
FWorldSceneCpu MakeCpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds,
    const glm::dvec3& SpatialOriginMeters);
FWorldSceneGpu MakeGpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds);
}

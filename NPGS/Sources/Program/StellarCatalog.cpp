#include <bit>
#include "Engine/Shaders/Common/WorldSkyGrid.h"
#include "StellarCatalog.h"
#include "ObservationPrecision.inl"
#include "PlanetFarEstimate.h"
#include "BinaryMotion.h"
#include "ConicWorldline.h"
#include "Engine/Shaders/Common/BinaryStage.h"
#include <ranges>
#include "CatalogVisibility.h"
#include "PositiveBounds.h"
#include "BlackbodyRadiance.h"
#include "PlanetGiantPhotosphere.h"
#include "DenseSurfaceRadiometry.h"
#include "Engine/Shaders/Common/Radiometry.h"
#include "Engine/Core/System/Generators/StellarGenerator.h"
#include "Engine/Core/System/Generators/OrbitalGenerator.h"
#include <glm/gtc/quaternion.hpp>
#include <unordered_map>
#include <unordered_set>
#include "Engine/Core/Math/NumericConstants.h"

#include <algorithm>
#include <atomic>
#include <future>
#include <iostream>
#include <numeric>
#include <random>
#include <fstream>
#include <chrono>
#include <functional>
#include <execution>
#include <queue>
#include <mutex>
#include <thread>
#include <cstring>

namespace Npgs::World
{
#include "CatalogPersistentData.inl"

namespace
{
constexpr std::uint32_t FirstStarId = 1024;
const unsigned StarsPerField = [] {
    const char* Value = std::getenv("NPGS_STARS_PER_FIELD");
    std::uint64_t Count = Value ? std::stoull(Value) : 100000u;
    // 两组生成身份必须能由对象 ID 表示；这不是渲染缓冲容量。
    if (Count < 4 || Count % 4 != 0 || Count > (std::uint64_t(UINT32_MAX) - FirstStarId) / 2)
        throw std::invalid_argument("NPGS_STARS_PER_FIELD must be a positive multiple of four within the generated-ID namespace");
    return static_cast<unsigned>(Count);
}();
constexpr unsigned BatchCount = 8;
const unsigned StarsPerBatch = 2 * StarsPerField / BatchCount;
constexpr double Pi = 3.14159265358979323846;

// 两阶段轨道准备按连续区间分工；线程只写各自记录，阶段结束后才读取结果。
// 标准并行算法默认终止异常，显式转交给主线程以保留原来的坐标溢出报告。
template<class F>
void CatalogParallelFor(std::size_t Count, F&& Function, std::size_t Grain = 256)
{
    if (Count < 2 * Grain)
    {
        for (std::size_t I = 0; I < Count; ++I) Function(I);
        return;
    }
    std::array<std::size_t, 64> Chunks;
    std::size_t Workers = std::clamp<std::size_t>(std::thread::hardware_concurrency(), 1, Chunks.size());
    std::size_t Tasks = std::min(Workers, (Count + Grain - 1) / Grain);
    std::iota(Chunks.begin(), Chunks.begin() + Tasks, 0);
    std::exception_ptr Error;
    std::mutex ErrorMutex;
    std::for_each(std::execution::par, Chunks.begin(), Chunks.begin() + Tasks, [&](std::size_t Chunk) {
        try
        {
            for (auto I = Count * Chunk / Tasks; I < Count * (Chunk + 1) / Tasks; ++I) Function(I);
        }
        catch (...)
        {
            std::lock_guard Lock(ErrorMutex);
            if (!Error) Error = std::current_exception();
        }
    });
    if (Error) std::rethrow_exception(Error);
}

// 均匀圆盘在方向切平面的协方差为 r²(I-ddᵀ)/4；RGB 光量及一阶中心保持原定义。
void SetSkySourceMoments(FCatalogSkyNodeGpu& Node, const glm::dvec3& Direction,
                         const glm::dvec3& Flux, double AngularRadius, glm::vec4 Shape = glm::vec4(0.0f))
{
    auto Delta = Direction - glm::dvec3(Node.Cone);
    double Variance = 0.25 * AngularRadius * AngularRadius;
    auto Axis = glm::dvec3(Shape);
    double Square = glm::dot(Axis, Axis);
    double Polar = 1.0 / (1.0 + Shape.w * Square);
    auto Projected = Axis - Direction * glm::dot(Axis, Direction);
    double Flattening = (1.0 - Polar * Polar) / std::max(Square, 1e-30);
    for (int A = 0; A < 3; ++A) Node.First[A] = glm::vec4(Flux * Delta[A], 0.0);
    constexpr int Axes[6][2]{{0, 0}, {1, 1}, {2, 2}, {0, 1}, {0, 2}, {1, 2}};
    for (int M = 0; M < 6; ++M)
    {
        int A = Axes[M][0], B = Axes[M][1];
        double Covariance = Variance * (double(A == B) - Direction[A] * Direction[B]
            - Flattening * Projected[A] * Projected[B]);
        Node.Second[M] = glm::vec4(Flux * (Delta[A] * Delta[B] + Covariance), 0.0);
    }
}

// 角范围保留半径与距离的相关性；不能把远处最大半径配给子树最近源。
glm::dvec3 SkySurfaceFlux(const FCatalogStar& Star, const FCatalogMaterialGpu& Material,
    const glm::dvec3& Direction, double Distance, bool Disks)
{
    Disks = Disks && (Material.Content & 1) != 0;
    if ((!Disks && !(Material.Surface.ApparentRadius > 0.0f)) || !(Distance > 0.0)) return glm::dvec3(0.0);
    double Angle = std::clamp(std::abs(glm::dot(Direction, glm::dvec3(Star.SpinAxis))), 0.0, 1.0) * 8.0;
    unsigned Index = std::min(unsigned(Angle), 7u);
    glm::dvec3 Mean = glm::mix(glm::dvec3(Material.SurfaceMean[Index]),
        glm::dvec3(Material.SurfaceMean[Index + 1]), Angle - Index);
    if (Disks)
        Mean += glm::mix(glm::dvec3(Material.DiskMean[Index]),
            glm::dvec3(Material.DiskMean[Index + 1]), Angle - Index);
    double Radius = CatalogCompactRadius(Star, Material.Material) * CompactGravityRadius(Star) / Distance;
    return Mean * (Pi * Radius * Radius);
}

float SkySourceAngularSupport(const FCatalogSkyNodeGpu& Node)
{
    double Nearest = Node.Distance.x;
    return Nearest > 0.0 ? PositiveUpper(float((double(Node.Flux.w) + Node.Distance.w) / Nearest))
        : std::numeric_limits<float>::infinity();
}

double VisualY(const glm::dvec3& Radiance)
{
    return std::max(0.0, glm::dot(Radiance, glm::dvec3(0.2126, 0.7152, 0.0722)));
}

// theta 为世界 xy 平面的方位，phi 为离 +z 轴的极角。
glm::dvec3 GeneratedAxis(const glm::vec2& Angles)
{
    double Theta = Angles.x, Phi = Angles.y;
    return {std::sin(Phi) * std::cos(Theta), std::sin(Phi) * std::sin(Theta), std::cos(Phi)};
}

FCatalogStar MakeCatalogStar(const Astro::AStar& Generated, std::uint32_t Id, const FPosition& Center)
{
    using Phase = Astro::AStar::EEvolutionPhase;
    auto PhaseValue = Generated.GetEvolutionPhase();
    EStellarAppearance Appearance;
    switch (PhaseValue)
    {
    case Phase::kMainSequence:
    case Phase::kHeliumWhiteDwarf:
    case Phase::kCarbonOxygenWhiteDwarf:
    case Phase::kOxygenNeonMagnWhiteDwarf: Appearance = EStellarAppearance::Disk; break;
    case Phase::kRedGiant:
    case Phase::kCoreHeBurn:
    case Phase::kEarlyAgb:
    case Phase::kThermalPulseAgb:
    case Phase::kPostAgb: Appearance = EStellarAppearance::Giant; break;
    case Phase::kStellarBlackHole:
    case Phase::kMiddleBlackHole:
    case Phase::kSuperMassiveBlackHole: Appearance = EStellarAppearance::BlackHole; break;
    case Phase::kNeutronStar: Appearance = EStellarAppearance::NeutronStar; break;
    default: return {};
    }
    FCatalogStar Star;
    Star.Id = Id;
    Star.Position = Center;
    Star.MassKg = Generated.GetMass();
    Star.RadiusMeters = Generated.GetRadius();
    Star.AgeYears = Generated.GetAge();
    Star.Temperature = Generated.GetTeff();
    Star.Spin = Generated.GetSpin();
    Star.Oblateness = Appearance == EStellarAppearance::Disk ? Generated.GetOblateness() : 0.0f;
    Star.SpinAxis = glm::vec3(GeneratedAxis(Generated.GetNormal()));
    Star.FeH = Generated.GetFeH();
    Star.EvolutionPhase = int(PhaseValue);
    Star.Appearance = Appearance;
    if (Appearance == EStellarAppearance::NeutronStar)
    {
        Star.KerrSpin = DenseKerrSpinFromPeriod(Star);
        Star.Spin = DenseRotationPeriod(Star);
    }
    if (Appearance == EStellarAppearance::BlackHole)
    {
        // 生成器以 NaN 表示黑洞无恒星表面；渲染尺寸由质量定义的 Rs 给出。
        Star.RadiusMeters = 2953.339382 * Star.MassKg / kSolarMass;
        Star.Temperature = 0.0f;
    }
    if (!(Star.RadiusMeters > 0.0) || !std::isfinite(Star.MassKg) || !std::isfinite(Star.RadiusMeters))
        throw std::runtime_error("Stellar generator returned invalid size or mass");
    if (Appearance != EStellarAppearance::BlackHole)
    {
        Star.Radiance = glm::vec3(Radiometry::BlackbodyRadiance(Star.Temperature));
        Star.VisualIntensity = Pi * Star.RadiusMeters * Star.RadiusMeters * VisualY(Star.Radiance);
    }
    return Star;
}

// theta 为世界 xy 平面的方位，phi 为离 +z 轴的极角。
FKeplerOrbit AdaptOrbit(const Astro::FOrbit& Source, const glm::vec2& BaseNormal, double Mass,
                       double Axis, double Anomaly)
{
    double Theta = BaseNormal.x, Phi = BaseNormal.y;
    glm::dvec3 Normal = GeneratedAxis(BaseNormal);
    glm::dvec3 X(std::cos(Phi) * std::cos(Theta), std::cos(Phi) * std::sin(Theta), -std::sin(Phi));
    glm::dvec3 Y = glm::cross(Normal, X);
    double Node = Source.GetLongitudeOfAscendingNode();
    glm::dvec3 Ascending = std::cos(Node) * X + std::sin(Node) * Y;
    Normal = glm::angleAxis(double(Source.GetInclination()), Ascending) * Normal;
    FKeplerOrbit Orbit;
    Orbit.SemiMajorAxis = Axis * (glm::angleAxis(double(Source.GetArgumentOfPeriapsis()), Normal) * Ascending);
    Orbit.Normal = Normal;
    Orbit.Eccentricity = Source.GetEccentricity();
    Orbit.Prepare(Mass);
    Orbit.SetTrueAnomaly(Anomaly);
    return Orbit;
}

Astro::FStellarSystem RestoreSystem(const FCatalogSystem& Stored)
{
    Astro::FStellarSystem System;
    System.SetBaryNormal(Stored.Normal);
    for (unsigned I = 0; I < 2; ++I)
        if (Stored.Members[I]) System.StarsData().push_back(std::make_unique<Astro::AStar>(Stored.Stars[I].Restore()));
    return System;
}

struct FGeneratedBatch
{
    std::vector<FCatalogStar> Stars;
    std::vector<FCatalogSystem> Systems;
    std::vector<FCatalogOrbit> Orbits;
    std::vector<FCatalogMotion> Motions;
};

FGeneratedBatch GenerateBatch(unsigned Batch)
{
    using Generator = System::Generator::FStellarGenerator;
    std::seed_seq Seed{0x4e504753u, 20261016u, Batch};
    Generator Primary(Seed);
    Generator Companion(Seed, Generator::EStellarTypeGenerationOption::kRandom,
        Generator::EMultiplicityGenerationOption::kBinarySecondStar);
    std::mt19937_64 Positions(0x5354415253ull + Batch);
    std::normal_distribution<double> Normal;
    std::uniform_real_distribution<double> Uniform(0.0, 1.0);
    FGeneratedBatch Result;
    auto Center = FCoordinate::FromInteger(LightYearMeters).ScaledBy(100000);
    FPosition Origin{Batch < BatchCount / 2 ? -Center : Center, {}, {}};
    for (unsigned I = 0; I < StarsPerBatch;)
    {
        auto First = Primary.GenerateStar();
        unsigned Slot = I++;
        std::uint32_t Id = FirstStarId + Batch * StarsPerBatch + Slot;
        FCatalogSystem Stored;
        Stored.Id = 0x40000000u | Id;
        Stored.Seed = Id;
        Stored.Center = Origin.Offset(glm::dvec3(Normal(Positions), Normal(Positions), Normal(Positions))
            * (10.0 * double(LightYearMeters)));
        Stored.Normal = glm::vec2(OrbitTau * Uniform(Positions), std::acos(2.0 * Uniform(Positions) - 1.0));
        auto Star = MakeCatalogStar(First, Id, Stored.Center);
        if (!Star.Id) continue;
        Stored.Members[0] = Id;
        Stored.Stars[0] = FStoredStar::Store(First);
        std::vector<FCatalogStar> Members{Star};
        if (!First.GetIsSingleStar() && I < StarsPerBatch)
        {
            float Mass = First.GetInitialMass() / kSolarMass;
            Companion.SetMassLowerLimit(std::max(0.075f, 0.1f * Mass));
            Companion.SetMassUpperLimit(std::min(10.0f * Mass, 300.0f));
            Companion.SetLogMassSuggestDistribution(std::make_unique<Util::TNormalDistribution<>>(std::log10(Mass), 0.25f));
            double Age = First.GetAge();
            if (int(First.GetEvolutionPhase()) > 10) Age -= First.GetLifetime();
            auto Properties = Companion.GenerateBasicProperties(float(Age), First.GetFeH());
            auto Second = Companion.GenerateStar(Properties);
            auto Other = MakeCatalogStar(Second, FirstStarId + Batch * StarsPerBatch + I++, Stored.Center);
            if (Other.Id)
            {
                Stored.Members[1] = Other.Id;
                Stored.Stars[1] = FStoredStar::Store(Second);
                Members.push_back(Other);
            }
        }
        // 单星的盘面和自转共用同一个各向同性基准轴。
        if (Members.size() == 1) Stored.Normal = First.GetNormal();
        std::seed_seq OrbitSeed{20261016u, Stored.Seed};
        System::Generator::FOrbitalGenerator OrbitalGenerator(OrbitSeed);
        auto System = RestoreSystem(Stored);
        OrbitalGenerator.GenerateOrbitals(System, false);
        if (Members.size() == 2)
        {
            auto& Source = *System.OrbitsData()[0];
            double Mass = Members[0].MassKg + Members[1].MassKg;
            double Axis = double(Source.GetSemiMajorAxis()) + System.OrbitsData()[1]->GetSemiMajorAxis();
            auto Orbit = AdaptOrbit(Source, Stored.Normal, Mass, Axis, Source.ObjectsData()[0].GetInitialTrueAnomaly());
            auto OrbitIndex = std::uint32_t(Result.Orbits.size());
            Result.Orbits.push_back({Orbit, Stored.Center});
            for (unsigned J = 0; J < 2; ++J)
            {
                double Scale = (J == 0 ? Members[1].MassKg : -Members[0].MassKg) / Mass;
                Result.Motions.push_back({OrbitIndex, 0, Scale, std::abs(Scale) * Orbit.Bound()});
                Members[J].Motion = std::uint32_t(Result.Motions.size());
                Members[J].OrbitBound = Result.Motions.back().Bound;
            }
        }
        for (auto& Member : Members)
        {
            // 双星生成阶段会按系统轴更新成员自转方向。
            Member.SpinAxis = glm::vec3(GeneratedAxis(System.StarsData()[&Member - Members.data()]->GetNormal()));
            Member.System = std::uint32_t(Result.Systems.size() + 1);
            Member.ParentId = Stored.Id;
            const auto& Initial = Stored.Stars[&Member - Members.data()].Extended;
            if (Initial.bHasPlanets && Initial.FeH >= -2.0f)
                Member.PlanetaryBound = 2.0 * 45.0 * 149597870700.0 * std::max(1.0, double(Initial.InitialMass) / kSolarMass)
                    * std::max(1.0, double(Initial.InitialMass) / Initial.Mass);
            Result.Stars.push_back(Member);
        }
        Result.Systems.push_back(Stored);
    }
    return Result;
}
}

void FStellarCatalog::Generate()
{
    LoadCatalog(std::filesystem::path("Cache/StellarSystems-v1") / (std::to_string(StarsPerField) + ".bin"), true);
}

void FStellarCatalog::Load(const std::filesystem::path& CatalogPath)
{
    LoadCatalog(CatalogPath, false);
}

void FStellarCatalog::LoadCatalog(const std::filesystem::path& CachePath, bool GenerateMissing)
{
    if (_PendingSystem.valid()) _PendingSystem.get();
    _SystemRequests.clear();
    _ObservedSystemTimes.clear();
    _OrbitSystems.clear();
    _OrbitSystemsSourceCount = 0;
    _PendingObservations.clear();
    _DynamicObservationSlots.clear();
    _PreparedObservationContextStamp = 0;
    _ObservationWorkingSet.clear();
    _ObservationLastUsed.clear();
    _JointPreparedTimes.clear();
    _PreparedJointSlots.clear();
    _WorldlineBlocks.clear();
    if (_PendingSky.valid()) _PendingSky.get();
    _PendingSkyChanges.clear();
    _Skies.clear();
    _Frame = {};
    _ObservationSlots.clear();
    _Frame.Observations.reset();
    _Frame.ObservationVersions.reset();
    _Frame.ObservationSystems.reset();
    _MotionPrepared = false;
    _DirtyMotions.clear();
    _PreviousCamera = {};
    _PreviousRealTime = 0.0;
    _BlackbodyExponent = -1.0f;
    _Frame.MaximumDiskRadius = 0.0f;
    _Frame.MaximumDiskIntensity = 0.0;
    _Stars.clear();
    _SnapshotOriginalStars.clear();
    _AddedStarIds.clear();
    _SurfaceIndices.clear();
    _Frame.Surfaces.reset();
    _PlanetPhysical.clear();
    _PersistentData = {};
    _PlanetIndices.clear();
    _Frame.Planets.reset();
    _Topology.clear();
    _Bounds.clear();
    _Parents.clear();
    _StarLeaves.clear();
    _BuildPositions.clear();
    _InitialBlackHole = 0;
    _SystemPhotometry.clear();
    _Frame.SystemPhotometryModels.clear();
    _SystemPhotometrySlots.clear();
    _SystemPhotometryIds.clear();
    _SystemPhotometryCompact.clear();
    _Frame.SystemPhotometries.clear();
    _SystemRadiometryRadii.clear();
    _PreparedPlanetRadiometry.clear();
    _AddedSystemIds.clear();
    _Systems.clear(); _Orbits.clear(); _Motions.clear(); _IdToIndex.clear();
    _JointOrbits.clear(); _JointHistories.clear(); _JointWorldlines.clear(); _SystemIds.clear();
    _MotionSelection.Valid = false;
    _OrbitReferences.clear();
    _OrbitReferenceSlots.clear();
    if (GenerateMissing) std::filesystem::create_directories(CachePath.parent_path());
    _SourcePath = std::filesystem::absolute(CachePath).lexically_normal();
    struct FCacheHeader { std::uint64_t Magic; std::uint32_t StarSize, SystemSize, OrbitSize, MotionSize; };
    FCacheHeader Header{0x4e50475320261026ull, sizeof(FCatalogStar), sizeof(FCatalogSystem), sizeof(FCatalogOrbit), sizeof(FCatalogMotion)};
    FCacheHeader StoredHeader{};
    std::ifstream CacheIn(CachePath, std::ios::binary);
    auto Read = [&](auto& Values, std::size_t StoredStride = 0) {
        if (!StoredStride) StoredStride = sizeof(Values[0]);
        std::uint32_t Count = 0;
        CacheIn.read(reinterpret_cast<char*>(&Count), sizeof(Count));
        auto Position = CacheIn.tellg();
        auto Bytes = std::uint64_t(Count) * StoredStride;
        auto FileBytes = std::filesystem::file_size(CachePath);
        if (!CacheIn || Position < 0 || std::uint64_t(Position) > FileBytes
            || Bytes > FileBytes - std::uint64_t(Position))
        {
            CacheIn.setstate(std::ios::failbit);
            return;
        }
        Values.resize(Count);
        if (StoredStride == sizeof(Values[0]))
            CacheIn.read(reinterpret_cast<char*>(Values.data()), Bytes);
        else
            for (auto& Value : Values) CacheIn.read(reinterpret_cast<char*>(&Value), StoredStride);
    };
    constexpr std::size_t LegacyStarSize = (offsetof(FCatalogStar, KerrSpin) + alignof(FCatalogStar) - 1)
        / alignof(FCatalogStar) * alignof(FCatalogStar);
    CacheIn.read(reinterpret_cast<char*>(&StoredHeader), sizeof(Header));
    constexpr std::size_t KeplerOrbitSize = offsetof(FCatalogOrbit, Kind);
    bool LegacyOrbit = StoredHeader.OrbitSize == KeplerOrbitSize;
    bool CompatibleOrbit = LegacyOrbit || StoredHeader.OrbitSize == Header.OrbitSize;
    bool Legacy = StoredHeader.Magic == 0x4e50475320261020ull && StoredHeader.StarSize == LegacyStarSize
        && StoredHeader.SystemSize == Header.SystemSize && CompatibleOrbit
        && StoredHeader.MotionSize == Header.MotionSize;
    bool PreviousShape = StoredHeader.Magic == 0x4e50475320261023ull
        && StoredHeader.StarSize == (offsetof(FCatalogStar, Oblateness) + alignof(FCatalogStar) - 1)
            / alignof(FCatalogStar) * alignof(FCatalogStar)
        && StoredHeader.SystemSize == Header.SystemSize && CompatibleOrbit
        && StoredHeader.MotionSize == Header.MotionSize;
    bool PreviousOrbit = StoredHeader.Magic == 0x4e50475320261024ull
        && StoredHeader.StarSize == Header.StarSize && StoredHeader.SystemSize == Header.SystemSize
        && LegacyOrbit && StoredHeader.MotionSize == Header.MotionSize;
    if (CacheIn && (Legacy || PreviousShape || PreviousOrbit || std::memcmp(&Header, &StoredHeader, sizeof(Header)) == 0))
    {
        Read(_Stars, StoredHeader.StarSize); Read(_Systems); Read(_Orbits, StoredHeader.OrbitSize); Read(_Motions);
        if (Legacy || PreviousShape)
            for (auto& Star : _Stars)
            {
                Star.Oblateness = 0.0f;
                if (Star.Appearance != EStellarAppearance::Disk || Star.System == 0 || Star.System > _Systems.size()) continue;
                const auto& System = _Systems[Star.System - 1];
                for (unsigned Member = 0; Member < System.Members.size(); ++Member)
                    if (System.Members[Member] == Star.Id) Star.Oblateness = System.Stars[Member].Oblateness;
            }
        if (Legacy)
            for (auto& Star : _Stars)
            {
                Star.KerrSpin = Star.Appearance == EStellarAppearance::NeutronStar ? DenseKerrSpinFromPeriod(Star) : 0.0f;
                if (Star.Appearance == EStellarAppearance::NeutronStar) Star.Spin = DenseRotationPeriod(Star);
            }
    }
    if (!CacheIn) { _Stars.clear(); _Systems.clear(); _Orbits.clear(); _Motions.clear(); }
    if (_Stars.empty())
    {
        if (!GenerateMissing) throw std::runtime_error("Invalid or unsupported stellar catalog: " + CachePath.string());
        std::seed_seq Seed{20261016u};
        System::Generator::FStellarGenerator InitializeTables(Seed);
        std::array<std::future<FGeneratedBatch>, BatchCount> Jobs;
        for (unsigned I = 0; I < BatchCount; ++I) Jobs[I] = std::async(std::launch::async, GenerateBatch, I);
        for (auto& Job : Jobs)
        {
            auto Batch = Job.get();
            for (auto& Star : Batch.Stars)
            {
                Star.System += std::uint32_t(_Systems.size());
                if (Star.Motion) Star.Motion += std::uint32_t(_Motions.size());
            }
            for (auto& Motion : Batch.Motions) Motion.Orbit += std::uint32_t(_Orbits.size());
            _Stars.insert(_Stars.end(), Batch.Stars.begin(), Batch.Stars.end());
            _Systems.insert(_Systems.end(), Batch.Systems.begin(), Batch.Systems.end());
            _Orbits.insert(_Orbits.end(), Batch.Orbits.begin(), Batch.Orbits.end());
            _Motions.insert(_Motions.end(), Batch.Motions.begin(), Batch.Motions.end());
        }
        CacheIn.close();
        std::ofstream Out(CachePath, std::ios::binary | std::ios::trunc);
        Out.write(reinterpret_cast<const char*>(&Header), sizeof(Header));
        auto Write = [&](const auto& Values) {
            auto Count = std::uint32_t(Values.size());
            Out.write(reinterpret_cast<const char*>(&Count), sizeof(Count));
            Out.write(reinterpret_cast<const char*>(Values.data()), Count * sizeof(Values[0]));
        };
        Write(_Stars); Write(_Systems); Write(_Orbits); Write(_Motions);
        if (!Out) throw std::runtime_error("Cannot save stellar systems");
    }
    _SystemMembers.assign(_Systems.size(), {});
    for (std::uint32_t I = 0; I < _Systems.size(); ++I)
        if (!_SystemIds.emplace(_Systems[I].Id, I).second)
            throw std::runtime_error("Duplicate catalog system identity");
    for (std::uint32_t I = 0; I < _Stars.size(); ++I)
    {
        const auto& Star = _Stars[I];
        if (Star.Id == 0 || !_IdToIndex.emplace(Star.Id, I).second
            || Star.System > _Systems.size() || Star.Motion > _Motions.size()
            || unsigned(Star.Appearance) > unsigned(EStellarAppearance::Planet))
            throw std::runtime_error("Invalid catalog object identity or reference");
        if (_Stars[I].System) _SystemMembers[_Stars[I].System - 1].push_back(_Stars[I].Id);
    }
    for (std::size_t I = 0; I < _Motions.size(); ++I)
        if (_Motions[I].Orbit >= _Orbits.size() || _Motions[I].Parent > I)
            throw std::runtime_error("Invalid catalog orbit hierarchy");
    _Frame.Motions = std::make_shared<std::vector<FCatalogMotionGpu>>(_Motions.size() + 1);
    _Frame.MotionVersions = std::make_shared<std::vector<std::uint32_t>>(_Motions.size() + 1);
    std::array<unsigned, 6> Counts{};
    for (const auto& Star : _Stars)
    {
        ++Counts[unsigned(Star.Appearance)];
        if (_InitialBlackHole == 0 && Star.Appearance == EStellarAppearance::BlackHole)
            _InitialBlackHole = Star.Id;
    }
    if (GenerateMissing && _InitialBlackHole == 0)
        throw std::runtime_error("No black hole generated in demo fields");
    _BuildPositions.reserve(_Stars.size());
    for (const auto& Star : _Stars) _BuildPositions.push_back(Star.Position.RelativeTo({}));
    std::vector<std::uint32_t> Order(_Stars.size());
    std::iota(Order.begin(), Order.end(), 0u);
    _Parents.reserve(2 * _Stars.size() - 1);
    _Topology.reserve(2 * _Stars.size() - 1);
    _Bounds.reserve(2 * _Stars.size() - 1);
    _StarLeaves.resize(_Stars.size());
    Build(Order, 0, Order.size());
    BuildPages(Order);
    // Surface tables and planetary slots are now complete. Fit each node once, children first.
    _SystemRadiometryRadii.assign(_Systems.size(), -1.0);
    for (std::size_t Index = _Topology.size(); Index-- > 0;) RefitBounds(std::uint32_t(Index));
    _BuildPositions.clear();
    _BuildPositions.shrink_to_fit();
    std::cout << "STELLAR_CATALOG source=" << CachePath.string() << " supported=" << _Stars.size()
        << " disk=" << Counts[0] << " giant=" << Counts[1] << " blackHole=" << Counts[2]
        << " neutron=" << Counts[3] << " nodes=" << _Topology.size() << std::endl;
}

std::uint32_t FStellarCatalog::Build(std::vector<std::uint32_t>& Order, std::size_t Begin, std::size_t End)
{
    auto Index = std::uint32_t(_Topology.size());
    _Topology.emplace_back();
    _Bounds.emplace_back();
    _Parents.push_back(0xffffffffu);
    if (End - Begin == 1)
    {
        _Topology[Index].Star = int(Order[Begin]);
        _StarLeaves[Order[Begin]] = Index;
    }
    else
    {
        glm::dvec3 Minimum = _BuildPositions[Order[Begin]], Maximum = Minimum;
        for (auto I = Begin + 1; I < End; ++I)
        {
            Minimum = glm::min(Minimum, _BuildPositions[Order[I]]);
            Maximum = glm::max(Maximum, _BuildPositions[Order[I]]);
        }
        auto Extent = Maximum - Minimum;
        int Axis = Extent.y > Extent.x ? 1 : 0;
        if (Extent.z > Extent[Axis]) Axis = 2;
        auto Middle = Begin + (End - Begin) / 2;
        std::nth_element(Order.begin() + Begin, Order.begin() + Middle, Order.begin() + End,
            [&](auto A, auto B) { return _BuildPositions[A][Axis] < _BuildPositions[B][Axis]; });
        auto Left = Build(Order, Begin, Middle);
        auto Right = Build(Order, Middle, End);
        _Parents[Left] = _Parents[Right] = Index;
    }
    // 深度优先线性 BVH，End 指向整个子树之后。遍历无需递归或固定容量栈。
    _Topology[Index].End = std::uint32_t(_Topology.size());
    return Index;
}

void FStellarCatalog::RefitBounds(std::uint32_t Index)
{
    auto& Bounds = _Bounds[Index];
    const auto PreviousOrigin = Bounds.Origin;
    const auto PreviousMinimum = Bounds.Minimum, PreviousMaximum = Bounds.Maximum;
    const auto PreviousOrbitBound = Bounds.MaximumOrbitBound;
    if (_Topology[Index].Star >= 0)
    {
        const auto& Star = _Stars[_Topology[Index].Star];
        Bounds.Origin = Star.Position;
        Bounds.Minimum = glm::dvec3(-SourceBound(Star) - Star.OrbitBound);
        Bounds.Maximum = -Bounds.Minimum;
        Bounds.MaximumIntensity = Star.VisualIntensity;
        Bounds.MaximumPlanetaryBound = Star.PlanetaryBound;
        if (Star.System && _Systems[Star.System - 1].PlanetsGenerated)
            Bounds.MaximumPlanetaryBound = std::max(Bounds.MaximumPlanetaryBound,
                SystemRadiometryRadius(Star.System - 1)
                    + glm::length(Star.Position.RelativeTo(_Systems[Star.System - 1].Center)));
        Bounds.MaximumPlanetRadiometryRadius = 0.0;
        if (Star.Appearance == EStellarAppearance::Planet)
            Bounds.MaximumPlanetRadiometryRadius = CanMergeSystemPhotometry(Star)
                ? SystemRadiometryRadius(Star.System - 1)
                    + glm::length(Star.Position.RelativeTo(_Systems[Star.System - 1].Center))
                : std::numeric_limits<double>::infinity();
        Bounds.MaximumOrbitBound = Star.OrbitBound;
        Bounds.RadiantPower = HasCompactSpacetime(Star.Appearance)
            ? glm::dvec3(0.0) : Pi * Star.RadiusMeters * Star.RadiusMeters * glm::dvec3(Star.Radiance);
        Bounds.RadiantCenter = glm::dvec3(0.0);
        if (HasCompactSpacetime(Star.Appearance))
            Bounds.MaximumHoleRadius = SourceBound(Star) / 1.135;
    }
    else
    {
        const auto& Left = _Bounds[Index + 1];
        const auto& Right = _Bounds[_Topology[Index + 1].End];
        Bounds.Origin = Left.Origin;
        auto Offset = Right.Origin.RelativeTo(Bounds.Origin);
        // 先作定点坐标差；每层向外扩舍入裕量，不以宇宙绝对 double 坐标筛近景。
        auto Margin = (glm::abs(Offset) + glm::abs(Right.Minimum) + glm::abs(Right.Maximum)) * 1e-14;
        Bounds.Minimum = glm::min(Left.Minimum, Offset + Right.Minimum - Margin);
        Bounds.Maximum = glm::max(Left.Maximum, Offset + Right.Maximum + Margin);
        Bounds.MaximumIntensity = std::max(Left.MaximumIntensity, Right.MaximumIntensity);
        Bounds.MaximumHoleRadius = std::max(Left.MaximumHoleRadius, Right.MaximumHoleRadius);
        Bounds.MaximumPlanetaryBound = std::max(Left.MaximumPlanetaryBound, Right.MaximumPlanetaryBound);
        Bounds.MaximumPlanetRadiometryRadius = std::max(Left.MaximumPlanetRadiometryRadius,
            Right.MaximumPlanetRadiometryRadius);
        Bounds.MaximumOrbitBound = std::max(Left.MaximumOrbitBound, Right.MaximumOrbitBound);
        Bounds.RadiantPower = Left.RadiantPower + Right.RadiantPower;
        double LeftWeight = VisualY(Left.RadiantPower), RightWeight = VisualY(Right.RadiantPower);
        double Weight = LeftWeight + RightWeight;
        Bounds.RadiantCenter = Weight > 0.0 ? (Left.RadiantCenter * LeftWeight
            + (Offset + Right.RadiantCenter) * RightWeight) / Weight : glm::dvec3(0.0);
    }
    // 发光变化不改变运动候选；仅沿筛选真正读取的空间边界失效。
    if (Bounds.Origin != PreviousOrigin || Bounds.Minimum != PreviousMinimum
        || Bounds.Maximum != PreviousMaximum || Bounds.MaximumOrbitBound != PreviousOrbitBound)
        _MotionSelection.Valid = false;
}

FRadiantQuery FStellarCatalog::QueryRadiantSources(const FPosition& Receiver, double RegionRadius, double Seconds,
    double MaximumAngle, double RelativeDistanceError) const
{
    if (!(RegionRadius >= 0.0 && MaximumAngle >= 0.0 && RelativeDistanceError >= 0.0))
        throw std::invalid_argument("Invalid illumination query tolerance");
    FRadiantQuery Query;
    auto AppendSource = [&](std::uint32_t Source, std::uint32_t NodeIndex) {
        const auto& Star = _Stars[Source];
        // 照明精度与相机像素角分离；源年代由同一观测上下文选择，接收地点只影响局部几何与 Flux。
        auto State = Observed(Star.Id, Receiver, 0.0, 0.0);
        auto Relative = State.Position.RelativeTo(Receiver);
        double Distance = glm::length(Relative);
        glm::dvec3 Power = _Bounds[NodeIndex].RadiantPower;
        double Radius = Star.RadiusMeters;
        if (HasCompactSpacetime(Star.Appearance))
        {
            const auto& Material = _Frame.Materials->Entries[_StarMaterials[Source]];
            Power = Distance > 0.0 ? SkySurfaceFlux(Star, Material, Relative / Distance, Distance,
                _Frame.Options.w != 0) * (Distance * Distance) : glm::dvec3(0.0);
            Radius = CatalogCompactRadius(Star, Material.Material) * CompactGravityRadius(Star);
        }
        if (VisualY(Power) == 0.0) return;
        Query.Samples.push_back({Relative, Power, State.Velocity, Radius, Radius, Source, NodeIndex});
    };
    for (std::uint32_t Index = 0; Index < _Topology.size();)
    {
        ++Query.Visited;
        const auto& Node = _Topology[Index];
        const auto& Bound = _Bounds[Index];
        if (VisualY(Bound.RadiantPower) == 0.0)
        {
            Index = Node.End;
            continue;
        }
        auto Relative = Bound.Origin.RelativeTo(Receiver) + Bound.RadiantCenter;
        double Distance = glm::length(Relative);
        double Radius = glm::length(glm::max(glm::abs(Bound.Minimum - Bound.RadiantCenter),
            glm::abs(Bound.Maximum - Bound.RadiantCenter)));
        double Reach = Radius + RegionRadius;
        // (D/(D-Reach))²-1 是逆平方因子最坏相对误差；不以总日面亮度剔除夜面源。
        double Fraction = Reach / Distance;
        bool Merge = Node.Star < 0 && Fraction < 1.0
            && Fraction <= std::sin(MaximumAngle)
            && Fraction * (2.0 - Fraction) <= RelativeDistanceError * (1.0 - Fraction) * (1.0 - Fraction);
        if (Merge)
        {
            Query.Samples.push_back({Relative, Bound.RadiantPower, glm::dvec3(0.0), 0.0,
                Radius, 0xffffffffu, Index});
            Index = Node.End;
            continue;
        }
        ++Index;
        if (Node.Star < 0) continue;
        AppendSource(std::uint32_t(Node.Star), Index - 1u);
    }
    // 普通源可聚合；致密源的盘/喷流方向性单独求值，不能让它迫使普通子树全展开。
    for (auto Source : _Holes)
        AppendSource(Source, _StarLeaves[Source]);

    return Query;
}

void FStellarCatalog::ReserveObjectId(std::uint32_t Id)
{
    // 高两位已由生成目录分别用于系统和行星身份；动态实例使用普通对象区间。
    if (_NextDynamicObjectId == 0)
    {
        _NextDynamicObjectId = FirstStarId;
        for (const auto& Star : _Stars)
            if (Star.Id < 0x40000000u) _NextDynamicObjectId = std::max(_NextDynamicObjectId, Star.Id + 1u);
    }
    if (Id < 0x40000000u) _NextDynamicObjectId = std::max(_NextDynamicObjectId, Id + 1u);
}

std::vector<std::uint32_t> FStellarCatalog::AllocateObjectIds(std::size_t Count)
{
    if (_NextDynamicObjectId == 0)
    {
        _NextDynamicObjectId = FirstStarId;
        for (const auto& Star : _Stars) ReserveObjectId(Star.Id);
    }
    if (Count > 0x40000000ull - _NextDynamicObjectId)
        throw std::length_error("Dynamic object identity namespace exhausted");
    std::vector<std::uint32_t> Ids(Count);
    std::iota(Ids.begin(), Ids.end(), _NextDynamicObjectId);
    _NextDynamicObjectId += std::uint32_t(Count);
    return Ids;
}

void FStellarCatalog::AddStars(const std::vector<FCatalogStar>& Stars)
{
    if (Stars.empty()) return;
    std::unordered_set<std::uint32_t> Added;
    for (const auto& Star : Stars)
        if (!Star.Id || _IdToIndex.contains(Star.Id) || _SystemIds.contains(Star.Id) || !Added.insert(Star.Id).second)
            throw std::invalid_argument("Catalog object identity is missing or already registered");
    AppendStars(Stars);
    for (const auto& Star : Stars)
    {
        ReserveObjectId(Star.Id);
        _AddedStarIds.push_back(Star.Id);
    }
}

const FCatalogStar* FStellarCatalog::Find(std::uint32_t Id) const
{
    auto It = _IdToIndex.find(Id);
    return It != _IdToIndex.end() ? &_Stars[It->second] : nullptr;
}

const FPlanetPhysical* FStellarCatalog::PlanetPhysical(std::uint32_t Id) const
{
    auto It = _PlanetPhysical.find(Id);
    return It != _PlanetPhysical.end() ? &It->second : nullptr;
}

const FPlanetGpu* FStellarCatalog::PlanetSurface(std::uint32_t Id) const
{
    auto It = _PlanetIndices.find(Id);
    return It != _PlanetIndices.end() ? &_Frame.Planets->Entries[It->second] : nullptr;
}

bool FStellarCatalog::SetPlanetPhysical(std::uint32_t Id, const FPlanetPhysical& Physical)
{
    const auto* Star = Find(Id);
    if (!Star || Star->Appearance != EStellarAppearance::Planet) return false;
    CollectSky();
    _PlanetPhysical[Id] = Physical;
    _Stars[std::size_t(Star-_Stars.data())].Oblateness=Physical.Oblateness;
    RefreshPlanet(*Star);
    auto Source = std::uint32_t(Star - _Stars.data());
    RefitSources(std::span(&Source, 1));
    return true;
}

glm::vec3 FStellarCatalog::GeneratePlanetSpinAxis(const FCatalogStar& Planet, const FKeplerOrbit& Orbit,
    bool Synchronous)
{
    auto Type = static_cast<Astro::APlanet::EPlanetType>(Planet.EvolutionPhase);
    glm::dvec3 Normal = glm::normalize(Orbit.Normal);
    // 两体潮汐对齐终态或气体盘吸积对齐初态；尚未模拟 Cassini 态和卫星迁移激发。
    if (Synchronous || Type == Astro::APlanet::EPlanetType::kGasGiant
        || Type == Astro::APlanet::EPlanetType::kHotGasGiant)
        return glm::vec3(Normal);

    // 独立种子不改变既有质量、轨道及卫星生成序列；仅在创建目录对象时采样。
    std::seed_seq Seed{20261022u, Planet.Id, 0x6f626c71u};
    std::mt19937 Random(Seed);
    auto Uniform = [&] { return (double(Random()) + 0.5) / 4294967296.0; };
    // 巨碰撞模型的各向同性自旋先验；冰质对象缺乏形成史时也使用此无优选方向先验。
    // p(epsilon)=sin(epsilon)/2，不将大倾角或逆行人为压成少数。
    double OneMinusCosine = 2.0 * Uniform(), Azimuth = OrbitTau * Uniform();
    double Sine = std::sqrt(OneMinusCosine * (2.0 - OneMinusCosine));
    glm::dvec3 Reference = std::abs(Normal.x) < 0.9 ? glm::dvec3(1, 0, 0) : glm::dvec3(0, 0, 1);
    glm::dvec3 Right = glm::normalize(glm::cross(Reference, Normal));
    glm::dvec3 Tangent = std::cos(Azimuth) * Right + std::sin(Azimuth) * glm::cross(Normal, Right);
    return glm::vec3((1.0 - OneMinusCosine) * Normal + Sine * Tangent);
}

double FStellarCatalog::PlanetRotation(const FCatalogStar& Star, FInstant SurfaceTime) const
{
    if (Star.Spin == 0.0f) return 0.0;
    double Period = Star.Spin;
    if (Star.Motion)
    {
        const auto& Orbit = _Orbits[_Motions[Star.Motion - 1].Orbit];
        // 锁定使用与平均近点角完全相同的周期。偏心轨道仍保留 f-M 天平动。
        if (Orbit.Kind == ECatalogOrbitKind::Kepler && Star.Spin == float(Orbit.Elements.PeriodSeconds))
            Period = Orbit.Elements.PeriodSeconds;
    }
    return OrbitTau * DurationRemainder(SurfaceTime.SinceEpoch, std::abs(Period)) / Period;
}

void FStellarCatalog::RefreshPlanet(const FCatalogStar& Star)
{
    if (Star.Appearance != EStellarAppearance::Planet) return;
    if (!_Frame.Planets) _Frame.Planets = std::make_shared<FPlanetTable>();
    const auto* Physical = PlanetPhysical(Star.Id);
    const FKeplerOrbit* StellarOrbit = nullptr;
    bool DirectOrbit = false;
    if (Star.Motion && glm::dot(Star.SpinAxis,Star.SpinAxis) > 0)
    {
        // 卫星沿父链寻找绕恒星的轨道；使用同一目录运动，避免把月球轨道面当全年太阳黄道。
        auto Link = Star.Motion;
        auto Parent = Find(Star.ParentId);
        while (Parent && Parent->Appearance == EStellarAppearance::Planet && Parent->Motion)
        {
            Link = Parent->Motion;
            Parent = Find(Parent->ParentId);
        }
        const auto& Orbit = _Orbits[_Motions[Link-1].Orbit];
        if (Orbit.Kind == ECatalogOrbitKind::Kepler) StellarOrbit = &Orbit.Elements;
        DirectOrbit = Link == Star.Motion && Parent && Parent->Appearance != EStellarAppearance::Planet;
    }
    PublishPlanet(Star, PreparePlanet(Star, Physical, StellarOrbit, DirectOrbit, _Frame.Planets->Droplets));
}

FStellarCatalog::FPreparedPlanet FStellarCatalog::PreparePlanet(const FCatalogStar& Star,
    const FPlanetPhysical* Physical, const FKeplerOrbit* StellarOrbit, bool DirectOrbit, FPlanetDropletTable& Droplets)
{
    double ObliquityCosine = 1.0;
    glm::dvec3 Substellar(0.0);
    double Eccentricity = -1.0;
    if (StellarOrbit && glm::dot(Star.SpinAxis, Star.SpinAxis) > 0.0f)
    {
        ObliquityCosine = glm::dot(glm::normalize(glm::dvec3(Star.SpinAxis)), StellarOrbit->Normal);
        if (DirectOrbit && Star.Spin == float(StellarOrbit->PeriodSeconds)
            && ObliquityCosine >= 1.0 - 8.0 * std::numeric_limits<double>::epsilon())
        {
            // 地表零时刻与世界轴重合，平均星下点在物体系中固定，卫星锁定母行星不满足此条件。
            auto Rotation = glm::angleAxis(StellarOrbit->MeanAt(FInstant{}), StellarOrbit->Normal);
            Substellar = Rotation * -glm::normalize(StellarOrbit->SemiMajorAxis);
            Eccentricity = StellarOrbit->Eccentricity;
        }
    }
    auto Value = MakePlanetSurface(Physical ? *Physical : FPlanetPhysical{}, Star.MassKg,
        Star.RadiusMeters, Star.Temperature, Star.EvolutionPhase, Star.Id, Star.SpinAxis, Star.Spin,
        ObliquityCosine, Star.AgeYears, Substellar, Eccentricity);
    const auto& Weather = Physical ? Physical->Weather : FPlanetWeatherPhysical{};
    bool Giant = !PlanetHasHardSurface(Star.EvolutionPhase);
    double IceGiantFraction = Giant && Star.EvolutionPhase != 7 && Star.EvolutionPhase != 10 ? 1.0 : 0.0;
    double CloudReference = !Giant && Value.Ocean.x > 0.0f ? Value.Terrain.z : 0.0;
    // The generated temperature belongs to the mean condensed surface.
    // Sea level relocates this reference; it is not another lapse ascent.
    double CloudTemperature = Star.Temperature;
    double CloudPressure = Value.Rayleigh.w > 0.0f ? double(Value.Thermal.w)
        * std::exp(-CloudReference / Value.Rayleigh.w) : Value.Thermal.w;
    auto Layers = MakePlanetCloudLayers(Weather, Star.RadiusMeters, Value.OceanWaves.x,
        CloudTemperature, CloudPressure, Value.Chemistry.x,
        Physical ? Physical->OceanMassKg() : 0.0, Value.SpinAxis.w, Value.OceanWaves.y,
        Giant, CloudReference, IceGiantFraction);
    if (Giant)
        AddPlanetGiantPhotosphere(Layers, Weather, Star.RadiusMeters, Value.OceanWaves.x,
            CloudTemperature, CloudPressure, Value.Chemistry.x, Value.SpinAxis.w, Value.OceanWaves.y, IceGiantFraction);
    Value.State.w = 0u;
    for (auto& Layer : Layers)
    {
        if (!(Layer.Shape.z > 0.0f)) continue;
        if(Giant) Layer.Dynamics.z=float(PlanetGiantCloudAbundance(Weather,3,IceGiantFraction));
        if (Layer.State.w == 0u)
        {
            auto Model = AcquirePlanetDroplet(Droplets, EPlanetCondensate(Layer.State.x),
                Layer.Microphysics.x, Layer.Microphysics.y);
            const auto* Optical = Droplets.Values.data() + Model * PlanetDropletStride;
            float VolumeFraction = Layer.Shape.z / Layer.Microphysics.z;
            Layer.Extinction = glm::vec4(glm::vec3(Optical[0]) * VolumeFraction, Optical[0].w);
            Layer.Scattering = glm::vec4(glm::vec3(Optical[1]) * VolumeFraction, Layer.Scattering.w);
            Layer.State.y = Model;
        }
        else if (Layer.State.w == 1u)
        {
            float Temperature = Value.Thermal.x * std::exp(-Value.Climate.Control.x * Layer.Shape.x / Value.Thermal.x);
            auto Envelope = Radiometry::ThermalRadiance(Temperature);
            Value.Climate.ThermalEmission.w = std::max(Value.Climate.ThermalEmission.w,
                std::max({Envelope.x, Envelope.y, Envelope.z}));
        }
        Value.Shape.z = std::max(Value.Shape.z, Layer.Shape.y);
        ++Value.State.w;
    }
    auto Aurora = Physical ? MakePlanetAurora(Physical->Aurora, Physical->MagneticField,
        Star.SpinAxis, Value.Rayleigh.w, Value.Thermal.w / Value.OceanWaves.x, Value.Chemistry.x)
        : FPlanetAuroraGpu{};
    Value.Shape.z = std::max(Value.Shape.z, Aurora.Profile.w);
    auto Airglow = Physical ? MakePlanetAirglow(Physical->Airglow, Value.Thermal.w, Value.Rayleigh.w)
        : std::array<FPlanetAirglowLineGpu, 3>{};
    for (const auto& Line : Airglow) Value.Shape.z = std::max(Value.Shape.z, Line.Profile.w);
    return {Value, Layers, {Aurora, Airglow}};
}

void FStellarCatalog::PublishPlanet(const FCatalogStar& Star, const FPreparedPlanet& Prepared)
{
    if (!_Frame.Planets) _Frame.Planets = std::make_shared<FPlanetTable>();
    auto& Table = *_Frame.Planets;
    auto [It, Added] = _PlanetIndices.try_emplace(Star.Id, std::uint32_t(Table.Entries.size()));
    if (Added)
    {
        Table.Entries.emplace_back();
        Table.Clouds.emplace_back();
        Table.Emission.emplace_back();
        Table.Owners.push_back(Star.Id);
        Table.Versions.push_back(0);
    }
    Table.Emission[It->second] = Prepared.Emission;
    Table.Clouds[It->second] = Prepared.Clouds;
    Table.Entries[It->second] = Prepared.Surface;
    ++Table.Versions[It->second];
    Table.Changes.push_back(It->second);
}

double FStellarCatalog::SourceBound(const FCatalogStar& Star) const
{
    if (Star.Motion && HasCompactSpacetime(Star.Appearance))
    {
        const auto& Orbit = _Orbits[_Motions[Star.Motion - 1].Orbit];
        if (Orbit.Kind == ECatalogOrbitKind::Joint)
        {
            const auto& Joint = _JointOrbits[Orbit.Joint];
            return 1.135 * 3.0 * (Joint.Mass[0] + Joint.Mass[1]) * Joint.LengthUnitMeters;
        }
    }
    auto It = _PlanetIndices.find(Star.Id);
    if (Star.Appearance == EStellarAppearance::Planet && It != _PlanetIndices.end())
    {
        const auto& Planet = _Frame.Planets->Entries[It->second];
        return std::max(Star.RadiusMeters + Planet.Shape.z,
            std::hypot(double(Planet.RingShape.y), double(Planet.RingShape.z)));
    }
    return 1.135 * Star.RadiusMeters;
}

#include "PlanetRadiometrySelection.inl"
#include "CatalogSystemPhotometry.inl"
#include "SystemPhotometryRendering.inl"

void FStellarCatalog::PreparePlanetModels(const FPosition& Camera, double PixelWidth, double UnitMeters)
{
    _Frame.PlanetCandidates.clear();
    _Frame.PlanetFarReceivers.clear();
    if (!_Frame.Planets) return;
    auto& Table = *_Frame.Planets;
    _Frame.PlanetFrames.resize(Table.Entries.size());
    _Frame.PlanetPositions.resize(Table.Entries.size());
    for (auto Index : _PreparedPlanetRadiometry) _Frame.PlanetFrames[Index] = {};
    _PreparedPlanetRadiometry = SelectPlanetRadiometry(Camera, PixelWidth);
    for (auto I : _PreparedPlanetRadiometry)
    {
        const auto& Star = *Find(Table.Owners[I]);
        auto Delta = Star.Position.RelativeTo(Camera);
        double Distance = std::max(0.0, glm::length(Delta) - Star.OrbitBound);
        double Bound = SourceBound(Star);
        FInstant SurfaceTime;
        auto State = Observed(Star.Id, Camera, 0.0, 0.0, &SurfaceTime);
        Distance = glm::length(State.Position.RelativeTo(Camera));
        if (Bound >= 0.5 * PixelWidth * Distance) _Frame.PlanetCandidates.push_back(I);
        // 完整轨道求推迟参考事件；只在天体光穿越区间采用此事件的局部切线。
        // 事件与动量成套换系，不把相机到天体的整条加速轨道当作匀速运动。
        const auto& Reference = State;
        _Frame.PlanetPositions[I] = Reference.Position;
        auto Relative = Reference.Position.RelativeTo(Camera);
        auto Beta = Reference.Velocity / 299792458.0;
        double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Beta, Beta));
        double Ct = glm::length(Relative);
        double Projection = glm::dot(Beta, -Relative);
        glm::dvec4 CameraEvent(-Relative + (Gamma * Gamma / (Gamma + 1.0) * Projection - Gamma * Ct) * Beta,
            Gamma * (Ct - Projection));
        auto& Frame = _Frame.PlanetFrames[I];
        Frame.PositionHigh = glm::vec4(Relative, float(UnitMeters));
        Frame.PositionLow = glm::vec4(Relative - glm::dvec3(Frame.PositionHigh), UnitMeters - double(Frame.PositionHigh.w));
        Frame.Velocity = glm::vec4(Reference.Velocity / 299792458.0, 0.0);
        Frame.State = glm::uvec4(Star.Motion, 1u, Star.Id, 0u);
        Frame.Emission = glm::vec4(Star.Radiance, 0.0f);
        Frame.CameraEventHigh = glm::vec4(CameraEvent);
        Frame.CameraEventLow = glm::vec4(CameraEvent - glm::dvec4(Frame.CameraEventHigh));
        const auto& Planet = Table.Entries[I];
        double Rotation = PlanetRotation(Star, SurfaceTime);
        double Cosine = std::cos(Rotation), Sine = std::sin(Rotation);
        Frame.SurfaceRotation = glm::vec4(float(Cosine), float(Sine),
            Cosine - double(float(Cosine)), Sine - double(float(Sine)));
        double WindPeriod = Planet.OceanWaves.y > 0.0f ? 2.0*Pi*Star.RadiusMeters/Planet.OceanWaves.y : 0.0;
        double CloudAngle = Rotation + (WindPeriod > 0.0
            ? 2.0*Pi*DurationRemainder(SurfaceTime.SinceEpoch,WindPeriod)/WindPeriod : 0.0);
        double CloudCosine=std::cos(CloudAngle), CloudSine=std::sin(CloudAngle);
        Frame.CloudRotation=glm::vec4(float(CloudCosine),float(CloudSine),
            CloudCosine-double(float(CloudCosine)),CloudSine-double(float(CloudSine)));
        for (unsigned Wave = 0; Wave < Planet.WaveModes.size(); ++Wave)
        {
            double Frequency = Planet.WaveFrequencies[Wave / 4][Wave % 4];
            Frame.WavePhases[Wave / 4][Wave % 4] = Frequency > 0.0
                ? float(DurationRemainder(SurfaceTime.SinceEpoch, 1.0 / Frequency) * Frequency) : 0.0f;
        }
        auto OutgoingPhoton = PlanetFarBoost(glm::dvec4(-Relative / std::max(Distance, 1.0), 1.0), Beta);
        auto Outgoing = Distance > 0.0 ? glm::normalize(glm::dvec3(OutgoingPhoton)) : glm::dvec3(0.0, 0.0, 1.0);
        auto SystemReference = SystemPhotometryReference(Star);
        if (Distance > 0.0) _Frame.PlanetFarReceivers.emplace_back(I, SystemReference);
        auto Axis = glm::dvec3(Planet.SpinAxis);
        Axis = glm::dot(Axis, Axis) > 0.0 ? glm::normalize(Axis) : glm::dvec3(0.0, 0.0, 1.0);
        double Ratio = double(Planet.Shape.y) + Planet.Geometry.y;
        double AxisCosine = glm::dot(Outgoing, Axis);
        double Projected = std::sqrt(Ratio * Ratio + (1.0 - Ratio * Ratio) * AxisCosine * AxisCosine);
        glm::dvec3 Intensity(0.0);
        const auto& Aurora = Table.Emission[I].Aurora;
        const auto* Physical = PlanetPhysical(Star.Id);
        double WindPressure = Physical ? Physical->Aurora.ExternalPressure : 0.0;
        double WindEnergy = Physical ? Physical->Aurora.ExternalEnergyFlux : 0.0;
        // Cheap intrinsic-system estimate supplies CPU visibility. The existing
        // GPU photon builder adds the full incident sky to the rendered packet.
        if (SystemReference)
        {
            const auto& Model = *_Frame.SystemPhotometryModels[SystemReference - 1];
            for (auto LightId : Model.LightIds)
            {
                if (LightId == Star.Id) continue;
                const auto& Light = *Find(LightId);
                auto Source = Observed(LightId, Reference.Position, 0.0, 0.0);
                auto RelativeLight = Source.Position.RelativeTo(Reference.Position);
                double LightDistance = glm::length(RelativeLight);
                if (!(LightDistance > 0.0)) continue;
                auto Photon = PlanetFarBoost(glm::dvec4(-RelativeLight / LightDistance, 1.0), Beta);
                auto Incoming = glm::normalize(-glm::dvec3(Photon));
                auto Radiance = glm::dvec3(Light.Radiance);
                if (auto It = _PlanetIndices.find(LightId); It != _PlanetIndices.end())
                {
                    const auto& Material = Table.Entries[It->second];
                    if (Material.Shape.w > 0.0f || Material.State.w > 0u) Radiance += glm::dvec3(Material.Climate.ThermalEmission);
                }
                double Sine = std::min(1.0, Light.RadiusMeters / LightDistance);
                double SolidAngle = 2.0 * Pi * Sine * Sine / (1.0 + std::sqrt((1.0-Sine)*(1.0+Sine)));
                auto Energy = Radiance * (SolidAngle * CatalogProjectedRatio(Light, -RelativeLight / LightDistance)
                    * Photon.w * Photon.w);
                Intensity += PlanetFarLight(Planet, Outgoing, Incoming, Energy);
                if (Aurora.Axis.w > 0.0f)
                {
                    // 复用系统保存的真实生成参数；不从光子亮度推算风，也不新增恒星物理副本。
                    auto Host = _SystemIds.find(Light.System);
                    if (Host == _SystemIds.end()) continue;
                    const auto& System = _Systems[Host->second];
                    for (unsigned Member = 0; Member < System.Members.size(); ++Member)
                    {
                        if (System.Members[Member] != LightId) continue;
                        const auto& Wind = System.Stars[Member].Extended;
                        if (!(Wind.StellarWindSpeed > 0 && Wind.StellarWindMassLossRate > 0)) continue;
                        // 稳态球对称风模型，在行星参考事件求源位置；不模拟CME的历史传播。
                        auto WindState = Evaluate(LightId, SurfaceTime);
                        auto WindDelta = Reference.Position.RelativeTo(WindState.Position);
                        double WindDistance = glm::length(WindDelta);
                        if (!(WindDistance > Light.RadiusMeters)) continue;
                        double Speed = Wind.StellarWindSpeed / 299792458.0;
                        double WindGamma = 1.0 / std::sqrt(1.0 - Speed * Speed);
                        auto FourVelocity = glm::dvec4(WindDelta / WindDistance * (Speed * WindGamma), WindGamma);
                        FourVelocity = PlanetFarBoost(FourVelocity, -WindState.Velocity / 299792458.0);
                        FourVelocity = PlanetFarBoost(FourVelocity, Beta);
                        double ProperDensity = Wind.StellarWindMassLossRate
                            / (4.0 * Pi * WindDistance * WindDistance * WindGamma * Wind.StellarWindSpeed);
                        double Momentum = glm::length(glm::dvec3(FourVelocity));
                        double GammaMinusOne = Momentum * Momentum / (FourVelocity.w + 1.0);
                        WindPressure += ProperDensity * 299792458.0 * 299792458.0 * Momentum * Momentum;
                        WindEnergy += ProperDensity * 299792458.0 * 299792458.0 * 299792458.0
                            * Momentum * GammaMinusOne;
                    }
                }
            }
        }
        double AuroraPhase = Aurora.Control.w > 0.0f
            ? DurationRemainder(SurfaceTime.SinceEpoch, Aurora.Control.w) / Aurora.Control.w : 0.0;
        Frame.Aurora = PlanetAuroraFrame(Aurora, WindPressure, WindEnergy, AuroraPhase);
        auto Mean = Intensity / (Pi * Projected) + glm::dvec3(Star.Radiance);
        Mean += PlanetAirglowFarMean(Table.Emission[I].Airglow, Star.RadiusMeters);
        if (Planet.Shape.w > 0.0f)
            Mean += glm::dvec3(Planet.Climate.ThermalEmission);
        Frame.FarRadiance = glm::vec4(Mean, Projected);
    }
    std::sort(_Frame.PlanetFarReceivers.begin(), _Frame.PlanetFarReceivers.end(),
        [](const auto& A, const auto& B) { return A.y == B.y ? A.x < B.x : A.y < B.y; });
}

std::uint32_t FStellarCatalog::SurfaceIndex(std::uint32_t Source) const
{
    const auto& Star = _Stars[Source];
    if (Star.Appearance == EStellarAppearance::Planet)
    {
        auto It = _PlanetIndices.find(Star.Id);
        return It != _PlanetIndices.end() ? It->second + 1u : 0u;
    }
    return _SurfaceIndices[Source];
}

const FCatalogStar& FStellarCatalog::InitialBlackHole() const
{
    return *Find(_InitialBlackHole);
}

void FStellarCatalog::BuildPages(const std::vector<std::uint32_t>& Order)
{
    static std::atomic<std::uint64_t> NextGeneration{1};
    _Frame.Generation = NextGeneration.fetch_add(1, std::memory_order_relaxed);
    constexpr std::size_t PageSize = 256;
    _Pages.clear();
    _PendingEmissionPages.clear();
    _SkyInputPages.clear();
    _SkyInputDirtyPages.clear();
    _SkyInputCount = 0;
    _Holes.clear();
    _CompactRadii.clear();
    _Frame.HoleCounts = glm::uvec2(0);
    _StarPages.resize(_Stars.size());
    _StarMaterials.assign(_Stars.size(), 0xffffffffu);
    if (!_Frame.Surfaces) _Frame.Surfaces = std::make_shared<FStarSurfaceTable>();
    auto& SurfaceEntries = _Frame.Surfaces->Entries;
    for (std::size_t I = _SurfaceIndices.size(); I < _Stars.size(); ++I)
    {
        const auto& Star = _Stars[I];
        std::uint32_t Index = 0;
        if (Star.Appearance == EStellarAppearance::Disk && Star.EvolutionPhase == 0)
        {
            SurfaceEntries.push_back(MakeStarSurface(Star.Temperature, Star.MassKg / kSolarMass,
                Star.RadiusMeters / kSolarRadius, Star.Spin, Star.FeH, Star.Id));
            SetStarSurfaceAxis(SurfaceEntries.back(), Star.SpinAxis);
            Index = std::uint32_t(SurfaceEntries.size());
        }
        _SurfaceIndices.push_back(Index);
        RefreshPlanet(Star);
    }
    for (std::size_t Begin = 0; Begin < Order.size(); Begin += PageSize)
    {
        auto PageIndex = std::uint32_t(_Pages.size());
        auto& Page = _Pages.emplace_back();
        Page.Origin = _Stars[Order[Begin]].Position;
        auto End = std::min(Begin + PageSize, Order.size());
        for (auto I = Begin; I < End; ++I)
        {
            auto SourceIndex = Order[I];
            _StarPages[SourceIndex] = PageIndex;
            Page.Indices.push_back(SourceIndex);
            if (HasCompactSpacetime(_Stars[SourceIndex].Appearance))
            {
                _StarMaterials[SourceIndex] = std::uint32_t(_Holes.size());
                _Holes.push_back(SourceIndex);
                ++_Frame.HoleCounts[_Stars[SourceIndex].Motion != 0u ? 1 : 0];
            }
        }
        RebuildPage(PageIndex);
    }
    auto& Materials = EditMaterials();
    ++Materials.Generation;
    Materials.JointEntries.clear();
    Materials.JointRemnants.clear();
    Materials.Entries.clear();
    Materials.Versions.clear();
    Materials.Entries.reserve(_Holes.size());
    Materials.Versions.reserve(_Holes.size());
    Materials.MethodCounts = {};
    Materials.StagedCount = 0;
    for (auto Source : _Holes)
        Materials.AddEntry(CompactMethod(_Stars[Source].Appearance));
    _MaterialOverrides.assign(_Holes.size(), false);
    RebuildDefaultMaterials();
    _Frame.Pages.resize(_Pages.size());
    _Frame.StarCount = std::uint32_t(_Pages.size() * 257);
}

FCatalogResidentGpu FStellarCatalog::MakePageSource(std::uint32_t PageIndex, std::uint32_t SourceIndex,
    glm::dvec3 Offset, std::uint32_t Observation, std::uint32_t Photometry) const
{
    const auto& Source = _Stars[SourceIndex];
    FCatalogResidentGpu Value;
    Value.Star.SurfaceIndex = SurfaceIndex(SourceIndex);
    Value.Star.Motion = Source.Motion;
    Value.Star.ObjectId = Source.Id;
    Value.Star.Observation = Observation;
    Value.Star.SystemPhotometry = Photometry;
    Value.Star.SpinAxis = CatalogShapeAxis(Source);
    Value.Star.PositionRadius = glm::vec4(Offset, Source.RadiusMeters);
    Value.PositionLow = glm::vec3(Offset - glm::dvec3(Value.Star.PositionRadius));
    Value.PositionWords = Source.Position.Words();
    Value.Star.RadianceTemperature = glm::vec4(Source.Radiance, HasCompactSpacetime(Source.Appearance)
        ? float(_StarMaterials[SourceIndex] + 1u) : Source.Temperature);
    Value.Star.GiantClockRatio = Source.Appearance == EStellarAppearance::Giant
        ? GiantAnimationClockRatio(Source.RadiusMeters, Source.Temperature) : 0.0f;
    Value.Star.Properties = glm::vec3(float(Source.Appearance), HasCompactSpacetime(Source.Appearance) ? CompactSpacetimeSpin(Source) : Source.Spin,
        2953.339382 * Source.MassKg / kSolarMass);
    Value.Page = PageIndex;
    return Value;
}

std::vector<FCatalogResidentGpu> FStellarCatalog::MakePagePayload(std::uint32_t PageIndex)
{
    const auto& Page = _Pages[PageIndex];
    std::vector<FCatalogResidentGpu> Payload(257);
    for (std::size_t Slot = 0; Slot < Page.Indices.size(); ++Slot)
    {
        auto Index = Page.Indices[Slot];
        const auto& Source = _Stars[Index];
        Payload[Slot] = MakePageSource(PageIndex, Index, Source.Position.RelativeTo(Page.Origin),
            ObservationSlot(Source.Id), SystemPhotometryReference(Source));
    }
    // The last unresolved slot is the same integrated page proxy used in the far field.
    Payload[256] = Page.UnresolvedPayload->back();
    return Payload;
}

void FStellarCatalog::RebuildPage(std::uint32_t PageIndex)
{
    auto& Page = _Pages[PageIndex];
    Page.PhotometrySlots.clear();
    Page.VolumeSlots.clear();
    Page.MaximumVolumeRadius = 0.0;
    Page.UnresolvedPayload = std::make_shared<std::vector<FCatalogResidentGpu>>();
    Page.UnresolvedSlots.clear();
    Page.EmissionOverrides.clear();
    Page.Minimum = Page.Maximum = glm::dvec3(0.0);
    Page.TotalIntensity = Page.MaximumHoleRadius = Page.HoleRadiusSquaredSum = Page.OpaqueRadius = 0.0;
    glm::dvec3 IntegratedRadiance(0.0);
    for (std::uint32_t Slot = 0; Slot < Page.Indices.size(); ++Slot)
    {
        auto SourceIndex = Page.Indices[Slot];
        const auto& Source = _Stars[SourceIndex];
        double Radius = SourceBound(Source);
        if (Source.Appearance == EStellarAppearance::Giant || Source.Appearance == EStellarAppearance::Planet)
        {
            Page.VolumeSlots.push_back(static_cast<std::uint8_t>(Slot));
            Page.MaximumVolumeRadius = std::max(Page.MaximumVolumeRadius, Radius);
        }
        auto Offset = Source.Position.RelativeTo(Page.Origin);
        Page.Minimum = glm::min(Page.Minimum, Offset - glm::dvec3(Radius + Source.OrbitBound));
        Page.Maximum = glm::max(Page.Maximum, Offset + glm::dvec3(Radius + Source.OrbitBound));
        Page.TotalIntensity += Source.VisualIntensity;
        auto Reference = SystemPhotometryReference(Source);
        if (Reference) Page.PhotometrySlots.push_back(Reference - 1);
        if (Source.Appearance == EStellarAppearance::Planet) Page.OpaqueRadius = std::max(Page.OpaqueRadius, Radius);
        if (!HasCompactSpacetime(Source.Appearance) && !Reference
            && Source.Appearance != EStellarAppearance::Planet)
            IntegratedRadiance += glm::dvec3(Source.Radiance) * Source.RadiusMeters * Source.RadiusMeters;
        if (HasCompactSpacetime(Source.Appearance))
        {
            Page.MaximumHoleRadius = std::max(Page.MaximumHoleRadius, Radius / 1.135);
            Page.HoleRadiusSquaredSum += std::pow(CompactGravityRadius(Source), 2);
        }
        // Observation membership belongs to the catalog, independent of residency.
        auto Observation = ObservationSlot(Source.Id);
        if (HasCompactSpacetime(Source.Appearance) || Reference || Source.Appearance == EStellarAppearance::Planet)
        {
            Page.UnresolvedSlots.push_back(Slot);
            Page.UnresolvedPayload->push_back(MakePageSource(PageIndex, SourceIndex, Offset, Observation, Reference));
        }
    }
    std::sort(Page.PhotometrySlots.begin(), Page.PhotometrySlots.end());
    Page.PhotometrySlots.erase(std::unique(Page.PhotometrySlots.begin(), Page.PhotometrySlots.end()), Page.PhotometrySlots.end());
    // 小于像素误差预算的整页保存光量代理；实体仍常驻，透镜放大时可重新展开。
    Page.UnresolvedSlots.push_back(256);
    auto& Proxy = Page.UnresolvedPayload->emplace_back();
    auto Center = 0.5 * (Page.Minimum + Page.Maximum);
    double Radius = glm::length(0.5 * (Page.Maximum - Page.Minimum));
    Proxy.Star.PositionRadius = glm::vec4(Center, Radius);
    Proxy.PositionLow = glm::vec3(Center - glm::dvec3(Proxy.Star.PositionRadius));
    Proxy.Star.RadianceTemperature = glm::vec4(IntegratedRadiance / (Radius * Radius), 0.0);
    Proxy.Star.Properties = glm::vec3(4.0f, 0.0f, 0.0f);
    Proxy.Page = PageIndex;
    Proxy.PositionWords = Page.Origin.Offset(Center).Words();
    Page.Resident = false;
}

void FStellarCatalog::RefitPageEmission(std::uint32_t PageIndex, std::span<const std::uint32_t> Sources)
{
    auto& Page = _Pages[PageIndex];
    Page.TotalIntensity = 0.0;
    glm::dvec3 Integrated(0.0);
    for (auto Source : Page.Indices)
    {
        const auto& Star = _Stars[Source];
        Page.TotalIntensity += Star.VisualIntensity;
        if (!HasCompactSpacetime(Star.Appearance) && !SystemPhotometryReference(Star)
            && Star.Appearance != EStellarAppearance::Planet)
            Integrated += glm::dvec3(Star.Radiance) * Star.RadiusMeters * Star.RadiusMeters;
    }
    for (auto Source : Sources)
    {
        if (_StarPages[Source] != PageIndex) continue;
        auto Slot = std::uint32_t(std::find(Page.Indices.begin(), Page.Indices.end(), Source) - Page.Indices.begin());
        Page.EmissionOverrides[Slot] = _Stars[Source].Radiance;
    }
    auto HalfSize = 0.5 * (Page.Maximum - Page.Minimum);
    Page.EmissionOverrides[256] = glm::vec3(Integrated / glm::dot(HalfSize, HalfSize));
    // 已发布的帧和各帧的上传记录仍引用旧页，亮度修改只派生一份新内容。
    if (Page.UnresolvedPayload.use_count() > 1)
        Page.UnresolvedPayload = std::make_shared<std::vector<FCatalogResidentGpu>>(*Page.UnresolvedPayload);
    for (std::size_t I = 0; I < Page.UnresolvedSlots.size(); ++I)
        if (auto It = Page.EmissionOverrides.find(Page.UnresolvedSlots[I]); It != Page.EmissionOverrides.end())
        {
            auto& Value = (*Page.UnresolvedPayload)[I].Star.RadianceTemperature;
            Value = glm::vec4(It->second, Value.w);
        }
    ++Page.Version;
    _PendingEmissionPages.push_back(PageIndex);
}

bool FStellarCatalog::UpdateStar(const FCatalogStar& Star, double MaterialSeconds)
{
    return UpdateStars(std::span(&Star, 1), MaterialSeconds) != 0;
}

std::size_t FStellarCatalog::UpdateStars(std::span<const FCatalogStar> Stars, double MaterialSeconds)
{
    CollectSky();
    std::vector<std::uint32_t> Changed, Updated;
    Changed.reserve(Stars.size());
    Updated.reserve(Stars.size());
    for (const auto& Star : Stars)
    {
        if (JointOrbit(Star.Id))
        {
            if (UpdateJointMember(Star)) Updated.push_back(Star.Id);
        }
        else if (ApplyStar(Star, MaterialSeconds))
        {
            Changed.push_back(_IdToIndex.at(Star.Id));
            Updated.push_back(Star.Id);
        }
    }
    std::sort(Changed.begin(), Changed.end());
    Changed.erase(std::unique(Changed.begin(), Changed.end()), Changed.end());
    RefitSources(Changed);
    std::sort(Updated.begin(), Updated.end());
    Updated.erase(std::unique(Updated.begin(), Updated.end()), Updated.end());
    return Updated.size();
}

std::size_t FStellarCatalog::UpdateRadiances(std::span<const FRadianceUpdate> Changes)
{
    CollectSky();
    std::vector<std::uint32_t> Changed;
    Changed.reserve(Changes.size());
    for (const auto& Change : Changes)
    {
        auto It = _IdToIndex.find(Change.Id);
        if (It == _IdToIndex.end()) continue;
        auto Source = It->second;
        auto& Star = _Stars[Source];
        if (Star.Appearance != EStellarAppearance::Disk && Star.Appearance != EStellarAppearance::Giant
            && Star.Appearance != EStellarAppearance::Planet) continue;
        if (!std::isfinite(Change.Radiance.x) || !std::isfinite(Change.Radiance.y) || !std::isfinite(Change.Radiance.z)
            || glm::any(glm::lessThan(Change.Radiance, glm::vec3(0.0f))) || Change.Radiance == Star.Radiance) continue;
        _SnapshotOriginalStars.try_emplace(Star.Id, Star);
        if (Star.Appearance==EStellarAppearance::Planet)
            if (const auto* Physical=PlanetPhysical(Star.Id)) Star.Oblateness=Physical->Oblateness;
        Star.Radiance = Change.Radiance;
        Star.VisualIntensity = Pi * Star.RadiusMeters * Star.RadiusMeters * VisualY(Star.Radiance);
        if (_SurfaceIndices[Source] != 0)
        {
            auto Index = _SurfaceIndices[Source] - 1;
            SetStarSurfaceRadiance(_Frame.Surfaces->Entries[Index], Star.Radiance);
            _Frame.Surfaces->Changes.push_back(Index);
        }
        Changed.push_back(Source);
    }
    std::sort(Changed.begin(), Changed.end());
    Changed.erase(std::unique(Changed.begin(), Changed.end()), Changed.end());
    RefitSources(Changed, true);
    return Changed.size();
}

bool FStellarCatalog::ApplyStar(const FCatalogStar& Star, double MaterialSeconds)
{
    const auto* Previous = Find(Star.Id);
    if (!Previous || Previous->Appearance != Star.Appearance || Star.Position != Previous->Position
        || !(Star.MassKg > 0.0) || !(Star.RadiusMeters > 0.0)
        || !std::isfinite(Star.MassKg) || !std::isfinite(Star.RadiusMeters)
        || !std::isfinite(Star.Temperature) || !std::isfinite(Star.AgeYears)
        || !std::isfinite(Star.Spin) || !std::isfinite(Star.KerrSpin)) return false;
    if (Previous->MassKg == Star.MassKg && Previous->RadiusMeters == Star.RadiusMeters
        && Previous->Temperature == Star.Temperature && Previous->Spin == Star.Spin && Previous->KerrSpin == Star.KerrSpin && Previous->FeH == Star.FeH
        && Previous->SpinAxis == Star.SpinAxis && Previous->Oblateness == Star.Oblateness
        && Previous->AgeYears == Star.AgeYears && Previous->EvolutionPhase == Star.EvolutionPhase) return false;
    auto Source = std::uint32_t(Previous - _Stars.data());
    if (_SurfaceIndices[Source] != 0)
    {
        auto Index = _SurfaceIndices[Source] - 1;
        auto Next = MakeStarSurface(Star.Temperature, Star.MassKg / kSolarMass,
            Star.RadiusMeters / kSolarRadius, Star.Spin, Star.FeH, Star.Id);
        SetStarSurfaceAxis(Next, Star.SpinAxis);
        ContinueStarSurface(Next, _Frame.Surfaces->Entries[Index], MaterialSeconds);
        _Frame.Surfaces->Entries[Index] = Next;
        _Frame.Surfaces->Changes.push_back(Index);
    }
    _SnapshotOriginalStars.try_emplace(Star.Id, *Previous);
    if (HasCompactSpacetime(Star.Appearance) && (Previous->Motion != 0u) != (Star.Motion != 0u))
    {
        --_Frame.HoleCounts[Previous->Motion != 0u ? 1 : 0];
        ++_Frame.HoleCounts[Star.Motion != 0u ? 1 : 0];
    }
    _Stars[Source] = Star;
    auto& Updated = _Stars[Source];
    RefreshPlanet(Updated);
    if (Updated.Appearance == EStellarAppearance::BlackHole)
    {
        Updated.RadiusMeters = 2953.339382 * Updated.MassKg / kSolarMass;
        Updated.Temperature = 0.0f;
        UpdateMaterial(Source);
    }
    else if (Updated.Appearance != EStellarAppearance::Planet)
        Updated.Radiance = glm::vec3(Radiometry::BlackbodyRadiance(Updated.Temperature));
    if (Updated.Appearance == EStellarAppearance::NeutronStar)
    {
        Updated.Spin = DenseRotationPeriod(Updated);
        UpdateMaterial(Source);
    }
    Updated.VisualIntensity = Pi * Updated.RadiusMeters * Updated.RadiusMeters * VisualY(Updated.Radiance);

    return true;
}

void FStellarCatalog::RefitSky(FCatalogSky& Sky, std::span<const std::uint32_t> Sources, bool EmissionOnly)
{
    if (Sources.empty()) return;
    if (Sky.HoleRoot < Sky.Nodes.size()
        && Sky.Nodes[Sky.HoleRoot].Second[5].w != (_Frame.Options.w != 0 ? 2.0f : 1.0f))
        RefitSkyMaterialBounds(Sky);
    FCatalogSky::FUpdate Update{0, 0xffffffffu, {}, EmissionOnly};
    std::vector<std::uint32_t> Ancestors;
    for (auto Source : Sources)
    {
        // 旧锚点仍可保留目录前缀；新增对象由近景目录立即提供。
        if (Source >= Sky.Sources.size()) continue;
        const auto& Star = _Stars[Source];
        auto Offset = Star.Position.RelativeTo(Sky.Origin);
        double Distance = glm::length(Offset);
        auto Direction = Distance > 0.0 ? Offset / Distance : glm::dvec3(0.0, 0.0, 1.0);
        double AngularRadius = Star.RadiusMeters / std::max(Distance, Star.RadiusMeters);
        auto Flux = glm::dvec3(Star.Radiance) * (Pi * AngularRadius * AngularRadius * CatalogProjectedRatio(Star, Direction));
        if (HasCompactSpacetime(Star.Appearance))
            Flux = SkySurfaceFlux(Star, _Frame.Materials->Entries[_StarMaterials[Source]], Direction, Distance, _Frame.Options.w != 0);
        double SupportRadius = HasCompactSpacetime(Star.Appearance) ? SourceBound(Star) / 1.135
            * std::max(1.135, double(MaterialSupportRadius(Source))) : SourceBound(Star);
        auto& Payload = Sky.Sources[Source];
        glm::vec3 PreviousRadiance(Payload.Star.RadianceTemperature);
        Payload.Star.PositionRadius.w = float(Star.RadiusMeters);
        Payload.Star.RadianceTemperature = glm::vec4(Star.Radiance,
            HasCompactSpacetime(Star.Appearance) ? float(_StarMaterials[Source] + 1u) : Star.Temperature);
        Payload.Star.GiantClockRatio = Star.Appearance == EStellarAppearance::Giant
            ? GiantAnimationClockRatio(Star.RadiusMeters, Star.Temperature) : 0.0f;
        Payload.Star.SystemPhotometry = SystemPhotometryReference(Star);
        Payload.Star.Properties.y = HasCompactSpacetime(Star.Appearance) ? CompactSpacetimeSpin(Star) : Star.Spin;
        Payload.Star.SpinAxis = CatalogShapeAxis(Star);
        Payload.Star.Properties.z = float(2953.339382 * Star.MassKg / kSolarMass);
        auto LeafIndex = Sky.SourceLeaves[Source];
        auto& Node = Sky.Nodes[LeafIndex];
        Node.Flux = glm::vec4(Flux, PositiveUpper(float(SupportRadius)));
        Node.Distance.x = PositiveLower(float(std::max(0.0, Distance - Star.OrbitBound)));
        Node.Distance.y = PositiveUpper(float(Distance + Star.OrbitBound));
        Node.Distance.z = PositiveUpper(float(SourceBound(Star)));
        Node.Distance.w = PositiveUpper(float(Star.OrbitBound));
        SetSkySourceMoments(Node, Direction, Flux,
            HasCompactSpacetime(Star.Appearance) ? 0.0 : AngularRadius, CatalogShapeAxis(Star));
        Node.First[0].w = SkySourceAngularSupport(Node);
        if (LeafIndex >= Sky.HoleRoot)
        {
            Node.Second[5].w = _Frame.Options.w != 0 ? 2.0f : 1.0f;
            Node.Second[4].w = PositiveUpper(float((2953.339382 * Star.MassKg / kSolarMass) / Node.Distance.x));
        }
        for (auto Index = Sky.Parents[LeafIndex]; Index != 0xffffffffu; Index = Sky.Parents[Index])
            Ancestors.push_back(Index);
        Update.Nodes.push_back(LeafIndex);
        unsigned Type = HasCompactSpacetime(Star.Appearance) ? 1 : 0;
        auto Leaf = Sky.SourceLeaves[Source];
        bool Indexed = Leaf >= Sky.GridRanges[Type].x && Leaf < Sky.GridRanges[Type].y;
        if (Indexed)
        {
            // 网格存参考方向；查询扩张必须覆盖更新后的整条运动包络。
            double Nearest = std::max(Distance - Star.OrbitBound, 0.0);
            auto AngularBound = [Nearest](double Radius) {
                return Nearest > 0.0 ? PositiveUpper(float(Radius / Nearest))
                    : std::numeric_limits<float>::infinity();
            };
            Sky.GridLimits[Type].x = std::min(Sky.GridLimits[Type].x, Node.Distance.x);
            Sky.GridLimits[Type].y = std::max(Sky.GridLimits[Type].y, AngularBound(SourceBound(Star)));
            Sky.GridLimits[Type].z = std::max(Sky.GridLimits[Type].z, AngularBound(Star.OrbitBound));
            if (HasCompactSpacetime(Star.Appearance))
                Sky.GridLimits[1].w = std::max(Sky.GridLimits[1].w, AngularBound(SupportRadius));
        }
        Sky.RecordUpdate({++Sky.Version, Source, {}, EmissionOnly, PreviousRadiance});
    }
    std::sort(Ancestors.begin(), Ancestors.end(), std::greater<>());
    Ancestors.erase(std::unique(Ancestors.begin(), Ancestors.end()), Ancestors.end());
    constexpr int Axes[6][2]{{0, 0}, {1, 1}, {2, 2}, {0, 1}, {0, 2}, {1, 2}};
    for (auto Index : Ancestors)
    {
        auto& Node = Sky.Nodes[Index];
        glm::dvec3 Total(0.0);
        float Support = 0.0f;
        std::array<glm::dvec3, 3> First{};
        std::array<glm::dvec3, 6> Second{};
        Node.Distance = glm::vec4(std::numeric_limits<float>::max(), 0.0f, 0.0f, 0.0f);
        for (auto ChildIndex : {Index + 1u, Sky.Nodes[Index + 1u].Links.x})
        {
            const auto& Child = Sky.Nodes[ChildIndex];
            auto Shift = glm::dvec3(Child.Cone) - glm::dvec3(Node.Cone);
            auto ChildFlux = glm::dvec3(Child.Flux);
            Total += ChildFlux;
            Support = std::max(Support, Child.Flux.w);
            Node.Distance.x = std::min(Node.Distance.x, Child.Distance.x);
            Node.Distance.y = std::max(Node.Distance.y, Child.Distance.y);
            Node.Distance.z = std::max(Node.Distance.z, Child.Distance.z);
            Node.Distance.w = std::max(Node.Distance.w, Child.Distance.w);
            for (int A = 0; A < 3; ++A)
                First[A] += glm::dvec3(Child.First[A]) + Shift[A] * ChildFlux;
            for (int M = 0; M < 6; ++M)
            {
                int A = Axes[M][0], B = Axes[M][1];
                Second[M] += glm::dvec3(Child.Second[M]) + Shift[A] * glm::dvec3(Child.First[B])
                    + Shift[B] * glm::dvec3(Child.First[A]) + Shift[A] * Shift[B] * ChildFlux;
            }
        }
        Node.Flux = glm::vec4(Total, Support);
        for (int A = 0; A < 3; ++A) Node.First[A] = glm::vec4(First[A], 0.0);
        for (int M = 0; M < 6; ++M) Node.Second[M] = glm::vec4(Second[M], 0.0);
        Node.First[0].w = std::max(Sky.Nodes[Index + 1u].First[0].w, Sky.Nodes[Sky.Nodes[Index + 1u].Links.x].First[0].w);
        if (Index >= Sky.HoleRoot)
        {
            Node.Second[5].w = _Frame.Options.w != 0 ? 2.0f : 1.0f;
            Node.Second[4].w = std::max(Sky.Nodes[Index + 1u].Second[4].w, Sky.Nodes[Sky.Nodes[Index + 1u].Links.x].Second[4].w);
        }
        Update.Nodes.push_back(Index);
    }
    Update.Version = ++Sky.Version;
    Sky.RecordUpdate(std::move(Update));
}

void FStellarCatalog::RefitSkyMaterialBounds(FCatalogSky& Sky)
{
    FCatalogSky::FUpdate Update{0, 0xffffffffu, {}};
    // Only compact-source RGB/moments change: their geometry remains the common query tree.
    // BuildSky runs asynchronously with geometry snapshots; radiometry is refitted here on the main thread.
    constexpr int MomentAxes[6][2]{{0, 0}, {1, 1}, {2, 2}, {0, 1}, {0, 2}, {1, 2}};
    for (std::size_t I = Sky.Nodes.size(); I-- > Sky.HoleRoot;)
    {
        auto& Node = Sky.Nodes[I];
        float AngularSupport = Node.First[0].w;
        if (Node.Links.y != 0xffffffffu)
        {
            auto Source = Node.Links.y;
            const auto& Star = _Stars[Source];
            auto Offset = Star.Position.RelativeTo(Sky.Origin);
            double Distance = glm::length(Offset);
            auto Direction = Distance > 0.0 ? Offset / Distance : glm::dvec3(0.0, 0.0, 1.0);
            auto Flux = SkySurfaceFlux(Star, _Frame.Materials->Entries[_StarMaterials[Source]], Direction, Distance, _Frame.Options.w != 0);
            Node.Flux = glm::vec4(Flux, Node.Flux.w);
            SetSkySourceMoments(Node, Direction, Flux, 0.0);
        }
        else
        {
            glm::dvec3 Flux(0.0);
            std::array<glm::dvec3, 3> First{};
            std::array<glm::dvec3, 6> Second{};
            for (auto ChildIndex : {std::uint32_t(I + 1), Sky.Nodes[I + 1].Links.x})
            {
                const auto& Child = Sky.Nodes[ChildIndex];
                auto Offset = glm::dvec3(Child.Cone) - glm::dvec3(Node.Cone);
                auto ChildFlux = glm::dvec3(Child.Flux);
                Flux += ChildFlux;
                for (int A = 0; A < 3; ++A) First[A] += glm::dvec3(Child.First[A]) + Offset[A] * ChildFlux;
                for (int M = 0; M < 6; ++M)
                {
                    int A = MomentAxes[M][0], B = MomentAxes[M][1];
                    Second[M] += glm::dvec3(Child.Second[M]) + Offset[A] * glm::dvec3(Child.First[B])
                        + Offset[B] * glm::dvec3(Child.First[A]) + Offset[A] * Offset[B] * ChildFlux;
                }
            }
            Node.Flux = glm::vec4(Flux, Node.Flux.w);
            for (int A = 0; A < 3; ++A) Node.First[A] = glm::vec4(First[A], 0.0);
            for (int M = 0; M < 6; ++M) Node.Second[M] = glm::vec4(Second[M], 0.0);
        }
        if (Node.Links.y != 0xffffffffu)
        {
            const auto& Star = _Stars[Node.Links.y];
            Node.Second[4].w = PositiveUpper(float((2953.339382 * Star.MassKg / kSolarMass) / Node.Distance.x));
        }
        else Node.Second[4].w = std::max(Sky.Nodes[I + 1].Second[4].w,
            Sky.Nodes[Sky.Nodes[I + 1].Links.x].Second[4].w);
        Node.First[0].w = AngularSupport;
        Node.Second[5].w = _Frame.Options.w != 0 ? 2.0f : 1.0f;
        Update.Nodes.push_back(std::uint32_t(I));
    }
    double AngularRadius = 0.0;
    for (auto Source : _Holes)
    {
        if (Source >= Sky.SourceLeaves.size()) continue;
        const auto& Star = _Stars[Source];
        auto Index = Sky.SourceLeaves[Source];
        double Radius = SourceBound(Star) / 1.135
            * std::max(1.135, double(MaterialSupportRadius(Source)));
        float Bound = PositiveUpper(float(Radius));
        if (Index >= Sky.GridRanges[1].x && Index < Sky.GridRanges[1].y)
            AngularRadius = std::max(AngularRadius, double(Bound) / std::max(double(Sky.Nodes[Index].Distance.x), 1.0));
        if (Sky.Nodes[Index].Flux.w == Bound) continue;
        Sky.Nodes[Index].Flux.w = Bound;
        Sky.Nodes[Index].First[0].w = SkySourceAngularSupport(Sky.Nodes[Index]);
        Update.Nodes.push_back(Index);
        for (Index = Sky.Parents[Index]; Index != 0xffffffffu; Index = Sky.Parents[Index])
        {
            auto& Node = Sky.Nodes[Index];
            float Support = std::max(Sky.Nodes[Index + 1].Flux.w, Sky.Nodes[Sky.Nodes[Index + 1].Links.x].Flux.w);
            float AngularSupport = std::max(Sky.Nodes[Index + 1].First[0].w,
                Sky.Nodes[Sky.Nodes[Index + 1].Links.x].First[0].w);
            if (Node.Flux.w == Support && Node.First[0].w == AngularSupport) break;
            Node.Flux.w = Support;
            Node.First[0].w = AngularSupport;
            Update.Nodes.push_back(Index);
        }
    }
    float GridBound = PositiveUpper(float(AngularRadius));
    if (Update.Nodes.empty() && Sky.GridLimits[1].w == GridBound) return;
    Sky.GridLimits[1].w = GridBound;
    std::sort(Update.Nodes.begin(), Update.Nodes.end());
    Update.Nodes.erase(std::unique(Update.Nodes.begin(), Update.Nodes.end()), Update.Nodes.end());
    Update.Version = ++Sky.Version;
    Sky.RecordUpdate(std::move(Update));
}

FCatalogMaterialTable& FStellarCatalog::EditMaterials()
{
    // 渲染帧持有只读快照；只有实际编辑时才复制仍被引用的表。
    if (_Frame.Materials.use_count() > 1)
        _Frame.Materials = std::make_shared<FCatalogMaterialTable>(*_Frame.Materials);
    return *std::const_pointer_cast<FCatalogMaterialTable>(_Frame.Materials);
}

static double EvaluateCatalogMaterial(FCatalogMaterialGpu& Entry, const FCatalogStar& Star, float Radius,
    float Exponent, const FDenseSurfaceRadiometry& DenseSettings)
{
    const auto& M = Entry.Material;
    double Peak = 0.0;
    Radiometry::ThermalDiskParameters Disk{std::max(M.InnerRadius, 0.001f), M.OuterRadius,
        M.Thickness, M.Flare,
        Radiometry::ThermalDiskArgument(float(Star.MassKg / kSolarMass), CompactSpacetimeSpin(Star),
            M.MaterialCharge, M.AccretionRate), Exponent,
        M.DiskBrightness, M.DiskOpacity, M.Reddening, M.DiskSaturation};
    Entry.Surface = {};
    Entry.SurfaceMean.fill(glm::vec4(0.0f));
    if (Star.Appearance == EStellarAppearance::NeutronStar)
    {
        double Rs = CompactGravityRadius(Star);
        float SurfaceRadius = float(Star.RadiusMeters / Rs);
        Entry.Surface.Radius = SurfaceRadius;
        Entry.Surface.Temperature = Star.Temperature;
        Entry.Surface.PhysicalSpinA = 0.5f * CompactSpacetimeSpin(Star);
        Entry.Surface.ApparentRadius = CompactSurfaceApparentRadius(Star);
        for (unsigned Angle = 0; Angle < Entry.SurfaceMean.size(); ++Angle)
        {
            auto Integral = DenseSurfaceEstimate(SurfaceRadius, Entry.Surface.PhysicalSpinA,
                Star.Temperature, double(Angle) / 8.0, DenseSettings);
            Entry.SurfaceMean[Angle] = Radius > 0.0f
                ? glm::vec4(Integral / (3.14159265358979323846 * Radius * Radius)) : glm::vec4(0.0f);
            Peak = std::max(Peak,
                std::max({Integral.x, Integral.y, Integral.z}));
        }
    }
    auto Integrals = Radiometry::ThermalDiskAngularIntegrals<std::tuple_size_v<decltype(Entry.DiskMean)>>(Disk);
    for (unsigned Angle = 0; Angle < Entry.DiskMean.size(); ++Angle)
    {
        float Cosine = float(Angle) / float(Entry.DiskMean.size() - 1);
        auto Integral = Integrals[Angle];
        auto Jet = Radiometry::ThermalJetIntegral(M.InnerRadius, M.AccretionRate,
            M.JetBrightness, M.JetSaturation, Cosine);
        Integral += glm::vec4(Jet, 0.0f);
        Peak = std::max(Peak,
            double(std::max({Integral.x, Integral.y, Integral.z})));
        Entry.DiskMean[Angle] = Radius > 0.0f ? Integral / (3.14159265359f * Radius * Radius) : glm::vec4(0.0f);
    }
    return Peak;
}

void FStellarCatalog::SetMaterialOwner(FCatalogMaterialTable& Table, std::uint32_t Index, const FCatalogStar& Star) const
{
    auto& Entry = Table.Entries[Index];
    Entry.Owner = Star.Id;
    if (const auto* Joint = JointOrbit(Star.Id))
    {
        const auto* System = FindSystem(Star.Id);
        Entry.Owner = System->Id;
        int Member = System->Members[0] == Star.Id ? 1 : 2;
        Table.SetPolicy(Index, Joint->Methods[Member], Joint->Contents[Member]);
    }
}

void FStellarCatalog::RebuildDefaultMaterials()
{
    auto& Table = EditMaterials();
    _CompactRadii.resize(Table.Entries.size());
    for (auto Source : _Holes)
    {
        auto Index = _StarMaterials[Source];
        if (!_MaterialOverrides[Index]) Table.Entries[Index].Material = _DefaultMaterial;
        SetMaterialOwner(Table, Index, _Stars[Source]);
    }

    // Each compact source owns its angle table. Publish aggregate bounds after all workers finish.
    std::vector<double> Peaks(_Holes.size());
    CatalogParallelFor(_Holes.size(), [&](std::size_t I) {
        auto Source = _Holes[I];
        auto Index = _StarMaterials[Source];
        auto& Entry = Table.Entries[Index];
        float Radius = CatalogCompactRadius(_Stars[Source], Entry.Material);
        _CompactRadii[Index] = Radius;
        Peaks[I] = EvaluateCatalogMaterial(Entry, _Stars[Source], Radius, _BlackbodyExponent, _DenseRadiometry);
        ++Table.Versions[Index];
    });
    for (std::size_t I = 0; I < _Holes.size(); ++I)
    {
        auto Source = _Holes[I];
        auto Index = _StarMaterials[Source];
        _Frame.MaximumDiskRadius = std::max(_Frame.MaximumDiskRadius, _CompactRadii[Index]);
        _Frame.MaximumDiskIntensity = std::max(_Frame.MaximumDiskIntensity, Peaks[I]);
        _CompactRadii[Index] = MaterialSupportRadius(Source);
    }
}

void FStellarCatalog::UpdateMaterial(std::uint32_t Source)
{
    auto Index = _StarMaterials[Source];
    SetMaterialOwner(EditMaterials(), Index, _Stars[Source]);
    UpdateMaterialRadiometry(Index, _Stars[Source]);
    _CompactRadii[Index] = MaterialSupportRadius(Source);
}

void FStellarCatalog::UpdateMaterialRadiometry(std::uint32_t Index, const FCatalogStar& Star)
{
    auto& Table = EditMaterials();
    auto& Entry = Table.Entries[Index];
    float Radius = CatalogCompactRadius(Star, Entry.Material);
    if (_CompactRadii.size() <= Index) _CompactRadii.resize(Index + 1);
    _CompactRadii[Index] = Radius;
    _Frame.MaximumDiskRadius = std::max(_Frame.MaximumDiskRadius, Radius);
    _Frame.MaximumDiskIntensity = std::max(_Frame.MaximumDiskIntensity,
        EvaluateCatalogMaterial(Entry, Star, Radius, _BlackbodyExponent, _DenseRadiometry));
    ++Table.Versions[Index];
}

float FStellarCatalog::MaterialSupportRadius(std::uint32_t Source) const
{
    const auto& Star = _Stars[Source];
    const auto& Table = *_Frame.Materials;
    float Radius = CatalogCompactRadius(Star, Table.Entries[_StarMaterials[Source]].Material);
    auto Slot = JointSlot(Star.Id);
    if (Slot != ~0u && Slot < Table.JointEntries.size())
        for (unsigned I = 0; I < 3; ++I)
            Radius = std::max(Radius, _CompactRadii[Table.JointEntries[Slot] + I]);
    return Radius;
}

void FStellarCatalog::UpdateJointMaterials(std::uint32_t Id, glm::dvec2 Remnant)
{
    const auto& System = *FindSystem(Id);
    const auto& Orbit = *JointOrbit(Id);
    auto Slot = JointSlot(Id);
    auto& Table = EditMaterials();
    auto Base = Table.JointEntries[Slot];
    auto Parameters = Table.Entries[Base].Material;
    Table.JointRemnants[Slot] = Remnant;
    std::array<std::uint32_t, 2> Sources{_IdToIndex.at(System.Members[0]), _IdToIndex.at(System.Members[1])};
    for (unsigned I = 0; I < 3; ++I)
    {
        auto Shape = _Stars[Sources[I == 1 ? 1 : 0]];
        if (I == 2)
        {
            Shape.MassKg = Remnant.x;
            Shape.RadiusMeters = CompactGravityRadius(Shape);
            Shape.Spin = float(Remnant.y);
        }
        auto Index = Base + I;
        Table.Entries[Index].Material = Parameters;
        Table.Entries[Index].Owner = System.Id;
        Table.SetPolicy(Index, Orbit.Methods[0], Orbit.Contents[0]);
        UpdateMaterialRadiometry(Index, Shape);
    }
    for (auto Source : Sources)
        _CompactRadii[_StarMaterials[Source]] = MaterialSupportRadius(Source);
    // 支持域随系统材质改变，已有天空及在途构建均走相同的增量失效。
    RefitSources(Sources);
}

void FStellarCatalog::SetDefaultMaterial(const TWorldSingleMaterial<float>& Material, float BlackbodyExponent,
    const FDenseSurfaceRadiometry& DenseRadiometry)
{
    if (_BlackbodyExponent == BlackbodyExponent && _DenseRadiometry == DenseRadiometry
        && std::memcmp(&_DefaultMaterial, &Material, sizeof(Material)) == 0) return;
    _DenseRadiometry = DenseRadiometry;
    _DefaultMaterial = Material;
    _BlackbodyExponent = BlackbodyExponent;
    auto& Materials = EditMaterials();
    _Frame.MaximumDiskRadius = 0.0f;
    _Frame.MaximumDiskIntensity = 0.0;
    RebuildDefaultMaterials();
    for (std::size_t Slot = 0; Slot < Materials.JointEntries.size(); ++Slot)
    {
        auto Index = Materials.JointEntries[Slot];
        if (!_MaterialOverrides[Index]) Materials.Entries[Index].Material = Material;
        UpdateJointMaterials((*_Frame.JointSystems)[Slot], Materials.JointRemnants[Slot]);
    }
    for (auto& Sky : _Skies) RefitSkyMaterialBounds(*Sky);
}

glm::ivec2 FStellarCatalog::CompactPolicy(std::uint32_t Id) const
{
    if (const auto* Joint = JointOrbit(Id))
    {
        const auto* System = FindSystem(Id);
        int Member = Id == System->Id ? 0 : Id == System->Members[0] ? 1 : 2;
        return {Joint->Methods[Member], Joint->Contents[Member]};
    }
    const auto* Star = Find(Id);
    if (!Star || !HasCompactSpacetime(Star->Appearance)) return {0, 1};
    const auto& Entry = _Frame.Materials->Entries[_StarMaterials[Star - _Stars.data()]];
    return {Entry.Method, Entry.Content};
}

bool FStellarCatalog::SetCompactPolicy(std::uint32_t Id, int Method, int Content)
{
    if (Method < 0 || Method > 1 || Content < 0 || Content > 3) return false;
    if (const auto* Joint = JointOrbit(Id))
    {
        auto Orbit = *Joint;
        const auto* System = FindSystem(Id);
        int Member = Id == System->Id ? 0 : Id == System->Members[0] ? 1 : 2;
        if (Orbit.Methods[Member] == Method && Orbit.Contents[Member] == Content) return false;
        Orbit.Methods[Member] = Method;
        Orbit.Contents[Member] = Content;
        return UpdateJointOrbit(Id, Orbit);
    }
    const auto* Star = Find(Id);
    if (!Star || !HasCompactSpacetime(Star->Appearance)
        || (Star->Appearance == EStellarAppearance::NeutronStar && Method != 0)) return false;
    auto Source = std::uint32_t(Star - _Stars.data());
    auto Index = _StarMaterials[Source];
    const auto& Previous = _Frame.Materials->Entries[Index];
    if (Previous.Method == Method && Previous.Content == Content) return false;
    auto& Table = EditMaterials();
    Table.SetPolicy(Index, Method, Content);
    ++Table.Versions[Index];
    for (auto& Sky : _Skies) RefitSky(*Sky, std::span(&Source, 1));
    if (_PendingSky.valid()) _PendingSkyChanges.push_back(Source);
    return true;
}

const TWorldSingleMaterial<float>* FStellarCatalog::Material(std::uint32_t Id) const
{
    if (const auto* System = FindSystem(Id); System && System->Id == Id && JointOrbit(Id))
        return &_Frame.Materials->Entries[_Frame.Materials->JointEntries[JointSlot(Id)]].Material;
    const auto* Star = Find(Id);
    return Star && HasCompactSpacetime(Star->Appearance)
        ? &_Frame.Materials->Entries[_StarMaterials[Star - _Stars.data()]].Material : nullptr;
}

bool FStellarCatalog::SetMaterial(std::uint32_t Id, const TWorldSingleMaterial<float>& Material)
{
    if (const auto* System = FindSystem(Id); System && System->Id == Id && JointOrbit(Id))
    {
        auto Slot = JointSlot(Id);
        auto& Table = EditMaterials();
        auto Index = Table.JointEntries[Slot];
        bool Changed = std::memcmp(&Table.Entries[Index].Material, &Material, sizeof(Material)) != 0;
        _MaterialOverrides[Index] = true;
        if (!Changed) return false;
        Table.Entries[Index].Material = Material;
        UpdateJointMaterials(Id, Table.JointRemnants[Slot]);
        return true;
    }
    const auto* Star = Find(Id);
    if (!Star || !HasCompactSpacetime(Star->Appearance)) return false;
    auto Source = std::uint32_t(Star - _Stars.data());
    auto Index = _StarMaterials[Source];
    float PreviousRadius = CatalogCompactRadius(*Star, _Frame.Materials->Entries[Index].Material);
    EditMaterials().Entries[Index].Material = Material;
    _MaterialOverrides[Index] = true;
    UpdateMaterial(Source);
    if (PreviousRadius == _Frame.MaximumDiskRadius && CatalogCompactRadius(*Star, Material) < PreviousRadius)
    {
        _Frame.MaximumDiskRadius = 0.0f;
        for (auto Radius : _CompactRadii)
            _Frame.MaximumDiskRadius = std::max(_Frame.MaximumDiskRadius, Radius);
    }
    for (auto& Sky : _Skies) RefitSky(*Sky, std::span(&Source, 1));
    if (_PendingSky.valid()) _PendingSkyChanges.push_back(Source);
    return true;
}

const FCatalogFrame& FStellarCatalog::PrepareFrame(const FPosition& Camera, double UnitMeters, double RealSeconds,
                                                std::uint32_t ActiveBlackHole, const FSkyView* SkyView, double MaterialSeconds,
                                                std::span<const FCatalogJointQuery> JointQueries, bool LocalDomainsOnly)
{
    static const bool Profile = std::getenv("NPGS_FRAME_PROFILE") != nullptr;
    auto Now = [&] { return Profile ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}; };
    auto Started = Now();
    ++_AnimationFrame;
    if (!LocalDomainsOnly)
    {
        EnsureNearbySystems(Camera);
        PrepareSystems();
    }
    auto SystemsDone = Now();
    _Frame.Uploads.clear();
    _Frame.UnresolvedPages.clear();
    _Frame.EmissionUpdates.clear();
    std::sort(_PendingEmissionPages.begin(), _PendingEmissionPages.end());
    _PendingEmissionPages.erase(std::unique(_PendingEmissionPages.begin(), _PendingEmissionPages.end()), _PendingEmissionPages.end());
    for (auto PageIndex : _PendingEmissionPages)
    {
        auto& Changes = _Pages[PageIndex].EmissionOverrides;
        for (const auto& [Slot, Radiance] : Changes)
            _Frame.EmissionUpdates.emplace_back(PageIndex * 257u + Slot, Radiance);
        Changes.clear();
    }
    _PendingEmissionPages.clear();
    _Frame.Camera = Camera;
    _Frame.Holes.clear();
    _Frame.Transparent.clear();
    std::vector<std::pair<std::uint32_t, double>> AnimationSources;
    double Enter = Visibility.PixelBrightness;
    double Exit = Enter * Visibility.Hysteresis;
    _Frame.Photometry = glm::vec4(Enter, Exit, Visibility.PixelSolidAngle, 1.0 / UnitMeters);
    if (JointOrbit(ActiveBlackHole)) ActiveBlackHole = FindSystem(ActiveBlackHole)->Id;
    _Frame.Options = glm::uvec4(Visibility.Enabled && !Visibility.Conservative,
        ActiveBlackHole, Visibility.Selected, Visibility.BlackHolesEmit);
    _Frame.MotionUnitMeters = UnitMeters;
    PrepareJointQueries(JointQueries, UnitMeters);
    if (!LocalDomainsOnly)
    {
        PrepareSystemPhotometryFrame(Camera, UnitMeters);
        PrepareSky(Camera, ActiveBlackHole, SkyView);
    }
    auto SkyDone = Now();
    PrepareMotions(Camera, UnitMeters);
    if (LocalDomainsOnly)
    {
        // 调用者只消费已有局部域，仍由目录准备统一运动与动画；不构造背景或流送普通天体。
        std::vector<std::pair<std::uint32_t, double>> Sources;
        auto Add = [&](std::uint32_t Id) {
            if (const auto* Star = Find(Id))
                Sources.emplace_back(std::uint32_t(Star - _Stars.data()), glm::length(Star->Position.RelativeTo(Camera)));
        };
        if (JointOrbit(ActiveBlackHole))
            for (auto Id : Members(ActiveBlackHole)) Add(Id);
        else Add(ActiveBlackHole);
        PrepareAnimationClocks(Sources, MaterialSeconds);
        return _Frame;
    }
    auto MotionsDone = Now();
    std::array<glm::dvec4, 5> Frustum;
    std::array<double, 5> FrustumMargin;
    for (std::size_t I = 0; I < Frustum.size(); ++I)
    {
        const auto& Values = Visibility.FrustumPlanes[I];
        Frustum[I] = glm::dvec4(Values[0], Values[1], Values[2], Values[3]);
        FrustumMargin[I] = glm::length(glm::dvec3(Frustum[I])) + std::abs(Frustum[I].w);
    }
    auto InView = [&](const glm::dvec3& Center, double Radius) {
        double Distance = glm::length(Center);
        for (std::size_t I = 0; I < Frustum.size(); ++I)
            if (glm::dot(glm::dvec3(Frustum[I]), Center) + Frustum[I].w * Distance
                < -Radius * FrustumMargin[I]) return false;
        return true;
    };
    // 透镜读取独立的全天光量缓存，不再迫使所有直达光实例页常驻。
    auto Delta = Camera.RelativeTo(_PreviousCamera);
    double Elapsed = RealSeconds - _PreviousRealTime;
    glm::dvec3 Prediction = Elapsed > 0.0 && Elapsed < 0.5 ? Delta * (0.5 / Elapsed) : glm::dvec3(0.0);
    _PreviousCamera = Camera;
    _PreviousRealTime = RealSeconds;
    // 调度用的角域光量上界，与实体层级无关。整页光量加入所有可能覆盖的图块，
    // 不把平均面亮度当上界，也不先丢弃暗星；不同页在同一方向的光量先相加。
    constexpr int Columns = 64, Rows = 36;
    using FRectangle = std::array<int, 4>;
    std::array<TCatalogVisibility<Columns, Rows>, 2> Brightness;
    struct FPageView
    {
        glm::dvec3 Center;
        double Radius, Distance, PredictedDistance;
        bool Unresolved = false;
        std::array<FRectangle, 2> Rectangles;
        std::array<double, 2> Brightness;
    };
    std::vector<FPageView> PageViews(_Pages.size());
    double PredictionLength = glm::length(Prediction);
    double PixelWidth = std::sqrt(Visibility.PixelSolidAngle);
    PreparePlanetModels(Camera, PixelWidth, UnitMeters);
    std::vector<double> PlanetPageIntensity(_Pages.size(), 0.0);
    if (_Frame.Planets)
        for (auto I : _PreparedPlanetRadiometry)
        {
            const auto& Star = *Find(_Frame.Planets->Owners[I]);
            const auto& Far = _Frame.PlanetFrames[I].FarRadiance;
            double Added = std::max(0.0, VisualY(glm::vec3(Far) - Star.Radiance));
            PlanetPageIntensity[_StarPages[&Star - _Stars.data()]] += Pi * Star.RadiusMeters * Star.RadiusMeters * Far.w * Added;
        }
    for (const auto& Prepared : _Frame.SystemPhotometryModels)
    {
        const auto& Model = *Prepared;
        if (Model.ContainsCompact || !(Model.AdditionalVisualIntensity > 0.0)) continue;
        double Distance = glm::length(Model.Center.RelativeTo(Camera));
        if (Model.RadiusMeters >= 0.1 * PixelWidth * Distance) continue;
        auto Page = _StarPages[_IdToIndex.at(Model.RepresentativeId)];
        PlanetPageIntensity[Page] += Model.AdditionalVisualIntensity;
    }
    std::array<std::uint32_t, 2> PinnedPages{UINT32_MAX, UINT32_MAX};
    std::array<std::uint32_t, 2> PinnedIds{_Frame.Options.y, Visibility.Selected};
    for (std::size_t I = 0; I < PinnedIds.size(); ++I)
        if (const auto* Star = Find(PinnedIds[I])) PinnedPages[I] = _StarPages[Star - _Stars.data()];
    auto Plane = [&](std::size_t Index) {
        const auto& P = Visibility.FrustumPlanes[Index];
        return glm::dvec4(P[0], P[1], P[2], P[3]);
    };
    auto DepthPlane = Plane(4);
    double DepthSquare = glm::dot(DepthPlane, DepthPlane);
    double Tx = glm::dot(Plane(0) + Plane(1), DepthPlane) / (2.0 * DepthSquare);
    double Ty = glm::dot(Plane(2) + Plane(3), DepthPlane) / (2.0 * DepthSquare);
    std::array<glm::dvec4, 3> Projection{(Plane(0) - Plane(1)) / (2.0 * Tx),
        (Plane(2) - Plane(3)) / (2.0 * Ty), DepthPlane};
    glm::dvec3 ProjectionMargin;
    for (int Axis = 0; Axis < 3; ++Axis)
        ProjectionMargin[Axis] = glm::length(glm::dvec3(Projection[Axis])) + std::abs(Projection[Axis].w);
    double FilterMargin = 2.0 * PixelWidth * std::pow(1.0 + Tx * Tx + Ty * Ty, 0.75);
    auto Project = [&](const glm::dvec3& Center, double Distance, double Radius) -> FRectangle {
        glm::dvec3 Value, Margin;
        Radius += FilterMargin * Distance; // 像素过滤核的边缘支持域。
        for (int Axis = 0; Axis < 3; ++Axis)
        {
            Value[Axis] = glm::dot(glm::dvec3(Projection[Axis]), Center) + Projection[Axis].w * Distance;
            Margin[Axis] = Radius * ProjectionMargin[Axis];
        }
        if (Value.z + Margin.z <= 0.0) return {0, 0, 0, 0};
        if (Value.z <= Margin.z) return {0, 0, Columns, Rows};
        auto A = (glm::dvec2(Value) - glm::dvec2(Margin)) / (Value.z - Margin.z);
        auto B = (glm::dvec2(Value) - glm::dvec2(Margin)) / (Value.z + Margin.z);
        auto C = (glm::dvec2(Value) + glm::dvec2(Margin)) / (Value.z - Margin.z);
        auto D = (glm::dvec2(Value) + glm::dvec2(Margin)) / (Value.z + Margin.z);
        auto Lower = glm::clamp(0.5 * (glm::min(glm::min(A, B), glm::min(C, D)) + 1.0), 0.0, 1.0);
        auto Upper = glm::clamp(0.5 * (glm::max(glm::max(A, B), glm::max(C, D)) + 1.0), 0.0, 1.0);
        return {int(std::floor(Lower.x * Columns)), int(std::floor(Lower.y * Rows)),
            int(std::ceil(Upper.x * Columns)), int(std::ceil(Upper.y * Rows))};
    };
    for (std::size_t I = 0; I < _Pages.size(); ++I)
    {
        const auto& Page = _Pages[I];
        auto& View = PageViews[I];
        auto Offset = Camera.RelativeTo(Page.Origin);
        auto Center = View.Center = 0.5 * (Page.Minimum + Page.Maximum) - Offset;
        double Radius = View.Radius = 0.5 * glm::length(Page.Maximum - Page.Minimum);
        View.Distance = glm::length(Center);
        double Intensity = Page.TotalIntensity + PlanetPageIntensity[I]
            + Page.HoleRadiusSquaredSum * Visibility.DiskIntensityPerRadiusSquared;
        for (int Predict = 0; Predict < 2; ++Predict)
        {
            auto Travel = Predict ? Prediction : glm::dvec3(0.0);
            auto Lower = glm::min(Offset, Offset + Travel), Upper = glm::max(Offset, Offset + Travel);
            auto Separation = glm::max(glm::max(Page.Minimum - Upper, Lower - Page.Maximum), glm::dvec3(0.0));
            if (Predict) View.PredictedDistance = glm::length(Separation);
            double DistanceSquared = std::max(glm::dot(Separation, Separation), 1.0);
            double Value = Intensity / (Visibility.PixelSolidAngle * DistanceSquared);
            auto Bounds = Project(Center, View.Distance, Radius + (Predict ? 0.0875 * View.Distance + PredictionLength : 0.0));
            View.Rectangles[Predict] = Bounds;
            View.Brightness[Predict] = Value;
            Brightness[Predict].Add(Bounds, Value, Predict ? Exit : Enter);
        }
    }
    for (auto& Field : Brightness) Field.Finish();
    auto BrightRegion = [&](std::size_t Index, int Predict) {
        return Brightness[Predict].Intersects(PageViews[Index].Rectangles[Predict]);
    };
    std::vector<std::pair<double, std::uint32_t>> Requests;
    std::vector<std::uint32_t> VolumePages;
    ActiveCount = 0;
    VisitedNodes = _Pages.size();
    for (std::uint32_t I = 0; I < _Pages.size(); ++I)
    {
        auto& Page = _Pages[I];
        auto& Target = _Frame.Pages[I];
        auto& View = PageViews[I];
        double PredictedDistance = View.PredictedDistance;
        bool Pinned = PinnedPages[0] == I || PinnedPages[1] == I;
        bool Hole = 2.0 * Pi * Page.MaximumHoleRadius >= 0.1 * Visibility.PixelSolidAngle * std::max(PredictedDistance, 1.0);
        // 复用光量投影阶段的同一几何；预取仍保留5度视野、半秒平移和两秒卸载滞回。
        bool InFrustum = InView(View.Center, View.Radius + 0.0875 * View.Distance + PredictionLength);
        if (InFrustum && !Page.VolumeSlots.empty())
        {
            // 页包围已包含成员的轨道和材质半径。这是全页任意入射深度的下界。
            double Depth = glm::dot(glm::dvec3(DepthPlane), View.Center) + DepthPlane.w * View.Distance;
            double MinimumDepth = std::max(0.0, Depth - View.Radius * ProjectionMargin.z);
            if (Page.MaximumVolumeRadius >= PixelWidth * MinimumDepth) VolumePages.push_back(I);
        }
        bool Opaque = Page.OpaqueRadius > PixelWidth * std::max(PredictedDistance, 1.0);
        // 亮度只决定请求优先级，不决定源是否发光。亚像素页直接使用同一光量代理。
        bool Unresolved = View.Unresolved = !Pinned && !Hole && !Opaque && !Visibility.Conservative
            && View.Radius < 0.1 * PixelWidth * View.Distance;
        unsigned Priority = Pinned || Opaque || !_Frame.Options.x || BrightRegion(I, 0)
            ? 2u : BrightRegion(I, 1) ? 1u : 0u;
        // 在展开角尺度的一半处开始预取；远景仍绘制到真正需要详细页时。
        bool Prefetch = View.Radius >= 0.05 * PixelWidth * std::max(PredictedDistance, 1.0);
        bool Wanted = Pinned || (InFrustum && (!Unresolved || Prefetch));
        if (InFrustum && Unresolved)
            _Frame.UnresolvedPages.push_back({_Frame.UnresolvedSourceCount(), Page.UnresolvedPayload});
        if (Wanted) Page.LastWanted = RealSeconds;
        if (!Wanted && RealSeconds - Page.LastWanted > 2.0) Page.Resident = false;
        // 眼前亮源先于单纯近邻上传；预取候选随后补齐。
        if (Wanted && !Page.Resident) Requests.emplace_back(Pinned ? -1e100
            : -(Priority == 2u ? 1e50 : Priority == 1u ? 1e25 : 1.0) * std::min(View.Brightness[1], 1e40), I);
        auto Relative = Page.Origin.RelativeTo(Camera);
        Target.AnchorHigh = glm::vec3(Relative);
        Target.AnchorLow = glm::vec3(Relative - glm::dvec3(Target.AnchorHigh));
        Target.Pinned = Pinned;
        Target.Visible = 1;
        if (InFrustum || Pinned)
            for (auto Slot : Page.PhotometrySlots) _Frame.SystemPhotometries[Slot].Identity.w = 1;
        Target.Range = glm::uvec4(I * 257, Page.Indices.size(), Page.Resident ? (Unresolved ? 2u : 1u) : 0u, Page.Version);
        if (Page.Resident) ActiveCount += Page.Indices.size();
    }
    std::sort(Requests.begin(), Requests.end());
    unsigned UploadBudget = 32;
    for (auto [Distance, Index] : Requests)
    {
        auto& Page = _Pages[Index];
        if (UploadBudget == 0) break;
        _Frame.Uploads.push_back({Index, MakePagePayload(Index)});
        Page.Resident = true;
        ++Page.Version;
        _Frame.Pages[Index].Range.z = PageViews[Index].Unresolved ? 2u : 1u;
        _Frame.Pages[Index].Range.w = Page.Version;
        ActiveCount += Page.Indices.size();
        --UploadBudget;
    }
    auto VisibilityDone = Now();
    // 只收集可能已分辨的体积源；直线背景由光栅深度分层，不作逐像素目录查询。
    std::size_t ExaminedVolumeSlots = 0;
    for (auto PageIndex : VolumePages)
    {
        if (_Frame.Pages[PageIndex].Range.z != 1u) continue;
        const auto& Page = _Pages[PageIndex];
        ExaminedVolumeSlots += Page.VolumeSlots.size();
        for (auto Slot : Page.VolumeSlots)
        {
            auto Index = Page.Indices[Slot];
            const auto& Star = _Stars[Index];
            double Radius = SourceBound(Star);
            auto Center = Star.Position.RelativeTo(Camera);
            double Bound = Radius + Star.OrbitBound;
            double DepthBound = glm::dot(glm::dvec3(DepthPlane), Center) + DepthPlane.w * glm::length(Center)
                - Bound * ProjectionMargin.z;
            if (Radius < PixelWidth * std::max(0.0, DepthBound)
                || !InView(Center, Bound)) continue;
            auto Relative = Observed(Star.Id, Camera).Position.RelativeTo(Camera);
            double Distance = glm::length(Relative);
            double Depth = glm::dot(glm::dvec3(DepthPlane), Relative) + DepthPlane.w * Distance;
            double Margin = Radius * ProjectionMargin.z;
            if (Radius < PixelWidth * std::max(0.0, Depth - Margin)
                || !InView(Relative, Radius)) continue;
            auto ResidentIndex = PageIndex * 257u + Slot;
            _Frame.Transparent.push_back({glm::vec4(Relative / UnitMeters, Radius / UnitMeters), ResidentIndex});
            if (Star.Appearance == EStellarAppearance::Giant) AnimationSources.emplace_back(Index, Distance);
        }
    }
    // 先用所有轨道时刻的空间包围筛选；只给可能进入域/材质时钟的源求推迟位置。
    double HoleReach = std::max(2.0 * Pi / (0.1 * Visibility.PixelSolidAngle),
        2.0 * std::max(double(_Frame.MaximumDiskRadius), 1.0) / PixelWidth);
    HoleReach *= 1.000001; // 下游屏幕判据转成 FP32，向外保留其舍入范围。
    for (std::uint32_t NodeIndex = 0; NodeIndex < _Topology.size();)
    {
        const auto& Node = _Topology[NodeIndex];
        const auto& Bounds = _Bounds[NodeIndex];
        if (!(Bounds.MaximumHoleRadius > 0.0)) { NodeIndex = Node.End; continue; }
        auto Offset = Camera.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        double Reach = Bounds.MaximumHoleRadius * HoleReach;
        if (glm::dot(Gap, Gap) > Reach * Reach) { NodeIndex = Node.End; continue; }
        ++NodeIndex;
        if (Node.Star < 0 || !HasCompactSpacetime(_Stars[Node.Star].Appearance)) continue;
        auto Index = std::uint32_t(Node.Star);
        const auto& Source = _Stars[Index];
        FCatalogStarGpu Hole;
        Hole.ObjectId = Source.Id;
        Hole.SpinAxis = CatalogShapeAxis(Source);
        Hole.Motion = Source.Motion;
        Hole.PositionRadius = glm::vec4(Observed(Source.Id, Camera).Position.RelativeTo(Camera) / UnitMeters, Source.RadiusMeters / UnitMeters);
        Hole.Properties = glm::vec3(float(Source.Appearance), HasCompactSpacetime(Source.Appearance) ? CompactSpacetimeSpin(Source) : Source.Spin, CompactGravityRadius(Source) / UnitMeters);
        if (_Frame.Materials->Entries[_StarMaterials[Index]].Owner != ActiveBlackHole)
            _Frame.Holes.push_back(Hole);
        double Distance = glm::length(glm::dvec3(Hole.PositionRadius)) * UnitMeters;
        if (CompactGravityRadius(Source) * std::max(double(_Frame.MaximumDiskRadius), 1.0)
            > 0.5 * PixelWidth * Distance)
            AnimationSources.emplace_back(Index, Distance);
    }
    for (const auto& [Index, Distance] : AnimationSources)
    {
        auto Id = _Stars[Index].Id;
        if (const auto* System = FindSystem(Id)) Id = System->Id;
        TouchObservedSystem(ObservationSlot(Id));
        PrepareObservedSystem(Id);
    }
    PrepareAnimationClocks(AnimationSources, MaterialSeconds);
    // 光度先参与页请求；驻留确定后，只有实际消费者需要完整的行星照明。
    // 相机在域外也可能看到透镜，因此只有完全没有引力候选时才按直达视图退出。
    if (!Visibility.LensQueries && _Frame.Holes.empty())
    {
        auto HasDirectConsumer = [&](std::uint32_t Index) {
            auto Source = _IdToIndex.at(_Frame.Planets->Owners[Index]);
            auto Page = _StarPages[Source];
            return (_Frame.Pages[Page].Range.z == 1u || PageViews[Page].Unresolved)
                && InView(PageViews[Page].Center, PageViews[Page].Radius);
        };
        std::erase_if(_Frame.PlanetFarReceivers, [&](const auto& Receiver) { return !HasDirectConsumer(Receiver.x); });
        std::erase_if(_Frame.PlanetCandidates, [&](auto Index) { return !HasDirectConsumer(Index); });
    }
    if (Profile)
    {
        auto Milliseconds = [](auto Begin, auto End) { return std::chrono::duration<double, std::milli>(End - Begin).count(); };
        std::cout << "CATALOG_PROFILE systems_ms=" << Milliseconds(Started, SystemsDone)
            << " sky_ms=" << Milliseconds(SystemsDone, SkyDone)
            << " motions_ms=" << Milliseconds(SkyDone, MotionsDone)
            << " visibility_ms=" << Milliseconds(MotionsDone, VisibilityDone)
            << " sources_ms=" << Milliseconds(VisibilityDone, Now())
            << " volume_pages=" << VolumePages.size() << " volume_slots=" << ExaminedVolumeSlots
            << " volume_layers=" << _Frame.Transparent.size()
            << " hole_candidates=" << _Frame.Holes.size()
            << " near_planets=" << _Frame.PlanetCandidates.size()
            << " far_planets=" << _Frame.PlanetFarReceivers.size()
            << " system_photometries=" << _Frame.SystemPhotometries.size() << std::endl;
    }
    return _Frame;
}

void FStellarCatalog::PrepareAnimationClocks(
    std::span<const std::pair<std::uint32_t, double>> Sources, double Seconds)
{
    auto Prepare = [&](std::uint32_t Id, double Rate, std::uint32_t First, unsigned Count) {
        auto& Clock = _AnimationClocks[Id];
        double Delay = (_Observation.Time - ResolveObservedSystem(Id).Time).ToDouble();
        Clock.UpdateResolved(Seconds, Delay, Rate, Id, _AnimationFrame);
        auto Packed = Clock.Pack(0.0);
        for (unsigned I = 0; I < Count; ++I)
        {
            auto Index = First + I;
            if (_Frame.Materials->Entries[Index].AnimationEpoch == Packed) continue;
            auto& Table = EditMaterials();
            Table.Entries[Index].AnimationEpoch = Packed;
            ++Table.Versions[Index];
        }
    };
    for (const auto& [Index, Distance] : Sources)
    {
        const auto& Star = _Stars[Index];
        if (!HasCompactSpacetime(Star.Appearance)) continue;
        Prepare(Star.Id, 299792458.0 / CompactGravityRadius(Star), _StarMaterials[Index], 1);
        if (const auto* Joint = JointOrbit(Star.Id))
        {
            auto Id = FindSystem(Star.Id)->Id;
            auto Base = _Frame.Materials->JointEntries[JointSlot(Id)];
            double Radius = 2.0 * (Joint->Mass[0] + Joint->Mass[1]) * Joint->LengthUnitMeters;
            Prepare(Id, 299792458.0 / Radius, Base, 3);
        }
    }
}

glm::vec4 FStellarCatalog::AnimationClock(std::uint32_t Id) const
{
    if (!Find(Id) && !FindSystem(Id)) return glm::vec4(0.0f);
    double Delay = (_Observation.Time - ResolveObservedSystem(Id).Time).ToDouble();
    if (auto It = _AnimationClocks.find(Id); It != _AnimationClocks.end()) return It->second.Pack(Delay);
    FAnimationClock Clock;
    Clock.Update(Delay, Id);
    return Clock.Pack();
}

std::shared_ptr<const FCatalogSky> FStellarCatalog::MakeFixedSky(const FPosition& Origin) const
{
    FSkyBuildInput Input;
    std::shared_ptr<FSkyInputPage> Page;
    for (auto Star : _Stars)
    {
        if (Star.Appearance != EStellarAppearance::Disk && Star.Appearance != EStellarAppearance::Giant) continue;
        if (Input.Count % 256 == 0)
        {
            Page = std::make_shared<FSkyInputPage>();
            Input.Pages.push_back(Page);
        }
        // 固定天空只保留方向、角尺寸与辐亮度，不持有天体运动或表面模拟。
        Star.Appearance = EStellarAppearance::Disk;
        Star.System = Star.ParentId = Star.Motion = 0;
        Star.OrbitBound = Star.PlanetaryBound = 0.0;
        (*Page)[Input.Count++ % 256] = {Star, Star.RadiusMeters};
    }
    return BuildSky(Origin, 0, Input);
}

FStellarCatalog::FSkyBuildInput FStellarCatalog::SnapshotSky()
{
    // 源页发布后不可变；新锚点只复制页引用，修改过的页在此重新发布。
    auto PageCount = (_Stars.size() + 255) / 256;
    _SkyInputPages.resize(PageCount);
    if (_SkyInputCount != _Stars.size())
        for (auto Page = _SkyInputCount / 256; Page < PageCount; ++Page)
            _SkyInputDirtyPages.push_back(std::uint32_t(Page));
    std::sort(_SkyInputDirtyPages.begin(), _SkyInputDirtyPages.end());
    _SkyInputDirtyPages.erase(std::unique(_SkyInputDirtyPages.begin(), _SkyInputDirtyPages.end()), _SkyInputDirtyPages.end());
    for (auto PageIndex : _SkyInputDirtyPages)
    {
        auto Page = std::make_shared<FSkyInputPage>();
        auto End = std::min(_Stars.size(), std::size_t(PageIndex + 1) * 256);
        for (auto I = std::size_t(PageIndex) * 256; I < End; ++I)
        {
            auto Owner = HasCompactSpacetime(_Stars[I].Appearance)
                ? _Frame.Materials->Entries[_StarMaterials[I]].Owner : _Stars[I].Id;
            (*Page)[I % 256] = {_Stars[I], SourceBound(_Stars[I]), SurfaceIndex(std::uint32_t(I)), _StarMaterials[I], Owner, SystemPhotometryReference(_Stars[I]), ObservationSlot(_Stars[I].Id)};
        }
        _SkyInputPages[PageIndex] = std::move(Page);
    }
    _SkyInputDirtyPages.clear();
    _SkyInputCount = _Stars.size();
    FSkyBuildInput Input;
    Input.Pages = _SkyInputPages;
    Input.Count = _Stars.size();
    Input.MaterialRadii = _CompactRadii;
    return Input;
}

void FStellarCatalog::RefitSources(std::span<const std::uint32_t> Sources, bool EmissionOnly)
{
    if (Sources.empty()) return;
    for (auto Source : Sources)
        if (auto System = _Stars[Source].System)
            _SystemPhotometry.erase(_Systems[System - 1].Id);
    if (!EmissionOnly) RefreshSystemPhotometryReferences(Sources);
    std::vector<std::uint32_t> Related;
    if (!EmissionOnly)
    {
        Related.assign(Sources.begin(), Sources.end());
        std::vector<std::uint32_t> Systems;
        for (auto Source : Sources)
            if (_Stars[Source].System) Systems.push_back(_Stars[Source].System - 1);
        std::sort(Systems.begin(), Systems.end());
        Systems.erase(std::unique(Systems.begin(), Systems.end()), Systems.end());
        _SystemRadiometryRadii.resize(_Systems.size(), -1.0);
        for (auto System : Systems)
        {
            _SystemRadiometryRadii[System] = -1.0;
            for (auto Id : _SystemMembers[System])
                if (auto It = _IdToIndex.find(Id); It != _IdToIndex.end()) Related.push_back(It->second);
        }
        std::sort(Related.begin(), Related.end());
        Related.erase(std::unique(Related.begin(), Related.end()), Related.end());
        Sources = Related;
    }
    std::vector<std::uint32_t> Nodes, Pages;
    for (auto Source : Sources)
    {
        for (auto Node = _StarLeaves[Source]; Node != 0xffffffffu; Node = _Parents[Node]) Nodes.push_back(Node);
        Pages.push_back(_StarPages[Source]);
        _SkyInputDirtyPages.push_back(Source / 256);
    }
    std::sort(Nodes.begin(), Nodes.end(), std::greater<>());
    Nodes.erase(std::unique(Nodes.begin(), Nodes.end()), Nodes.end());
    for (auto Node : Nodes) RefitBounds(Node);
    std::sort(Pages.begin(), Pages.end());
    Pages.erase(std::unique(Pages.begin(), Pages.end()), Pages.end());
    if (EmissionOnly)
        for (auto Page : Pages) RefitPageEmission(Page, Sources);
    else
        for (auto Page : Pages) RebuildPage(Page);
    for (auto& Sky : _Skies) RefitSky(*Sky, Sources, EmissionOnly);
    if (_PendingSky.valid()) _PendingSkyChanges.insert(_PendingSkyChanges.end(), Sources.begin(), Sources.end());
}

void FStellarCatalog::CollectSky()
{
    if (!_PendingSky.valid()
        || _PendingSky.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
    auto Sky = _PendingSky.get();
    RefitSkyMaterialBounds(*Sky);
    std::sort(_PendingSkyChanges.begin(), _PendingSkyChanges.end());
    _PendingSkyChanges.erase(std::unique(_PendingSkyChanges.begin(), _PendingSkyChanges.end()), _PendingSkyChanges.end());
    RefitSky(*Sky, _PendingSkyChanges);
    _PendingSkyChanges.clear();
    _Skies.push_back(std::move(Sky));
    if (_Skies.size() > 3) _Skies.erase(_Skies.begin());
}

std::shared_ptr<FCatalogSky> FStellarCatalog::BuildSky(const FPosition& Origin, std::uint32_t Owner,
    const FSkyBuildInput& Input)
{
    auto Started = std::chrono::steady_clock::now();
    auto Sky = std::make_shared<FCatalogSky>();
    Sky->Origin = Origin;
    Sky->Owner = Owner;
    Sky->Sources.resize(Input.Count);
    Sky->SourceLeaves.resize(Input.Count);
    Sky->Nodes.reserve(2 * Input.Count);
    std::vector<glm::dvec3> Directions(Input.Count), Fluxes(Input.Count);
    std::vector<double> Distances(Input.Count), Supports(Input.Count), AngularRadii(Input.Count);
    std::vector<glm::dvec4> Ranges(Input.Count);
    std::vector<std::uint32_t> Cells(Input.Count);
    std::vector<std::uint8_t> Indexed(Input.Count, 0);
    std::array<double, 2> GridMinimum{1e300, 1e300}, GridRadius{}, GridOrbit{}, GridSupport{};
    std::vector<std::uint32_t> Order(Input.Count);
    std::iota(Order.begin(), Order.end(), 0u);
    auto ProjectSource = [&](std::size_t I) {
        const auto& Source = Input.Read(I).Star;
        auto Offset = Source.Position.RelativeTo(Origin);
        double Distance = glm::length(Offset);
        Distances[I] = Distance;
        Directions[I] = Distance > 0.0 ? Offset / Distance : glm::dvec3(0.0, 0.0, 1.0);
        auto D = Directions[I];
        auto A = glm::abs(D);
        unsigned Face;
        glm::dvec2 Uv;
        if (A.x >= A.y && A.x >= A.z) { Face = D.x >= 0 ? 0 : 1; Uv = glm::dvec2(D.y, D.z) / A.x; }
        else if (A.y >= A.z) { Face = D.y >= 0 ? 2 : 3; Uv = glm::dvec2(D.x, D.z) / A.y; }
        else { Face = D.z >= 0 ? 4 : 5; Uv = glm::dvec2(D.x, D.y) / A.z; }
        auto Cell = glm::uvec2(glm::clamp(glm::floor((Uv * 0.5 + 0.5) * double(128)),
            glm::dvec2(0.0), glm::dvec2(128 - 1)));
        Cells[I] = Face * 128 * 128 + Cell.y * 128 + Cell.x;
        bool Compact = HasCompactSpacetime(Source.Appearance);
        double Nearest = std::max(0.0, Distance - Source.OrbitBound);
        double Support = Compact ? Input.Read(I).Bound / 1.135
            * std::max(1.135, double(Input.MaterialRadii[Input.Read(I).Material])) : Input.Read(I).Bound;
        Supports[I] = Support;
        Ranges[I] = glm::dvec4(Nearest, Distance + Source.OrbitBound, Input.Read(I).Bound, Source.OrbitBound);
        AngularRadii[I] = Compact ? 0.0 : Source.RadiusMeters / std::max(Distance, Source.RadiusMeters);
        if (Input.Read(I).Owner != Owner)
        {
            unsigned Type = HasCompactSpacetime(Source.Appearance) ? 1 : 0;
            Indexed[I] = Nearest > 0.0 && (Support + Source.OrbitBound) / Nearest <= 0.5 / 128;
        }
        double AngularRadius = Source.RadiusMeters / std::max(Distance, Source.RadiusMeters);
        Fluxes[I] = glm::dvec3(Source.Radiance) * (Pi * AngularRadius * AngularRadius * CatalogProjectedRatio(Source, D));
        auto& Value = Sky->Sources[I];
        Value.Star.PositionRadius = glm::vec4(Offset, Source.RadiusMeters);
        Value.PositionLow = glm::vec3(Offset - glm::dvec3(Value.Star.PositionRadius));
        Value.PositionWords = Source.Position.Words();
        Value.Star.SurfaceIndex = Input.Read(I).Surface;
        Value.Star.SpinAxis = CatalogShapeAxis(Source);
        Value.Star.Motion = Source.Motion;
        Value.Star.ObjectId = Source.Id;
        Value.Star.Observation = Input.Read(I).Observation;
        Value.Star.SystemPhotometry = Input.Read(I).Photometry;
        Value.Star.RadianceTemperature = glm::vec4(Source.Radiance,
            HasCompactSpacetime(Source.Appearance) ? float(Input.Read(I).Material + 1u) : Source.Temperature);
        Value.Star.GiantClockRatio = Source.Appearance == EStellarAppearance::Giant
            ? GiantAnimationClockRatio(Source.RadiusMeters, Source.Temperature) : 0.0f;
        Value.Star.Properties = glm::vec3(float(Source.Appearance), HasCompactSpacetime(Source.Appearance) ? CompactSpacetimeSpin(Source) : Source.Spin,
            2953.339382 * Source.MassKg / kSolarMass);
    };
    for (std::size_t I = 0; I < Input.Count; ++I) ProjectSource(I);
    for (std::size_t I = 0; I < Input.Count; ++I)
    {
        if (!Indexed[I]) continue;
        unsigned Type = HasCompactSpacetime(Input.Read(I).Star.Appearance) ? 1 : 0;
        auto Range = Ranges[I];
        GridMinimum[Type] = std::min(GridMinimum[Type], Range.x);
        GridRadius[Type] = std::max(GridRadius[Type], Range.z / Range.x);
        GridOrbit[Type] = std::max(GridOrbit[Type], Range.w / Range.x);
        GridSupport[Type] = std::max(GridSupport[Type], Supports[I] / Range.x);
    }
    auto Prepared = std::chrono::steady_clock::now();
    auto FirstHole = std::partition(Order.begin(), Order.end(), [&](auto I) {
        return !HasCompactSpacetime(Input.Read(I).Star.Appearance);
    });
    auto LuminousCount = std::size_t(FirstHole - Order.begin());
    if (LuminousCount > 0)
    {
        std::vector<double> LuminousDistances;
        LuminousDistances.reserve(LuminousCount);
        for (std::size_t I = 0; I < LuminousCount; ++I) LuminousDistances.push_back(Distances[Order[I]]);
        auto Quarter = LuminousDistances.begin() + LuminousCount / 4;
        std::nth_element(LuminousDistances.begin(), Quarter, LuminousDistances.end());
        Sky->ReferenceDistance = *Quarter;
    }
    // 先按方向格的 Morton 次序构树，使一个格子只有一个连续子树。
    // 格内继续按实际方向分割；索引分辨率不量化星点的位置。
    auto CellKey = [&](std::uint32_t Source) {
        auto Cell = Cells[Source];
        auto Spread = [](unsigned Value) {
            Value = (Value | (Value << 8)) & 0x00ff00ffu;
            Value = (Value | (Value << 4)) & 0x0f0f0f0fu;
            Value = (Value | (Value << 2)) & 0x33333333u;
            return (Value | (Value << 1)) & 0x55555555u;
        };
        return Cell / (128 * 128) * (1u << 18)
            + Spread(Cell % 128)
            + 2 * Spread((Cell / 128) % 128);
    };
    // A cut at the highest differing Morton bit keeps every occupied cube
    // cell at both resolutions in a single subtree, even at uneven density.
    auto SplitCells = [&](std::size_t Begin, std::size_t End) {
        auto First = CellKey(Order[Begin]);
        auto Last = CellKey(Order[End - 1]);
        auto Bit = std::bit_floor(First ^ Last);
        auto Boundary = Last & ~(Bit - 1u);
        return std::size_t(std::lower_bound(Order.begin() + Begin, Order.begin() + End, Boundary,
            [&](auto Source, auto Key) { return CellKey(Source) < Key; }) - Order.begin());
    };
    auto SortCells = [&](std::size_t Begin, std::size_t End) {
        std::sort(Order.begin() + Begin, Order.begin() + End,
            [&](auto A, auto B) { return CellKey(A) < CellKey(B); });
    };
    // 当前物理系统从聚合树分离；其单源或成员子树沿同一查询协议补回。
    auto HoleEnd = std::size_t(std::partition(Order.begin() + LuminousCount, Order.end(),
        [&](auto I) { return Input.Read(I).Owner != Owner; }) - Order.begin());
    std::array<std::size_t, 2> Splits;
    Splits[0] = std::partition(Order.begin(), Order.begin() + LuminousCount,
        [&](auto Source) { return Indexed[Source]; }) - Order.begin();
    Splits[1] = std::partition(Order.begin() + LuminousCount, Order.begin() + HoleEnd,
        [&](auto Source) { return Indexed[Source]; }) - Order.begin();
    // 在球面方向上分割，而不是在空间包围盒或实体群组上合并。
    // 线性先序布局用 escape 指针遍历，不向像素分配递归栈。
    std::function<void(std::size_t, std::size_t)> BuildNode = [&](std::size_t Begin, std::size_t End) {
        if (Begin == End) return;
        auto Index = std::uint32_t(Sky->Nodes.size());
        Sky->Nodes.emplace_back();
        Sky->Parents.push_back(0xffffffffu);
        glm::dvec3 Lower(1.0), Upper(-1.0), Flux(0.0);
        double Nearest = std::numeric_limits<double>::max(), Farthest = 0.0, Radius = 0.0, OrbitBound = 0.0, SupportRadius = 0.0;
        auto Cell = Cells[Order[Begin]];
        for (auto I = Begin; I < End; ++I)
        {
            auto S = Order[I];
            if (Cells[S] != Cell) Cell = 0xffffffffu;
            Lower = glm::min(Lower, Directions[S]);
            Upper = glm::max(Upper, Directions[S]);
            Flux += Fluxes[S];
            auto Range = Ranges[S];
            Nearest = std::min(Nearest, Range.x);
            Farthest = std::max(Farthest, Range.y);
            Radius = std::max(Radius, Range.z);
            SupportRadius = std::max(SupportRadius, Supports[S]);
            OrbitBound = std::max(OrbitBound, Range.w);
        }
        auto Center = Lower + Upper;
        Center = glm::dot(Center, Center) > 1e-24 ? glm::normalize(Center) : Directions[Order[Begin]];
        // 围绕实际 FP32 中心求界；圆整误差不能让窄 FOV 漏掉叶源。
        Center = glm::dvec3(glm::vec3(Center));
        double Chord = 0.0;
        for (auto I = Begin; I < End; ++I) Chord = std::max(Chord, glm::length(Directions[Order[I]] - Center));
        FCatalogSkyNodeGpu Node;
        Node.Cone = glm::vec4(Center, PositiveUpper(float(Chord + 2e-7)));
        Node.Flux = glm::vec4(Flux, PositiveUpper(float(SupportRadius)));
        Node.Distance = glm::vec4(PositiveLower(float(Nearest)),
            PositiveUpper(float(Farthest)), PositiveUpper(float(Radius)),
            PositiveUpper(float(OrbitBound)));
        Node.Links.y = End - Begin == 1 ? Order[Begin] : 0xffffffffu;
        Node.Links.z = 0xffffffffu;
        Node.Links.w = Cell;
        if (End - Begin > 1)
        {
            auto Extent = Upper - Lower;
            int Axis = Extent.y > Extent.x ? 1 : 0;
            if (Extent.z > Extent[Axis]) Axis = 2;
            auto Middle = Begin + (End - Begin) / 2;
            auto Split = Begin < LuminousCount ? Splits[0] : Splits[1];
            if (Begin < Split && Split < End) Middle = Split;
            else if (Cell == 0xffffffffu)
            {
                Middle = SplitCells(Begin, End);
            }
            else
                std::nth_element(Order.begin() + Begin, Order.begin() + Middle, Order.begin() + End,
                    [&](auto A, auto B) { return Directions[A][Axis] < Directions[B][Axis]; });
            BuildNode(Begin, Middle);
            auto Right = std::uint32_t(Sky->Nodes.size());
            BuildNode(Middle, End);
            Sky->Parents[Index + 1] = Sky->Parents[Right] = Index;
            constexpr int Axes[6][2]{{0, 0}, {1, 1}, {2, 2}, {0, 1}, {0, 2}, {1, 2}};
            std::array<glm::dvec3, 3> First{};
            std::array<glm::dvec3, 6> Second{};
            for (auto ChildIndex : {Index + 1, Right})
            {
                const auto& Child = Sky->Nodes[ChildIndex];
                auto Shift = glm::dvec3(Child.Cone) - Center;
                auto ChildFlux = glm::dvec3(Child.Flux);
                for (int A = 0; A < 3; ++A)
                    First[A] += glm::dvec3(Child.First[A]) + Shift[A] * ChildFlux;
                for (int M = 0; M < 6; ++M)
                {
                    int A = Axes[M][0], B = Axes[M][1];
                    Second[M] += glm::dvec3(Child.Second[M]) + Shift[A] * glm::dvec3(Child.First[B])
                        + Shift[B] * glm::dvec3(Child.First[A]) + Shift[A] * Shift[B] * ChildFlux;
                }
            }
            for (int A = 0; A < 3; ++A) Node.First[A] = glm::vec4(First[A], 0.0);
            for (int M = 0; M < 6; ++M) Node.Second[M] = glm::vec4(Second[M], 0.0);
        }
        else
        {
            Sky->SourceLeaves[Order[Begin]] = Index;
            auto Source = Order[Begin];
            SetSkySourceMoments(Node, Directions[Source], Flux, AngularRadii[Source], Sky->Sources[Source].Star.SpinAxis);
        }
        Node.First[0].w = Node.Links.y != 0xffffffffu ? SkySourceAngularSupport(Node)
            : std::max(Sky->Nodes[Index + 1].First[0].w, Sky->Nodes[Sky->Nodes[Index + 1].Links.x].First[0].w);
        Node.Links.x = std::uint32_t(Sky->Nodes.size());
        Sky->Nodes[Index] = Node;
    };
    auto BuildGroup = [&](std::size_t Begin, std::size_t End, unsigned Type) {
        auto Split = Splits[Type];
        auto Root = std::uint32_t(Sky->Nodes.size());
        SortCells(Begin, Split);
        SortCells(Split, End);
        BuildNode(Begin, End);
        if (Begin == End) return;
        if (Split == Begin) Sky->GridOverflow[Type] = Root;
        else
        {
            auto IndexedRoot = Split == End ? Root : Root + 1;
            Sky->GridRanges[Type] = {IndexedRoot, Sky->Nodes[IndexedRoot].Links.x};
            if (Split != End) Sky->GridOverflow[Type] = Sky->GridRanges[Type].y;
        }
    };
    BuildGroup(0, LuminousCount, 0);
    Sky->HoleRoot = std::uint32_t(Sky->Nodes.size());
    BuildGroup(LuminousCount, HoleEnd, 1);
    if (HoleEnd != Order.size())
    {
        Sky->OwnerRoot = std::uint32_t(Sky->Nodes.size());
        SortCells(HoleEnd, Order.size());
        BuildNode(HoleEnd, Order.size());
    }
    auto TreeDone = std::chrono::steady_clock::now();
    Sky->Grid.assign(NPGS_SKY_GRID_WORDS, 0xffffffffu);
    auto CoarseCell = [](unsigned Fine) {
        return Fine / 16384u * 1024u + ((Fine / 128u) % 128u) / 4u * 32u + (Fine % 128u) / 4u;
    };
    // Morton splits align both grids. A preorder subtree with N sources has
    // 2*N-1 nodes, ending at the last source leaf in the sorted interval.
    auto WriteCells = [&](std::size_t Begin, std::size_t End, unsigned Type, bool IndexedGroup) {
        auto First = Begin;
        while (First < End)
        {
            unsigned Coarse = CoarseCell(Cells[Order[First]]);
            auto Next = First;
            do
            {
                auto FineBegin = Next;
                unsigned Fine = Cells[Order[Next++]];
                while (Next < End && Cells[Order[Next]] == Fine) ++Next;
                if (IndexedGroup)
                {
                    unsigned Last = Sky->SourceLeaves[Order[Next - 1]];
                    Sky->Grid[Type * NPGS_SKY_FINE_CELLS + Fine] = Last - 2u * unsigned(Next - FineBegin - 1);
                }
            } while (Next < End && CoarseCell(Cells[Order[Next]]) == Coarse);
            unsigned Last = Sky->SourceLeaves[Order[Next - 1]];
            unsigned Offset = IndexedGroup ? NPGS_SKY_INDEXED_CELLS : NPGS_SKY_OVERFLOW_CELLS;
            Sky->Grid[Offset + Type * NPGS_SKY_COARSE_CELLS + Coarse] = Last - 2u * unsigned(Next - First - 1);
            First = Next;
        }
    };
    for (unsigned Type = 0; Type < 2; ++Type)
    {
        WriteCells(Type == 0 ? 0 : LuminousCount, Splits[Type], Type, true);
        WriteCells(Splits[Type], Type == 0 ? LuminousCount : HoleEnd, Type, false);
        Sky->Grid[NPGS_SKY_OVERFLOW_ROOTS + Type] = Sky->GridOverflow[Type];
        Sky->GridLimits[Type] = Sky->GridRanges[Type].x == Sky->GridRanges[Type].y
            ? glm::vec4(std::numeric_limits<float>::max(), 0.0f, 0.0f, 0.0f)
            : glm::vec4(PositiveLower(float(GridMinimum[Type])),
                PositiveUpper(float(GridRadius[Type])), PositiveUpper(float(GridOrbit[Type])),
                PositiveUpper(float(GridSupport[Type])));
    }
    auto Milliseconds = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - Started).count();
    std::cout << "STELLAR_SKY owner=" << Owner << " nodes=" << Sky->Nodes.size()
        << " build_ms=" << Milliseconds
        << " prepare_ms=" << std::chrono::duration<double, std::milli>(Prepared - Started).count()
        << " tree_ms=" << std::chrono::duration<double, std::milli>(TreeDone - Prepared).count() << std::endl;
    if (const char* Directory = std::getenv("NPGS_SKY_DUMP"))
    {
        std::filesystem::create_directories(Directory);
        std::ofstream File(std::filesystem::path(Directory) / ("sky-" + std::to_string(Owner) + ".bin"), std::ios::binary);
        std::array<std::uint32_t, 4> Header{sizeof(FCatalogSkyNodeGpu), std::uint32_t(Sky->Nodes.size()),
            std::uint32_t(Sky->Sources.size()), Sky->HoleRoot};
        File.write(reinterpret_cast<const char*>(Header.data()), sizeof(Header));
        File.write(reinterpret_cast<const char*>(Sky->Nodes.data()), Sky->Nodes.size() * sizeof(FCatalogSkyNodeGpu));
        File.write(reinterpret_cast<const char*>(Sky->Sources.data()), Sky->Sources.size() * sizeof(FCatalogResidentGpu));
    }
    Sky->SourceVersions.resize(Sky->Sources.size(), 0);
    Sky->NodeVersions.resize(Sky->Nodes.size(), 0);
    return Sky;
}

void FStellarCatalog::PrepareSky(const FPosition& Camera, std::uint32_t ActiveBlackHole, const FSkyView* SkyView)
{
    CollectSky();
    FPosition Origin = Camera;
    std::uint32_t Owner = 0;
    // 透镜远天空属于引力系统；远处相机仍可产生小瞄准距离光线。
    // 相机移动只改变查询出口与锚点的相对位置，不改变这份索引的归属。
    // 没有传播域时，局部场景原点不代表天空查询位置；普通观测以相机为锚点。
    if (JointOrbit(ActiveBlackHole))
    {
        // 系统 ID 不占恒星行；联合域和反冲遗迹均以同一物理质心作为查询锚点。
        Owner = FindSystem(ActiveBlackHole)->Id;
        Origin = EvaluateAvailable(Owner, ResolveObservedSystem(Owner).Time).Position;
    }
    else if (const auto* Hole = Find(ActiveBlackHole))
    {
        Owner = Hole->Id;
        // 目录位置是轨道参考中心；索引锚点应接近当前传播域，避免整个天空退化为大视差查询。
        Origin = EvaluateAvailable(Hole->Id, ResolveObservedSystem(Hole->Id).Time).Position;
    }
    if (SkyView && SkyView->RadiusMeters > 0.0) Origin = SkyView->Center;
    if (_Skies.empty())
    {
        _Skies.push_back(BuildSky(Origin, Owner, SnapshotSky()));
        RefitSkyMaterialBounds(*_Skies.back());
    }
    auto Selected = _Skies.back();
    double BestTravel = glm::length(Origin.RelativeTo(Selected->Origin));
    for (const auto& Candidate : _Skies)
    {
        double CandidateTravel = glm::length(Origin.RelativeTo(Candidate->Origin));
        if ((Candidate->Owner == Owner && Selected->Owner != Owner)
            || (Candidate->Owner == Selected->Owner && CandidateTravel < BestTravel))
        {
            Selected = Candidate;
            BestTravel = CandidateTravel;
        }
    }
    double Travel = glm::length(Origin.RelativeTo(Selected->Origin));
    // 叶源按当前事件精确读出，聚合另有视差误差界；重建只约束方向索引退化。
    // 位移不超过四分之一方向格，不因缩小 FOV 重建整份目录。
    double Budget = Selected->DirectionIndexTravelBudget();
    // 活动系统必须完整排除在聚合树之外；同位置切换系统也要匹配所属子树。
    bool Rebuild = Selected->Owner != Owner || Travel > Budget || Selected->Sources.size() != _Stars.size();
    // 首次初始化以后的重建始终在后台进行，系统大位移也不阻塞交互帧。
    if (Rebuild && !_PendingSky.valid())
        _PendingSky = std::async(std::launch::async, [Origin, Owner, Input = SnapshotSky()] {
            return BuildSky(Origin, Owner, Input);
        });
    // 小位移可继续查询旧树；跨地点时由渲染端等待匹配的索引，避免逐像素遍历旧树。
    _Frame.SkyOrigin = Origin;
    _Frame.SkyOwner = Owner;
    auto Used = std::find(_Skies.begin(), _Skies.end(), Selected);
    if (Used != _Skies.end()) _Skies.erase(Used);
    _Skies.push_back(Selected);
    if (Selected->HoleRoot < Selected->Nodes.size()
        && Selected->Nodes[Selected->HoleRoot].Second[5].w != (_Frame.Options.w != 0 ? 2.0f : 1.0f))
        RefitSkyMaterialBounds(*Selected);
    _Frame.Sky = std::move(Selected);
}

FPosition FStellarCatalog::ConstrainNavigation(const FPosition& Start, const FPosition& Destination) const
{
    auto Result = Destination;
    auto Delta = Destination.RelativeTo(Start);
    double Length = glm::length(Delta);
    auto Direction = Length > 0.0 ? Delta / Length : glm::dvec3(0.0);
    double Limit = Length;
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Start.RelativeTo(Bounds.Origin);
        double Begin = 0.0, End = Limit;
        for (int Axis = 0; Axis < 3; ++Axis)
        {
            if (Direction[Axis] == 0.0)
            {
                if (Offset[Axis] < Bounds.Minimum[Axis] || Offset[Axis] > Bounds.Maximum[Axis]) End = -1.0;
            }
            else
            {
                double A = (Bounds.Minimum[Axis] - Offset[Axis]) / Direction[Axis];
                double B = (Bounds.Maximum[Axis] - Offset[Axis]) / Direction[Axis];
                Begin = std::max(Begin, std::min(A, B));
                End = std::min(End, std::max(A, B));
            }
        }
        if (Begin > End) { I = Node.End; continue; }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (Star.Appearance != EStellarAppearance::Planet || !PlanetHasHardSurface(Star.EvolutionPhase)) continue;
        const auto* Physical = PlanetPhysical(Star.Id);
        double Flattening = Physical ? Physical->Oblateness : 0.0;
        auto Axis = glm::dvec3(Star.SpinAxis);
        double Stretch = Flattening != 0.0 ? Flattening / ((1.0 - Flattening) * glm::dot(Axis, Axis)) : 0.0;
        double Clearance = 0.01 + 32.0 * std::numeric_limits<double>::epsilon() * Star.RadiusMeters;
        double Radius = Star.RadiusMeters + Clearance;
        auto StretchPosition = [&](glm::dvec3 Value) { return Value + Axis * (Stretch * glm::dot(Value, Axis)); };
        auto Sample = [&](const FPosition& Position, glm::dvec3& Local, glm::dvec3& Beta) {
            auto State = Observed(Star.Id, Position, 0.0, 0.0);
            if (!State.Ready) return false;
            auto Relative = State.Position.RelativeTo(Position);
            Beta = State.Velocity / 299792458.0;
            Local = StretchPosition(glm::dvec3(PlanetFarBoost(glm::dvec4(-Relative, glm::length(Relative)), Beta)));
            return true;
        };
        glm::dvec3 StartLocal, EndLocal, Beta;
        if (!Sample(Start, StartLocal, Beta) || !Sample(Result, EndLocal, Beta)) continue;
        double StartHeight = glm::length(StartLocal) - Radius;
        double EndHeight = glm::length(EndLocal) - Radius;
        if (StartHeight < 0.0 || Length == 0.0)
        {
            // 地下快照、移动地表：恢复到同一实体边界，不改变物理时钟或观者四速。
            for (int Iteration = 0; EndHeight < -1e-6 && Iteration < 32; ++Iteration)
            {
                auto Normal = glm::length(EndLocal) > 0.0 ? glm::normalize(EndLocal) : glm::dvec3(0.0, 0.0, 1.0);
                auto Rest = -EndHeight * Normal;
                Rest -= Axis * (Stretch / (1.0 + Stretch * glm::dot(Axis, Axis)) * glm::dot(Rest, Axis));
                double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Beta, Beta));
                auto Correction = Rest - Beta * (Gamma / (Gamma + 1.0) * glm::dot(Rest, Beta));
                Result = Result.Offset(Correction);
                if (!Sample(Result, EndLocal, Beta)) break;
                EndHeight = glm::length(EndLocal) - Radius;
            }
            continue;
        }
        // 在天体附近锚定求根。即使整段位移很长，最后的厘米高度也不从大距离相减恢复。
        auto State = Observed(Star.Id, Start, 0.0, 0.0);
        double Along = std::clamp(glm::dot(State.Position.RelativeTo(Start), Direction), 0.0, Limit);
        auto Anchor = Start.Offset(Along * Direction);
        State = Observed(Star.Id, Anchor, 0.0, 0.0);
        Anchor = State.Position.Offset(-glm::cross(Direction, glm::cross(State.Position.RelativeTo(Start), Direction)));
        Along = glm::dot(Anchor.RelativeTo(Start), Direction);
        glm::dvec3 Local;
        if (!Sample(Anchor, Local, Beta)) continue;
        auto LocalDirection = StretchPosition(glm::dvec3(PlanetFarBoost(glm::dvec4(Direction, 0.0), Beta)));
        double SpeedSquare = glm::dot(LocalDirection, LocalDirection);
        double Center = -glm::dot(Local, LocalDirection) / SpeedSquare;
        auto Cross = glm::cross(Local, LocalDirection);
        double ChordSquare = (Radius * Radius - glm::dot(Cross, Cross) / SpeedSquare) / SpeedSquare;
        if (ChordSquare < 0.0 && EndHeight >= 0.0) continue;
        double Low = -Along, High = std::clamp(Center, Low, Limit - Along);
        auto Height = [&](double Distance) {
            glm::dvec3 Value, Velocity;
            if (!Sample(Anchor.Offset(Distance * Direction), Value, Velocity)) return std::numeric_limits<double>::infinity();
            return glm::length(Value) - Radius;
        };
        double LowHeight = StartHeight, HighHeight = Height(High);
        if (HighHeight >= 0.0)
        {
            if (EndHeight >= 0.0) continue;
            High = Limit - Along;
            HighHeight = EndHeight;
        }
        double Trial = std::clamp(Center - std::sqrt(std::max(0.0, ChordSquare)), Low, High);
        // 切线给出首个交点；按实际观测位置校正接收事件变化，不把整段轨道当匀速。
        for (int Iteration = 0; Iteration < 128; ++Iteration)
        {
            double Value = Height(Trial);
            if (!std::isfinite(Value)) { Trial = Low; break; }
            if (std::abs(Value) <= 1e-6 || High - Low <= 1e-6) break;
            if (Value > 0.0) { Low = Trial; LowHeight = Value; }
            else { High = Trial; HighHeight = Value; }
            double Weight = -HighHeight / (LowHeight - HighHeight);
            double Next = Low * Weight + High * (1.0 - Weight);
            if (!(Next > Low && Next < High) || Iteration % 4 == 3) Next = 0.5 * (Low + High);
            Trial = Next;
        }
        auto Contact = Anchor.Offset(Trial * Direction);
        double Distance = glm::dot(Contact.RelativeTo(Start), Direction);
        if (Distance <= Limit) { Result = Contact; Limit = Distance; }
    }
    return Result;
}

double FStellarCatalog::SpatialClearance(const FPosition& Position, double DomainRadiusRs) const
{
    double Clearance = std::numeric_limits<double>::infinity();
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Position.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum);
        double Lower = glm::length(glm::max(Gap, glm::dvec3(0.0)))
            + std::min(std::max({Gap.x, Gap.y, Gap.z}), 0.0) - DomainRadiusRs * Bounds.MaximumHoleRadius;
        if (Lower >= Clearance) { I = Node.End; continue; }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        double Radius = SourceBound(Star);
        if (HasCompactSpacetime(Star.Appearance))
            Radius = std::max(Radius, DomainRadiusRs * CompactGravityRadius(Star));
        Clearance = std::min(Clearance, glm::length(Star.Position.RelativeTo(Position)) - Radius - Star.OrbitBound);
    }
    return Clearance;
}

std::vector<std::uint32_t> FStellarCatalog::CompactDomainsAt(const FPosition& Position, double FadeRadiusRs) const
{
    std::vector<std::uint32_t> Result;
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Position.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        if (!(Bounds.MaximumHoleRadius > 0.0)
            || glm::length(Gap) > FadeRadiusRs * Bounds.MaximumHoleRadius)
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (!HasCompactSpacetime(Star.Appearance)) continue;
        auto Id = JointOrbit(Star.Id) ? FindSystem(Star.Id)->Id : Star.Id;
        if (std::find(Result.begin(), Result.end(), Id) == Result.end()) Result.push_back(Id);
    }
    return Result;
}

std::uint32_t FStellarCatalog::NearestBlackHole(const FPosition& Origin, double MaximumDistance,
                                              std::uint32_t Fallback) const
{
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Offset = Origin.RelativeTo(Bounds.Origin);
        auto Separation = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        if (!(Bounds.MaximumHoleRadius > 0.0) || glm::length(Separation) > MaximumDistance)
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (!HasCompactSpacetime(Star.Appearance)) continue;
        double Distance = glm::length(EvaluateAvailable(Star.Id, ResolveObservedSystem(Star.Id).Time).Position.RelativeTo(Origin));
        if (Distance < MaximumDistance)
        {
            MaximumDistance = Distance;
            Fallback = JointOrbit(Star.Id) ? FindSystem(Star.Id)->Id : Star.Id;
        }
    }
    return Fallback;
}

std::uint32_t FStellarCatalog::Pick(const FPosition& Origin, const glm::dvec3& Direction, double MinimumAngle, double Seconds) const
{
    double Brightest = -1.0;
    double SurfaceDistance = std::numeric_limits<double>::infinity();
    std::uint32_t Surface = 0;
    double Nearest = std::numeric_limits<double>::infinity();
    std::uint32_t Selected = 0;
    const auto LocalSystem = SystemAt(Origin);
    bool SelectedLocal = false;
    double Tangent = std::tan(MinimumAngle);
    for (std::uint32_t I = 0; I < _Topology.size();)
    {
        const auto& Node = _Topology[I];
        const auto& Bounds = _Bounds[I];
        auto Center = Bounds.Origin.RelativeTo(Origin) + 0.5 * (Bounds.Minimum + Bounds.Maximum);
        double Radius = 0.5 * glm::length(Bounds.Maximum - Bounds.Minimum);
        double AlongCenter = glm::dot(Center, Direction);
        auto Perpendicular = glm::cross(Center, Direction);
        // 包围球覆盖真实星体半径；再按鼠标角宽扩张，整棵不相交子树可直接跳过。
        double WidthBound = Radius + std::max(0.0, AlongCenter + Radius) * Tangent;
        if (AlongCenter + Radius <= 0.0
            || glm::dot(Perpendicular, Perpendicular) > WidthBound * WidthBound)
        {
            I = Node.End;
            continue;
        }
        ++I;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        auto Relative = Observed(Star.Id, Origin).Position.RelativeTo(Origin);
        double Along = glm::dot(Relative, Direction);
        if (Along <= 0.0) continue;
        double Width = std::max(Star.RadiusMeters, Along * Tangent);
        double PerpendicularSquared = glm::dot(glm::cross(Relative, Direction), glm::cross(Relative, Direction));
        if (PerpendicularSquared > Width * Width) continue;
        bool SurfaceHit = PerpendicularSquared <= Star.RadiusMeters * Star.RadiusMeters;
        double Entry = Along - std::sqrt(std::max(0.0, Star.RadiusMeters * Star.RadiusMeters - PerpendicularSquared));
        if (Star.Appearance == EStellarAppearance::Disk && CatalogShapeAxis(Star).w != 0.0f)
        {
            auto Axis = glm::dvec3(Star.SpinAxis);
            double Stretch = double(Star.Oblateness) / ((1.0 - double(Star.Oblateness)) * glm::dot(Axis, Axis));
            auto Origin = -Relative / Star.RadiusMeters;
            Origin += Axis * (Stretch * glm::dot(Origin, Axis));
            auto LocalDirection = Direction + Axis * (Stretch * glm::dot(Direction, Axis));
            double SpeedSquared = glm::dot(LocalDirection, LocalDirection);
            double Center = -glm::dot(Origin, LocalDirection) / SpeedSquared;
            auto Impact = glm::cross(Origin, LocalDirection);
            double ChordSquared = (1.0 - glm::dot(Impact, Impact) / SpeedSquared) / SpeedSquared;
            SurfaceHit = ChordSquared >= 0.0;
            Entry = (Center - std::sqrt(std::max(0.0, ChordSquared))) * Star.RadiusMeters;
            if (!SurfaceHit && PerpendicularSquared > Along * Along * Tangent * Tangent) continue;
        }
        if (SurfaceHit && Entry > 0.0 && Entry < SurfaceDistance) { SurfaceDistance = Entry; Surface = Star.Id; }
        // 容差范围内先选相机所在系统，再比较接收光量；真实前景表面仍优先。
        bool Local = LocalSystem && Star.System == LocalSystem;
        double Brightness = Star.VisualIntensity / glm::dot(Relative, Relative);
        if (Local < SelectedLocal || (Local == SelectedLocal && (Brightness < Brightest || (Brightness == Brightest
            && (Along > Nearest || (Along == Nearest && Star.Id >= Selected)))))) continue;
        SelectedLocal = Local;
        Brightest = Brightness;
        Nearest = Along;
        Selected = Star.Id;
    }
    return Surface ? Surface : Selected;
}
}

#include "StellarSystems.inl"

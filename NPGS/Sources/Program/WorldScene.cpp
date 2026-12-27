#include "WorldScene.h"
#include "Engine/Shaders/Common/BinaryStage.h"
#include "BinaryMotion.h"
#include "BlackbodyRadiance.h"
#include "Engine/Core/Math/NumericConstants.h"

#include <algorithm>
#include <cmath>
#include <limits>
#include <random>
#include <stdexcept>

namespace Npgs::World
{
namespace
{
bool Finite(const glm::dvec3& Value)
{
    return std::isfinite(Value.x) && std::isfinite(Value.y) && std::isfinite(Value.z);
}

glm::dvec4 Boost(const glm::dvec4& Vector, const glm::dvec3& Beta)
{
    double BetaSquared = glm::dot(Beta, Beta);
    double Gamma = 1.0 / std::sqrt(1.0 - BetaSquared);
    // (gamma-1)/beta² = gamma²/(gamma+1)，零速度处也无需分支。
    double BoostCoefficient = Gamma * Gamma / (Gamma + 1.0);
    double Projection = glm::dot(Beta, glm::dvec3(Vector));
    glm::dvec3 Space = glm::dvec3(Vector) + (BoostCoefficient * Projection - Gamma * Vector.w) * Beta;
    return glm::dvec4(Space, Gamma * (Vector.w - Projection));
}

std::optional<double> SphereRoot(const glm::dvec3& Position, const glm::dvec3& Direction,
                                 double Radius, double Minimum)
{
    double A = glm::dot(Direction, Direction);
    double B = glm::dot(Position, Direction);
    double C = glm::dot(Position, Position) - Radius * Radius;
    double Discriminant = B * B - A * C;
    if (!(A > 0.0) || !(Discriminant >= 0.0))
    {
        return std::nullopt;
    }

    double Q = -B - std::copysign(std::sqrt(Discriminant), B);
    double First = Q / A;
    double Second = Q != 0.0 ? C / Q : First;
    if (First > Second)
    {
        std::swap(First, Second);
    }
    if (First > Minimum)
    {
        return First;
    }
    if (Second > Minimum)
    {
        return Second;
    }
    return std::nullopt;
}
}

void AppendSceneObjects(FStellarCatalog& Catalog, const std::vector<FWorldObjectDefinition>& Objects,
    const FPosition& Origin, const FInstant& Reference)
{
    std::vector<FCatalogStar> Bodies;
    for (const auto& Definition : Objects)
    {
        const auto& Object = Definition.Object;
        if (!Object.Enabled) continue;
        auto Position = Origin.Offset(Object.Motion.PositionMeters);
        if (Definition.Motion == EObjectMotion::Binary)
        {
            FCatalogSystem System;
            System.Id = Object.Id;
            System.Center = Position;
            FCatalogJointOrbit Orbit;
            const auto& Data = Object.Binary;
            Orbit.Mass = {Data.PrimaryMass, Data.SecondaryMass};
            Orbit.Spin = {Data.PrimarySpin, Data.SecondarySpin};
            Orbit.Charge = {Data.PrimaryCharge, Data.SecondaryCharge};
            Orbit.Separation = Data.Separation;
            Orbit.LengthUnitMeters = Definition.LengthUnitMeters;
            Orbit.Epoch = Reference + FDuration::FromDouble(Object.EpochSeconds);
            Orbit.Orientation = Object.WorldFromLocal;
            Orbit.Conic = Data.Conic;
            Orbit.Methods = glm::ivec3(Object.Method, Data.Methods);
            Orbit.Contents = glm::ivec3(Object.Content, Data.Contents);
            std::array<FCatalogStar, 2> Members;
            Members[0].Id = Data.Members[0];
            Members[1].Id = Data.Members[1];
            Catalog.AddBinarySystem(System, Orbit, Members);
            continue;
        }
        FCatalogStar Body;
        Body.Id = Object.Id;
        Body.ParentId = Object.Parent;
        Body.Position = Position;
        Body.MassKg = Object.Mass > 0.0
            ? (2.0 * Object.Mass * Definition.LengthUnitMeters / 2953.339382) * kSolarMass : kSolarMass;
        if (Object.Kind == EObjectKind::SingleBlackHole)
        {
            Body.Appearance = EStellarAppearance::BlackHole;
            Body.RadiusMeters = CompactGravityRadius(Body);
            double Spin = glm::length(Object.Spin);
            Body.Spin = float(Spin / Object.Mass);
            Body.SpinAxis = Spin > 0.0 ? glm::vec3(Object.Spin / Spin) : glm::vec3(0.0f, 1.0f, 0.0f);
        }
        else
        {
            if (Object.Material != EFlatMaterial::Giant)
                throw std::invalid_argument("Scene material has no catalog data adapter");
            Body.Appearance = EStellarAppearance::Giant;
            Body.RadiusMeters = Object.LengthUnitMeters;
            Body.Temperature = float(Object.Temperature);
            Body.Radiance = glm::vec3(Object.Emission);
            Body.VisualIntensity = OrbitPi * Body.RadiusMeters * Body.RadiusMeters
                * glm::dot(glm::dvec3(Body.Radiance), glm::dvec3(0.2126, 0.7152, 0.0722));
        }
        if (Object.Motion.VelocityMetersPerSecond != glm::dvec3(0.0))
            throw std::invalid_argument("Scene inertial motion requires the catalog motion adapter");
        Bodies.push_back(Body);
    }
    Catalog.AddStars(Bodies);
    for (const auto& Definition : Objects)
        if (Definition.Object.Enabled && Definition.Motion != EObjectMotion::Binary
            && Definition.Object.Kind == EObjectKind::SingleBlackHole)
            Catalog.SetCompactPolicy(Definition.Object.Id, Definition.Object.Method, Definition.Object.Content);
}

FWorldScene::FWorldScene(const FTestSceneParameters& Parameters)
    : _Parameters(Parameters)
{
    const auto& P = _Parameters;
    bool Valid = Finite(P.OriginMeters) && std::isfinite(P.EpochSeconds)
        && std::isfinite(P.HoleRadiusMeters) && P.HoleRadiusMeters > 0.0
        && std::isfinite(P.InitialSeparationRs) && std::isfinite(P.JoiningSeparationRs)
        && std::isfinite(P.FadeRadiusRs) && P.FadeRadiusRs > 0.0
        && 2.5 * P.FadeRadiusRs < 4000.0
        && P.InitialSeparationRs > 0.0
        && std::isfinite(P.JoinBegin) && std::isfinite(P.JoinEnd)
        && (std::isfinite(P.MergeEnd) || P.MergeEnd > 0.0)
        && (std::isfinite(P.SettleEnd) || P.SettleEnd > 0.0)
        && std::isfinite(P.PrimaryCharge) && std::isfinite(P.SecondaryCharge)
        && std::isfinite(P.AngularRate) && std::isfinite(P.FlybyBeta)
        && std::abs(glm::dot(P.PairOrientation, P.PairOrientation) - 1.0) < 1e-12
        && std::abs(P.FlybyBeta) < 1.0;
    if (!Valid)
    {
        throw std::invalid_argument("Invalid world test scene parameters");
    }

    // 原模型给出旋近时间；场景阶段只切换表示，不再驱动轨道收缩。
    auto Binary = Binary::SceneMotion(P);
    _Parameters.MergeEnd = Binary.SYS.tc;
    _Parameters.JoinBegin = 0.0;
    _Parameters.JoinEnd = 0.0;
    _Parameters.SettleEnd = Binary.SYS.tc + 6.0 * P.FadeRadiusRs + 200.0;
    auto Objects = DescribeLocalObjects();
    for (auto& Definition : Objects)
        if (Definition.Motion == EObjectMotion::Binary) Definition.Object.History = Binary.History();
    SetObjects(std::move(Objects));
}

void FWorldScene::SetObjects(std::vector<FWorldObjectDefinition> Objects)
{
    for (auto& Definition : Objects)
    {
        if (Definition.Motion != EObjectMotion::Binary) continue;
        auto& Object = Definition.Object;
        if (_Catalog && _Catalog->JointOrbit(Object.Id)) Object.History = _Catalog->JointHistory(Object.Id);
        else
        {
            const auto& B = Object.Binary;
            Binary::FBinaryMotion Motion(B.Separation, B.PrimaryMass, B.PrimarySpin, B.SecondarySpin,
                B.SecondaryMass, B.PrimaryCharge, B.SecondaryCharge, B.Conic);
            Object.History = Motion.History();
        }
    }
    _Objects = std::move(Objects);
    _ActiveBlackHole = NoObject;
}

void FWorldScene::SetMaterialBoundary(double RadiusRs)
{
    if (!std::isfinite(RadiusRs) || RadiusRs < 501.0)
    {
        throw std::invalid_argument("Invalid single black hole material boundary");
    }
    _Parameters.FadeRadiusRs = RadiusRs;
    _Parameters.SettleEnd = _Parameters.MergeEnd + 6.0 * RadiusRs + 200.0;
}

double FWorldScene::TimeUnitSeconds() const
{
    return _Parameters.HoleRadiusMeters / SpeedOfLight;
}

void FWorldScene::UpdateCameraDomain(const FWorldEvent& Camera)
{
    if (!_Catalog) return;
    auto Candidates = _Catalog->CompactDomainsAt(_GlobalOrigin.Offset(Camera.PositionMeters), _Parameters.FadeRadiusRs);
    FObjectId Selected = _ActiveBlackHole;
    double Nearest = std::numeric_limits<double>::infinity();
    for (auto Id : Candidates)
    {
        auto Snapshot = EvaluateObjects(DefinitionsForObject(Id), Camera.TimeSeconds, Camera.TimeSeconds);
        for (const auto& Object : Snapshot.Objects)
        {
            double Distance = glm::length(Object.Motion.PositionMeters - Camera.PositionMeters);
            double Radius = Object.QueryRadiusMeters;
            if (Object.Kind == EObjectKind::SingleBlackHole && Object.Method == 1)
                Radius = std::hypot(Radius, glm::length(Object.Spin) * Object.CoordinateUnitMeters);
            // 这里仅决定驻留；共同的 LocateWorldDomain 再作真实运动域判定。
            if (Distance <= Radius && Distance / Radius < Nearest)
            {
                Nearest = Distance / Radius;
                Selected = Id;
            }
        }
    }
    if (Selected != _ActiveBlackHole)
    {
        _ActiveBlackHole = Selected;
        _Objects.reset();
    }
}

void FWorldScene::SetCatalog(FStellarCatalog* Catalog, const FPosition& Origin, FObjectId ActiveBlackHole)
{
    _Objects.reset();
    _Catalog = Catalog;
    _GlobalOrigin = Origin;
    _ActiveBlackHole = ActiveBlackHole;
    if (const auto* Joint = Catalog->JointOrbit(ActiveBlackHole))
    {
        const auto* System = Catalog->FindSystem(ActiveBlackHole);
        _ActiveBlackHole = System->Id;
        _Parameters.HoleRadiusMeters = Joint->LengthUnitMeters;
        _Parameters.OriginMeters = System->Center.RelativeTo(Origin);
        _Parameters.EnableSurfaceTest = false;
        _Parameters.SingleOnly = false;
        return;
    }
    const auto* Hole = Catalog->Find(ActiveBlackHole);
    if (!Hole || !HasCompactSpacetime(Hole->Appearance))
        throw std::invalid_argument("Catalog active domain must have compact spacetime");
    _Parameters.HoleRadiusMeters = 2953.339382 * Hole->MassKg / kSolarMass;
    _Parameters.OriginMeters = Hole->Position.RelativeTo(Origin);
    _Parameters.FlybyMass = 0.5;
    _Parameters.FlybySpin = CompactSpacetimeSpin(*Hole);
    _Parameters.FlybyBeta = 0.0;
    _Parameters.EnableSurfaceTest = false;
    _Parameters.SingleOnly = false;
}

std::vector<FShowcaseSite> FindShowcaseSites(const FStellarCatalog& Catalog, double FadeRadiusRs, std::size_t Count)
{
    const auto& Field = Catalog.InitialBlackHole().Position;
    std::vector<const FCatalogStar*> Anchors;
    // 示例数据取初始星团的实际天体分布；另一演示星团相距二十万光年。
    for (const auto& Star : Catalog.Stars())
        if (glm::length(Star.Position.RelativeTo(Field)) < 100.0 * double(LightYearMeters))
            Anchors.push_back(&Star);
    std::mt19937 Random(0x73697465u);
    auto Uniform = [&] { return (double(Random()) + 0.5) / 4294967296.0; };
    std::vector<FShowcaseSite> Result;
    Result.reserve(Count);
    for (std::size_t Site = 0; Site < Count; ++Site)
    {
        bool Placed = false;
        for (unsigned Attempt = 0; Attempt < 64; ++Attempt)
        {
            const auto& Anchor = *Anchors[std::size_t(Uniform() * Anchors.size())];
            double Y = 2.0 * Uniform() - 1.0;
            double Phi = OrbitTau * Uniform();
            double R = std::sqrt((1.0 - Y) * (1.0 + Y));
            glm::dvec3 Direction(R * std::cos(Phi), Y, R * std::sin(Phi));
            auto Position = Anchor.Position.Offset((0.25 + 0.75 * Uniform()) * double(LightYearMeters) * Direction);
            double Clearance = Catalog.SpatialClearance(Position, FadeRadiusRs);
            // 整套数据的最大伴星距离约 0.012 ly，沿用 0.05 ly 的空间余量。
            for (const auto& Previous : Result)
                Clearance = std::min(Clearance, glm::length(Position.RelativeTo(Previous.Center)) - 0.05 * double(LightYearMeters));
            if (Clearance <= 0.05 * double(LightYearMeters)) continue;
            Result.push_back({Position, Clearance});
            Placed = true;
            break;
        }
        if (!Placed) throw std::runtime_error("No clear stellar showcase site in the initial cluster");
    }
    return Result;
}

glm::dquat ShowcaseOrientation(FObjectId Id)
{
    std::seed_seq Seed{20261026u, Id, 0x61786973u};
    std::mt19937 Random(Seed);
    auto Uniform = [&] { return (double(Random()) + 0.5) / 4294967296.0; };
    double Cosine = 2.0 * Uniform() - 1.0;
    double Azimuth = OrbitTau * Uniform(), Phase = OrbitTau * Uniform();
    // cos(theta) 均匀采样给出球面均匀法向；绕法向的初始相位也独立采样。
    return glm::angleAxis(Azimuth, glm::dvec3(0.0, 1.0, 0.0))
        * glm::angleAxis(std::acos(Cosine), glm::dvec3(1.0, 0.0, 0.0))
        * glm::angleAxis(Phase, glm::dvec3(0.0, 1.0, 0.0));
}

void FWorldScene::SetShowcase(const FPosition& Origin, bool Binary, double GiantDiameterRadians, double HoleRadiusMeters,
                              const FConicExample* Orbit)
{
    FTestSceneParameters P;
    P.HoleRadiusMeters = HoleRadiusMeters;
    if (Orbit)
    {
        P.Conic = {!Orbit->AutomaticInitialState, Orbit->Energy, Orbit->AngularMomentum};
        P.InitialSeparationRs = Orbit->Separation;
        P.PrimarySpin = P.SecondarySpin = Orbit->Spin;
        P.PrimaryMass = Orbit->PrimaryMass;
        P.SecondaryMass = Orbit->SecondaryMass;
        P.PrimaryCharge = Orbit->PrimaryCharge;
        P.SecondaryCharge = Orbit->SecondaryCharge;
        P.SingleContent = glm::ivec4(0);
    }
    P.FlybyMass = Binary ? 0.0 : 0.5;
    P.FlybyBeta = 0.0;
    P.FlybyPosition = glm::dvec3(0.0);
    P.SingleOnly = !Binary;
    P.EnableSurfaceTest = GiantDiameterRadians > 0.0;
    P.SingleSurface = true;
    P.CloudRadius = P.CloudOpticalDepth = P.CloudBrightness = 0.0;
    P.SurfaceBeta[0] = 0.0;
    P.SurfaceRadius[0] = 700.0 * 6.957e8 / P.HoleRadiusMeters;
    P.SurfaceTemperature[0] = 3500.0;
    // 与默认 40 Rs 绕转镜头一致；视直径按真实表面半径而非材质包围半径标定。
    glm::dvec3 Camera = 40.0 * glm::normalize(glm::dvec3(0.0, 0.3, 1.0));
    glm::dvec3 Direction = glm::normalize(glm::dvec3(0.35, -0.3, -1.0));
    if (P.EnableSurfaceTest)
    {
        double Distance = P.SurfaceRadius[0] / std::sin(0.5 * GiantDiameterRadians);
        P.SurfacePosition[0] = Camera + Distance * Direction;
    }
    auto* Catalog = _Catalog;
    *this = FWorldScene(P);
    _Catalog = Catalog;
    _GlobalOrigin = Origin;
    if (Orbit)
    {
        auto Objects = DescribeObjects();
        for (auto& Definition : Objects)
        {
            if (Definition.Motion != EObjectMotion::Binary) continue;
            auto& Data = Definition.Object.Binary;
            Data.PrimarySpin = P.PrimaryMass * Orbit->Spin
                * glm::dvec3(Orbit->PrimaryAxis[0], Orbit->PrimaryAxis[1], Orbit->PrimaryAxis[2]);
            Data.SecondarySpin = P.SecondaryMass * Orbit->Spin
                * glm::dvec3(Orbit->SecondaryAxis[0], Orbit->SecondaryAxis[1], Orbit->SecondaryAxis[2]);
            Binary::FBinaryMotion Motion(Data.Separation, Data.PrimaryMass, Data.PrimarySpin, Data.SecondarySpin,
                Data.SecondaryMass, Data.PrimaryCharge, Data.SecondaryCharge, Data.Conic);
            Definition.Object.History = Motion.History();
            _Parameters.MergeEnd = Motion.SYS.tc;
            _Parameters.SettleEnd = Motion.SYS.tc + 6.0 * P.FadeRadiusRs + 200.0;
        }
        _Objects = std::move(Objects);
    }
}

void FWorldScene::SetSinglePolicy(FObjectId Id, int Method, int Content)
{
    if (_Catalog && (_Catalog->JointOrbit(Id) || _Catalog->Find(Id)))
    {
        _Catalog->SetCompactPolicy(Id, Method, Content);
        return;
    }
    auto Objects = DefinitionsForObject(Id);
    for (auto& Definition : Objects)
    {
        auto& Object = Definition.Object;
        if (Object.Id == Id) { Object.Method = Method; Object.Content = Content; }
        for (int Member = 0; Definition.Motion == EObjectMotion::Binary && Member < 2; ++Member)
            if (Object.Binary.Members[Member] == Id)
            {
                Object.Binary.Methods[Member] = Method;
                Object.Binary.Contents[Member] = Content;
            }
    }
    if (_Catalog && _Catalog->JointOrbit(Id)) StoreJointDefinition(Objects.front());
    else _Objects = std::move(Objects);
}

void FWorldScene::SetSurfaceTestEnabled(bool Enabled)
{
    // 测试预设只登记/启停数据，活动条件由公共对象执行层处理。
    _Parameters.EnableSurfaceTest = Enabled;
    if (!_Objects) return;
    auto Objects = std::move(*_Objects);
    _Objects.reset();
    auto Preset = DescribeLocalObjects();
    for (auto Id : {StaticSurfaceId, MovingSurfaceId})
    {
        auto Existing = std::find_if(Objects.begin(), Objects.end(), [&](const auto& D) { return D.Object.Id == Id; });
        if (Existing != Objects.end()) Existing->Object.Enabled = Enabled;
        else if (Enabled)
        {
            auto Source = std::find_if(Preset.begin(), Preset.end(), [&](const auto& D) { return D.Object.Id == Id; });
            if (Source != Preset.end()) Objects.push_back(*Source);
        }
    }
    _Objects = std::move(Objects);
}

namespace
{
    glm::dvec2 AxisAngles(const glm::dvec3& Vector)
    {
        double Length = glm::length(Vector);
        auto N = Length > 0.0 ? Vector / Length : glm::dvec3(0.0, 1.0, 0.0);
        return {glm::degrees(std::acos(std::clamp(N.y, -1.0, 1.0))),
                glm::degrees(std::atan2(N.z, N.x))};
    }

    glm::dvec3 DirectionFromAngles(const glm::dvec2& Angles)
    {
        auto A = glm::radians(Angles);
        return {std::sin(A.x) * std::cos(A.y), std::cos(A.x), std::sin(A.x) * std::sin(A.y)};
    }

    glm::dquat AlignOrbitNormal(const glm::dvec3& N)
    {
        if (N.y < -1.0 + 1e-14) return glm::dquat(0.0, 1.0, 0.0, 0.0);
        return glm::normalize(glm::dquat(1.0 + N.y, N.z, 0.0, -N.x));
    }

    glm::dvec3 OrbitAngles(const glm::dquat& Q)
    {
        auto Normal = Q * glm::dvec3(0.0, 1.0, 0.0);
        auto A = AxisAngles(Normal);
        auto Phase = glm::conjugate(AlignOrbitNormal(Normal)) * Q;
        return {A.x, A.y, glm::degrees(2.0 * std::atan2(Phase.y, Phase.w))};
    }
}

std::vector<FEditableParameter> FWorldScene::EditableParameters(FObjectId Id) const
{
    std::vector<FEditableParameter> Result;
    for (const auto& Definition : DefinitionsForObject(Id))
    {
        // 目录适配器只提供局部引力读出；物理参数由目录的唯一可编辑描述提供。
        if (Definition.Motion == EObjectMotion::Catalog) continue;
        const auto& Object = Definition.Object;
        int Member = -1;
        for (int Index = 0; Definition.Motion == EObjectMotion::Binary && Index < 2; ++Index)
            if (Object.Binary.Members[Index] == Id) Member = Index;
        if (Object.Id != Id && Member < 0) continue;
        double MassUnit = 2.0 * Definition.LengthUnitMeters / 2953.339382;
        auto Mass = [&](const char* Key, const char* Label, double Value) {
            Result.push_back({Key, Label, Value * MassUnit, 0.1 * MassUnit, 0.8 * MassUnit});
        };
        auto SpinValue = [&](const glm::dvec3& Spin, double Mass) {
            auto Axis = Definition.Motion == EObjectMotion::Binary ? glm::dvec3(0.0, 1.0, 0.0)
                : Object.WorldFromLocal * glm::dvec3(0.0, 1.0, 0.0);
            return std::copysign(glm::length(Spin), glm::dot(Spin, Axis)) / Mass;
        };
        if (Definition.Motion == EObjectMotion::Binary)
        {
            const auto& B = Object.Binary;
            auto SpinAngles = [&](const char* TiltKey, const char* AzimuthKey, const glm::dvec3& Spin) {
                auto A = AxisAngles(Spin);
                Result.push_back({TiltKey, "\u81ea\u65cb\u6781\u89d2 (deg)", A.x, 0.0, 180.0});
                Result.push_back({AzimuthKey, "\u81ea\u65cb\u65b9\u4f4d\u89d2 (deg)", A.y, -180.0, 180.0});
            };
            if (Member >= 0)
            {
                double M = Member == 0 ? B.PrimaryMass : B.SecondaryMass;
                SpinAngles("spinTilt", "spinAzimuth", Member == 0 ? B.PrimarySpin : B.SecondarySpin);
                Mass("mass", "初始质量（太阳质量）", M);
                Result.push_back({"spin", "初始自旋 a*", SpinValue(Member == 0 ? B.PrimarySpin : B.SecondarySpin, M), -1.5, 1.5});
                Result.push_back({"charge", "初始电荷 Q/M", Member == 0 ? B.PrimaryCharge : B.SecondaryCharge, -1.0, 1.0});
            }
            else
            {
                SpinAngles("primarySpinTilt", "primarySpinAzimuth", B.PrimarySpin);
                SpinAngles("secondarySpinTilt", "secondarySpinAzimuth", B.SecondarySpin);
                auto A = OrbitAngles(Object.WorldFromLocal);
                Result.push_back({"orbitTilt", "\u8f68\u9053\u6cd5\u5411\u6781\u89d2 (deg)", A.x, 0.0, 180.0});
                Result.push_back({"orbitNode", "\u8f68\u9053\u6cd5\u5411\u65b9\u4f4d\u89d2 (deg)", A.y, -180.0, 180.0});
                Result.push_back({"orbitPhase", "\u521d\u59cb\u8fd1\u5fc3\u65b9\u5411 (deg)", A.z, -360.0, 360.0});
                Mass("primaryMass", "主洞初始质量（太阳质量）", B.PrimaryMass);
                Mass("secondaryMass", "伴洞初始质量（太阳质量）", B.SecondaryMass);
                Result.push_back({"primarySpin", "主洞初始自旋 a*", SpinValue(B.PrimarySpin, B.PrimaryMass), -1.5, 1.5});
                Result.push_back({"secondarySpin", "伴洞初始自旋 a*", SpinValue(B.SecondarySpin, B.SecondaryMass), -1.5, 1.5});
                Result.push_back({"primaryCharge", "主洞初始电荷 Q/M", B.PrimaryCharge, -1.0, 1.0});
                Result.push_back({"secondaryCharge", "伴洞初始电荷 Q/M", B.SecondaryCharge, -1.0, 1.0});
                Result.push_back({"conic", "轨道初态", B.Conic.Enabled ? 1.0 : 0.0, 0.0, 1.0, false, true,
                    {"自动圆轨道初态", "指定能量与角动量"}});
                if (B.Conic.Enabled)
                {
                    Result.push_back({"orbitEnergy", "轨道能量 / 约化质量", B.Conic.Energy, -0.1, 1.0});
                    Result.push_back({"orbitAngular", "角动量 / (mu M)", B.Conic.AngularMomentum, -30.0, 30.0});
                }
                Result.push_back({"separation", "初始间距（对象长度单位）", B.Separation, 4.0, 4000.0, true, false});
            }
        }
        else if (Object.Kind == EObjectKind::SingleBlackHole)
        {
            Mass("mass", "质量（太阳质量）", Object.Mass);
            Result.push_back({"spin", "无量纲自旋 a*", SpinValue(Object.Spin, Object.Mass), -1.5, 1.5});
            Result.push_back({"speed", "X 方向速度（c）", Object.Motion.VelocityMetersPerSecond.x / SpeedOfLight, -0.99, 0.99});
        }
        else
        {
            double Radius = Object.LengthUnitMeters;
            Result.push_back({"radius", "半径（m）", Radius, Definition.LengthUnitMeters, std::max(2.0 * Radius, 1500.0 * Definition.LengthUnitMeters)});
            if (Object.Material == EFlatMaterial::Nebula)
            {
                Result.push_back({"opacity", "径向光学厚度", Object.ExtinctionPerMeter * Radius, 0.0, 10.0});
                Result.push_back({"brightness", "发光亮度", Object.Emission.x, 0.0, 10.0});
            }
            else
            {
                auto Blackbody = Radiometry::BlackbodyRadiance(Object.Temperature);
                Result.push_back({"speed", "X 方向速度（c）", Object.Motion.VelocityMetersPerSecond.x / SpeedOfLight, -0.99, 0.99});
                Result.push_back({"brightness", "发光倍率", Blackbody.y > 0.0 ? Object.Emission.y / Blackbody.y : 1.0, 0.0, 10.0});
                Result.push_back({"temperature", "温度（K）", Object.Temperature, 700.0, 15000.0});
                Result.push_back({"density", "密度效果参数", Object.Density, 1e-5, 1e-3});
            }
        }
        break;
    }
    return Result;
}

bool FWorldScene::SetParameter(FObjectId Id, const std::string& Key, double Value)
{
    if (!std::isfinite(Value)) return false;
    auto Entries = EditableParameters(Id);
    auto Entry = std::find_if(Entries.begin(), Entries.end(), [&](const auto& E) { return E.Key == Key; });
    if (Entry == Entries.end()) return false;
    if (Entry->ClampInput) Value = std::clamp(Value, Entry->Minimum, Entry->Maximum);
    auto Objects = DefinitionsForObject(Id);
    for (auto& Definition : Objects)
    {
        auto& Object = Definition.Object;
        int Member = -1;
        for (int Index = 0; Definition.Motion == EObjectMotion::Binary && Index < 2; ++Index)
            if (Object.Binary.Members[Index] == Id) Member = Index;
        if (Object.Id != Id && Member < 0) continue;
        if (Definition.Motion == EObjectMotion::Binary || Object.Kind == EObjectKind::SingleBlackHole)
        {
            bool Pair = Definition.Motion == EObjectMotion::Binary;
            bool First = Member == 0 || Key.starts_with("primary");
            auto& Mass = Pair ? (First ? Object.Binary.PrimaryMass : Object.Binary.SecondaryMass) : Object.Mass;
            auto& Spin = Pair ? (First ? Object.Binary.PrimarySpin : Object.Binary.SecondarySpin) : Object.Spin;
            if (Key == "mass" || Key.ends_with("Mass"))
            {
                double NewMass = Value * 2953.339382 / (2.0 * Definition.LengthUnitMeters);
                Spin *= NewMass / Mass;
                Mass = NewMass;
            }
            else if (Key == "spin" || Key.ends_with("Spin"))
            {
                double Length = glm::length(Spin);
                auto ReferenceAxis = Pair ? glm::dvec3(0.0, 1.0, 0.0)
                    : Object.WorldFromLocal * glm::dvec3(0.0, 1.0, 0.0);
                auto Axis = Length > 0.0 ? Spin / std::copysign(Length, glm::dot(Spin, ReferenceAxis)) : ReferenceAxis;
                Spin = Axis * (Value * Mass);
            }
            else if (Key == "spinTilt" || Key.ends_with("SpinTilt") ||
                     Key == "spinAzimuth" || Key.ends_with("SpinAzimuth"))
            {
                auto A = AxisAngles(Spin);
                A[Key.ends_with("Tilt") ? 0 : 1] = Value;
                Spin = DirectionFromAngles(A) * glm::length(Spin);
            }
            else if (Key == "orbitTilt" || Key == "orbitNode" || Key == "orbitPhase")
            {
                auto A = OrbitAngles(Object.WorldFromLocal);
                A[Key == "orbitTilt" ? 0 : Key == "orbitNode" ? 1 : 2] = Value;
                auto Normal = DirectionFromAngles(glm::dvec2(A));
                Object.WorldFromLocal = AlignOrbitNormal(Normal) *
                    glm::angleAxis(glm::radians(A.z), glm::dvec3(0.0, 1.0, 0.0));
            }
            else if (Key == "charge" || Key.ends_with("Charge"))
                (First ? Object.Binary.PrimaryCharge : Object.Binary.SecondaryCharge) = Value;
            else if (Key == "conic") Object.Binary.Conic.Enabled = Value >= 0.5;
            else if (Key == "orbitEnergy") Object.Binary.Conic.Energy = Value;
            else if (Key == "orbitAngular") Object.Binary.Conic.AngularMomentum = Value;
            else if (Key == "separation")
            {
                if (!(Value > 0.0)) return false;
                Object.Binary.Separation = Value;
            }
            else if (Key == "speed") Object.Motion.VelocityMetersPerSecond.x = Value * SpeedOfLight;
        }
        else if (Key == "radius")
        {
            Object.ExtinctionPerMeter *= Object.LengthUnitMeters / Value;
            Object.LengthUnitMeters = Value;
            Object.QueryRadiusMeters = Value * (Object.Material == EFlatMaterial::Giant ? 1.135 : 1.0);
        }
        else if (Key == "speed") Object.Motion.VelocityMetersPerSecond.x = Value * SpeedOfLight;
        else if (Key == "opacity") Object.ExtinctionPerMeter = Value / Object.LengthUnitMeters;
        else if (Key == "density") Object.Density = Value;
        else if (Key == "brightness") Object.Emission = Object.Material == EFlatMaterial::Nebula
            ? glm::dvec3(Value, 0.0, 0.0) : Value * Radiometry::BlackbodyRadiance(Object.Temperature);
        else if (Key == "temperature")
        {
            auto Old = Radiometry::BlackbodyRadiance(Object.Temperature);
            double Brightness = Old.y > 0.0 ? Object.Emission.y / Old.y : 1.0;
            Object.Temperature = Value;
            Object.Emission = Brightness * Radiometry::BlackbodyRadiance(Value);
        }
        if (Definition.Motion == EObjectMotion::Binary)
        {
            const auto& B = Object.Binary;
            try
            {
                Binary::FBinaryMotion Candidate(B.Separation, B.PrimaryMass, B.PrimarySpin, B.SecondarySpin,
                    B.SecondaryMass, B.PrimaryCharge, B.SecondaryCharge, B.Conic);
                Object.History = Candidate.History();
            }
            catch (const std::invalid_argument&) { return false; }
        }
        if (_Catalog && _Catalog->JointOrbit(Id)) return StoreJointDefinition(Definition);
        _Objects = std::move(Objects);
        return true;
    }
    return false;
}

bool FWorldScene::SetObjectEpoch(FObjectId Id, double EpochSeconds)
{
    if (!std::isfinite(EpochSeconds)) return false;
    if (_Catalog && _Catalog->JointOrbit(Id))
        return _Catalog->SetObjectEpoch(Id, _TimeReference + FDuration::FromDouble(EpochSeconds));
    auto Objects = DescribeLocalObjects();
    for (auto& Definition : Objects)
    {
        if (Definition.Object.Id != Id) continue;
        Definition.Object.EpochSeconds = EpochSeconds;
        _Objects = std::move(Objects);
        return true;
    }
    return false;
}

bool FWorldScene::StoreJointDefinition(const FWorldObjectDefinition& Definition)
{
    if (!_Catalog) return false;
    const auto* Previous = _Catalog->JointOrbit(Definition.Object.Id);
    if (!Previous) return false;
    auto Orbit = *Previous;
    const auto& Object = Definition.Object;
    const auto& Data = Object.Binary;
    Orbit.Mass = {Data.PrimaryMass, Data.SecondaryMass};
    Orbit.Spin = {Data.PrimarySpin, Data.SecondarySpin};
    Orbit.Charge = {Data.PrimaryCharge, Data.SecondaryCharge};
    Orbit.Separation = Data.Separation;
    Orbit.Conic = Data.Conic;
    Orbit.Orientation = Object.WorldFromLocal;
    Orbit.Methods = glm::ivec3(Object.Method, Data.Methods);
    Orbit.Contents = glm::ivec3(Object.Content, Data.Contents);
    return _Catalog->UpdateJointOrbit(Object.Id, Orbit);
}

std::vector<FWorldObjectDefinition> FWorldScene::DefinitionsForObject(FObjectId Id) const
{
    if (const auto* Orbit = _Catalog ? _Catalog->JointOrbit(Id) : nullptr)
    {
        const auto& System = *_Catalog->FindSystem(Id);
        FWorldObjectDefinition Definition;
        Definition.Motion = EObjectMotion::Binary;
        Definition.LengthUnitMeters = Orbit->LengthUnitMeters;
        auto& Object = Definition.Object;
        Object.Id = System.Id;
        Object.Name = "双黑洞系统 " + std::to_string(System.Id);
        Object.Kind = EObjectKind::BinaryBlackHole;
        Object.Motion.PositionMeters = System.Center.RelativeTo(_GlobalOrigin);
        Object.EpochSeconds = (Orbit->Epoch - _TimeReference).ToDouble();
        Object.WorldFromLocal = Orbit->Orientation;
        Object.Method = Orbit->Methods[0];
        Object.Content = Orbit->Contents[0];
        Object.Binary = {Orbit->Mass[0], Orbit->Mass[1], Orbit->Spin[0], Orbit->Spin[1],
            Orbit->Charge[0], Orbit->Charge[1], Orbit->Separation, System.Members,
            glm::ivec2(Orbit->Methods[1], Orbit->Methods[2]), glm::ivec2(Orbit->Contents[1], Orbit->Contents[2]), Orbit->Conic};
        return {Definition};
    }
    if (const auto* Star = _Catalog ? _Catalog->Find(Id) : nullptr;
        Star && HasCompactSpacetime(Star->Appearance))
    {
        FWorldObjectDefinition Definition;
        Definition.Motion = EObjectMotion::Catalog;
        Definition.LengthUnitMeters = CompactGravityRadius(*Star);
        auto& Object = Definition.Object;
        Object.Id = Object.MotionSource = Star->Id;
        Object.Name = "黑洞";
        Object.Kind = EObjectKind::SingleBlackHole;
        Object.Mass = 0.5;
        Object.Spin = (0.5 * CompactSpacetimeSpin(*Star)) * glm::dvec3(Star->SpinAxis);
        if (Star->Id == _CompactCharges.Id)
        {
            Object.Charge = Object.Mass * _CompactCharges.Electric;
            Object.MagneticCharge = Object.Mass * _CompactCharges.Magnetic;
            Object.ImaginaryCharges = _CompactCharges.Imaginary;
        }
        auto Policy = _Catalog->CompactPolicy(Star->Id);
        Object.Method = Policy.x;
        Object.Content = Policy.y;
        return {Definition};
    }
    if (_Catalog) return {};
    return DescribeLocalObjects();
}

std::vector<FWorldObjectDefinition> FWorldScene::DescribeObjects() const
{
    return DescribeLocalObjects();
}

std::vector<FWorldObjectDefinition> FWorldScene::DescribeLocalObjects() const
{
    if (_Catalog && _ActiveBlackHole != NoObject) return DefinitionsForObject(_ActiveBlackHole);
    if (_Objects) return *_Objects;
    const auto& P = _Parameters;
    std::vector<FWorldObjectDefinition> Objects;
    auto Add = [&](FObjectId Id, const char* Name, EObjectKind Kind) -> FWorldObjectDefinition& {
        auto& Definition = Objects.emplace_back();
        Definition.LengthUnitMeters = P.HoleRadiusMeters;
        auto& Object = Definition.Object;
        Object.Id = Id;
        Object.Name = Name;
        Object.Kind = Kind;
        Object.EpochSeconds = P.EpochSeconds;
        Object.Motion.PositionMeters = P.OriginMeters;
        return Definition;
    };
    // 旧场景参数仅是数据适配器；这里不执行运动、传播或选取。
    auto& Single = Add(FlybyId, P.SingleOnly ? "单黑洞" : "掠过黑洞", EObjectKind::SingleBlackHole).Object;
    Single.Motion.PositionMeters += P.HoleRadiusMeters * P.FlybyPosition;
    Single.Motion.VelocityMetersPerSecond = glm::dvec3(P.FlybyBeta * SpeedOfLight, 0.0, 0.0);
    Single.Mass = P.FlybyMass;
    Single.Spin = glm::dvec3(0.0, P.FlybyMass * P.FlybySpin, 0.0);
    Single.Method = P.SingleMethods[0];
    Single.Content = P.SingleContent[0];
    if (!P.SingleOnly)
    {
        auto& Definition = Add(PairId, "双黑洞系统", EObjectKind::BinaryBlackHole);
        Definition.Motion = EObjectMotion::Binary;
        auto& Pair = Definition.Object;
        Pair.WorldFromLocal = P.PairOrientation;
        Pair.Binary = {P.PrimaryMass, P.SecondaryMass,
            glm::dvec3(0.0, P.PrimaryMass * P.PrimarySpin, 0.0),
            glm::dvec3(0.0, P.SecondaryMass * P.SecondarySpin, 0.0),
            P.PrimaryCharge, P.SecondaryCharge, P.InitialSeparationRs, {PrimaryId, SecondaryId}};
        Pair.Method = P.SingleMethods[3];
        Pair.Content = P.SingleContent[3];
        Pair.Binary.Conic = P.Conic;
        Pair.Binary.Methods = glm::ivec2(P.SingleMethods[1], P.SingleMethods[2]);
        Pair.Binary.Contents = glm::ivec2(P.SingleContent[1], P.SingleContent[2]);
    }
    if (P.EnableSurfaceTest)
    {
        for (int Index = 0; Index < (P.SingleSurface ? 1 : 2); ++Index)
        {
            auto& Surface = Add(Index == 0 ? StaticSurfaceId : MovingSurfaceId,
                Index == 0 ? "静止巨星" : "运动巨星", EObjectKind::OpaqueSphere).Object;
            Surface.Motion.PositionMeters += P.HoleRadiusMeters * P.SurfacePosition[Index];
            Surface.Motion.VelocityMetersPerSecond = glm::dvec3(P.SurfaceBeta[Index] * SpeedOfLight, 0.0, 0.0);
            Surface.LengthUnitMeters = P.SurfaceRadius[Index] * P.HoleRadiusMeters;
            Surface.Material = P.SurfaceTemperature[Index] > 0.0 ? EFlatMaterial::Giant : EFlatMaterial::Opaque;
            Surface.QueryRadiusMeters = Surface.LengthUnitMeters * (Surface.Material == EFlatMaterial::Giant ? 1.135 : 1.0);
            Surface.Temperature = P.SurfaceTemperature[Index];
            Surface.Density = P.SurfaceDensity[Index];
            Surface.Emission = P.SurfaceBrightness[Index] * Radiometry::BlackbodyRadiance(Surface.Temperature);
        }
    }
    if (!P.SingleOnly && P.CloudRadius > 0.0)
    {
        auto& Cloud = Add(CloudId, "行星状星云", EObjectKind::RedCloud).Object;
        Cloud.Material = EFlatMaterial::Nebula;
        Cloud.Motion.PositionMeters += glm::dvec3(0.0, 0.0, -3500.0) * P.HoleRadiusMeters;
        Cloud.LengthUnitMeters = Cloud.QueryRadiusMeters = P.CloudRadius * P.HoleRadiusMeters;
        Cloud.Emission = glm::dvec3(P.CloudBrightness, 0.0, 0.0);
        Cloud.ExtinctionPerMeter = P.CloudOpticalDepth / Cloud.QueryRadiusMeters;
    }
    return Objects;
}

FSceneSnapshot FWorldScene::Evaluate(double FrameTimeSeconds, double EventTimeSeconds) const
{
    return EvaluateObjects(DescribeObjects(), FrameTimeSeconds, EventTimeSeconds);
}

FSceneSnapshot FWorldScene::EvaluateObjects(const std::vector<FWorldObjectDefinition>& Objects,
    double FrameTimeSeconds, double EventTimeSeconds) const
{
    if (!std::isfinite(FrameTimeSeconds) || !std::isfinite(EventTimeSeconds))
        throw std::invalid_argument("Scene event time must be finite");
    FSceneSnapshot Result;
    Result.FrameTimeSeconds = FrameTimeSeconds;
    Result.EventTimeSeconds = EventTimeSeconds;
    Result.PairStage = EPairStage::Remnant;
    auto Register = [&](FWorldObject Object, bool Render, bool System = false) {
        FSelectionNode Node;
        Node.Id = Object.Id;
        Node.Parent = Object.Parent;
        Node.Name = Object.Name;
        Node.Kind = Object.Kind;
        Node.Motion = Object.Motion;
        Node.IsSystem = System;
        Node.RadiusMeters = Object.Kind == EObjectKind::SingleBlackHole ? Object.LengthUnitMeters : Object.QueryRadiusMeters;
        Node.PickRadiusMeters = Object.Kind == EObjectKind::SingleBlackHole ? 4.0 * Node.RadiusMeters : Node.RadiusMeters;
        Node.Selectable = Node.RadiusMeters > 0.0;
        Result.Nodes.push_back(Node);
        if (Render) Result.Objects.push_back(std::move(Object));
    };
    for (const auto& Definition : Objects)
    {
        auto Object = Definition.Object;
        if (!Object.Enabled) continue;
        double Unit = Definition.LengthUnitMeters;
        Object.CoordinateUnitMeters = Unit;
        double TimeUnit = Unit / SpeedOfLight;
        double Time = (EventTimeSeconds - Object.EpochSeconds) / TimeUnit;
        if (Definition.Motion == EObjectMotion::Catalog)
        {
            auto Binding = _Catalog->ResolveObservedSystem(Object.MotionSource);
            auto State = _Catalog->EvaluateAvailable(Object.MotionSource, Binding.Time
                + FDuration::FromDouble(EventTimeSeconds - FrameTimeSeconds));
            Object.Motion = {State.Position.RelativeTo(_GlobalOrigin), State.Velocity};
            Object.ObservationReady = Binding.Ready && State.Ready;
            Result.Ready = Result.Ready && Object.ObservationReady;
        }
        else if (Definition.Motion == EObjectMotion::Inertial)
            Object.Motion.PositionMeters += (EventTimeSeconds - Object.EpochSeconds) * Object.Motion.VelocityMetersPerSecond;
        if (Definition.Motion != EObjectMotion::Binary)
        {
            if (Object.Kind == EObjectKind::SingleBlackHole)
            {
                Object.LengthUnitMeters = 2.0 * Object.Mass * Unit;
                Object.FadeRadiusMeters = Object.QueryRadiusMeters = _Parameters.FadeRadiusRs * Object.LengthUnitMeters;
            }
            Register(Object, Object.QueryRadiusMeters > 0.0);
            continue;
        }
        const auto& Data = Object.Binary;
        Binary::FBinaryMotion Binary(Data.Separation, Data.PrimaryMass, Data.PrimarySpin, Data.SecondarySpin,
            Data.SecondaryMass, Data.PrimaryCharge, Data.SecondaryCharge, Data.Conic,
            _Catalog ? _Catalog->JointHistory(Object.Id) : Object.History);
        Object.History = Binary.History();
        double FrameTime = (FrameTimeSeconds - Object.EpochSeconds) / TimeUnit;
        if (_Catalog)
        {
            const auto* Orbit = _Catalog->JointOrbit(Object.Id);
            auto Binding = _Catalog->ResolveObservedSystem(Object.Id);
            Object.ObservationReady = Binding.Ready;
            FrameTime = (Binding.Time - Orbit->Epoch).ToDouble() / TimeUnit;
            Time = FrameTime + (EventTimeSeconds - FrameTimeSeconds) / TimeUnit;
        }
        Object.ObservationTimeSeconds = FrameTime * TimeUnit;
        bool FrameReady, EventReady;
        double AvailableFrame = Binary.ConicTrajectory->AvailableTime(FrameTime / Binary.SYS.m, FrameReady) * Binary.SYS.m;
        double AvailableEvent = Binary.ConicTrajectory->AvailableTime(Time / Binary.SYS.m, EventReady) * Binary.SYS.m;
        FrameReady = FrameReady && Object.ObservationReady;
        auto Frame = Binary.ComputeKinematics(AvailableFrame, 0.0);
        auto FrameCenter = Binary.ConicPointCenter;
        Object.ObservationOffsetMeters = Unit * (Object.WorldFromLocal * FrameCenter);
        Object.ObservationReady = FrameReady;
        double MemberWeight = BinaryObservationMemberWeight(glm::length(Frame.X1_up - Frame.X2_up),
            Data.PrimaryMass + Data.SecondaryMass, _Parameters.FadeRadiusRs);
        auto Motion = Binary.ComputeKinematics(AvailableEvent, 0.0);
        Result.Ready = Result.Ready && FrameReady && EventReady;
        double Fade = _Parameters.FadeRadiusRs;
        Result.PairStage = EPairStage(BinaryRepresentation(FrameTime - Binary.SYS.tc,
            glm::length(Frame.X1_up - Frame.X2_up), Data.PrimaryMass + Data.SecondaryMass, Fade));
        bool Remnant = Result.PairStage == EPairStage::Remnant;
        bool Separate = Result.PairStage == EPairStage::Separate;
        Object.SystemCenterMeters = Object.Motion.PositionMeters;
        // 轨道原点保持固定；对象与交互节点始终跟随同一物理质心。
        Object.Motion.PositionMeters += Unit * (Object.WorldFromLocal * Binary.ConicPointCenter);
        Object.Motion.VelocityMetersPerSecond = SpeedOfLight * (Object.WorldFromLocal * Binary.ConicPointVelocity);
        Object.Mass = Binary.SYS.M_fin;
        Object.Charge = Binary.SYS.Q_fin_star * Object.Mass;
        Object.Spin = Object.WorldFromLocal * (Binary.SYS.a_fin_up * Object.Mass);
        Object.LengthUnitMeters = 2.0 * Object.Mass * Unit;
        Object.QueryRadiusMeters = Object.FadeRadiusMeters = Fade * Object.LengthUnitMeters;
        if (Remnant)
        {
            Object.Kind = EObjectKind::SingleBlackHole;
            Object.RemnantWeight = 1.0;
            Register(Object, true);
            continue;
        }
        Object.BinaryWeight = 1.0;
        Object.QueryRadiusMeters = 1.5 * Unit * std::max(
            glm::length(Motion.X1_up - Binary.ConicPointCenter) + 2.0 * Fade * Motion.M1 * (1.0 + Motion.alpha),
            glm::length(Motion.X2_up - Binary.ConicPointCenter) + 2.0 * Fade * Motion.M2 * (1.0 + Motion.alpha));
        Register(Object, !Separate, true);
        Result.Nodes.back().RadiusMeters = Result.Nodes.back().PickRadiusMeters = Unit *
            (std::max(glm::length(Motion.X1_up - Binary.ConicPointCenter),
                glm::length(Motion.X2_up - Binary.ConicPointCenter)) + 2.0 * std::max(Data.PrimaryMass, Data.SecondaryMass));
        for (int Member = 0; Member < 2; ++Member)
        {
            auto Child = Object;
            Child.Id = Data.Members[Member];
            Child.Parent = Object.Id;
            Child.Name = Object.Name + (Member == 0 ? " 主洞" : " 伴洞");
            Child.Kind = EObjectKind::SingleBlackHole;
            Child.BinaryMember = true;
            Child.Member = Member + 1;
            Child.ObservationOffsetMeters += Unit * (Object.WorldFromLocal
                * (MemberWeight * ((Member == 0 ? Frame.X1_up : Frame.X2_up) - FrameCenter)));
            Child.Method = Data.Methods[Member];
            Child.Content = Data.Contents[Member];
            Child.Mass = Member == 0 ? Data.PrimaryMass : Data.SecondaryMass;
            Child.Spin = Object.WorldFromLocal * (Member == 0 ? Data.PrimarySpin : Data.SecondarySpin);
            Child.Charge = Child.Mass * (Member == 0 ? Data.PrimaryCharge : Data.SecondaryCharge);
            Child.Motion.PositionMeters = Object.SystemCenterMeters
                + Unit * (Object.WorldFromLocal * (Member == 0 ? Motion.X1_up : Motion.X2_up));
            Child.Motion.VelocityMetersPerSecond = SpeedOfLight * (Object.WorldFromLocal * (Member == 0 ? Motion.V1_up : Motion.V2_up));
            Child.LengthUnitMeters = 2.0 * Child.Mass * Unit;
            Child.QueryRadiusMeters = Child.FadeRadiusMeters = Fade * Child.LengthUnitMeters;
            Register(Child, Separate);
            Result.Nodes.back().PickRadiusMeters = std::min(4.0 * Child.LengthUnitMeters,
                0.45 * Unit * glm::length(Motion.X1_up - Motion.X2_up));
            if (Member == 0) Result.Primary = Child.Motion;
            else Result.Secondary = Child.Motion;
        }
    }
    return Result;
}

FOrbitSurface FWorldScene::OrbitSurface(FObjectId Id, FInstant SurfaceTime) const
{
    if (_Catalog)
    {
        if (const auto* Star = _Catalog->Find(Id))
        {
            if (Star->Appearance == EStellarAppearance::Disk)
                return {Star->RadiusMeters, 1.0 - Star->Oblateness, glm::dvec3(Star->SpinAxis)};
            if (Star->Appearance == EStellarAppearance::Planet && PlanetHasHardSurface(Star->EvolutionPhase))
            {
                const auto* Physical = _Catalog->PlanetPhysical(Id);
                FOrbitSurface Surface{Star->RadiusMeters, Physical ? 1.0 - Physical->Oblateness : 1.0,
                    glm::normalize(glm::dvec3(Star->SpinAxis))};
                if (const auto* Planet = _Catalog->PlanetSurface(Id))
                {
                    double Angle = _Catalog->PlanetRotation(*Star, SurfaceTime);
                    auto InverseRotation = glm::angleAxis(-Angle, Surface.Axis);
                    // 只复制本帧派生地形参数；不保存目录表地址，不引入第二份可编辑物理状态。
                    Surface.RelativeHeight = [Terrain = Planet->Terrain, Geology = Planet->Geology,
                        Evolution = Planet->Evolution,
                        Load = Planet->TerrainBounds.z, Seed = Planet->State.z, Ocean = Planet->Ocean.x > 0.0f,
                        Axis = Surface.Axis, Q = Surface.PolarRatio, Radius = Surface.Radius,
                        InverseRotation](const glm::dvec3& Direction) {
                        auto Density = Direction + Axis * (glm::dot(Direction, Axis) * (1.0 / Q - 1.0));
                        auto Radial = glm::vec3(InverseRotation * glm::normalize(Density));
                        double Height = Terrain.x > 0.0f ? double(Terrain.x)
                            * PlanetTerrain::PlanetTerrainSurface(Radial, Seed, 0.0f, Geology, Evolution).Height - Terrain.y : 0.0;
                        if (Height < Terrain.z) Height = Terrain.z + Load * (Height - Terrain.z);
                        if (Ocean) Height = std::max(Height, double(Terrain.z));
                        return Height / Radius;
                    };
                }
                return Surface;
            }
            return {};
        }
    }
    for (const auto& Definition : DefinitionsForObject(Id))
    {
        const auto& Object = Definition.Object;
        if (Object.Id == Id && Object.Enabled && Object.Kind == EObjectKind::OpaqueSphere
            && (Object.Material == EFlatMaterial::Opaque || Object.Material == EFlatMaterial::Photosphere
                || Object.Material == EFlatMaterial::DiffuseSurface))
            return {Object.LengthUnitMeters, 1.0, glm::dvec3(0.0, 1.0, 0.0)};
    }
    return {};
}

std::optional<FWorldMotion> FWorldScene::FindTarget(FObjectId Id, double FrameTimeSeconds) const
{
    if (_Catalog)
    {
        if (_Catalog->Find(Id) || !_Catalog->Members(Id).empty())
        {
            auto Motion = _Catalog->EvaluateAvailable(Id, _Catalog->ResolveObservedSystem(Id).Time);
            return FWorldMotion{Motion.Position.RelativeTo(_GlobalOrigin), Motion.Velocity};
        }
    }
    const auto Snapshot = Evaluate(FrameTimeSeconds, FrameTimeSeconds);
    if (const auto* Node = FindSelectionNode(Snapshot.Nodes, Id)) return Node->Motion;
    return std::nullopt;
}

std::optional<FPosition> FWorldScene::GlobalTargetPosition(FObjectId Id, double FrameTimeSeconds) const
{
    if (_Catalog && (_Catalog->Find(Id) || !_Catalog->Members(Id).empty()))
        return _Catalog->EvaluateAvailable(Id, _Catalog->ResolveObservedSystem(Id).Time).Position;
    if (auto Motion = FindTarget(Id, FrameTimeSeconds)) return _GlobalOrigin.Offset(Motion->PositionMeters);
    return std::nullopt;
}

const FSelectionNode* FindSelectionNode(const std::vector<FSelectionNode>& Nodes, FObjectId Id)
{
    auto Node = std::find_if(Nodes.begin(), Nodes.end(), [Id](const auto& Value) { return Value.Id == Id; });
    return Node != Nodes.end() ? &*Node : nullptr;
}

FObjectId ResolveSelection(const std::vector<FSelectionNode>& Nodes, FObjectId Id,
                           const glm::dvec3& CameraPosition, double DistanceFactor)
{
    const auto* Node = FindSelectionNode(Nodes, Id);
    if (!Node) return NoObject;
    FObjectId Result = Node->Selectable ? Id : Node->Parent;
    // 遍历整个祖先链，外层系统尚未展开时不能越过它选到内部对象。
    for (std::size_t Depth = 0; Node->Parent != NoObject && Depth < Nodes.size(); ++Depth)
    {
        Node = FindSelectionNode(Nodes, Node->Parent);
        if (!Node) return NoObject;
        if (!Node->Selectable || glm::distance(CameraPosition, Node->Motion.PositionMeters)
            >= DistanceFactor * Node->RadiusMeters)
        {
            Result = Node->Selectable ? Node->Id : Node->Parent;
        }
    }
    return Result;
}

std::vector<FSelectionNode> FWorldScene::SelectionNodes(double FrameTimeSeconds, double EventTimeSeconds, FObjectId OnlyId) const
{
    if (_Catalog && _Catalog->JointOrbit(OnlyId))
        return EvaluateObjects(DefinitionsForObject(OnlyId), FrameTimeSeconds, EventTimeSeconds).Nodes;
    auto Members = _Catalog ? _Catalog->Members(OnlyId) : std::vector<std::uint32_t>{};
    const auto* Selected = _Catalog ? _Catalog->Find(OnlyId) : nullptr;
    if (Members.empty() && Selected) Members.push_back(OnlyId);
    if (Members.empty()) return _ActiveBlackHole != NoObject ? std::vector<FSelectionNode>{}
        : SelectionNodes(FrameTimeSeconds, EventTimeSeconds);
    std::vector<FSelectionNode> Nodes;
    double Extent = 0.0;
    for (auto Id : Members)
    {
        const auto* Star = _Catalog->Find(Id);
        FSelectionNode Node;
        Node.Id = Star->Id;
        Node.Name = (Star->Appearance == EStellarAppearance::Planet ? "行星 / 卫星 " : "恒星 ") + std::to_string(Id);
        Node.Parent = Star->ParentId;
        Node.Kind = HasCompactSpacetime(Star->Appearance) ? EObjectKind::SingleBlackHole : EObjectKind::OpaqueSphere;
        auto Motion = _Catalog->EvaluateAvailable(Id, _Catalog->ResolveObservedSystem(Id).Time
            + FDuration::FromDouble(EventTimeSeconds - FrameTimeSeconds));
        Node.Motion = {Motion.Position.RelativeTo(_GlobalOrigin), Motion.Velocity};
        Node.RadiusMeters = Node.PickRadiusMeters = Star->RadiusMeters;
        Extent = std::max(Extent, Star->OrbitBound + Star->RadiusMeters);
        Nodes.push_back(Node);
    }
    const auto* First = _Catalog->Find(Members.front());
    if (First->System)
    {
        const auto& System = _Catalog->Systems()[First->System - 1];
        FSelectionNode Node;
        Node.Id = System.Id;
        Node.Name = "恒星系 " + std::to_string(System.Id);
        Node.Kind = EObjectKind::OpaqueSphere;
        Node.Motion.PositionMeters = System.Center.RelativeTo(_GlobalOrigin);
        Node.RadiusMeters = Node.PickRadiusMeters = Extent;
        Node.IsSystem = true;
        Nodes.push_back(Node);
    }
    return Nodes;
}

std::vector<FSelectionNode> FWorldScene::SelectionNodes(double FrameTimeSeconds, double EventTimeSeconds) const
{
    if (_ActiveBlackHole != NoObject) return SelectionNodes(FrameTimeSeconds, EventTimeSeconds, _ActiveBlackHole);
    return Evaluate(FrameTimeSeconds, EventTimeSeconds).Nodes;
}

FObjectId FWorldScene::Pick(const glm::dvec3& OriginMeters, const glm::dvec3& Direction,
                          double FrameTimeSeconds, double MinimumAngleRadians) const
{
    FObjectId Result = _Catalog
        ? _Catalog->Pick(_GlobalOrigin.Offset(OriginMeters), Direction, MinimumAngleRadians, FrameTimeSeconds) : NoObject;
    if (_ActiveBlackHole != NoObject) return Result;
    FObjectId Nearby = NoObject;
    double BestCosine = std::cos(MinimumAngleRadians);
    double Nearest = std::numeric_limits<double>::infinity();
    if (Result != NoObject)
        Nearest = glm::dot(_Catalog->Observed(Result, _GlobalOrigin.Offset(OriginMeters)).Position.RelativeTo(_GlobalOrigin.Offset(OriginMeters)), Direction);
    auto Nodes = SelectionNodes(FrameTimeSeconds, FrameTimeSeconds);
    for (const auto& Node : Nodes)
    {
        if (!Node.Selectable || ResolveSelection(Nodes, Node.Id, OriginMeters) != Node.Id) continue;
        if (Node.IsSystem && glm::distance(OriginMeters, Node.Motion.PositionMeters) < 8.0 * Node.RadiusMeters)
            continue;
        FWorldMotion Motion = Node.Motion;
        double Radius = Node.PickRadiusMeters;
        double EventTime = FrameTimeSeconds;
        if (_Catalog && (_Catalog->Find(Node.Id) || _Catalog->FindSystem(Node.Id)))
        {
            auto State = _Catalog->Observed(Node.Id, _GlobalOrigin.Offset(OriginMeters));
            Motion = {State.Position.RelativeTo(_GlobalOrigin), State.Velocity};
        }
        // 代理以同一观测读出求交；反向光线的局部时钟在此代理中心绑定。
        EventTime -= glm::length(Motion.PositionMeters - OriginMeters) / SpeedOfLight;
        FInertialTransform Chart;
        Chart.Reference = {Motion.PositionMeters, EventTime};
        Chart.VelocityMetersPerSecond = Motion.VelocityMetersPerSecond;
        auto Distance = IntersectMovingSphere(Chart, Radius, {OriginMeters, FrameTimeSeconds},
            glm::dvec4(-Direction, 1.0), 0.0);
        if (Distance && *Distance < Nearest)
        {
            Nearest = *Distance;
            Result = Node.Id;
        }
        // 实际轮廓命中优先；未命中时按离鼠标最近的角位置补选小天体。
        auto Offset = Motion.PositionMeters - OriginMeters;
        double Length = glm::length(Offset);
        double Cosine = Length > 0.0 ? glm::dot(Offset, Direction) / Length : -1.0;
        if (MinimumAngleRadians > 0.0 && Cosine > 0.0 && Cosine > BestCosine)
        {
            BestCosine = Cosine;
            Nearby = Node.Id;
        }
    }
    return Result != NoObject ? Result : Nearby;
}

bool FInertialTransform::IsValid() const
{
    double OrientationNorm = glm::dot(WorldFromLocal, WorldFromLocal);
    double BetaSquared = glm::dot(VelocityMetersPerSecond, VelocityMetersPerSecond) / (SpeedOfLight * SpeedOfLight);
    return Finite(Reference.PositionMeters) && std::isfinite(Reference.TimeSeconds)
        && std::isfinite(LengthUnitMeters) && LengthUnitMeters > 0.0
        && std::isfinite(BetaSquared) && BetaSquared < 1.0
        && std::isfinite(OrientationNorm) && std::abs(OrientationNorm - 1.0) < 1.0e-10;
}

glm::dvec4 FInertialTransform::ToLocalMomentum(const glm::dvec4& Momentum) const
{
    glm::dvec4 Rest = Boost(Momentum, VelocityMetersPerSecond / SpeedOfLight);
    return glm::dvec4(glm::conjugate(WorldFromLocal) * glm::dvec3(Rest), Rest.w);
}

glm::dvec4 FInertialTransform::ToWorldMomentum(const glm::dvec4& Momentum) const
{
    glm::dvec4 Rest(WorldFromLocal * glm::dvec3(Momentum), Momentum.w);
    return Boost(Rest, -VelocityMetersPerSecond / SpeedOfLight);
}

glm::dvec4 FInertialTransform::ToLocalEvent(const FWorldEvent& Event) const
{
    glm::dvec4 Offset(Event.PositionMeters - Reference.PositionMeters,
                      SpeedOfLight * (Event.TimeSeconds - Reference.TimeSeconds));
    return ToLocalMomentum(Offset) / LengthUnitMeters;
}

FWorldEvent FInertialTransform::ToWorldEvent(const glm::dvec4& Event) const
{
    glm::dvec4 Offset = ToWorldMomentum(Event * LengthUnitMeters);
    return {Reference.PositionMeters + glm::dvec3(Offset), Reference.TimeSeconds + Offset.w / SpeedOfLight};
}

glm::dvec3 FInertialTransform::PositionAtWorldTime(const glm::dvec3& LocalPosition, double TimeSeconds) const
{
    glm::dvec3 Beta = VelocityMetersPerSecond / SpeedOfLight;
    double InverseGamma = std::sqrt(1.0 - glm::dot(Beta, Beta));
    glm::dvec3 Offset = WorldFromLocal * (LengthUnitMeters * LocalPosition);
    // 固定世界时切片：共动空间偏移的平行分量缩为 1/gamma，不能直接加到世界中心。
    Offset -= glm::dot(Beta, Offset) / (1.0 + InverseGamma) * Beta;
    return Reference.PositionMeters + VelocityMetersPerSecond * (TimeSeconds - Reference.TimeSeconds) + Offset;
}

std::optional<double> IntersectMovingSphere(const FInertialTransform& Transform,
                                          double RadiusMeters, const FWorldEvent& Event,
                                          const glm::dvec4& Momentum, double MinimumDistanceMeters)
{
    if (!std::isfinite(Momentum.w) || !(Momentum.w > 0.0))
    {
        return std::nullopt;
    }
    auto Crossing = FindInertialBoundary(Transform, RadiusMeters, Event, -Momentum / Momentum.w,
                                         MinimumDistanceMeters);
    return Crossing ? std::optional<double>(Crossing->ParameterMeters) : std::nullopt;
}

std::optional<FBoundaryCrossing> FindInertialBoundary(const FInertialTransform& Transform,
    double RadiusMeters, const FWorldEvent& Event, const glm::dvec4& Tangent, double MinimumParameterMeters)
{
    if (!Transform.IsValid() || !(RadiusMeters > 0.0) || !std::isfinite(RadiusMeters)
        || !Finite(Event.PositionMeters) || !std::isfinite(Event.TimeSeconds)
        || !Finite(glm::dvec3(Tangent)) || !std::isfinite(Tangent.w)
        || !std::isfinite(MinimumParameterMeters) || MinimumParameterMeters < 0.0)
    {
        return std::nullopt;
    }
    glm::dvec3 Local(Transform.ToLocalEvent(Event));
    glm::dvec3 Derivative(Transform.ToLocalMomentum(Tangent));
    auto Root = SphereRoot(Local, Derivative, RadiusMeters / Transform.LengthUnitMeters,
                           MinimumParameterMeters / Transform.LengthUnitMeters);
    if (!Root)
    {
        return std::nullopt;
    }
    double NormalSpeed = glm::dot(Local + *Root * Derivative, Derivative);
    // 相切不发生域切换。不得把它当作进入后立即又退出的零长度域。
    if (NormalSpeed == 0.0)
    {
        return std::nullopt;
    }
    return FBoundaryCrossing{*Root * Transform.LengthUnitMeters, NormalSpeed < 0.0};
}

std::optional<FBoundaryCrossing> FindWorldSphereBoundary(const FInertialTransform& Transform,
    double RadiusMeters, const FWorldEvent& Event, const glm::dvec4& Tangent, double MinimumParameterMeters)
{
    if (!Transform.IsValid() || !(RadiusMeters > 0.0) || !std::isfinite(RadiusMeters)
        || !Finite(Event.PositionMeters) || !std::isfinite(Event.TimeSeconds)
        || !Finite(glm::dvec3(Tangent)) || !std::isfinite(Tangent.w)
        || !std::isfinite(MinimumParameterMeters) || MinimumParameterMeters < 0.0)
    {
        return std::nullopt;
    }
    glm::dvec3 Offset = Event.PositionMeters - Transform.Reference.PositionMeters
        - (Event.TimeSeconds - Transform.Reference.TimeSeconds) * Transform.VelocityMetersPerSecond;
    glm::dvec3 Direction = glm::dvec3(Tangent)
        - Tangent.w * Transform.VelocityMetersPerSecond / SpeedOfLight;
    auto Root = SphereRoot(Offset, Direction, RadiusMeters, MinimumParameterMeters);
    if (!Root)
    {
        return std::nullopt;
    }
    double NormalSpeed = glm::dot(Offset + *Root * Direction, Direction);
    if (NormalSpeed == 0.0)
    {
        return std::nullopt;
    }
    return FBoundaryCrossing{*Root, NormalSpeed < 0.0};
}

FLocalObserver ToLocalObserver(const FInertialTransform& Transform, const FWorldObserver& Observer)
{
    FLocalObserver Result;
    Result.Event = Transform.ToLocalEvent(Observer.Event);
    Result.CausalSign = Observer.CausalSign;
    Result.OpticalScale = Observer.OpticalScale;
    Result.HasCarrier = Observer.HasCarrier;
    for (int Axis = 0; Axis < 4; ++Axis)
    {
        Result.Frame[Axis] = Transform.ToLocalMomentum(Observer.Frame[Axis]);
        Result.Carrier[Axis] = Transform.ToLocalMomentum(Observer.Carrier[Axis]);
    }
    return Result;
}

FWorldObserver ToWorldObserver(const FInertialTransform& Transform, const FLocalObserver& Observer)
{
    FWorldObserver Result;
    Result.Event = Transform.ToWorldEvent(Observer.Event);
    Result.CausalSign = Observer.CausalSign;
    Result.OpticalScale = Observer.OpticalScale;
    Result.HasCarrier = Observer.HasCarrier;
    for (int Axis = 0; Axis < 4; ++Axis)
    {
        Result.Frame[Axis] = Transform.ToWorldMomentum(Observer.Frame[Axis]);
        Result.Carrier[Axis] = Transform.ToWorldMomentum(Observer.Carrier[Axis]);
    }
    return Result;
}

void AdvanceFlatObserver(FWorldObserver& Observer, double ParameterMeters)
{
    Observer.Event.PositionMeters += ParameterMeters * glm::dvec3(Observer.Frame[0]);
    Observer.Event.TimeSeconds += ParameterMeters * Observer.Frame[0].w / SpeedOfLight;
    // 外部暂为闵氏真空：无受力时，惯性坐标中的切向与费米标架保持不变。
}

glm::dvec3 CameraRelativePosition(const glm::dvec3& ObjectMeters, const glm::dvec3& CameraMeters)
{
    return ObjectMeters - CameraMeters;
}

double MinkowskiNorm(const glm::dvec4& Vector)
{
    return glm::dot(glm::dvec3(Vector), glm::dvec3(Vector)) - Vector.w * Vector.w;
}
}

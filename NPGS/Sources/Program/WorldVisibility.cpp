#include "WorldVisibility.h"
#include "StellarCatalog.h"

#include <algorithm>
#include <cmath>
#include <bit>

namespace Npgs::World
{
namespace
{
glm::dvec4 Boost(const glm::dvec4& Value, const glm::dvec3& Beta)
{
    double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Beta, Beta));
    double Projection = glm::dot(Beta, glm::dvec3(Value));
    return glm::dvec4(glm::dvec3(Value) + (Gamma * Gamma / (Gamma + 1.0) * Projection - Gamma * Value.w) * Beta,
                       Gamma * (Value.w - Projection));
}

bool SphereRegion(const FWorldSceneCpu& Scene, const glm::dvec3& Center, const glm::dvec3& Velocity,
                  double Radius, FScreenRegion& Region)
{
    // 球内、跨相机平面及退化投影的提前返回都表示全屏覆盖。
    Region = {0, 0, int(Scene.Resolution.x), int(Scene.Resolution.y)};
    // Center 位于已选系统基准；虚拟接收事件补偿中心的公共光行时。
    auto Relative = glm::dvec3(Scene.CameraEvent) - Center;
    glm::dvec3 Offset = glm::dvec3(Boost(glm::dvec4(Relative, glm::length(Relative)), Velocity));
    double Distance = glm::length(Offset);
    if (Distance <= Radius)
    {
        return true;
    }

    glm::dvec3 Direction = -Offset / Distance;
    double Cosine = std::sqrt(std::max(0.0, 1.0 - Radius * Radius / (Distance * Distance)));
    glm::dvec4 U = Boost(Scene.CameraFrame[0], Velocity);
    double Constant = -glm::dot(Direction, glm::dvec3(U)) - Cosine * U.w;
    glm::dvec3 Coefficients;
    for (int Axis = 0; Axis < 3; ++Axis)
    {
        glm::dvec4 E = Boost(Scene.CameraFrame[Axis + 1], Velocity);
        Coefficients[Axis] = glm::dot(Direction, glm::dvec3(E)) + Cosine * E.w;
    }
    // 静止球的方向圆经 Lorentz 像差仍为方向圆：a + b·n >= 0。
    double Norm = glm::length(Coefficients);
    if (!(Norm > 0.0))
    {
        return true;
    }
    double Limit = -Constant / Norm;
    if (!(Limit > 0.0))
    {
        return true;
    }
    glm::dvec3 Axis = Coefficients / Norm;
    // Lorentz 变换保持 |b|²-a² = OpticalScale² sin²(theta)。直接保留 R/D，
    // 避免用接近 1 的 Limit 相减，把 FP32 标架的舍入误差放大成假角半径。
    double Sine = Scene.CameraEnergyScale * (Radius / Distance) / Norm;
    double SineSquared = Sine * Sine;
    if (Axis.z >= Sine)
    {
        return false;
    }
    if (Axis.z >= -Sine)
    {
        return true;
    }

    double Denominator = Axis.z * Axis.z - SineSquared;
    glm::dvec2 CenterProjection = -glm::dvec2(Axis) * Axis.z / Denominator;
    glm::dvec2 Extent;
    for (int Component = 0; Component < 2; ++Component)
    {
        Extent[Component] = Sine * std::sqrt(std::max(0.0,
            Axis[Component] * Axis[Component] + Axis.z * Axis.z - SineSquared)) / Denominator;
    }
    glm::dvec2 Scale(std::tan(0.5 * Scene.FovRadians));
    Scale.x *= Scene.Resolution.x / Scene.Resolution.y;
    glm::dvec2 Lower = (CenterProjection - Extent) / Scale;
    glm::dvec2 Upper = (CenterProjection + Extent) / Scale;
    if (Lower.x > 1.0 || Upper.x < -1.0 || Lower.y > 1.0 || Upper.y < -1.0)
    {
        return false;
    }
    glm::dvec2 PixelLower = glm::dvec2(0.5 * (Lower.x + 1.0), 0.5 * (1.0 - Upper.y)) * Scene.Resolution;
    glm::dvec2 PixelUpper = glm::dvec2(0.5 * (Upper.x + 1.0), 0.5 * (1.0 - Lower.y)) * Scene.Resolution;
    int X0 = int(std::floor(std::clamp(PixelLower.x - 2.0, 0.0, Scene.Resolution.x)));
    int Y0 = int(std::floor(std::clamp(PixelLower.y - 2.0, 0.0, Scene.Resolution.y)));
    int X1 = int(std::ceil(std::clamp(PixelUpper.x + 2.0, 0.0, Scene.Resolution.x)));
    int Y1 = int(std::ceil(std::clamp(PixelUpper.y + 2.0, 0.0, Scene.Resolution.y)));
    Region = {X0, Y0, X1 - X0, Y1 - Y0};
    return Region.Width > 0 && Region.Height > 0;
}
}

FDomainBounds WorldDomainBounds(const FWorldSceneCpu& Scene, const TWorldDomain<double>& Object, const FCatalogFrame* Catalog)
{
    FDomainBounds Bound;
    if (!Object.Active) return Bound;
    Bound.Center = glm::dvec3(Object.Center) + glm::dvec3(Object.CenterLow);
    double Fade = 2.0 * std::max(Scene.FadeRadiusRs, 501.0);
    Bound.Radius = Fade * Object.Mass;
    if (Object.Method == 1) Bound.Radius = std::hypot(Bound.Radius, glm::length(glm::dvec3(Object.Spin)));
    if (Object.Motion == EDomainMotion::Inertial)
    {
        Bound.Velocity = glm::dvec3(Object.Velocity);
    }
    else if (Object.Motion == EDomainMotion::Kepler)
    {
        // 任意入射时刻都在同一轨道包络内，不用当前速度外推整个过去。
        Bound.Radius += 2.0 * glm::length(glm::dvec3(Object.OrbitMajor));
    }
    else if (Object.Motion == EDomainMotion::BinaryMember || Object.Motion == EDomainMotion::Binary)
    {
        if (Catalog && Catalog->JointMotions && Object.Binary.CatalogJoint < Catalog->JointMotions->size())
        {
            const auto& Joint = (*Catalog->JointMotions)[Object.Binary.CatalogJoint];
            if (Joint.UnitScale > 0.0f)
            {
                double Offset = Object.Motion == EDomainMotion::Binary
                    ? std::max(Joint.BoundRadii[1], Joint.BoundRadii[2]) : Joint.BoundRadii[Object.Member];
                Bound.Radius = Object.Motion == EDomainMotion::Binary
                    ? 1.5 * (Offset + Fade * std::max(Joint.Binary.TotalMass, Joint.Binary.RemnantMass))
                    : Offset + Fade * Object.Mass;
                return Bound;
            }
        }
        double MaximumMass = std::max(Object.Binary.PrimaryMass, Object.Binary.SecondaryMass);
        double TotalMass = Object.Binary.PrimaryMass + Object.Binary.SecondaryMass;
        double Offset = TotalMass > 0.0 ? Object.Binary.InitialSeparation * MaximumMass / TotalMass : 0.0;
        Bound.Radius = Object.Motion == EDomainMotion::Binary
            ? 1.5 * (Offset + Fade * std::max(TotalMass, Object.Binary.RemnantMass))
            : Offset + Fade * MaximumMass;
    }
    return Bound;
}

FDomainBounds WorldCatalogDomainBounds(const FWorldSceneCpu& Scene, const FCatalogStarGpu& Star,
    const FCatalogFrame& Catalog)
{
    FDomainBounds Bound;
    Bound.Center = glm::dvec3(Scene.CameraEvent) + glm::dvec3(Star.PositionRadius);
    Bound.GravityRadius = Star.Properties.z;
    Bound.Radius = Bound.GravityRadius * std::max(Scene.FadeRadiusRs, 501.0);
    if (!Star.Motion || !Catalog.Motions) return Bound;
    const auto& Motion = (*Catalog.Motions)[Star.Motion];
    if (Motion.Kind != std::uint32_t(ECatalogOrbitKind::Joint)) return Bound;
    // 与GPU沿用相同固定系统原点；时间包络只影响宽相位，不代替事件时刻的精确求交。
    if (Motion.Timing.w != 0.0f)
        Bound.Center = glm::dvec3(Scene.CameraEvent)
            + FPosition::FromWords(Motion.Position).RelativeTo(Catalog.Camera) / Catalog.MotionUnitMeters;
    Bound.Radius += Motion.Timing.z;
    auto Slot = std::bit_cast<std::uint32_t>(Motion.Padding.x);
    if (Catalog.JointMotions && Slot < Catalog.JointMotions->size())
    {
        const auto& Joint = (*Catalog.JointMotions)[Slot];
        if (Joint.UnitScale > 0.0f)
        {
            Bound.GravityRadius = 2.0 * std::max(Joint.Binary.TotalMass, Joint.Binary.RemnantMass);
            Bound.Radius = 1.5 * (std::max(Joint.BoundRadii[1], Joint.BoundRadii[2])
                + Bound.GravityRadius * std::max(Scene.FadeRadiusRs, 501.0));
        }
    }
    return Bound;
}

std::vector<FScreenRegion> FindWorldTransportRegions(const FWorldSceneCpu& Scene, const FCatalogFrame* Catalog)
{
    FScreenRegion Full{0, 0, int(Scene.Resolution.x), int(Scene.Resolution.y)};
    std::vector<FScreenRegion> Regions;
    for (const auto& Object : Scene.Domains)
    {
        if (!Object.Active) continue;
        if (Scene.CameraDomain != 0 || Scene.CausalSign != -1 || Scene.CameraEnergyScale < 1e-6)
            return {Full};
        auto Bound = WorldDomainBounds(Scene, Object, Catalog);
        FScreenRegion Region;
        if (SphereRegion(Scene, Bound.Center, Bound.Velocity, Bound.Radius, Region))
            Regions.push_back(Region);
    }
    return Regions;
}

bool FindWorldSphereRegion(const FWorldSceneCpu& Scene, const glm::dvec3& Center,
                          const glm::dvec3& Velocity, double Radius, FScreenRegion& Region)
{
    Region = {0, 0, int(Scene.Resolution.x), int(Scene.Resolution.y)};
    if (Scene.CameraDomain != 0 || Scene.CausalSign != -1 || Scene.CameraEnergyScale < 1e-6)
    {
        return true;
    }
    return SphereRegion(Scene, Center, Velocity, Radius, Region);
}

void BatchWorldTransportRegions(std::vector<FScreenRegion>& Regions, int Width, int Height)
{
    // 与 fragment quad 和天空 compute 的 2x2 差分对齐。单区域也必须处理，
    // 否则包围框移动一个像素就会关闭整片区域的天空反投影加速。
    for (auto& Region : Regions)
    {
        int Right = std::min((Region.X + Region.Width + 1) & ~1, Width);
        int Bottom = std::min((Region.Y + Region.Height + 1) & ~1, Height);
        Region.X &= ~1;
        Region.Y &= ~1;
        Region.Width = Right - Region.X;
        Region.Height = Bottom - Region.Y;
    }
    if (Regions.size() < 2) return;
    constexpr int Tile = 32;
    int Columns = (Width + Tile - 1) / Tile, Rows = (Height + Tile - 1) / Tile;
    std::vector<bool> Covered(Columns * Rows, false);
    for (const auto& Region : Regions)
        for (int Y = Region.Y / Tile; Y < (Region.Y + Region.Height + Tile - 1) / Tile; ++Y)
            for (int X = Region.X / Tile; X < (Region.X + Region.Width + Tile - 1) / Tile; ++X)
                Covered[Y * Columns + X] = true;
    Regions.clear();
    // 一个区域会重复整套传播和天空队列调度；以 256² 像素估计固定开销。
    // 二分只合并提交，不删去覆盖；新增像素仍执行精确的逐光线域查询。
    constexpr std::int64_t SetupPixels = 256 * 256;
    auto Partition = [&](auto&& Self, int X0, int Y0, int X1, int Y1) -> std::int64_t {
        int Left = X1, Top = Y1, Right = X0, Bottom = Y0;
        for (int Y = Y0; Y < Y1; ++Y)
            for (int X = X0; X < X1; ++X)
                if (Covered[Y * Columns + X])
                {
                    Left = std::min(Left, X); Top = std::min(Top, Y);
                    Right = std::max(Right, X + 1); Bottom = std::max(Bottom, Y + 1);
                }
        if (Left >= Right) return 0;
        FScreenRegion Region{Left * Tile, Top * Tile,
            std::min(Right * Tile, Width) - Left * Tile,
            std::min(Bottom * Tile, Height) - Top * Tile};
        std::int64_t Cost = std::int64_t(Region.Width) * Region.Height + SetupPixels;
        auto Begin = Regions.size();
        if (Right - Left > 1 || Bottom - Top > 1)
        {
            std::int64_t SplitCost;
            if (Right - Left >= Bottom - Top)
            {
                int Middle = (Left + Right) / 2;
                SplitCost = Self(Self, Left, Top, Middle, Bottom) + Self(Self, Middle, Top, Right, Bottom);
            }
            else
            {
                int Middle = (Top + Bottom) / 2;
                SplitCost = Self(Self, Left, Top, Right, Middle) + Self(Self, Left, Middle, Right, Bottom);
            }
            if (SplitCost < Cost) return SplitCost;
            Regions.resize(Begin);
        }
        Regions.push_back(Region);
        return Cost;
    };
    Partition(Partition, 0, 0, Columns, Rows);
}

std::vector<std::uint32_t> WorldTransportMask(const std::vector<FScreenRegion>& Regions, int Width, int Height)
{
    constexpr int Cell = 8;
    int Columns = (Width + Cell - 1) / Cell, Rows = (Height + Cell - 1) / Cell;
    std::vector<std::uint32_t> Mask(4 + (std::size_t(Columns) * Rows + 31) / 32, 0);
    Mask[0] = Columns;
    Mask[1] = Rows;
    Mask[2] = Cell;
    Mask[3] = std::uint32_t(Mask.size() - 4);
    auto MarkSpan = [&](std::size_t First, std::size_t End) {
        const auto A = 4 + First / 32, B = 4 + (End - 1) / 32;
        const auto Left = 0xffffffffu << (First % 32);
        const auto Right = 0xffffffffu >> (31 - (End - 1) % 32);
        if (A == B)
            Mask[A] |= Left & Right;
        else
        {
            Mask[A] |= Left;
            std::fill(Mask.begin() + A + 1, Mask.begin() + B, 0xffffffffu);
            Mask[B] |= Right;
        }
    };
    for (const auto& Region : Regions)
    {
        const auto X0 = Region.X / Cell, X1 = (Region.X + Region.Width + Cell - 1) / Cell;
        const auto Y0 = Region.Y / Cell, Y1 = (Region.Y + Region.Height + Cell - 1) / Cell;
        if (X0 >= X1 || Y0 >= Y1) continue;
        if (X0 == 0 && X1 == Columns)
            MarkSpan(std::size_t(Y0) * Columns, std::size_t(Y1) * Columns);
        else
            for (int Y = Y0; Y < Y1; ++Y)
                MarkSpan(std::size_t(Y) * Columns + X0, std::size_t(Y) * Columns + X1);
    }
    return Mask;
}
}

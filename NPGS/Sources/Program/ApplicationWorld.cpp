#include "Application.h"
#include "SolarSystemTest.h"
#include "BinaryMotion.h"
#include "BlackHoleRenderer.h"
#include "Engine/Core/Math/NumericConstants.h"
#include "Engine/Shaders/BlackHole/MaterialConfig.h"
#include "Engine/Shaders/BlackHole/SingleChart.h"
#include "Engine/Shaders/BlackHole/SingleRadialFade.h"
#include "Engine/Shaders/Common/Radiometry.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <random>
#include <stdexcept>
#include <string_view>
#include <glm/gtc/quaternion.hpp>

namespace Npgs
{
namespace
{
struct FMaterialControl
{
    const char* Key;
    const char* Label;
    float FBlackHoleArgs::*Field;
    double Minimum;
    double Maximum;
    bool ClampInput = true;
};

const FMaterialControl MaterialControls[] = {
    {"InterRadiusRs", "盘内半径（Rs）", &FBlackHoleArgs::InterRadiusRs, 0, 50, false},
    {"OuterRadiusRs", "盘外半径（Rs）", &FBlackHoleArgs::OuterRadiusRs, 0, 1000, false},
    {"ThinRs", "盘半厚度（Rs）", &FBlackHoleArgs::ThinRs, 0, 10},
    {"Hopper", "盘厚度斜率", &FBlackHoleArgs::Hopper, 0, 1},
    {"AccretionRate", "吸积率（爱丁顿）", &FBlackHoleArgs::AccretionRate, 0, 10},
    {"Brightmut", "盘亮度", &FBlackHoleArgs::Brightmut, 0, 10},
    {"Darkmut", "盘不透明度", &FBlackHoleArgs::Darkmut, 0, 10},
    {"Saturation", "盘饱和度", &FBlackHoleArgs::Saturation, 0, 2},
    {"JetBrightmut", "喷流亮度", &FBlackHoleArgs::JetBrightmut, 0, 10},
    {"JetSaturation", "喷流饱和度", &FBlackHoleArgs::JetSaturation, 0, 2},
    {"Mu", "吸积物质比荷", &FBlackHoleArgs::Mu, 0, 100},
    {"PhotonRingBoost", "光子环增亮", &FBlackHoleArgs::PhotonRingBoost, 0, 10},
    {"Reddening", "红化系数", &FBlackHoleArgs::Reddening, 0, 3},
    {"RedShiftColorExponent", "盘频移颜色指数", &FBlackHoleArgs::RedShiftColorExponent, 0, 4, false},
    {"RedShiftIntensityExponent", "盘频移亮度指数", &FBlackHoleArgs::RedShiftIntensityExponent, 0, 8, false},
};

World::TWorldSingleMaterial<float> CatalogMaterial(const FBlackHoleArgs& Args)
{
    World::TWorldSingleMaterial<float> Material;
    Material.InnerRadius = Args.InterRadiusRs;
    Material.OuterRadius = Args.OuterRadiusRs;
    Material.Thickness = Args.ThinRs;
    Material.Flare = Args.Hopper;
    Material.AccretionRate = Args.AccretionRate;
    Material.DiskBrightness = Args.Brightmut;
    Material.DiskOpacity = Args.Darkmut;
    Material.DiskSaturation = Args.Saturation;
    Material.JetBrightness = Args.JetBrightmut;
    Material.JetSaturation = Args.JetSaturation;
    Material.MaterialCharge = Args.Mu;
    Material.PhotonRingBoost = Args.PhotonRingBoost;
    Material.Reddening = Args.Reddening;
    Material.RedshiftColor = Args.RedShiftColorExponent;
    Material.RedshiftIntensity = Args.RedShiftIntensityExponent;
    Material.Enabled = 1.0f;
    return Material;
}

double SingleMaterialBoundary(const FBlackHoleArgs& Args)
{
    double Radius = std::max(double(Args.OuterRadiusRs) + 1.0, 501.0);
    // 当前世界单洞的 a* 为 0.3/0.65，均不会扩大此下限。
#if NPGS_BH_LEGACY_MATERIALS
    bool JetVisible = Args.AccretionRate >= 1e-2f && Args.JetBrightmut > 0.0f;
    double Length = 30.0 * std::max(double(Args.InterRadiusRs), 0.0);
    double Width = 1.3 * std::max(double(Args.InterRadiusRs), 0.0) + 0.25 * Length;
#else
    bool JetVisible = Args.AccretionRate > 0.0f && Args.Mu > 0.0f;
    double Length = std::max(double(Args.OuterRadiusRs), 0.0);
    double Width = (double(Args.InterRadiusRs) + 0.2 * Length) * (1.0 + 0.2 + 1.1438 * 0.25);
#endif
    if (JetVisible)
    {
        Radius = std::max(Radius, std::hypot(Length, Width) + 1.0);
    }
    return Radius;
}

unsigned int WorldSmokeInterval()
{
    if (std::getenv("NPGS_SKY_SMOKE"))
    {
        const char* Frames = std::getenv("NPGS_SKY_SMOKE_FRAMES");
        return Frames ? unsigned(std::clamp(std::atoi(Frames), 8, 256)) : 8;
    }
    if (std::getenv("NPGS_VISIBILITY_SMOKE")) return 32;
    if (std::getenv("NPGS_STELLAR_CHECK")) return 8;
    if (std::getenv("NPGS_FREE_NAVIGATION_SMOKE")) return 24;
    if (!std::getenv("NPGS_WORLD_PROFILE"))
    {
        return 3;
    }
    if (const char* Frames = std::getenv("NPGS_WORLD_PROFILE_FRAMES"))
        return unsigned(std::clamp(std::atoi(Frames), 40, 256));
    return std::getenv("NPGS_WORLD_PROFILE_COMPARE") ? 48 : 40;
}

}

glm::dvec3 FApplication::WorldPickDirection(const World::FWorldSceneGpu& Scene, double PixelX, double PixelY)
{
    // 拾取代理仍沿直线回溯，但初始方向必须与已显示的光学标架一致。
    glm::dvec2 Window(2.0 * PixelX / Scene.Resolution.x - 1.0,
                      1.0 - 2.0 * PixelY / Scene.Resolution.y);
    Window.x *= double(Scene.Resolution.x) / Scene.Resolution.y;
    glm::dmat4 Frame(Scene.CameraFrame);
    glm::dvec4 Momentum;
    glm::dvec3 Direction;
    if (Scene.CausalSign < 0)
    {
        Direction = glm::normalize(glm::dvec3(Window, -1.0 / std::tan(0.5 * Scene.FovRadians)));
        Momentum = Frame[0] - Direction.x * Frame[1] - Direction.y * Frame[2] - Direction.z * Frame[3];
    }
    else
    {
        Window *= std::asinh(std::tan(0.5 * Scene.FovRadians));
        double Radius = glm::length(Window);
        Direction = glm::dvec3((Radius > 1e-6 ? std::tanh(Radius) / Radius : 1.0) * Window,
                              -1.0 / std::cosh(Radius));
        Momentum = Frame[3] - Direction.x * Frame[1] - Direction.y * Frame[2] - Direction.z * Frame[0];
    }
    if (Scene.CameraRayBoost.w > 0.0f)
    {
        glm::dmat3 Rotation(Scene.CameraRayRotation);
        glm::dvec2 Transverse;
        double Plus, Minus;
        if (Scene.CausalSign < 0)
        {
            auto Local = Rotation * Direction;
            Transverse = -glm::dvec2(Local);
            double Square = glm::dot(Transverse, Transverse);
            Plus = Local.z > 0.0 ? Square / (1.0 + Local.z) : 1.0 - Local.z;
            Minus = Local.z < 0.0 ? Square / (1.0 - Local.z) : 1.0 + Local.z;
        }
        else
        {
            auto Back = Rotation[2];
            auto Screen = Direction.x * Rotation[0] + Direction.y * Rotation[1];
            double Time = 1.0 - std::copysign(1.0, Back.z) * Screen.z;
            double Observer = -Direction.z * Back.z;
            Transverse = -Time * glm::dvec2(Back) - std::abs(Back.z) * glm::dvec2(Screen);
            double Square = glm::dot(Transverse, Transverse);
            Plus = Observer < 0.0 ? Square / (Time - Observer) : Time + Observer;
            Minus = Observer > 0.0 ? Square / (Time + Observer) : Time - Observer;
        }
        glm::dmat4 Basis(Scene.CameraRayBasis);
        Momentum = 0.5 * Scene.CameraRayBoost.x * Plus * Basis[0]
            + 0.5 * Scene.CameraRayBoost.y * Minus * Basis[3]
            + double(Scene.CameraRayBoost.z) * (Transverse.x * Basis[1] + Transverse.y * Basis[2]);
    }
    return glm::normalize(-glm::dvec3(Momentum));
}

glm::dvec3 FApplication::WorldCameraPosition() const
{
    glm::dvec3 Position = _World.CameraOriginMeters + _World.Scene.GetParameters().HoleRadiusMeters
        * _FreeCamera->GetPrecisePosition();
    return _World.OrbitCoordinates ? _World.OrbitChart.PositionAtWorldTime(Position, _World.OrbitChart.Reference.TimeSeconds)
                                 : Position;
}

void FApplication::SyncWorldOrbit()
{
    using Camera = System::Spatial::FCamera;
    double Unit = _World.Scene.GetParameters().HoleRadiusMeters;
    glm::dvec3 Local = Unit * _FreeCamera->GetPrecisePosition();
    bool Orbiting = _FreeCamera->GetCameraMode() && !_bGeodesicMode;
    if (!Orbiting)
    {
        _World.OrbitTrackingPending = false;
        if (_World.OrbitCoordinates)
        {
            _World.CameraOriginMeters = WorldCameraPosition() - Local;
            _World.OrbitCoordinates = false;
            // 绕转记录观测转心；自由跟随只积累物理参考点的增量。
            // 退出时重设增量基点，不能把两者的光行时位移加到相机上。
            if (auto Reference = _World.Scene.FindTarget(_World.Reference, _World.TimeSeconds))
                _World.ReferencePositionMeters = Reference->PositionMeters;
        }
        return;
    }
    if (_World.Reference == World::NoObject) _World.Reference = World::PairId;
    auto Motion = _World.Scene.FindTarget(_World.Reference, _World.TimeSeconds);
    if (!Motion) return;
    glm::dvec3 Position = WorldCameraPosition();
    World::FInstant SurfaceTime{};
    auto ObservedCenter = [&](const glm::dvec3& CameraPosition) -> std::optional<glm::dvec3> {
        if (_World.Catalog && (_World.Catalog->Find(_World.Reference)
            || _World.Catalog->FindSystem(_World.Reference)))
        {
            auto State = _World.Catalog->Observed(_World.Reference,
                _World.Scene.GlobalOrigin().Offset(CameraPosition), 0.0, -1.0, &SurfaceTime);
            if (State.Ready) return State.Position.RelativeTo(_World.Scene.GlobalOrigin());
            return std::nullopt;
        }
        return Motion->PositionMeters;
    };
    auto Center = ObservedCenter(Position);
    if (!Center)
    {
        _World.OrbitTrackingPending = true;
        return;
    }
    auto Chart = _World.OrbitChart;
    Chart.Reference = {*Center, _World.TimeSeconds};
    Chart.VelocityMetersPerSecond = Motion->VelocityMetersPerSecond;
    auto Origin = _World.CameraOriginMeters;
    if (!_World.OrbitCoordinates || _World.OrbitTrackingPending)
    {
        // 补齐历史后保留当前相机位置，再由原绕转控制器平滑追上观测转心。
        Origin = glm::dvec3(Chart.ToLocalEvent({Position, _World.TimeSeconds})) - Local;
    }
    else
    {
        // 观测中心随接收位置变化；在本帧闭合相机偏移，避免沿用上一帧的光行时。
        for (int Iteration = 0; Iteration < 8; ++Iteration)
        {
            Position = Chart.PositionAtWorldTime(Origin + Local, Chart.Reference.TimeSeconds);
            auto NextCenter = ObservedCenter(Position);
            if (!NextCenter)
            {
                _World.OrbitTrackingPending = true;
                return;
            }
            auto Difference = *NextCenter - Chart.Reference.PositionMeters;
            Chart.Reference.PositionMeters = *NextCenter;
            double Scale = std::max(1.0, glm::length(Position - *NextCenter));
            if (glm::length(Difference) <= 1e-10 * Scale) break;
        }
    }
    // 整个观测解就绪后一起发布；待补历史不能把转心切到另一时刻。
    _World.OrbitChart = Chart;
    _World.CameraOriginMeters = Origin;
    _World.OrbitCoordinates = true;
    _World.OrbitTrackingPending = false;
    _World.ReferencePositionMeters = _World.OrbitChart.Reference.PositionMeters;
    // 导航转心取观测位置；共动坐标的速度仍来自物理状态，不由视觉跟踪定义。
    auto Surface = _World.Scene.OrbitSurface(_World.Reference, SurfaceTime);
    auto Axis = glm::conjugate(_World.OrbitChart.WorldFromLocal) * Surface.Axis;
    double Clearance = Surface.Radius > 0.0
        ? (0.01 + 32.0 * std::numeric_limits<double>::epsilon() * Surface.Radius) / Unit : 0.0;
    System::Spatial::FCamera::FSurfaceHeight Height;
    if (Surface.RelativeHeight)
        Height = [Sample = std::move(Surface.RelativeHeight), Rotation = _World.OrbitChart.WorldFromLocal]
            (const glm::dvec3& Direction) { return Sample(Rotation * Direction); };
    _FreeCamera->SetOrbitSurface(Surface.Radius / Unit, Surface.PolarRatio, Axis, Clearance, std::move(Height));
    _FreeCamera->SetTargetOrbitCenter(-_World.CameraOriginMeters / Unit);
}

void FApplication::SetWorldOrbitAxis()
{
    glm::dvec3 Axis(0.0, 1.0, 0.0);
    if (_World.Catalog)
    {
        Axis = _World.Catalog->OrbitAxis(_World.Reference);
        if (_SolarTest.FollowSpin)
            if (const auto* Star=_World.Catalog->Find(_World.Reference)) Axis=glm::dvec3(Star->SpinAxis);
    }
    _FreeCamera->SetTargetOrbitAxis(glm::vec3(glm::conjugate(_World.OrbitChart.WorldFromLocal) * Axis));
}

void FApplication::SetWorldReference(World::FObjectId Reference)
{
    auto Motion = _World.Scene.FindTarget(Reference, _World.TimeSeconds);
    if (Reference != World::NoObject && !Motion) return;
    bool Changed = Reference != _World.Reference;
    glm::dvec3 Position = WorldCameraPosition();
    if (_World.OrbitCoordinates && Reference != _World.Reference)
    {
        _World.CameraOriginMeters = Position - _World.Scene.GetParameters().HoleRadiusMeters
            * _FreeCamera->GetPrecisePosition();
        _World.OrbitCoordinates = false;
    }
    _World.Reference = Reference;
    _World.ReferencePositionMeters = Motion ? Motion->PositionMeters : glm::dvec3(0.0);
    SyncWorldOrbit();
    if (Changed) SetWorldOrbitAxis();
}

World::FObjectId FApplication::PickWorldTarget(double PixelX, double PixelY) const
{
    if (!_World.Enabled || !_World.ObserverValid) return World::NoObject;
    int Width, Height;
    glfwGetWindowSize(_Window, &Width, &Height);
    if (Width <= 0 || Height <= 0) return World::NoObject;
    auto Direction = WorldPickDirection(_World.Gpu,
        PixelX * _World.Gpu.Resolution.x / Width, PixelY * _World.Gpu.Resolution.y / Height);
    // 使用窗口像素定义最小点击范围，并按光学标架换算到世界方向。
    constexpr double MinimumPixels = 12.0;
    double MinimumAngle = 0.0;
    const glm::dvec2 Offsets[] = {{MinimumPixels, 0.0}, {-MinimumPixels, 0.0},
                                {0.0, MinimumPixels}, {0.0, -MinimumPixels}};
    for (const auto& Offset : Offsets)
    {
        auto Edge = WorldPickDirection(_World.Gpu,
            (PixelX + Offset.x) * _World.Gpu.Resolution.x / Width,
            (PixelY + Offset.y) * _World.Gpu.Resolution.y / Height);
        MinimumAngle = std::max(MinimumAngle, std::atan2(glm::length(glm::cross(Direction, Edge)),
            glm::dot(Direction, Edge)));
    }
    return _World.Scene.Pick(WorldCameraPosition(), Direction, _World.TimeSeconds, MinimumAngle);
}

void FApplication::FocusWorldTarget(World::FObjectId Target)
{
    // 选中与绕转不请求行星细节；目录按接近范围统一准备系统驻留。
    if (!_World.Scene.FindTarget(Target, _World.TimeSeconds)) return;
    _World.SelectedObject = Target;
    glm::dvec3 Position = WorldCameraPosition();
    _bGeodesicMode = false;
    _Geodesic.BridgeActive = false;
    _Geodesic.IntegrationFailed = false;
    _World.NavigationVelocity = glm::dvec3(0.0);
    _FreeCamera->EnterOrbitMode();
    // 入轨时保留所在事件；转心和朝向继续使用原相机的平滑过程。
    double Unit = _World.Scene.GetParameters().HoleRadiusMeters;
    glm::dvec3 Local = Unit * _FreeCamera->GetPrecisePosition();
    _World.CameraOriginMeters = Position - Local;
    _World.OrbitCoordinates = false;
    SetWorldReference(Target);
    SetWorldOrbitAxis();
    double Distance = glm::length(glm::dvec3(_World.OrbitChart.ToLocalEvent({Position, _World.TimeSeconds})));
    _FreeCamera->SetOrbitDistance(std::max(Distance / Unit, 1e-6));
    _FreeCamera->ResetSway();
}

void FApplication::AscendWorldOrbit()
{
    if (_World.Scene.ActiveBlackHole() != World::NoObject) return;
    double Unit = _World.Scene.GetParameters().HoleRadiusMeters;
    glm::dvec3 Position = WorldCameraPosition();
    glm::dvec3 Local = glm::dvec3(_World.OrbitChart.ToLocalEvent({Position, _World.TimeSeconds}));
    if (glm::length(Local) == 0.0) return;
    Local = glm::normalize(Local) * double(_FreeCamera->GetTargetOrbitDistance()) * Unit;
    glm::dvec3 Destination = _World.OrbitChart.PositionAtWorldTime(Local, _World.TimeSeconds);
    auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds);
    // 回退阈值略大于展开阈值，避免在临界距离附近来回切换。
    auto Target = World::ResolveSelection(Nodes, _World.Reference, Destination, 10.0);
    if (Target == World::NoObject || Target == _World.Reference) return;
    _World.SelectedObject = Target;
    SetWorldReference(Target);
    double Distance = glm::length(glm::dvec3(_World.OrbitChart.ToLocalEvent({Destination, _World.TimeSeconds})));
    _FreeCamera->SetOrbitDistance(std::max(Distance / Unit, 1e-6));
}

void FApplication::InspectWorldTarget(double PixelX, double PixelY)
{
    auto Target = PickWorldTarget(PixelX, PixelY);
    if (Target == World::NoObject) return;
    _World.SelectedObject = Target;
    _World.InspectedObject = Target;
    ++_World.InspectionRevision;
}

void FApplication::SelectWorldTarget(double PixelX, double PixelY)
{
    auto Target = PickWorldTarget(PixelX, PixelY);
    if (Target != World::NoObject) _World.SelectedObject = Target;
}

void FApplication::RequestWorldTooltip(const ImVec2& MousePosition)
{
    if (_bHideUIAndMouse || _bLeftMousePressedInWorld || _bRightMousePressedInWorld) return;
    if (_RealityTime >= _World.HoverUpdateTime + 0.1)
    {
        _World.HoverUpdateTime = _RealityTime;
        auto Target = PickWorldTarget(MousePosition.x, MousePosition.y);
        if (Target != _World.HoveredObject)
        {
            _World.HoveredObject = Target;
            _World.HoverText.clear();
            auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds, Target);
            if (const auto* Node = World::FindSelectionNode(Nodes, Target))
            {
                const char* Type = Node->IsSystem ? "系统质心" : Node->Kind == World::EObjectKind::RedCloud ? "体积云"
                    : Node->Kind == World::EObjectKind::OpaqueSphere ? "普通天体" : "黑洞";
                _World.HoverText = Node->Name + "\n" + Type + "\n双击绕转 · 右键查看信息";
            }
        }
    }
    System::UI::UIContext::Get().RequestTooltip(_World.HoverText);
}

std::optional<glm::vec3> FApplication::ProjectWorldSelection() const
{
    if (_World.SelectedObject == World::NoObject || !_World.ObserverValid || !_World.Observer.Ready)
        return std::nullopt;
    glm::dvec3 Camera = WorldCameraPosition();
    auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds, _World.SelectedObject);
    const auto* Node = World::FindSelectionNode(Nodes, _World.SelectedObject);
    if (Node && !Node->Selectable) Node = World::FindSelectionNode(Nodes, Node->Parent);
    if (!Node) return std::nullopt;
    auto Id = Node->Id;
    glm::dvec3 Position = Node->Motion.PositionMeters;
    if (_World.Catalog && (_World.Catalog->Find(Id) || _World.Catalog->FindSystem(Id)))
    {
        auto Observed = _World.Catalog->Observed(Id, _World.Scene.GlobalOrigin().Offset(Camera));
        if (!Observed.Ready) return std::nullopt;
        Position = Observed.Position.RelativeTo(_World.Scene.GlobalOrigin());
    }
    if (glm::distance(Position, Camera) == 0.0) return std::nullopt;
    glm::dmat4 Frame(_World.Gpu.CameraFrame);
    if (std::abs(glm::determinant(Frame)) < 1e-20) return std::nullopt;
    glm::dvec4 Local = glm::inverse(Frame) * glm::dvec4(-glm::normalize(Position - Camera), 1.0);
    double Scale = _World.Gpu.CausalSign < 0 ? Local.x : Local.w;
    if (std::abs(Scale) < 1e-12) return std::nullopt;
    glm::dvec3 Direction(-Local.y, -Local.z, _World.Gpu.CausalSign < 0 ? -Local.w : -Local.x);
    Direction /= Scale;
    if (!(Direction.z < 0.0)) return std::nullopt;
    double Tangent = std::tan(0.5 * _World.Gpu.FovRadians);
    glm::dvec2 Screen;
    if (_World.Gpu.CausalSign < 0)
        Screen = -glm::dvec2(Direction) / (Direction.z * Tangent);
    else
    {
        double Radius = glm::length(glm::dvec2(Direction));
        Screen = Radius > 1e-12 ? glm::dvec2(Direction) * std::asinh(Radius / -Direction.z)
            / (Radius * std::asinh(Tangent)) : glm::dvec2(0.0);
    }
    ImVec2 Size(_World.Gpu.Resolution.x, _World.Gpu.Resolution.y);
    Screen.x *= double(Size.y) / Size.x;
    if (!std::isfinite(Screen.x) || !std::isfinite(Screen.y) || std::abs(Screen.x) > 1.0 || std::abs(Screen.y) > 1.0) return std::nullopt;
    float Radius = float(Node->RadiusMeters / glm::distance(Position, Camera) / (2.0 * Tangent));
    return glm::vec3(float((Screen.x + 1.0) * 0.5), float((1.0 - Screen.y) * 0.5),
        std::clamp(Radius, 2.0f / Size.y, 0.4f));
}

void FApplication::DrawWorldSelection(ImDrawList* DrawList) const
{
    auto Projection = ProjectWorldSelection();
    if (!Projection) return;
    ImVec2 Size = ImGui::GetIO().DisplaySize;
    ImVec2 Center(Projection->x * Size.x, Projection->y * Size.y);
    ImU32 Color = ImGui::ColorConvertFloat4ToU32(System::UI::UIContext::Get().m_theme.color_accent);
    DrawList->AddQuad(ImVec2(Center.x, Center.y - 12.0f), ImVec2(Center.x + 12.0f, Center.y),
        ImVec2(Center.x, Center.y + 12.0f), ImVec2(Center.x - 12.0f, Center.y), Color, 1.5f);
}

std::optional<World::FSelectionNode> FApplication::InspectedWorldObject() const
{
    if (!_World.Enabled) return std::nullopt;
    auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds, _World.InspectedObject);
    const auto* Node = World::FindSelectionNode(Nodes, _World.InspectedObject);
    // 合并后保留信息框，但将已不存在的成员归到实际遗迹。
    if (Node && !Node->Selectable) Node = World::FindSelectionNode(Nodes, Node->Parent);
    return Node ? std::optional(*Node) : std::nullopt;
}

bool FApplication::CanUseWorldReference() const
{
    return _World.Enabled && !_bGeodesicMode && !_FreeCamera->GetCameraMode();
}

void FApplication::UseInspectedWorldReference()
{
    if (!CanUseWorldReference()) return;
    if (auto Node = InspectedWorldObject()) SetWorldReference(Node->Id);
}

const FBlackHoleArgs& FApplication::WorldMaterialArguments(World::FObjectId Id) const
{
    if (auto It = _World.CatalogMaterialOverrides.find(Id); It != _World.CatalogMaterialOverrides.end()) return It->second;
    // 兼容旧快照的四项材质表；新编辑写入按对象标识索引的公共表。
    if (Id >= World::FlybyId && Id <= World::PairId && _World.MaterialOverrides[Id - 1])
        return *_World.MaterialOverrides[Id - 1];
    return _Settings.BlackHoleArgs;
}

void FApplication::SynchronizeWorldMaterials()
{
    if (!_World.Catalog) return;
    // 旧快照的四槽参数只在初始化/恢复时适配；运行时统一读目录材质。
    for (World::FObjectId Id = World::FlybyId; Id <= World::PairId; ++Id)
        if (_World.MaterialOverrides[Id - 1] && !_World.CatalogMaterialOverrides.contains(Id))
            _World.Catalog->SetMaterial(Id, CatalogMaterial(*_World.MaterialOverrides[Id - 1]));
    for (const auto& [Id, Args] : _World.CatalogMaterialOverrides)
        _World.Catalog->SetMaterial(Id, CatalogMaterial(Args));
}

double FApplication::WorldMaterialBoundary() const
{
    double Radius = SingleMaterialBoundary(_Settings.BlackHoleArgs);
    for (World::FObjectId Id = World::FlybyId; Id <= World::PairId; ++Id)
        Radius = std::max(Radius, SingleMaterialBoundary(WorldMaterialArguments(Id)));
    for (const auto& [Id, Args] : _World.CatalogMaterialOverrides)
        Radius = std::max(Radius, SingleMaterialBoundary(Args));
    return Radius;
}

std::vector<World::FEditableParameter> FApplication::WorldObjectParameters(World::FObjectId Id) const
{
    auto Parameters = _World.Scene.EditableParameters(Id);
    if (_BlackHoleDemo && _DemoBinary)
    {
        // 共用时空阶段只计算光路。成员分开时菜单调节共用的盘参数，选中成员可单独设置。
        bool HasMaterial = std::any_of(_World.Gpu.Domains.begin(), _World.Gpu.Domains.end(), [&](const auto& Domain) {
            return Domain.Active && Domain.Motion != World::EDomainMotion::Binary
                && (Id == _World.Scene.ActiveBlackHole() || World::FObjectId(Domain.Reserved) == Id);
        });
        if (!HasMaterial) return Parameters;
    }
    const auto* Star = _World.Catalog ? _World.Catalog->Find(Id) : nullptr;
    if (Star && !_World.Catalog->JointOrbit(Id))
    {
        bool Planet = Star->Appearance == World::EStellarAppearance::Planet;
        Parameters.push_back({"mass", Planet ? "质量（地球质量）" : "质量（太阳质量）",
            Star->MassKg / double(Planet ? kEarthMass : kSolarMass), Planet ? 1e-12 : 0.001,
            Planet ? 1e6 : 1e11, true});
        if (Star->Appearance == World::EStellarAppearance::BlackHole)
            Parameters.push_back({"spin", "无量纲自旋 a*", Star->Spin, -4.0, 4.0});
        else
        {
            Parameters.push_back({"radius", "半径（m）", Star->RadiusMeters, 1.0, 1e14, true});
            Parameters.push_back({"temperature", Planet ? "平衡温度（K）" : "有效温度（K）",
                Star->Temperature, Planet ? 1.0 : 100.0, 1e8, true});
            if (Star->Appearance == World::EStellarAppearance::NeutronStar)
                Parameters.push_back({"spin", "无量纲自旋 a*", Star->KerrSpin, -4.0, 4.0});
            if (Star->Appearance == World::EStellarAppearance::Disk && Star->EvolutionPhase == 0)
                Parameters.push_back({"spin", "自转周期（s）", Star->Spin, 1e-5, 1e9, true});
            if (Star->Appearance == World::EStellarAppearance::Disk && Star->EvolutionPhase == 0)
                Parameters.push_back({"metallicity", "金属丰度 [Fe/H]", Star->FeH, -4.0, 1.0});
        }
    }
    if ((Star && World::HasCompactSpacetime(Star->Appearance))
        || (_World.Catalog && _World.Catalog->JointOrbit(Id))
        || (!Star && [&] {
            auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds, Id);
            const auto* Node = World::FindSelectionNode(Nodes, Id);
            return Node && (Node->Kind == World::EObjectKind::SingleBlackHole || Node->Kind == World::EObjectKind::BinaryBlackHole);
        }()))
    {
        const auto& Args = WorldMaterialArguments(Id);
        for (const auto& Control : MaterialControls)
            Parameters.push_back({Control.Key, Control.Label, Args.*Control.Field, Control.Minimum, Control.Maximum,
                false, Control.ClampInput});
    }
    return Parameters;
}

void FApplication::SetWorldObjectParameter(World::FObjectId Id, const std::string& Key, double Value)
{
    if (!_World.Enabled || !std::isfinite(Value)) return;
    const auto* Star = _World.Catalog ? _World.Catalog->Find(Id) : nullptr;
    bool JointPhysical = _World.Catalog && _World.Catalog->JointOrbit(Id);
    bool CatalogPhysical = Star && !JointPhysical && (Key == "mass" || Key == "radius" || Key == "temperature" || Key == "spin" || Key == "metallicity");
    bool Changed = false;
    if (CatalogPhysical)
    {
        auto Parameters = WorldObjectParameters(Id);
        auto Entry = std::find_if(Parameters.begin(), Parameters.end(), [&](const auto& P) { return P.Key == Key; });
        if (Entry == Parameters.end()) return;
        Value = std::clamp(Value, Entry->Minimum, Entry->Maximum);
        auto Updated = *Star;
        if (Key == "mass") Updated.MassKg = Value * double(Star->Appearance == World::EStellarAppearance::Planet ? kEarthMass : kSolarMass);
        if (Key == "radius") Updated.RadiusMeters = Value;
        if (Key == "temperature") Updated.Temperature = float(Value);
        if (Key == "spin")
        {
            if (Star->Appearance == World::EStellarAppearance::NeutronStar) Updated.KerrSpin = float(Value);
            else Updated.Spin = float(Value);
        }
        if (Key == "metallicity") Updated.FeH = float(Value);
        double MaterialSeconds = (_World.Clock - _World.MaterialEpoch).ToDouble();
        Changed = _World.Catalog->UpdateStar(Updated, MaterialSeconds);
        if (Changed && Id == _World.Scene.ActiveBlackHole())
        {
            _World.Scene.SetCatalog(_World.Catalog.get(), _World.Scene.GlobalOrigin(), Id);
        }
    }
    else if (!Star || JointPhysical) Changed = _World.Scene.SetParameter(Id, Key, Value);
    if (Changed)
    {
        for (const auto& Parameter : WorldObjectParameters(Id))
            if (Parameter.Key == Key && !Parameter.Choices.empty()) ++_World.InspectionRevision;
        // 场源修改后重新建立观者标架，不沿用旧度规的测地状态。
        _bGeodesicMode = false;
        _World.FreeFrame.Initialized = false;
    }
    else if (JointPhysical || (Star && World::HasCompactSpacetime(Star->Appearance))
        || (!Star && [&] {
            auto Nodes = _World.Scene.SelectionNodes(_World.TimeSeconds, _World.TimeSeconds, Id);
            const auto* Node = World::FindSelectionNode(Nodes, Id);
            return Node && (Node->Kind == World::EObjectKind::SingleBlackHole || Node->Kind == World::EObjectKind::BinaryBlackHole);
        }()))
    {
        for (const auto& Control : MaterialControls)
        {
            if (Key != Control.Key) continue;
            float Accepted = float(Control.ClampInput ? std::clamp(Value, Control.Minimum, Control.Maximum) : Value);
            if (_BlackHoleDemo && _DemoBinary && Id == _World.Scene.ActiveBlackHole())
                _Settings.BlackHoleArgs.*Control.Field = Accepted;
            else
            {
                auto& Override = _World.CatalogMaterialOverrides.try_emplace(Id, WorldMaterialArguments(Id)).first->second;
                Override.*Control.Field = Accepted;
                if (_World.Catalog) _World.Catalog->SetMaterial(Id, CatalogMaterial(Override));
            }
            Changed = true;
            break;
        }
    }
    if (Changed && _Renderer) _Renderer->ResetHistory();
}

std::optional<World::FWorldObject> FApplication::SingleCameraObject() const
{
    if (!_World.Enabled || (_BlackHoleDemo ? _DemoBinary : _World.SingleCameraId == World::NoObject))
        return std::nullopt;
    auto Snapshot = _World.Scene.Evaluate(_World.TimeSeconds, _World.TimeSeconds);
    for (const auto& Object : Snapshot.Objects)
        if (Object.Kind == World::EObjectKind::SingleBlackHole && !Object.BinaryMember && Object.Mass != 0.0
            && (_BlackHoleDemo || Object.Id == _World.SingleCameraId))
            return Object;
    return std::nullopt;
}

std::optional<FApplication::FSingleCameraFrame> FApplication::SingleCameraFrame() const
{
    auto Hole = SingleCameraObject();
    if (!Hole) return std::nullopt;
    FSingleCameraFrame View;
    View.Chart.Reference = {Hole->Motion.PositionMeters, _World.TimeSeconds};
    View.Chart.VelocityMetersPerSecond = Hole->Motion.VelocityMetersPerSecond;
    auto Up = Hole->WorldFromLocal * glm::dvec3(0, 1, 0);
    if (_World.Catalog)
        if (const auto* Star = _World.Catalog->Find(Hole->Id)) Up = glm::dvec3(Star->SpinAxis);
    if (glm::dot(Hole->Spin, Hole->Spin) > 0.0)
        Up = glm::dot(Hole->Spin, Up) < 0.0 ? -Hole->Spin : Hole->Spin;
    Up = glm::normalize(Up);
    auto Reference = std::abs(Up.x) < 0.9 ? glm::dvec3(1, 0, 0) : glm::dvec3(0, 0, 1);
    auto Right = glm::normalize(Reference - glm::dot(Reference, Up) * Up);
    // 与 SingleRayOrientation 相同的有向自旋轴，保留反向自旋的符号。
    View.Chart.WorldFromLocal = glm::quat_cast(glm::dmat3(Right, Up, glm::cross(Right, Up)));
    View.Chart.LengthUnitMeters = std::abs(Hole->LengthUnitMeters);
    View.A = glm::dot(Hole->Spin, Up) / (2.0 * std::abs(Hole->Mass));
    View.Q2 = Hole->ChargeSquared() / (4.0 * Hole->Mass * Hole->Mass);
    View.Sheet = _Geodesic.UniverseSign;
    View.Separated = Hole->Method == World::SeparatedMethod;
    View.FadeRadius = std::max(501.0, _World.Scene.GetParameters().FadeRadiusRs);
    View.Extended = _BlackHoleDemo ? _Settings.BlackHoleArgs.Whitehole != 0 : (Hole->Content & 2) != 0;
    auto Beta = View.Chart.VelocityMetersPerSecond / World::SpeedOfLight;
    double Seconds = _World.Catalog ? (_World.Clock - _World.MaterialEpoch).ToDouble() : _World.TimeSeconds;
    View.TimeOffset = Seconds * std::sqrt(1.0 - glm::dot(Beta, Beta))
        * World::SpeedOfLight / View.Chart.LengthUnitMeters;
    return View;
}

double FApplication::FSingleCameraFrame::OpticalFactor(const FKerrPoint& Point) const
{
    double F = (Point.R - Q2) / Point.Sigma;
    return F * World::SingleRadialFade(std::abs(Point.R), FadeRadius).x;
}

// 测地相机使用完整KN，光线用正r外边界作两张KS图的公共零点。
// Outgoing图的积分常数相差KN原函数在100Rs的值和外层的积分。只平移时间、旋转方位角。
// 输入测地相机事件和四根标架轴，ToOptical为false时作逆变换。
void FApplication::FSingleCameraFrame::ChangeOutgoingOrigin(glm::dvec4& Event, glm::dmat4& Frame, bool ToOptical) const
{
    const double X = 100.0 - 0.5;
    double D = 0.25 - A * A - Q2;
    double H = std::sqrt(std::abs(D));
    double Integral = -1.0 / X;
    if (D > 0.0)
        Integral = std::log(std::abs((X - H) / (X + H))) / (2.0 * H);
    else if (D < 0.0)
        Integral = NakedKerrPhaseIntegral(X, H);

    // 裸奇点相机的时间原函数用atan((r-M)/H)，方位角原函数在正无穷处为零。
    double TimeIntegral = D < 0.0 ? std::atan(X / H) / H : Integral;
    glm::dvec2 Shift = World::SingleFarShift(100.0, FadeRadius, 1.0, 0.5, A, Q2, FadeRadius);
    Shift.x += std::log(std::abs(X * X - D)) + (1.0 - 2.0 * Q2) * TimeIntegral;
    Shift.y += 2.0 * (A * Integral + std::atan2(A, 100.0));
    if (!ToOptical) Shift = -Shift;

    auto Rotation = glm::angleAxis(Shift.y, glm::dvec3(0.0, 1.0, 0.0));
    Event = glm::dvec4(Rotation * glm::dvec3(Event), Event.w + Shift.x);
    Frame = glm::mat4_cast(Rotation) * Frame;
}

World::FWorldObserver FApplication::ReadCameraGeodesic(const FSingleCameraFrame* Single, glm::dvec4* OpticalEvent) const
{
    if (!Single) return World::ReadWorldGeodesic(_Geodesic, _World.Scene);
    World::FLocalObserver Local;
    Local.Event = glm::dvec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2],
                            _Geodesic.State[3]);
    Local.Carrier = _Geodesic.KerrCameraBaseFrame(Single->A, Single->Q2);
    if (_Geodesic.IsOutgoing) Single->ChangeOutgoingOrigin(Local.Event, Local.Carrier, true);
    if (OpticalEvent) *OpticalEvent = Local.Event;
    Local.Event.w -= Single->TimeOffset;
    Local.Frame = _Geodesic.OpticalFrame(Local.Carrier);
    Local.OpticalScale = _Geodesic.OpticalScale();
    Local.CausalSign = _Geodesic.UsesSpacelikeView() ? 1 : -1;
    if (Local.CausalSign > 0) std::swap(Local.Carrier[0], Local.Carrier[3]);
    Local.HasCarrier = true;
    return World::ToWorldObserver(Single->Chart, Local);
}

void FApplication::AdvanceSingleUniverse(int Offset)
{
    if (Offset == 0) return;
    auto& Number = _Settings.BlackHoleArgs.InWhichUniverse;
    // 游戏中只有真实的零号出口允许重新查询原世界。三色循环留给天空采样。
    Number = _BlackHoleDemo ? ((Number + Offset) % 3 + 3) % 3 : Number + Offset;
    _Settings.BlackHoleArgs.BlendWeight = 1.0f;
}

void FApplication::UpdateSingleBranch(const FSingleCameraFrame& Single, const glm::dvec4& Event)
{
    bool Static = _FreeCamera->GetCameraMode() || !_World.FollowVelocity;
    if (Static) _Geodesic.IsOutgoing = false;
    if (!_World.FreeFrame.Initialized) return;
    auto Previous = Single.Chart.ToLocalEvent(_World.Observer.Event);
    if (glm::dvec3(Previous) == glm::dvec3(Event)) return;
    int Offset = _Geodesic.AdvanceNavigation(Previous, Event, Single.A, Single.Q2, Static);
    if (Single.Extended) AdvanceSingleUniverse(Offset);
}

void FApplication::ResetSingleBranch()
{
    _World.FreeFrame.Initialized = false;
    _Geodesic.UniverseSign = 1.0;
    _Geodesic.UniverseOffset = 0;
    _Geodesic.IsOutgoing = false;
    _Geodesic.StopAtInnerHorizon = false;
    _Geodesic.ReachedInnerHorizon = false;
    _Settings.BlackHoleArgs.InWhichUniverse = 0;
}

void FApplication::UpdateSingleCameraDomain(const World::FWorldSceneCpu& Parameters)
{
    if (_BlackHoleDemo) return;
    // 相机离开原世界后，原世界同坐标的天体不能接管其局部坐标图。
    if (_World.SingleCameraId != World::NoObject &&
        (_Geodesic.UniverseSign < 0.0 || _Settings.BlackHoleArgs.InWhichUniverse != 0)) return;
    auto Id = World::NoObject;
    if (Parameters.CameraDomain != 0)
    {
        const auto& Domain = Parameters.Domains[Parameters.CameraDomain - 1];
        if (Domain.Motion == World::EDomainMotion::Inertial && Domain.Mass > 0.0)
        {
            Id = World::FObjectId(Domain.Reserved);
            if (_World.Catalog)
                if (const auto* Star = _World.Catalog->Find(Id);
                    Star && Star->Appearance != World::EStellarAppearance::BlackHole) Id = World::NoObject;
        }
    }
    if (Id == _World.SingleCameraId) return;

    // 在淡出边界成套迁移事件和四根标架轴。直接换基，保留测地参数、推力和镜头状态。
    World::FWorldObserver Base;
    if (_bGeodesicMode)
    {
        glm::dmat4 Frame;
        for (int I = 0; I < 4; ++I)
            for (int J = 0; J < 4; ++J) Frame[I][J] = _Geodesic.State[4 + 4 * I + J];
        if (auto Previous = SingleCameraFrame())
        {
            World::FLocalObserver Rest;
            Rest.Event = glm::dvec4(_Geodesic.State[0], _Geodesic.State[1], _Geodesic.State[2],
                                    _Geodesic.State[3] - Previous->TimeOffset);
            auto Point = KerrPoint(glm::dvec3(Rest.Event), Previous->A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            Rest.Frame = Point.ChangeFactor((Point.R - Previous->Q2) / Point.Sigma) * Frame;
            if (_Geodesic.IsOutgoing) Previous->ChangeOutgoingOrigin(Rest.Event, Rest.Frame, true);
            Base = World::ToWorldObserver(Previous->Chart, Rest);
            _Geodesic.UnadvancedTime *= Previous->Chart.LengthUnitMeters / _World.Scene.GetParameters().HoleRadiusMeters;
        }
        else
        {
            Base = World::ReadWorldGeodesic(_Geodesic, _World.Scene);
            Base.Frame = Frame;
        }
    }
    _World.SingleCameraId = Id;
    if (Id != World::NoObject) _Geodesic.Geometry = {};
    ResetSingleBranch();
    if (!_bGeodesicMode) return;

    const auto& P = _World.Scene.GetParameters();
    glm::dvec4 X((Base.Event.PositionMeters - P.OriginMeters) / P.HoleRadiusMeters,
                 (Base.Event.TimeSeconds - P.EpochSeconds) / _World.Scene.TimeUnitSeconds());
    auto Frame = Base.Frame;
    if (auto Next = SingleCameraFrame())
    {
        auto Rest = World::ToLocalObserver(Next->Chart, Base);
        X = Rest.Event;
        X.w += Next->TimeOffset;
        _Geodesic.IsOutgoing = true; // 世界度规使用 outgoing KS。
        auto Point = KerrPoint(glm::dvec3(X), Next->A, 1.0, true);
        double Difference = Next->OpticalFactor(Point) - (Point.R - Next->Q2) / Point.Sigma;
        Frame = Point.ChangeFactor(Difference) * Rest.Frame;
        Next->ChangeOutgoingOrigin(X, Frame, false);
        _Geodesic.UnadvancedTime *= P.HoleRadiusMeters / Next->Chart.LengthUnitMeters;
    }
    for (int I = 0; I < 4; ++I)
    {
        _Geodesic.State[I] = X[I];
        for (int J = 0; J < 4; ++J) _Geodesic.State[4 + 4 * I + J] = Frame[I][J];
    }
    if (Id == World::NoObject)
        World::ConfigureWorldGeometry(_Geodesic, World::MakeCpuScene(_World.Scene, Base, _World.TimeSeconds));
}

void FApplication::InitializeDemoScene()
{
    _World.Enabled = true;
    InitializeBlackHoleParameters(1.0f);
    _Settings.BlackHoleArgs.Prepass = 1;
    if (!_DemoBinary) _Settings.BlackHoleArgs.HeatHaze = 0.2f;
    _Settings.BlackHoleArgs.BlackbodyIntensityExponent = 1.0f;
    _Settings.BlackHoleArgs.InterRadiusRs = 2.0f;
    _Settings.BlackHoleArgs.OuterRadiusRs = 16.0f;
    _Settings.BlackHoleArgs.AccretionRate = 0.0001f;
    _Settings.BlackHoleArgs.ThinRs = 0.5f;
    _Settings.BlackHoleArgs.Hopper = 0.0f;
    _World.Catalog = std::make_unique<World::FStellarCatalog>();
    World::FWorldScene Source;
    Source.SetShowcase({}, _DemoBinary, 0.0, 1e8);
    auto Definitions = Source.DescribeObjects();
    std::erase_if(Definitions, [](const auto& D) {
        return D.Object.Kind != World::EObjectKind::BinaryBlackHole
            && (D.Object.Kind != World::EObjectKind::SingleBlackHole || D.Object.Mass == 0.0);
    });
    World::AppendSceneObjects(*_World.Catalog, Definitions, {}, _World.Epoch);
    auto Target = _DemoBinary ? World::PairId : World::FlybyId;
    _World.Catalog->SetDefaultMaterial(CatalogMaterial(_Settings.BlackHoleArgs),
        _Settings.BlackHoleArgs.BlackbodyIntensityExponent, DenseSurfaceSettings(_Settings.BlackHoleArgs));
    _World.Scene.SetCatalog(_World.Catalog.get(), {}, Target);
    if (!_DemoBinary)
    {
        // 单洞演示可指定初始算法，运行中仍可用滑条切换。
#ifdef NPGS_SINGLE_FILE_DEMO
        const char* Method = std::getenv("NPGS_SINGLE_METHOD");
#else
        const char* Method = std::getenv("NPGS_WORLD_SINGLE_METHOD");
#endif
        if (Method && std::string_view(Method) == "hamilton")
            _World.Scene.SetSinglePolicy(Target, World::HamiltonMethod, _World.Catalog->CompactPolicy(Target).y);
        if (const char* Grid = std::getenv("NPGS_WORLD_GRID"))
            _Settings.BlackHoleArgs.Grid = std::clamp(std::atoi(Grid), 0, 1);
    }
    _World.Scene.SetMaterialBoundary(WorldMaterialBoundary());
    _World.SelectedObject = Target;
    _World.PlaybackRate = 20.0 * _World.Scene.TimeUnitSeconds();
    _World.Paused = std::getenv("NPGS_WORLD_SMOKE") != nullptr;
    UpdateWorldObservation();
    _FreeCamera->SetMovementSpeed(10.0f);
    if (!_DemoBinary)
    {
        _Geodesic.Geometry = {};
        _Geodesic.UniverseOffset = 0;
    }
    SetWorldView(Target, 40.0);
    if (_DemoBackground == 2 && !_DemoSky)
    {
        World::FStellarCatalog Background;
        Background.Generate();
        _DemoSky = Background.MakeFixedSky(Background.InitialBlackHole().Position);
    }
    std::cout << "BLACK_HOLE_DEMO binary=" << _DemoBinary << " background=" << _DemoBackground
        << " bodies=" << _World.Catalog->Stars().size() << std::endl;
}

void FApplication::InitializeWorldScene()
{
    _World.Enabled = std::getenv("NPGS_LEGACY_SCENE") == nullptr;
    if (!_World.Enabled) return;
    _Settings.BlackHoleArgs.Prepass = 1;
    // 世界模式不经过旧单洞初始化；喷流频移上限不能保留为零。
    _Settings.BlackHoleArgs.HeatHaze = 0.2f;
    _Settings.BlackHoleArgs.JetRedShiftIntensityExponent = 4.0f;
    _Settings.BlackHoleArgs.JetShiftMax = 3.0f;
    _Settings.BlackHoleArgs.JetBrightmut = 1.0f;
    _Settings.BlackHoleArgs.JetSaturation = 0.0f;
    // 预设只指定对象数据；未覆盖的对象使用同一世界默认材质。
    for (auto& Override : _World.MaterialOverrides) Override = _Settings.BlackHoleArgs;
    auto& FlybyDisk = _World.MaterialOverrides[World::FlybyId - 1];
    FlybyDisk->ThinRs = 0.5f;
    FlybyDisk->Hopper = 0.0f;
    FlybyDisk->InterRadiusRs = 2.0f;
    FlybyDisk->OuterRadiusRs = 16.0f;
    FlybyDisk->AccretionRate = 0.0001f;
    // 世界入口不运行旧单洞初始化，显式给测试盘设置常规发射和消光参数。
    FlybyDisk->Mu = 1.0f;
    FlybyDisk->Brightmut = 1.0f;
    FlybyDisk->Darkmut = 1.0f;
    FlybyDisk->Saturation = 0.5f;
    FlybyDisk->Reddening = 0.3f;
    FlybyDisk->RedShiftColorExponent = 1.0f;
    FlybyDisk->RedShiftIntensityExponent = 4.0f;
    _Settings.BlackHoleArgs = *FlybyDisk;
    _Settings.BlackHoleArgs.BlackbodyIntensityExponent = 1.0f;
    const bool ProfileVolume = std::getenv("NPGS_WORLD_PROFILE") && std::getenv("NPGS_WORLD_PROFILE_VOLUME");
    if (ProfileVolume)
    {
        // 性能场景显式启用完整盘/喷流；日常测试页面默认参数不变。
        InitializeBlackHoleParameters(1.0f);
        _Settings.BlackHoleArgs.InterRadiusRs = 3.0f;
        _Settings.BlackHoleArgs.OuterRadiusRs = 65.0f;
        _Settings.BlackHoleArgs.AccretionRate = 1.0f;
        _Settings.BlackHoleArgs.JetBrightmut = 1.0f;
    }
    _World.Scene.SetMaterialBoundary(WorldMaterialBoundary());
    _World.Scene.SetSurfaceTestEnabled(std::getenv("NPGS_WORLD_SURFACES") != nullptr);
    // 沿用分离变量回归场景的材质和延拓开关。
    if (const char* Method = std::getenv("NPGS_WORLD_SINGLE_METHOD");
        Method && std::string_view(Method) == "separated")
    {
        int Content = std::getenv("NPGS_WORLD_SINGLE_EXTENSION") ? 2 : 0;
        if (ProfileVolume) Content |= 1;
        _World.Scene.SetSinglePolicy(World::FlybyId, World::SeparatedMethod, Content);
        _World.Scene.SetSinglePolicy(World::PairId, World::SeparatedMethod, Content);
    }
    if (const char* Grid = std::getenv("NPGS_WORLD_GRID"))
        _Settings.BlackHoleArgs.Grid = std::clamp(std::atoi(Grid), 0, 1);
    // 旧回归场景由环境变量启用；默认数据来自演示目录。
    if (!std::getenv("NPGS_WORLD_TEST_SCENE") &&
        (!std::getenv("NPGS_WORLD_SMOKE") || std::getenv("NPGS_CATALOG_SMOKE")
            || std::getenv("NPGS_GEODESIC_SMOKE")))
    {
        _World.Catalog = std::make_unique<World::FStellarCatalog>();
        try { _World.Catalog->Generate(); }
        catch (const std::exception& Error)
        {
            std::cerr << "STELLAR_CATALOG failed: " << Error.what() << std::endl;
            throw;
        }
        _World.ShowcaseSites = World::FindShowcaseSites(*_World.Catalog, WorldMaterialBoundary(),
            9 + World::ConicExamples.size());
        std::vector<World::FCatalogStar> Candidates;
        for (const auto& Star : _World.Catalog->Stars())
            if (Star.Appearance == World::EStellarAppearance::Disk && Star.EvolutionPhase == 0)
                Candidates.push_back(Star);
        std::sort(Candidates.begin(), Candidates.end(), [](const auto& A, const auto& B) {
            return std::abs(A.Temperature - 5772.0f) < std::abs(B.Temperature - 5772.0f);
        });
        auto SourceIds = _World.Catalog->AllocateObjectIds(_World.ShowcaseStars.size());
        std::vector<World::FCatalogStar> Added;
        for (unsigned I = 0; I < _World.ShowcaseStars.size(); ++I)
        {
            auto Star = Candidates.at(I % Candidates.size());
            Star.Id = _World.ShowcaseStars[I] = SourceIds[I];
            Star.System = Star.ParentId = Star.Motion = 0;
            Star.OrbitBound = Star.PlanetaryBound = 0.0;
            double Diameter = glm::radians((I & 1u) ? 90.0 : 0.5);
            glm::dvec3 Camera = 40.0 * 1e5 * glm::normalize(glm::dvec3(0.0, 0.3, 1.0));
            glm::dvec3 Direction = glm::normalize(glm::dvec3(0.35, -0.3, -1.0));
            Star.Position = _World.ShowcaseSites[5 + I].Center.Offset(Camera
                + Star.RadiusMeters / std::sin(0.5 * Diameter) * Direction);
            Added.push_back(Star);
        }
        _World.Catalog->AddStars(Added);
        _World.Catalog->SetDefaultMaterial(CatalogMaterial(WorldMaterialArguments(World::NoObject)),
            _Settings.BlackHoleArgs.BlackbodyIntensityExponent,
            DenseSurfaceSettings(_Settings.BlackHoleArgs));
        // 示例追加可能扩容目录；跨追加只保留值，不持有目录行引用。
        const auto Hole = _World.Catalog->InitialBlackHole();
        _World.Scene.SetCatalog(_World.Catalog.get(), Hole.Position, Hole.Id);
        _World.SelectedObject = Hole.Id;
        // 宇宙年代与局部积分时刻分离，绝不把大年代转换成积分器的 double。
        auto Year = World::FDuration::FromInteger(World::JulianYearSeconds);
        std::uint64_t Years = std::getenv("NPGS_TRILLION_YEAR") ? 1000000000000ull : 13800000000ull;
        World::FDuration Age;
        while (Years != 0)
        {
            if (Years & 1) Age += Year;
            Years >>= 1;
            if (Years != 0) Year += Year;
        }
        _World.Epoch = {Age};
        _World.MaterialEpoch = _World.Epoch;
        _World.Clock = _World.Epoch;
        InitializeShowcaseObjects();
        UpdateWorldObservation();
        _World.PlaybackRate = 1.0;
        _FreeCamera->SetMovementSpeed(10.0f);
        SetWorldView(Hole.Id, 40.0);
        if (std::getenv("NPGS_WORLD_SMOKE")) _World.Paused = true;
        if (std::getenv("NPGS_VISIBILITY_SMOKE"))
            SetWorldView(Hole.Id, 100000.0 * World::LightYearMeters / _World.Scene.GetParameters().HoleRadiusMeters);
        if (std::getenv("NPGS_GIANT_DISTANCE_SMOKE"))
        {
            const World::FCatalogStar* Giant = nullptr;
            for (const auto& Star : _World.Catalog->Stars())
                if (Star.Appearance == World::EStellarAppearance::Giant
                    && (!Giant || Star.VisualIntensity > Giant->VisualIntensity)) Giant = &Star;
            if (!Giant || Giant->Appearance != World::EStellarAppearance::Giant)
                throw std::runtime_error("Giant distance check requires a giant in the loaded catalog");
            SetWorldView(Giant->Id, 8.0 * Giant->RadiusMeters / _World.Scene.GetParameters().HoleRadiusMeters);
        }
        if (const char* Showcase = std::getenv("NPGS_WORLD_SHOWCASE"); Showcase && !_bGeodesicMode)
        {
            SetWorldShowcase(unsigned(std::atoi(Showcase)));
            SetWorldView(_World.SelectedObject, 40.0);
        }
        if (std::getenv("NPGS_SKY_SMOKE"))
            if (const char* Radius = std::getenv("NPGS_SKY_TEST_DISTANCE_RS"))
                SetWorldView(_World.SelectedObject, std::stod(Radius));
        if (std::getenv("NPGS_CATALOG_CLOCK"))
        {
            _World.TimeSeconds = 4095.999;
            _World.Clock = _World.Epoch + World::FDuration::FromDouble(_World.TimeSeconds);
            _World.PlaybackRate = 1.0;
            _World.Paused = false;
        }
        return;
    }
    _World.PlaybackRate = 20.0 * _World.Scene.TimeUnitSeconds();
    _FreeCamera->SetMovementSpeed(10.0f); // 世界导航的局部长度单位为参考 Rs。
    SetWorldView(World::PairId, 40.0);
    if (std::getenv("NPGS_WORLD_SMOKE")) _World.Paused = true;
    if (std::getenv("NPGS_ORBIT_SMOKE"))
    {
        _World.Scene.SetSurfaceTestEnabled(true);
        _World.Paused = false;
        SetWorldView(World::FlybyId, 40.0);
        _FreeCamera->TeleportOrbit(45.0f, 65.0f);
    }
    if (std::getenv("NPGS_OBSERVER_SMOKE"))
    {
        _World.Paused = false;
        _World.PlaybackRate = 1.0;
        _FreeCamera->SetCameraMode(false);
        SetWorldReference(World::NoObject);
    }
    if (std::getenv("NPGS_FREE_NAVIGATION_SMOKE"))
    {
        _World.Paused = false;
        _World.PlaybackRate = 1.0;
        _World.FollowVelocity = true;
        _World.OrbitCoordinates = false;
        _World.CameraOriginMeters = _World.Scene.GetParameters().OriginMeters
            + _World.Scene.GetParameters().HoleRadiusMeters * glm::dvec3(10000,10000,10000);
        _FreeCamera->SetCameraMode(false);
        _FreeCamera->SetCameraVector(System::Spatial::FCamera::EVectorType::kPosition, glm::vec3(0));
        _FreeCamera->SetOrientation(glm::quat(1,0,0,0));
        SetWorldReference(World::NoObject);
    }
}

void FApplication::InitializeShowcaseObjects()
{
    if (!_World.Catalog || !_World.WorldBookmarks.empty()) return;
    const char* Names[] = {"单洞 · 满月大小巨星", "单洞 · 90° 巨星", "双洞 · 满月大小巨星",
        "双洞 · 90° 巨星", "双洞 · 普通星空", "单洞 · 满月大小恒星", "单洞 · 90° 恒星",
        "双洞 · 满月大小恒星", "双洞 · 90° 恒星"};
    constexpr unsigned BaseCount = std::size(Names);
    if (_World.ShowcaseSites.empty())
        _World.ShowcaseSites = World::FindShowcaseSites(*_World.Catalog, WorldMaterialBoundary(),
            BaseCount + World::ConicExamples.size());
    _World.WorldBookmarks.clear();
    for (unsigned Index = 0; Index < _World.ShowcaseSites.size(); ++Index)
    {
        bool Conic = Index >= BaseCount;
        const auto* Orbit = Conic ? &World::ConicExamples[Index - BaseCount] : nullptr;
        bool Ordinary = Index >= 5 && !Conic;
        bool Binary = Conic || (Ordinary ? Index >= 7 : Index >= 2);
        unsigned Variant = Ordinary ? Index - 5 : Index;
        double Diameter = Conic || Index == 4 || Ordinary ? 0.0
            : (Variant & 1u) ? glm::radians(90.0) : glm::radians(0.5);
        World::FWorldScene Source;
        Source.SetShowcase(_World.ShowcaseSites[Index].Center, Binary, Diameter, Ordinary ? 1e5 : 1e8, Orbit);
        auto Definitions = Source.DescribeObjects();
        std::erase_if(Definitions, [](const auto& D) {
            return D.Motion != World::EObjectMotion::Binary
                && D.Object.Kind == World::EObjectKind::SingleBlackHole && D.Object.Mass == 0.0;
        });
        std::unordered_map<World::FObjectId, World::FObjectId> Ids;
        for (const auto& D : Definitions)
        {
            auto Allocated = _World.Catalog->AllocateObjectIds(D.Motion == World::EObjectMotion::Binary ? 3 : 1);
            Ids.emplace(D.Object.Id, Allocated[0]);
            if (D.Motion == World::EObjectMotion::Binary)
                for (int I = 0; I < 2; ++I) Ids.emplace(D.Object.Binary.Members[I], Allocated[I + 1]);
        }
        World::FWorldBookmark Bookmark;
        Bookmark.Name = Orbit ? Orbit->Name : Names[Index];
        Bookmark.Target = Ids.at(Binary ? World::PairId : World::FlybyId);
        Bookmark.ViewDistance = Orbit ? Orbit->ViewDistance : 40.0;
        Bookmark.Fov = Orbit ? 90.0f : (Variant & 1u) ? 110.0f : 60.0f;
        Bookmark.Companion = Ordinary ? _World.ShowcaseStars[Index - 5] : World::NoObject;
        for (auto& D : Definitions)
        {
            auto& Object = D.Object;
            auto Original = Object.Id;
            Object.Id = Ids.at(Original);
            if (Object.Parent) Object.Parent = Ids.at(Object.Parent);
            if (D.Motion == World::EObjectMotion::Binary)
                for (auto& Member : Object.Binary.Members) Member = Ids.at(Member);
            if (Object.Id == Bookmark.Target)
            {
                Object.Name = Bookmark.Name;
                auto Orientation = World::ShowcaseOrientation(Object.Id);
                if (D.Motion == World::EObjectMotion::Binary)
                    Object.WorldFromLocal = Orientation * Object.WorldFromLocal;
                else Object.Spin = Orientation * Object.Spin;
            }
            if (Object.Kind == World::EObjectKind::OpaqueSphere && !Bookmark.Companion)
                Bookmark.Companion = Object.Id;

        }
        for (auto [Original, Id] : Ids)
            if (Original >= World::FlybyId && Original <= World::PairId)
                _World.CatalogMaterialOverrides.emplace(Id, WorldMaterialArguments(Original));
        World::AppendSceneObjects(*_World.Catalog, Definitions, _World.ShowcaseSites[Index].Center, _World.Epoch);
        _World.WorldBookmarks.push_back(std::move(Bookmark));
    }
    SynchronizeWorldMaterials();
    _World.Scene.SetTimeReference(_World.Epoch);
}

void FApplication::SetWorldShowcase(unsigned Index)
{
    InitializeShowcaseObjects();
    if (Index >= _World.WorldBookmarks.size()) return;
    const auto& Bookmark = _World.WorldBookmarks[Index];
    _World.ShowcaseIndex = int(Index);
    _World.Fov = Bookmark.Fov;
    _World.InspectedObject = World::NoObject;
    _World.HoveredObject = World::NoObject;
    ++_World.InspectionRevision;
    SetWorldView(Bookmark.Target, Bookmark.ViewDistance);
    if (_Renderer) _Renderer->ResetHistory();
    std::cout << "WORLD_SHOWCASE index=" << Index << " object=" << Bookmark.Target << " clearance_ly="
        << _World.ShowcaseSites[Index].ClearanceMeters / double(World::LightYearMeters) << std::endl;
}

void FApplication::SetWorldView(World::FObjectId Target, double DistanceRs)
{
    if (_World.Catalog)
    {
        const auto* Star = _World.Catalog->Find(Target);
        const auto* Joint = _World.Catalog->JointOrbit(Target);
        if (Star || Joint)
        {
            auto Position = _World.Catalog->EvaluateAvailable(Target, _World.Catalog->ResolveObservedSystem(Target).Time).Position;
            auto Hole = Joint ? _World.Catalog->FindSystem(Target)->Id
                : World::HasCompactSpacetime(Star->Appearance) ? Target : World::NoObject;
            if (Hole) _World.Scene.SetCatalog(_World.Catalog.get(), Position, Hole);
            else _World.Scene.SetCatalogRegion(_World.Catalog.get(), Position,
                _World.Scene.GetParameters().HoleRadiusMeters);
            _World.FreeFrame = {};
            _World.Observer = {};
            _World.SelectedObject = Target;
        }
    }
    auto Motion = _World.Scene.FindTarget(Target, _World.TimeSeconds);
    if (!Motion) return;
    _World.SelectedObject = Target;
    _bGeodesicMode = false;
    _World.OrbitCoordinates = false;
    _World.CameraOriginMeters = Motion->PositionMeters;
    _FreeCamera->SetCameraVector(System::Spatial::FCamera::EVectorType::kPosition, glm::vec3(0));
    _FreeCamera->SetCameraMode(true);
    SetWorldReference(Target);
    _FreeCamera->SetOrbitDistance(DistanceRs);
    SetWorldOrbitAxis();
    _FreeCamera->TeleportOrbit(0.0f, glm::degrees(std::atan2(1.0f, 0.3f)));
    _Geodesic.IntegrationFailed = false;
    _World.NavigationVelocity = glm::dvec3(0.0);
    // 显式跳转没有穿越路径，从初始宇宙重新定位。
    _World.SingleCameraId = World::NoObject;
    ResetSingleBranch();
}

void FApplication::UpdateWorldObservation()
{
    _World.Catalog->SetTime(_World.Clock, _World.TimeSeconds);
    auto& Context = _World.Observation;
    Context.Time = _World.Clock;
    if (Context.Mode == World::EObservationMode::Receiver)
    {
        auto Reception = _World.Catalog->ReadKinematicHistory(Context.Receiver, _World.Clock);
        Context.ReceptionPosition = Reception.State.Position;
        Context.ReceptionReady = Reception.State.Ready;
    }
    _World.Catalog->SetObservation(Context);
}

std::vector<World::FCatalogJointQuery> FApplication::WorldJointQueries() const
{
    std::array<std::uint32_t, World::MaximumResidentDomains> Required;
    std::size_t Count = 0;
    for (const auto& Domain : _World.Gpu.Domains)
        if (Domain.Active && (Domain.Motion == World::EDomainMotion::Binary
            || Domain.Motion == World::EDomainMotion::BinaryMember))
            Required[Count++] = std::uint32_t(Domain.Reserved);
    return _World.Catalog->PredictJointQueries(_Renderer->JointMotionQueries(), std::span(Required.data(), Count));
}

#ifdef NPGS_SINGLE_FILE_DEMO
#include "DemoCamera.inl"
#endif
void FApplication::UpdateWorldParameters()
{
    SyncGeodesicParameters();
    if (!_BlackHoleDemo) UpdateStellarFlashTest();
    _World.Scene.SetTimeReference(_World.Epoch);
    if (_World.Catalog) UpdateWorldObservation();
    SyncWorldOrbit();
    _World.Scene.SetMaterialBoundary(WorldMaterialBoundary());
    World::FWorldObserver Observer = _World.Observer;
    if (!_bGeodesicMode) Observer.Event = {WorldCameraPosition(), _World.TimeSeconds};
    bool Branch = _Geodesic.UniverseSign < 0.0 || _Settings.BlackHoleArgs.InWhichUniverse != 0;
    if (_World.SingleCameraId == World::NoObject || (!_bGeodesicMode && !Branch))
        _World.Scene.UpdateCameraDomain({Observer.Event.PositionMeters, _World.TimeSeconds});
    auto Parameters = _FreeCamera->GetCameraMode()
        ? World::MakeCpuScene(_World.Scene, Observer, _World.TimeSeconds, Observer.Event.PositionMeters)
        : World::MakeCpuScene(_World.Scene, Observer, _World.TimeSeconds);
    UpdateSingleCameraDomain(Parameters);
    auto Single = SingleCameraFrame();
    // 关闭最大延拓只重置宇宙编号，穿过奇环内盘面仍切换 r 的正负支。
    if (Single && !Single->Extended) _Settings.BlackHoleArgs.InWhichUniverse = 0;
#ifdef NPGS_SINGLE_FILE_DEMO
    glm::dvec4 LocalDirection(0.0, 0.0, 0.0, 1.0);
#endif
    glm::dvec3 SinglePosition(0.0);
    glm::dvec4 OpticalEvent(0.0);
    glm::dvec4 SingleKerr(0.0);
    if (!_bGeodesicMode)
    {
        auto Reference = _World.Scene.FindTarget(_World.Reference, _World.TimeSeconds);
        glm::dvec3 ReferenceVelocity = _FreeCamera->GetCameraMode() && _World.OrbitCoordinates
            ? _World.OrbitChart.VelocityMetersPerSecond
            : Reference ? Reference->VelocityMetersPerSecond : glm::dvec3(0.0);
        const glm::dvec4 ReferenceDirection(ReferenceVelocity / World::SpeedOfLight, 1.0);
        glm::dvec4 Direction = ReferenceDirection;
        if (!_FreeCamera->GetCameraMode() && _World.FollowVelocity)
        {
            double Rate = _World.Paused ? 0.0 : _World.PlaybackRate;
            glm::dvec4 Tangent((Rate * ReferenceVelocity + _World.NavigationVelocity) / World::SpeedOfLight, Rate);
            // 暂停且没有导航时没有事件切向，采用当前参考系的静止方向。
            if (glm::dot(Tangent, Tangent) > 0.0) Direction = Tangent;
        }

        auto Motion = Parameters.CameraDomain ? Parameters.Domains[Parameters.CameraDomain - 1].Motion
                                             : World::EDomainMotion::Inertial;
        bool Binary = Motion == World::EDomainMotion::Binary || Motion == World::EDomainMotion::BinaryMember;
        if (Single)
        {
            auto Event = Single->Chart.ToLocalEvent(Observer.Event);
            UpdateSingleBranch(*Single, Event);
            SinglePosition = glm::dvec3(Event);
#ifdef NPGS_SINGLE_FILE_DEMO
            LocalDirection = Single->Chart.ToLocalMomentum(Direction);
#endif
            auto Point = KerrPoint(SinglePosition, Single->A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            auto Fade = World::SingleRadialFade(std::abs(Point.R), Single->FadeRadius);
            double F = (Point.R - Single->Q2) * Fade.x / Point.Sigma;
            SingleKerr = glm::dvec4(Point.Null, F);
            World::FInertialTransform Boost;
            Boost.VelocityMetersPerSecond = Single->Chart.VelocityMetersPerSecond;

            // 导航速度是坐标切线。投到单洞标架时，把径向分量由dr换成ds。
            glm::dvec4 Rest = Boost.ToLocalMomentum(Direction);
            if (Fade.y != 0.0)
            {
                auto Gradient = Single->Chart.WorldFromLocal * Point.Gradient;
                double Dr = glm::dot(Gradient, glm::dvec3(Rest));
                double DsMinusDr = 0.5 * glm::sign(Point.R) * Fade.y * Dr;
                Rest += glm::dvec4((DsMinusDr / glm::dot(Gradient, Gradient)) * Gradient, 0.0);
            }
            _World.ObserverValid = Point.Sigma > 0.0 && _World.FreeFrame.SetKerrObserver(
                Observer.Event, Rest, Single->Chart.WorldFromLocal * Point.Null, F);
            if (_World.ObserverValid)
            {
                auto& Body = _World.FreeFrame.Observer;
                for (int Axis = 0; Axis < 4; ++Axis)
                {
                    Body.Frame[Axis] = Boost.ToWorldMomentum(Body.Frame[Axis]);
                    Body.Carrier[Axis] = Boost.ToWorldMomentum(Body.Carrier[Axis]);
                }
                Observer = Body;
            }
        }
        else if (Binary)
        {
            _World.ObserverValid = _World.FreeFrame.SetBinaryObserver(Parameters, Observer.Event, Direction);
            if (_World.ObserverValid) Observer = _World.FreeFrame.Observer;
        }
        else if (_FreeCamera->GetCameraMode() || !_World.FreeFrame.Initialized)
        {
            glm::dmat3 Seeds(1.0);
            if (_FreeCamera->GetCameraMode())
            {
                // 不含摆头的后、右、负上轴即 r、phi、theta；极点沿用导航的经向。
                auto Orbit = glm::mat3_cast(glm::normalize(glm::dquat(_FreeCamera->GetOrbitOrientation())));
                Seeds = glm::dmat3(Orbit[2], Orbit[0], -Orbit[1]);
            }
            _World.ObserverValid = _FreeCamera->GetCameraMode()
                ? World::BuildWorldOrbitObserver(Parameters, Parameters.CameraEvent, ReferenceVelocity / World::SpeedOfLight, Observer, Seeds)
                : World::BuildWorldObserver(Parameters, Parameters.CameraEvent, ReferenceDirection, Observer, Seeds);
            if (_World.ObserverValid) _World.FreeFrame.Inherit(Observer);
        }
        if (!Single && !Binary && !_FreeCamera->GetCameraMode() && _World.FreeFrame.Initialized)
        {
            const auto& P = _World.Scene.GetParameters();
            auto Next = _World.FreeFrame;
            _World.ObserverValid = Next.Advance(Parameters, Observer.Event, Direction,
                P.HoleRadiusMeters, _World.Scene.TimeUnitSeconds(), P.OriginMeters, P.EpochSeconds);
            if (_World.ObserverValid)
            {
                _World.FreeFrame = Next;
                Observer = Next.Observer;
            }
        }
        _World.Observer = Observer;
    }
    else
    {
        if (!Single)
        {
            Observer = World::ReadWorldGeodesic(_Geodesic, _World.Scene);
            World::ConfigureWorldGeometry(_Geodesic, World::MakeCpuScene(_World.Scene, Observer, _World.TimeSeconds), true);
        }
        Observer = ReadCameraGeodesic(Single ? &*Single : nullptr, &OpticalEvent);
        _World.Observer = Observer;
        if (Single)
        {
            SinglePosition = glm::dvec3(OpticalEvent);
            auto Point = KerrPoint(SinglePosition, Single->A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            double F = Single->OpticalFactor(Point);
            SingleKerr = glm::dvec4(Point.Null, F);
            // 实际测地线保留完整 KN 度规，只有出射光学标架随渲染边界过渡到平直空间。
            double Difference = (Point.R - Single->Q2) / Point.Sigma - F;
            if (Difference != 0.0)
            {
                auto Change = Point.ChangeFactor(Difference);
                for (int Axis = 0; Axis < 4; ++Axis)
                    Observer.Frame[Axis] = Single->Chart.ToWorldMomentum(
                        Change * Single->Chart.ToLocalMomentum(Observer.Frame[Axis]));
            }
        }
        _World.ObserverValid = !_Geodesic.IntegrationFailed;
    }
    // k 沿 U 的系数在同一窗口内同号。先保留符号，再把绝对值并入光学尺度。
    double ObserverCoefficient = 1.0;
    if (_bGeodesicMode)
    {
        auto View = _Geodesic.CameraView(_FreeCamera->GetOrientation());
        ObserverCoefficient = View[0].x;
        Observer.Frame *= View;
        if (!_Geodesic.UsesSpacelikeView()) Observer.Frame[3] = -Observer.Frame[3];
        Observer.OpticalScale *= std::abs(View[0].x);
    }
    else
    {
        auto Orientation = glm::dquat(glm::conjugate(_FreeCamera->GetOrientation()));
        if (Observer.CausalSign > 0)
            ObserverCoefficient = _World.FreeFrame.LensRotation(Orientation)[2].z;
        Observer = _World.FreeFrame.View(Orientation);
    }
    auto PreviousMotion = _World.Gpu.Domains.front().Motion;
    _World.Gpu = World::MakeGpuScene(_World.Scene, Observer, _World.TimeSeconds);
    if (_BlackHoleDemo && _DemoBinary && PreviousMotion != _World.Gpu.Domains.front().Motion)
        ++_World.InspectionRevision;
    _World.Gpu.BackgroundShiftMax = _Settings.BlackHoleArgs.BackShiftMax;
    _World.Gpu.CameraTopology.w = Observer.CausalSign * ObserverCoefficient > 0.0 ? -1 : 1;
    if (Single)
    {
        auto& Gpu = _World.Gpu;
        int Owner = 1;
        if (!_BlackHoleDemo)
        {
            for (int I = 0; I < World::MaximumResidentDomains; ++I)
                if (Gpu.Domains[I].Active && World::FObjectId(Gpu.Domains[I].Reserved) == _World.SingleCameraId)
                    Owner = I + 1;

        }
        Gpu.CameraTopology = glm::ivec4(_Geodesic.IsOutgoing ? -Owner : Owner, int(_Geodesic.UniverseSign),
                                        _Settings.BlackHoleArgs.InWhichUniverse, Gpu.CameraTopology.w);
        if (Gpu.OtherUniverse() && Gpu.CameraDomain != Owner) Gpu.CameraDomain = 0;
        Gpu.CameraSinglePosition = glm::vec3(SinglePosition);
        Gpu.CameraKerr = glm::vec4(SingleKerr);
        _Settings.BlackHoleArgs.UniverseSign = float(_Geodesic.UniverseSign);
        _Settings.BlackHoleArgs.iCamDataCoordisOutgoing = _Geodesic.IsOutgoing ? 1 : 0;
    }
    if (_BlackHoleDemo)
        _World.Gpu.BackgroundBrightness = _Settings.BlackHoleArgs.BackgroundBrightmut * std::exp2(_DemoSkyExposure);
    if (_World.Catalog)
        World::SetMaterialTime(_World.Gpu, Single && _bGeodesicMode
            ? OpticalEvent.w * Single->Chart.LengthUnitMeters / World::SpeedOfLight
            : (_World.Clock - _World.MaterialEpoch).ToDouble());
    _World.Gpu.Resolution = glm::vec2(_WindowSize.width, _WindowSize.height);
    _World.Gpu.FovRadians = glm::radians(_World.Fov);
    if (const char* Fov = std::getenv("NPGS_SKY_TEST_FOV"))
        _World.Gpu.FovRadians = glm::radians(std::stof(Fov));
    _World.Gpu.Quality = _World.Quality;
    // 游戏和双洞演示保留已有的显示项 1（域次数），单洞诊断共用着色器编号 1–6。
    _World.Gpu.Debug = _World.Debug;
    if ((!_BlackHoleDemo || _DemoBinary) && _World.Debug > 0)
        _World.Gpu.Debug = _World.Debug == 1 ? 7 : _World.Debug - 1;
    if (!_World.ObserverValid)
    {
        _World.Gpu.CameraFrame = glm::mat4(0.0f);
        _World.Gpu.CameraRayBoost = glm::vec4(0.0f);
    }
    _Settings.GameArgs.Resolution = _World.Gpu.Resolution;
    _Settings.GameArgs.FovRadians = _World.Gpu.FovRadians;
    _Settings.GameArgs.Time = float(_RealityTime);
    _World.Gpu.VolumeJitterTime = float(std::fmod(_RealityTime, 4096.0));
    _World.Gpu.LensedStarArcs = _Settings.LensedStarArcs ? 1 : 0;
    _World.Gpu.PlanetVolumetricClouds = _Settings.PlanetVolumetricClouds ? 1 : 0;
    _World.Gpu.LensedStarArcThreshold = _Settings.LensedStarArcThresholdMicroradians * 1e-6f;
    _Settings.GameArgs.GameTime = float(_World.TimeSeconds);
    _Settings.GameArgs.TimeDelta = float(_DeltaTime);
    _Settings.GameArgs.TimeRate = float(_World.PlaybackRate);
    if (_World.Catalog)
        _World.Catalog->SetDefaultMaterial(CatalogMaterial(WorldMaterialArguments(World::NoObject)),
            _Settings.BlackHoleArgs.BlackbodyIntensityExponent,
            DenseSurfaceSettings(_Settings.BlackHoleArgs));
#ifdef NPGS_SINGLE_FILE_DEMO
    if (!Single) throw std::runtime_error("Single black hole camera unavailable");
    UploadDemoFrame(*Single, Observer, SinglePosition, LocalDirection);
#else
    auto MaterialArgs = _Settings.BlackHoleArgs;
    MaterialArgs.CameraProjection.w = 0.0f;
    bool Polarized = MaterialArgs.Polarization != 0 && Observer.CausalSign < 0 && Observer.OpticalScale > 0.0;
    if (Single && _World.ObserverValid && (Single->Separated || Polarized))
    {
        // 此时已完成镜头旋转和桥接 boost。按光线入口的列序在黑洞共动系降指标。
        auto Local = World::ToLocalObserver(Single->Chart, Observer);
        if (Polarized)
            _World.Gpu.CameraPenrose = BuildKerrPolarizationFrame(SinglePosition, Single->A, SingleKerr,
                                                               Local.Frame, Observer.OpticalScale);

        if (Single->Separated && BuildKerrRayFrame(SinglePosition, Single->A, Single->Q2,
            _Geodesic.UniverseSign, _Geodesic.IsOutgoing, Local.Frame,
            MaterialArgs.CameraRayFrame, MaterialArgs.CameraRadialFrame))
        {
            // 在转成单精度前减去极限视界半径，避免由上传后的 KS 坐标反解微小偏移。
            auto Point = KerrPoint(SinglePosition, Single->A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            MaterialArgs.BlackHoleRelativePosRs.w = float(Point.R - 0.5);
            MaterialArgs.CameraProjection.w = 3.0f * Observer.CausalSign;
        }
    }
    bool Joint = _BlackHoleDemo && _DemoBinary && _World.Gpu.Domains.front().Motion == World::EDomainMotion::Binary;
    MaterialArgs.Grid = !Joint && MaterialArgs.Grid > 0 ? 2 : 0;
    MaterialArgs.DEBUG = _World.Gpu.Debug == 7 ? 0 : _World.Gpu.Debug;
    MaterialArgs.BlackHoleMassSol = float(_World.Scene.GetParameters().HoleRadiusMeters / 2953.339382);
    auto& Meter = _Renderer->GetCameraSettings();
    if (std::getenv("NPGS_GIANT_DISTANCE_SMOKE") || std::getenv("NPGS_VISIBILITY_SMOKE"))
    {
        Meter.MeteringMode = 0;
        _Renderer->GetDisplaySettings().ExposureEV = std::getenv("NPGS_VISIBILITY_SMOKE") ? 20.0f : -26.58f;
    }
    if (Meter.MeteringMode == 3)
    {
        auto Projection = ProjectWorldSelection();
        Meter.MeterCenterX = Projection ? Projection->x : 0.5f;
        Meter.MeterCenterY = Projection ? Projection->y : 0.5f;
        Meter.MeterRadius = Projection ? Projection->z : 0.15f;
    }
    _Renderer->UploadParameters(_Settings.GameArgs, MaterialArgs);
    if (_World.Catalog)
    {
        auto GlobalCamera = _World.Scene.GlobalOrigin().Offset(Observer.Event.PositionMeters);
        auto& Visibility = _World.Catalog->Visibility;
        double TangentY = std::tan(0.5 * _World.Gpu.FovRadians);
        double TangentX = TangentY * _World.Gpu.Resolution.x / _World.Gpu.Resolution.y;
        // 取透视画面角落最小像素角元，保守覆盖整幅图像（不作方向裁剪）。
        Visibility.PixelSolidAngle = 4.0 * TangentX * TangentY
            / (double(_World.Gpu.Resolution.x) * _World.Gpu.Resolution.y
                * std::pow(1.0 + TangentX * TangentX + TangentY * TangentY, 1.5));
        Visibility.Selected = _World.SelectedObject;
        Visibility.LensQueries = _World.Gpu.CameraDomain != 0;
        Visibility.DomainRadius = std::max(double(_World.Gpu.FadeRadiusRs), 501.0);
        const auto Frame = glm::dmat4(_World.Gpu.CameraFrame);
        const std::array<glm::dvec4, 5> Planes{Frame[1] - TangentX * Frame[3], -Frame[1] - TangentX * Frame[3],
            Frame[2] - TangentY * Frame[3], -Frame[2] - TangentY * Frame[3], -Frame[3]};
        for (std::size_t I = 0; I < Planes.size(); ++I)
            for (std::size_t J = 0; J < 4; ++J) Visibility.FrustumPlanes[I][J] = Planes[I][J];
        auto IncludeMaterial = [&](const auto& CatalogMaterial) {
            bool Emits = CatalogMaterial.DiskBrightness > 0.0f || CatalogMaterial.JetBrightness > 0.0f;
            Visibility.BlackHolesEmit |= Emits;

        };
        Visibility.BlackHolesEmit = false;
        Visibility.DiskIntensityPerRadiusSquared = _World.Catalog->CompactIntensityBound();
        IncludeMaterial(CatalogMaterial(WorldMaterialArguments(World::NoObject)));
        for (const auto& [Id, Args] : _World.CatalogMaterialOverrides) IncludeMaterial(CatalogMaterial(Args));
        Visibility.Conservative = _bGeodesicMode || _World.Gpu.CausalSign >= 0;
        World::FStellarCatalog::FSkyView SkyView;
        if (_World.Scene.ActiveBlackHole() == World::NoObject)
        {
            const auto& P = _World.Scene.GetParameters();
            SkyView.Center = _World.Scene.GlobalOrigin().Offset(P.OriginMeters);
            auto Snapshot = _World.Scene.Evaluate(_World.TimeSeconds, _World.TimeSeconds);
            for (const auto& Object : Snapshot.Objects)
                if (Object.Kind == World::EObjectKind::SingleBlackHole || Object.Kind == World::EObjectKind::BinaryBlackHole)
                    SkyView.RadiusMeters = std::max(SkyView.RadiusMeters,
                        glm::length(Object.Motion.PositionMeters - P.OriginMeters) + Object.QueryRadiusMeters);
        }
        _World.Catalog->RequestObservedSystems(_Renderer->ObservationQueries());
        auto JointQueries = WorldJointQueries();
        const auto& PreparedFrame = _World.Catalog->PrepareFrame(GlobalCamera,
            _World.Scene.GetParameters().HoleRadiusMeters, _RealityTime, _World.Scene.ActiveBlackHole(),
            _World.Scene.ActiveBlackHole() != World::NoObject ? nullptr : &SkyView,
            (_World.Clock - _World.MaterialEpoch).ToDouble(), JointQueries, _BlackHoleDemo);
        if (_BlackHoleDemo)
        {
            auto CatalogFrame = PreparedFrame;
            // 黑洞使用已有驻留域；背景仅是固定的只读方向数据，不参与世界查询。
            CatalogFrame.Sky = _DemoBackground == 2 ? _DemoSky : nullptr;
            CatalogFrame.SkyOrigin = CatalogFrame.Sky ? CatalogFrame.Sky->Origin : World::FPosition{};
            CatalogFrame.SkyOwner = 0;
            CatalogFrame.StarCount = 0;
            CatalogFrame.Holes.clear();
            CatalogFrame.HoleCounts = {};
            CatalogFrame.Pages.clear();
            CatalogFrame.Uploads.clear();
            CatalogFrame.UnresolvedPages.clear();
            CatalogFrame.SystemPhotometries.clear();
            _World.Gpu.CatalogSources = glm::uvec4(0xffffffffu);
            _Renderer->SetWorldCatalog(CatalogFrame);
        }
        else _Renderer->SetWorldCatalog(PreparedFrame);
    }
    if (_World.Scene.ActiveBlackHole() == World::NoObject
        || (_World.Catalog && _World.Catalog->JointOrbit(_World.Scene.ActiveBlackHole())))
    {
        auto Snapshot = _World.Scene.Evaluate(_World.TimeSeconds, _World.TimeSeconds);
        for (const auto& Object : Snapshot.Objects)
        {
            if (Object.Kind != World::EObjectKind::SingleBlackHole && Object.Kind != World::EObjectKind::BinaryBlackHole) continue;
            if (_World.Catalog && _World.Catalog->Find(Object.Id)) continue;
            auto Clock = World::FAnimationClock::Initial(unsigned(Object.Id));
            for (auto& Domain : _World.Gpu.Domains)
                if (Domain.Reserved == int(Object.Id)) Domain.AnimationClock = Clock;
        }
    }
    auto Surfaces = World::MakeWorldSurfaces(_World.Scene, Observer, _World.Gpu, _World.TimeSeconds);
    for (auto& Surface : Surfaces.Objects)
    {
        if (Surface.Material != World::EFlatMaterial::Giant) continue;
        World::FAnimationClock Clock;
        double Seconds = _World.Catalog ? (_World.Clock - _World.MaterialEpoch).ToDouble() : _World.TimeSeconds;
        double Unit = _World.Scene.TimeUnitSeconds();
        double Rate = Surface.MaterialTimeRate / Unit;
        double Delay = _World.Catalog && _World.Catalog->Find(World::FObjectId(Surface.Id))
            ? (_World.Clock - _World.Catalog->ResolveObservedSystem(World::FObjectId(Surface.Id)).Time).ToDouble() : 0.0;
        Clock.Update(Delay, unsigned(Surface.Id));
        Surface.MaterialTime = float((Seconds - Clock.ObservationDelay) * Rate + Clock.Start);
    }
    {
        for (int Index = 0; Index < World::MaximumResidentDomains; ++Index)
        {
            auto& Object = _World.Gpu.Domains[Index];
            if (!Object.Active) continue;
            const auto* Stored = _World.Catalog ? _World.Catalog->Material(World::FObjectId(Object.Reserved)) : nullptr;
            Object.Material = Stored ? *Stored : CatalogMaterial(WorldMaterialArguments(World::FObjectId(Object.Reserved)));
            if (_World.Catalog && (_World.Catalog->Find(World::FObjectId(Object.Reserved))
                || _World.Catalog->FindSystem(World::FObjectId(Object.Reserved))))
                Object.AnimationClock = _World.Catalog->AnimationClock(World::FObjectId(Object.Reserved));
            // 单洞演示的最大延拓由 Whitehole 控制，游戏沿用天体自己的设置。
            if (_BlackHoleDemo && !_DemoBinary)
                Object.Content = (Object.Content & ~2) | (MaterialArgs.Whitehole ? 2 : 0);
            if (std::getenv("NPGS_SKY_NO_DISK")) Object.Content &= ~1;
        }
    }
    if (const char* Directory = std::getenv("NPGS_WORLD_SMOKE"); Directory && _FrameCount == 1)
    {
        std::ofstream SceneFile(std::filesystem::path(Directory) / "catalog-scene.bin", std::ios::binary);
        SceneFile.write(reinterpret_cast<const char*>(&_World.Gpu), sizeof(_World.Gpu));
    }
    if (_World.Catalog && !_World.Gpu.OtherUniverse() && !_bHideUIAndMouse
        && std::abs(glm::determinant(glm::dmat4(_World.Gpu.CameraFrame))) > 1e-20)
    {
        World::FGuideView View;
        View.InverseFrame = glm::inverse(glm::dmat4(_World.Gpu.CameraFrame));
        View.Resolution = _World.Gpu.Resolution;
        View.Tangent = std::tan(0.5 * _World.Gpu.FovRadians);
        View.CausalSign = _World.Gpu.CausalSign;
        _Renderer->SetWorldGuides(_World.Catalog->OrbitGuides(
            _World.Scene.GlobalOrigin().Offset(Observer.Event.PositionMeters),
            _World.Scene.GetParameters().HoleRadiusMeters, _World.TimeSeconds, View, _Renderer->GetGuideSettings()));
    }
    else _Renderer->SetWorldGuides({});
    _Renderer->UploadWorldScene(_World.Gpu, Surfaces);
    if (_BlackHoleDemo && !_DemoBinary) CapturePenroseFrame();
#endif
}

void FApplication::UpdateWorldClock()
{
    SyncGeodesicParameters();
    World::Binary::Conic::TrimHistoryCache();
    _World.Scene.SetTimeReference(_World.Epoch);
    if (_World.Catalog) UpdateWorldObservation();
    _World.Scene.SetMaterialBoundary(WorldMaterialBoundary());
    _CurrentTime = glfwGetTime();
    _LastDeltaTime = _DeltaTime;
    double Elapsed = std::max(0.0, _CurrentTime - _LastFrameTime);
    if (std::getenv("NPGS_WORLD_PROFILE") && std::getenv("NPGS_WORLD_SMOKE"))
        std::cout << "WORLD_FRAME frame=" << _FrameCount + 1 << " wall_ms=" << 1000.0 * Elapsed << std::endl;
    _DeltaTime = _Snapshot.CaptureStepSeconds > 0.0 ? _Snapshot.CaptureStepSeconds : Elapsed;
    _LastFrameTime = _CurrentTime;
    _RealityTime += _DeltaTime;
    const auto& P = _World.Scene.GetParameters();
    using Camera = System::Spatial::FCamera;
    _FreeCamera->SetRotationSmoothCoefficient(_Settings.CameraSmoothing);
    SyncWorldOrbit();
    auto NavigationStart = _World.Scene.GlobalOrigin().Offset(WorldCameraPosition());
    glm::vec3 Before = _FreeCamera->GetCameraVector(Camera::EVectorType::kPosition);
    float Multiplier = glfwGetKey(_Window, GLFW_KEY_LEFT_SHIFT) == GLFW_PRESS ? 100.0f : 1.0f;
    _FreeCamera->ProcessTimeEvolution(_DeltaTime, Multiplier);
    if (!_BlackHoleDemo) UpdateSolarTest(_DeltaTime);
    _World.AdvanceClock(_DeltaTime);
    if (_World.Catalog) UpdateWorldObservation();
    if (_bGeodesicMode)
    {
        _Geodesic.ViewOrientation = _FreeCamera->GetOrientation();
        if (_World.SingleCameraId == World::NoObject)
            _World.Scene.UpdateCameraDomain({_World.Observer.Event.PositionMeters, _World.TimeSeconds});
        auto Single = SingleCameraFrame();
        bool GeometryReady = Single || World::ConfigureWorldGeometry(_Geodesic,
            World::MakeCpuScene(_World.Scene, _World.Observer, _World.TimeSeconds), true);
        if (!_World.Paused || _Geodesic.BridgeActive)
        {
            double Step = _World.Paused ? 0.0 : std::min(0.1, _DeltaTime)
                * _World.PlaybackRate / _World.Scene.TimeUnitSeconds();
            if (Single)
            {
                Step *= P.HoleRadiusMeters / Single->Chart.LengthUnitMeters;
                _Geodesic.StopAtInnerHorizon = !_BlackHoleDemo && _Settings.AutoOrbitOnGeodesicFailure;
                _Geodesic.AdvanceFrame(Step, _DeltaTime, Single->A, std::sqrt(std::abs(Single->Q2)));
                if (Single->Extended) AdvanceSingleUniverse(_Geodesic.UniverseOffset);
            }
            else if (GeometryReady) _Geodesic.AdvanceFrame(Step, _DeltaTime, 0.0, 0.0);
            else if (_Geodesic.GeometryPending && !_Geodesic.BridgeActive)
                _Geodesic.UnadvancedTime += Step;
        }
        _World.Observer = ReadCameraGeodesic(Single ? &*Single : nullptr);
        _World.CameraOriginMeters = _World.Observer.Event.PositionMeters;
        _FreeCamera->SetCameraVector(Camera::EVectorType::kPosition, glm::vec3(0.0f));
        RecoverGeodesicOrbit();
    }
    else
    {
        if (_FreeCamera->GetCameraMode())
        {
            SyncWorldOrbit();
        }
        else
        {
            glm::dvec3 Navigation = glm::dvec3(_FreeCamera->GetCameraVector(Camera::EVectorType::kPosition) - Before);
            auto Parameters = World::MakeCpuScene(_World.Scene, _World.Observer, _World.TimeSeconds);
            bool RadialFree = (_BlackHoleDemo && !_DemoBinary) || _World.SingleCameraId != World::NoObject;
            bool NavigationValid = RadialFree || _World.FreeFrame.AlignNavigation(World::EvaluateWorldMetric(Parameters, Parameters.CameraEvent));
            glm::dvec3 Displacement = RadialFree ? Navigation : NavigationValid
                ? _World.FreeFrame.NavigationDisplacement(Navigation) : glm::dvec3(0.0);
            _World.NavigationVelocity = _DeltaTime > 0.0 ? P.HoleRadiusMeters * Displacement / _DeltaTime : glm::dvec3(0.0);
            _FreeCamera->SetCameraVector(Camera::EVectorType::kPosition, Before);
            _World.CameraOriginMeters += P.HoleRadiusMeters * Displacement;
            if (auto Reference = _World.Scene.FindTarget(_World.Reference, _World.TimeSeconds))
            {
                _World.CameraOriginMeters += Reference->PositionMeters - _World.ReferencePositionMeters;
                _World.ReferencePositionMeters = Reference->PositionMeters;
            }
        }
        // 绕转的径向映射与转心平移保留 double，不能在这里抹去厘米高度。
        glm::dvec3 Offset = _FreeCamera->GetPrecisePosition();
        _World.CameraOriginMeters += P.HoleRadiusMeters * glm::dvec3(Offset);
        _FreeCamera->TranslateFrame(-Offset);
        if (!_FreeCamera->GetCameraMode() && _World.Catalog && !_World.Gpu.OtherUniverse())
        {
            auto Destination = _World.Scene.GlobalOrigin().Offset(WorldCameraPosition());
            auto Constrained = _World.Catalog->ConstrainNavigation(NavigationStart, Destination);
            _World.CameraOriginMeters += Constrained.RelativeTo(Destination);
        }
    }
    if (_World.Scene.ActiveBlackHole() != World::NoObject && !_bGeodesicMode)
    {
        auto Shift = WorldCameraPosition();
        auto GlobalCamera = _World.Scene.GlobalOrigin().Offset(Shift);
        auto HoleId = _World.Scene.ActiveBlackHole();
        bool Rebase = glm::length(Shift) > 1e10;
        if (Rebase)
        {
            double OldUnit = _World.Scene.GetParameters().HoleRadiusMeters;
            auto Origin = Rebase ? GlobalCamera : _World.Scene.GlobalOrigin();
            _World.Scene.SetCatalog(_World.Catalog.get(), Origin, HoleId);
            double Ratio = OldUnit / _World.Scene.GetParameters().HoleRadiusMeters;
            _FreeCamera->SetOrbitDistance(_FreeCamera->GetTargetOrbitDistance() * float(Ratio));
            if (Rebase)
            {
                if (!_World.OrbitCoordinates) _World.CameraOriginMeters -= Shift;
                _World.OrbitChart.Reference.PositionMeters -= Shift;
                _World.Observer.Event.PositionMeters -= Shift;
                _World.FreeFrame.Observer.Event.PositionMeters -= Shift;
                _World.ReferencePositionMeters -= Shift;
            }
        }
    }
    if (_World.Scene.ActiveBlackHole() != World::NoObject && std::abs(_World.TimeSeconds) >= 4096.0)
    {
        // 静态目录的局部历元可以平移；所有承载观者事件一同换元。
        double Offset = _World.TimeSeconds;
        _World.Epoch = _World.Clock;
        _World.Scene.SetTimeReference(_World.Epoch);
        _World.TimeSeconds = 0.0;
        if (_bGeodesicMode && _Geodesic.Geometry) World::RebaseWorldGeometryTime(_Geodesic, Offset / _World.Scene.TimeUnitSeconds());
        _World.Observer.Event.TimeSeconds -= Offset;
        _World.FreeFrame.Observer.Event.TimeSeconds -= Offset;
        _World.OrbitChart.Reference.TimeSeconds -= Offset;
        if (const char* Showcase = std::getenv("NPGS_WORLD_SHOWCASE"))
        {
            SetWorldShowcase(unsigned(std::atoi(Showcase)));
            SetWorldView(_World.SelectedObject, 40.0);
        }
        if (std::getenv("NPGS_CATALOG_CLOCK"))
            std::cout << "CATALOG_EPOCH_REBASE seconds=" << Offset << std::endl;
    }
    if (_World.Catalog) UpdateWorldObservation();
    _World.DisplayTime = _World.Catalog ? (_World.Clock - _World.MaterialEpoch).ToDouble() : _World.TimeSeconds;
    ++_FrameCount;
    ++_FramesPerSecond;
    unsigned int SmokeInterval = WorldSmokeInterval();
    if (const char* Directory = std::getenv("NPGS_WORLD_SMOKE");
        Directory && !std::getenv("NPGS_SNAPSHOT_LIVE") && _FrameCount % SmokeInterval == 0)
    {
        // 有界窗口集成测试：真实资源、descriptor、后处理和 UI 帧均走正常路径。
        _VulkanContext->WaitIdle();
        std::vector<std::uint8_t> DisplayRGBA;
        bool CaptureDisplay = std::getenv("NPGS_WORLD_DISPLAY_READBACK") != nullptr;
        auto CaptureTime = _Settings.GameArgs.Time;
        auto Pixels = _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1,
            CaptureDisplay ? &DisplayRGBA : nullptr);
        if (Pixels.empty()) return;
        if (std::getenv("NPGS_HDR_ORDER_SMOKE"))
        {
            auto& Camera = _Renderer->GetCameraSettings();
            int PreviousOrder = Camera.HdrBeforeLens;
            Camera.HdrBeforeLens = PreviousOrder == 0 ? 1 : 0;
            _Settings.GameArgs.Time = CaptureTime;
            std::vector<std::uint8_t> AlternateDisplay;
            auto AlternateRaw = _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1, &AlternateDisplay);
            if (Pixels != AlternateRaw) throw std::runtime_error("HDR order changed raw scene radiance");
            auto AlternatePath = std::filesystem::path(Directory)
                / ("alternate-" + std::to_string(_FrameCount / SmokeInterval) + ".rgba8");
            std::ofstream AlternateFile(AlternatePath, std::ios::binary);
            AlternateFile.write(reinterpret_cast<const char*>(AlternateDisplay.data()), AlternateDisplay.size());
            Camera.HdrBeforeLens = PreviousOrder;
            std::cout << "HDR_ORDER_SMOKE frame=" << _FrameCount << " raw_identical=1" << std::endl;
            if (_FrameCount == SmokeInterval)
            {
                auto SavedCamera = Camera;
                auto SavedDisplay = _Renderer->GetDisplaySettings();
                bool SavedOptics = _Renderer->GetOpticsSettings().Enabled;
                Camera.MeteringMode = 0;
                Camera.LocalAdaptSeconds = 0.0001f;
                Camera.SensorEnabled = 0;
                Camera.Glow = Camera.ArtisticBloom = 0.0f;
                for (int Case = 0; Case < 6; ++Case)
                {
                    int Mode = Case % 3;
                    _Renderer->GetOpticsSettings().Enabled = Case >= 3;
                    _Renderer->GetDisplaySettings().ToneMapping = Mode;
                    std::array<std::vector<std::uint8_t>, 2> Images;
                    for (int Order = 0; Order < 2; ++Order)
                    {
                        Camera.HdrBeforeLens = Order;
                        _Settings.GameArgs.Time = CaptureTime;
                        _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1, &Images[Order]);
                    }
                    int MaximumError = 0;
                    for (std::size_t I = 0; I < Images[0].size(); ++I)
                        MaximumError = std::max(MaximumError, std::abs(int(Images[0][I]) - int(Images[1][I])));
                    std::cout << "HDR_IDENTITY_SMOKE mode=" << Mode << " optics=" << (Case >= 3) << " max_byte_error=" << MaximumError << std::endl;
                    if (MaximumError > 2) throw std::runtime_error("HDR exposure or tone mapping applied twice");
                }
                auto SavedCurve = _Renderer->GetLuminanceCurve();
                Camera.HdrBeforeLens = 0;
                _Renderer->GetDisplaySettings().ToneMapping = 1;
                std::vector<std::uint8_t> Before, After;
                _Settings.GameArgs.Time = CaptureTime;
                auto BeforeRaw = _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1, &Before);
                Camera.HdrBeforeLens = 1;
                auto& Curve = _Renderer->GetLuminanceCurve();
                Curve.Points[0].Y = 0.25f;
                Curve.Points[1].Y = 0.75f;
                _Settings.GameArgs.Time = CaptureTime;
                auto AfterRaw = _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1, &After);
                std::size_t Changed = 0;
                for (std::size_t I = 0; I < Before.size(); ++I) Changed += Before[I] != After[I];
                if (BeforeRaw != AfterRaw || Changed == 0)
                    throw std::runtime_error("Luminance curve changed raw light or failed to affect display");
                std::cout << "LUMINANCE_CURVE_SMOKE raw_identical=1 changed_bytes=" << Changed << std::endl;
                _Renderer->GetLuminanceCurve() = SavedCurve;
                Camera = SavedCamera;
                _Renderer->GetDisplaySettings() = SavedDisplay;
                _Renderer->GetOpticsSettings().Enabled = SavedOptics;
            }
        }
        if (std::getenv("NPGS_VOLUME_JITTER_SMOKE"))
        {
            // 冻结同一个世界参数，只推进截图的真实时间采样相位。
            auto NextPixels = _Renderer->CaptureHDR(_Settings.GameArgs, _Settings.BlackHoleArgs, 1);
            std::size_t Changed = 0;
            for (std::size_t I = 0; I < Pixels.size(); ++I)
            {
                if (!std::isfinite(NextPixels[I])) throw std::runtime_error("Non-finite volume jitter sample");
                Changed += Pixels[I] != NextPixels[I];
            }
            std::cout << "VOLUME_JITTER_SMOKE frame=" << _FrameCount << " changed=" << Changed
                << " simulation_time=" << _World.TimeSeconds / _World.Scene.TimeUnitSeconds() << std::endl;
        }
        auto Path = std::filesystem::path(Directory) / ("window-" + std::to_string(_FrameCount / SmokeInterval) + ".rgb32");
        std::ofstream File(Path, std::ios::binary);
        File.write(reinterpret_cast<const char*>(Pixels.data()), Pixels.size() * sizeof(float));
        if (CaptureDisplay)
        {
            auto DisplayPath = Path;
            DisplayPath.replace_extension(".rgba8");
            std::ofstream DisplayFile(DisplayPath, std::ios::binary);
            DisplayFile.write(reinterpret_cast<const char*>(DisplayRGBA.data()), DisplayRGBA.size());
        }
        std::cout << "WORLD_SMOKE frame=" << _FrameCount << " time=" << _World.TimeSeconds
            << " size=" << _WindowSize.width << 'x' << _WindowSize.height
            << " valid=" << _World.ObserverValid << " reference=" << _World.Reference
            << " causal=" << _World.Gpu.CausalSign << " optical_scale=" << _World.Gpu.CameraEnergyScale
            << " geodesic=" << _bGeodesicMode << std::endl;
        if (std::getenv("NPGS_ORBIT_SMOKE") && _World.OrbitCoordinates)
        {
            auto Local = _World.OrbitChart.ToLocalEvent({WorldCameraPosition(), _World.TimeSeconds});
            auto Back = glm::normalize(glm::dquat(_FreeCamera->GetOrbitOrientation())) * glm::dvec3(0,0,1);
            double Error = glm::length(glm::normalize(glm::dvec3(Local)) - Back);
            std::cout << "ORBIT_SMOKE radial_error=" << Error << std::endl;
            if (Error > 2e-6 || !_World.ObserverValid) throw std::runtime_error("Comoving orbit tracking drifted");
        }
        const auto& SmokeScene = _World.Scene.GetParameters();
        const double Times[] = {0.0, 0.5 * SmokeScene.MergeEnd, SmokeScene.MergeEnd,
                                SmokeScene.MergeEnd + 100.0, SmokeScene.SettleEnd + 100.0};
        unsigned int Next = unsigned(_FrameCount / SmokeInterval);
        if (std::getenv("NPGS_SKY_SMOKE")) { Quit(); return; }
        if (Next >= (_World.Catalog ? 7u : unsigned(std::size(Times))))
        {
            Quit();
        }
        else
        {
            if (std::getenv("NPGS_GEODESIC_SMOKE"))
            {
                // 从实际目录的静止镜头出发，沿视线起步，在类空段翻转时间投影。
                auto Single = SingleCameraFrame();
                double A = Single ? Single->A : 0.0;
                double Q = Single ? std::sqrt(std::abs(Single->Q2)) : 0.0;
                double Rapidity = std::atanh(.995);
                auto Look = _FreeCamera->GetOrientation();
                if (Next == 1 || Next == 6) ToggleWorldGeodesic();
                if (Next == 2) _Geodesic.ApplyRapidity(Rapidity, true, Look, A, Q);
                if (Next == 4)
                {
                    _Geodesic.LookSpacelike(.035, -.02);
                    _Geodesic.RollSpacelike(.45);
                    _Geodesic.ApplyRapidity(2 * Rapidity, true, Look, A, Q);
                }
                if (Next == 3 || Next == 4)
                {
                    if (!_Geodesic.StartCausalBridge(A, Q)) throw std::runtime_error("World manual bridge unavailable");
                    _Geodesic.AdvanceBridge(FGeodesicCamera::BridgeDuration);
                }
                if (Next == 5 && (!_World.ObserverValid || _World.Gpu.CausalSign != -1
                    || !_Geodesic.IsPastDirected() || !(_Geodesic.Tangent().w < 0)
                    || !(_World.Gpu.CameraFrame[0].w > 0) || _World.Gpu.CameraTopology.w != -1))
                    throw std::runtime_error("Expected past-directed motion, future-directed photons and negative receiver energy");
            }
            else if (_World.Catalog)
            {
                if (std::getenv("NPGS_VISIBILITY_SMOKE"))
                {
                    const double Distances[] = {100000.0, 10000.0, 1000.0, 10000.0, 100000.0, 100000.0, 100000.0};
                    _World.Fov = Next == 5 ? 6.0f : Next == 6 ? 0.6f : 60.0f;
                    SetWorldView(_World.Catalog->InitialBlackHole().Id,
                        Distances[Next] * World::LightYearMeters / _World.Scene.GetParameters().HoleRadiusMeters);
                    return;
                }
                if (std::getenv("NPGS_GIANT_DISTANCE_SMOKE"))
                {
                    const World::FCatalogStar* Giant = nullptr;
                    for (const auto& Star : _World.Catalog->Stars())
                        if (Star.Appearance == World::EStellarAppearance::Giant
                            && (!Giant || Star.VisualIntensity > Giant->VisualIntensity)) Giant = &Star;
                    SetWorldView(Giant->Id, std::ldexp(8.0, int(Next)) * Giant->RadiusMeters
                        / _World.Scene.GetParameters().HoleRadiusMeters);
                    return;
                }
                if (Next == 1) SetWorldView(_World.Scene.ActiveBlackHole(), 2000.0);
                if (Next == 2)
                {
                    for (const auto& Star : _World.Catalog->Stars())
                        if (Star.Appearance == World::EStellarAppearance::BlackHole && Star.Position.X > World::FCoordinate{})
                        { SetWorldView(Star.Id, 40.0); break; }
                }
                if (Next >= 3 && Next <= 5)
                {
                    auto Kind = Next == 3 ? World::EStellarAppearance::Giant : Next == 4
                        ? World::EStellarAppearance::NeutronStar : World::EStellarAppearance::Disk;
                    for (const auto& Star : _World.Catalog->Stars())
                        if (Star.Appearance == Kind)
                        {
                            SetWorldView(Star.Id, 4.0 * Star.RadiusMeters / _World.Scene.GetParameters().HoleRadiusMeters);
                            break;
                        }
                }
                if (Next == 6)
                {
                    // 远景的固定曝光捕获，避免只有三帧时仍继承近景恒星的自动曝光。
                    _Renderer->GetCameraSettings().MeteringMode = 0;
                    _Renderer->GetDisplaySettings().ExposureEV = 20.0f;
                    SetWorldView(_World.Catalog->InitialBlackHole().Id,
                        50.0 * World::LightYearMeters / _World.Scene.GetParameters().HoleRadiusMeters);
                }
            }
            else if (std::getenv("NPGS_ORBIT_SMOKE"))
            {
                if (Next == 1) SetWorldView(World::FlybyId, 2000.0);
                if (Next == 2) SetWorldView(World::MovingSurfaceId, 400.0);
                if (Next == 3)
                {
                    auto BeforeSwitch = WorldCameraPosition();
                    _FreeCamera->ProcessModeChange();
                    SyncWorldOrbit();
                    if (glm::length(WorldCameraPosition() - BeforeSwitch) > 1e-6 * P.HoleRadiusMeters)
                        throw std::runtime_error("Orbit/free switch moved the camera");
                }
                if (Next == 4)
                {
                    SetWorldView(World::MovingSurfaceId, 400.0);
                    auto BeforeSwitch = WorldCameraPosition();
                    SetWorldReference(World::FlybyId);
                    if (glm::length(WorldCameraPosition() - BeforeSwitch) > 1e-6 * P.HoleRadiusMeters)
                        throw std::runtime_error("Orbit reference switch moved the camera");
                    // 转心平滑尚未结束时不要求居中；第五幅使用最终锁定姿态。
                    _FreeCamera->TeleportOrbit(30.0f, 70.0f);
                }
            }
            else if (std::getenv("NPGS_FREE_NAVIGATION_SMOKE"))
            {
                // 五组连续真实按键由 ProcessWorldInput 注入，不重置相机或标架。
            }
            else if (std::getenv("NPGS_OBSERVER_SMOKE"))
            {
                SetWorldReference(Next == 1 ? World::FlybyId : World::NoObject);
                _World.FollowVelocity = Next >= 2;
            }
            else
            {
                _World.TimeSeconds = Times[Next] * _World.Scene.TimeUnitSeconds();
                SetWorldView(Next < 3 ? World::PrimaryId : World::PairId, 40.0);
            }
        }
    }
    if (_CurrentTime - _PreviousTime >= 1.0)
    {
        glfwSetWindowTitle(_Window, (_WindowTitle + " | World scene | " + std::to_string(_FramesPerSecond)).c_str());
        _FramesPerSecond = 0;
        _PreviousTime = _CurrentTime;
    }
}

void FApplication::ToggleWorldGeodesic()
{
    if (!_World.ObserverValid || !_World.Observer.Ready) return;
    auto Single = SingleCameraFrame();
    if (_bGeodesicMode)
    {
        if (_Geodesic.BridgeActive) return;
        _bGeodesicMode = false;
        _World.Observer = ReadCameraGeodesic(Single ? &*Single : nullptr);
        if (Single)
        {
            _World.TimeSeconds = _World.Observer.Event.TimeSeconds;
            _World.Clock = _World.Epoch + World::FDuration::FromDouble(_World.TimeSeconds);
        }
        else _World.Observer.Event.TimeSeconds = _World.TimeSeconds;
        auto View = _Geodesic.CameraView(_FreeCamera->GetOrientation());
        _World.Observer.Frame *= View;
        if (!_Geodesic.UsesSpacelikeView()) _World.Observer.Frame[3] = -_World.Observer.Frame[3];
        _World.Observer.OpticalScale *= std::abs(View[0].x);
        _World.FreeFrame.Inherit(_World.Observer);
        _FreeCamera->SetOrientation(glm::quat(1, 0, 0, 0));
        SetWorldReference(_World.Reference);
    }
    else if (_World.Observer.OpticalScale > 1e-7)
    {
        if (_BlackHoleDemo && !_DemoBinary) SyncGeodesicParameters();
        else _Geodesic.CameraCharge = 0.0;
        if (Single)
        {
            auto Local = World::ToLocalObserver(Single->Chart, _World.Observer);
            Local.Event.w += Single->TimeOffset;
            glm::dvec3 X(Local.Event);
            auto Point = KerrPoint(X, Single->A, _Geodesic.UniverseSign, _Geodesic.IsOutgoing);
            double Difference = Single->OpticalFactor(Point) - (Point.R - Single->Q2) / Point.Sigma;
            if (Difference != 0.0) Local.Frame = Point.ChangeFactor(Difference) * Local.Frame;
            _Geodesic.Geometry = {};
            _Geodesic.ReachedInnerHorizon = false;
            if (_Geodesic.IsOutgoing) Single->ChangeOutgoingOrigin(Local.Event, Local.Frame, false);
            _Geodesic.SetFrame(Local.Event, Local.Frame / Local.OpticalScale, Local.CausalSign);
        }
        else
        {
            auto Parameters = World::MakeCpuScene(_World.Scene, _World.Observer, _World.TimeSeconds);
            _Geodesic.SetFrame(Parameters.CameraEvent, _World.Observer.Frame / _World.Observer.OpticalScale, _World.Observer.CausalSign);
            World::ConfigureWorldGeometry(_Geodesic, Parameters);
        }
        if (_World.Observer.CausalSign > 0)
        {
            auto Orientation = glm::dquat(glm::conjugate(_FreeCamera->GetOrientation()));
            _Geodesic.CompactView = _World.FreeFrame.LensRotation(Orientation);
            // 原测地紧致坐标使用前轴，自由镜头矩阵使用后轴。
            for (int Axis = 0; Axis < 3; ++Axis) _Geodesic.CompactView[Axis].z *= -1.0;
            _Geodesic.SpacelikeMode = 0;
            _Geodesic.SpacelikeChart = _Geodesic.CompactView[2].z < 0.0 ? -1 : 1;
        }
        std::fill(std::begin(_Geodesic.ProperAcceleration), std::end(_Geodesic.ProperAcceleration), 0.0);
        _Geodesic.ViewOrientation = _FreeCamera->GetOrientation();
        _FreeCamera->SetCameraMode(false);
        _bGeodesicMode = true;
    }
}

void FApplication::ProcessWorldInput()
{
    if (std::getenv("NPGS_FREE_NAVIGATION_SMOKE"))
    {
        using Camera = System::Spatial::FCamera;
        unsigned int Phase = unsigned(_FrameCount / WorldSmokeInterval());
        double Speeds[] = {1.2, 10.0, 100.0, 1.0, 0.0};
        _FreeCamera->SetMovementSpeed(float(Speeds[std::min(Phase, 4u)]));
        if (Phase < 4) _FreeCamera->ProcessKeyboard(Phase == 2 ? Camera::EMovement::kBack : Camera::EMovement::kForward);
        if (Phase == 1) _FreeCamera->ProcessKeyboard(Camera::EMovement::kLeft);
    }
    if (std::getenv("NPGS_OBSERVER_SMOKE"))
    {
        unsigned int Phase = unsigned(_FrameCount / WorldSmokeInterval());
        double Beta = Phase == 2 ? 0.7 : (Phase == 3 ? 1.2 : 0.0);
        _FreeCamera->SetMovementSpeed(float(Beta * _World.PlaybackRate / _World.Scene.TimeUnitSeconds()));
        if (Beta > 0.0) _FreeCamera->ProcessKeyboard(System::Spatial::FCamera::EMovement::kRight);
    }
    ImGuiIO& IO = ImGui::GetIO();
    if (!IO.WantCaptureMouse && ImGui::IsMouseDoubleClicked(ImGuiMouseButton_Left)
        && _World.ObserverValid && !_bHideUIAndMouse && !_bRightMousePressedInWorld)
    {
        auto Target = PickWorldTarget(IO.MousePos.x, IO.MousePos.y);
        if (Target != World::NoObject) FocusWorldTarget(Target);
    }
    if (!IO.WantCaptureMouse && !_bHideUIAndMouse)
    {
        for (int Button = ImGuiMouseButton_Middle; Button < IM_ARRAYSIZE(IO.MouseDown); ++Button)
        {
            if (ImGui::IsMouseReleased(Button)
                && IO.MouseDragMaxDistanceSqr[Button] < IO.MouseDragThreshold * IO.MouseDragThreshold)
                SelectWorldTarget(IO.MousePos.x, IO.MousePos.y);
        }
    }
    bool C = glfwGetKey(_Window, GLFW_KEY_C) == GLFW_PRESS;
    if (C && !_World.WasCDown && !IO.WantCaptureKeyboard && _bGeodesicMode)
    {
        _Geodesic.ViewOrientation = _FreeCamera->GetOrientation();
        auto Single = SingleCameraFrame();
        _Geodesic.StartCausalBridge(Single ? Single->A : 0.0, Single ? std::sqrt(std::abs(Single->Q2)) : 0.0);
    }
    _World.WasCDown = C;
}

void FApplication::DrawWorldUI()
{
    ImGui::SetNextWindowPos(ImVec2(360.0f, 20.0f), ImGuiCond_Once);
    ImGui::SetNextWindowCollapsed(true, ImGuiCond_Once);
    ImGui::SetNextWindowSize(ImVec2(380.0f, 0.0f), ImGuiCond_FirstUseEver);
    ImGui::Begin("世界场景");
#ifdef NPGS_SINGLE_FILE_DEMO
    auto Active = _World.Scene.ActiveBlackHole();
    auto Policy = _World.Catalog->CompactPolicy(Active);
    int Selected = Policy.x;
    if (ImGui::Combo("单文件着色器", &Selected, "Hamilton\0分离变量\0"))
        _World.Scene.SetSinglePolicy(Active, Selected, Policy.y);
    ImGui::TextDisabled("六面天空盒");
#else
    if (ImGui::Button("返回模式选择"))
    {
        _Startup = true;
        _Renderer->SetSceneEnabled(false);
        _bHideUIAndMouse = false;
    }
    if (_BlackHoleDemo)
    {
        ImGui::TextUnformatted(_DemoBinary ? "黑洞演示 · 双洞" : "黑洞演示 · 单洞");
        ImGui::TextUnformatted(_DemoBackground == 1 ? "背景：旧天空盒" : "背景：固定光栅星空");
        ImGui::TextDisabled("切换天体或天空请返回模式选择。");
    }
    if (_Renderer && !_Renderer->IsWorldSkyReady())
        ImGui::TextUnformatted("正在准备目标星空……");
#endif
    if (!_BlackHoleDemo && _World.Catalog && ImGui::CollapsingHeader("黑洞与恒星场景", ImGuiTreeNodeFlags_DefaultOpen))
    {
        for (unsigned Index = 0; Index < _World.WorldBookmarks.size(); ++Index)
            if (ImGui::Selectable(_World.WorldBookmarks[Index].Name.c_str(), _World.ShowcaseIndex == int(Index)))
                SetWorldShowcase(Index);
        if (_World.ShowcaseIndex >= 0 && unsigned(_World.ShowcaseIndex) < _World.WorldBookmarks.size())
        {
            const auto& Bookmark = _World.WorldBookmarks[_World.ShowcaseIndex];
            ImGui::Text("最近原有天体边界：%.3f ly", _World.ShowcaseSites[_World.ShowcaseIndex].ClearanceMeters
                / double(World::LightYearMeters));
            auto Definitions = _World.Scene.DefinitionsForObject(Bookmark.Target);
            for (const auto& D : Definitions)
            {
                bool Binary = D.Motion == World::EObjectMotion::Binary;
                if (ImGui::Button(Binary ? "绕转双洞质心" : "绕转黑洞")) SetWorldView(D.Object.Id, 40.0);
                if (Binary)
                {
                    ImGui::SameLine();
                    if (ImGui::Button("主洞")) SetWorldView(D.Object.Binary.Members[0], 12.0);
                    ImGui::SameLine();
                    if (ImGui::Button("伴洞")) SetWorldView(D.Object.Binary.Members[1], 12.0);
                }
            }
            if (const auto* Star = _World.Catalog->Find(Bookmark.Companion))
                if (ImGui::Button("绕转恒星"))
                    SetWorldView(Star->Id, 3.0 * Star->RadiusMeters / _World.Scene.GetParameters().HoleRadiusMeters);
            ImGui::TextDisabled("切换只定位天体；世界时间及各天体参数保持不变。");
        }
    }
    for (const auto& Definition : _World.Scene.DescribeObjects())
    {
        if (!Definition.Object.Enabled || Definition.Motion != World::EObjectMotion::Binary) continue;
        const auto& Object = Definition.Object;
        const auto& Data = Object.Binary;
        ImGui::PushID(int(Object.Id));
        if (ImGui::TreeNodeEx("轨道演化", ImGuiTreeNodeFlags_DefaultOpen))
        {
            double Unit = Definition.LengthUnitMeters / World::SpeedOfLight;
            double Mass = Data.PrimaryMass + Data.SecondaryMass;
            double Time = (_World.TimeSeconds - Object.EpochSeconds) / (Unit * Mass);
            auto SetTime = [&](double Value) {
                if (!std::isfinite(Value)) return;
                // 编辑的是此天体的轨道历元；世界时钟和其他天体不随选择或重置改变。
                _World.Scene.SetObjectEpoch(Object.Id, _World.TimeSeconds - Value * Unit * Mass);
                _bGeodesicMode = false;
                _World.FreeFrame.Initialized = false;
                if (_Renderer) _Renderer->ResetHistory();
            };
            ImGui::TextUnformatted(Object.Name.c_str());
            if (ImGui::InputDouble("轨道时刻 M/c", &Time, 10.0, 100.0, "%.3f")) SetTime(Time);
            if (ImGui::Button("此天体回到初态")) SetTime(0.0);
            World::Binary::FBinaryMotion Orbit(Data.Separation, Data.PrimaryMass, Data.PrimarySpin,
                Data.SecondarySpin, Data.SecondaryMass, Data.PrimaryCharge, Data.SecondaryCharge, Data.Conic);
            if (std::isfinite(Orbit.SYS.tc))
            {
                ImGui::SameLine();
                if (ImGui::Button("合并前 20M"))
                {
                    SetTime(Orbit.SYS.tc / Mass - 20.0);
                    SetWorldView(Object.Id, 30.0 * Definition.LengthUnitMeters
                        / _World.Scene.GetParameters().HoleRadiusMeters);
                }
            }
            ImGui::TextDisabled("仅调整此天体的轨道历元，保留其参数与世界时间。");
            ImGui::TreePop();
        }
        ImGui::PopID();
    }
    const char* Stages[] = {"两个独立单洞", "转入联合对象", "双洞", "转入合并遗迹", "遗迹单洞"};
    auto Snapshot = _World.Scene.Evaluate(_World.TimeSeconds, _World.TimeSeconds);
    if (!_BlackHoleDemo && _World.Catalog)
    {
        ImGui::Text("目录天体：%zu", _World.Catalog->Stars().size());
        auto& Visibility = _World.Catalog->Visibility;
        ImGui::Checkbox("按亮度优先加载", &Visibility.Enabled);
        float LogBrightness = std::log10(Visibility.PixelBrightness);
        if (ImGui::SliderFloat("优先加载亮度 log10(Y)", &LogBrightness, -14.0f, 4.0f, "%.2f"))
            Visibility.PixelBrightness = std::pow(10.0f, LogBrightness);
        ImGui::TextDisabled("曝光前 Y：%.2e；低于门槛仍保留光量", Visibility.PixelBrightness);
        ImGui::SliderFloat("预取亮度 / 优先亮度", &Visibility.Hysteresis, 0.1f, 1.0f, "%.2f");
        ImGui::Text("驻留：%zu，查询页：%zu", _World.Catalog->ActiveCount, _World.Catalog->VisitedNodes);
        auto& Guides = _Renderer->GetGuideSettings();
        ImGui::Checkbox("双星、行星与卫星轨道", &Guides.Orbits);
        if (Guides.Orbits)
        {
            ImGui::Checkbox("天体遮挡轨道线", &Guides.Occluded);
            ImGui::SliderFloat("轨道线宽（像素）", &Guides.Width, 0.75f, 4.0f, "%.2f");
            ImGui::SliderFloat("轨道亮度", &Guides.Opacity, 0.0f, 1.0f, "%.2f");
            ImGui::TextDisabled("可见轨道：%zu，线段：%zu", _World.Catalog->GuideOrbitCount, _Renderer->GuideSegmentCount());
        }
        if (Visibility.Conservative) ImGui::TextDisabled("特殊观者：保守保留完整目录");
        else if (Visibility.LensQueries) ImGui::TextDisabled("强场：出射光线查询独立天空索引");
        ImGui::Text("宇宙年代：%.9g yr", _World.Clock.SinceEpoch.ToDouble() / World::JulianYearSeconds);
        auto& Context = _World.Observation;
        bool ReceiverMode = Context.Mode == World::EObservationMode::Receiver;
        ImGui::BeginDisabled(Context.Receiver == World::NoObject);
        if (ImGui::Checkbox("采用实控接收者的观测延迟", &ReceiverMode))
            Context.Mode = ReceiverMode ? World::EObservationMode::Receiver : World::EObservationMode::Universal;
        ImGui::EndDisabled();
        auto Receiver = _World.SelectedObject;
        bool CanReceive = _World.Catalog && (_World.Catalog->Find(Receiver) || _World.Catalog->FindSystem(Receiver));
        ImGui::BeginDisabled(!CanReceive);
        if (ImGui::Button("将选中天体设为信息接收者")) Context.Receiver = Receiver;
        ImGui::EndDisabled();
        if (Context.Receiver) ImGui::Text("信息接收者 ID：%u", Context.Receiver);
        if (!_World.Catalog->ObservationReady() || !Snapshot.Ready || !_World.Observer.Ready)
            ImGui::TextDisabled("观测历史正在准备，当前显示临时状态");
    }
    if (_World.Scene.ActiveBlackHole() == World::NoObject) ImGui::Text("阶段：%s", Stages[int(Snapshot.PairStage)]);
    ImGui::Checkbox("暂停", &_World.Paused);
    double Timeline = _World.TimeSeconds;
    if (ImGui::InputDouble("世界局部时间（s）", &Timeline, 1.0, 100.0, "%.6f") && std::isfinite(Timeline))
    {
        _World.TimeSeconds = Timeline;
        _World.Clock = _World.Epoch + World::FDuration::FromDouble(Timeline);
        _bGeodesicMode = false;
    }
    if (_World.Catalog)
    {
        double Rate = _World.PlaybackRate;
        if (ImGui::InputDouble("模拟秒 / 现实秒", &Rate, 1.0, 100.0, "%.6g") && std::isfinite(Rate))
            _World.PlaybackRate = std::clamp(Rate, _BlackHoleDemo && !_DemoBinary ? -1e12 : 0.0, 1e12);
    }
    else
    {
        ImGui::InputDouble("模拟秒 / 现实秒", &_World.PlaybackRate, 10.0, 100.0, "%.1f");
        _World.PlaybackRate = std::clamp(_World.PlaybackRate, 0.01, 1000.0);
    }
    if (!_BlackHoleDemo)
    {
        ImGui::SliderFloat("视场", &_World.Fov, 0.0001f, 140.0f, "%.4f", ImGuiSliderFlags_Logarithmic);
        ImGui::SliderFloat("追踪质量", &_World.Quality, 0.5f, 4.0f, "%.2f");
    }
    bool Prepass = _Settings.BlackHoleArgs.Prepass != 0;
    if (ImGui::Checkbox("低分辨率预计算", &Prepass)) _Settings.BlackHoleArgs.Prepass = Prepass ? 1 : 0;
    if (ImGui::IsItemHovered()) ImGui::SetTooltip("平滑区域复用引力出口状态，后续光源仍逐像素采样；捕获边界和不可靠区域完整追踪。网格/诊断模式不复用。");
    ImGui::Checkbox("引力透镜细弧", &_Settings.LensedStarArcs);
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("使用历史版本的源平面等宽星点过滤，在强透镜区形成细弧。关闭后使用二维像素过滤。");
    if (!_BlackHoleDemo)
    {
        ImGui::Checkbox("行星体积云", &_Settings.PlanetVolumetricClouds);
        if (ImGui::IsItemHovered())
            ImGui::SetTooltip("关闭近景体积云步进，太空俯瞰保留简化云层。云天气、地表云影及照明数据保留。");
    }
    if (ImGui::InputFloat("细弧触发角尺度（微弧度）", &_Settings.LensedStarArcThresholdMicroradians,
        1.0f, 10.0f, "%.3f"))
        _Settings.LensedStarArcThresholdMicroradians = std::max(0.0f, _Settings.LensedStarArcThresholdMicroradians);
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("固定触发尺度，不随星表或附近天体变化。数值越大，触发范围越宽；不改变增强核宽度。");
    ImGui::Checkbox("双洞远区轨道平滑", &_World.Scene.FilterBinaryOrbit);
    if (ImGui::IsItemHovered())
        ImGui::SetTooltip("仅影响旋近双洞：按位置平滑远区轨道，减弱步长变化引起的波纹。\n近场保留双洞运动，远场平滑快速轨道相位；默认开启。");
    if (!_bGeodesicMode && !_FreeCamera->GetCameraMode())
    {
        int Mode = _World.FollowVelocity ? 1 : 0;
        if (ImGui::Combo("自由观者", &Mode, "相对参考系静态\0即时四速跟随\0")) _World.FollowVelocity = Mode != 0;
        auto Name = [&](World::FObjectId Id) -> const char* {
            if (Id == World::NoObject) return "CMB 静止系";
            const auto* Node = World::FindSelectionNode(Snapshot.Nodes, Id);
            return Node ? Node->Name.c_str() : "所选天体";
        };
        if (ImGui::BeginCombo("静止参考", Name(_World.Reference)))
        {
            auto Select = [&](World::FObjectId Id) {
                if (ImGui::Selectable(Name(Id), _World.Reference == Id))
                    SetWorldReference(Id);
            };
            Select(World::NoObject);
            for (const auto& Node : Snapshot.Nodes)
                if (Node.Selectable) Select(Node.Id);
            ImGui::EndCombo();
        }
    }
    bool Joint = _BlackHoleDemo && _DemoBinary && _World.Gpu.Domains.front().Motion == World::EDomainMotion::Binary;
    if (!Joint && ImGui::TreeNode("单洞传播与内容"))
    {
        auto& Args = _Settings.BlackHoleArgs;
        Args.Grid = Args.Grid > 0 ? 1 : 0;
        ImGui::Combo("参考网格", &Args.Grid, "关闭\0彩色网格\0");
        if (!_BlackHoleDemo)
        {
            ImGui::SliderFloat("背景频移上限", &Args.BackShiftMax, 1.0f, 10000.0f, "%.3f",
                ImGuiSliderFlags_Logarithmic | ImGuiSliderFlags_AlwaysClamp);
            ImGui::Combo("热扰动", &Args.EnableHeatHaze, "关闭\0开启\0");
            if (Args.EnableHeatHaze)
                ImGui::SliderFloat("热扰动强度", &Args.HeatHaze, 0.0f, 1.0f);
            ImGui::Combo("偏振", &Args.Polarization, "关闭\0偏振方向\0偏振片\0");
            if (Args.Polarization == 2)
                ImGui::SliderAngle("偏振片角度", &Args.PolarizationAngle, 0.0f, 180.0f);
        }
        for (const auto& Object : Snapshot.Objects)
        {
            if (Object.Kind != World::EObjectKind::SingleBlackHole && Object.Kind != World::EObjectKind::BinaryBlackHole) continue;
            ImGui::PushID(int(Object.Id));
            ImGui::TextUnformatted(Object.Name.c_str());
            const bool SingleDemo = _BlackHoleDemo && !_DemoBinary;
            if (SingleDemo)
                ImGui::TextDisabled("最大延拓%s", Args.Whitehole ? "已开启" : "已关闭");
            bool Materials = (Object.Content & 1) != 0;
            bool Extension = (Object.Content & 2) != 0;
            bool Binary = Object.Kind == World::EObjectKind::BinaryBlackHole;
            bool Dynamic = Object.BinaryMember || Binary;
            if (Object.MotionSource != World::NoObject && _World.Catalog)
                if (const auto* Source = _World.Catalog->Find(Object.MotionSource))
                    Dynamic = Dynamic || Source->Motion != 0;
            ImGui::Checkbox("盘与喷流", &Materials);
            if (!SingleDemo)
            {
                ImGui::BeginDisabled(Dynamic);
                ImGui::Checkbox("最大延拓", &Extension);
                ImGui::EndDisabled();
                ImGui::TextDisabled("传播方法  %s", Binary || Object.Method == World::HamiltonMethod
                    ? "Hamilton" : "分离变量");
                if (Dynamic) ImGui::TextDisabled("含时轨道未定义最大延拓。");
            }
            int Content = (Materials ? 1 : 0) | (Extension ? 2 : 0);
            if (Content != Object.Content) _World.Scene.SetSinglePolicy(Object.Id, Object.Method, Content);
            ImGui::PopID();
        }
        ImGui::TreePop();
    }
    if (!_BlackHoleDemo) ImGui::SliderFloat("镜头平滑", &_Settings.CameraSmoothing, 1.0f, 60.0f);
    ImGui::Checkbox(_BlackHoleDemo ? "测地终止时自动回到绕转" : "单洞内视界或测地终止时自动回到绕转",
        &_Settings.AutoOrbitOnGeodesicFailure);
    if (_bGeodesicMode)
    {
        auto Single = SingleCameraFrame();
        bool HasStaticObserver;
        double Speed = _Geodesic.LocalSpeed(Single ? Single->A : 0.0,
            Single ? std::sqrt(std::abs(Single->Q2)) : 0.0, &HasStaticObserver);
        if (std::isnan(Speed)) ImGui::TextUnformatted("静态参考速度未定义");
        else if (!HasStaticObserver) ImGui::Text("速度参数 %.6g c", Speed);
        else ImGui::Text("静态参考速度 %.6g c", Speed);
        DrawTimeDirectionHint();
        if (_Geodesic.UsesSpacelikeView())
        {
            int Mode = _Geodesic.SpacelikeMode;
            if (ImGui::Combo("类空镜头", &Mode, "紧致方向\0有限 Lorentz\0")) _Geodesic.SetSpacelikeMode(Mode);
        }
    }
    ImGui::Combo("显示", &_World.Debug, _BlackHoleDemo && !_DemoBinary
        ? "画面\0光路事件与热扰动\0初始四动量\0积分步数\0背景频移\0致密星表面\0半屏放大率\0"
        : _BlackHoleDemo ? "画面\0域次数与截断\0"
        : "画面\0域次数与截断\0光路事件与热扰动\0初始四动量\0积分步数\0背景频移\0致密星表面\0半屏放大率\0");
    if (_World.Catalog)
    {
        if (ImGui::Button("最近黑洞"))
        {
            auto Camera = _World.Scene.GlobalOrigin().Offset(WorldCameraPosition());
            auto Id = _World.Catalog->NearestBlackHole(Camera,
                std::numeric_limits<double>::infinity(), World::NoObject);
            if (Id != World::NoObject) SetWorldView(Id, 40.0);
        }
        if (ImGui::Button("所选恒星近景"))
        {
            if (const auto* Star = _World.Catalog->Find(_World.SelectedObject))
            {
                double Distance = std::max(40.0, 4.0 * Star->RadiusMeters / _World.Scene.GetParameters().HoleRadiusMeters);
                SetWorldView(Star->Id, Distance);
            }
        }
    }
    if (ImGui::TreeNode("附近天体"))
    {
        for (const auto& Node : Snapshot.Nodes)
        {
            if (!Node.Selectable) continue;
            ImGui::PushID(int(Node.Id));
            if (ImGui::Button(Node.Name.c_str()))
                SetWorldView(Node.Id, std::max(40.0, 4.0 * Node.RadiusMeters / _World.Scene.GetParameters().HoleRadiusMeters));
            ImGui::PopID();
        }
        ImGui::TreePop();
    }
    ImGui::TextUnformatted(_World.Catalog ? "双击进入绕转；滚轮缩放；左拖绕转"
        : "双击进入绕转；滚远退回上级质心；左拖绕转");
    ImGui::Text("右键查看信息，右拖摆头；中键归零");
    ImGui::Text("WASD/RF 移动或推力，Shift 加速，T 自由/绕转");
    ImGui::Text("G 测地模式，C 手动跨类光（接近光速时）");
    ImGui::Text("观者：%s，目标 ID：%u", _bGeodesicMode
        ? (_World.Observer.CausalSign < 0 ? "类时测地" : "类空测地")
        : (_FreeCamera->GetCameraMode() ? "相对绕转中心静态"
            : (_World.FollowVelocity ? "自由：即时四速" : "自由：参考系静态")),
        (_FreeCamera->GetCameraMode() ? _World.Reference : World::NoObject));
    if (!_World.ObserverValid)
    {
        ImGui::TextColored(ImVec4(1.0f, 0.4f, 0.2f, 1.0f), "当前位置观者无效；可移动相机或选择预设视点");
    }
    if ((_Geodesic.UnadvancedTime * _World.Scene.GetParameters().HoleRadiusMeters) != 0.0)
    {
        ImGui::Text("尚未推进的参数长度：%.4g m", (_Geodesic.UnadvancedTime * _World.Scene.GetParameters().HoleRadiusMeters));
    }
    ImGui::End();
}
}

#include "SolarSystemTest.inl"

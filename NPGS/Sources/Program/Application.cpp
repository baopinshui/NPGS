#include "Application.h"
#include "BlackHoleRenderer.h"
#include "Engine/Core/Runtime/Graphics/Renderers/PipelineManager.h"

#include <cmath>
#include <cstdio>
#include <sstream>
#include <cstdlib>
#include <utility>
#include "Engine/Utils/Logger.h"
#include "Engine/Core/System/UI/Screens/MainMenuScreen.h"
#include "Engine/Core/System/UI/Screens/GameScreen.h"

namespace Npgs
{
namespace Grt = Runtime::Graphics;
namespace SysSpa = System::Spatial;

namespace
{
void DrawLuminanceCurve(FLuminanceCurve& Curve, double PixelSolidAngle)
{
    struct FReference
    {
        const char* Name;
        double Temperature, Radius;
        ImU32 Color;
        float SurfaceLog = FLuminanceCurve::Reference(Temperature);
    };
    static const FReference References[]{
        {"红矮星", 2000.0, 0.08, IM_COL32(235, 100, 85, 210)},
        {"太阳", 5772.0, 1.0, IM_COL32(235, 205, 110, 210)},
        {"WR 星", 250000.0, 20.0, IM_COL32(115, 175, 255, 210)}};
    auto ReferenceValue = [&](const FReference& Reference)
    {
        double AngularRadius = Reference.Radius * 6.957e8 / 9.4607304725808e16;
        double Coverage = std::min(1.0, 3.141592653589793 * AngularRadius * AngularRadius / PixelSolidAngle);
        return Reference.SurfaceLog + float(std::log2(Coverage));
    };
    if (ImGui::Button("重置直线"))
    {
        Curve.Points[0] = {0.0f, 0.0f};
        Curve.Points[1] = {1.0f, 1.0f};
        Curve.Count = 2;
        Curve.Selected = -1;
    }
    ImGui::SameLine();
    if (ImGui::Button("范围适配 10 光年参考"))
    {
        Curve.Minimum = ReferenceValue(References[0]);
        Curve.Maximum = ReferenceValue(References[2]);
    }
    float Limits[]{Curve.Minimum * 0.3010299957f, Curve.Maximum * 0.3010299957f};
    if (ImGui::DragFloat2("坐标范围（log10 Y）", Limits, 0.05f, -30.0f, 25.0f, "%.2f")
        && Limits[1] - Limits[0] >= 0.1f)
    {
        Curve.Minimum = Limits[0] / 0.3010299957f;
        Curve.Maximum = Limits[1] / 0.3010299957f;
    }
    ImGui::TextDisabled("横轴：输入亮度；纵轴：输出亮度（双对数）");
    float Width = std::max(260.0f, ImGui::GetContentRegionAvail().x);
    ImVec2 Origin = ImGui::GetCursorScreenPos();
    ImVec2 Start(Origin.x + 54.0f, Origin.y + 25.0f);
    ImVec2 Size(Width - 66.0f, 230.0f);
    ImGui::InvisibleButton("##LuminanceCurve", ImVec2(Width, 285.0f),
        ImGuiButtonFlags_MouseButtonLeft | ImGuiButtonFlags_MouseButtonRight);
    auto* Draw = ImGui::GetWindowDrawList();
    auto Screen = [&](float X, float Y) { return ImVec2(Start.x + X * Size.x, Start.y + (1.0f - Y) * Size.y); };
    auto Mouse = ImGui::GetIO().MousePos;
    float X = (Mouse.x - Start.x) / Size.x;
    float Y = 1.0f - (Mouse.y - Start.y) / Size.y;
    bool Inside = X >= 0.0f && X <= 1.0f && Y >= 0.0f && Y <= 1.0f;
    int Hovered = -1;
    float Nearest = 100.0f;
    for (int I = 0; I < Curve.Count; ++I)
    {
        auto P = Screen(Curve.Points[I].X, Curve.Points[I].Y);
        float Distance = (P.x - Mouse.x) * (P.x - Mouse.x) + (P.y - Mouse.y) * (P.y - Mouse.y);
        if (Distance < Nearest) { Nearest = Distance; Hovered = I; }
    }
    if (ImGui::IsItemHovered() && ImGui::IsMouseClicked(ImGuiMouseButton_Right)
        && Hovered > 0 && Hovered + 1 < Curve.Count)
    {
        for (int I = Hovered; I + 1 < Curve.Count; ++I) Curve.Points[I] = Curve.Points[I + 1];
        --Curve.Count;
        Curve.Selected = -1;
    }
    if (ImGui::IsItemActivated() && ImGui::IsMouseDown(ImGuiMouseButton_Left))
    {
        Curve.Selected = Hovered;
        if (Hovered < 0 && Inside && Curve.Count < FLuminanceCurve::Capacity)
        {
            int I = 1;
            while (I < Curve.Count && Curve.Points[I].X < X) ++I;
            if (I < Curve.Count && X - Curve.Points[I - 1].X >= 0.01f && Curve.Points[I].X - X >= 0.01f)
            {
                for (int J = Curve.Count; J > I; --J) Curve.Points[J] = Curve.Points[J - 1];
                Curve.Points[I] = {X, Y};
                ++Curve.Count;
                Curve.Selected = I;
            }
        }
    }
    if (ImGui::IsItemActive() && ImGui::IsMouseDown(ImGuiMouseButton_Left) && Curve.Selected >= 0)
    {
        int I = Curve.Selected;
        Curve.Points[I].Y = std::clamp(Y, 0.0f, 1.0f);
        if (I > 0 && I + 1 < Curve.Count)
            Curve.Points[I].X = std::clamp(X, Curve.Points[I - 1].X + 0.01f, Curve.Points[I + 1].X - 0.01f);
    }
    Draw->AddRectFilled(Screen(0, 1), Screen(1, 0), IM_COL32(15, 20, 27, 255));
    for (int I = 0; I <= 4; ++I)
    {
        float T = float(I) / 4.0f;
        Draw->AddLine(Screen(T, 0), Screen(T, 1), IM_COL32(55, 65, 75, 200));
        Draw->AddLine(Screen(0, T), Screen(1, T), IM_COL32(55, 65, 75, 200));
        char Label[32];
        std::snprintf(Label, sizeof(Label), "10^%.1f", (Curve.Minimum + T * (Curve.Maximum - Curve.Minimum)) * 0.3010299957f);
        auto Bottom = Screen(T, 0);
        Draw->AddText(ImVec2(Bottom.x - 20, Bottom.y + 5), IM_COL32(170, 180, 190, 255), Label);
        auto Left = Screen(0, T);
        Draw->AddText(ImVec2(Origin.x, Left.y - 7), IM_COL32(170, 180, 190, 255), Label);
    }
    Draw->AddLine(Screen(0, 0), Screen(1, 1), IM_COL32(100, 110, 120, 180));
    for (const auto& Reference : References)
    {
        float Value = ReferenceValue(Reference);
        float T = (Value - Curve.Minimum) / (Curve.Maximum - Curve.Minimum);
        if (T < -1e-5f || T > 1.00001f) continue;
        T = std::clamp(T, 0.0f, 1.0f);
        Draw->AddLine(Screen(T, 0), Screen(T, 1), Reference.Color);
        float LabelWidth = ImGui::CalcTextSize(Reference.Name).x;
        Draw->AddText(ImVec2(std::clamp(Screen(T, 1).x - LabelWidth * 0.5f, Start.x, Start.x + Size.x - LabelWidth),
            Origin.y + 3), Reference.Color, Reference.Name);
    }
    auto Parameters = Curve.Prepare();
    Draw->PushClipRect(Screen(0, 1), Screen(1, 0), true);
    ImVec2 Previous = Screen(0, FLuminanceCurve::Evaluate(Parameters, 0));
    for (int I = 1; I <= 256; ++I)
    {
        float T = float(I) / 256.0f;
        auto Next = Screen(T, FLuminanceCurve::Evaluate(Parameters, T));
        Draw->AddLine(Previous, Next, IM_COL32(220, 235, 250, 255), 2.0f);
        Previous = Next;
    }
    Draw->PopClipRect();
    for (int I = 0; I < Curve.Count; ++I)
        Draw->AddCircleFilled(Screen(Curve.Points[I].X, Curve.Points[I].Y), 4.5f,
            I == Curve.Selected ? IM_COL32(255, 205, 80, 255) : IM_COL32(220, 235, 250, 255));
    if (ImGui::IsItemHovered() && Inside)
    {
        float Output = FLuminanceCurve::Evaluate(Parameters, X);
        ImGui::SetTooltip("输入 Y %.4g\n输出 Y %.4g\n增益 %+.2f 档",
            std::exp2(Curve.Minimum + X * Parameters.Range), std::exp2(Curve.Minimum + Output * Parameters.Range),
            (Output - X) * Parameters.Range);
    }
    ImGui::TextDisabled("单击添加 / 拖动控制点；右键删除内部点（最多 8 点）");
    ImGui::TextDisabled("Y：CIE 可见光辐亮度，W m^-2 sr^-1；范围外保持端点增益。");
    ImGui::TextDisabled("参考线：10 光年、画面中心一像素等效亮度，无消光 / 频移。");
    if (ImGui::TreeNode("恒星参考参数"))
    {
        ImGui::TextWrapped("黑体示例：冷红矮星 2000 K / 0.08 太阳半径；太阳 5772 K / 1 太阳半径；热 WR 星 250000 K / 20 太阳半径。用于覆盖宽亮度范围，不代表恒星类别的严格极值或当前选中对象。参考线随视场和分辨率移动，曲线本身保持不变。");
        ImGui::TreePop();
    }
}
}

FApplication::FApplication(const vk::Extent2D& WindowSize, const std::string& WindowTitle, bool bEnableVSync,
                           bool bEnableFullscreen)
    : _VulkanContext(Grt::FVulkanContext::GetClassInstance()), _WindowTitle(WindowTitle), _WindowSize(WindowSize),
      _bEnableVSync(bEnableVSync), _bEnableFullscreen(bEnableFullscreen)
{
    if (!InitializeWindow())
    {
        NpgsCoreError("Failed to create application.");
    }
}

FApplication::~FApplication()
{
    System::I18nManager::Get().UnregisterCallback(this);
}
void FApplication::Quit()
{
    if (_Window)
    {
        glfwSetWindowShouldClose(_Window, GLFW_TRUE);
    }
}
void FApplication::Command(const std::string& command)
{
    if (command.starts_with("/scene-load "))
    {
        _Snapshot.ToLoad = command.substr(12);
        return;
    }
    SyncGeodesicParameters();
    if (command.find("/tp ") == 0)
    {
        std::istringstream iss(command.substr(4));
        double x, y, z, t, vx, vy, vz;
        // 解析形如 "/tp x y z t vx vy vz" 的字符串
        if (iss >> x >> y >> z >> t >> vx >> vy >> vz)
        {
            if (_bGeodesicMode)
            {
                // 与测地推进和静态速度读出使用同一局部度规。
                auto Single = SingleCameraFrame();
                double A = Single ? Single->A : _Settings.BlackHoleArgs.Spin * 0.5;
                double Q = Single ? std::sqrt(std::abs(Single->Q2))
                                  : std::hypot(_Settings.ElectricCharge, _Settings.MagneticCharge) * 0.5;
                _Geodesic.Teleport(x, y, z, t, vx, vy, vz, A, Q);
            }
        }
    }
}
void FApplication::ExecuteMainRender()
{
    _UIRenderer = std::make_unique<Grt::FVulkanUIRenderer>();
    if (!_UIRenderer->Initialize(_Window))
    {
        NpgsCoreError("Failed to initialize UI renderer");
        return;
    }
    if (std::getenv("NPGS_WORLD_SMOKE"))
    {
        ImGui::GetIO().IniFilename = nullptr;
    }
    _Renderer = std::make_unique<FBlackHoleRenderer>(_VulkanContext, _WindowSize, *_UIRenderer, _DiskTextures);
    _Renderer->Initialize();
    _Renderer->SetSceneEnabled(!_Startup);
    InitializeScreens();
    _Geodesic.DebugTrace = [this](const FGeodesicTraceEvent& event) { OnGeodesicTrace(event); };
    if (_World.Enabled)
    {
        // 游戏时钟从可交互时开始，不把资源加载和管线编译时间算入首帧。
        _CurrentTime = _LastFrameTime = _PreviousTime = glfwGetTime();
    }

    if (const char* Snapshot = std::getenv("NPGS_SCENE_SNAPSHOT"))
        _Snapshot.ToLoad = Snapshot;

    const bool ProfileFrames = std::getenv("NPGS_FRAME_PROFILE") != nullptr
        || std::getenv("NPGS_FRAME_INTERVAL") != nullptr;
    std::uint64_t ProfileFrame = 0;
    auto ProfileNow = [&] { return ProfileFrames ? std::chrono::steady_clock::now()
        : std::chrono::steady_clock::time_point{}; };
    double DisplayClock = glfwGetTime();
    while (!glfwWindowShouldClose(_Window))
    {
        auto FrameBegin = ProfileNow();
        auto* Pipelines = Grt::FPipelineManager::GetInstance();
        double CreationBefore = Pipelines->GetCreationSeconds();
        glfwPollEvents();
        while (glfwGetWindowAttrib(_Window, GLFW_ICONIFIED) && !glfwWindowShouldClose(_Window))
        {
            _VulkanContext->PresentPendingImage();
            glfwWaitEvents();
        }
        if (glfwWindowShouldClose(_Window))
            break;

        if (_PendingMode >= 0)
        {
            StartMode(std::exchange(_PendingMode, -1) != 0);
        }

        if (!_Snapshot.ToLoad.empty())
        {
            auto Path = std::exchange(_Snapshot.ToLoad, {});
            LoadSceneSnapshot(Path);
        }

        if (_bFramebufferResized)
        {
            if (_WindowSize != _VulkanContext->GetSwapchainCreateInfo().imageExtent)
            {
                if (_VulkanContext->RecreateSwapchain() != vk::Result::eSuccess)
                {
                    glfwWaitEventsTimeout(0.05);
                    continue;
                }
            }
            _bFramebufferResized = false;
        }
        if (!_Renderer->BeginFrame())
        {
            glfwWaitEventsTimeout(0.05);
            continue;
        }
        auto AcquireEnd = ProfileNow();
        if (_bRequestScreenshot)
            CaptureScreenshots();
        DrawUI();
        if (_Snapshot.Replay)
            ImGui::GetForegroundDrawList()->AddText(ImVec2(24.0f, 48.0f), IM_COL32(80, 255, 220, 255),
                "场景复现已冻结；空格恢复操作，P 可再次保存");
        if (glfwGetTime() < _Snapshot.NoticeUntil)
            ImGui::GetForegroundDrawList()->AddText(ImVec2(24.0f, 70.0f), IM_COL32(80, 255, 220, 255),
                _Snapshot.Notice.c_str());
        auto UiEnd = ProfileNow();
        if (!_Startup)
        {
            if (_Snapshot.Replay) RenderSceneSnapshot();
            else UpdateShaderParameters();
        }
        // Draw the topology map after the camera event and its lens frame agree.
        if (!_Startup && _BlackHoleDemo && !_DemoBinary && !_bHideUIAndMouse)
        {
            ImGui::BeginDisabled(_Snapshot.Replay);
            RenderDebugUI();
            ImGui::EndDisabled();
        }
        auto WorldEnd = ProfileNow();
        if (!_Startup && _World.Enabled && !_bHideUIAndMouse)
            DrawWorldSelection(ImGui::GetBackgroundDrawList());
        auto SelectionEnd = ProfileNow();
        _UIRenderer->EndFrame();
        double DisplayNow = glfwGetTime();
        // 曝光和显示适应使用实际帧时间，冻结物理快照不应冻结测光。
        double DisplayElapsed = _Snapshot.CaptureStepSeconds > 0.0
            ? _Snapshot.CaptureStepSeconds : DisplayNow - DisplayClock;
        _Renderer->GetCameraSettings().DeltaSeconds = float(std::clamp(DisplayElapsed, 0.0, 0.25));
        DisplayClock = DisplayNow;
        _Renderer->RenderFrame();
        auto SubmitEnd = ProfileNow();
        // 驱动创建管线期间无法交互，不将阻塞时间变成轨道或导航的单帧跳跃。
        _LastFrameTime += Pipelines->GetCreationSeconds() - CreationBefore;
        if (!_Startup && _World.Enabled && _FrameCount == 0)
            _CurrentTime = _LastFrameTime = _PreviousTime = glfwGetTime();
        if (!_Startup) ProcessSceneSnapshotInput();
        if (!_Startup && !_Snapshot.Replay)
        {
            ProcessInput();
            Update();
        }
        if (_DiskStateChanged)
        {
            _DiskStateChanged = false;
            _Renderer->SetDiskTexture(_CurrentDiskState < 0 ? "NPGSTexture" : _DiskTextures[_CurrentDiskState]);
        }
        if (ProfileFrames)
        {
            auto Finished = ProfileNow();
            auto Milliseconds = [](auto Begin, auto End) {
                return std::chrono::duration<double, std::milli>(End - Begin).count();
            };
            std::cout << "FRAME_PROFILE frame=" << ++ProfileFrame
                << " total_ms=" << Milliseconds(FrameBegin, Finished)
                << " acquire_ms=" << Milliseconds(FrameBegin, AcquireEnd)
                << " ui_ms=" << Milliseconds(AcquireEnd, UiEnd)
                << " world_ms=" << Milliseconds(UiEnd, WorldEnd)
                << " selection_ms=" << Milliseconds(WorldEnd, SelectionEnd)
                << " submit_ms=" << Milliseconds(SelectionEnd, SubmitEnd)
                << " input_ms=" << Milliseconds(SubmitEnd, Finished) << std::endl;
        }
    }
    _VulkanContext->WaitIdle();
    Terminate();
}

void FApplication::Terminate()
{
    _VulkanContext->WaitIdle();
    _ScreenManager.reset();
    _Renderer.reset();
    if (_UIRenderer)
    {
        _UIRenderer->Shutdown();
        _UIRenderer.reset();
    }
    Runtime::Asset::FAssetManager::GetInstance()->ClearAssets();
    // Release scene resources before asking the driver for a full cache copy.
    Grt::FPipelineManager::GetInstance()->SaveCache();
    _VulkanContext->WaitIdle();
    glfwDestroyWindow(_Window);
    glfwTerminate();
}

bool FApplication::InitializeWindow()
{
    if (glfwInit() == GLFW_FALSE)
    {
        NpgsCoreError("Failed to initialize GLFW.");
        return false;
    };
    glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);
    if (std::getenv("NPGS_WORLD_SMOKE"))
    {
        glfwWindowHint(GLFW_VISIBLE, GLFW_FALSE);
        if (std::getenv("NPGS_WORLD_PROFILE"))
        {
            glfwWindowHint(GLFW_DECORATED, GLFW_FALSE);
        }
    }
    // 注意：全屏模式下透明缓冲通常无效或会导致兼容性问题，根据需求保留
    glfwWindowHint(GLFW_TRANSPARENT_FRAMEBUFFER, true);
    GLFWmonitor* PrimaryMonitor = nullptr;

    if (_bEnableFullscreen)
    {
        // 获取主显示器
        PrimaryMonitor = glfwGetPrimaryMonitor();

        const GLFWvidmode* mode = glfwGetVideoMode(PrimaryMonitor);
        _WindowSize.width = mode->width;
        _WindowSize.height = mode->height;
    }
    // 将 PrimaryMonitor 传给第四个参数
    _Window = glfwCreateWindow(_WindowSize.width, _WindowSize.height, _WindowTitle.c_str(), PrimaryMonitor, nullptr);

    if (_Window == nullptr)
    {
        NpgsCoreError("Failed to create GLFW window.");
        glfwTerminate();
        return false;
    }

    InitializeInputCallbacks();

    std::uint32_t ExtensionCount = 0;
    const char** Extensions = glfwGetRequiredInstanceExtensions(&ExtensionCount);
    if (Extensions == nullptr)
    {
        NpgsCoreError("Failed to get required instance extensions.");
        glfwDestroyWindow(_Window);
        glfwTerminate();
        return false;
    }

    for (std::uint32_t i = 0; i != ExtensionCount; ++i)
    {
        _VulkanContext->AddInstanceExtension(Extensions[i]);
    }

    _VulkanContext->AddDeviceExtension(VK_KHR_SWAPCHAIN_EXTENSION_NAME);

    vk::Result Result;
    if ((Result = _VulkanContext->CreateInstance()) != vk::Result::eSuccess)
    {
        glfwDestroyWindow(_Window);
        glfwTerminate();
        return false;
    }

    vk::SurfaceKHR Surface;
    if (glfwCreateWindowSurface(_VulkanContext->GetInstance(), _Window, nullptr,
                                reinterpret_cast<VkSurfaceKHR*>(&Surface)) != VK_SUCCESS)
    {
        NpgsCoreError("Failed to create window surface.");
        glfwDestroyWindow(_Window);
        glfwTerminate();
        return false;
    }
    _VulkanContext->SetSurface(Surface);

    if (_VulkanContext->CreateDevice(0) != vk::Result::eSuccess ||
        _VulkanContext->CreateSwapchain(_WindowSize, _bEnableVSync) != vk::Result::eSuccess)
    {
        return false;
    }
    // 系统可限制窗口客户区尺寸；附件、viewport 与 present 必须采用实际交换链范围。
    _WindowSize = _VulkanContext->GetSwapchainCreateInfo().imageExtent;

    _FreeCamera = std::make_unique<SysSpa::FCamera>(glm::vec3(0.0f, 0.0f, 0.0f), 0.2, 2.5, _Settings.Fov);
    _FreeCamera->SetCameraMode(true);
    _World.Enabled = false;
#ifdef NPGS_SINGLE_FILE_DEMO
    _DemoBinary = false;
    _DemoBackground = 1;
    _PendingMode = 1;
#else
    if (const char* Demo = std::getenv("NPGS_BLACK_HOLE_DEMO"))
    {
        _DemoBinary = std::string_view(Demo) == "binary";
        _DemoBackground = std::getenv("NPGS_DEMO_RASTER_SKY") ? 2 : 1;
        _PendingMode = 1;
    }
    else if (std::getenv("NPGS_WORLD_SMOKE") || std::getenv("NPGS_LEGACY_SCENE"))
    {
        _Startup = false;
        InitializeWorldScene();
    }
#endif
    return true;
}

void FApplication::InitializeInputCallbacks()
{
    glfwSetWindowUserPointer(_Window, this);
    glfwSetFramebufferSizeCallback(_Window, &FApplication::FramebufferSizeCallback);

    glfwSetScrollCallback(_Window, &FApplication::ScrollCallback);
    glfwSetMouseButtonCallback(_Window, &FApplication::MouseButtonCallback);
    glfwSetCursorPosCallback(_Window, &FApplication::CursorPosCallback);
    glfwSetKeyCallback(_Window, &FApplication::KeyCallback);
    glfwSetCharCallback(_Window, &FApplication::CharCallback);
}

void FApplication::InitializeScreens()
{
    const auto& Textures = _Renderer->GetUITextures();
    _AppContext = System::UI::AppContext{.Application = this,
                                         .Settings = &_Settings,
                                         .UIRenderer = _UIRenderer.get(),
                                         .GameArgs = &_Settings.GameArgs,
                                         .BlackHoleArgs = &_Settings.BlackHoleArgs,
                                         .GameTime = _World.Enabled ? &_World.DisplayTime : &_GameTime,
                                         .TimeRate = _World.Enabled ? &_World.PlaybackRate : &_TimeRate,
                                         .RealityTime = &_RealityTime,
                                         .RKKVID = Textures.RKKVID,
                                         .stage0ID = Textures.stage0ID,
                                         .stage1ID = Textures.stage1ID,
                                         .stage2ID = Textures.stage2ID,
                                         .stage3ID = Textures.stage3ID,
                                         .stage4ID = Textures.stage4ID,
                                         .TimePaused = _World.Enabled ? &_World.Paused : nullptr,
                                         .CameraFov = _World.Enabled ? &_World.Fov : &_Settings.Fov};
    _ScreenManager = std::make_unique<System::UI::ScreenManager>();
    _ScreenManager->RegisterScreen("Game", std::make_shared<System::UI::GameScreen>(_AppContext));
    _ScreenManager->RegisterScreen("MainMenu", std::make_shared<System::UI::MainMenuScreen>(_AppContext));
    _ScreenManager->RequestPushScreen(_World.Enabled ? "Game" : "MainMenu");
    _ScreenManager->ApplyPendingChanges();
}

void FApplication::DrawStartupUI()
{
    ImGui::SetNextWindowPos(ImVec2(float(_WindowSize.width) * 0.5f, float(_WindowSize.height) * 0.5f),
        ImGuiCond_Always, ImVec2(0.5f, 0.5f));
    ImGui::SetNextWindowSize(ImVec2(460.0f, 0.0f));
    ImGui::Begin("NPGS · 模式选择", nullptr, ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoResize);
    ImGui::TextUnformatted("选择进入的内容");
    ImGui::Spacing();
    if (ImGui::Button("进入游戏内容", ImVec2(-1.0f, 44.0f))) _PendingMode = 0;
    ImGui::Separator();
    ImGui::TextUnformatted("黑洞着色器演示");
    int Binary = _DemoBinary ? 1 : 0;
    if (ImGui::Combo("天体", &Binary, "单黑洞\0双黑洞\0")) _DemoBinary = Binary != 0;
    int Sky = _DemoBackground - 1;
    if (ImGui::Combo("天空", &Sky, "旧天空盒\0固定光栅星空\0")) _DemoBackground = Sky + 1;
    ImGui::TextWrapped("使用当前游戏的黑洞传播与材质。天空无视差，不随相机位置更新。");
    if (ImGui::Button("进入黑洞演示", ImVec2(-1.0f, 44.0f))) _PendingMode = 1;
    ImGui::Spacing();
    if (ImGui::Button("退出程序", ImVec2(-1.0f, 0.0f))) Quit();
    ImGui::End();
}

void FApplication::StartMode(bool Demo)
{
    _VulkanContext->WaitIdle();
    _Renderer->ResetWorldCatalog();
    FApplicationWorldState NewWorld;
    _World = std::move(NewWorld);
    _SolarTest = {};
    _StellarFlash = {};
    _Debug = {};
    auto PendingSnapshot = std::move(_Snapshot.ToLoad);
    _Snapshot = {};
    _Snapshot.ToLoad = std::move(PendingSnapshot);
    _Settings = {};
    _bGeodesicMode = false;
    _bHideUIAndMouse = false;
    _BufferedScrollY = 0.0f;
    _bIsDraggingInWorld = _bIsDraggingRightInWorld = false;
    _bLeftMousePressedInWorld = _bRightMousePressedInWorld = false;
    _bFirstMouse = _bFirstMouseRight = true;
    _World.FreeFrame.Initialized = false;
    _FreeCamera = std::make_unique<SysSpa::FCamera>(glm::vec3(0.0f), 0.2, 2.5, _Settings.Fov);
    _FreeCamera->SetCameraMode(true);
    _BlackHoleDemo = Demo;
    if (Demo) _DemoSkyExposure = _DemoBackground == 2 ? 40.0f : 46.0f;
    if (!std::getenv("NPGS_EXPOSURE_EV"))
    {
        _Renderer->GetDisplaySettings().ExposureEV = Demo ? -26.58f : 20.0f;
        _Renderer->GetCameraSettings().MeteringMode = Demo ? 0 : 1;
    }
    _Renderer->SetDemoBackground(Demo ? _DemoBackground : 0);
    if (Demo) InitializeDemoScene();
    else InitializeWorldScene();
    _Startup = false;
    _Renderer->SetSceneEnabled(true);
    _Renderer->ResetHistory();
    InitializeScreens();
    _CurrentTime = _LastFrameTime = _PreviousTime = glfwGetTime();
    _DeltaTime = 0.0;
    _FrameCount = 0;
}

#include "ApplicationDemoMenu.inl"

void FApplication::DrawUI()
{
    _UIRenderer->BeginFrame();
    auto& ui_ctx = Npgs::System::UI::UIContext::Get();
    ui_ctx.m_display_size = ImVec2((float)_WindowSize.width, (float)_WindowSize.height);

    if (_Startup)
    {
        ui_ctx.SetInputBlocked(false);
        DrawStartupUI();
        return;
    }

    ui_ctx.SetInputBlocked(_bIsDraggingInWorld || _bIsDraggingRightInWorld || _bHideUIAndMouse || _Snapshot.Replay);
    ImGui::BeginDisabled(_Snapshot.Replay);
    _ScreenManager->Update(_DeltaTime);
    _ScreenManager->ApplyPendingChanges();

    // 只有在未隐藏 UI 的情况下才执行绘制
    if (!_bHideUIAndMouse)
    {
        _ScreenManager->Draw();
        // Render other standard ImGui windows
        if (_World.Enabled)
        {
            DrawWorldUI();
            if (!_BlackHoleDemo) DrawSolarTestUI();
        }
        else RenderDebugUI();

        if (_BlackHoleDemo)
        {
            ImGui::EndDisabled();
            return;
        }
        ImGui::SetNextWindowCollapsed(true, ImGuiCond_Once);
        if (ImGui::Begin("显示"))
        {
            auto& Display = _Renderer->GetDisplaySettings();
            auto& Optics = _Renderer->GetOpticsSettings();
            ImGui::Checkbox("镜头光学", &Optics.Enabled);
            ImGui::SliderFloat("镜头三环份额", &Display.BloomStrength, 0.0f, 0.5f, "%.3f");
            float ApertureMillimeters = 1000.0f * Optics.ApertureDiameterMeters;
            if (ImGui::SliderFloat("光瞳外框尺寸（毫米）", &ApertureMillimeters, 0.001f, 50.0f, "%.4f", ImGuiSliderFlags_Logarithmic))
                Optics.ApertureDiameterMeters = ApertureMillimeters * 0.001f;
            ImGui::SliderFloat("参考波长（纳米）", &Optics.WavelengthNanometers, 380.0f, 780.0f);
            ImGui::SliderFloat("衍射星芒份额", &Optics.Diffraction, 0.0f, 0.25f, "%.3f");
            ImGui::SliderFloat("鬼影份额", &Optics.Ghosts, 0.0f, 0.25f, "%.3f");
            auto& Camera = _Renderer->GetCameraSettings();
            const char* MeterModes[]{"手动曝光", "自动：全画面稳健测光", "自动：中央加权", "自动：选中天体区域"};
            ImGui::Combo("测光", &Camera.MeteringMode, MeterModes, 4);
            if (Camera.MeteringMode == 0)
                ImGui::SliderFloat("手动曝光增益（档）", &Display.ExposureEV, -64.0f, 64.0f, "%.2f");
            if (Camera.MeteringMode != 0)
            {
                ImGui::SliderFloat("自动曝光补偿（档）", &Camera.ExposureCompensation, -16.0f, 16.0f);
                ImGui::SliderFloat("适应亮处（秒）", &Camera.AdaptBright, 0.01f, 5.0f);
                ImGui::SliderFloat("适应暗处（秒）", &Camera.AdaptDark, 0.01f, 10.0f);
                if (Camera.MeteringMode == 3)
                    ImGui::TextUnformatted("使用选择标记区域；目标不可见时使用画面中央。");
            }
            ImGui::TextUnformatted("星芒光瞳：Assets/Textures/Optics/Aperture.png（重启读取）");
            bool HdrBeforeLens = Camera.HdrBeforeLens != 0;
            if (ImGui::Checkbox("镜头前亮度曲线", &HdrBeforeLens)) Camera.HdrBeforeLens = HdrBeforeLens ? 1 : 0;
            if (HdrBeforeLens)
            {
                ImGui::TextDisabled("原始光 → 亮度曲线 → 镜头组 → 曝光 / CMOS / HDR → 显示");
                double PixelWidth = 2.0 * std::tan(0.5 * _Renderer->GetFrameGameArgs().FovRadians)
                    / std::max(1u, _WindowSize.height);
                DrawLuminanceCurve(_Renderer->GetLuminanceCurve(), PixelWidth * PixelWidth);
            }
            const char* SensorModes[]{"模拟传感器饱和（高光信息会丢失）", "HDR 可视化（保留未裁剪高光）"};
            ImGui::Combo("CMOS 与 HDR 组合", &Camera.SensorMode, SensorModes, 2);
            bool Sensor = Camera.SensorEnabled != 0;
            if (ImGui::Checkbox("CMOS 满阱与电荷溢出近似", &Sensor)) Camera.SensorEnabled = Sensor ? 1 : 0;
            ImGui::SliderFloat("电荷泄漏份额", &Camera.SensorBloom, 0.0f, 0.25f, "%.3f");
            bool Glow = Camera.Glow > 0.0f;
            if (ImGui::Checkbox("过曝圆形扩散", &Glow)) Camera.Glow = Glow ? 0.08f : 0.0f;
            if (Glow) ImGui::SliderFloat("扩散强度", &Camera.Glow, 0.001f, 0.5f, "%.3f");
            bool Artistic = Camera.ArtisticBloom > 0.0f;
            if (ImGui::Checkbox("旧艺术化多尺度 Bloom", &Artistic)) Camera.ArtisticBloom = Artistic ? 0.08f : 0.0f;
            if (Artistic) ImGui::SliderFloat("艺术 Bloom 强度", &Camera.ArtisticBloom, 0.001f, 1.0f, "%.3f");
            const char* Modes[]{"关闭（裁剪）", "全局 HDR 压缩", "局部 HDR（同时保留亮暗细节）", "人眼响应（全局亮度映射）"};
            ImGui::Combo("HDR 色调映射", &Display.ToneMapping, Modes, 4);
            if (Display.ToneMapping == 3)
            {
                ImGui::TextDisabled("统一亮度响应：(E × Y)^0.74 / (1 + (E × Y)^0.74)");
                ImGui::TextDisabled("使用上方的自动 / 手动曝光；无局部适应、疲劳或残像。");
                if (Camera.SensorEnabled != 0 && Camera.SensorMode == 0)
                    ImGui::TextDisabled("当前模拟传感器饱和会关闭 HDR；选择 HDR 可视化以启用人眼响应。");
            }
            if (Display.ToneMapping == 2)
            {
                ImGui::SliderFloat("局部亮度压缩", &Camera.LocalContrast, 0.0f, 1.0f, "%.2f");
                ImGui::SliderFloat("暗部最多提升（档）", &Camera.MaxShadowBoost, 0.0f, 32.0f);
                ImGui::SliderFloat("全局锚点附近范围（档）", &Camera.LocalRange, 0.5f, 8.0f);
                ImGui::SliderFloat("局部亮度适应（秒）", &Camera.LocalAdaptSeconds, 0.01f, 2.0f);
                bool LimitScatter = Camera.ScatterDisplayLimit > 0.0f;
                if (ImGui::Checkbox("HDR 限制镜头泛白", &LimitScatter))
                    Camera.ScatterDisplayLimit = LimitScatter ? 0.02f : 0.0f;
                if (LimitScatter)
                    ImGui::SliderFloat("镜头显示亮度上限", &Camera.ScatterDisplayLimit, 0.005f, 1.0f, "%.3f");
                ImGui::TextDisabled("仅调整 HDR 显示；不改变场景辐亮度和线性镜头输入。");
            }
        }
        ImGui::End();
    }
    ImGui::EndDisabled();
}

} // namespace Npgs

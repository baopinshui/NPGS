#pragma once

namespace Npgs { struct FSceneSnapshotAccess; }

#include <array>
#include <memory>
#include <string>
#include <vector>

#include <GLFW/glfw3.h>
#include <vulkan/vulkan.hpp>

#include "ApplicationState.h"
#include "GeodesicCamera.h"

#include "Engine/Core/Base/Base.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/Context.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/VulkanUIRenderer.h"

#include "Engine/Core/System/Spatial/Camera.h"
#include "Engine/Core/System/UI/neural_ui.h"
#include "Engine/Core/System/UI/ScreenManager.h"

_NPGS_BEGIN

class FBlackHoleRenderer;

class FApplication
{
    friend struct Npgs::FSceneSnapshotAccess;
public:
    FApplication(const vk::Extent2D& WindowSize, const std::string& WindowTitle, bool bEnableVSync,
                 bool bEnableFullscreen);
    ~FApplication();

    void Quit();

    void ExecuteMainRender();
    void Terminate();
    void Command(const std::string& command);
    void DrawWorldSelection(ImDrawList* DrawList) const;
    std::optional<glm::vec3> ProjectWorldSelection() const;
    void RequestWorldTooltip(const ImVec2& MousePosition);
    bool HasWorldScene() const { return _World.Enabled; }
    std::optional<World::FSelectionNode> InspectedWorldObject() const;
    std::uint64_t WorldInspectionRevision() const { return _World.InspectionRevision; }
    bool CanUseWorldReference() const;
    void UseInspectedWorldReference();
    std::vector<World::FEditableParameter> WorldObjectParameters(World::FObjectId Id) const;
    void SetWorldObjectParameter(World::FObjectId Id, const std::string& Key, double Value);
    void PopulateDemoMenu(System::UI::NeuralMenu& Menu);

private:
    bool InitializeWindow();
    void InitializeInputCallbacks();
    void ProcessInput();
    void Update();
    void SyncGeodesicParameters();
    void RecoverGeodesicOrbit();
    void InitializeScreens();
    void DrawUI();
    void DrawStartupUI();
    void StartMode(bool Demo);
    void InitializeDemoScene();
    std::optional<World::FWorldObject> SingleCameraObject() const;
    void UpdateShaderParameters();
    void InitializeWorldScene();
    void InitializeShowcaseObjects();
    void SetWorldShowcase(unsigned Index);
    void UpdateWorldParameters();
    std::vector<World::FCatalogJointQuery> WorldJointQueries() const;
    void SynchronizeWorldMaterials();
    const FBlackHoleArgs& WorldMaterialArguments(World::FObjectId Id) const;
    double WorldMaterialBoundary() const;
    void UpdateWorldClock();
    void UpdateWorldObservation();
    void ProcessWorldInput();
    void ToggleWorldGeodesic();
    void SetWorldReference(World::FObjectId Reference);
    void SetWorldOrbitAxis();
    void FocusWorldTarget(World::FObjectId Target);
    void AscendWorldOrbit();
    World::FObjectId PickWorldTarget(double PixelX, double PixelY) const;
    void InspectWorldTarget(double PixelX, double PixelY);
    void SelectWorldTarget(double PixelX, double PixelY);
    static glm::dvec3 WorldPickDirection(const World::FWorldSceneGpu& Scene, double PixelX, double PixelY);
    void SyncWorldOrbit();
    glm::dvec3 WorldCameraPosition() const;
    void DrawWorldUI();
    void LoadSolarTest();
    void DrawSolarTestUI();
    void UpdateSolarTest(double DeltaSeconds);
    void SetStellarFlashTest(bool Enabled);
    void UpdateStellarFlashTest();
    void SetWorldView(World::FObjectId Target, double DistanceRs);
    void InitializeBlackHoleParameters(float Rs);
    void CaptureScreenshots();
    void RenderDebugUI();
    void DrawTimeDirectionHint() const;
    struct FSingleCameraFrame
    {
        World::FInertialTransform Chart;
        World::FLocalObserver Observer;
        glm::dvec4 Look{0.0};
        double A = 0.0, Q2 = 0.0, Sheet = 1.0;
        double TimeOffset = 0.0;
        double FadeRadius = 0.0;
        bool Separated = false;
        bool Extended = false;

        double OpticalFactor(const FKerrPoint& Point) const;
        void ChangeOutgoingOrigin(glm::dvec4& Event, glm::dmat4& Frame, bool ToOptical) const;
    };
#ifdef NPGS_SINGLE_FILE_DEMO
    void UploadDemoFrame(const FSingleCameraFrame& Single, const World::FWorldObserver& Observer,
                     const glm::dvec3& SinglePosition, const glm::dvec4& LocalDirection);
#endif
    std::optional<FSingleCameraFrame> SingleCameraFrame() const;
    std::optional<FSingleCameraFrame> ReadSingleDemoDebug() const;
    World::FWorldObserver ReadCameraGeodesic(const FSingleCameraFrame* Single, glm::dvec4* OpticalEvent = nullptr) const;
    void AdvanceSingleUniverse(int Offset);
    void UpdateSingleCameraDomain(const World::FWorldSceneCpu& Parameters);
    void ResetSingleBranch();
    void UpdateSingleBranch(const FSingleCameraFrame& Single, const glm::dvec4& Event);
    void CapturePenroseFrame();
    void OnGeodesicTrace(const FGeodesicTraceEvent& Event);

    void ProcessSceneSnapshotInput();
    void SaveSceneSnapshot();
    void LoadSceneSnapshot(const std::string& Path);
    void RenderSceneSnapshot();
    void DumpArgsToJson(const std::string& filepath);

    static void MouseButtonCallback(GLFWwindow* window, int button, int action, int mods);
    static void KeyCallback(GLFWwindow* window, int key, int scancode, int action, int mods);
    static void CharCallback(GLFWwindow* window, unsigned int codepoint);
    static void FramebufferSizeCallback(GLFWwindow* Window, int Width, int Height);
    static void CursorPosCallback(GLFWwindow* Window, double PosX, double PosY);
    static void ScrollCallback(GLFWwindow* Window, double OffsetX, double OffsetY);

    void HandleMouseButton(int button, int action, int mods);
    void HandleKey(int key, int scancode, int action, int mods);
    void HandleChar(unsigned int codepoint);
    void HandleFramebufferSize(int width, int height);
    void HandleCursorPos(double posX, double posY);
    void HandleScroll(double offsetX, double offsetY);

private:
    Runtime::Graphics::FVulkanContext* _VulkanContext;

    std::string _WindowTitle;
    vk::Extent2D _WindowSize;
    GLFWwindow* _Window = nullptr;
    bool _bEnableVSync;
    bool _bEnableFullscreen;

    std::unique_ptr<Runtime::Graphics::FVulkanUIRenderer> _UIRenderer;
    std::unique_ptr<Npgs::System::UI::ScreenManager> _ScreenManager;
    std::unique_ptr<FBlackHoleRenderer> _Renderer;
    System::UI::AppContext _AppContext{};
    FApplicationSettings _Settings;
    FApplicationWorldState _World;
    FApplicationSnapshotState _Snapshot;
    bool _Startup = true;
    bool _BlackHoleDemo = false;
    bool _DemoBinary = false;
    int _DemoBackground = 1; // 1: 旧天空盒；2: 固定光栅星空。
    float _DemoSkyExposure = 46.0f;
    int _PendingMode = -1;
    std::shared_ptr<const World::FCatalogSky> _DemoSky;
    struct FSolarTestState
    {
        std::vector<std::uint32_t> Ids;
        World::FPosition Origin;
        bool FollowSpin=false, FlashActive=false;
        double FlashAge=0.0, TestRate=1.0;
    } _SolarTest;
    struct FStellarFlashSource
    {
        std::uint32_t Id = 0;
        glm::vec3 Original{0.0f}, Flash{0.0f};
        double Period = 1.0, Phase = 0.0;
        bool On = false;
    };
    struct FStellarFlashTest
    {
        std::vector<FStellarFlashSource> Sources;
        std::uint32_t Seed = 20261030;
        double Elapsed = 0.0, LastWallTime = 0.0;
        bool Active = false, EnvironmentStarted = false;
    } _StellarFlash;
    glm::vec4 _LastBlackHoleRelativePos{0.0f, 0.0f, 0.0f, 1.0f};
    glm::mat4x4 _LastCameraRotation{0.0f};
    float _LastRadius = 0.0f;
    bool _HasLastRadius = false;
    bool _WasLeftDown = false;
    int _LeftFrameCooldown = 0;
    bool _WasRightDown = false;
    int _RightFrameCooldown = 0;
    bool _WasTDown = false;
    bool _WasGDown = false;
    bool _WasODown = false;
    bool _WasPDown = false;
    bool _WasHDown = false;
    bool _WasCaptureDown = false;
    using FDebugState = FApplicationDebugState;
    FDebugState _Debug;

    FGeodesicCamera _Geodesic;
    bool _bGeodesicMode = false;
    bool _bHideUIAndMouse = false;
    bool _bRequestScreenshot = false;
    bool _bFramebufferResized = false;
    std::vector<std::string> _DiskTextures;
    int _CurrentDiskState = -1;
    float _OriginalThinRs = 0.0f;
    float _OriginalHopper = 0.0f;
    bool _DiskStateChanged = false;
    float _GeodesicThrust = 1.5f;
    std::unique_ptr<System::Spatial::FCamera> _FreeCamera;
    glm::vec3 _LastCameraWorldPos = glm::vec3(0.0f); // 用于记录上一帧位置
    bool _bLeftMousePressedInWorld = false;
    bool _bIsDraggingInWorld = false;
    bool _LeftDragExceeded = false;
    bool _LeftWasDoubleClick = false;
    double _CurrentTime = 0.0;
    double _RealityTime = 0.0;
    double _GameTime = 0.0;
    double _TimeRate = 1.0;
    double _PreviousTime = glfwGetTime();
    double _LastFrameTime = 0.0;
    int _FramesPerSecond = 0;
    long long int _FrameCount = 0;

    double _DeltaTime = 0.0;
    double _LastDeltaTime = 0.0;
    double _DragStartX = 0.0;
    double _DragStartY = 0.0;
    double _LastX = 0.0;
    double _LastY = 0.0;

    bool _bRightMousePressedInWorld = false;
    bool _bIsDraggingRightInWorld = false;
    bool _RightDragExceeded = false;
    bool _bFirstMouseRight = true;
    double _DragRightStartX = 0.0;
    double _DragRightStartY = 0.0;
    double _LastRightX = 0.0;
    double _LastRightY = 0.0;

    float _BufferedScrollY = 0.0f;
    bool _bFirstMouse = true;
};

_NPGS_END

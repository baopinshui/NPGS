#include "Application.h"
#include "BlackHoleRenderer.h"
#include "BinaryMotion.h"
#include "../Engine/Shaders/Common/Radiometry.h"
#include "ShaderParameterExport.h"
#include "CatalogPersistentJson.h"

#include <filesystem>
#include <fstream>
#include <chrono>
#include <algorithm>
#include <limits>
#include <queue>
#include <set>
#include <type_traits>
#include "Engine/Utils/Logger.h"

namespace Npgs
{
#include "SceneSnapshotState.inl"

namespace
{
std::filesystem::path SnapshotDirectory()
{
    return std::filesystem::absolute("Snapshots");
}

std::filesystem::path LatestSnapshot()
{
    auto Directory = SnapshotDirectory();
    std::filesystem::path Result;
    std::filesystem::file_time_type Time = std::filesystem::file_time_type::min();
    if (!std::filesystem::exists(Directory)) return Result;
    for (const auto& Entry : std::filesystem::directory_iterator(Directory))
    {
        auto File = Entry.path() / "scene.json";
        if (Entry.is_directory() && std::filesystem::is_regular_file(File))
        {
            auto Written = std::filesystem::last_write_time(File);
            if (Written > Time) { Time = Written; Result = File; }
        }
    }
    return Result;
}
}

void FApplication::ProcessSceneSnapshotInput()
{
    // 动态验证走正常 Update/Input；捕获仍在已提交帧后进行。
    bool LiveCapture = std::getenv("NPGS_SNAPSHOT_LIVE") != nullptr;
    if (const char* Directory = std::getenv("NPGS_SNAPSHOT_CAPTURE"); Directory && (_Snapshot.Replay || LiveCapture))
    {
        static World::FPosition FirstCamera;
        static World::FInstant FirstClock;
        if (_Snapshot.CaptureFrames==0)
        {
            if (const char* Requested=std::getenv("NPGS_SNAPSHOT_TARGET"); Requested && _World.Catalog)
            {
                auto Target=World::FObjectId(std::strtoull(Requested,nullptr,10));
                const auto* Star=_World.Catalog->Find(Target);
                if (!Star) throw std::runtime_error("Requested snapshot target does not exist");
                double Factor=2.67;
                if (const char* Value=std::getenv("NPGS_SNAPSHOT_RADIUS_FACTOR")) Factor=std::stod(Value);
                double Distance = Factor*Star->RadiusMeters/_World.Scene.GetParameters().HoleRadiusMeters;
                SetWorldView(Target,Distance);
                if (const char* Value=std::getenv("NPGS_SNAPSHOT_ORBIT"))
                {
                    std::string Angles(Value);
                    auto Separator=Angles.find(',');
                    if (Separator==std::string::npos)
                        throw std::runtime_error("NPGS_SNAPSHOT_ORBIT requires yaw,pitch in degrees");
                    _FreeCamera->TeleportOrbit(std::stof(Angles.substr(0,Separator)),
                        std::stof(Angles.substr(Separator+1)));
                }
                const char* Tilt = std::getenv("NPGS_SNAPSHOT_LOOK_TILT");
                // Terrain-following orbit distance is encoded relative to the surface at
                // the current latitude. Set the requested range after the orbital direction.
                _FreeCamera->SetOrbitView(Distance, 0.0f, Tilt ? std::stof(Tilt) : 0.0f);
                std::cout << "SNAPSHOT_NAVIGATION target=" << Target << " motion=" << Star->Motion
                    << " radius_factor=" << Factor << std::endl;
                if (std::getenv("NPGS_SNAPSHOT_PAUSED_NAVIGATION"))
                {
                    auto Wanted = _World.Scene.GlobalOrigin().Offset(WorldCameraPosition());
                    auto Center = _World.Catalog->Observed(Target,Wanted).Position.RelativeTo(Wanted);
                    auto Direction = glm::normalize(Center);
                    std::cout << "SNAPSHOT_REQUESTED_POSE target=" << Target
                        << " center_dir=" << Direction.x << ',' << Direction.y << ',' << Direction.z << std::endl;
                }
            }
        }
        if (++_Snapshot.CaptureFrames == 1)
        {
            FirstCamera = _World.Scene.GlobalOrigin().Offset(_World.Observer.Event.PositionMeters);
            FirstClock = _World.Clock;
        }
        if (const char* Flash = std::getenv("NPGS_RADIANCE_FLASH"); Flash && _World.Catalog)
        {
            static std::uint32_t Source = 0;
            static glm::vec3 Original;
            if (_Snapshot.CaptureFrames == 8)
            {
                double Brightest = -1.0;
                auto Camera = _World.Scene.GlobalOrigin().Offset(_World.Observer.Event.PositionMeters);
                for (const auto& Star : _World.Catalog->Stars())
                {
                    if (Star.Appearance != World::EStellarAppearance::Disk) continue;
                    auto Relative = _World.Catalog->Observed(Star.Id, Camera).Position.RelativeTo(Camera);
                    double Flux = Star.VisualIntensity / glm::dot(Relative, Relative);
                    if (Flux > Brightest) { Brightest = Flux; Source = Star.Id; Original = Star.Radiance; }
                }
            }
            if (Source && (_Snapshot.CaptureFrames % 8 == 0 || _Snapshot.CaptureFrames == 9
                || _Snapshot.CaptureFrames == 17 || _Snapshot.CaptureFrames == 25) && _Snapshot.CaptureFrames <= 32)
            {
                _VulkanContext->WaitIdle();
                std::vector<std::uint8_t> Display;
                auto GameArgs = _Renderer->GetFrameGameArgs();
                auto HoleArgs = _Renderer->GetFrameBlackHoleArgs();
                auto Pixels = _Renderer->CaptureHDR(GameArgs, HoleArgs, 1, &Display);
                if (Pixels.empty()) { --_Snapshot.CaptureFrames; return; }
                auto Name = std::filesystem::path(Flash) / ("flash-" + std::to_string(_Snapshot.CaptureFrames));
                std::ofstream(Name.string() + ".rgb32", std::ios::binary)
                    .write(reinterpret_cast<const char*>(Pixels.data()), Pixels.size() * sizeof(Pixels[0]));
                std::ofstream(Name.string() + ".rgba8", std::ios::binary)
                    .write(reinterpret_cast<const char*>(Display.data()), Display.size());
                if (_Snapshot.CaptureFrames % 8 == 0)
                {
                auto Color = _Snapshot.CaptureFrames == 8 ? glm::vec3(0.0f)
                    : _Snapshot.CaptureFrames == 16 ? Original * glm::vec3(1.0f, 0.2f, 0.1f) : Original;
                World::FStellarCatalog::FRadianceUpdate Change{Source, Color};
                auto Start = std::chrono::steady_clock::now();
                _World.Catalog->UpdateRadiances(std::span(&Change, 1));
                std::cout << "RADIANCE_FLASH frame=" << _FrameCount << " capture=" << _Snapshot.CaptureFrames
                    << " source=" << Source << " update_ms="
                    << std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - Start).count() << std::endl;
                }
            }
        }
        const char* RequestedFrames = std::getenv("NPGS_SNAPSHOT_FRAMES");
        int CaptureLimit = RequestedFrames ? std::max(1, std::atoi(RequestedFrames)) : (LiveCapture ? 128 : 32);
        if (_Snapshot.CaptureFrames == CaptureLimit)
        {
            if (LiveCapture)
            {
                auto Camera = _World.Scene.GlobalOrigin().Offset(_World.Observer.Event.PositionMeters);
                std::cout << "SNAPSHOT_LIVE elapsed_seconds=" << (_World.Clock - FirstClock).ToDouble()
                    << " camera_meters=" << glm::length(Camera.RelativeTo(FirstCamera))
                    << " capture_step=" << _Snapshot.CaptureStepSeconds << std::endl;
                if (const char* Requested = std::getenv("NPGS_SNAPSHOT_TARGET"); Requested && _World.Catalog)
                {
                    auto Target = World::FObjectId(std::strtoull(Requested,nullptr,10));
                    const auto* Star = _World.Catalog->Find(Target);
                    auto ToCenter = _World.Catalog->Observed(Target,Camera).Position.RelativeTo(Camera);
                    auto Forward = WorldPickDirection(_World.Gpu, 0.5*_World.Gpu.Resolution.x, 0.5*_World.Gpu.Resolution.y);
                    double Distance = glm::length(ToCenter);
                    auto CenterDirection = ToCenter/Distance;
                    double Angle = std::atan2(glm::length(glm::cross(Forward,CenterDirection)),glm::dot(Forward,CenterDirection));
                    std::cout << "SNAPSHOT_POSE target=" << Target << " range_minus_radius_m=" << Distance-Star->RadiusMeters
                        << " radius_m=" << Star->RadiusMeters << " tilt_deg=" << glm::degrees(Angle)
                        << " center_dir=" << CenterDirection.x << ',' << CenterDirection.y << ',' << CenterDirection.z
                        << " ray_dir=" << Forward.x << ',' << Forward.y << ',' << Forward.z << std::endl;
                }
            }
            _VulkanContext->WaitIdle();
            auto GameArgs = _Renderer->GetFrameGameArgs();
            auto HoleArgs = _Renderer->GetFrameBlackHoleArgs();
            GameArgs.Resolution = glm::vec2(_WindowSize.width, _WindowSize.height);
            std::vector<std::uint8_t> Display;
            auto Pixels = _Renderer->CaptureHDR(GameArgs, HoleArgs, 1, &Display);
            if (Pixels.empty()) { --_Snapshot.CaptureFrames; return; }
            std::filesystem::create_directories(Directory);
            auto Write = [&](const char* Name, const auto& Values) {
                std::ofstream File(std::filesystem::path(Directory) / Name, std::ios::binary);
                File.exceptions(std::ios::failbit | std::ios::badbit);
                File.write(reinterpret_cast<const char*>(Values.data()), Values.size() * sizeof(Values[0]));
            };
            Write("snapshot.rgb32", Pixels);
            Write("snapshot.rgba8", Display);
            if (const char* Probe = std::getenv("NPGS_PLANET_LIGHT_PROBE"); Probe && _World.Catalog)
            {
                auto Camera = _World.Scene.GlobalOrigin().Offset(_World.Observer.Event.PositionMeters);
                const World::FCatalogStar* Planet = nullptr;
                double Nearest = std::numeric_limits<double>::infinity();
                for (const auto& Star : _World.Catalog->Stars())
                {
                    if (Star.Appearance != World::EStellarAppearance::Planet) continue;
                    auto State = _World.Catalog->Evaluate(Star.Id, _World.TimeSeconds);
                    double Distance = glm::length(State.Position.RelativeTo(Camera));
                    if (Distance < Nearest) { Nearest = Distance; Planet = &Star; }
                }
                if (Planet)
                {
                    auto Receiver = _World.Catalog->Evaluate(Planet->Id, _World.TimeSeconds).Position;
                    FSceneSnapshotAccess::Json Report;
                    Report["receiver"] = Planet->Id;
                    Report["meaning"] = "Unoccluded intensity/r^2 at receiver centre; no atmospheric transport or reflection";
                    for (double Error : {0.0, 0.01, 0.1})
                    {
                        auto Started = std::chrono::steady_clock::now();
                        auto Query = _World.Catalog->QueryRadiantSources(Receiver, Planet->RadiusMeters,
                            _World.TimeSeconds, 0.1, Error);
                        double Milliseconds = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - Started).count();
                        glm::dvec3 Flux(0.0);
                        std::vector<std::array<double, 12>> Sources;
                        for (const auto& Sample : Query.Samples)
                        {
                            Flux += Sample.Intensity / glm::dot(Sample.RelativePosition, Sample.RelativePosition);
                            if (Error == 0.0)
                                Sources.push_back({Sample.RelativePosition.x, Sample.RelativePosition.y, Sample.RelativePosition.z,
                                    Sample.Intensity.x, Sample.Intensity.y, Sample.Intensity.z,
                                    Sample.Velocity.x, Sample.Velocity.y, Sample.Velocity.z,
                                    Sample.Radius, Sample.ConeRadius, double(Sample.Source)});
                        }
                        Report["cuts"].push_back({{"distance_error", Error}, {"visited", Query.Visited},
                            {"samples", Query.Samples.size()}, {"milliseconds", Milliseconds}, {"flux", {Flux.x, Flux.y, Flux.z}}});
                        if (Error == 0.0)
                        {
                            std::ofstream Output(std::filesystem::path(Probe) / "receiver-lights.f64", std::ios::binary);
                            Output.write(reinterpret_cast<const char*>(Sources.data()), Sources.size() * sizeof(Sources[0]));
                        }
                    }
                    if (const auto* Model = _World.Catalog->PlanetSurface(Planet->Id))
                    {
                        std::ofstream(std::filesystem::path(Probe) / "receiver-model.bin", std::ios::binary)
                            .write(reinterpret_cast<const char*>(Model), sizeof(*Model));
                    }
                    std::ofstream(std::filesystem::path(Probe) / "receiver-query.json") << Report.dump(2);
                }
            }
            if (std::getenv("NPGS_SNAPSHOT_RESAVE")) SaveSceneSnapshot();
            NpgsCoreInfo("Snapshot capture complete: {}", Directory);
            Quit();
        }
        return;
    }
    bool Space = glfwGetKey(_Window, GLFW_KEY_SPACE) == GLFW_PRESS;
    bool KeyboardBlocked = !_Snapshot.Replay && (ImGui::GetIO().WantCaptureKeyboard || ImGui::GetIO().WantTextInput
        || System::UI::UIContext::Get().m_focused_element != nullptr);
    if (_Snapshot.Replay && Space && !_Snapshot.WasSpaceDown && !KeyboardBlocked)
    {
        _Snapshot.Replay = false;
        _World.Paused = _Snapshot.ResumePaused;
        _LastFrameTime = _CurrentTime = glfwGetTime();
        _DeltaTime = _LastDeltaTime = 0.0;
    }
    _Snapshot.WasSpaceDown = Space;
    bool Down = glfwGetKey(_Window, GLFW_KEY_P) == GLFW_PRESS;
    if (Down && !_WasPDown && !KeyboardBlocked)
    {
        if (glfwGetKey(_Window, GLFW_KEY_LEFT_SHIFT) == GLFW_PRESS
            || glfwGetKey(_Window, GLFW_KEY_RIGHT_SHIFT) == GLFW_PRESS)
        {
            try
            {
                auto Path = LatestSnapshot();
                if (Path.empty()) throw std::runtime_error("No saved scene snapshot");
                _Snapshot.ToLoad = Path.string();
            }
            catch (const std::exception& Error)
            {
                _Snapshot.Notice = std::string("快照加载失败：") + Error.what();
                _Snapshot.NoticeUntil = glfwGetTime() + 12.0;
                NpgsCoreError("{}", _Snapshot.Notice);
            }
        }
        else SaveSceneSnapshot();
    }
    _WasPDown = Down;
}

void FApplication::SaveSceneSnapshot()
{
    const double SaveBegin = glfwGetTime();
    try
    {
        using Access = FSceneSnapshotAccess;
        const auto Stamp = std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::system_clock::now().time_since_epoch()).count();
        auto Directory = SnapshotDirectory() / ("Scene_" + std::to_string(Stamp) + "_f" + std::to_string(_FrameCount));
        std::filesystem::create_directories(Directory);
        auto Dump = MakeShaderParameterDump(_Renderer->GetFrameGameArgs(), _Renderer->GetFramePrepassArgs(),
            _Renderer->GetFrameBlackHoleArgs(), _FrameCount, _Renderer->GetDiskTexture());
        Dump["SceneSnapshotVersion"] = 1;
        Dump["DenseSurfaceParametersVersion"] = 1;
        Dump["Build"] = __DATE__ " " __TIME__;
        Dump["SavedUnixMicroseconds"] = Stamp;
        Dump["WorkingDirectory"] = std::filesystem::current_path().string();
        if (const char* Count = std::getenv("NPGS_STARS_PER_FIELD")) Dump["NPGS_STARS_PER_FIELD"] = Count;
        Dump["Resolution"] = {_WindowSize.width, _WindowSize.height};
        Dump["DiskTexture"] = _Renderer->GetDiskTexture();
        Dump["WorldSurfaces"] = Access::Encode(_Renderer->GetFrameWorldSurfaces());
        Dump["RestoreNotes"] = "Requires matching world generation and game assets. Restores physical state and frozen observation time; render inputs are derived by the current architecture. Space resumes simulation. GPU history, exposure adaptation and streaming progress are rebuilt, not serialized.";
        Dump["FixedPointEncoding"] = "16 little-endian bytes, signed 128-bit; positions m/2^32, times s/2^40";
        Access::Application(Dump["State"], *this, false);
        if (_Snapshot.Replay) Dump["State"]["_WorldPaused"] = _Snapshot.ResumePaused;
        Dump["Catalog"] = Access::Catalog(*this);
        const auto Temporary = Directory / "scene.json.tmp";
        std::ofstream Output(Temporary, std::ios::binary);
        Output.exceptions(std::ios::failbit | std::ios::badbit);
        Output << Dump.dump(2) << '\n';
        Output.close();
        std::filesystem::rename(Temporary, Directory / "scene.json");
        _Snapshot.Notice = "场景快照已保存：" + (Directory / "scene.json").string();
        _Snapshot.NoticeUntil = glfwGetTime() + 12.0;
        NpgsCoreInfo("{}", _Snapshot.Notice);
    }
    catch (const std::exception& Error)
    {
        _Snapshot.Notice = std::string("快照保存失败：") + Error.what();
        _Snapshot.NoticeUntil = glfwGetTime() + 12.0;
        NpgsCoreError("{}", _Snapshot.Notice);
    }
    // File I/O is not simulation time and must not create a large navigation step.
    _CurrentTime = glfwGetTime();
    _LastFrameTime += _CurrentTime - SaveBegin;
}

void FApplication::LoadSceneSnapshot(const std::string& Filename)
{
    try
    {
        using Access = FSceneSnapshotAccess;
        auto Name = Filename;
        if (Name.size() >= 2 && Name.front() == '"' && Name.back() == '"') Name = Name.substr(1, Name.size() - 2);
        auto Path = std::filesystem::path(Name);
        if (std::filesystem::is_directory(Path)) Path /= "scene.json";
        std::ifstream Input(Path, std::ios::binary);
        Input.exceptions(std::ios::failbit | std::ios::badbit);
        Access::Json Dump;
        Input >> Dump;
        if (Dump.at("SceneSnapshotVersion") != 1) throw std::runtime_error("Unsupported scene snapshot version");
        Access::MigrateDenseSurfaceParameters(Dump);
        auto& State = Dump.at("State");
        Access::Application(State, *this, true, false);
        auto GameArgs = Access::Decode<FGameArgs>(Dump.at("FGameArgs"));
        auto HoleArgs = Access::Decode<FBlackHoleArgs>(Dump.at("FBlackHoleArgs"));
        const auto Disk = Dump.at("DiskTexture").get<std::string>();
        if (Disk != "NPGSTexture" && std::find(_DiskTextures.begin(), _DiskTextures.end(), Disk) == _DiskTextures.end())
            throw std::runtime_error("Snapshot disk texture is missing: " + Disk);
        bool SingleDemo = State.value("_BlackHoleDemo", false) && !State.value("_DemoBinary", false);
        auto Catalog = Access::RestoreCatalog(Dump.at("Catalog"), DenseSurfaceSettings(HoleArgs), SingleDemo);
        auto& SceneState = State.at("_WorldScene");
        if (!SceneState.contains("_TimeReference")) SceneState["_TimeReference"] = State.at("_WorldEpoch");
        double SceneTime = State.at("_WorldTimeSeconds").get<double>();
        if (Catalog) Catalog->SetTime(Access::Decode<World::FInstant>(State.at("_WorldClock")), SceneTime);
        if (Catalog) Access::ImportLegacyObjects(SceneState, *Catalog);
        auto SavedScene = Access::Decode<World::FWorldScene>(State.at("_WorldScene"));
        if (SavedScene.ActiveBlackHole() != World::NoObject
            && (!Catalog || (!Catalog->Find(SavedScene.ActiveBlackHole())
                && !Catalog->JointOrbit(SavedScene.ActiveBlackHole()))))
            throw std::runtime_error("Snapshot active black hole is missing");
        // Decode and construct in isolation before changing the live application.
        _VulkanContext->WaitIdle();
        _Renderer->ResetWorldCatalog();
        Access::Application(State, *this, true);
        _World.Catalog = std::move(Catalog);
        _Startup = false;
        _Renderer->SetSceneEnabled(true);
        _Renderer->SetDemoBackground(_BlackHoleDemo ? _DemoBackground : 0);
        if (_BlackHoleDemo && _DemoBackground == 2 && !_DemoSky)
        {
            World::FStellarCatalog Background;
            Background.Generate();
            _DemoSky = Background.MakeFixedSky(Background.InitialBlackHole().Position);
        }
        _SolarTest = {};
        Access::BindCatalog(*this);
        InitializeScreens();
        _Snapshot.ResumePaused = _World.Paused;
        _World.Paused = true;
        _Snapshot.Replay = std::getenv("NPGS_SNAPSHOT_LIVE") == nullptr;
        _Snapshot.CaptureStepSeconds = 0.0;
        if (!_Snapshot.Replay)
        {
            _World.Paused = _Snapshot.ResumePaused;
            if (const char* Step = std::getenv("NPGS_SNAPSHOT_STEP_SECONDS"); Step && std::getenv("NPGS_SNAPSHOT_CAPTURE"))
            {
                double Seconds = std::stod(Step);
                if (!(Seconds > 0.0) || !std::isfinite(Seconds))
                    throw std::invalid_argument("A live capture requires a finite positive time step");
                _Snapshot.CaptureStepSeconds = Seconds;
            }
        }
        _Snapshot.CaptureFrames = 0;
        _Snapshot.GameArgs = GameArgs;
        _Snapshot.HoleArgs = HoleArgs;
        if (_World.Catalog) UpdateWorldObservation();
        if (_World.Enabled)
        {
            SyncGeodesicParameters();
            if (SingleCameraFrame()) _Geodesic.Geometry = {};
            else World::ConfigureWorldGeometry(_Geodesic,
                World::MakeCpuScene(_World.Scene, _World.Observer, _World.TimeSeconds));
        }
        _Renderer->SetDiskTexture(Disk);
        _Renderer->ResetHistory();
        _DiskStateChanged = false;
        _HasLastRadius = false;
        _World.HoveredObject = World::NoObject;
        _World.HoverText.clear();
        _BufferedScrollY = 0.0f;
        _bIsDraggingInWorld = _bIsDraggingRightInWorld = false;
        _bLeftMousePressedInWorld = _bRightMousePressedInWorld = false;
        _bFirstMouse = _bFirstMouseRight = true;
        ++_World.InspectionRevision;
        _Snapshot.Notice = "已载入快照（空格恢复操作）：" + Path.string();
        if (Dump.at("Resolution") != Access::Json::array({_WindowSize.width, _WindowSize.height}))
            _Snapshot.Notice += "；窗口分辨率与保存时不同";
        _Snapshot.NoticeUntil = glfwGetTime() + 12.0;
        NpgsCoreInfo("{}", _Snapshot.Notice);
    }
    catch (const std::exception& Error)
    {
        _Snapshot.Notice = std::string("快照加载失败：") + Error.what();
        _Snapshot.NoticeUntil = glfwGetTime() + 12.0;
        NpgsCoreError("{}", _Snapshot.Notice);
    }
    _LastFrameTime = _PreviousTime = _CurrentTime = glfwGetTime();
    _DeltaTime = _LastDeltaTime = 0.0;
}

void FApplication::RenderSceneSnapshot()
{
    auto GameArgs = _Snapshot.GameArgs;
    GameArgs.Resolution = glm::vec2(_WindowSize.width, _WindowSize.height);
    _Renderer->UploadParameters(GameArgs, _Snapshot.HoleArgs);
    if (!_World.Enabled) return;
    // 快照冻结物理时刻与操作输入；观测绑定、驻留和渲染包走正式准备路径。
    UpdateWorldParameters();
}

void FApplication::DumpArgsToJson(const std::string& Filepath)
{
    try
    {
        const std::filesystem::path Path(Filepath);
        if (Path.has_parent_path())
            std::filesystem::create_directories(Path.parent_path());
        std::ofstream Output(Path);
        Output.exceptions(std::ios::failbit | std::ios::badbit);
        auto Dump = MakeShaderParameterDump(_Renderer->GetFrameGameArgs(), _Renderer->GetFramePrepassArgs(),
            _Renderer->GetFrameBlackHoleArgs(), _FrameCount, _Renderer->GetDiskTexture());
        const auto& Display = _Renderer->GetDisplaySettings();
        const auto& Optics = _Renderer->GetOpticsSettings();
        const auto& Camera = _Renderer->GetCameraSettings();
        Dump["ColorPipeline"] = {{"WorkingSpace", "linear-sRGB-D65"}, {"RadianceUnit", "W m^-2 sr^-1"},
            {"RGBDefinition", "CIE1931 XYZ integrals without 683 or white normalization, transformed to linear sRGB"},
            {"Calibration", "reference-scaled legacy source models"},
            {"SkyScale", Radiometry::kSkyRadianceScale},
            {"NebulaScale", Radiometry::kNebulaRadianceScale},
            {"ThermalScale", Radiometry::kThermalRadianceScale},
            {"SceneStorage", "RGBA32F"}, {"ColorTextures", "sRGB"}, {"Output", "sRGB-SDR"},
            {"ExposureEV", Display.ExposureEV}, {"BloomStrength", Display.BloomStrength},
            {"LensOptics", {{"Enabled", Optics.Enabled}, {"Model", "Factorization-normalized-PSF"},
                {"HaloFraction", Display.BloomStrength}, {"DiffractionFraction", Optics.Diffraction},
                {"GhostFraction", Optics.Ghosts}, {"BeforeExposure", true}}},
            {"Camera", {{"LuminanceCurveEnabled", Camera.HdrBeforeLens != 0}, {"SensorEnabled", Camera.SensorEnabled}, {"SensorLeak", Camera.SensorBloom},
                {"OverexposureGlow", Camera.Glow}, {"ArtisticBloom", Camera.ArtisticBloom},
                {"LocalCompression", Camera.LocalContrast}}},
            {"Aperture", "Assets/Textures/Optics/Aperture.png"}, {"GhostCount", 5},
            {"ToneMapping", Display.ToneMapping == 3 ? "global-luminance-Naka-Rushton-n0.74" :
                Display.ToneMapping == 2 ? "local-log-luminance-Reinhard" :
                Display.ToneMapping == 1 ? "Reinhard-luminance" : "disabled"}};
        const auto& Curve = _Renderer->GetLuminanceCurve();
        auto& CurveDump = Dump["ColorPipeline"]["LuminanceCurve"];
        CurveDump = {{"MinimumLog2Y", Curve.Minimum}, {"MaximumLog2Y", Curve.Maximum},
            {"Interpolation", "shape-preserving-cubic-Hermite"}, {"OutsideRange", "constant-endpoint-gain"}};
        for (int I = 0; I < Curve.Count; ++I)
            CurveDump["Points"].push_back({Curve.Points[I].X, Curve.Points[I].Y});
        Output << Dump.dump(2) << '\n';
        Output.close();
        NpgsCoreInfo("Saved shader parameters to {}", Filepath);
    }
    catch (const std::exception& Error)
    {
        NpgsCoreError("Failed to save shader parameters to {}: {}", Filepath, Error.what());
    }
}
} // namespace Npgs

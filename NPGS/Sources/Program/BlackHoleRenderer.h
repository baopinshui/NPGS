#pragma once

#include <array>
#include <memory>
#include <string>
#include <vector>
#include "DataStructures.h"
#include "LensOptics.h"
#include "WorldSceneGpu.h"
#include "WorldVisibility.h"
#include "WorldSurface.h"
#include "WorldlineResidency.h"
#include "WorldGuides.h"
#include "CatalogResidency.h"
#include "PlanetFiniteCache.h"
#include "Engine/Core/Runtime/AssetLoaders/AssetManager.h"
#include "Engine/Core/Runtime/AssetLoaders/Shader.h"
#include "Engine/Core/Runtime/AssetLoaders/Texture.h"
#include "Engine/Core/Runtime/Graphics/Renderers/PipelineManager.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/ShaderResourceManager.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/VulkanUIRenderer.h"

namespace Npgs
{
class FBlackHoleRenderer
{
    using FContext = Runtime::Graphics::FVulkanContext;
    using FUIRenderer = Runtime::Graphics::FVulkanUIRenderer;

public:
    struct FDisplaySettings
    {
        float ExposureEV = 20.0f;
        float BloomStrength = 0.08f;
        std::int32_t ToneMapping = 1;
    };
    FDisplaySettings& GetDisplaySettings() { return _DisplaySettings; }
    const FDisplaySettings& GetDisplaySettings() const { return _DisplaySettings; }
    FLuminanceCurve& GetLuminanceCurve() { return _LuminanceCurve; }
    const FLuminanceCurve& GetLuminanceCurve() const { return _LuminanceCurve; }
    FLensOptics::FCameraSettings& GetCameraSettings() { return _CameraSettings; }
    const FLensOptics::FCameraSettings& GetCameraSettings() const { return _CameraSettings; }
    FLensOptics::FSettings& GetOpticsSettings() { return _OpticsSettings; }
    const FLensOptics::FSettings& GetOpticsSettings() const { return _OpticsSettings; }
    struct FUITextures
    {
        ImTextureID RKKVID{}, stage0ID{}, stage1ID{}, stage2ID{}, stage3ID{}, stage4ID{};
    };
    FBlackHoleRenderer(FContext* Context, vk::Extent2D& Size, FUIRenderer& UIRenderer,
                       std::vector<std::string>& DiskTextures);
    ~FBlackHoleRenderer();
    void Initialize();
    bool BeginFrame();
    void RenderFrame();
    void ResizeTargets();
    void ResetHistory();
    void ResetWorldCatalog(); // Caller must wait for outstanding GPU work before replacing the catalog.
    void UploadParameters(const FGameArgs& GameArgs, const FBlackHoleArgs& BlackHoleArgs);
    void UploadWorldScene(const World::FWorldSceneGpu& Scene, const World::FWorldSurfacesGpu& Surfaces = {});
    void SetWorldCatalog(const World::FCatalogFrame& Frame);
    void SetSceneEnabled(bool Enabled) { _SceneEnabled = Enabled; }
#ifdef NPGS_SINGLE_FILE_DEMO
    void SelectSingleMethod(bool Separated);
#endif
    void SetDemoBackground(int Mode) { _DemoBackground = Mode; }
    bool IsWorldSkyReady() const;
    const std::vector<World::FCatalogObservationQuery>& ObservationQueries() const { return _ObservationQueries; }
    const std::vector<World::FCatalogJointQuery>& JointMotionQueries() const { return _JointMotionQueries; }
    World::FGuideSettings& GetGuideSettings() { return _GuideSettings; }
    void SetWorldGuides(std::vector<World::FGuideSegment> Segments);
    std::size_t GuideSegmentCount() const { return _GuideSegments.size(); }
    void SetDiskTexture(const std::string& Name);
    std::vector<float> CaptureHDR(FGameArgs& GameArgs, FBlackHoleArgs& BlackHoleArgs, int AccumulationFrames,
                                  std::vector<std::uint8_t>* DisplayRGBA = nullptr);
    const FGameArgs& GetFrameGameArgs() const { return _FrameGameArgs; }
    const FGameArgs& GetFramePrepassArgs() const { return _FramePrepassArgs; }
    const FBlackHoleArgs& GetFrameBlackHoleArgs() const { return _FrameBlackHoleArgs; }
    const World::FWorldSurfacesGpu& GetFrameWorldSurfaces() const { return _FrameWorldSurfaces; }
    const std::string& GetDiskTexture() const { return _DiskTexture; }
    const FUITextures& GetUITextures() const { return Textures; }

private:
    void InitializeAttachments();
    bool _SceneEnabled = true;
#ifdef NPGS_SINGLE_FILE_DEMO
    void BindDemoTextures();
    bool _Separated = false;
#endif
    int _DemoBackground = 0;
    void LoadAssets();
    void CreatePipelines();
    void CreateWorldTransportPipelines(bool Full = true);
    vk::Pipeline GetWorldTransportPipeline(unsigned Pass);
    std::array<bool, 4> WorldLocalKinds() const;
    void CreateFramebuffers();
    void DestroyFramebuffers();
    void CreatePostDescriptors();
    void GetPipelines();
    void InitHistoryFrame();
    void UpdatePresentSemaphores();
    void RecordPrepass(vk::CommandBuffer CommandBuffer);
    void RecordComposite(vk::CommandBuffer CommandBuffer);
    void RecordHistoryCopy(vk::CommandBuffer CommandBuffer);
    void RecordBlend(vk::CommandBuffer CommandBuffer);
    void RecordGuides(vk::CommandBuffer CommandBuffer);
    void RecordScene(vk::CommandBuffer CommandBuffer);
    void RecordWorldScene(vk::CommandBuffer CommandBuffer);
    void RecordWorldFarCache(vk::CommandBuffer CommandBuffer);
    void RecordCatalog(vk::CommandBuffer CommandBuffer);
    void InitializePlanetIncidentResources(vk::CommandBuffer CommandBuffer);
    void InitializePlanetCloudFluxResources(vk::CommandBuffer CommandBuffer);
    void RecordPlanetCloudFlux(vk::CommandBuffer CommandBuffer);
    void RecordPlanetWeather(vk::CommandBuffer CommandBuffer);
    void CreatePlanetCloudShapeResources(vk::CommandBuffer CommandBuffer);
    void RecordPlanetCloudShape(vk::CommandBuffer CommandBuffer);
    void RecordPlanetCloudShadows(vk::CommandBuffer CommandBuffer);
    void RecordPlanetCaches(vk::CommandBuffer CommandBuffer);
    std::vector<std::uint32_t> PrepareWorldTransportMask(const World::FWorldSceneGpu& Scene);
    void PreparePlanetMaterialReceivers();
    void PreparePlanetFarUpload();
    void RecordPlanetFarPhotometry(vk::CommandBuffer CommandBuffer);
    void RecordPlanetLighting(vk::CommandBuffer CommandBuffer);
    void RecordPlanetSkyViews(vk::CommandBuffer CommandBuffer);
    void InitializePlanetResponseResources(vk::CommandBuffer CommandBuffer);
    void RecordPlanetResponses(vk::CommandBuffer CommandBuffer);
    std::uint32_t RecordPlanetResponse(vk::CommandBuffer CommandBuffer, std::uint32_t Index);
    void RecordPlanetResponseProjection(vk::CommandBuffer CommandBuffer, std::uint32_t Index);

    void RecordWorldSkyCache(vk::CommandBuffer CommandBuffer);
    void ReadWorldFrameTiming(std::uint32_t Frame);
    void ResizeMotionRequests(std::uint32_t Capacity);
    void ResetMotionRequests(vk::CommandBuffer Commands);
    void RecordMotionRequests(vk::CommandBuffer Commands);
    void ReadMotionRequests(std::uint32_t Frame);
    void PrepareWorldSkyUpload();
    void RecordWorldSkyUpload(vk::CommandBuffer Commands);
    void BindCatalogBuffer(std::uint32_t Frame, std::uint32_t Binding,
        Runtime::Graphics::FDeviceLocalBuffer& Buffer);
    bool EnsureCatalogBuffer(std::uint32_t Binding, std::size_t Required,
        std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>>& Buffers,
        vk::BufferUsageFlags ExtraUsage = {}, bool ReclaimExcess = false);

    FContext* _VulkanContext;
    World::FGuideSettings _GuideSettings;
    std::vector<World::FGuideSegment> _GuideSegments;
    Runtime::Asset::FShader* GuideShader = nullptr;
    vk::Pipeline GuidePipeline;
    vk::PipelineLayout GuideLayout;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> GuideBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _GuideCapacities{};
    vk::Extent2D& _WindowSize;
    vk::Extent2D _TargetSize{};
    FUIRenderer& _UIRenderer;
    std::vector<std::string>& _DiskTextures;
    FUITextures Textures;
    ImTextureID _BlurTexture = 0;
    FGameArgs _FrameGameArgs{}, _FramePrepassArgs{};
    FDisplaySettings _DisplaySettings;
    FLensOptics::FSettings _OpticsSettings;
    FLensOptics::FCameraSettings _CameraSettings;
    FLuminanceCurve _LuminanceCurve;
    std::unique_ptr<FLensOptics> _Optics;
    FBlackHoleArgs _FrameBlackHoleArgs{};
    World::FWorldSceneGpu _FrameWorldScene{};
    World::FWorldSurfacesGpu _FrameWorldSurfaces{};
    std::vector<World::FScreenRegion> _WorldTransportRegions;
    bool _WorldSceneActive = false;
    vk::QueryPool _WorldTimingPool;
    std::vector<std::uint64_t> _WorldTimingFrames;
    std::uint64_t _WorldTimingSerial = 0;
    double _WorldTimestampPeriod = 0.0;
    std::string _DiskTexture = "NPGSTexture";
    std::unique_ptr<Runtime::Graphics::FColorAttachment> HistoryAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> DistortionAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> VolumetricAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> BlackHoleAttachment;
    std::unique_ptr<Runtime::Graphics::FDepthStencilAttachment> WorldDepthAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> SceneColorAttachment;
    vk::ImageLayout _SceneColorLayout = vk::ImageLayout::eUndefined;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> UIBlurPingAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> UIBlurPongAttachment;
    std::unique_ptr<Runtime::Graphics::FColorAttachment> UIBlurAttachment;
    vk::RenderingAttachmentInfo DistortionAttachmentInfo;
    vk::RenderingAttachmentInfo VolumetricAttachmentInfo;
    vk::RenderingAttachmentInfo BlackHoleAttachmentInfo;
    vk::RenderingAttachmentInfo HistoryAttachmentInfo;
    vk::RenderingAttachmentInfo SceneColorAttachmentInfo;
    Runtime::Asset::FShader* PrepassShader = nullptr;
    Runtime::Asset::FShader* CompositeShader = nullptr;
    static constexpr std::size_t WorldTransportStageCount = 28;
    std::array<Runtime::Asset::FShader*, WorldTransportStageCount> WorldTransportShaders{};
    Runtime::Asset::FShader* WorldFlatShader = nullptr;
    Runtime::Asset::FShader* WorldSurfaceShader = nullptr;
    Runtime::Asset::FShader* WorldFarShader = nullptr;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> WorldFarBuffer;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogNodeBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogMotionBuffers, CatalogObservationBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> ConicWorldlineBuffers;
    std::array<World::FWorldlineResidency, Config::Graphics::kMaxFrameInFlight> _WorldlineResidency;
    std::array<std::shared_ptr<const std::vector<World::FCatalogJointMotionGpu>>, Config::Graphics::kMaxFrameInFlight> _JointUploaded;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> JointMotionBuffers;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> MotionRequestBuffer;
    std::array<std::unique_ptr<Runtime::Graphics::FStagingBuffer>, Config::Graphics::kMaxFrameInFlight> MotionReadbacks;
    std::array<std::shared_ptr<const std::vector<std::uint32_t>>, Config::Graphics::kMaxFrameInFlight> _MotionRequestSystems;
    std::array<double, Config::Graphics::kMaxFrameInFlight> _MotionRequestUnits{};
    std::array<std::shared_ptr<const std::vector<World::FInstant>>, Config::Graphics::kMaxFrameInFlight> _MotionRequestReferences;
    std::array<std::shared_ptr<const std::vector<std::uint32_t>>, Config::Graphics::kMaxFrameInFlight> _ObservationRequestSystems;
    std::vector<World::FCatalogObservationQuery> _ObservationQueries;
    std::array<std::shared_ptr<const std::vector<World::FCatalogJointMotionGpu>>, Config::Graphics::kMaxFrameInFlight> _MotionRequestPackets;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _MotionRequestGenerations{};
    std::array<std::shared_ptr<const std::vector<std::uint32_t>>, Config::Graphics::kMaxFrameInFlight> _MotionRequestVersions;
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _MotionReadbackPending{};
    std::vector<World::FCatalogJointQuery> _JointMotionQueries;
    std::unordered_map<std::uint32_t, std::uint64_t> _JointMotionLastUsed;
    std::uint64_t _MotionFeedbackSerial = 0;
    std::uint32_t _MotionRequestCapacity = 0;
    bool _LastMotionFrameComplete = true;
    std::vector<std::vector<std::uint32_t>> _MotionUploadedVersions, _ObservationUploadedVersions;
    std::vector<std::vector<std::uint64_t>> _ObservationUploadedBlocks;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _ObservationUploadedRevisions{};
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogStarBuffers;
    std::array<Runtime::Asset::FShader*, 32> CatalogComputeShaders{};
    Runtime::Asset::FShader* CatalogRasterShader = nullptr;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogPageBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogResidentBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogWorkBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> SkyNodeBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> SkySourceBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> SkyLightBuffers;
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _SkyBoundsRebuild{};
    std::array<std::vector<std::uint32_t>, Config::Graphics::kMaxFrameInFlight> _SkyBoundsUpdates;
    std::vector<std::shared_ptr<const World::FCatalogSky>> _SkyUploaded;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _SkyVersions{};
    struct FSkyUpload
    {
        std::shared_ptr<Runtime::Graphics::FDeviceLocalBuffer> Nodes, Sources;
        std::shared_ptr<const World::FCatalogSky> Sky;
        std::size_t CopiedBytes = 0, NodeBytes = 64, SourceBytes = 0;
        std::uint64_t Version = 0;
        std::size_t NodeCapacity = 0, SourceCapacity = 0;
    };
    FSkyUpload _SkyUpload, _SkyReadyUpload;
    // 每帧持有不可变上传包，直到该帧 fence 完成；CPU 不再覆写 GPU 正在复制的源。
    std::array<FSkyUpload, Config::Graphics::kMaxFrameInFlight> _SkyCopies;
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _SkyCopyPending{};
    std::vector<std::uint32_t> _SkyCopyNodes, _SkyCopySources;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> CatalogMaterialBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _MaterialCapacities{};
    std::array<std::shared_ptr<const World::FCatalogMaterialTable>, Config::Graphics::kMaxFrameInFlight> _MaterialTables;
    std::vector<std::vector<World::FCatalogResidentGpu>> _CatalogPayloads;
    std::array<World::FCatalogResidency, Config::Graphics::kMaxFrameInFlight> _CatalogResidency;
    std::array<std::array<std::size_t, 71>, Config::Graphics::kMaxFrameInFlight> _CatalogBufferBytes{};
    std::array<std::uint32_t, Config::Graphics::kMaxFrameInFlight> _CatalogGpuCapacity{};
    std::uint32_t _CatalogResidentSlots = 0;
    std::array<std::vector<World::FUnresolvedCatalogPage>, Config::Graphics::kMaxFrameInFlight> _UnresolvedUploaded;
    std::array<std::uint32_t, Config::Graphics::kMaxFrameInFlight> _UnresolvedBase{};
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> SystemPhotometryBuffers;
    std::vector<bool> _CatalogInitialized;
    World::FCatalogFrame _CatalogFrame;
    std::vector<std::uint32_t> _PotentialPlanetReceivers; // Catalog input before this view selects its material consumers.
    vk::Pipeline CatalogSurfacePipeline, CatalogPointPipeline;
    Runtime::Asset::FShader* StarRasterShader = nullptr;
    Runtime::Asset::FShader* StarDepthShader = nullptr;
    Runtime::Asset::FShader* StarGateDepthShader = nullptr;
    vk::Pipeline StarRasterPipeline, StarDepthPipeline, StarGateDepthPipeline;
    vk::PipelineLayout StarRasterLayout, StarDepthLayout, StarGateDepthLayout;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> StarSurfaceBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _StarSurfaceCounts{}, _StarSurfaceChanges{};
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetCounts{}, _PlanetChanges{};
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetOpticalBuffers;
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _PlanetOpticalReady{};
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImage>, Config::Graphics::kMaxFrameInFlight> PlanetIncidentImages;
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImageView>, Config::Graphics::kMaxFrameInFlight> PlanetIncidentViews;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> PlanetIncidentSampler;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetIncidentCapacity{};
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetFrameBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetFrameBytes{};
    struct FPlanetFarStamp
    {
        bool Valid = false;
        std::uint64_t Generation = 0, SkyVersion = 0, MotionRevision = 0, MaterialGeneration = 0;
        glm::uvec4 Clock{}; // Full fixed-point event time, not a float timestamp.
        float Scale = 0.0f, FadeRadius = 0.0f;
        std::shared_ptr<const World::FCatalogSky> Sky;
        std::shared_ptr<const std::vector<World::FCatalogJointMotionGpu>> Joints;
        std::shared_ptr<const World::FCatalogWorldlineBlocks> Worldlines;
        std::vector<std::uint32_t> MaterialVersions, PlanetVersions, NearCandidates;
        std::vector<glm::uvec2> Receivers;
        std::vector<World::FPlanetFrameGpu> Frames;
        std::vector<World::FCatalogSystemPhotometryGpu> Systems;
    };
    std::array<FPlanetFarStamp, Config::Graphics::kMaxFrameInFlight> _PlanetFarStamps;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _PlanetFarMotionRevisions{};
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _MotionUploadedRevisions{};
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _PlanetFarReuse{};
    bool _PlanetProbeWritten = false;
    enum class ECloudShapeState : std::uint8_t { Unrequested, Requested, Ready };
    ECloudShapeState _CloudShapeState = ECloudShapeState::Unrequested;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetPhotonBuffers, PlanetLightBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetPhotonBytes{}, _PlanetLightBytes{};
    std::uint64_t _PlanetLightRevision = 1;
    struct FPlanetLightingStamp
    {
        std::uint64_t Revision = 0;
        float Time = 0.0f;
        std::vector<std::uint32_t> Candidates, Versions;
    };
    std::array<FPlanetLightingStamp, Config::Graphics::kMaxFrameInFlight> _PlanetLightingStamps;
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImage>, Config::Graphics::kMaxFrameInFlight> PlanetCloudFluxImages;
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImageView>, Config::Graphics::kMaxFrameInFlight> PlanetCloudFluxViews;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> PlanetCloudFluxSampler;
    std::unique_ptr<Runtime::Graphics::FVulkanImage> PlanetCloudShapeImage;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> PlanetLiquidMeanBuffer;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetCloudShapeView;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetCloudShapeStorageView;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> PlanetCloudShapeSampler;
    std::unique_ptr<Runtime::Graphics::FVulkanImage> PlanetCloudOctaveImage;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetCloudOctaveView;
    std::unique_ptr<Runtime::Graphics::FVulkanImage> PlanetCloudBillowImage;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetCloudBillowView;
    std::unique_ptr<Runtime::Graphics::FVulkanImage> PlanetCloudBillowOctaveImage;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetCloudBillowOctaveView;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetCloudFluxCapacity{};
    std::array<vk::Extent3D, Config::Graphics::kMaxFrameInFlight> _PlanetCloudFluxExtent{};
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _PlanetCloudFluxSerial{};
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _PlanetSkyFluxSerial{};
    std::array<bool, Config::Graphics::kMaxFrameInFlight> _PlanetSkyVolumeClouds{};
    std::array<FPlanetLightingStamp, Config::Graphics::kMaxFrameInFlight> _PlanetCloudFluxStamps;
    struct FPlanetWeatherAtlas
    {
        std::unique_ptr<Runtime::Graphics::FVulkanImage> Image;
        std::unique_ptr<Runtime::Graphics::FVulkanImageView> View;
        std::size_t Capacity = 0;
        FPlanetLightingStamp Stamp;
    };
    std::shared_ptr<FPlanetWeatherAtlas> _PlanetWeatherAtlas;
    std::array<std::shared_ptr<FPlanetWeatherAtlas>, Config::Graphics::kMaxFrameInFlight> _PlanetWeatherBindings;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetCloudShadowRequests;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetCloudShadowStates;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetCloudShadowSamples;
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImage>, Config::Graphics::kMaxFrameInFlight> PlanetCloudShadowImages;
    std::array<std::unique_ptr<Runtime::Graphics::FVulkanImageView>, Config::Graphics::kMaxFrameInFlight> PlanetCloudShadowViews;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetShadowCapacity{};
    std::array<std::vector<glm::uvec4>, Config::Graphics::kMaxFrameInFlight> _PlanetShadowLayouts;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _PlanetShadowGenerations{};
    std::array<std::vector<glm::vec4>, Config::Graphics::kMaxFrameInFlight> _PlanetCloudFluxRotations;
    std::array<std::vector<glm::vec4>, Config::Graphics::kMaxFrameInFlight> _PlanetGasResponseModels;
    std::array<std::vector<std::uint32_t>, Config::Graphics::kMaxFrameInFlight> _PlanetGasResponseCandidates;
    struct FPlanetLightInputs
    {
        glm::uvec4 Clock{};
        std::uint64_t MotionRevision = 0, ObservationRevision = 0, MaterialGeneration = 0;
        glm::vec2 ObservationMode{};
        float UnitsPerMeter = 0.0f;
        std::vector<std::uint32_t> MaterialVersions;
        std::vector<World::FPosition> Positions;
        std::vector<World::FPlanetFrameGpu> Frames;
        std::shared_ptr<const World::FCatalogWorldlineBlocks> Worldlines;
    };
    std::array<FPlanetLightInputs, Config::Graphics::kMaxFrameInFlight> _PlanetLightInputs;
    std::array<std::shared_ptr<const std::vector<World::FCatalogJointMotionGpu>>,
        Config::Graphics::kMaxFrameInFlight> _PlanetLightJoints;
    std::array<std::vector<World::FPlanetFrameGpu>, Config::Graphics::kMaxFrameInFlight> _PlanetLightRegions;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetUpdateBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetUpdateBytes{};
    std::array<std::shared_ptr<const World::FCatalogSky>, Config::Graphics::kMaxFrameInFlight> _PlanetLightSkies;
    std::array<std::uint64_t, Config::Graphics::kMaxFrameInFlight> _PlanetLightSkyVersions{};
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetAngularBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetAngularBytes{};
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> PlanetSkyBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetSkyBytes{};
    std::array<FPlanetLightingStamp, Config::Graphics::kMaxFrameInFlight> _PlanetSkyStamps;
    // Derived optical responses are shared by physical model, independently of object residency.
    // Four 48 MiB entries bound the response budget; eviction never removes a catalog object.
    struct FPlanetResponseSlot
    {
        std::array<glm::vec4, 6> Key{};
        std::uint64_t Used = 0;
        bool Pinned = false;
    };
    std::array<FPlanetResponseSlot, 4> _PlanetResponseSlots;
    std::uint64_t _PlanetResponseClock = 0;
    std::unique_ptr<Runtime::Graphics::FVulkanImage> PlanetResponseImage;
    std::unique_ptr<Runtime::Graphics::FVulkanImageView> PlanetResponseView;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> PlanetResponseSampler;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> PlanetRayMeasureBuffer, PlanetResidualBuffer, PlanetPathGeometryBuffer;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetResponseMappingBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetCloudBuffers, PlanetDropletBuffers, PlanetEmissionBuffers;
    std::array<std::size_t, Config::Graphics::kMaxFrameInFlight> _PlanetDropletCounts{};
    World::FPlanetFiniteCache _PlanetFiniteCache;
    std::array<std::vector<std::uint64_t>, Config::Graphics::kMaxFrameInFlight> _PlanetFiniteVersions;
    std::array<std::map<std::uint32_t, std::uint32_t>, Config::Graphics::kMaxFrameInFlight> _PlanetFiniteMappings;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetGroundBoundBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetSkySlopeBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetSkyChangeBuffers,PlanetSkyLinearBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetAngularOrderBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetIncidentColumnBuffers;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetOceanWorkBuffers;
    std::array<std::uint64_t,Config::Graphics::kMaxFrameInFlight> _PlanetSkyDeltaBaseRevision{};

    std::array<std::vector<World::FPlanetFrameGpu>, Config::Graphics::kMaxFrameInFlight> _PlanetSkyFrames;
    vk::PipelineLayout CatalogRasterLayout;
    std::vector<World::FCatalogStarGpu> _FrameCatalogStars;
    std::uint64_t _WorldFarKey = 0;
    std::array<std::uint64_t, 8> _WorldStarFarKeys{};
    bool _WorldFarValid = false;
    Runtime::Asset::FShader* BlendShader = nullptr;
    Runtime::Asset::FTextureCube* Background0 = nullptr;
    Runtime::Asset::FTextureCube* Antiground0 = nullptr;
    Runtime::Asset::FTextureCube* Background1 = nullptr;
    Runtime::Asset::FTextureCube* Antiground1 = nullptr;
    Runtime::Asset::FTextureCube* Background2 = nullptr;
    Runtime::Asset::FTextureCube* Antiground2 = nullptr;
    Runtime::Asset::FTexture2D* RKKV = nullptr;
    Runtime::Asset::FTexture2D* stage0 = nullptr;
    Runtime::Asset::FTexture2D* stage1 = nullptr;
    Runtime::Asset::FTexture2D* stage2 = nullptr;
    Runtime::Asset::FTexture2D* stage3 = nullptr;
    Runtime::Asset::FTexture2D* stage4 = nullptr;
    Runtime::Asset::FTexture2D* NPGSTexture = nullptr;
    Runtime::Asset::FAssetManager* AssetManager = nullptr;
    Runtime::Graphics::FShaderResourceManager* ShaderResourceManager = nullptr;
    Runtime::Graphics::FPipelineManager* PipelineManager = nullptr;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> Sampler;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> FramebufferSampler;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> PointSampler;
    std::unique_ptr<Runtime::Graphics::FVulkanSampler> NoiseSampler;
    std::unique_ptr<Runtime::Asset::FTexture3D> NoiseTexture;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> GridPhaseBuffer;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> QuadOnlyVertexBuffer;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, 3> WorldRayBuffers;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> WorldLocalQueueBuffer;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> SkyWorkBuffer;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> SkyProjectionBuffer;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> PlanetReflectionBuffers;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> WorldCoarseBuffer, WorldCoarseCellBuffer;
    std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer> SingleFineBuffer, SingleCoarseBuffer;
    std::uint32_t WorldRayCapacity = 0;
    std::uint32_t WorldCoarseCapacity = 0;
    std::vector<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>> WorldSurfaceBuffers;
    std::array<std::unique_ptr<Runtime::Graphics::FDeviceLocalBuffer>, Config::Graphics::kMaxFrameInFlight> WorldCoverageBuffers;
    struct FWorldCoverageLayout
    {
        std::size_t Capacity = 0;
        std::size_t MaskBytes = 0;
        std::size_t ProxyBytes = 0;
        std::size_t OrbitOffset = 0;
        std::size_t OrbitBytes = 0;
    };
    std::array<FWorldCoverageLayout, Config::Graphics::kMaxFrameInFlight> WorldCoverageLayouts{};
    vk::Pipeline PrepassPipeline;
    vk::Pipeline CompositePipeline;
    std::array<vk::Pipeline, WorldTransportStageCount> WorldTransportPipelines;
    vk::Pipeline WorldVacuumCellPipeline;
    vk::Pipeline WorldFlatPipeline;
    vk::Pipeline WorldSurfacePipeline;
    vk::Pipeline BlendPipeline;
    vk::PipelineLayout PrepassPipelineLayout;
    vk::PipelineLayout CompositePipelineLayout;
    std::array<vk::PipelineLayout, WorldTransportStageCount> WorldTransportLayouts;
    vk::PipelineLayout WorldFlatPipelineLayout;
    vk::PipelineLayout WorldSurfacePipelineLayout;
    vk::PipelineLayout BlendPipelineLayout;
    std::vector<Runtime::Graphics::FVulkanFence> InFlightFences;
    std::vector<Runtime::Graphics::FVulkanSemaphore> Semaphores_ImageAvailable;
    std::vector<Runtime::Graphics::FVulkanSemaphore> Semaphores_RenderFinished;
    std::vector<Runtime::Graphics::FVulkanCommandBuffer> GraphicsCommandBuffers;
    vk::DeviceSize Offset = 0;
    std::uint32_t CurrentFrame = 0;
    vk::ImageSubresourceRange SubresourceRange{vk::ImageAspectFlagBits::eColor, 0, 1, 0, 1};
};
} // namespace Npgs

#include "BlackHoleRenderer.h"
#include "../Engine/Shaders/Materials/PlanetFarBound.h"
#include "Engine/Shaders/Materials/PlanetLightLayout.h"
#include "Engine/Shaders/Materials/PlanetPathLayout.h"
#include "Engine/Shaders/Common/WorldCriticalFrame.h"
#include "Engine/Shaders/Common/WorldSkyGrid.h"
#include "ConicWorldline.h"
#include <unordered_set>
#include "BlackHoleNoise.h"
#include "WorldSpacetime.h"
#include "PlanetLiquidMeanTable.h"

#include <algorithm>
#include <array>
#include <bit>
#include <chrono>
#include <cstddef>
#include <cstring>
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <numeric>
#include <fstream>
#include <stdexcept>
#include <string_view>
#include <unordered_map>
#include <glm/gtc/packing.hpp>
#include "Engine/Core/Base/Config/EngineConfig.h"
#include "Engine/Core/System/UI/ui_framework.h"

namespace Npgs
{
namespace Art = Runtime::Asset;
namespace Grt = Runtime::Graphics;

namespace
{
// 交互驻留增长使用现有 VMA 子分配器，避免每张表单独分配/释放设备内存。
std::unique_ptr<Grt::FDeviceLocalBuffer> MakeCatalogBuffer(
    std::size_t Bytes, vk::BufferUsageFlags Usage, bool HostWrites = true)
{
    if (!HostWrites)
    {
        // GPU 生成的目录和查询缓存不占用主机可映射池，避免驻留增长触发大块映射。
        VmaAllocationCreateInfo Memory{};
        Memory.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        Memory.requiredFlags = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
        return std::make_unique<Grt::FDeviceLocalBuffer>(Memory,
            vk::BufferCreateInfo({}, Bytes, Usage | vk::BufferUsageFlagBits::eTransferDst));
    }
    const auto& Properties = Grt::FVulkanContext::GetClassInstance()->GetPhysicalDeviceMemoryProperties();
    auto Required = vk::MemoryPropertyFlagBits::eDeviceLocal | vk::MemoryPropertyFlagBits::eHostVisible;
    bool Mappable = false;
    for (std::uint32_t I = 0; I < Properties.memoryTypeCount; ++I)
        Mappable = Mappable || (Properties.memoryTypes[I].propertyFlags & Required) == Required;
    if (!Mappable) return std::make_unique<Grt::FDeviceLocalBuffer>(Bytes, Usage);
    VmaAllocationCreateInfo Memory{};
    Memory.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    Memory.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT;
    Memory.requiredFlags = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
    Memory.preferredFlags = VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    return std::make_unique<Grt::FDeviceLocalBuffer>(Memory,
        vk::BufferCreateInfo({}, Bytes, Usage | vk::BufferUsageFlagBits::eTransferDst));
}

constexpr unsigned WorldTimingStride = 2048;
constexpr unsigned ParentTraceTiming = 67, ChildTraceTiming = 68, WideSkyTiming = 69;
constexpr unsigned WeatherTiming = 70, PlanetFallbackTiming = 71;
constexpr unsigned SingleWorkBytes = 112u;
enum EWorldTransportPass : unsigned
{
    InitPass, StationaryPass, BinaryPass, ResumePass, FinishPass,
    PrecomputePass, SeparatedPass, SeparatedGridPass, SeparatedShellsPass, SeparatedImagePass, SkyPass,
    SkyResolvePass, SkyPointsPass, GatePass, OpaqueDepthPass, GateResetPass,
    GateRestorePass, SingleEntryPass, SingleCorePass, SingleUniformPass, SingleExitPass, SegmentPass,
    FinishNonplanetPass, SegmentNonplanetPass, BinaryCameraPass, SingleMaterialCameraPass,
    CameraCellPass, CameraSkyPass
};
constexpr std::array<unsigned, CameraSkyPass + 1> WorldTransportTimingIds{0, 1, 3, 4, 5, 6, 7, 8, 9, 7, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 57, 5, 57, 31, 31, 0, 4};
std::array<std::vector<unsigned>, Config::Graphics::kMaxFrameInFlight> WorldTimingPasses;
#ifdef NPGS_SINGLE_FILE_DEMO
#include "DemoArgs.h"
constexpr bool UsesGridPhaseCache = true;
#else
enum class ESingleBlackHoleMethod
{
    Separated,
    Hamilton
};

// 旧场景对照也采用哈密顿 RK4/步长反馈，与新场景的单洞、双洞传播核保持同类基准。
const ESingleBlackHoleMethod SingleBlackHoleMethod = [] {
    const char* Method = std::getenv("NPGS_SINGLE_METHOD");
    return Method && std::string_view(Method) == "separated"
        ? ESingleBlackHoleMethod::Separated : ESingleBlackHoleMethod::Hamilton;
}();

const bool UsesGridPhaseCache = SingleBlackHoleMethod == ESingleBlackHoleMethod::Separated;
#endif
constexpr std::array<const char*, CameraSkyPass + 1> WorldTransportNames{
    "WorldScene_init", "WorldScene_stationary",
    "WorldScene_binary", "WorldScene_resume", "WorldScene_finish", "WorldScene_precompute", "WorldScene_separated",
    "WorldScene_separated_grid", "WorldScene_separated_shells", "WorldScene_separated_image",
    "WorldSky", "WorldSkyResolve", "WorldSkyPoints", "WorldGate", "WorldOpaqueDepth", "WorldGateReset", "WorldGateRestore",
    "WorldScene_single_entry", "WorldScene_single_core", "WorldScene_single_uniform", "WorldScene_single_exit", "WorldScene_segment",
    "WorldScene_finish_nonplanet", "WorldScene_segment_nonplanet", "WorldScene_binary_precompute", "WorldScene_material_precompute",
    "WorldScene_camera_cell", "WorldScene_camera_sky"};

constexpr std::array<const char*, 32> CatalogComputeNames{"WorldCatalog_prepare", "WorldSkyCache", "WorldSkyWide", "WorldSkyProject", "PlanetTransmittance", "PlanetLighting", "PlanetSkyView", "PlanetPhoton", "WorldSkyIndependent", "PlanetReflectionProject", "PlanetResponse", "PlanetRayMeasure", "PlanetResidualProject", "PlanetResponseSky", "PlanetGroundBounds", "PlanetSkySlope", "PlanetIncident32", "PlanetIncident64", "PlanetIncident128", "PlanetOceanResponseSky", "PlanetOceanPrepare", "PlanetOceanCollect", "PlanetOceanIntegrate", "PlanetOceanResolve", "PlanetCloudFlux", "PlanetPathGeometry", "PlanetGasResponse", "PlanetGasSources", "PlanetWeather", "PlanetCloudShadowPrepare", "PlanetCloudShadow", "PlanetCloudShape"};
constexpr unsigned IndependentSkyShader = 8u;
constexpr std::size_t PlanetSkyBytes = World::PlanetViewSlotValues * sizeof(glm::vec4);
constexpr std::size_t PlanetLightCells = World::PlanetLightCells;
constexpr std::size_t PlanetLightMinimumStride = World::PlanetLightCellStride * PlanetLightCells;
constexpr std::size_t PlanetOpticalBytes = 256 * 128 * sizeof(float);
const bool BatchedWorldSky = []
{
    const char* Override = std::getenv("NPGS_SKY_BATCHED");
    return !Override || std::atoi(Override) != 0;
}();

const unsigned SkyPatchWidth = []
{
    const char* Override = std::getenv("NPGS_SKY_PATCH_SIZE");
    return BatchedWorldSky && (!Override || std::atoi(Override) != 16) ? 8u : 16u;
}();

const bool DeferredPresentation = []
{
    const char* Override = std::getenv("NPGS_DEFER_PRESENT");
    return !Override || std::atoi(Override) != 0;
}();

constexpr std::array<std::uint32_t, 3> WorldStateBindings{12, 13, 18};
constexpr std::size_t CatalogWorkStride = 48;

#ifdef NPGS_SINGLE_FILE_DEMO
constexpr const char* PrepassShaderFile = "BlackHole_hamilton_prepass.frag.spv";
constexpr const char* CompositeShaderFile = "BlackHole_hamilton_composite.frag.spv";
#else
const char* PrepassShaderFile = UsesGridPhaseCache
    ? "BlackHole_separated_prepass.frag.spv" : "BlackHole_hamilton_prepass.frag.spv";
const char* CompositeShaderFile = UsesGridPhaseCache
    ? "BlackHole_separated_composite.frag.spv" : "BlackHole_hamilton_composite.frag.spv";
#endif
}


FBlackHoleRenderer::FBlackHoleRenderer(FContext* Context, vk::Extent2D& Size, FUIRenderer& UIRenderer,
                                       std::vector<std::string>& DiskTextures)
    : _VulkanContext(Context), _WindowSize(Size), _UIRenderer(UIRenderer), _DiskTextures(DiskTextures)
{
}

FBlackHoleRenderer::~FBlackHoleRenderer()
{
    _VulkanContext->WaitIdle();
    SingleFineBuffer.reset();
    SingleCoarseBuffer.reset();
    if (_WorldTimingPool)
    {
        for (std::uint32_t Frame = 0; Frame < _WorldTimingFrames.size(); ++Frame)
        {
            ReadWorldFrameTiming(Frame);
        }
        _VulkanContext->GetDevice().destroyQueryPool(_WorldTimingPool);
    }
    for (const char* Name : {"CreateFramebuffers", "CreatePostDescriptor", "GetPipelines", "InitHistoryFrame"})
        _VulkanContext->RemoveCreateSwapchainCallback(Name);
    _VulkanContext->RemoveDestroySwapchainCallback("DestroyFramebuffers");
}

void FBlackHoleRenderer::Initialize()
{
    if (const char* Value = std::getenv("NPGS_EXPOSURE_EV"))
    {
        _DisplaySettings.ExposureEV = std::clamp(std::stof(Value), -64.0f, 64.0f);
        _CameraSettings.MeteringMode = 0;
    }
    if (const char* Value = std::getenv("NPGS_BLOOM_STRENGTH"))
        _DisplaySettings.BloomStrength = std::clamp(std::stof(Value), 0.0f, 0.5f);
    if (const char* Value = std::getenv("NPGS_TONE_MAPPING"))
        _DisplaySettings.ToneMapping = std::clamp(std::atoi(Value), 0, 3);
    if (const char* Value = std::getenv("NPGS_HDR_BEFORE_LENS"))
        _CameraSettings.HdrBeforeLens = std::atoi(Value) != 0;


    // 它们的大小应该是我们模糊链中最大的尺寸，即 1/2 分辨率

    if (const char* Value = std::getenv("NPGS_DIFFRACTION_STRENGTH"))
        _OpticsSettings.Diffraction = std::clamp(std::stof(Value), 0.0f, 0.25f);
    if (const char* Value = std::getenv("NPGS_GHOST_STRENGTH"))
        _OpticsSettings.Ghosts = std::clamp(std::stof(Value), 0.0f, 0.25f);
    if (const char* Value = std::getenv("NPGS_LENS_OPTICS"))
        _OpticsSettings.Enabled = std::string_view(Value) != "0";
    const auto* Cache=Grt::FPipelineManager::GetInstance()->GetCache();
    _Optics = std::make_unique<FLensOptics>(_VulkanContext->GetDevice(), _VulkanContext->GetVmaAllocator(),
        "Assets/Shaders", Cache ? **Cache : vk::PipelineCache{});
    if (!_VulkanContext->GetPhysicalDevice().getFeatures().dualSrcBlend)
        throw std::runtime_error("RGB transmission requires Vulkan dualSrcBlend");
    InitializeAttachments();

    LoadAssets();

    // Create graphics pipeline

    vk::SamplerCreateInfo SamplerCreateInfo = Art::FTextureBase::CreateDefaultSamplerCreateInfo();

    Sampler = std::make_unique<Grt::FVulkanSampler>(SamplerCreateInfo);

    SamplerCreateInfo.setMagFilter(vk::Filter::eLinear)
        .setMinFilter(vk::Filter::eLinear)
        .setMipmapMode(vk::SamplerMipmapMode::eNearest);

    FramebufferSampler = std::make_unique<Grt::FVulkanSampler>(SamplerCreateInfo);
    SamplerCreateInfo.setMagFilter(vk::Filter::eNearest).setMinFilter(vk::Filter::eNearest);
    PointSampler = std::make_unique<Grt::FVulkanSampler>(SamplerCreateInfo);

    SamplerCreateInfo.setMagFilter(vk::Filter::eLinear).setMinFilter(vk::Filter::eLinear)
        .setAddressModeU(vk::SamplerAddressMode::eRepeat).setAddressModeV(vk::SamplerAddressMode::eRepeat)
        .setAddressModeW(vk::SamplerAddressMode::eRepeat).setAnisotropyEnable(false).setMaxLod(0.0f);
    NoiseSampler = std::make_unique<Grt::FVulkanSampler>(SamplerCreateInfo);
    const auto Noise = MakeBlackHoleNoise();
    NoiseTexture = std::make_unique<Art::FTexture3D>(reinterpret_cast<const std::byte*>(Noise.data()),
        vk::Extent3D(BlackHoleNoiseSize, BlackHoleNoiseSize, BlackHoleNoiseSize), vk::Format::eR16G16Unorm);

    CreatePostDescriptors();
    _VulkanContext->RegisterAutoRemovedCallbacks(Grt::FVulkanContext::ECallbackType::kCreateSwapchain,
                                                 "CreatePostDescriptor", [this]() { CreatePostDescriptors(); });

    // 绑定 UBO
#ifdef NPGS_SINGLE_FILE_DEMO
    std::vector<std::string> BindShaders{"BlackHoleComposite", "SeparatedComposite"};
#else
    std::vector<std::string> BindShaders{"BlackHoleComposite"};
#endif
    ShaderResourceManager->BindShadersToBuffers("GameArgs", BindShaders);
    for (std::size_t Pass = 0; Pass < WorldTransportShaders.size(); ++Pass)
    {
        auto* Shader = WorldTransportShaders[Pass];
        if (Shader->HasDescriptorBinding(0, 0))
            ShaderResourceManager->BindShaderToBuffers("GameArgs", WorldTransportNames[Pass]);
        if (Shader->HasDescriptorBinding(0, 1))
            ShaderResourceManager->BindShaderToBuffers("BlackHoleArgs", WorldTransportNames[Pass]);
        if (Shader->HasDescriptorBinding(0, 2)) ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", WorldTransportNames[Pass]);
    }
#ifdef NPGS_SINGLE_FILE_DEMO
    for (auto* Name : {"BlackHolePrepass", "SeparatedPrepass"})
        ShaderResourceManager->BindShaderToBuffers("GameArgsPrepass", Name);
    for (auto* Name : {"BlackHolePrepass", "BlackHoleComposite"})
        ShaderResourceManager->BindShaderToBuffers("ViewerArgs", Name);
    for (auto* Name : {"SeparatedPrepass", "SeparatedComposite"})
        ShaderResourceManager->BindShaderToBuffers("BlackHoleArgs", Name);
#else
    ShaderResourceManager->BindShaderToBuffers("GameArgsPrepass", "BlackHolePrepass");
    // 注意：只给 Prepass 绑定 _Settings.BlackHoleArgs 也可以，但 Composite 可能需要一些参数（如 BlendWeight），所以都绑定
    ShaderResourceManager->BindShaderToBuffers("BlackHoleArgs", "BlackHolePrepass");
    ShaderResourceManager->BindShaderToBuffers("BlackHoleArgs", "BlackHoleComposite");
#endif
    ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", "WorldFlat");
    ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", "WorldSurface");
    ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", "WorldFarCache");
    ShaderResourceManager->BindShaderToBuffers("BlackHoleArgs", "WorldFarCache");
    for (unsigned I = 0; I < CatalogComputeNames.size(); ++I)
        if (CatalogComputeShaders[I]->HasDescriptorBinding(0, 2))
            ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", CatalogComputeNames[I]);
    ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", "WorldCatalog");
    for (const char* Name : {"WorldStar", "WorldStarDepth", "WorldStarGateDepth"})
        ShaderResourceManager->BindShaderToBuffers("WorldSceneArgs", Name);
    _MotionUploadedVersions.resize(Config::Graphics::kMaxFrameInFlight);
    _ObservationUploadedVersions.resize(Config::Graphics::kMaxFrameInFlight);
    _ObservationUploadedBlocks.resize(Config::Graphics::kMaxFrameInFlight);
    _SkyUploaded.resize(Config::Graphics::kMaxFrameInFlight);
    _CatalogInitialized.resize(Config::Graphics::kMaxFrameInFlight, false);
    WorldFarBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(196 * sizeof(glm::vec4),
        vk::BufferUsageFlagBits::eStorageBuffer);
    std::vector<vk::DescriptorBufferInfo> FarInfo{
        vk::DescriptorBufferInfo(*WorldFarBuffer->GetBuffer(), 0, 196 * sizeof(glm::vec4))};
    for (auto* Shader : WorldTransportShaders)
        if (Shader->HasDescriptorBinding(1, 15))
            Shader->WriteSharedDescriptors(1, 15, vk::DescriptorType::eStorageBuffer, FarInfo);
    for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader, StarRasterShader, StarDepthShader, StarGateDepthShader})
        if (Shader->HasDescriptorBinding(1, 15))
            Shader->WriteSharedDescriptors(1, 15, vk::DescriptorType::eStorageBuffer, FarInfo);
    for (auto* Shader : CatalogComputeShaders)
        if (Shader->HasDescriptorBinding(1, 15))
            Shader->WriteSharedDescriptors(1, 15, vk::DescriptorType::eStorageBuffer, FarInfo);
    for (std::uint32_t Frame = 0; Frame < Config::Graphics::kMaxFrameInFlight; ++Frame)
    {
        auto Buffer = std::make_unique<Grt::FDeviceLocalBuffer>(sizeof(World::FWorldSurfacesGpu),
                                                              vk::BufferUsageFlagBits::eUniformBuffer);
        Buffer->EnablePersistentMapping();
        Buffer->CopyData(0, 0, sizeof(_FrameWorldSurfaces), &_FrameWorldSurfaces);
        std::vector<vk::DescriptorBufferInfo> Infos{
            vk::DescriptorBufferInfo(*Buffer->GetBuffer(), 0, sizeof(_FrameWorldSurfaces))};
        for (auto* Shader : WorldTransportShaders)
        {
            if (Shader->HasDescriptorBinding(0, 3))
                Shader->WriteDynamicDescriptors(0, 3, Frame, vk::DescriptorType::eUniformBuffer, Infos);
        }
        if (CatalogRasterShader->HasDescriptorBinding(0, 3))
            CatalogRasterShader->WriteDynamicDescriptors(0, 3, Frame, vk::DescriptorType::eUniformBuffer, Infos);
        WorldSurfaceShader->WriteDynamicDescriptors(0, 3, Frame, vk::DescriptorType::eUniformBuffer, Infos);
        WorldFarShader->WriteDynamicDescriptors(0, 3, Frame, vk::DescriptorType::eUniformBuffer, Infos);
        WorldSurfaceBuffers.push_back(std::move(Buffer));
        auto Nodes = MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer);
        auto Conic = MakeCatalogBuffer(16, vk::BufferUsageFlagBits::eStorageBuffer);
        Conic->EnablePersistentMapping();
        glm::vec4 EmptyConic(0.0f);
        Conic->CopyData(0, 0, 16, &EmptyConic);
        auto Joints = MakeCatalogBuffer(sizeof(World::FCatalogJointMotionGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Joints->EnablePersistentMapping();
        World::FCatalogJointMotionGpu EmptyJoint;
        Joints->CopyData(0, 0, sizeof(EmptyJoint), &EmptyJoint);
        auto Motions = MakeCatalogBuffer(sizeof(World::FCatalogMotionGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Motions->EnablePersistentMapping();
        World::FCatalogMotionGpu EmptyMotion;
        Motions->CopyData(0, 0, sizeof(EmptyMotion), &EmptyMotion);
        auto Stars = MakeCatalogBuffer(sizeof(World::FCatalogStarGpu),
            vk::BufferUsageFlagBits::eStorageBuffer, false);
        Nodes->EnablePersistentMapping();
        glm::uvec4 Header(0);
        Nodes->CopyData(0, 0, sizeof(Header), &Header);
        auto Pages = MakeCatalogBuffer(64,
            vk::BufferUsageFlagBits::eStorageBuffer);
        auto Residents = MakeCatalogBuffer(sizeof(World::FCatalogResidentGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        auto Work = MakeCatalogBuffer(64 + CatalogWorkStride,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer
                | vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc, false);
        auto SkyNodes = MakeCatalogBuffer(64 + sizeof(World::FCatalogSkyNodeGpu),
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferDst);
        auto SkySources = MakeCatalogBuffer(32 + NPGS_SKY_GRID_WORDS * 4
            + sizeof(World::FCatalogResidentGpu),
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferDst);
        SkyNodes->EnablePersistentMapping();
        SkySources->EnablePersistentMapping();
        auto SkyLight = MakeCatalogBuffer(64,
            vk::BufferUsageFlagBits::eStorageBuffer, false);
        std::array<glm::vec4, 4> EmptySky{};
        SkyNodes->CopyData(0, 0, sizeof(EmptySky), EmptySky.data());
        Pages->EnablePersistentMapping();
        Residents->EnablePersistentMapping();
        auto Materials = MakeCatalogBuffer(16, vk::BufferUsageFlagBits::eStorageBuffer);
        Materials->EnablePersistentMapping();
        Materials->CopyData(0, 0, sizeof(Header), &Header);
        auto Surface = MakeCatalogBuffer(sizeof(World::StarBlackbodyTable()) + sizeof(World::FStarSurfaceGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Surface->EnablePersistentMapping();
        Surface->CopyData(0, 0, sizeof(World::StarBlackbodyTable()), World::StarBlackbodyTable().data());
        auto Planet = MakeCatalogBuffer(16 + sizeof(World::FPlanetGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Planet->EnablePersistentMapping();
        Planet->CopyData(0, 0, sizeof(Header), &Header);
        auto PlanetOptical = std::make_unique<Grt::FDeviceLocalBuffer>(PlanetOpticalBytes,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc);
        auto PlanetFrame = MakeCatalogBuffer(sizeof(World::FPlanetFrameGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        PlanetFrame->EnablePersistentMapping();
        World::FPlanetFrameGpu EmptyPlanetFrame{};
        PlanetFrame->CopyData(0, 0, sizeof(EmptyPlanetFrame), &EmptyPlanetFrame);
        auto PlanetPhoton = MakeCatalogBuffer(64, vk::BufferUsageFlagBits::eStorageBuffer, false);
        auto PlanetLight = MakeCatalogBuffer(sizeof(glm::vec4), vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc, false);
        auto PlanetSky = MakeCatalogBuffer(sizeof(glm::vec4), vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc, false);
        auto PlanetUpdate = MakeCatalogBuffer(32, vk::BufferUsageFlagBits::eStorageBuffer);
        PlanetUpdate->EnablePersistentMapping();
        auto PlanetAngular = MakeCatalogBuffer(192, vk::BufferUsageFlagBits::eStorageBuffer);
        auto Photometry = MakeCatalogBuffer(sizeof(World::FCatalogSystemPhotometryGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Photometry->EnablePersistentMapping();
        World::FCatalogSystemPhotometryGpu EmptyPhotometry{};
        Photometry->CopyData(0, 0, sizeof(EmptyPhotometry), &EmptyPhotometry);
        auto Observations = MakeCatalogBuffer(sizeof(World::FCatalogObservationGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Observations->EnablePersistentMapping();
        World::FCatalogObservationGpu EmptyObservation{};
        Observations->CopyData(0, 0, sizeof(EmptyObservation), &EmptyObservation);
        auto BindCatalog = [&](Art::FShader* Shader) {
            if (Shader->HasDescriptorBinding(0, 34))
                Shader->WriteDynamicDescriptors(0, 34, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Observations->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 33))
                Shader->WriteDynamicDescriptors(0, 33, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Photometry->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 31))
                Shader->WriteDynamicDescriptors(0, 31, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Joints->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 30))
                Shader->WriteDynamicDescriptors(0, 30, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetAngular->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 28))
                Shader->WriteDynamicDescriptors(0, 28, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetUpdate->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 27))
                Shader->WriteDynamicDescriptors(0, 27, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetSky->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 25))
                Shader->WriteDynamicDescriptors(0, 25, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetPhoton->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 26))
                Shader->WriteDynamicDescriptors(0, 26, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetLight->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 24))
                Shader->WriteDynamicDescriptors(0, 24, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetFrame->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 23))
                Shader->WriteDynamicDescriptors(0, 23, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetOptical->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 22))
                Shader->WriteDynamicDescriptors(0, 22, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Planet->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 18))
                Shader->WriteDynamicDescriptors(0, 18, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Conic->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 17))
                Shader->WriteDynamicDescriptors(0, 17, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Motions->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 16))
                Shader->WriteDynamicDescriptors(0, 16, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Surface->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 15))
                Shader->WriteDynamicDescriptors(0, 15, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Materials->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 4))
                Shader->WriteDynamicDescriptors(0, 4, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Nodes->GetBuffer(), 0, VK_WHOLE_SIZE}});
            if (Shader->HasDescriptorBinding(0, 5))
                Shader->WriteDynamicDescriptors(0, 5, Frame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Stars->GetBuffer(), 0, VK_WHOLE_SIZE}});
            std::array<Grt::FDeviceLocalBuffer*, 3> Extra{Pages.get(), Residents.get(), Work.get()};
            for (unsigned I = 0; I < Extra.size(); ++I)
                if (Shader->HasDescriptorBinding(0, 6 + I))
                    Shader->WriteDynamicDescriptors(0, 6 + I, Frame, vk::DescriptorType::eStorageBuffer,
                        std::vector<vk::DescriptorBufferInfo>{{*Extra[I]->GetBuffer(), 0, VK_WHOLE_SIZE}});
            std::array<Grt::FDeviceLocalBuffer*, 3> Sky{SkyNodes.get(), SkySources.get(), SkyLight.get()};
            for (unsigned I = 0; I < Sky.size(); ++I)
                if (Shader->HasDescriptorBinding(0, 10 + I))
                    Shader->WriteDynamicDescriptors(0, 10 + I, Frame, vk::DescriptorType::eStorageBuffer,
                        std::vector<vk::DescriptorBufferInfo>{{*Sky[I]->GetBuffer(), 0, VK_WHOLE_SIZE}});
        };
        for (auto* Shader : CatalogComputeShaders) BindCatalog(Shader);
        for (auto* Shader : WorldTransportShaders) BindCatalog(Shader);
        for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader, StarRasterShader, StarDepthShader, StarGateDepthShader}) BindCatalog(Shader);
        auto& Bytes = _CatalogBufferBytes[Frame];
        Bytes[5] = sizeof(World::FCatalogStarGpu);
        Bytes[6] = 64;
        Bytes[7] = sizeof(World::FCatalogResidentGpu);
        Bytes[8] = 64 + CatalogWorkStride;
        Bytes[10] = 64 + sizeof(World::FCatalogSkyNodeGpu);
        Bytes[11] = 32 + NPGS_SKY_GRID_WORDS * 4ull + sizeof(World::FCatalogResidentGpu);
        Bytes[12] = 64;
        Bytes[17] = sizeof(World::FCatalogMotionGpu);
        Bytes[18] = 16;
        Bytes[31] = sizeof(World::FCatalogJointMotionGpu);
        Bytes[33] = sizeof(World::FCatalogSystemPhotometryGpu);
        Bytes[34] = sizeof(World::FCatalogObservationGpu);
        _CatalogGpuCapacity[Frame] = 1;
        StarSurfaceBuffers[Frame] = std::move(Surface);
        PlanetBuffers[Frame] = std::move(Planet);
        PlanetOpticalBuffers[Frame] = std::move(PlanetOptical);
        PlanetFrameBuffers[Frame] = std::move(PlanetFrame);
        _PlanetFarStamps[Frame].Valid = false;
        _PlanetFrameBytes[Frame] = sizeof(World::FPlanetFrameGpu);
        PlanetPhotonBuffers[Frame] = std::move(PlanetPhoton);
        PlanetLightBuffers[Frame] = std::move(PlanetLight);
        _PlanetPhotonBytes[Frame] = 64;
        PlanetUpdateBuffers[Frame] = std::move(PlanetUpdate);
        PlanetAngularBuffers[Frame] = std::move(PlanetAngular);
        _PlanetAngularBytes[Frame] = 192;
        _PlanetUpdateBytes[Frame] = 32;
        _PlanetLightBytes[Frame] = sizeof(glm::vec4);
        PlanetSkyBuffers[Frame] = std::move(PlanetSky);
        _PlanetSkyBytes[Frame] = sizeof(glm::vec4);
        CatalogMaterialBuffers.push_back(std::move(Materials));
        CatalogNodeBuffers.push_back(std::move(Nodes));
        CatalogMotionBuffers.push_back(std::move(Motions));
        CatalogObservationBuffers.push_back(std::move(Observations));
        ConicWorldlineBuffers.push_back(std::move(Conic));
        JointMotionBuffers.push_back(std::move(Joints));
        SystemPhotometryBuffers.push_back(std::move(Photometry));
        CatalogStarBuffers.push_back(std::move(Stars));
        CatalogPageBuffers.push_back(std::move(Pages));
        CatalogResidentBuffers.push_back(std::move(Residents));
        CatalogWorkBuffers.push_back(std::move(Work));
        SkyNodeBuffers.push_back(std::move(SkyNodes));
        SkySourceBuffers.push_back(std::move(SkySources));
        SkyLightBuffers.push_back(std::move(SkyLight));
        PlanetReflectionBuffers.push_back(MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer | vk::BufferUsageFlagBits::eTransferDst, false));
        BindCatalogBuffer(Frame, 35, *PlanetReflectionBuffers.back());
        PlanetGroundBoundBuffers.push_back(MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer, false));
        BindCatalogBuffer(Frame,45,*PlanetGroundBoundBuffers.back());
        PlanetSkySlopeBuffers.push_back(MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer, false));
        BindCatalogBuffer(Frame,46,*PlanetSkySlopeBuffers.back());
        PlanetSkyChangeBuffers.push_back(MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc, false));
        BindCatalogBuffer(Frame,47,*PlanetSkyChangeBuffers.back());
        PlanetSkyLinearBuffers.push_back(MakeCatalogBuffer(16,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc, false));
        BindCatalogBuffer(Frame,48,*PlanetSkyLinearBuffers.back());
        PlanetAngularOrderBuffers.push_back(std::make_unique<Grt::FDeviceLocalBuffer>(96u*World::PlanetAngularBlockCandidates*sizeof(glm::vec4),
            vk::BufferUsageFlagBits::eStorageBuffer));
        BindCatalogBuffer(Frame,49,*PlanetAngularOrderBuffers.back());
        PlanetIncidentColumnBuffers.push_back(std::make_unique<Grt::FDeviceLocalBuffer>(9u*512u*sizeof(glm::vec4),
            vk::BufferUsageFlagBits::eStorageBuffer));
        BindCatalogBuffer(Frame,50,*PlanetIncidentColumnBuffers.back());
        PlanetOceanWorkBuffers.push_back(MakeCatalogBuffer(64,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer, false));
        BindCatalogBuffer(Frame,51,*PlanetOceanWorkBuffers.back());
        Bytes[51]=64;
        auto Mapping=MakeCatalogBuffer(16,vk::BufferUsageFlagBits::eStorageBuffer);
        Mapping->EnablePersistentMapping();
        glm::uvec4 Missing(0xffffffffu,PlanetPath::PlanetPathSlots,0xffffffffu,PlanetPath::PlanetPathSlots);
        Mapping->CopyData(0,0,sizeof(Missing),&Missing);
        BindCatalogBuffer(Frame,59,*Mapping);
        PlanetResponseMappingBuffers.push_back(std::move(Mapping));
        Bytes[59]=16;
        for (auto [Binding, Buffers] : {std::pair{52u, &PlanetCloudBuffers}, std::pair{53u, &PlanetDropletBuffers},
            std::pair{54u, &PlanetEmissionBuffers}})
        {
            auto Buffer = MakeCatalogBuffer(16, vk::BufferUsageFlagBits::eStorageBuffer);
            Buffer->EnablePersistentMapping();
            Buffer->CopyData(0, 0, sizeof(Header), &Header);
            BindCatalogBuffer(Frame, Binding, *Buffer);
            Buffers->push_back(std::move(Buffer));
            Bytes[Binding] = 16;
        }
        Bytes[35] = 16;
    }

    Textures.RKKVID =
        _UIRenderer.AddTexture(**FramebufferSampler, *RKKV->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);
    Textures.stage0ID =
        _UIRenderer.AddTexture(**FramebufferSampler, *stage0->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);
    Textures.stage1ID =
        _UIRenderer.AddTexture(**FramebufferSampler, *stage1->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);
    Textures.stage2ID =
        _UIRenderer.AddTexture(**FramebufferSampler, *stage2->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);
    Textures.stage3ID =
        _UIRenderer.AddTexture(**FramebufferSampler, *stage3->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);
    Textures.stage4ID =
        _UIRenderer.AddTexture(**FramebufferSampler, *stage4->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal);

#include "Vertices.inc"
    QuadOnlyVertexBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(QuadOnlyVertices.size() * sizeof(FQuadOnlyVertex),
                                                                     vk::BufferUsageFlagBits::eVertexBuffer);
    QuadOnlyVertexBuffer->CopyData(QuadOnlyVertices);

    // [创建] Pipelines

    ResizeMotionRequests(4096);
    CreatePipelines();

    GetPipelines();
    _VulkanContext->RegisterAutoRemovedCallbacks(Grt::FVulkanContext::ECallbackType::kCreateSwapchain, "GetPipelines",
                                                 [this]() { GetPipelines(); });

#ifndef NPGS_SINGLE_FILE_DEMO
    PrepassPipelineLayout = PipelineManager->GetPipelineLayout("BlackHolePrepassPipeline");
    CompositePipelineLayout = PipelineManager->GetPipelineLayout("BlackHoleCompositePipeline");
#endif
    WorldFlatPipelineLayout = PipelineManager->GetPipelineLayout("WorldFlatPipeline");
    WorldSurfacePipelineLayout = PipelineManager->GetPipelineLayout("WorldSurfacePipeline");
    BlendPipelineLayout = PipelineManager->GetPipelineLayout("BlendPipeline");

    // Fences & Command Buffers

    for (std::size_t i = 0; i != Config::Graphics::kMaxFrameInFlight; ++i)
    {
        InFlightFences.emplace_back(vk::FenceCreateFlagBits::eSignaled);
        Semaphores_ImageAvailable.emplace_back(vk::SemaphoreCreateFlags());
    }
    UpdatePresentSemaphores();

    GraphicsCommandBuffers.resize(Config::Graphics::kMaxFrameInFlight);
    _VulkanContext->GetGraphicsCommandPool().AllocateBuffers(vk::CommandBufferLevel::ePrimary, GraphicsCommandBuffers);

    if (std::getenv("NPGS_WORLD_PROFILE"))
    {
        _WorldTimingPool = _VulkanContext->GetDevice().createQueryPool(
            vk::QueryPoolCreateInfo({}, vk::QueryType::eTimestamp, WorldTimingStride * Config::Graphics::kMaxFrameInFlight));
        _WorldTimingFrames.resize(Config::Graphics::kMaxFrameInFlight, 0);
        _WorldTimestampPeriod = _VulkanContext->GetPhysicalDevice().getProperties().limits.timestampPeriod;
    }

    // Init History Frame (保持不变)

    InitHistoryFrame();
    _VulkanContext->RegisterAutoRemovedCallbacks(Grt::FVulkanContext::ECallbackType::kCreateSwapchain,
                                                 "InitHistoryFrame", [this]() { InitHistoryFrame(); });
}

void FBlackHoleRenderer::CreateFramebuffers()
{
    _WindowSize = _VulkanContext->GetSwapchainCreateInfo().imageExtent;
    if (HistoryAttachment && _TargetSize == _WindowSize)
        return;
    _VulkanContext->WaitIdle();

    vk::Extent2D HalfWindowSize = {_WindowSize.width / 2, _WindowSize.height / 2};
    if (HalfWindowSize.width == 0)
        HalfWindowSize.width = 1;
    if (HalfWindowSize.height == 0)
        HalfWindowSize.height = 1;

    // 1. History (保持全分辨率)
    WorldDepthAttachment = std::make_unique<Grt::FDepthStencilAttachment>(vk::Format::eD32SfloatS8Uint, _WindowSize);
    HistoryAttachment = std::make_unique<Grt::FColorAttachment>(
        vk::Format::eR32G32B32A32Sfloat, _WindowSize, 1, vk::SampleCountFlagBits::e1,
        vk::ImageUsageFlagBits::eSampled | vk::ImageUsageFlagBits::eTransferSrc | vk::ImageUsageFlagBits::eTransferDst);

    // 2. Prepass Attachments (修改为 HalfWindowSize)
    // Distortion: 即使是半分辨率，RG32F 也能保证向量精度
    DistortionAttachment = std::make_unique<Grt::FColorAttachment>(
        vk::Format::eR32G32B32A32Sfloat, HalfWindowSize, 1, vk::SampleCountFlagBits::e1, // <--- 使用 HalfWindowSize
        vk::ImageUsageFlagBits::eColorAttachment | vk::ImageUsageFlagBits::eSampled);

    // Volumetric: 半分辨率
    VolumetricAttachment = std::make_unique<Grt::FColorAttachment>(
        vk::Format::eR32G32B32A32Sfloat, HalfWindowSize, 1, vk::SampleCountFlagBits::e1, // <--- 使用 HalfWindowSize
        vk::ImageUsageFlagBits::eColorAttachment | vk::ImageUsageFlagBits::eSampled);

    if (UsesGridPhaseCache)
    {
        // std430: Count + 8 * (四个 float 相位/线宽及一个 uint 标识)，每光线164字节。
        constexpr vk::DeviceSize PhaseRayBytes = 164;
        vk::DeviceSize PhaseRayCount = vk::DeviceSize(HalfWindowSize.width) * HalfWindowSize.height;
        PhaseRayCount = std::min(PhaseRayCount,
            vk::DeviceSize(_VulkanContext->GetPhysicalDeviceProperties().limits.maxStorageBufferRange) / PhaseRayBytes);
        GridPhaseBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(PhaseRayCount * PhaseRayBytes,
            vk::BufferUsageFlagBits::eStorageBuffer);
    }

    // 3. Composite Output (保持全分辨率)
    BlackHoleAttachment = std::make_unique<Grt::FColorAttachment>(
        vk::Format::eR32G32B32A32Sfloat, _WindowSize, 1, vk::SampleCountFlagBits::e1,
        vk::ImageUsageFlagBits::eSampled | vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eTransferSrc |
            vk::ImageUsageFlagBits::eTransferDst | vk::ImageUsageFlagBits::eColorAttachment);

    SceneColorAttachment = std::make_unique<Grt::FColorAttachment>(
        vk::Format::eR8G8B8A8Unorm, _WindowSize, 1, vk::SampleCountFlagBits::e1,
        vk::ImageUsageFlagBits::eColorAttachment | vk::ImageUsageFlagBits::eSampled |
            vk::ImageUsageFlagBits::eTransferSrc | vk::ImageUsageFlagBits::eTransferDst);
    _SceneColorLayout = vk::ImageLayout::eUndefined;

    vk::Extent2D halfSize = {_WindowSize.width / 2, _WindowSize.height / 2};
    if (halfSize.width == 0)
        halfSize.width = 1;
    if (halfSize.height == 0)
        halfSize.height = 1;

    vk::ImageUsageFlags blurUsageFlags =
        vk::ImageUsageFlagBits::eSampled | vk::ImageUsageFlagBits::eTransferSrc | vk::ImageUsageFlagBits::eTransferDst;

    UIBlurPingAttachment = std::make_unique<Grt::FColorAttachment>(vk::Format::eR8G8B8A8Unorm, halfSize, 1,
                                                                   vk::SampleCountFlagBits::e1, blurUsageFlags);
    UIBlurPongAttachment = std::make_unique<Grt::FColorAttachment>(vk::Format::eR8G8B8A8Unorm, halfSize, 1,
                                                                   vk::SampleCountFlagBits::e1, blurUsageFlags);
    UIBlurAttachment = std::make_unique<Grt::FColorAttachment>(vk::Format::eR8G8B8A8Unorm, halfSize, 1,
                                                               vk::SampleCountFlagBits::e1, blurUsageFlags);

    HistoryAttachmentInfo.setImageView(*HistoryAttachment->GetImageView());
    DistortionAttachmentInfo.setImageView(*DistortionAttachment->GetImageView()); // New
    VolumetricAttachmentInfo.setImageView(*VolumetricAttachment->GetImageView()); // New
    BlackHoleAttachmentInfo.setImageView(*BlackHoleAttachment->GetImageView());
    SceneColorAttachmentInfo.setImageView(*SceneColorAttachment->GetImageView());
    // 分条复用状态缓冲，4K 等窗口也不超过单个 storage descriptor 的范围。
    vk::DeviceSize PixelCount = vk::DeviceSize(_WindowSize.width) * _WindowSize.height;
    vk::DeviceSize MaxRange = _VulkanContext->GetPhysicalDeviceProperties().limits.maxStorageBufferRange;
    WorldRayCapacity = std::uint32_t(std::min(PixelCount, MaxRange / 128));
    if (const char* TestRows = std::getenv("NPGS_WORLD_TILE_ROWS"))
    {
        WorldRayCapacity = std::uint32_t(std::min(vk::DeviceSize(WorldRayCapacity),
            vk::DeviceSize(_WindowSize.width) * std::max(4, std::atoi(TestRows))));
    }
    constexpr std::array<vk::DeviceSize, 3> StateStrides{128, 16, 48};
    vk::DeviceSize LocalBlocks = vk::DeviceSize((_WindowSize.width + 7) / 8) * ((_WindowSize.height + 7) / 8);
    WorldLocalQueueBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(96 + LocalBlocks * 20,
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer
            | vk::BufferUsageFlagBits::eTransferDst);
    SkyWorkBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(32 + WorldRayCapacity * 48ull,
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer
            | vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc);
    SkyProjectionBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(32 + (BatchedWorldSky ? 0 : WorldRayCapacity * 32ull),
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eIndirectBuffer
            | vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc);
    for (std::size_t Index = 0; Index < WorldRayBuffers.size(); ++Index)
    {
        vk::BufferUsageFlags Usage=vk::BufferUsageFlagBits::eStorageBuffer;
        WorldRayBuffers[Index] = std::make_unique<Grt::FDeviceLocalBuffer>(
            WorldRayCapacity * StateStrides[Index], Usage);
    }
    vk::DeviceSize CoarsePixels = vk::DeviceSize((_WindowSize.width + 1) / 2) * ((_WindowSize.height + 1) / 2);
    vk::DeviceSize ParentPixels = vk::DeviceSize((_WindowSize.width + 3) / 4) * ((_WindowSize.height + 3) / 4);
    vk::DeviceSize EighthPixels = vk::DeviceSize((_WindowSize.width + 7) / 8) * ((_WindowSize.height + 7) / 8);
    vk::DeviceSize ExtraSamples = WorldRayCapacity == PixelCount ? EighthPixels : 0;
    WorldCoarseCapacity = std::uint32_t(std::min({CoarsePixels + ParentPixels + ExtraSamples, MaxRange / 144,
        vk::DeviceSize(WorldRayCapacity / 4) + _WindowSize.width + _WindowSize.height + 4 + ParentPixels + ExtraSamples}));
    WorldCoarseBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(
        WorldCoarseCapacity * 144ull, vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc);
    WorldCoarseCellBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(NPGS_WORLD_CRITICAL_FRAME_BYTES + (WorldCoarseCapacity + (ExtraSamples ? CoarsePixels + 1u : 0u)) * 4ull,
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferDst
            | vk::BufferUsageFlagBits::eTransferSrc);
    SingleFineBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(
        vk::DeviceSize(WorldRayCapacity) * SingleWorkBytes, vk::BufferUsageFlagBits::eStorageBuffer);
    SingleCoarseBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(
        std::min(vk::DeviceSize(WorldCoarseCapacity), CoarsePixels + ParentPixels) * SingleWorkBytes, vk::BufferUsageFlagBits::eStorageBuffer);
    _TargetSize = _WindowSize;
}

void FBlackHoleRenderer::DestroyFramebuffers()
{
    _VulkanContext->WaitIdle();
}

void FBlackHoleRenderer::CreatePostDescriptors()
{
    std::vector<Art::FShader*> SkyQueueShaders{
        WorldTransportShaders[SkyPass], CatalogComputeShaders[2], CatalogComputeShaders[3],CatalogComputeShaders[IndependentSkyShader]};
    for (auto* Shader : SkyQueueShaders)
        Shader->WriteSharedDescriptors(0, 13, vk::DescriptorType::eStorageBuffer,
            std::vector<vk::DescriptorBufferInfo>{{*SkyWorkBuffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
    if (CatalogRasterShader->HasDescriptorBinding(1, 12))
        CatalogRasterShader->WriteSharedDescriptors(1, 12, vk::DescriptorType::eStorageBuffer,
            std::vector<vk::DescriptorBufferInfo>{{*WorldRayBuffers[0]->GetBuffer(), 0, VK_WHOLE_SIZE}});
    for (auto* Shader : {CatalogComputeShaders[2], CatalogComputeShaders[3],CatalogComputeShaders[IndependentSkyShader]})
        for (std::uint32_t Index = 0; Index < WorldRayBuffers.size(); ++Index)
            if (Shader->HasDescriptorBinding(1, WorldStateBindings[Index]))
                Shader->WriteSharedDescriptors(1, WorldStateBindings[Index], vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*WorldRayBuffers[Index]->GetBuffer(), 0, VK_WHOLE_SIZE}});
    for (auto* Shader : {CatalogComputeShaders[3], WorldTransportShaders[SkyPointsPass]})
        if (Shader->HasDescriptorBinding(0, 14)) Shader->WriteSharedDescriptors(0, 14, vk::DescriptorType::eStorageBuffer,
            std::vector<vk::DescriptorBufferInfo>{{*SkyProjectionBuffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
    std::array<vk::DescriptorImageInfo, 6> SkyInfos{
        Background0->CreateDescriptorImageInfo(*Sampler), Antiground0->CreateDescriptorImageInfo(*Sampler),
        Background1->CreateDescriptorImageInfo(*Sampler), Antiground1->CreateDescriptorImageInfo(*Sampler),
        Background2->CreateDescriptorImageInfo(*Sampler), Antiground2->CreateDescriptorImageInfo(*Sampler)};
    for (auto* Shader : WorldTransportShaders)
    {
        for (unsigned Binding : {42u, 43u})
            if (Shader->HasDescriptorBinding(1, Binding))
                Shader->WriteSharedDescriptors(1, Binding, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*(Binding == 42 ? SingleFineBuffer : SingleCoarseBuffer)->GetBuffer(), 0, VK_WHOLE_SIZE}});
        if (Shader->HasDescriptorBinding(1, 19))
            Shader->WriteSharedDescriptors(1, 19, vk::DescriptorType::eStorageBuffer,
                std::vector<vk::DescriptorBufferInfo>{{*WorldLocalQueueBuffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
        for (std::uint32_t Index = 0; Index < SkyInfos.size(); ++Index)
        {
            if (Shader->HasDescriptorBinding(1, Index + 1))
                Shader->WriteSharedDescriptors(1, Index + 1, vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{SkyInfos[Index]});
        }
        if (Shader->HasDescriptorBinding(1, 44))
            Shader->WriteSharedDescriptors(1, 44, vk::DescriptorType::eStorageBuffer,
                std::vector<vk::DescriptorBufferInfo>{{*WorldCoarseCellBuffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
        if (Shader->HasDescriptorBinding(1, 14))
            Shader->WriteSharedDescriptors(1, 14, vk::DescriptorType::eStorageBuffer,
                std::vector<vk::DescriptorBufferInfo>{
                    vk::DescriptorBufferInfo(*WorldCoarseBuffer->GetBuffer(), 0, VK_WHOLE_SIZE)});
        if (Shader->HasDescriptorBinding(1, 1))
            Shader->WriteSharedDescriptors(1, 1, vk::DescriptorType::eCombinedImageSampler,
                std::vector<vk::DescriptorImageInfo>{Background0->CreateDescriptorImageInfo(*Sampler)});
        for (std::uint32_t Index = 0; Index < WorldRayBuffers.size(); ++Index)
        {
            if (Shader->HasDescriptorBinding(1, WorldStateBindings[Index]))
                Shader->WriteSharedDescriptors(1, WorldStateBindings[Index], vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{
                        vk::DescriptorBufferInfo(*WorldRayBuffers[Index]->GetBuffer(), 0, VK_WHOLE_SIZE)});
        }
    }
    for (std::uint32_t Index = 0; Index < SkyInfos.size(); ++Index)
    {
        if (WorldSurfaceShader->HasDescriptorBinding(1, Index + 1))
            WorldSurfaceShader->WriteSharedDescriptors(1, Index + 1, vk::DescriptorType::eCombinedImageSampler,
                std::vector<vk::DescriptorImageInfo>{SkyInfos[Index]});
        if (WorldFlatShader->HasDescriptorBinding(1, Index + 1))
            WorldFlatShader->WriteSharedDescriptors(1, Index + 1, vk::DescriptorType::eCombinedImageSampler,
                std::vector<vk::DescriptorImageInfo>{SkyInfos[Index]});
    }
    std::vector<vk::DescriptorImageInfo> NoiseInfos{NoiseTexture->CreateDescriptorImageInfo(*NoiseSampler)};
    for (auto* Shader : WorldTransportShaders)
    {
        if (Shader->HasDescriptorBinding(1, 11))
            Shader->WriteSharedDescriptors(1, 11, vk::DescriptorType::eCombinedImageSampler, NoiseInfos);
    }
    for (auto* Shader : CatalogComputeShaders)
        if (Shader->HasDescriptorBinding(1, 11))
            Shader->WriteSharedDescriptors(1, 11, vk::DescriptorType::eCombinedImageSampler, NoiseInfos);
    for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader, StarRasterShader})
        if (Shader->HasDescriptorBinding(1, 11))
            Shader->WriteSharedDescriptors(1, 11, vk::DescriptorType::eCombinedImageSampler, NoiseInfos);
#ifdef NPGS_SINGLE_FILE_DEMO
    BindDemoTextures();
    std::vector<vk::DescriptorImageInfo> ImageInfos;
#else
    if (PrepassShader->HasDescriptorBinding(1, 11))
        PrepassShader->WriteSharedDescriptors(1, 11, vk::DescriptorType::eCombinedImageSampler, NoiseInfos);
    if (CompositeShader->HasDescriptorBinding(1, 11))
        CompositeShader->WriteSharedDescriptors(1, 11, vk::DescriptorType::eCombinedImageSampler, NoiseInfos);
    if (UsesGridPhaseCache)
    {
        std::vector<vk::DescriptorBufferInfo> PhaseInfos{
            vk::DescriptorBufferInfo(*GridPhaseBuffer->GetBuffer(), 0, VK_WHOLE_SIZE)};
        PrepassShader->WriteSharedDescriptors(1, 10, vk::DescriptorType::eStorageBuffer, PhaseInfos);
        CompositeShader->WriteSharedDescriptors(1, 10, vk::DescriptorType::eStorageBuffer, PhaseInfos);
    }
    std::vector<vk::DescriptorImageInfo> ImageInfos;
    ImageInfos.clear();
    ImageInfos.push_back(Background0->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 1))
        PrepassShader->WriteSharedDescriptors(1, 1, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground0->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 2))
        PrepassShader->WriteSharedDescriptors(1, 2, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Background1->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 3))
        PrepassShader->WriteSharedDescriptors(1, 3, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground1->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 4))
        PrepassShader->WriteSharedDescriptors(1, 4, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Background2->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 5))
        PrepassShader->WriteSharedDescriptors(1, 5, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground2->CreateDescriptorImageInfo(*Sampler));
    if (PrepassShader->HasDescriptorBinding(1, 6))
        PrepassShader->WriteSharedDescriptors(1, 6, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(AssetManager->GetAsset<Art::FTexture2D>(_DiskTexture)->CreateDescriptorImageInfo(*Sampler));
    for (auto* Shader : WorldTransportShaders)
    {
        if (Shader->HasDescriptorBinding(1, 9))
            Shader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, ImageInfos);
    }
    if (PrepassShader->HasDescriptorBinding(1, 9))
        PrepassShader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, ImageInfos);
    // 2. Composite Descriptors (Set 1)

    // Binding 0: History Texture
    ImageInfos.clear();
    vk::DescriptorImageInfo HistoryFrameImageInfo(nullptr, *HistoryAttachment->GetImageView(),
                                                  vk::ImageLayout::eShaderReadOnlyOptimal);
    ImageInfos.push_back(HistoryFrameImageInfo);
    CompositeShader->WriteSharedDescriptors(1, 0, vk::DescriptorType::eSampledImage, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Background0->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 1, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground0->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 2, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Background1->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 3, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground1->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 4, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Background2->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 5, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(Antiground2->CreateDescriptorImageInfo(*Sampler));
    CompositeShader->WriteSharedDescriptors(1, 6, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    ImageInfos.push_back(AssetManager->GetAsset<Art::FTexture2D>(_DiskTexture)->CreateDescriptorImageInfo(*Sampler));
    if (CompositeShader->HasDescriptorBinding(1, 9))
        CompositeShader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    vk::DescriptorImageInfo DistortionImageInfo(**PointSampler, *DistortionAttachment->GetImageView(),
                                                vk::ImageLayout::eShaderReadOnlyOptimal);
    ImageInfos.push_back(DistortionImageInfo);
    CompositeShader->WriteSharedDescriptors(1, 7, vk::DescriptorType::eCombinedImageSampler, ImageInfos);

    ImageInfos.clear();
    vk::DescriptorImageInfo VolumetricImageInfo(**FramebufferSampler, *VolumetricAttachment->GetImageView(),
                                                vk::ImageLayout::eShaderReadOnlyOptimal);
    ImageInfos.push_back(VolumetricImageInfo);
    CompositeShader->WriteSharedDescriptors(1, 8, vk::DescriptorType::eCombinedImageSampler, ImageInfos);
#endif

    _Optics->Resize(_WindowSize, *BlackHoleAttachment->GetImageView());
    auto CameraViews = _Optics->GetCameraInputViews();
    for (std::uint32_t Index = 0; Index < CameraViews.size(); ++Index)
    {
        if (!BlendShader->HasDescriptorBinding(0, Index)) continue;
        ImageInfos = {vk::DescriptorImageInfo(_Optics->GetCameraSampler(), CameraViews[Index], vk::ImageLayout::eGeneral)};
        BlendShader->WriteSharedDescriptors(0, Index, vk::DescriptorType::eCombinedImageSampler, ImageInfos);
    }

    BlendShader->WriteSharedDescriptors(0, 17, vk::DescriptorType::eStorageBuffer,
        std::vector<vk::DescriptorBufferInfo>{vk::DescriptorBufferInfo(_Optics->GetMeterBuffer(), 0, 16)});
    BlendShader->WriteSharedDescriptors(0, 18, vk::DescriptorType::eCombinedImageSampler,
        std::vector<vk::DescriptorImageInfo>{vk::DescriptorImageInfo(_Optics->GetCameraSampler(),
            _Optics->GetCameraHistoryView(), vk::ImageLayout::eGeneral)});
    BlendShader->WriteSharedDescriptors(0, 19, vk::DescriptorType::eCombinedImageSampler,
        std::vector<vk::DescriptorImageInfo>{vk::DescriptorImageInfo(_Optics->GetCameraSampler(),
            *BlackHoleAttachment->GetImageView(), vk::ImageLayout::eShaderReadOnlyOptimal)});
    BlendShader->WriteSharedDescriptors(0, 20, vk::DescriptorType::eCombinedImageSampler,
        std::vector<vk::DescriptorImageInfo>{vk::DescriptorImageInfo(_Optics->GetCameraSampler(),
            _Optics->GetCameraOutputView(), vk::ImageLayout::eGeneral)});
    if (UIBlurAttachment)
    {
        // 1. 注册纹理
        if (_BlurTexture == 0)
            _BlurTexture = _UIRenderer.AddTexture(**FramebufferSampler, *UIBlurAttachment->GetImageView(),
                                                 vk::ImageLayout::eShaderReadOnlyOptimal);
        else
            _UIRenderer.UpdateTexture(_BlurTexture, **FramebufferSampler, *UIBlurAttachment->GetImageView(),
                                      vk::ImageLayout::eShaderReadOnlyOptimal);

        // 2. 更新 UIContext
        auto& ctx = Npgs::System::UI::UIContext::Get();
        ctx.m_scene_blur_texture = _BlurTexture;
        ctx.m_display_size = ImVec2((float)_WindowSize.width, (float)_WindowSize.height);
    }
}

#ifdef NPGS_SINGLE_FILE_DEMO
#include "DemoRenderer.inl"
#endif
void FBlackHoleRenderer::GetPipelines()
{
#ifdef NPGS_SINGLE_FILE_DEMO
    PrepassPipeline = nullptr;
    SelectSingleMethod(_Separated);
#else
    PrepassPipeline = PipelineManager->GetPipeline("BlackHolePrepassPipeline");
    CompositePipeline = PipelineManager->GetPipeline("BlackHoleCompositePipeline");
#endif
    for (std::size_t Pass = 0; Pass < WorldTransportPipelines.size(); ++Pass)
    {
        if (!WorldTransportPipelines[Pass]) continue;
        std::string Name = std::string(WorldTransportNames[Pass]) + "Pipeline";
        WorldTransportPipelines[Pass] = PipelineManager->GetPipeline(Name);
        WorldTransportLayouts[Pass] = PipelineManager->GetPipelineLayout(Name);
    }
    WorldFlatPipeline = PipelineManager->GetPipeline("WorldFlatPipeline");
    WorldSurfacePipeline = vk::Pipeline{};
    CatalogSurfacePipeline = vk::Pipeline{};
    CatalogPointPipeline = vk::Pipeline{};
    CatalogRasterLayout = PipelineManager->GetPipelineLayout("WorldCatalogSurfacePipeline");
    StarRasterPipeline = vk::Pipeline{};
    StarDepthPipeline = vk::Pipeline{};
    StarGateDepthPipeline = vk::Pipeline{};
    StarRasterLayout = PipelineManager->GetPipelineLayout("WorldStarPipeline");
    StarDepthLayout = PipelineManager->GetPipelineLayout("WorldStarDepthPipeline");
    StarGateDepthLayout = PipelineManager->GetPipelineLayout("WorldStarGateDepthPipeline");
    BlendPipeline = PipelineManager->GetPipeline("BlendPipeline");
    GuidePipeline = PipelineManager->GetPipeline("WorldGuidesPipeline");
    GuideLayout = PipelineManager->GetPipelineLayout("WorldGuidesPipeline");
}

void FBlackHoleRenderer::InitHistoryFrame()
{
    vk::ImageMemoryBarrier2 InitHistoryBarrier(
        vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone, vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderRead, vk::ImageLayout::eUndefined, vk::ImageLayout::eShaderReadOnlyOptimal,
        vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *HistoryAttachment->GetImage(), SubresourceRange);
    vk::DependencyInfo InitialDependencyInfo = vk::DependencyInfo()
                                                   .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                                   .setImageMemoryBarriers(InitHistoryBarrier);
    auto& CommandBuffer = _VulkanContext->GetTransferCommandBuffer();
    CommandBuffer.Begin();
    CommandBuffer->pipelineBarrier2(InitialDependencyInfo);
    CommandBuffer.End();
    _VulkanContext->ExecuteGraphicsCommands(CommandBuffer);
}

void FBlackHoleRenderer::RecordScene(vk::CommandBuffer CommandBuffer)
{
    if (!_SceneEnabled)
    {
        vk::ImageMemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryRead,
            vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
            vk::ImageLayout::eUndefined, vk::ImageLayout::eColorAttachmentOptimal,
            vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *SceneColorAttachment->GetImage(), SubresourceRange);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Ready));
        vk::RenderingAttachmentInfo Color;
        Color.setImageView(*SceneColorAttachment->GetImageView()).setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
            .setLoadOp(vk::AttachmentLoadOp::eClear).setStoreOp(vk::AttachmentStoreOp::eStore)
            .setClearValue(vk::ClearValue(vk::ClearColorValue(std::array<float, 4>{0.012f, 0.018f, 0.028f, 1.0f})));
        vk::RenderingInfo Rendering;
        Rendering.setRenderArea(vk::Rect2D({0, 0}, _WindowSize)).setLayerCount(1).setColorAttachments(Color);
        CommandBuffer.beginRendering(Rendering);
        CommandBuffer.endRendering();
        _SceneColorLayout = vk::ImageLayout::eColorAttachmentOptimal;
        return;
    }
#ifndef NPGS_SINGLE_FILE_DEMO
    RecordWorldSkyUpload(CommandBuffer);
    ResetMotionRequests(CommandBuffer);
#endif
    if (_WorldSceneActive)
    {
        RecordWorldScene(CommandBuffer);
    }
    else
    {
        RecordPrepass(CommandBuffer);
        RecordComposite(CommandBuffer);
    }
    auto RecordTimed = [&](unsigned Pass, auto&& Record)
    {
        unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
        bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
        Record();
        if (Timed)
        {
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
            WorldTimingPasses[CurrentFrame].push_back(Pass);
        }
    };
    // 同时发布世界片元写入的实体深度。演示和游戏在该屏障后才调用 RecordGuides。
    vk::MemoryBarrier2 MotionReady(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eShaderWrite, vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(MotionReady));
    RecordTimed(40, [&] { RecordHistoryCopy(CommandBuffer); });
    if (_DemoBackground != 0)
    {
        RecordTimed(42, [&] { _Optics->RecordDemoBloom(CommandBuffer); });
        RecordTimed(44, [&] { RecordBlend(CommandBuffer); });
        if (_WorldSceneActive) RecordGuides(CommandBuffer);
        RecordMotionRequests(CommandBuffer);
        return;
    }
    _Optics->ConfigureDiffraction(_OpticsSettings, _FrameGameArgs.FovRadians);

    _CameraSettings.ExposureEV = std::clamp(_DisplaySettings.ExposureEV
        + 2.0f * std::log2(std::max(_OpticsSettings.ApertureDiameterMeters, 1e-7f) / 0.000032f), -64.0f, 64.0f);
    _CameraSettings.PupilTransmission = _OpticsSettings.Enabled ? _Optics->GetPupilTransmission() : 1.0f;
    _CameraSettings.HdrMode = _DisplaySettings.ToneMapping;
    bool CurveEnabled = _CameraSettings.HdrBeforeLens != 0;
    if (CurveEnabled) RecordTimed(41, [&] { _Optics->RecordLuminanceCurve(CommandBuffer, _LuminanceCurve); });
    RecordTimed(42, [&] { _Optics->Record(CommandBuffer, _DisplaySettings.BloomStrength, _OpticsSettings, CurveEnabled); });
    RecordTimed(43, [&] { _Optics->RecordCamera(CommandBuffer, _CameraSettings); });
    _CameraSettings.DirectTransmission = _Optics->GetDirectTransmission();
    RecordTimed(44, [&] { RecordBlend(CommandBuffer); });
    if (_WorldSceneActive) RecordGuides(CommandBuffer);
    RecordMotionRequests(CommandBuffer);
}

void FBlackHoleRenderer::RenderFrame()
{
    static const bool Profile = std::getenv("NPGS_FRAME_PROFILE") != nullptr;
    auto Now = [&] { return Profile ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}; };
    auto Started = Now();
    std::uint32_t ImageIndex = _VulkanContext->GetCurrentImageIndex();
    auto& CurrentBuffer = GraphicsCommandBuffers[CurrentFrame];
    CurrentBuffer.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
    if (_WorldTimingPool)
    {
        CurrentBuffer->resetQueryPool(_WorldTimingPool, WorldTimingStride * CurrentFrame, WorldTimingStride);
        CurrentBuffer->writeTimestamp2(vk::PipelineStageFlagBits2::eTopOfPipe, _WorldTimingPool, WorldTimingStride * CurrentFrame);
        WorldTimingPasses[CurrentFrame].clear();
        _WorldTimingFrames[CurrentFrame] = ++_WorldTimingSerial;
    }
    RecordScene(*CurrentBuffer);
    // 8. UI Background Iterative Blur Pass

    {
        // --- 定义模糊迭代次数 ---
        // 3 次迭代会降到 1/8 分辨率再升回来，模糊效果会非常明显
        const int blurPasses = 3;

        // --- 准备 Ping-Pong 指针 ---
        Grt::FColorAttachment* ping = UIBlurPingAttachment.get();
        Grt::FColorAttachment* pong = UIBlurPongAttachment.get();

        // --- 初始屏障 ---
        // SceneColor: ColorAttach -> TransferSrc
        // Ping: Undefined -> TransferDst
        vk::ImageMemoryBarrier2 sceneToSrcBarrier(
            vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
            vk::ImageLayout::eColorAttachmentOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *SceneColorAttachment->GetImage(), SubresourceRange);
        vk::ImageMemoryBarrier2 pingToDstBarrier(
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead, vk::PipelineStageFlagBits2::eTransfer,
            vk::AccessFlagBits2::eTransferWrite, vk::ImageLayout::eUndefined, vk::ImageLayout::eTransferDstOptimal,
            vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *ping->GetImage(), SubresourceRange);
        std::array initialBarriers = {sceneToSrcBarrier, pingToDstBarrier};
        CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(initialBarriers));

        // --- 第一次降采样 (Full -> Half) ---
        vk::ImageBlit blit = {};
        blit.srcSubresource = {vk::ImageAspectFlagBits::eColor, 0, 0, 1};
        blit.srcOffsets[1] = vk::Offset3D{(int32_t)_WindowSize.width, (int32_t)_WindowSize.height, 1};
        blit.dstSubresource = {vk::ImageAspectFlagBits::eColor, 0, 0, 1};
        blit.dstOffsets[1] = vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width / 2), (int32_t)std::max(1u, _WindowSize.height / 2), 1};
        CurrentBuffer->blitImage(*SceneColorAttachment->GetImage(), vk::ImageLayout::eTransferSrcOptimal,
                                 *ping->GetImage(), vk::ImageLayout::eTransferDstOptimal, blit, vk::Filter::eLinear);

        // --- 循环降采样 (Ping-Pong) ---
        for (int i = 1; i < blurPasses; ++i)
        {
            // 屏障: ping(Dst->Src), pong(Undefined/PrevState->Dst)
            vk::ImageMemoryBarrier2 pingToSrcBarrier(
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *ping->GetImage(), SubresourceRange);
            vk::ImageMemoryBarrier2 pongToDstBarrier(
                vk::PipelineStageFlagBits2::eTransfer,
                vk::AccessFlagBits2::eTransferRead, // Pong could have been a src before
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                i == 1 ? vk::ImageLayout::eUndefined : vk::ImageLayout::eTransferSrcOptimal,
                vk::ImageLayout::eTransferDstOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *pong->GetImage(), SubresourceRange);
            std::array loopBarriers = {pingToSrcBarrier, pongToDstBarrier};
            CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(loopBarriers));

            // Blit from ping to pong
            blit.srcOffsets[1] = vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width >> i), (int32_t)std::max(1u, _WindowSize.height >> i), 1};
            blit.dstOffsets[1] =
                vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width >> (i + 1)), (int32_t)std::max(1u, _WindowSize.height >> (i + 1)), 1};
            CurrentBuffer->blitImage(*ping->GetImage(), vk::ImageLayout::eTransferSrcOptimal, *pong->GetImage(),
                                     vk::ImageLayout::eTransferDstOptimal, blit, vk::Filter::eLinear);

            // Swap for next iteration
            std::swap(ping, pong);
        }

        // --- 循环升采样 (Ping-Pong back to Half-res) ---
        for (int i = blurPasses - 1; i > 0; --i)
        {
            // 屏障: ping(Dst->Src), pong(PrevState->Dst)
            vk::ImageMemoryBarrier2 pingToSrcBarrier(
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *ping->GetImage(), SubresourceRange);
            vk::ImageMemoryBarrier2 pongToDstBarrier(
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                vk::ImageLayout::eTransferSrcOptimal, vk::ImageLayout::eTransferDstOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *pong->GetImage(), SubresourceRange);
            std::array loopBarriers = {pingToSrcBarrier, pongToDstBarrier};
            CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(loopBarriers));

            // Blit from ping to pong
            blit.srcOffsets[1] =
                vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width >> (i + 1)), (int32_t)std::max(1u, _WindowSize.height >> (i + 1)), 1};
            blit.dstOffsets[1] = vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width >> i), (int32_t)std::max(1u, _WindowSize.height >> i), 1};
            CurrentBuffer->blitImage(*ping->GetImage(), vk::ImageLayout::eTransferSrcOptimal, *pong->GetImage(),
                                     vk::ImageLayout::eTransferDstOptimal, blit, vk::Filter::eLinear);

            // Swap for next iteration
            std::swap(ping, pong);
        }

        // --- 最后一次 Blit 到最终的 UIBlurAttachment ---
        vk::ImageMemoryBarrier2 finalSrcBarrier(
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
            vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *ping->GetImage(), SubresourceRange);
        vk::ImageMemoryBarrier2 finalDstBarrier(
            vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone, vk::PipelineStageFlagBits2::eTransfer,
            vk::AccessFlagBits2::eTransferWrite, vk::ImageLayout::eUndefined, vk::ImageLayout::eTransferDstOptimal,
            vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *UIBlurAttachment->GetImage(), SubresourceRange);
        std::array finalBlitBarriers = {finalSrcBarrier, finalDstBarrier};
        CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(finalBlitBarriers));

        blit.srcOffsets[1] = vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width / 2), (int32_t)std::max(1u, _WindowSize.height / 2), 1};
        blit.dstOffsets[1] = vk::Offset3D{(int32_t)std::max(1u, _WindowSize.width / 2), (int32_t)std::max(1u, _WindowSize.height / 2), 1};
        CurrentBuffer->blitImage(*ping->GetImage(), vk::ImageLayout::eTransferSrcOptimal, *UIBlurAttachment->GetImage(),
                                 vk::ImageLayout::eTransferDstOptimal, blit, vk::Filter::eLinear);

        // --- Final Barrier for UI Sampling ---
        vk::ImageMemoryBarrier2 uiBlurReadyBarrier(
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
            vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *UIBlurAttachment->GetImage(), SubresourceRange);
        CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(uiBlurReadyBarrier));
    }

    _SceneColorLayout = vk::ImageLayout::eTransferSrcOptimal;
    // 9. Copy Scene to Swapchain
    {
        vk::ImageMemoryBarrier2 swapchainCopyDstBarrier(
            vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone, vk::PipelineStageFlagBits2::eTransfer,
            vk::AccessFlagBits2::eTransferWrite, vk::ImageLayout::eUndefined, vk::ImageLayout::eTransferDstOptimal,
            vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, _VulkanContext->GetSwapchainImage(ImageIndex),
            SubresourceRange);
        CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(swapchainCopyDstBarrier));

        vk::ImageCopy copyRegion = {};
        copyRegion.srcSubresource = {vk::ImageAspectFlagBits::eColor, 0, 0, 1};
        copyRegion.dstSubresource = {vk::ImageAspectFlagBits::eColor, 0, 0, 1};
        copyRegion.extent = vk::Extent3D{_WindowSize.width, _WindowSize.height, 1};

        CurrentBuffer->copyImage(*SceneColorAttachment->GetImage(), vk::ImageLayout::eTransferSrcOptimal,
                                 _VulkanContext->GetSwapchainImage(ImageIndex), vk::ImageLayout::eTransferDstOptimal,
                                 copyRegion);
        _SceneColorLayout = vk::ImageLayout::eTransferSrcOptimal;
    }

    // 10. UI Render Pass (on top of Swapchain)
    {
        vk::ImageMemoryBarrier2 swapchainUIBarrier(
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite,
            vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eColorAttachmentOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, _VulkanContext->GetSwapchainImage(ImageIndex), SubresourceRange);
        CurrentBuffer->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(swapchainUIBarrier));

        vk::RenderingAttachmentInfo uiAttachmentInfo =
            vk::RenderingAttachmentInfo()
                .setImageView(_VulkanContext->GetSwapchainImageView(ImageIndex))
                .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
                .setLoadOp(vk::AttachmentLoadOp::eLoad)
                .setStoreOp(vk::AttachmentStoreOp::eStore);

        vk::RenderingInfo uiRenderingInfo = vk::RenderingInfo()
                                                .setRenderArea(vk::Rect2D({0, 0}, _WindowSize))
                                                .setLayerCount(1)
                                                .setColorAttachments(uiAttachmentInfo);

        CurrentBuffer->beginRendering(uiRenderingInfo);
        _UIRenderer.Render(*CurrentBuffer);
        CurrentBuffer->endRendering();
    }

    // 11. Final Present Barrier
    vk::ImageMemoryBarrier2 PresentBarrier(
        vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
        vk::PipelineStageFlagBits2::eBottomOfPipe, vk::AccessFlagBits2::eNone, vk::ImageLayout::eColorAttachmentOptimal,
        vk::ImageLayout::ePresentSrcKHR, vk::QueueFamilyIgnored, vk::QueueFamilyIgnored,
        _VulkanContext->GetSwapchainImage(ImageIndex), SubresourceRange);

    vk::DependencyInfo PresentDependencyInfo = vk::DependencyInfo()
                                                   .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                                   .setImageMemoryBarriers(PresentBarrier);

    CurrentBuffer->pipelineBarrier2(PresentDependencyInfo);

    if (_WorldTimingPool)
    {
        CurrentBuffer->writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands, _WorldTimingPool, WorldTimingStride * CurrentFrame + 1);
    }

    CurrentBuffer.End();

    auto Recorded = Now();
    // 录制不访问呈现队列；让上一帧 GPU 继续工作，到提交前再归还其交换链图像。
    if (_VulkanContext->PresentPendingImage() != vk::Result::eSuccess)
        throw std::runtime_error("Failed to finish deferred presentation");
    auto Presented = Now();
    InFlightFences[CurrentFrame].Reset();
    _VulkanContext->SubmitCommandBufferToGraphics(*CurrentBuffer, *Semaphores_ImageAvailable[CurrentFrame],
                                                  *Semaphores_RenderFinished[ImageIndex],
                                                  *InFlightFences[CurrentFrame], _WorldTimingPool
                                                      ? vk::PipelineStageFlagBits::eAllCommands : vk::PipelineStageFlagBits::eTransfer);
    auto Submitted = Now();
    if (DeferredPresentation) _VulkanContext->DeferPresentImage(*Semaphores_RenderFinished[ImageIndex]);
    else _VulkanContext->PresentImage(*Semaphores_RenderFinished[ImageIndex]);
    if (Profile)
        std::cout << "SUBMIT_PROFILE record_ms=" << std::chrono::duration<double, std::milli>(Recorded - Started).count()
            << " submit_ms=" << std::chrono::duration<double, std::milli>(Submitted - Presented).count()
            << " present_ms=" << std::chrono::duration<double, std::milli>(Presented - Recorded + Now() - Submitted).count() << std::endl;

    CurrentFrame = (CurrentFrame + 1) % Config::Graphics::kMaxFrameInFlight;
}

std::vector<float> FBlackHoleRenderer::CaptureHDR(FGameArgs& GameArgs, FBlackHoleArgs& BlackHoleArgs,
                                                  int AccumulationFrames, std::vector<std::uint8_t>* DisplayRGBA)
{
    // 截图也会上传当前帧参数及交换天空缓冲，须与普通 BeginFrame 保持相同的所有权。
    if (InFlightFences[CurrentFrame].Wait() != vk::Result::eSuccess)
        throw std::runtime_error("Failed to wait for the capture frame");
    _SkyCopies[CurrentFrame] = {};
    ReadMotionRequests(CurrentFrame);
    vk::Device device = _VulkanContext->GetDevice();
    vk::DeviceSize HDRBytes = vk::DeviceSize(_WindowSize.width) * _WindowSize.height * 16; // RGBA32F scene radiance
    vk::DeviceSize DisplayBytes = DisplayRGBA ? vk::DeviceSize(_WindowSize.width) * _WindowSize.height * 4 : 0;
    const char* CurveTrace = std::getenv("NPGS_LUMINANCE_TRACE");
    vk::DeviceSize bufferSize = HDRBytes + DisplayBytes + (CurveTrace ? 2 * HDRBytes + 16 : 0);
    vk::BufferCreateInfo bufInfo({}, bufferSize, vk::BufferUsageFlagBits::eTransferDst);
    vk::Buffer stagingBuffer = device.createBuffer(bufInfo);

    vk::MemoryRequirements memReqs = device.getBufferMemoryRequirements(stagingBuffer);
    vk::PhysicalDeviceMemoryProperties memProperties = _VulkanContext->GetPhysicalDevice().getMemoryProperties();
    uint32_t memTypeIndex = 0;
    for (uint32_t i = 0; i < memProperties.memoryTypeCount; i++)
    {
        if ((memReqs.memoryTypeBits & (1 << i)) &&
            (memProperties.memoryTypes[i].propertyFlags &
             (vk::MemoryPropertyFlagBits::eHostVisible | vk::MemoryPropertyFlagBits::eHostCoherent)) ==
                (vk::MemoryPropertyFlagBits::eHostVisible | vk::MemoryPropertyFlagBits::eHostCoherent))
        {
            memTypeIndex = i;
            break;
        }
    }
    vk::MemoryAllocateInfo allocInfo(memReqs.size, memTypeIndex);
    vk::DeviceMemory stagingMemory = device.allocateMemory(allocInfo);
    device.bindBufferMemory(stagingBuffer, stagingMemory, 0);

    float WorldMaterialMass = _FrameBlackHoleArgs.BlackHoleMassSol;
    for (int i = 1; i <= AccumulationFrames; ++i)
    {
        GameArgs.Time += 0.033f;
        BlackHoleArgs.BlendWeight = 1.0f / static_cast<float>(i);

#ifdef NPGS_SINGLE_FILE_DEMO
        auto CaptureArgs = _FrameBlackHoleArgs;
        CaptureArgs.BlendWeight = BlackHoleArgs.BlendWeight;
        GameArgs.FovRadians = _FrameGameArgs.FovRadians;
#else
        auto CaptureArgs = BlackHoleArgs;
#endif
        if (_WorldSceneActive)
        {
            CaptureArgs.BlackHoleMassSol = WorldMaterialMass;
            CaptureArgs.Grid = _FrameBlackHoleArgs.Grid;
            // 截图可能从设置副本发起。相机初值应与本帧的世界光线使用同一标架。
            CaptureArgs.CameraProjection.w = _FrameBlackHoleArgs.CameraProjection.w;
            CaptureArgs.BlackHoleRelativePosRs.w = _FrameBlackHoleArgs.BlackHoleRelativePosRs.w;
            CaptureArgs.CameraRayFrame = _FrameBlackHoleArgs.CameraRayFrame;
            CaptureArgs.CameraRadialFrame = _FrameBlackHoleArgs.CameraRadialFrame;
        }
        UploadParameters(GameArgs, CaptureArgs);
        if (_WorldSceneActive)
        {
            _FrameWorldScene.VolumeJitterTime = std::fmod(GameArgs.Time, 4096.0f);
            UploadWorldScene(_FrameWorldScene, _FrameWorldSurfaces);
        }

        // 录制独立的截图 CommandBuffer
        auto& Cmd = _VulkanContext->GetTransferCommandBuffer();
        Cmd.Begin();

        // 独立截图不写入交换链帧的计时查询，也不改变该帧的分段列表。
        auto TimingPool = _WorldTimingPool;
        _WorldTimingPool = nullptr;
        RecordScene(*Cmd);
        _WorldTimingPool = TimingPool;

        // 如果是最后一帧，将结果拷贝到主机的 Staging Buffer
        if (i == AccumulationFrames)
        {
            // HistoryAttachment 保存曝光前场景亮度；显示设置和 Bloom 不影响该读回
            vk::ImageMemoryBarrier2 copySrcBarrier(
                vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                vk::ImageLayout::eShaderReadOnlyOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *HistoryAttachment->GetImage(), SubresourceRange);
            Cmd->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(copySrcBarrier));

            // 执行拷贝
            vk::BufferImageCopy copyRegion(
                0, 0, 0, vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1), vk::Offset3D(0, 0, 0),
                vk::Extent3D(_WindowSize.width, _WindowSize.height, 1));
            Cmd->copyImageToBuffer(*HistoryAttachment->GetImage(), vk::ImageLayout::eTransferSrcOptimal, stagingBuffer,
                                   1, &copyRegion);

            if (DisplayRGBA)
            {
                // 同时核对后处理的颜色和 alpha；HDR 读回无法发现最终合成漏绘。
                vk::ImageMemoryBarrier2 DisplayRead(
                    vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
                    vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                    vk::ImageLayout::eColorAttachmentOptimal, vk::ImageLayout::eTransferSrcOptimal,
                    vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *SceneColorAttachment->GetImage(), SubresourceRange);
                Cmd->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(DisplayRead));
                copyRegion.setBufferOffset(HDRBytes);
                Cmd->copyImageToBuffer(*SceneColorAttachment->GetImage(), vk::ImageLayout::eTransferSrcOptimal,
                                       stagingBuffer, 1, &copyRegion);
                vk::ImageMemoryBarrier2 DisplayRestore(
                    vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                    vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
                    vk::ImageLayout::eTransferSrcOptimal, vk::ImageLayout::eColorAttachmentOptimal,
                    vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *SceneColorAttachment->GetImage(), SubresourceRange);
                Cmd->pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(DisplayRestore));
            }

            if (CurveTrace)
            {
                vk::MemoryBarrier2 Read(vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryWrite,
                    vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead);
                Cmd->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
                copyRegion.setBufferOffset(HDRBytes + DisplayBytes);
                Cmd->copyImageToBuffer(_Optics->GetOutputImage(), vk::ImageLayout::eGeneral, stagingBuffer, 1, &copyRegion);
                copyRegion.setBufferOffset(2 * HDRBytes + DisplayBytes);
                Cmd->copyImageToBuffer(_Optics->GetCameraOutputImage(), vk::ImageLayout::eGeneral, stagingBuffer, 1, &copyRegion);
                Cmd->copyBuffer(_Optics->GetMeterBuffer(), stagingBuffer,
                    vk::BufferCopy(0, 3 * HDRBytes + DisplayBytes, 16));
            }

            // 将 History 贴图状态还原，并设置主机内存屏障
            vk::ImageMemoryBarrier2 restoreBarrier(
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
                vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
                vk::ImageLayout::eTransferSrcOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
                vk::QueueFamilyIgnored, *HistoryAttachment->GetImage(), SubresourceRange);

            vk::MemoryBarrier2 hostBarrier(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                                           vk::PipelineStageFlagBits2::eHost, vk::AccessFlagBits2::eHostRead);

            Cmd->pipelineBarrier2(
                vk::DependencyInfo().setMemoryBarriers(hostBarrier).setImageMemoryBarriers(restoreBarrier));
        }

        Cmd.End();

        // 提交并阻塞等待单次渲染结束
        _VulkanContext->ExecuteGraphicsCommands(Cmd);
        _VulkanContext->WaitIdle();
        _SkyCopies[CurrentFrame] = {};
        ReadMotionRequests(CurrentFrame);
    }
    void* data = device.mapMemory(stagingMemory, 0, bufferSize, vk::MemoryMapFlags());

    // HDR 读回直接保存曝光前的场景线性 RGB。
    const float* rgba_pixels = static_cast<const float*>(data);
    std::vector<float> fp32_pixels(size_t(_WindowSize.width) * _WindowSize.height * 3); // HDR 文件通常只存 RGB 三通道

    for (size_t p = 0; p < size_t(_WindowSize.width) * _WindowSize.height; ++p)
    {
        fp32_pixels[p * 3 + 0] = rgba_pixels[p * 4 + 0];
        fp32_pixels[p * 3 + 1] = rgba_pixels[p * 4 + 1];
        fp32_pixels[p * 3 + 2] = rgba_pixels[p * 4 + 2];
    }

    if (DisplayRGBA)
    {
        auto* Bytes = static_cast<std::uint8_t*>(data) + HDRBytes;
        DisplayRGBA->assign(Bytes, Bytes + DisplayBytes);
    }
    if (CurveTrace)
    {
        static unsigned TraceIndex = 0;
        auto Path = std::filesystem::path(CurveTrace) / ("trace-" + std::to_string(TraceIndex++) + ".bin");
        std::ofstream Output(Path, std::ios::binary);
        Output.write(static_cast<const char*>(data), bufferSize);
        std::cout << "CURVE_TRACE " << Path << " enabled=" << _CameraSettings.HdrBeforeLens
            << " hdr=" << _CameraSettings.HdrMode << " direct=" << _CameraSettings.DirectTransmission << std::endl;
    }
    device.unmapMemory(stagingMemory);
    device.destroyBuffer(stagingBuffer);
    device.freeMemory(stagingMemory);
    return fp32_pixels;
}

void FBlackHoleRenderer::ReadWorldFrameTiming(std::uint32_t Frame)
{
    if (!_WorldTimingPool || _WorldTimingFrames[Frame] == 0)
    {
        return;
    }
    std::array<std::uint64_t, 2> Values{};
    VkResult Result = vkGetQueryPoolResults(_VulkanContext->GetDevice(), _WorldTimingPool, WorldTimingStride * Frame, 2,
        sizeof(Values), Values.data(), sizeof(std::uint64_t), VK_QUERY_RESULT_64_BIT);
    if (Result == VK_SUCCESS)
    {
        double Milliseconds = double(Values[1] - Values[0]) * _WorldTimestampPeriod * 1e-6;
        std::cout << "WORLD_PROFILE frame=" << _WorldTimingFrames[Frame] << " gpu_ms=" << Milliseconds
            << " resident_slots=" << _CatalogResidency[Frame].Owners().size() * World::FCatalogResidency::SlotsPerPage
            << " sky_sources=" << (_SkyUploaded[Frame] ? _SkyUploaded[Frame]->Sources.size() : 0) << std::endl;
        if (const auto& Sky = _SkyUploaded[Frame]; Sky && (_WorldTimingFrames[Frame] % 64 == 1))
            std::cout << "SKY_PROFILE frame=" << _WorldTimingFrames[Frame]
                << " owner=" << Sky->Owner << " root_near=" << Sky->Nodes[0].Distance.x
                << " root_radius=" << Sky->Nodes[0].Distance.z
                << " origin_to_camera=" << glm::length(Sky->Origin.RelativeTo(_CatalogFrame.Camera))
                << " origin_to_request=" << glm::length(Sky->Origin.RelativeTo(_CatalogFrame.SkyOrigin))
                << " reference=" << Sky->ReferenceDistance << " version=" << Sky->Version << std::endl;
        const auto& Passes = WorldTimingPasses[Frame];
        std::vector<std::uint64_t> Stamps(Passes.size() * 2);
        if (!Passes.empty() && vkGetQueryPoolResults(_VulkanContext->GetDevice(), _WorldTimingPool,
            WorldTimingStride * Frame + 2, unsigned(Stamps.size()), Stamps.size() * sizeof(std::uint64_t),
            Stamps.data(), sizeof(std::uint64_t), VK_QUERY_RESULT_64_BIT) == VK_SUCCESS)
        {
            std::array<double, PlanetFallbackTiming + 1> Totals{};
            for (unsigned I = 0; I < Passes.size(); ++I)
                Totals[Passes[I]] += double(Stamps[2 * I + 1] - Stamps[2 * I]) * _WorldTimestampPeriod * 1e-6;
            std::cout << "WORLD_PASSES frame=" << _WorldTimingFrames[Frame] << " draws=" << Passes.size();
            for (unsigned I = 0; I < Totals.size(); ++I)
                if (Totals[I] > 0.0) std::cout << " p" << I << '=' << Totals[I];
            std::cout << std::endl;
        }
    }
    if (const char* Directory = std::getenv("NPGS_SKY_PROBE"); Directory && _WorldTimingFrames[Frame] == 3)
    {
        _VulkanContext->WaitIdle();
        auto CatalogWorkBytes = _CatalogBufferBytes[Frame][8];
        Grt::FStagingBuffer Staging(CatalogWorkBytes);
        auto& Command = _VulkanContext->GetTransferCommandBuffer();
        Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
        Command->copyBuffer(*CatalogWorkBuffers[Frame]->GetBuffer(), *Staging.GetBuffer(), vk::BufferCopy(0, 0, CatalogWorkBytes));
        Command.End();
        _VulkanContext->ExecuteGraphicsCommands(Command);
        std::vector<char> Bytes(CatalogWorkBytes);
        Staging.FetchBufferData(0, 0, CatalogWorkBytes, Bytes.data());
        std::ofstream File(std::filesystem::path(Directory) / "query-work.bin", std::ios::binary);
        File.write(Bytes.data(), Bytes.size());
    }
    if (const char* Directory = std::getenv("NPGS_PLANET_PROBE"); Directory && !_PlanetProbeWritten
        && _PlanetOpticalReady[Frame]
        && (!std::getenv("NPGS_PLANET_PROBE_FRAME")
            || _WorldTimingFrames[Frame]>=std::strtoul(std::getenv("NPGS_PLANET_PROBE_FRAME"),nullptr,10)))
    {
        _VulkanContext->WaitIdle();
        _PlanetProbeWritten = true;
        auto Bytes = PlanetOpticalBytes;
        Grt::FStagingBuffer Staging(Bytes);
        auto& Command = _VulkanContext->GetTransferCommandBuffer();
        Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
        vk::MemoryBarrier2 Read(vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead);
        Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
        Command->copyBuffer(*PlanetOpticalBuffers[Frame]->GetBuffer(), *Staging.GetBuffer(), vk::BufferCopy(0, 0, Bytes));
        Command.End();
        _VulkanContext->ExecuteGraphicsCommands(Command);
        std::vector<char> Data(Bytes);
        Staging.FetchBufferData(0, 0, Bytes, Data.data());
        auto Path = std::filesystem::path(Directory);
        std::ofstream(Path / "planet-columns.bin", std::ios::binary).write(Data.data(), Data.size());
        auto FieldBytes = _PlanetLightBytes[Frame];
        Grt::FStagingBuffer FieldStage(FieldBytes);
        Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
        Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
        Command->copyBuffer(*PlanetLightBuffers[Frame]->GetBuffer(), *FieldStage.GetBuffer(), vk::BufferCopy(0, 0, FieldBytes));
        Command.End();
        _VulkanContext->ExecuteGraphicsCommands(Command);
        std::vector<char> FieldData(FieldBytes);
        FieldStage.FetchBufferData(0, 0, FieldBytes, FieldData.data());
        std::ofstream(Path / "planet-field.bin", std::ios::binary).write(FieldData.data(), FieldData.size());
        auto DumpBuffer = [&](auto& Buffer, std::size_t Size, const char* Name) {
            if (!Buffer || !Size) return;
            Grt::FStagingBuffer Stage(Size);
            Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
            Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
            Command->copyBuffer(*Buffer->GetBuffer(), *Stage.GetBuffer(), vk::BufferCopy(0, 0, Size));
            Command.End();
            _VulkanContext->ExecuteGraphicsCommands(Command);
            std::vector<char> Contents(Size);
            Stage.FetchBufferData(0, 0, Size, Contents.data());
            std::ofstream(Path / Name, std::ios::binary).write(Contents.data(), Contents.size());
        };
        DumpBuffer(PlanetCloudBuffers[Frame], _CatalogBufferBytes[Frame][52], "planet-clouds.bin");
        DumpBuffer(PlanetDropletBuffers[Frame], _CatalogBufferBytes[Frame][53], "planet-droplets.bin");
        if (PlanetCloudFluxImages[Frame])
        {
            const auto& Extent = _PlanetCloudFluxExtent[Frame];
            std::size_t Size = std::size_t(Extent.width) * Extent.height * Extent.depth * sizeof(glm::vec4);
            Grt::FStagingBuffer Stage(Size);
            Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
            Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
            vk::BufferImageCopy Region(0, 0, 0,
                vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1),
                vk::Offset3D(0, 0, 0), Extent);
            Command->copyImageToBuffer(**PlanetCloudFluxImages[Frame], vk::ImageLayout::eGeneral,
                *Stage.GetBuffer(), Region);
            Command.End();
            _VulkanContext->ExecuteGraphicsCommands(Command);
            std::vector<char> Contents(Size);
            Stage.FetchBufferData(0, 0, Size, Contents.data());
            std::ofstream(Path / "planet-cloud-flux.bin", std::ios::binary).write(Contents.data(), Contents.size());
            std::ofstream(Path / "planet-cloud-flux-extent.txt") << Extent.width << ' '
                << Extent.height << ' ' << Extent.depth;
        }
        DumpBuffer(PlanetPhotonBuffers[Frame], _PlanetPhotonBytes[Frame], "planet-photons.bin");
        DumpBuffer(PlanetRayMeasureBuffer,128*64*2*sizeof(glm::vec4),"planet-ray-measure.bin");
        DumpBuffer(PlanetResidualBuffer,128*64*6*sizeof(glm::vec4),"planet-residual.bin");
        DumpBuffer(PlanetGroundBoundBuffers[Frame],_CatalogBufferBytes[Frame][45],"planet-ground-bounds.bin");
        DumpBuffer(PlanetSkyChangeBuffers[Frame],_CatalogBufferBytes[Frame][47],"planet-sky-changes.bin");
        DumpBuffer(PlanetSkyLinearBuffers[Frame],_CatalogBufferBytes[Frame][48],"planet-sky-linear.bin");
        DumpBuffer(PlanetSkyBuffers[Frame],_PlanetSkyBytes[Frame],"planet-sky.bin");
        if (PlanetResponseImage && std::getenv("NPGS_PLANET_RESPONSE_PROBE"))
        {
            vk::Extent3D Extent(PlanetPath::PlanetPathSuns*PlanetPath::PlanetPathAzimuths,PlanetPath::PlanetPathViews,
                PlanetPath::PlanetPathSlots*PlanetPath::PlanetPathSlotDepth);
            std::size_t Size=std::size_t(Extent.width)*Extent.height*Extent.depth*8;
            Grt::FStagingBuffer Stage(Size);
            Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
            Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
            vk::BufferImageCopy Region(0,0,0,
                vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor,0,0,1),
                vk::Offset3D(0,0,0),Extent);
            Command->copyImageToBuffer(**PlanetResponseImage,vk::ImageLayout::eGeneral,*Stage.GetBuffer(),Region);
            Command.End();
            _VulkanContext->ExecuteGraphicsCommands(Command);
            std::vector<char> Contents(Size);
            Stage.FetchBufferData(0,0,Size,Contents.data());
            std::ofstream(Path/"planet-response.bin",std::ios::binary).write(Contents.data(),Contents.size());
            std::ofstream(Path/"planet-response-keys.bin",std::ios::binary).write(
                reinterpret_cast<const char*>(_PlanetResponseSlots.data()),sizeof(_PlanetResponseSlots));
        }

        // These are CPU-owned upload inputs, unlike the GPU-generated photons/work.
        auto DumpInputs = [&](const auto& Values, const char* Name) {
            std::ofstream(Path / Name, std::ios::binary).write(
                reinterpret_cast<const char*>(Values.data()), Values.size() * sizeof(Values[0]));
        };
        DumpInputs(_CatalogFrame.PlanetFrames, "planet-frames.bin");
        DumpInputs(_CatalogFrame.PlanetCandidates, "planet-candidates.bin");
        DumpInputs(_SkyUploaded[Frame]->Sources, "planet-source-records.bin");
        DumpInputs(*_CatalogFrame.Motions, "planet-motions.bin");
        DumpBuffer(CatalogWorkBuffers[Frame], _CatalogBufferBytes[Frame][8], "planet-work.bin");
        const auto& Table = *_CatalogFrame.Planets;
        std::ofstream(Path / "planet-models.bin", std::ios::binary).write(
            reinterpret_cast<const char*>(Table.Entries.data()), Table.Entries.size() * sizeof(World::FPlanetGpu));

    }
    if (const char* Dump=std::getenv("NPGS_CELL_CAPTURE"); Dump && WorldCoarseCellBuffer && _WorldTimingFrames[Frame]==4)
    {
        _VulkanContext->WaitIdle();
        const vk::DeviceSize Bytes=vk::DeviceSize(WorldCoarseCapacity)*sizeof(std::uint32_t);
        const vk::DeviceSize SampleBytes=vk::DeviceSize(WorldCoarseCapacity)*144;
        Grt::FStagingBuffer Staging(Bytes+SampleBytes);
        auto& Command=_VulkanContext->GetTransferCommandBuffer();
        Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
        Command->copyBuffer(*WorldCoarseCellBuffer->GetBuffer(),*Staging.GetBuffer(),vk::BufferCopy(NPGS_WORLD_CRITICAL_FRAME_BYTES,0,Bytes));
        Command->copyBuffer(*WorldCoarseBuffer->GetBuffer(),*Staging.GetBuffer(),vk::BufferCopy(0,Bytes,SampleBytes));
        Command.End();
        _VulkanContext->ExecuteGraphicsCommands(Command);
        std::vector<std::uint32_t> Flags(WorldCoarseCapacity);
        Staging.FetchBufferData(0,0,Bytes,Flags.data());
        std::ofstream File(Dump,std::ios::binary);
        File.write(reinterpret_cast<const char*>(Flags.data()),Bytes);
        std::vector<char> Samples(SampleBytes);
        Staging.FetchBufferData(Bytes,0,SampleBytes,Samples.data());
        std::ofstream(std::string(Dump)+".samples",std::ios::binary).write(Samples.data(),SampleBytes);
    }
    if (std::getenv("NPGS_SKY_QUEUE_STATS") && _WorldTimingFrames[Frame] == 3)
    {
        _VulkanContext->WaitIdle();
        Grt::FStagingBuffer Staging(64);
        auto& Command = _VulkanContext->GetTransferCommandBuffer();
        Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
        Command->copyBuffer(*SkyWorkBuffer->GetBuffer(), *Staging.GetBuffer(), vk::BufferCopy(0, 0, 32));
        Command->copyBuffer(*SkyProjectionBuffer->GetBuffer(), *Staging.GetBuffer(), vk::BufferCopy(0, 32, 32));
        Command.End();
        _VulkanContext->ExecuteGraphicsCommands(Command);
        std::array<std::uint32_t, 8> Header{};
        Staging.FetchBufferData(0, 0, 32, Header.data());
        std::cout << "SKY_QUEUE dispatch=" << Header[0] << ',' << Header[1] << ',' << Header[2]
            << " queries=" << Header[3]+Header[7] << " shared=" << Header[3]
            << " independent=" << Header[7] << std::endl;
        std::array<std::uint32_t, 8> Projection{};
        Staging.FetchBufferData(32, 0, 32, Projection.data());
        std::cout << "SKY_PROJECT instances=" << Projection[1] << " requested=" << Projection[4]
            << " patches=" << Projection[5] << " overflow=" << Projection[6] << std::endl;
    }
    _WorldTimingFrames[Frame] = 0;
}

bool FBlackHoleRenderer::BeginFrame()
{
    vk::Result Result = InFlightFences[CurrentFrame].Wait();
    if (Result == vk::Result::eErrorDeviceLost)
    {
        throw std::runtime_error("Vulkan device lost while waiting for a frame");
    }
    if (Result != vk::Result::eSuccess)
        return false;
    _SkyCopies[CurrentFrame] = {};
    ReadMotionRequests(CurrentFrame);
    ReadWorldFrameTiming(CurrentFrame);
    // Acquire 可能重建附件和 UI descriptor，必须在 DrawUI 和参数上传之前完成。
    return _VulkanContext->SwapImage(*Semaphores_ImageAvailable[CurrentFrame]) == vk::Result::eSuccess;
}

void FBlackHoleRenderer::UpdatePresentSemaphores()
{
    // 再次 acquire 同一张图像后，才保证其上次 present 的 semaphore 已消费。
    if (Semaphores_RenderFinished.size() == _VulkanContext->GetSwapchainImageCount())
        return;
    Semaphores_RenderFinished.clear();
    for (std::uint32_t i = 0; i < _VulkanContext->GetSwapchainImageCount(); ++i)
        Semaphores_RenderFinished.emplace_back(vk::SemaphoreCreateFlags());
}

void FBlackHoleRenderer::ResizeTargets()
{
    CreateFramebuffers();
    CreatePostDescriptors();
}

void FBlackHoleRenderer::ResetHistory()
{
    InitHistoryFrame();
}

void FBlackHoleRenderer::UploadParameters(const FGameArgs& GameArgs, const FBlackHoleArgs& BlackHoleArgs)
{
    _FrameGameArgs = GameArgs;
    _FramePrepassArgs = GameArgs;
    _FramePrepassArgs.Resolution *= 0.5f;
    _FrameBlackHoleArgs = BlackHoleArgs;
    ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "GameArgs", _FrameGameArgs);
    ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "GameArgsPrepass", _FramePrepassArgs);
#ifdef NPGS_SINGLE_FILE_DEMO
    if (_Separated)
    {
        ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "BlackHoleArgs", _FrameBlackHoleArgs);
        return;
    }
    FViewerArgs Args{};
#define BLACK_HOLE_ARG(Type, Name) Args.Name = BlackHoleArgs.Name;
#define NPGS_COMPACT_CAMERA_ARGS
#include "BlackHoleArgsFields.inc"
#undef NPGS_COMPACT_CAMERA_ARGS
#undef BLACK_HOLE_ARG
    ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "ViewerArgs", Args);
#else
    ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "BlackHoleArgs", _FrameBlackHoleArgs);
#endif
}

void FBlackHoleRenderer::SetDiskTexture(const std::string& Name)
{
    auto* Texture = AssetManager->GetAsset<Art::FTexture2D>(Name);
    if (!Texture)
        return;
    _VulkanContext->WaitIdle();
    std::vector<vk::DescriptorImageInfo> Infos{Texture->CreateDescriptorImageInfo(*Sampler)};
    for (auto* Shader : WorldTransportShaders)
    {
        if (Shader->HasDescriptorBinding(1, 9))
            Shader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, Infos);
    }
#ifdef NPGS_SINGLE_FILE_DEMO
    for (auto* Key : {"BlackHolePrepass", "BlackHoleComposite", "SeparatedPrepass", "SeparatedComposite"})
    {
        auto* Shader = AssetManager->GetAsset<Art::FShader>(Key);
        if (Shader->HasDescriptorBinding(1, 9))
            Shader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, Infos);
    }
#else
    if (PrepassShader->HasDescriptorBinding(1, 9))
        PrepassShader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, Infos);
    if (CompositeShader->HasDescriptorBinding(1, 9))
        CompositeShader->WriteSharedDescriptors(1, 9, vk::DescriptorType::eCombinedImageSampler, Infos);
#endif
    _DiskTexture = Name;
}

void FBlackHoleRenderer::ResetWorldCatalog()
{
    _CatalogFrame = {};
    _PotentialPlanetReceivers.clear();
    _JointMotionQueries.clear();
    _JointMotionLastUsed.clear();
    _MotionFeedbackSerial = 0;
    _ObservationQueries.clear();
    _MotionReadbackPending.fill(false);
    _LastMotionFrameComplete = true;
    _CatalogPayloads.clear();
    _FrameCatalogStars.clear();
    for (auto& Residency : _CatalogResidency) Residency.Clear();
    for (auto& Pages : _UnresolvedUploaded) Pages.clear();
    for (auto& Versions : _MotionUploadedVersions) Versions.clear();
    for (auto& Versions : _ObservationUploadedVersions) Versions.clear();
    for (auto& Versions : _ObservationUploadedBlocks) Versions.clear();
    _ObservationUploadedRevisions.fill(0);
    for (auto& Residency : _WorldlineResidency) Residency.Clear();
    _JointUploaded.fill(nullptr);
    for (auto& Table : _MaterialTables) Table.reset();
    std::fill(_CatalogInitialized.begin(), _CatalogInitialized.end(), false);
    _StarSurfaceCounts.fill(0);
    _StarSurfaceChanges.fill(0);
    _PlanetCounts.fill(0);
    _PlanetDropletCounts.fill(0);
    _PlanetFiniteCache = {};
    for (auto& Versions : _PlanetFiniteVersions) Versions.clear();
    for (auto& Mapping : _PlanetFiniteMappings) Mapping.clear();
    _PlanetChanges.fill(0);
    for (auto& Sky : _SkyUploaded) Sky.reset();
    _SkyUpload = {};
    _SkyReadyUpload = {};
    for (auto& Copy : _SkyCopies) Copy = {};
    _SkyCopyPending.fill(false);
    _SkyVersions.fill(0);
    _SkyBoundsRebuild.fill(true);
    for (auto& Updates : _SkyBoundsUpdates) Updates.clear();
    _WorldFarValid = false;
    _WorldStarFarKeys.fill(0);
}

void FBlackHoleRenderer::SetWorldCatalog(const World::FCatalogFrame& Frame)
{
    if (_CatalogFrame.Generation != Frame.Generation) ResetWorldCatalog();
    if (_CatalogFrame.Sky != Frame.Sky || _CatalogFrame.Materials != Frame.Materials
        || !Frame.EmissionUpdates.empty() || !Frame.Uploads.empty())
        ++_PlanetLightRevision;
    _CatalogFrame.Generation = Frame.Generation;
    _CatalogFrame.Camera = Frame.Camera;
    _CatalogFrame.Observations = Frame.Observations;
    _CatalogFrame.ObservationVersions = Frame.ObservationVersions;
    _CatalogFrame.ObservationBlockVersions = Frame.ObservationBlockVersions;
    _CatalogFrame.ObservationRevision = Frame.ObservationRevision;
    _CatalogFrame.ObservationSystems = Frame.ObservationSystems;
    _CatalogFrame.Motions = Frame.Motions;
    _CatalogFrame.MotionVersions = Frame.MotionVersions;
    _CatalogFrame.MotionRevision = Frame.MotionRevision;
    if (_CatalogFrame.JointMotions != Frame.JointMotions)
    {
        _WorldFarValid = false;
    }
    _CatalogFrame.JointMotions = Frame.JointMotions;
    _CatalogFrame.JointSystems = Frame.JointSystems;
    _CatalogFrame.MotionUnitMeters = Frame.MotionUnitMeters;
    _CatalogFrame.JointReferences = Frame.JointReferences;
    _CatalogFrame.MotionSystems = Frame.MotionSystems;
    _CatalogFrame.JointVersions = Frame.JointVersions;
    _CatalogFrame.MotionWorldlines = Frame.MotionWorldlines;
    _CatalogFrame.JointMotionsReady = Frame.JointMotionsReady;
    _CatalogFrame.Pages = Frame.Pages;
    _CatalogFrame.UnresolvedPages = Frame.UnresolvedPages;
    _CatalogFrame.Photometry = Frame.Photometry;
    _CatalogFrame.Options = Frame.Options;
    _CatalogFrame.StarCount = Frame.StarCount;
    _CatalogFrame.Transparent = Frame.Transparent;
    _CatalogFrame.Sky = Frame.Sky;
    _CatalogFrame.SkyOrigin = Frame.SkyOrigin;
    _CatalogFrame.SkyOwner = Frame.SkyOwner;
    _CatalogFrame.Surfaces = Frame.Surfaces;
    _CatalogFrame.Planets = Frame.Planets;
    _PotentialPlanetReceivers = Frame.PlanetCandidates;
    _CatalogFrame.PlanetFarReceivers = Frame.PlanetFarReceivers;
    _CatalogFrame.PlanetFrames = Frame.PlanetFrames;
    _CatalogFrame.PlanetPositions = Frame.PlanetPositions;
    _CatalogFrame.SystemPhotometries = Frame.SystemPhotometries;
    _CatalogFrame.Materials = Frame.Materials;
    _CatalogFrame.MaximumDiskRadius = Frame.MaximumDiskRadius;
    _CatalogFrame.HoleCounts = Frame.HoleCounts;
    _FrameCatalogStars = Frame.Holes;
    _CatalogPayloads.resize(Frame.Pages.size());
    for (std::size_t I = 0; I < Frame.Pages.size(); ++I)
        if (Frame.Pages[I].Range.z == 0) std::vector<World::FCatalogResidentGpu>().swap(_CatalogPayloads[I]);
    for (const auto& Upload : Frame.Uploads) _CatalogPayloads[Upload.Page] = Upload.Stars;
    for (const auto& [Index, Radiance] : Frame.EmissionUpdates)
    {
        auto& Page = _CatalogPayloads[Index / 257u];
        if (!Page.empty()) Page[Index % 257u].Star.RadianceTemperature
            = glm::vec4(Radiance, Page[Index % 257u].Star.RadianceTemperature.w);
    }

}

void FBlackHoleRenderer::ResizeMotionRequests(std::uint32_t Capacity)
{
    if (MotionRequestBuffer) _VulkanContext->WaitIdle();
    auto Bytes = (std::size_t(Capacity) + 1) * sizeof(glm::uvec4);
    if (Bytes > _VulkanContext->GetPhysicalDeviceProperties().limits.maxStorageBufferRange)
        throw std::runtime_error("Motion request buffer exceeds device storage range");
    MotionRequestBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(Bytes,
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc
            | vk::BufferUsageFlagBits::eTransferDst);
    _MotionRequestCapacity = Capacity;
    _MotionReadbackPending.fill(false);
    for (std::uint32_t Frame = 0; Frame < Config::Graphics::kMaxFrameInFlight; ++Frame)
    {
        // GPU 写入后由 CPU 扫描；上传用的可见内存可能无 CPU 缓存，不能复用其选择策略。
        VmaAllocationCreateInfo Readback{};
        Readback.usage = VMA_MEMORY_USAGE_AUTO_PREFER_HOST;
        Readback.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_RANDOM_BIT;
        Readback.requiredFlags = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
        Readback.preferredFlags = VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
        MotionReadbacks[Frame] = std::make_unique<Grt::FStagingBuffer>(Readback,
            vk::BufferCreateInfo({}, Bytes, vk::BufferUsageFlagBits::eTransferDst));
        MotionReadbacks[Frame]->GetMemory().SetPersistentMapping(true);
        void* Data = nullptr;
        if (MotionReadbacks[Frame]->GetMemory().MapMemoryForFetch(0, Bytes, Data) != vk::Result::eSuccess)
            throw std::runtime_error("Failed to map motion feedback");
        BindCatalogBuffer(Frame, 32, *MotionRequestBuffer);
    }

}

void FBlackHoleRenderer::ResetMotionRequests(vk::CommandBuffer Commands)
{
    vk::MemoryBarrier2 Reset(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reset));
    Commands.fillBuffer(*MotionRequestBuffer->GetBuffer(), 0, VK_WHOLE_SIZE, 0);
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
}

void FBlackHoleRenderer::RecordMotionRequests(vk::CommandBuffer Commands)
{
    if (!_WorldSceneActive || !_CatalogFrame.ObservationSystems) return;
    auto Bytes = (std::size_t(_MotionRequestCapacity) + 1) * sizeof(glm::uvec4);
    vk::MemoryBarrier2 Read(vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
    Commands.copyBuffer(*MotionRequestBuffer->GetBuffer(), *MotionReadbacks[CurrentFrame]->GetBuffer(),
        vk::BufferCopy(0, 0, Bytes));
    vk::MemoryBarrier2 Host(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eHost, vk::AccessFlagBits2::eHostRead);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Host));
    _MotionRequestSystems[CurrentFrame] = _CatalogFrame.JointSystems;
    _MotionRequestUnits[CurrentFrame] = _CatalogFrame.MotionUnitMeters;
    _MotionRequestReferences[CurrentFrame] = _CatalogFrame.JointReferences;
    _ObservationRequestSystems[CurrentFrame] = _CatalogFrame.ObservationSystems;
    _MotionRequestGenerations[CurrentFrame] = _CatalogFrame.Generation;
    _MotionRequestVersions[CurrentFrame] = _CatalogFrame.JointVersions;
    _MotionRequestPackets[CurrentFrame] = _CatalogFrame.JointMotions;
    _MotionReadbackPending[CurrentFrame] = true;
}

void FBlackHoleRenderer::ReadMotionRequests(std::uint32_t Frame)
{
    if (!_MotionReadbackPending[Frame]) return;
    _MotionReadbackPending[Frame] = false;
    // 调用者已经等待该帧 fence；一致且有 CPU 缓存的读回区可直接读取。
    const auto* Data = static_cast<const std::byte*>(MotionReadbacks[Frame]->GetMemory().GetMappedDataMemory());
    glm::uvec4 Status;
    std::memcpy(&Status, Data, sizeof(Status));
    _ObservationQueries.clear();
    ++_MotionFeedbackSerial;
    std::erase_if(_JointMotionQueries, [&](const auto& Query) {
        return _MotionFeedbackSerial - _JointMotionLastUsed.at(Query.System) > 120;
    });
    std::erase_if(_JointMotionLastUsed, [&](const auto& Item) { return _MotionFeedbackSerial - Item.second > 120; });
    bool PreviouslyComplete = _LastMotionFrameComplete;
    _LastMotionFrameComplete = Status.x == 0;
    static const bool Profile = std::getenv("NPGS_WORLD_PROFILE") != nullptr;
    if (_LastMotionFrameComplete && Status.w == 0u)
    {
        if (Profile && !PreviouslyComplete) std::cout << "MOTION_PROFILE complete=1" << std::endl;
        return;
    }
    struct FRequest
    {
        std::uint64_t Identity;
        glm::uvec2 Range;
    };
    static_assert(sizeof(FRequest) == 16);
    std::span<const FRequest> Requests(reinterpret_cast<const FRequest*>(Data + sizeof(Status)),
        _MotionRequestCapacity);
    static bool MotionProbeWritten = false;
    if (const char* Probe = std::getenv("NPGS_MOTION_PROBE"); Probe && !MotionProbeWritten && _MotionFeedbackSerial >= 4)
    {
        MotionProbeWritten = true;
        auto Path = std::filesystem::path(Probe);
        std::filesystem::create_directories(Path);
        std::ofstream(Path / "requests.bin", std::ios::binary).write(
            reinterpret_cast<const char*>(Requests.data()), Requests.size() * sizeof(FRequest));
        const auto& Packets = *_MotionRequestPackets[Frame];
        std::ofstream(Path / "packets.bin", std::ios::binary).write(
            reinterpret_cast<const char*>(Packets.data()), Packets.size() * sizeof(Packets[0]));
        auto& Command = _VulkanContext->GetTransferCommandBuffer();
        vk::MemoryBarrier2 Read(vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead);
        auto Dump = [&](auto& Buffer, std::size_t Size, const char* Name) {
            if (!Size) return;
            Grt::FStagingBuffer Stage(Size);
            Command.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
            Command->pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Read));
            Command->copyBuffer(*Buffer->GetBuffer(), *Stage.GetBuffer(), vk::BufferCopy(0, 0, Size));
            Command.End();
            _VulkanContext->ExecuteGraphicsCommands(Command);
            std::vector<char> Contents(Size);
            Stage.FetchBufferData(0, 0, Size, Contents.data());
            std::ofstream(Path / Name, std::ios::binary).write(Contents.data(), Contents.size());
        };
        Dump(ConicWorldlineBuffers[Frame], _WorldlineResidency[Frame].Words() * sizeof(glm::vec4), "worldlines.bin");
        Dump(JointMotionBuffers[Frame], Packets.size() * sizeof(Packets[0]), "gpu-packets.bin");
    }
    const auto* Systems = _MotionRequestSystems[Frame].get();
    const auto* ObservationSystems = _ObservationRequestSystems[Frame].get();
    _ObservationQueries.clear();
    double TimeUnit = _MotionRequestUnits[Frame] / 299792458.0;
    auto Decode = [&](std::uint32_t Ordered) {
        auto Bits = (Ordered & 0x80000000u) ? Ordered ^ 0x80000000u : ~Ordered;
        return double(std::bit_cast<float>(Bits)) * TimeUnit;
    };
    std::vector<World::FCatalogJointQuery> Queries;
    std::unordered_set<std::uint32_t> ChangedSystems;
    for (const auto& Request : Requests)
    {
        if (Request.Identity == 0) continue;
        auto Key = std::uint32_t(Request.Identity >> 16);
        auto Kind = std::uint32_t(Request.Identity & 7u);
        if ((Kind == 2u || Kind == 3u) && ObservationSystems && Key < ObservationSystems->size()
            && _MotionRequestGenerations[Frame] == _CatalogFrame.Generation)
            _ObservationQueries.push_back({(*ObservationSystems)[Key], Key});
        if ((Kind != 1u && Kind != 4u) || !Systems || Key == 0 || Key > Systems->size()) continue;
        auto Id = (*Systems)[Key - 1];
        double Begin = Decode(~Request.Range.x), End = Decode(Request.Range.y);
        if (Profile)
            std::cout << "MOTION_PROFILE complete=" << _LastMotionFrameComplete
                << " kind=" << (Kind == 4u ? "usage" : "missing")
                << " system=" << Id << " begin_s=" << Begin
                << " end_s=" << End << " overflow=" << Status.y << std::endl;
        Queries.push_back({Id, Begin, End, (*_MotionRequestReferences[Frame])[Key - 1],
            _MotionRequestGenerations[Frame], (*_MotionRequestVersions[Frame])[Key - 1],
            _MotionRequestPackets[Frame] && (*_MotionRequestPackets[Frame])[Key - 1].UnitScale > 0.0f});
        ChangedSystems.insert(Id);
        _JointMotionLastUsed[Id] = _MotionFeedbackSerial;
    }
    // 同一反馈帧保留互不相交的窗口；新工作集替换该系统之前的缺失请求。
    std::erase_if(_JointMotionQueries, [&](const auto& Query) { return ChangedSystems.contains(Query.System); });
    _JointMotionQueries.insert(_JointMotionQueries.end(), Queries.begin(), Queries.end());
    std::sort(_ObservationQueries.begin(), _ObservationQueries.end(),
        [](const auto& A, const auto& B) { return A.Slot < B.Slot; });
    _ObservationQueries.erase(std::unique(_ObservationQueries.begin(), _ObservationQueries.end()), _ObservationQueries.end());
    if (Profile && Status.y)
        std::cout << "MOTION_PROFILE capacity=" << _MotionRequestCapacity
            << " overflow=1 observation_requests=" << _ObservationQueries.size() << std::endl;
    // 缺失反馈只请求后台补齐，不阻断场景提交。
    if (Status.z) std::cerr << "MOTION_REQUEST non_finite_event=1" << std::endl;
    if (Status.y) ResizeMotionRequests(2 * _MotionRequestCapacity);
}

bool FBlackHoleRenderer::IsWorldSkyReady() const
{
    if (!_WorldSceneActive) return true;
    // 数值运动缺包由GPU反馈并暂缓最终提交；不能在试算前阻断请求产生。
    if (!_CatalogFrame.Sky) return true;
    const auto& Sky = *_CatalogFrame.Sky;
    // 上传仍使用旧版本时也必须遵守目录的重建界限，不能将跨地点旧树送入像素查询。
    return Sky.Owner == _CatalogFrame.SkyOwner
        && glm::length(Sky.Origin.RelativeTo(_CatalogFrame.SkyOrigin)) <= Sky.DirectionIndexTravelBudget();
}

void FBlackHoleRenderer::BindCatalogBuffer(std::uint32_t Frame, std::uint32_t Binding,
    Grt::FDeviceLocalBuffer& Buffer)
{
    auto Bind = [&](Art::FShader* Shader) {
        if (Shader->HasDescriptorBinding(0, Binding))
            Shader->WriteDynamicDescriptors(0, Binding, Frame, vk::DescriptorType::eStorageBuffer,
                std::vector<vk::DescriptorBufferInfo>{{*Buffer.GetBuffer(), 0, VK_WHOLE_SIZE}});
    };
    for (auto* Shader : CatalogComputeShaders) Bind(Shader);
    for (auto* Shader : WorldTransportShaders) Bind(Shader);
    for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader,
        CatalogRasterShader, StarRasterShader, StarDepthShader, StarGateDepthShader}) Bind(Shader);
}

bool FBlackHoleRenderer::EnsureCatalogBuffer(std::uint32_t Binding, std::size_t Required,
    std::vector<std::unique_ptr<Grt::FDeviceLocalBuffer>>& Buffers, vk::BufferUsageFlags ExtraUsage, bool ReclaimExcess)
{
    auto& Bytes = _CatalogBufferBytes[CurrentFrame][Binding];
    bool PlanetWorkspace = Binding == 35 || Binding == 45 || Binding == 46
        || Binding == 47 || Binding == 48 || Binding == 51 || Binding == 61 || Binding == 62;
    auto ReclaimMinimum = PlanetWorkspace ? 1024 * 1024 : 128 * 1024 * 1024;
    bool Shrink = ReclaimExcess && Bytes > std::max<std::size_t>(ReclaimMinimum, 4 * Required);
    if (Required <= Bytes && !Shrink) return false;
    auto Limit = std::size_t(_VulkanContext->GetPhysicalDeviceProperties().limits.maxStorageBufferRange);
    if (Required > Limit)
        throw std::length_error("Catalog partition exceeds the device storage-buffer range");
    auto Capacity = std::min(Limit, Shrink ? std::max<std::size_t>(Required, 4096) : std::max(Required, Bytes + Bytes / 2));
    // 少量行星追加不能让整份天空/运动表仅因多出几行就重新分配。
    if (Binding == 10 || Binding == 11 || Binding == 12 || Binding == 17)
        Capacity = std::min(Limit, (Capacity / 65536 + 2) * 65536);
    auto AllocateStarted = std::chrono::steady_clock::now();
    bool HostWrites = Binding != 5 && Binding != 8 && Binding != 12 && !PlanetWorkspace;
    auto Buffer = MakeCatalogBuffer(Capacity,
        vk::BufferUsageFlagBits::eStorageBuffer | ExtraUsage, HostWrites);
    if (HostWrites) Buffer->EnablePersistentMapping();
    // 调用处已等待本帧 fence；其他帧仍使用各自的缓冲与描述符。
    BindCatalogBuffer(CurrentFrame, Binding, *Buffer);
    Buffers[CurrentFrame] = std::move(Buffer);
    Bytes = Capacity;
    if (std::getenv("NPGS_FRAME_PROFILE"))
        std::cout << "BUFFER_PROFILE binding=" << Binding << " bytes=" << Bytes
            << " allocate_ms=" << std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - AllocateStarted).count() << std::endl;
    return true;
}

void FBlackHoleRenderer::PrepareWorldSkyUpload()
{
    const auto Requested = _CatalogFrame.Sky;
    if (!Requested) return;
    auto& Uploaded = _SkyUploaded[CurrentFrame];
    _SkyCopyNodes.clear();
    _SkyCopySources.clear();
    auto NodeBytes = 64 + Requested->Nodes.size() * sizeof(World::FCatalogSkyNodeGpu);
    auto SourceBytes = 32 + Requested->Grid.size() * sizeof(std::uint32_t)
        + Requested->Sources.size() * sizeof(World::FCatalogResidentGpu);
    auto Reserve = [&](FSkyUpload& Upload) {
        auto Allocate = [&](auto& Buffer, std::size_t& Capacity, std::size_t Required) {
            if (Buffer && Buffer.use_count() == 1 && Capacity >= Required) return;
            auto Limit = std::size_t(_VulkanContext->GetPhysicalDeviceProperties().limits.maxStorageBufferRange);
            if (Required > Limit) throw std::length_error("Sky partition exceeds the device storage-buffer range");
            Capacity = std::min(Limit, (Required / 65536 + 2) * 65536);
            // 上传源只供传输读取，放在可顺序写入的主机内存，不占一份常驻天空显存。
            VmaAllocationCreateInfo Memory{};
            Memory.usage = VMA_MEMORY_USAGE_AUTO_PREFER_HOST;
            Memory.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT;
            Buffer = std::make_shared<Grt::FDeviceLocalBuffer>(Memory,
                vk::BufferCreateInfo({}, Capacity, vk::BufferUsageFlagBits::eTransferSrc));
            Buffer->EnablePersistentMapping();
        };
        Allocate(Upload.Nodes, Upload.NodeCapacity, NodeBytes);
        Allocate(Upload.Sources, Upload.SourceCapacity, SourceBytes);
    };
    if (!Uploaded && !_SkyReadyUpload.Nodes) Reserve(_SkyReadyUpload);
    if (_SkyUpload.Sky && _SkyUpload.Sky != Requested)
    {
        _SkyUpload.Sky.reset();
        _SkyUpload.CopiedBytes = 0;
    }
    if (!_SkyUpload.Sky && Uploaded && Uploaded != Requested && _SkyReadyUpload.Sky != Requested)
    {
        if (!_SkyUpload.Nodes) _SkyUpload = std::move(_SkyReadyUpload);
        _SkyReadyUpload = {};
        Reserve(_SkyUpload); // 在途帧仍持有源时另分配，绝不覆写正在传输的上传包。
        _SkyUpload.Sky = Requested;
        _SkyUpload.Version = Requested->Version;
        _SkyUpload.CopiedBytes = 0;
        _SkyUpload.NodeBytes = NodeBytes;
        _SkyUpload.SourceBytes = SourceBytes;
    }
    if (const auto& Sky = _SkyUpload.Sky)
    {
        const std::array<std::size_t, 3> Sizes{Sky->Nodes.size() * sizeof(World::FCatalogSkyNodeGpu),
            Sky->Grid.size() * sizeof(std::uint32_t), Sky->Sources.size() * sizeof(World::FCatalogResidentGpu)};
        const std::array<const void*, 3> Data{Sky->Nodes.data(), Sky->Grid.data(), Sky->Sources.data()};
        const std::array<std::size_t, 3> Offsets{64, 32, 32 + Sizes[1]};
        std::size_t Total = Sizes[0] + Sizes[1] + Sizes[2];
        const auto Started = std::chrono::steady_clock::now();
        constexpr std::size_t ChunkBytes = 1024 * 1024;
        for (unsigned Chunk = 0; Chunk < 8 && _SkyUpload.CopiedBytes < Total; ++Chunk)
        {
            auto Offset = _SkyUpload.CopiedBytes;
            std::size_t Section = 0;
            while (Offset >= Sizes[Section]) Offset -= Sizes[Section++];
            auto Count = std::min(ChunkBytes, Sizes[Section] - Offset);
            auto* Buffer = Section == 0 ? _SkyUpload.Nodes.get() : _SkyUpload.Sources.get();
            Buffer->CopyData(0, Offsets[Section] + Offset, Count,
                static_cast<const std::byte*>(Data[Section]) + Offset);
            _SkyUpload.CopiedBytes += Count;
            if (std::chrono::steady_clock::now() - Started >= std::chrono::microseconds(500)) break;
        }
        if (_SkyUpload.CopiedBytes == Total)
        {
            // 同一上传包供所有帧槽消费；下一帧不再退回尚未上传的旧天空。
            _SkyReadyUpload = std::move(_SkyUpload);
            _SkyUpload = {};
        }
    }
    if (Uploaded != Requested && _SkyReadyUpload.Sky == Requested)
    {
        EnsureCatalogBuffer(10, _SkyReadyUpload.NodeBytes, SkyNodeBuffers, vk::BufferUsageFlagBits::eTransferDst);
        EnsureCatalogBuffer(11, _SkyReadyUpload.SourceBytes, SkySourceBuffers, vk::BufferUsageFlagBits::eTransferDst);
        _SkyCopies[CurrentFrame] = _SkyReadyUpload;
        _SkyCopyPending[CurrentFrame] = true;
        Uploaded = Requested;
        _SkyVersions[CurrentFrame] = _SkyReadyUpload.Version;
        _SkyBoundsRebuild[CurrentFrame] = true;
        SkySourceBuffers[CurrentFrame]->CopyData(0, 0, sizeof(Requested->GridLimits), Requested->GridLimits.data());
    }
    if (Uploaded) _CatalogFrame.Sky = Uploaded;
}

void FBlackHoleRenderer::RecordWorldSkyUpload(vk::CommandBuffer Commands)
{
    if (!_SkyCopyPending[CurrentFrame]) return;
    const auto& Copy = _SkyCopies[CurrentFrame];
    auto Nodes = *SkyNodeBuffers[CurrentFrame]->GetBuffer();
    auto Sources = *SkySourceBuffers[CurrentFrame]->GetBuffer();
    // 头部属于当前帧；只复制不可变的几何/源记录，再补齐上传期间发生的物理更新。
    Commands.copyBuffer(*Copy.Nodes->GetBuffer(), Nodes, vk::BufferCopy(64, 64, Copy.NodeBytes - 64));
    Commands.copyBuffer(*Copy.Sources->GetBuffer(), Sources, vk::BufferCopy(32, 32, Copy.SourceBytes - 32));
    if (!_SkyCopyNodes.empty() || !_SkyCopySources.empty())
    {
        vk::MemoryBarrier2 Patch(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
        Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Patch));
        for (auto Index : _SkyCopyNodes)
            Commands.updateBuffer(Nodes, 64 + Index * sizeof(World::FCatalogSkyNodeGpu),
                sizeof(World::FCatalogSkyNodeGpu), &Copy.Sky->Nodes[Index]);
        for (auto Index : _SkyCopySources)
            Commands.updateBuffer(Sources, 32 + Copy.Sky->Grid.size() * sizeof(std::uint32_t)
                + Index * sizeof(World::FCatalogResidentGpu), sizeof(World::FCatalogResidentGpu), &Copy.Sky->Sources[Index]);
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eShaderRead);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    _SkyCopyPending[CurrentFrame] = false;
}

std::vector<std::uint32_t> FBlackHoleRenderer::PrepareWorldTransportMask(const World::FWorldSceneGpu& Scene)
{
    auto VisibleScene = World::SceneParameterCast<double>(Scene);
    for (int Index = 0; Index < World::MaximumResidentDomains; ++Index)
    {
        auto& Object = VisibleScene.Domains[Index];
        if (Object.Motion == World::EDomainMotion::Binary || Object.Motion == World::EDomainMotion::BinaryMember) continue;
        auto Relative = (glm::dvec3(Object.Center) - glm::dvec3(Scene.CameraEvent)) + glm::dvec3(Object.CenterLow);
        if (_CatalogFrame.StarCount > 0 && Scene.CameraDomain != Index + 1
            && 12.56637061436 * Object.Mass < 0.1 * double(_CatalogFrame.Photometry.z) * glm::length(Relative))
            Object.Active = false;
    }
    _WorldTransportRegions = World::FindWorldTransportRegions(VisibleScene, &_CatalogFrame);
    if (!_FrameCatalogStars.empty())
    {
        const auto Parameters = World::SceneParameterCast<double>(Scene);
        for (const auto& Star : _FrameCatalogStars)
        {
            if ((int(Star.Properties.x) != 2 && int(Star.Properties.x) != 3) || Star.PositionRadius.w <= 0.0f
                || Star.ObjectId == _CatalogFrame.Options.y) continue;
            auto Bound = World::WorldCatalogDomainBounds(Parameters, Star, _CatalogFrame);
            if (6.28318530718 * Bound.GravityRadius < 0.1 * double(_CatalogFrame.Photometry.z)
                * std::max(0.0, glm::length(Bound.Center - glm::dvec3(Scene.CameraEvent)) - Bound.Radius)) continue;
            World::FScreenRegion Region;
            if (!World::FindWorldSphereRegion(Parameters, Bound.Center, Bound.Velocity, Bound.Radius, Region)) continue;
            _WorldTransportRegions.push_back(Region);
        }
    }
    auto Coverage = World::WorldTransportMask(_WorldTransportRegions, int(Scene.Resolution.x), int(Scene.Resolution.y));
    World::BatchWorldTransportRegions(_WorldTransportRegions, int(Scene.Resolution.x), int(Scene.Resolution.y));
    bool ProfileReference = _WorldTimingPool && std::getenv("NPGS_WORLD_PROFILE_COMPARE")
        && (_WorldTimingSerial % 2 == 1);
    if (_DemoBackground == 2 || Scene.OtherUniverse() || std::getenv("NPGS_WORLD_REFERENCE") || ProfileReference)
    {
        _WorldTransportRegions = {{0, 0, int(Scene.Resolution.x), int(Scene.Resolution.y)}};
        std::fill(Coverage.begin() + 4, Coverage.end(), ~0u);
    }
    return Coverage;
}

void FBlackHoleRenderer::PreparePlanetMaterialReceivers()
{
    auto& Receivers = _CatalogFrame.PlanetCandidates;
    Receivers = _PotentialPlanetReceivers;
    if (!_WorldTransportRegions.empty() || Receivers.empty()) return;

    // A straight unresolved planet only reads FarRadiance. Resolved catalog
    // planets leave the indirect surface draw and enter the transparent layers.
    std::vector<std::uint32_t> Drawn;
    Drawn.reserve(_CatalogFrame.Transparent.size() + _FrameWorldSurfaces.Count);
    for (const auto& Layer : _CatalogFrame.Transparent)
    {
        const auto Page = Layer.ResidentIndex / World::FCatalogResidency::SlotsPerPage;
        const auto Slot = Layer.ResidentIndex % World::FCatalogResidency::SlotsPerPage;
        if (Page >= _CatalogPayloads.size() || Slot >= _CatalogPayloads[Page].size()) continue;
        const auto& Star = _CatalogPayloads[Page][Slot].Star;
        if (int(Star.Properties.x) == int(World::EStellarAppearance::Planet) && Star.SurfaceIndex != 0u)
            Drawn.push_back(Star.SurfaceIndex - 1u);
    }
    for (int I = 0; I < _FrameWorldSurfaces.Count; ++I)
    {
        const auto& Surface = _FrameWorldSurfaces.Objects[I];
        if (Surface.Material == World::EFlatMaterial::DiffuseSurface && Surface.SurfaceIndex != 0u)
            Drawn.push_back(Surface.SurfaceIndex - 1u);
    }
    std::sort(Drawn.begin(), Drawn.end());
    std::erase_if(Receivers, [&](auto Index) { return !std::binary_search(Drawn.begin(), Drawn.end(), Index); });
}

void FBlackHoleRenderer::UploadWorldScene(const World::FWorldSceneGpu& Scene, const World::FWorldSurfacesGpu& Surfaces)
{
    static const bool Profile = std::getenv("NPGS_FRAME_PROFILE") != nullptr;
    auto Now = [&] { return Profile ? std::chrono::steady_clock::now() : std::chrono::steady_clock::time_point{}; };
    auto Started = Now();
    _WorldSceneActive = true;
    _FrameWorldScene = Scene;
    _FrameWorldSurfaces = Surfaces;
    auto Coverage = PrepareWorldTransportMask(Scene);
    PreparePlanetMaterialReceivers();
    // z 显式标明演示背景；物理目录与固定天空不共享位置或运动语义。
    glm::uvec4 Header(_DemoBackground == 2 || _CatalogFrame.StarCount > 0 ? 1 : 0,
        _CatalogFrame.StarCount, _DemoBackground, 0);
    CatalogNodeBuffers[CurrentFrame]->CopyData(0, 0, sizeof(Header), &Header);
    auto& Residency = _CatalogResidency[CurrentFrame];
    Residency.Update(_CatalogFrame.Pages.size(),
        [&](std::uint32_t Page) { return _CatalogFrame.Pages[Page].Range.z == 1; });
    _CatalogResidentSlots = static_cast<std::uint32_t>(Residency.Owners().size()) * World::FCatalogResidency::SlotsPerPage;
    auto SlotCount = std::max(1u, _CatalogResidentSlots + _CatalogFrame.UnresolvedSourceCount()
        + std::uint32_t(_CatalogFrame.SystemPhotometries.size()));
    EnsureCatalogBuffer(5, SlotCount * sizeof(World::FCatalogStarGpu), CatalogStarBuffers);
    EnsureCatalogBuffer(6, 64 + _CatalogFrame.Pages.size() * sizeof(World::FCatalogPageGpu), CatalogPageBuffers);
    auto& UploadedPages = _UnresolvedUploaded[CurrentFrame];
    if (EnsureCatalogBuffer(7, SlotCount * sizeof(World::FCatalogResidentGpu), CatalogResidentBuffers))
    {
        Residency.Invalidate();
        UploadedPages.clear();
    }
    if (_UnresolvedBase[CurrentFrame] != _CatalogResidentSlots)
    {
        UploadedPages.clear();
        _UnresolvedBase[CurrentFrame] = _CatalogResidentSlots;
    }
    if (EnsureCatalogBuffer(8, 64 + SlotCount * CatalogWorkStride, CatalogWorkBuffers,
        vk::BufferUsageFlagBits::eIndirectBuffer | vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc))
        _CatalogInitialized[CurrentFrame] = false;
    _CatalogGpuCapacity[CurrentFrame] = static_cast<std::uint32_t>((_CatalogBufferBytes[CurrentFrame][8] - 64) / CatalogWorkStride);
    if (_CatalogFrame.Motions && EnsureCatalogBuffer(17,
        _CatalogFrame.Motions->size() * sizeof(World::FCatalogMotionGpu), CatalogMotionBuffers))
        _MotionUploadedVersions[CurrentFrame].clear();
    for (std::uint32_t Slot = 0; Slot < Residency.Owners().size(); ++Slot)
    {
        auto PageIndex = Residency.Owners()[Slot];
        auto& Page = _CatalogFrame.Pages[PageIndex];
        Page.Range.x = Slot * World::FCatalogResidency::SlotsPerPage;
        auto& Version = Residency.Versions()[Slot];
        if (Version == Page.Range.w) continue;
        const auto& Payload = _CatalogPayloads[PageIndex];
        CatalogResidentBuffers[CurrentFrame]->CopyData(0, Page.Range.x * sizeof(World::FCatalogResidentGpu),
            Payload.size() * sizeof(World::FCatalogResidentGpu), Payload.data());
        Version = Page.Range.w;
    }
    std::uint32_t UnresolvedUploads = 0;
    const auto& Pages = _CatalogFrame.UnresolvedPages;
    UploadedPages.resize(Pages.size());
    for (std::size_t I = 0; I < Pages.size(); ++I)
    {
        const auto& Page = Pages[I];
        auto& Previous = UploadedPages[I];
        if (Previous.Sources == Page.Sources && Previous.Offset == Page.Offset) continue;
        auto Start = vk::DeviceSize(_CatalogResidentSlots + Page.Offset) * sizeof(World::FCatalogResidentGpu);
        CatalogResidentBuffers[CurrentFrame]->CopyData(0, Start,
            Page.Sources->size() * sizeof(World::FCatalogResidentGpu), Page.Sources->data());
        Previous = Page;
        UnresolvedUploads += static_cast<std::uint32_t>(Page.Sources->size());
    }
    auto& UploadedMaterials = _MaterialTables[CurrentFrame];
    const auto& Materials = _CatalogFrame.Materials;
    if (_MaterialCapacities[CurrentFrame] < Materials->Entries.size())
    {
        // 当前帧的 fence 已完成；只替换这一帧使用的材质表。
        auto Capacity = (Materials->Entries.size() + 255) / 256 * 256;
        auto Buffer = MakeCatalogBuffer(16 + Capacity * sizeof(World::FCatalogMaterialGpu),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Buffer->EnablePersistentMapping();
        auto Bind = [&](Art::FShader* Shader) {
            if (Shader->HasDescriptorBinding(0, 15))
                Shader->WriteDynamicDescriptors(0, 15, CurrentFrame, vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*Buffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
        };
        for (auto* Shader : CatalogComputeShaders) Bind(Shader);
        for (auto* Shader : WorldTransportShaders) Bind(Shader);
        for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader, StarRasterShader, StarDepthShader, StarGateDepthShader}) Bind(Shader);
        CatalogMaterialBuffers[CurrentFrame] = std::move(Buffer);
        _MaterialCapacities[CurrentFrame] = Capacity;
        UploadedMaterials.reset();
    }
    if (UploadedMaterials != Materials)
    {
        glm::vec4 MaterialHeader(_CatalogFrame.MaximumDiskRadius, float(_CatalogFrame.Options.w), 0.0f, 0.0f);
        CatalogMaterialBuffers[CurrentFrame]->CopyData(0, 0, sizeof(MaterialHeader), &MaterialHeader);
        auto Unchanged = [&](std::size_t Index) {
            return UploadedMaterials && UploadedMaterials->Generation == Materials->Generation
                && Index < UploadedMaterials->Versions.size()
                && UploadedMaterials->Versions[Index] == Materials->Versions[Index];
        };
        for (std::size_t Begin = 0; Begin < Materials->Entries.size();)
        {
            if (Unchanged(Begin))
            {
                ++Begin;
                continue;
            }
            auto End = Begin + 1;
            while (End < Materials->Entries.size() && !Unchanged(End)) ++End;
            CatalogMaterialBuffers[CurrentFrame]->CopyData(0, 16 + Begin * sizeof(World::FCatalogMaterialGpu),
                (End - Begin) * sizeof(World::FCatalogMaterialGpu), Materials->Entries.data() + Begin);
            Begin = End;
        }
        UploadedMaterials = Materials;
    }
    if (!_CatalogFrame.SystemPhotometries.empty())
    {
        auto Bytes = _CatalogFrame.SystemPhotometries.size() * sizeof(World::FCatalogSystemPhotometryGpu);
        EnsureCatalogBuffer(33, Bytes, SystemPhotometryBuffers);
        SystemPhotometryBuffers[CurrentFrame]->CopyData(0, 0, Bytes, _CatalogFrame.SystemPhotometries.data());
    }
    if (!_CatalogFrame.PlanetFrames.empty())
    {
        auto Bytes = _CatalogFrame.PlanetFrames.size() * sizeof(World::FPlanetFrameGpu);
        auto& Buffer = PlanetFrameBuffers[CurrentFrame];
        if (Bytes > _PlanetFrameBytes[CurrentFrame])
        {
            Buffer = MakeCatalogBuffer(Bytes, vk::BufferUsageFlagBits::eStorageBuffer);
            Buffer->EnablePersistentMapping();
            BindCatalogBuffer(CurrentFrame, 24, *Buffer);
            _PlanetFrameBytes[CurrentFrame] = Bytes;
            _PlanetFarStamps[CurrentFrame].Valid = false;
        }
        auto Allocate = [&](auto& LightBuffer, auto& Allocated, std::size_t Required, unsigned Binding) {
            bool Shrink = Allocated > std::max<std::size_t>(1024 * 1024, 4 * Required);
            if (Required <= Allocated && !Shrink) return;
            LightBuffer = MakeCatalogBuffer(Required,
                vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc, false);
            BindCatalogBuffer(CurrentFrame, Binding, *LightBuffer);
            Allocated = Required;
            _PlanetLightingStamps[CurrentFrame].Revision = 0;
            if (Binding == 25) _PlanetFarStamps[CurrentFrame].Valid = false;
        };
        bool NeedsPhotons = !_CatalogFrame.PlanetCandidates.empty() || !_CatalogFrame.PlanetFarReceivers.empty();
        std::size_t Sources = NeedsPhotons && _CatalogFrame.Sky ? _CatalogFrame.Sky->Sources.size() : 0;
        Allocate(PlanetPhotonBuffers[CurrentFrame], _PlanetPhotonBytes[CurrentFrame],
            32 + (std::max(std::size_t(1), Sources)
                * (4 + 4 * _CatalogFrame.PlanetCandidates.size())
                + 4 * 24576u * _CatalogFrame.PlanetCandidates.size()
                + (1 + _CatalogFrame.PlanetFarReceivers.size()) * ((Sources + 255u) / 256u)) * sizeof(glm::vec4), 25);
        EnsureCatalogBuffer(35, 16 + (_CatalogFrame.PlanetCandidates.empty() ? 0 : 64 * Sources), PlanetReflectionBuffers,
            vk::BufferUsageFlagBits::eIndirectBuffer | vk::BufferUsageFlagBits::eTransferDst, true);
        bool NeedsOcean = false;
        for (auto Index : _CatalogFrame.PlanetCandidates)
            if (World::PlanetHasWaterReflection(_CatalogFrame.Planets->Entries[Index]))
            {
                NeedsOcean = true;
                break;
            }
        EnsureCatalogBuffer(51, NeedsOcean ? 64u+128u*8u+512u*64u*8u*32u : 64u,
            PlanetOceanWorkBuffers, vk::BufferUsageFlagBits::eIndirectBuffer, true);
        const std::size_t Candidates = _CatalogFrame.PlanetCandidates.size();
        auto WorkspaceBytes = [Candidates](std::size_t Stride) {
            return std::max(sizeof(glm::vec4), Candidates * Stride);
        };
        EnsureCatalogBuffer(45, WorkspaceBytes(64*64*sizeof(glm::vec4)),
            PlanetGroundBoundBuffers,vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc,true);
        if (EnsureCatalogBuffer(46, WorkspaceBytes(512*128*2*sizeof(glm::vec4)),
            PlanetSkySlopeBuffers,vk::BufferUsageFlagBits::eTransferDst,true))
            _PlanetSkyStamps[CurrentFrame].Revision=0;
        EnsureCatalogBuffer(47, WorkspaceBytes(World::PlanetSkyChangeStride*sizeof(std::uint32_t)),
            PlanetSkyChangeBuffers,vk::BufferUsageFlagBits::eTransferSrc,true);
        if(EnsureCatalogBuffer(48, WorkspaceBytes(512*128*6*sizeof(glm::vec4)),
            PlanetSkyLinearBuffers,vk::BufferUsageFlagBits::eTransferSrc,true))
            _PlanetSkyStamps[CurrentFrame].Revision=0;
        Allocate(PlanetSkyBuffers[CurrentFrame], _PlanetSkyBytes[CurrentFrame], WorkspaceBytes(PlanetSkyBytes), 27);
        Allocate(PlanetLightBuffers[CurrentFrame], _PlanetLightBytes[CurrentFrame],
            WorkspaceBytes((PlanetLightMinimumStride + 1 + 4 * World::PlanetAnalyticCapacity) * sizeof(glm::vec4)), 26);
        // Upload after motion versions and the actual sky packet have been resolved.
    }
    if (const auto& Table = _CatalogFrame.Planets)
    {
        // PublishPlanet appends the same change after writing all three material records.
        // Each in-flight frame already owns a cursor for this journal.
        const std::size_t CloudStride = sizeof(Table->Clouds[0]);
        const std::size_t EmissionStride = sizeof(Table->Emission[0]);
        const bool NewCloud = EnsureCatalogBuffer(52, Table->Clouds.size() * CloudStride,
            PlanetCloudBuffers, vk::BufferUsageFlagBits::eTransferSrc);
        const bool NewEmission = EnsureCatalogBuffer(54, Table->Emission.size() * EmissionStride, PlanetEmissionBuffers);
        if (NewCloud || NewEmission || _PlanetCounts[CurrentFrame] != Table->Entries.size())
        {
            if (!Table->Entries.empty())
            {
                if (_CloudShapeState == ECloudShapeState::Unrequested && std::any_of(Table->Entries.begin(), Table->Entries.end(),
                    [](const auto& Planet) { return Planet.State.w != 0; }))
                    _CloudShapeState = ECloudShapeState::Requested;
                PlanetCloudBuffers[CurrentFrame]->CopyData(0, 0, Table->Clouds.size() * CloudStride, Table->Clouds.data());
                PlanetEmissionBuffers[CurrentFrame]->CopyData(0, 0, Table->Emission.size() * EmissionStride, Table->Emission.data());
            }
        }
        else
        {
            for (auto Change = _PlanetChanges[CurrentFrame]; Change < Table->Changes.size(); ++Change)
            {
                const auto Index = Table->Changes[Change];
                if (_CloudShapeState == ECloudShapeState::Unrequested && Table->Entries[Index].State.w != 0)
                    _CloudShapeState = ECloudShapeState::Requested;
                PlanetCloudBuffers[CurrentFrame]->CopyData(0, Index * CloudStride, CloudStride, &Table->Clouds[Index]);
                PlanetEmissionBuffers[CurrentFrame]->CopyData(0, Index * EmissionStride, EmissionStride, &Table->Emission[Index]);
            }
        }
        std::set<std::uint32_t> Models;
        for (auto Index : _CatalogFrame.PlanetCandidates)
            for (const auto& Layer : Table->Clouds[Index])
                if (Layer.Shape.z > 0.0f) Models.insert(Layer.State.y);
        auto Mapping = _PlanetFiniteCache.Prepare(Table->Droplets, Models);
        auto& DropletCount = _PlanetDropletCounts[CurrentFrame];
        auto& FiniteVersions = _PlanetFiniteVersions[CurrentFrame];
        auto& PreviousMapping = _PlanetFiniteMappings[CurrentFrame];
        std::size_t Values = Table->Droplets.Values.size();
        std::size_t Total = Values + _PlanetFiniteCache.Slots.size() * World::PlanetFiniteRecordStride;
        if (EnsureCatalogBuffer(53, Total * sizeof(glm::vec4), PlanetDropletBuffers, vk::BufferUsageFlagBits::eTransferSrc))
        {
            DropletCount = 0;
            FiniteVersions.clear();
            PreviousMapping.clear();
        }
        bool Moved = DropletCount != Values;
        auto& DropletBuffer = PlanetDropletBuffers[CurrentFrame];
        if (Values > DropletCount)
            DropletBuffer->CopyData(0, DropletCount * sizeof(glm::vec4),
                (Values - DropletCount) * sizeof(glm::vec4), Table->Droplets.Values.data() + DropletCount);
        DropletCount = Values;
        // Only this frame's derived header contains a resident response offset.
        // Catalog optical records remain immutable and independent of visibility.
        auto WriteOffset = [&](std::uint32_t Model, std::uint32_t Offset) {
            DropletBuffer->CopyData(0, (Model * World::PlanetDropletStride + 1) * sizeof(glm::vec4)
                + 3 * sizeof(float), sizeof(Offset), &Offset);
        };
        for (auto [Model, Slot] : PreviousMapping)
            if (!Mapping.contains(Model)) WriteOffset(Model, 0);
        for (auto [Model, Slot] : Mapping)
            if (Moved || !PreviousMapping.contains(Model) || PreviousMapping.at(Model) != Slot)
                WriteOffset(Model, std::uint32_t(Values + Slot * World::PlanetFiniteRecordStride));
        PreviousMapping = std::move(Mapping);
        FiniteVersions.resize(_PlanetFiniteCache.Slots.size());
        for (std::size_t I = 0; I < _PlanetFiniteCache.Slots.size(); ++I)
        {
            const auto& Slot = _PlanetFiniteCache.Slots[I];
            if (!Slot.Values.empty() && (Moved || FiniteVersions[I] != Slot.Version))
                DropletBuffer->CopyData(0, (Values + I * World::PlanetFiniteRecordStride) * sizeof(glm::vec4),
                    Slot.Values.size() * sizeof(glm::vec4), Slot.Values.data());
            FiniteVersions[I] = Slot.Version;
        }
        auto& Buffer = PlanetBuffers[CurrentFrame];
        auto& Count = _PlanetCounts[CurrentFrame];
        auto& Change = _PlanetChanges[CurrentFrame];
        if (Count != Table->Entries.size())
        {
            Buffer = MakeCatalogBuffer(16
                + std::max(std::size_t(1), Table->Entries.size()) * sizeof(World::FPlanetGpu),
                vk::BufferUsageFlagBits::eStorageBuffer);
            Buffer->EnablePersistentMapping();
            glm::uvec4 Header(std::uint32_t(Table->Entries.size()), 0, 0, 0);
            Buffer->CopyData(0, 0, sizeof(Header), &Header);
            if (!Table->Entries.empty()) Buffer->CopyData(0, 16,
                Table->Entries.size() * sizeof(World::FPlanetGpu), Table->Entries.data());
            auto Bind = [&](Art::FShader* Shader) {
                if (Shader->HasDescriptorBinding(0, 22))
                    Shader->WriteDynamicDescriptors(0, 22, CurrentFrame, vk::DescriptorType::eStorageBuffer,
                        std::vector<vk::DescriptorBufferInfo>{{*Buffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
            };
            for (auto* Shader : CatalogComputeShaders) Bind(Shader);
            for (auto* Shader : WorldTransportShaders) Bind(Shader);
            for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader,
                StarRasterShader, StarDepthShader, StarGateDepthShader}) Bind(Shader);
            Count = Table->Entries.size();
            Change = Table->Changes.size();
        }
        for (; Change < Table->Changes.size(); ++Change)
        {
            auto Index = Table->Changes[Change];
            Buffer->CopyData(0, 16 + Index * sizeof(World::FPlanetGpu),
                sizeof(World::FPlanetGpu), &Table->Entries[Index]);
        }
    }
    if (const auto& Table = _CatalogFrame.Surfaces)
    {
        constexpr std::size_t HeaderBytes = sizeof(World::StarBlackbodyTable());
        auto& Buffer = StarSurfaceBuffers[CurrentFrame];
        auto& Count = _StarSurfaceCounts[CurrentFrame];
        auto& Change = _StarSurfaceChanges[CurrentFrame];
        if (Count != Table->Entries.size())
        {
            Buffer = MakeCatalogBuffer(HeaderBytes + std::max(std::size_t(1), Table->Entries.size()) * sizeof(World::FStarSurfaceGpu),
                vk::BufferUsageFlagBits::eStorageBuffer);
            Buffer->EnablePersistentMapping();
            Buffer->CopyData(0, 0, HeaderBytes, World::StarBlackbodyTable().data());
            if (!Table->Entries.empty()) Buffer->CopyData(0, HeaderBytes,
                Table->Entries.size() * sizeof(World::FStarSurfaceGpu), Table->Entries.data());
            auto Bind = [&](Art::FShader* Shader) {
                if (Shader->HasDescriptorBinding(0, 16))
                    Shader->WriteDynamicDescriptors(0, 16, CurrentFrame, vk::DescriptorType::eStorageBuffer,
                        std::vector<vk::DescriptorBufferInfo>{{*Buffer->GetBuffer(), 0, VK_WHOLE_SIZE}});
            };
            for (auto* Shader : CatalogComputeShaders) Bind(Shader);
            for (auto* Shader : WorldTransportShaders) Bind(Shader);
            for (auto* Shader : {WorldFlatShader, WorldSurfaceShader, WorldFarShader, CatalogRasterShader, StarRasterShader, StarDepthShader, StarGateDepthShader}) Bind(Shader);
            Count = Table->Entries.size();
            Change = Table->Changes.size();
        }
        for (; Change < Table->Changes.size(); ++Change)
        {
            auto Index = Table->Changes[Change];
            Buffer->CopyData(0, HeaderBytes + Index * sizeof(World::FStarSurfaceGpu), sizeof(World::FStarSurfaceGpu), &Table->Entries[Index]);
        }
    }
    PrepareWorldSkyUpload();
    if (const auto& Sky = _CatalogFrame.Sky)
    {
        auto& Version = _SkyVersions[CurrentFrame];
        if (!_SkyUploaded[CurrentFrame])
        {
            _SkyBoundsRebuild[CurrentFrame] = true;
            EnsureCatalogBuffer(10, 64 + Sky->Nodes.size() * sizeof(World::FCatalogSkyNodeGpu), SkyNodeBuffers,
                vk::BufferUsageFlagBits::eTransferDst);
            EnsureCatalogBuffer(11, 32 + Sky->Grid.size() * 4
                + Sky->Sources.size() * sizeof(World::FCatalogResidentGpu), SkySourceBuffers, vk::BufferUsageFlagBits::eTransferDst);
            SkyNodeBuffers[CurrentFrame]->CopyData(0, 64,
                Sky->Nodes.size() * sizeof(World::FCatalogSkyNodeGpu), Sky->Nodes.data());
            SkySourceBuffers[CurrentFrame]->CopyData(0, 0, sizeof(Sky->GridLimits), Sky->GridLimits.data());
            SkySourceBuffers[CurrentFrame]->CopyData(0, 32, Sky->Grid.size() * sizeof(std::uint32_t), Sky->Grid.data());
            SkySourceBuffers[CurrentFrame]->CopyData(0, 32 + Sky->Grid.size() * sizeof(std::uint32_t),
                Sky->Sources.size() * sizeof(World::FCatalogResidentGpu), Sky->Sources.data());
            _SkyUploaded[CurrentFrame] = Sky;
            Version = Sky->Version;
        }
        else if (Version != Sky->Version)
        {
            std::vector<std::uint32_t> Nodes, Sources;
            if (!Sky->Updates.empty() && Version + 1 >= Sky->Updates.front().Version)
            {
                for (const auto& Update : Sky->Updates)
                {
                    if (Update.Version <= Version) continue;
                    if (Update.Source != 0xffffffffu) Sources.push_back(Update.Source);
                    Nodes.insert(Nodes.end(), Update.Nodes.begin(), Update.Nodes.end());
                }
            }
            else
            {
                // 日志只用于加速；每条记录的最后修改版本保证任意慢帧都能追上。
                for (std::uint32_t I = 0; I < Sky->SourceVersions.size(); ++I)
                    if (Sky->SourceVersions[I] > Version) Sources.push_back(I);
                for (std::uint32_t I = 0; I < Sky->NodeVersions.size(); ++I)
                    if (Sky->NodeVersions[I] > Version) Nodes.push_back(I);
            }
            auto Unique = [](auto& Indices) {
                std::sort(Indices.begin(), Indices.end());
                Indices.erase(std::unique(Indices.begin(), Indices.end()), Indices.end());
            };
            Unique(Nodes);
            Unique(Sources);
            if (_SkyCopyPending[CurrentFrame])
            {
                _SkyCopyNodes = Nodes;
                _SkyCopySources = Sources;
            }
            auto& DirtyNodes = _SkyBoundsUpdates[CurrentFrame];
            DirtyNodes.insert(DirtyNodes.end(), Nodes.begin(), Nodes.end());
            for (auto Index : Nodes)
                SkyNodeBuffers[CurrentFrame]->CopyData(0, 64 + Index * sizeof(World::FCatalogSkyNodeGpu),
                    sizeof(World::FCatalogSkyNodeGpu), &Sky->Nodes[Index]);
            for (auto Index : Sources)
                SkySourceBuffers[CurrentFrame]->CopyData(0, 32 + Sky->Grid.size() * sizeof(std::uint32_t)
                    + Index * sizeof(World::FCatalogResidentGpu), sizeof(World::FCatalogResidentGpu), &Sky->Sources[Index]);
            SkySourceBuffers[CurrentFrame]->CopyData(0, 0, sizeof(Sky->GridLimits), Sky->GridLimits.data());
            Version = Sky->Version;
        }
        if (EnsureCatalogBuffer(12, Sky->Nodes.size() * 64ull, SkyLightBuffers))
            _SkyBoundsRebuild[CurrentFrame] = true;
        auto Relative = _DemoBackground == 2 ? glm::dvec3(0.0) : Sky->Origin.RelativeTo(_CatalogFrame.Camera);
        auto High = glm::vec3(Relative);
        float ContentNear = std::numeric_limits<float>::max(), ContentFar = 0.0f;
        glm::vec3 Anchor = glm::vec3(Relative * double(_CatalogFrame.Photometry.w));
        auto ContentExtent = [&](glm::vec3 Center, float Radius) {
            float Distance = glm::length(Center - Anchor);
            ContentNear = std::min(ContentNear, std::max(0.0f, Distance - Radius));
            ContentFar = std::max(ContentFar, Distance + Radius);
        };
        for (int I = 0; I < _FrameWorldSurfaces.Count; ++I)
            ContentExtent(glm::vec3(_FrameWorldSurfaces.Objects[I].Position), World::WorldSurfaceBound(_FrameWorldSurfaces.Objects[I]));
        struct alignas(16) FSkyHeader
        {
            glm::uvec4 Dimensions;
            glm::vec4 AnchorHigh;
            glm::vec3 AnchorLow;
            std::uint32_t Owner;
            glm::vec4 Sampling;
        } SkyHeader{glm::uvec4(Sky->OwnerRoot != 0xffffffffu ? Sky->OwnerRoot : Sky->Nodes.size(),
                Sky->HoleRoot, Sky->Sources.size(), Sky->OwnerRoot),
            glm::vec4(High, _CatalogFrame.Photometry.w), glm::vec3(Relative - glm::dvec3(High)), Sky->Owner,
            glm::vec4(std::getenv("NPGS_SKY_REFERENCE") ? 0.0f : 0.03125f,
                std::getenv("NPGS_SKY_QUERY_MODE") ? float(std::atoi(std::getenv("NPGS_SKY_QUERY_MODE"))) : 0.0f,
                ContentNear / _CatalogFrame.Photometry.w, ContentFar / _CatalogFrame.Photometry.w)};
        static_assert(sizeof(FSkyHeader) == 64 && offsetof(FSkyHeader, Owner) == 44);
        // 未就绪只提交空的远景查询集；已驻留物体、相机和后处理继续绘制。
        if (!IsWorldSkyReady())
        {
            SkyHeader.Dimensions = glm::uvec4(0u, 0u, 0u, ~0u);
            SkyHeader.Sampling.y = float(int(SkyHeader.Sampling.y) | 3);
        }
        SkyNodeBuffers[CurrentFrame]->CopyData(0, 0, sizeof(SkyHeader), &SkyHeader);
    }
    struct alignas(16) FHeader
    {
        glm::uvec4 Dimensions;
        glm::vec4 Photometry;
        glm::uvec4 Options;
        glm::vec4 IndexOffset;
    } CatalogHeader{glm::uvec4(_CatalogResidentSlots, _CatalogFrame.UnresolvedSourceCount(), _CatalogGpuCapacity[CurrentFrame], _CatalogFrame.SystemPhotometries.size()),
        _CatalogFrame.Photometry, _CatalogFrame.Options, glm::vec4(0.0f)};
    CatalogPageBuffers[CurrentFrame]->CopyData(0, 0, sizeof(CatalogHeader), &CatalogHeader);
    if (!_CatalogFrame.Pages.empty())
        CatalogPageBuffers[CurrentFrame]->CopyData(0, sizeof(CatalogHeader),
            _CatalogFrame.Pages.size() * sizeof(World::FCatalogPageGpu), _CatalogFrame.Pages.data());
    static const bool CompareMotionUploads = std::getenv("NPGS_MOTION_UPLOAD_COMPARE") != nullptr;
    static std::uint64_t UploadSerial = 0;
    constexpr std::size_t AlignedMotionBlock = 64 / std::gcd(std::size_t(64), sizeof(World::FCatalogMotionGpu));
    auto Serial = ++UploadSerial;
    auto MotionBlock = CompareMotionUploads && (Serial & 1) ? std::size_t(1) : AlignedMotionBlock;
    std::size_t MotionUploadBytes = 0, MotionUploadRuns = 0;
    auto BeforeMotions = Now();
    if (_CatalogFrame.Motions)
    {
        const auto& Motions = *_CatalogFrame.Motions;
        const auto& CurrentVersions = *_CatalogFrame.MotionVersions;
        auto& Versions = _MotionUploadedVersions[CurrentFrame];
        bool Published = Versions.size() != Motions.size()
            || _MotionUploadedRevisions[CurrentFrame] != _CatalogFrame.MotionRevision;
        Versions.resize(Motions.size(), 0);
        auto ScanCount = Published ? Motions.size() : std::min(MotionBlock, Motions.size());
        auto UploadBlocks = [&]<std::size_t Block>() {
            auto Changed = [&](std::size_t Begin) {
                if constexpr (Block == 1) return Versions[Begin] != CurrentVersions[Begin];
                else
                {
                    if (Motions.size() - Begin >= Block)
                        return std::memcmp(Versions.data() + Begin, CurrentVersions.data() + Begin,
                            Block * sizeof(std::uint32_t)) != 0;
                    return std::memcmp(Versions.data() + Begin, CurrentVersions.data() + Begin,
                        (Motions.size() - Begin) * sizeof(std::uint32_t)) != 0;
                }
            };
            // 对齐块的首尾落在64字节边界；只有公共行变化时，不扫描全部物理版本。
            for (std::size_t Begin = 0; Begin < ScanCount;)
            {
                if (!Changed(Begin)) { Begin += Block; continue; }
                auto End = std::min(Begin + Block, Motions.size());
                while (End < ScanCount && Changed(End))
                    End = std::min(End + Block, Motions.size());
                auto Bytes = (End - Begin) * sizeof(World::FCatalogMotionGpu);
                auto FirstOrbit = std::max(Begin, std::size_t(1));
                if (FirstOrbit < End && std::memcmp(Versions.data() + FirstOrbit,
                    CurrentVersions.data() + FirstOrbit, (End - FirstOrbit) * sizeof(std::uint32_t)) != 0)
                    ++_PlanetFarMotionRevisions[CurrentFrame];
                CatalogMotionBuffers[CurrentFrame]->CopyData(0, Begin * sizeof(World::FCatalogMotionGpu),
                    Bytes, Motions.data() + Begin);
                std::copy(CurrentVersions.begin() + Begin, CurrentVersions.begin() + End, Versions.begin() + Begin);
                if (Profile) { MotionUploadBytes += Bytes; ++MotionUploadRuns; }
                Begin = End;
            }
        };
        if (MotionBlock == 1) UploadBlocks.template operator()<1>();
        else UploadBlocks.template operator()<AlignedMotionBlock>();
        _MotionUploadedRevisions[CurrentFrame] = _CatalogFrame.MotionRevision;
    }
    if (_CatalogFrame.Observations && _ObservationUploadedRevisions[CurrentFrame] != _CatalogFrame.ObservationRevision)
    {
        const auto& Data = *_CatalogFrame.Observations;
        const auto& Current = *_CatalogFrame.ObservationVersions;
        const auto& Blocks = *_CatalogFrame.ObservationBlockVersions;
        auto& Versions = _ObservationUploadedVersions[CurrentFrame];
        auto& UploadedBlocks = _ObservationUploadedBlocks[CurrentFrame];
        if (EnsureCatalogBuffer(34, Data.size() * sizeof(World::FCatalogObservationGpu), CatalogObservationBuffers))
        {
            Versions.clear();
            UploadedBlocks.clear();
        }
        Versions.resize(Data.size(), 0);
        UploadedBlocks.resize(Blocks.size(), 0);
        bool Changed = false;
        // 未变化上下文 O(1) 跳过；变化时只扫描块版本及发生变化的块内行。
        for (std::size_t Block = 0; Block < Blocks.size(); ++Block)
        {
            if (UploadedBlocks[Block] == Blocks[Block]) continue;
            auto Limit = std::min(Data.size(), (Block + 1) * World::CatalogObservationBlockSize);
            for (auto Begin = Block * World::CatalogObservationBlockSize; Begin < Limit;)
            {
                if (Versions[Begin] == Current[Begin]) { ++Begin; continue; }
                auto End = Begin + 1;
                while (End < Limit && Versions[End] != Current[End]) ++End;
                CatalogObservationBuffers[CurrentFrame]->CopyData(0, Begin * sizeof(World::FCatalogObservationGpu),
                    (End - Begin) * sizeof(World::FCatalogObservationGpu), Data.data() + Begin);
                std::copy(Current.begin() + Begin, Current.begin() + End, Versions.begin() + Begin);
                Begin = End;
                Changed = true;
            }
            UploadedBlocks[Block] = Blocks[Block];
        }
        _ObservationUploadedRevisions[CurrentFrame] = _CatalogFrame.ObservationRevision;
        if (Changed)
        {
            ++_PlanetFarMotionRevisions[CurrentFrame];
            ++_PlanetLightRevision;
            _WorldFarValid = false;
        }
    }
    auto AfterMotions = Now();
    WorldSurfaceBuffers[CurrentFrame]->CopyData(0, 0, sizeof(Surfaces), &Surfaces);
    // 光路只看覆盖位图和代理截断。轨道线在同一缓冲的独立范围内读出实体深度。
    const bool OrbitDepth = std::any_of(_GuideSegments.begin(), _GuideSegments.end(), [](const auto& Segment) {
        return Segment.Category == World::EGuideCategory::Orbit && !Segment.Through;
    });
    const auto MaskBytes = Coverage.size() * sizeof(std::uint32_t);
    const auto PlaneBytes = std::size_t(Scene.Resolution.x) * std::size_t(Scene.Resolution.y) * sizeof(float);
    const auto ProxyBytes = _WorldTransportRegions.empty() ? 0 : PlaneBytes;
    const auto OrbitBytes = OrbitDepth ? std::max(PlaneBytes, 2 * sizeof(float)) : 0;
    const auto& Limits = _VulkanContext->GetPhysicalDeviceProperties().limits;
    const auto Alignment = std::size_t(Limits.minStorageBufferOffsetAlignment);
    const auto ProxyRange = MaskBytes + ProxyBytes;
    const auto OrbitOffset = (ProxyRange + Alignment - 1) & ~(Alignment - 1);
    const auto OrbitRange = OrbitBytes ? OrbitBytes : sizeof(std::uint32_t);
    if (ProxyRange > Limits.maxStorageBufferRange || OrbitRange > Limits.maxStorageBufferRange)
        throw std::runtime_error("World coverage depth exceeds device storage range");
    auto& Layout = WorldCoverageLayouts[CurrentFrame];
    if (Layout.MaskBytes != MaskBytes || Layout.ProxyBytes != ProxyBytes || Layout.OrbitBytes != OrbitBytes)
    {
        auto& Buffer = WorldCoverageBuffers[CurrentFrame];
        const auto Bytes = OrbitOffset + OrbitRange;
        if (Layout.Capacity < Bytes)
        {
            Buffer = std::make_unique<Grt::FDeviceLocalBuffer>(Bytes,
                vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferDst);
            Buffer->EnablePersistentMapping();
            Layout.Capacity = Bytes;
        }
        std::vector<vk::DescriptorBufferInfo> Infos{{*Buffer->GetBuffer(), 0, ProxyRange}};
        for (auto* Shader : {WorldTransportShaders[InitPass], WorldTransportShaders[GatePass], WorldTransportShaders[GateRestorePass], WorldSurfaceShader, CatalogRasterShader, StarRasterShader})
            if (Shader->HasDescriptorBinding(1, 16))
                Shader->WriteDynamicDescriptors(1, 16, CurrentFrame, vk::DescriptorType::eStorageBuffer, Infos);
        std::vector<vk::DescriptorBufferInfo> Depth{{*Buffer->GetBuffer(), OrbitOffset, OrbitRange}};
        for (auto* Shader : {WorldTransportShaders[FinishPass], WorldTransportShaders[FinishNonplanetPass],
                WorldSurfaceShader, CatalogRasterShader, StarDepthShader})
            if (Shader->HasDescriptorBinding(1, 17))
                Shader->WriteDynamicDescriptors(1, 17, CurrentFrame, vk::DescriptorType::eStorageBuffer, Depth);
        GuideShader->WriteDynamicDescriptors(0, 1, CurrentFrame, vk::DescriptorType::eStorageBuffer, Depth);
        Layout = {Layout.Capacity, MaskBytes, ProxyBytes, OrbitOffset, OrbitBytes};
    }
    WorldCoverageBuffers[CurrentFrame]->CopyData(0, 0, MaskBytes, Coverage.data());
    static const World::FCatalogWorldlineBlocks EmptyWorldlines;
    const auto& Worldlines = _CatalogFrame.MotionWorldlines ? *_CatalogFrame.MotionWorldlines : EmptyWorldlines;
    auto& WorldlineResidency = _WorldlineResidency[CurrentFrame];
    WorldlineResidency.Prepare(Worldlines);
    std::size_t WorldlineUploadBytes = 0;
    bool WorldlineBufferChanged = EnsureCatalogBuffer(18,
        std::max<std::size_t>(16, WorldlineResidency.Words() * sizeof(glm::vec4)), ConicWorldlineBuffers, {}, true);
    if (WorldlineResidency.AddressesChanged()) _JointUploaded[CurrentFrame].reset();
    for (auto& [Key, Entry] : WorldlineResidency.Entries())
    {
        if (Entry.Uploaded && !WorldlineBufferChanged) continue;
        const auto& Block = *Entry.Block;
        auto Size = Block.Coefficients.size() * sizeof(glm::vec4);
        if (Block.Children.empty())
            ConicWorldlineBuffers[CurrentFrame]->CopyData(0, Entry.Offset * sizeof(glm::vec4), Size, Block.Coefficients.data());
        else
        {
            auto Directory = Block.Coefficients;
            for (std::size_t I = 0; I < Entry.Children.size(); ++I)
                Directory[3 * I + 1].x = glm::uintBitsToFloat(std::uint32_t(Entry.Children[I]) - std::uint32_t(Entry.Offset));
            ConicWorldlineBuffers[CurrentFrame]->CopyData(0, Entry.Offset * sizeof(glm::vec4), Size, Directory.data());
        }
        Entry.Uploaded = true;
        WorldlineUploadBytes += Size;
    }
    if (_CatalogFrame.JointMotions && !_CatalogFrame.JointMotions->empty())
    {
        auto Bytes = _CatalogFrame.JointMotions->size() * sizeof(World::FCatalogJointMotionGpu);
        bool Recreated = EnsureCatalogBuffer(31, Bytes, JointMotionBuffers);
        if (Recreated || _JointUploaded[CurrentFrame] != _CatalogFrame.JointMotions)
        {
            auto Packets = *_CatalogFrame.JointMotions;
            for (std::size_t I = 0; I < Worldlines.size(); ++I) if (Worldlines[I])
                Packets[I].Range.x = Packets[I].Binary.ConicRange.x = glm::uintBitsToFloat(std::uint32_t(WorldlineResidency.At(Worldlines[I]).Offset));
            JointMotionBuffers[CurrentFrame]->CopyData(0, 0, Bytes, Packets.data());
            _JointUploaded[CurrentFrame] = _CatalogFrame.JointMotions;
        }
    }
    for (auto& Domain : _FrameWorldScene.Domains)
    {
        auto& Clock = Domain.Binary;
        if (Clock.ConicParameters.z == 0.0f) continue;
        if (!_CatalogFrame.JointMotions || Clock.CatalogJoint >= _CatalogFrame.JointMotions->size())
            throw std::runtime_error("Resident binary has no catalog joint motion");
        // 近场和目录查询共用本帧曲线，局部时钟只保留参考事件差。
        const auto& Motion = (*_CatalogFrame.JointMotions)[Clock.CatalogJoint];
        float OrbitFilter = Clock.OrbitFilter;
        Clock = Motion.Binary;
        if (Clock.CatalogJoint < Worldlines.size() && Worldlines[Clock.CatalogJoint])
            Clock.ConicRange.x = glm::uintBitsToFloat(std::uint32_t(WorldlineResidency.At(Worldlines[Clock.CatalogJoint]).Offset));
        Clock.OrbitFilter = OrbitFilter;
        Clock.MotionTimeOffset = _FrameWorldScene.CameraEvent.w - _FrameWorldScene.FrameTime;
        Clock.ConicRange.z -= Clock.MotionTimeOffset;
        Clock.MergerTime -= Clock.MotionTimeOffset;
    }
    PreparePlanetFarUpload();
    ShaderResourceManager->UpdateEntrieBuffer(CurrentFrame, "WorldSceneArgs", _FrameWorldScene);
    if (Profile)
        std::cout << "UPLOAD_PROFILE other_before_ms=" << std::chrono::duration<double, std::milli>(BeforeMotions - Started).count()
            << " motions_ms=" << std::chrono::duration<double, std::milli>(AfterMotions - BeforeMotions).count()
            << " upload_index=" << Serial << " motion_block=" << MotionBlock
            << " motion_bytes=" << MotionUploadBytes << " motion_runs=" << MotionUploadRuns
            << " worldline_bytes=" << WorldlineUploadBytes
            << " other_after_ms=" << std::chrono::duration<double, std::milli>(Now() - AfterMotions).count()
            << " material_receivers=" << _CatalogFrame.PlanetCandidates.size() << " candidate_receivers=" << _PotentialPlanetReceivers.size()
            << " unresolved_sources=" << _CatalogFrame.UnresolvedSourceCount() << " unresolved_writes=" << UnresolvedUploads << std::endl;
}

void FBlackHoleRenderer::RecordWorldFarCache(vk::CommandBuffer CommandBuffer)
{
    std::uint64_t Key = 1469598103934665603ull;
    auto Add = [&](const auto& Value)
    {
        const auto* Bytes = reinterpret_cast<const unsigned char*>(&Value);
        for (std::size_t I = 0; I < sizeof(Value); ++I) Key = (Key ^ Bytes[I]) * 1099511628211ull;
    };
    for (const auto& Object : _FrameWorldScene.Domains)
    {
        Add(Object.Material);
        Add(Object.Mass);
        Add(Object.Spin);
    }
    Add(_FrameBlackHoleArgs.BlackHoleMassSol); Add(_FrameBlackHoleArgs.BlackbodyIntensityExponent);
    Add(_FrameBlackHoleArgs.InterRadiusRs); Add(_FrameBlackHoleArgs.OuterRadiusRs);
    Add(_FrameBlackHoleArgs.ThinRs); Add(_FrameBlackHoleArgs.Hopper);
    Add(_FrameBlackHoleArgs.Mu); Add(_FrameBlackHoleArgs.AccretionRate); Add(_FrameBlackHoleArgs.Darkmut);
    Add(_FrameBlackHoleArgs.Brightmut); Add(_FrameBlackHoleArgs.Reddening); Add(_FrameBlackHoleArgs.Saturation);
    Add(_FrameBlackHoleArgs.JetBrightmut); Add(_FrameBlackHoleArgs.JetSaturation);
    Add(_FrameWorldSurfaces.Count);
    std::uint32_t StarMask = _WorldFarValid ? 0 : 0x80000000u;
    for (int I = 0; I < _FrameWorldSurfaces.Count; ++I)
    {
        const auto& Surface = _FrameWorldSurfaces.Objects[I];
        Add(Surface.Material);
        Add(Surface.Extinction);
        if (Surface.Material == World::EFlatMaterial::Nebula)
        {
            float Distance = glm::length(glm::vec3(Surface.Position));
            glm::vec3 Direction = Distance > 0.0f ? glm::vec3(Surface.Position) / Distance : glm::vec3(0, 0, -1);
            Add(Direction);
            Add(std::min(Distance / Surface.Radius, 3.0f));
        }
        Add(_FrameWorldSurfaces.Objects[I].Radius);
        Add(_FrameWorldSurfaces.Objects[I].Emission);
        Add(_FrameWorldSurfaces.Objects[I].Temperature);
        Add(_FrameWorldSurfaces.Objects[I].Density);
        std::uint64_t SceneKey = Key;
        Key = 1469598103934665603ull;
        Add(Surface.Material);
        Add(_FrameWorldSurfaces.Objects[I].Temperature);
        Add(_FrameWorldSurfaces.Objects[I].Density);
        if (!_WorldFarValid || Key != _WorldStarFarKeys[I]) StarMask |= 1u << I;
        _WorldStarFarKeys[I] = Key;
        Key = SceneKey;
    }
    if (_WorldFarValid && Key == _WorldFarKey) return;
    vk::MemoryBarrier2 Before(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Before));
    auto Layout = PipelineManager->GetPipelineLayout("WorldFarCachePipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("WorldFarCachePipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0, WorldFarShader->GetDescriptorSets(CurrentFrame), {});
    CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(StarMask), &StarMask);
    CommandBuffer.dispatch(48, 1, 1);
    vk::MemoryBarrier2 After(vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eVertexShader | vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(After));
    _WorldFarKey = Key;
    _WorldFarValid = true;
}

void FBlackHoleRenderer::InitializePlanetIncidentResources(vk::CommandBuffer CommandBuffer)
{
    auto Required=std::max<std::size_t>(1,_CatalogFrame.PlanetCandidates.size());
    auto& Capacity=_PlanetIncidentCapacity[CurrentFrame];
    bool Shrink=Capacity>4*Required;
    if (Required<=Capacity && !Shrink) return;
    auto Count=Shrink ? Required : std::max(Required,Capacity+Capacity/2);
    auto Columns=std::uint32_t(std::ceil(std::sqrt(double(Count))));
    auto Rows=std::uint32_t((Count+Columns-1)/Columns);
    vk::Extent3D Extent(17u*Columns,9u*Rows,9u*World::PlanetIncidentFields*World::PlanetLightCharts);
    auto Limit=_VulkanContext->GetPhysicalDeviceProperties().limits.maxImageDimension3D;
    if (std::max({Extent.width,Extent.height,Extent.depth})>Limit)
        throw std::length_error("Planet incident texture exceeds the device image extent");
    VmaAllocationCreateInfo Allocation{};
    Allocation.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    constexpr auto Format=vk::Format::eR32G32B32A32Sfloat;
    vk::ImageCreateInfo Info({},vk::ImageType::e3D,Format,Extent,1,1,vk::SampleCountFlagBits::e1,
        vk::ImageTiling::eOptimal,vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled
            | vk::ImageUsageFlagBits::eTransferDst);
    auto Image=std::make_unique<Grt::FVulkanImage>(Allocation,Info);
    vk::ImageSubresourceRange Range(vk::ImageAspectFlagBits::eColor,0,1,0,1);
    auto View=std::make_unique<Grt::FVulkanImageView>(*Image,vk::ImageViewType::e3D,Format,
        vk::ComponentMapping{},Range);
    vk::ImageMemoryBarrier2 Initialize(vk::PipelineStageFlagBits2::eTopOfPipe,{},
        vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
        vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**Image,Range);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Initialize));
    CommandBuffer.clearColorImage(**Image,vk::ImageLayout::eGeneral,vk::ClearColorValue(std::array<float,4>{}),Range);
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    if (!PlanetIncidentSampler)
    {
        vk::SamplerCreateInfo Sampler({},vk::Filter::eLinear,vk::Filter::eLinear,
            vk::SamplerMipmapMode::eNearest,vk::SamplerAddressMode::eClampToEdge,
            vk::SamplerAddressMode::eClampToEdge,vk::SamplerAddressMode::eClampToEdge);
        PlanetIncidentSampler=std::make_unique<Grt::FVulkanSampler>(Sampler);
    }
    auto Bind=[&](Art::FShader* Shader) {
        if (Shader->HasDescriptorBinding(0,55))
            Shader->WriteDynamicDescriptors(0,55,CurrentFrame,vk::DescriptorType::eCombinedImageSampler,
                std::vector<vk::DescriptorImageInfo>{{**PlanetIncidentSampler,**View,vk::ImageLayout::eGeneral}});
        if (Shader->HasDescriptorBinding(0,56))
            Shader->WriteDynamicDescriptors(0,56,CurrentFrame,vk::DescriptorType::eStorageImage,
                std::vector<vk::DescriptorImageInfo>{{{},**View,vk::ImageLayout::eGeneral}});
    };
    for (auto* Shader:CatalogComputeShaders) Bind(Shader);
    for (auto* Shader:WorldTransportShaders) Bind(Shader);
    for (auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
        StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
    // The frame fence has completed before this frame's descriptors are updated.
    // Other frames own distinct images; growth invalidates only this derived field.
    PlanetIncidentViews[CurrentFrame]=std::move(View);
    PlanetIncidentImages[CurrentFrame]=std::move(Image);
    Capacity=std::size_t(Columns)*Rows;
    _PlanetLightingStamps[CurrentFrame].Revision=0;
}

void FBlackHoleRenderer::InitializePlanetCloudFluxResources(vk::CommandBuffer CommandBuffer)
{
    auto Required=std::max<std::size_t>(1,_CatalogFrame.PlanetCandidates.size());
    auto& Capacity=_PlanetCloudFluxCapacity[CurrentFrame];
    bool Shrink=Capacity>4*Required;
    if (Required<=Capacity && !Shrink) return;
    auto Count=Shrink ? Required : std::max(Required,Capacity+Capacity/2);
    auto Columns=std::uint32_t(std::ceil(std::sqrt(double(Count))));
    auto Rows=std::uint32_t((Count+Columns-1)/Columns);
    vk::Extent3D Extent(65u*Columns,33u*Rows,2u*World::PlanetCloudFluxNodes+7u);
    auto Limit=_VulkanContext->GetPhysicalDeviceProperties().limits.maxImageDimension3D;
    if (std::max({Extent.width,Extent.height,Extent.depth})>Limit)
        throw std::length_error("Planet cloud flux texture exceeds the device image extent");
    VmaAllocationCreateInfo Allocation{};
    Allocation.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    constexpr auto Format=vk::Format::eR32G32B32A32Sfloat;
    vk::ImageCreateInfo Info({},vk::ImageType::e3D,Format,Extent,1,1,vk::SampleCountFlagBits::e1,
        vk::ImageTiling::eOptimal,vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled
            | vk::ImageUsageFlagBits::eTransferDst | vk::ImageUsageFlagBits::eTransferSrc);
    auto Image=std::make_unique<Grt::FVulkanImage>(Allocation,Info);
    vk::ImageSubresourceRange Range(vk::ImageAspectFlagBits::eColor,0,1,0,1);
    auto View=std::make_unique<Grt::FVulkanImageView>(*Image,vk::ImageViewType::e3D,Format,
        vk::ComponentMapping{},Range);
    vk::ImageMemoryBarrier2 Initialize(vk::PipelineStageFlagBits2::eTopOfPipe,{},
        vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
        vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**Image,Range);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Initialize));
    CommandBuffer.clearColorImage(**Image,vk::ImageLayout::eGeneral,vk::ClearColorValue(std::array<float,4>{}),Range);
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    if (!PlanetCloudFluxSampler)
    {
        vk::SamplerCreateInfo Sampler({},vk::Filter::eLinear,vk::Filter::eLinear,
            vk::SamplerMipmapMode::eNearest,vk::SamplerAddressMode::eClampToEdge,
            vk::SamplerAddressMode::eClampToEdge,vk::SamplerAddressMode::eClampToEdge);
        PlanetCloudFluxSampler=std::make_unique<Grt::FVulkanSampler>(Sampler);
    }
    auto Bind=[&](Art::FShader* Shader) {
        if (Shader->HasDescriptorBinding(0,57))
            Shader->WriteDynamicDescriptors(0,57,CurrentFrame,vk::DescriptorType::eCombinedImageSampler,
                std::vector<vk::DescriptorImageInfo>{{**PlanetCloudFluxSampler,**View,vk::ImageLayout::eGeneral}});
        if (Shader->HasDescriptorBinding(0,58))
            Shader->WriteDynamicDescriptors(0,58,CurrentFrame,vk::DescriptorType::eStorageImage,
                std::vector<vk::DescriptorImageInfo>{{{},**View,vk::ImageLayout::eGeneral}});
    };
    for (auto* Shader:CatalogComputeShaders) Bind(Shader);
    for (auto* Shader:WorldTransportShaders) Bind(Shader);
    for (auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
        StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
    // The frame fence has completed before this frame's descriptors are updated.
    // Other frames own distinct images; growth invalidates only this derived field.
    PlanetCloudFluxViews[CurrentFrame]=std::move(View);
    PlanetCloudFluxImages[CurrentFrame]=std::move(Image);
    _PlanetGasResponseModels[CurrentFrame].clear();
    _PlanetCloudFluxExtent[CurrentFrame]=Extent;
    Capacity=std::size_t(Columns)*Rows;
    _PlanetCloudFluxStamps[CurrentFrame].Revision=0;
}


#include "PlanetCloudShapeResources.inl"
#include "PlanetWeatherResources.inl"
#include "PlanetCloudShadowResources.inl"

void FBlackHoleRenderer::RecordPlanetCloudFlux(vk::CommandBuffer CommandBuffer)
{
    if (_CatalogFrame.PlanetCandidates.empty() || !_CatalogFrame.Planets) return;
    auto& Stamp=_PlanetCloudFluxStamps[CurrentFrame];
    std::vector<std::uint32_t> Versions;
    std::vector<glm::vec4> Rotations;
    Rotations.reserve(2 * _CatalogFrame.PlanetCandidates.size());
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        Rotations.push_back(_CatalogFrame.PlanetFrames[Index].CloudRotation);
        // 巨行星风场读取相对自转的风相，固态行星下边界读取固定在地表的反照率。
        Rotations.push_back(_CatalogFrame.PlanetFrames[Index].SurfaceRotation);
        Versions.push_back(_CatalogFrame.Planets->Versions[Index]);
    }
    auto Revision=_PlanetLightingStamps[CurrentFrame].Revision;
    if (Stamp.Revision==Revision && Stamp.Candidates==_CatalogFrame.PlanetCandidates
        && Stamp.Versions==Versions && _PlanetCloudFluxRotations[CurrentFrame]==Rotations) return;
    std::vector<glm::vec4> Models;
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        const auto& Planet=_CatalogFrame.Planets->Entries[Index];
        float Lower=Planet.Ocean.x>0.0f ? std::max(Planet.TerrainBounds.x,Planet.Terrain.z) : Planet.TerrainBounds.x;
        Models.insert(Models.end(),{Planet.Shape,Planet.Rayleigh,Planet.MieScattering,
            Planet.MieExtinction,Planet.Absorption,Planet.Chemistry,glm::vec4(Lower,0,0,0)});
    }
    if (_PlanetGasResponseModels[CurrentFrame]!=Models
        || _PlanetGasResponseCandidates[CurrentFrame]!=_CatalogFrame.PlanetCandidates)
    {
        auto GasLayout=PipelineManager->GetPipelineLayout("PlanetGasResponsePipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetGasResponsePipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,GasLayout,0,
            CatalogComputeShaders[26]->GetDescriptorSets(CurrentFrame),{});
        for (auto Index : _CatalogFrame.PlanetCandidates)
        {
            const auto& Planet=_CatalogFrame.Planets->Entries[Index];
            if (!(Planet.Shape.w>0.0f && Planet.Rayleigh.w>0.0f && Planet.Shape.z>0.0f)) continue;
            CommandBuffer.pushConstants(GasLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
            CommandBuffer.dispatch(32u,64u,1u);
        }
        _PlanetGasResponseModels[CurrentFrame]=std::move(Models);
        _PlanetGasResponseCandidates[CurrentFrame]=_CatalogFrame.PlanetCandidates;
    }
    auto SourceLayout=PipelineManager->GetPipelineLayout("PlanetGasSourcesPipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetGasSourcesPipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,SourceLayout,0,
        CatalogComputeShaders[27]->GetDescriptorSets(CurrentFrame),{});
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        const auto& Planet=_CatalogFrame.Planets->Entries[Index];
        if (!(Planet.Shape.w>0.0f && Planet.Rayleigh.w>0.0f)) continue;
        CommandBuffer.pushConstants(SourceLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch(1u,1u,1u);
    }
    auto Layout=PipelineManager->GetPipelineLayout("PlanetCloudFluxPipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetCloudFluxPipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
        CatalogComputeShaders[24]->GetDescriptorSets(CurrentFrame),{});
    vk::MemoryBarrier2 Before(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Before));
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        const auto& Planet=_CatalogFrame.Planets->Entries[Index];
        bool Gas=Planet.Shape.w>0.0f && Planet.Rayleigh.w>0.0f
            && glm::any(glm::greaterThan(glm::vec3(Planet.Rayleigh),glm::vec3(0.0f)));
        if (Planet.State.w==0u && !Gas) continue;
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch(64u,33u,1u);
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    Stamp={Revision,0.0f,_CatalogFrame.PlanetCandidates,std::move(Versions)};
    _PlanetCloudFluxRotations[CurrentFrame]=std::move(Rotations);
    ++_PlanetCloudFluxSerial[CurrentFrame];
}

void FBlackHoleRenderer::RecordPlanetCaches(vk::CommandBuffer CommandBuffer)
{
    InitializePlanetIncidentResources(CommandBuffer);
    InitializePlanetCloudFluxResources(CommandBuffer);
    InitializePlanetResponseResources(CommandBuffer);
    if (_PlanetOpticalReady[CurrentFrame] || _CatalogFrame.PlanetCandidates.empty()) return;
    unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
    if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
    vk::MemoryBarrier2 Write(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Write));
    auto Layout = PipelineManager->GetPipelineLayout("PlanetTransmittancePipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,
        PipelineManager->GetPipeline("PlanetTransmittancePipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
        CatalogComputeShaders[4]->GetDescriptorSets(CurrentFrame), {});
    CommandBuffer.dispatch(32, 16, 1);
    _PlanetOpticalReady[CurrentFrame] = true;
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    if (Timed)
    {
        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
        WorldTimingPasses[CurrentFrame].push_back(46);
    }
}

// 仅用于从同一个相机事件发出的直线。r' 随程单调增加，方向变化率为 sqrt(1-r'²)/r。
// 若初始方向已让 r' 超过全局最大升坡速度，且相机在实体外，之后不会碰地。
static glm::vec3 PlanetTerrainSkyCone(const World::FPlanetGpu& Planet, const World::FPlanetFrameGpu& Frame,
    glm::dvec3 DensityOrigin)
{
    constexpr glm::vec3 Disabled(1.0f, 0.0f, 0.0f);
    if (!(Planet.Terrain.x > 0.0f)) return Disabled;

    double Radius = double(Planet.Shape.x) + Planet.Geometry.x;
    double Distance = glm::length(DensityOrigin);
    double Altitude = Distance - Radius;
    // 只在相机靠近海面、穿过大气前不会重新锚定入射点的范围内做整层证明。
    bool Above = Altitude > Planet.TerrainBounds.y + 9.53674316e-7 * Radius;
    bool Sea = Planet.Ocean.x > 0.0f && Planet.Geology.x > 0.0f && Distance < 1.5 * Radius;
    if (Above && !Sea) return glm::vec3(1.90734863e-6f, 1.0f, 0.0f);

    double Slope = double(Planet.Terrain.x)
        * PlanetTerrainRay::PlanetTerrainDerivativeBounds(Planet.Geology, Planet.Evolution).x;
    // 局部射线旋转和归一化的单精度误差，同时计入高度和切向位置。
    constexpr double AngularError = 1.90734863e-6;
    double Margin = AngularError * (Distance + Slope) + 0.002;
    if (!(Distance > Margin) || (Planet.Ocean.x > 0.0f && Altitude <= Planet.Terrain.z + Margin))
        return Disabled;

    glm::dvec3 Axis = glm::normalize(glm::dvec3(Planet.SpinAxis));
    glm::dvec3 Radial = DensityOrigin / Distance;
    glm::dvec3 Parallel = Axis * glm::dot(Axis, Radial);
    const auto& Spin = Frame.SurfaceRotation;
    glm::dvec3 Body = Parallel + (double(Spin.x) + Spin.z) * (Radial - Parallel)
        - (double(Spin.y) + Spin.w) * glm::cross(Axis, Radial);
    double WaterRange = 0.0;
    if (Sea)
    {
        // 取过渡带中一个固定台地高度。两端均在海下则任意足迹的带限上界也在海下。
        const auto& Geo = Planet.Geology;
        float Field = Geo.y - 0.16f * Geo.z;
        float Cap = std::max(PlanetTerrain::PlanetTerrainBroadUpper(Field, Geo, 0.0f),
                             PlanetTerrain::PlanetTerrainBroadUpper(Field, Geo, 1.0f));
        const auto& T = Planet.Terrain;
        double Level = Radius + T.z;
        double HeightError = 0.00004 * (std::abs(T.z) + std::abs(T.y) + std::abs(T.x * Cap));
        if (double(T.x) * Cap - T.y + HeightError < T.z && Level > Margin)
        {
            // |â-b̂| ≤ |a-b|/min(|a|,|b|)。与首交相同的大陆场梯度界 4.875。
            double Start = PlanetTerrain::PlanetContinentField(glm::vec3(Body), Planet.State.z).w;
            double Sweep = (Field - Start) / 4.875 - 0.00004;
            WaterRange = std::max(0.0, (Level - Margin) * Sweep);
        }
    }
    if (Above) return glm::vec3(1.90734863e-6f, 1.0f, WaterRange);

    auto Local = PlanetTerrain::PlanetTerrainSurface(glm::vec3(Body), Planet.State.z, 0.0f,
        Planet.Geology, Planet.Evolution);
    double Clearance = Altitude - (double(Planet.Terrain.x) * Local.Height - Planet.Terrain.y) - Margin;
    if (Planet.Ocean.x > 0.0f) Clearance = std::min(Clearance, Altitude - Planet.Terrain.z - Margin);
    if (!(Clearance > 0.0)) return Disabled;

    // 1-exp(-a f²) <= a f²。残余振幅和小于 2，大陆台地和陆架分别不超过 1 和陆架振幅的 1/4。
    // 连同射线的 .02 R f 容差求正根。更宽的像素仍完整求交。
    const double ShelfFrequency = PlanetTerrain::PlanetShelfFrequency;
    double Amplitude = 2.0 + (1.0 + 0.25 * PlanetTerrain::PlanetShelfStrength) * Planet.Geology.x;
    double Quadratic = PlanetTerrain::PlanetShelfFilter * ShelfFrequency * ShelfFrequency
        * Planet.Terrain.x * Amplitude;
    double Linear = 0.02 * Radius;
    double Footprint = 2.0 * Clearance / (Linear + std::sqrt(Linear * Linear + 4.0 * Clearance * Quadratic));
    double MinMu = Slope / std::hypot(Distance - Margin, Slope) + AngularError;
    // 如果所有可能掠过海面的地形弦都在海域内，以海面而非全局岩面坡度限定天区。
    if (WaterRange > 0.0)
    {
        double Level = Radius + Planet.Terrain.z;
        double Outer = Radius + std::max(Planet.Terrain.z, Planet.TerrainBounds.y) + Margin;
        double Span = std::sqrt((Distance - Level) * (Distance + Level))
            + std::sqrt((Outer - Level) * (Outer + Level));
        double Guard = Level + Margin + Linear * Footprint;
        if (Span < WaterRange && Guard < Distance)
            MinMu = -std::sqrt((Distance - Guard) * (Distance + Guard)) / Distance + AngularError;
    }
    return glm::vec3(MinMu, Footprint, WaterRange);
}

static bool PlanetHasIncidentVolume(const World::FPlanetGpu& Planet)
{
    return Planet.State.w > 0u || glm::any(glm::greaterThan(glm::vec3(Planet.Rayleigh)
        + glm::vec3(Planet.MieExtinction) + glm::vec3(Planet.Absorption), glm::vec3(0.0f)));
}

static bool PlanetHasDiffuseField(const World::FPlanetGpu& Planet)
{
    return Planet.State.w > 0u || (Planet.Shape.w > 0.0f && Planet.Rayleigh.w > 0.0f
        && glm::any(glm::greaterThan(glm::vec3(Planet.Rayleigh), glm::vec3(0.0f))));
}

static bool PlanetCommonGasProfile(const World::FPlanetGpu& Planet)
{
    return Planet.Rayleigh.w > 0.0f
        && (glm::vec3(Planet.MieExtinction) == glm::vec3(0.0f) || Planet.MieScattering.w == Planet.Rayleigh.w)
        && (glm::vec3(Planet.Absorption) == glm::vec3(0.0f) || Planet.Absorption.w == Planet.Rayleigh.w);
}

static bool PlanetUsesCameraSky(const World::FPlanetGpu& Planet)
{
    bool Reflection = World::PlanetHasWaterReflection(Planet)
        && !(Planet.Shape.w > 0.0f && Planet.Ocean.w > 0.0f && PlanetHasDiffuseField(Planet));
    return Reflection || (Planet.Terrain.x == 0.0f && Planet.State.w == 0u);
}

static bool SamePlanetNearFrame(const World::FPlanetFrameGpu& A, const World::FPlanetFrameGpu& B)
{
    // FarRadiance is an output of the far material, not an input to near lighting.
    return A.PositionHigh == B.PositionHigh && A.PositionLow == B.PositionLow
        && A.Velocity == B.Velocity && A.State == B.State && A.Emission == B.Emission
        && A.CameraEventHigh == B.CameraEventHigh && A.CameraEventLow == B.CameraEventLow;
}

void FBlackHoleRenderer::PreparePlanetFarUpload()
{
    auto& Stamp = _PlanetFarStamps[CurrentFrame];
    const auto& Frame = _CatalogFrame;
    auto SameBytes = [](const auto& A, const auto& B) {
        return A.size() == B.size() && (A.empty()
            || std::memcmp(A.data(), B.data(), A.size() * sizeof(A[0])) == 0);
    };
    glm::uvec4 Clock{};
    bool HasClock = Frame.Motions && !Frame.Motions->empty();
    if (HasClock) std::memcpy(&Clock, &(*Frame.Motions)[0].Anomaly, sizeof(Clock));
    // Source-minus-receiver events are invariant under a common camera-origin
    // translation. Frames retain the actual outgoing direction and light time;
    // the fixed clock, orbit payloads and sky versions retain physical changes.
    bool SameGeometry = Stamp.Valid && HasClock && Stamp.Clock == Clock
        && Frame.Sky && Frame.Planets && Frame.Materials
        && Stamp.Generation == Frame.Generation && Stamp.Sky == Frame.Sky
        && Stamp.MotionRevision == _PlanetFarMotionRevisions[CurrentFrame]
        && Stamp.MaterialGeneration == Frame.Materials->Generation
        && Stamp.MaterialVersions == Frame.Materials->Versions
        && Stamp.PlanetVersions == Frame.Planets->Versions
        && Stamp.NearCandidates == Frame.PlanetCandidates && Stamp.Receivers == Frame.PlanetFarReceivers
        && Stamp.Scale == Frame.Photometry.w && Stamp.FadeRadius == _FrameWorldScene.FadeRadiusRs
        && Stamp.Frames.size() == Frame.PlanetFrames.size()
        && std::equal(Stamp.Frames.begin(), Stamp.Frames.end(), Frame.PlanetFrames.begin(),
            [](const auto& A, const auto& B) { return SamePlanetNearFrame(A, B) && A.FarRadiance == B.FarRadiance; })
        && SameBytes(Stamp.Systems, Frame.SystemPhotometries);
    bool Reuse = SameGeometry && Stamp.SkyVersion == Frame.Sky->Version
        && Stamp.Joints == Frame.JointMotions && Stamp.Worldlines == Frame.MotionWorldlines;
    if (std::getenv("NPGS_FAR_REUSE_TRACE"))
    {
        std::cout << "PLANET_FAR_REUSE slot=" << CurrentFrame << " reuse=" << Reuse;
        auto Check = [&](const char* Name, bool Same) { if (!Same) std::cout << " changed=" << Name; };
        Check("valid", Stamp.Valid);
        Check("inputs", Frame.Sky && Frame.Planets && Frame.Materials);
        Check("generation", Stamp.Generation == Frame.Generation);
        Check("sky", Stamp.Sky == Frame.Sky);
        Check("skyVersion", Frame.Sky && Stamp.SkyVersion == Frame.Sky->Version);
        Check("clock", HasClock && Stamp.Clock == Clock);
        Check("motions", Stamp.MotionRevision == _PlanetFarMotionRevisions[CurrentFrame]);
        Check("joints", Stamp.Joints == Frame.JointMotions);
        Check("worldlines", Stamp.Worldlines == Frame.MotionWorldlines);
        Check("materials", Frame.Materials && Stamp.MaterialGeneration == Frame.Materials->Generation
            && Stamp.MaterialVersions == Frame.Materials->Versions);
        Check("planets", Frame.Planets && Stamp.PlanetVersions == Frame.Planets->Versions);
        Check("near", Stamp.NearCandidates == Frame.PlanetCandidates);
        Check("receivers", Stamp.Receivers == Frame.PlanetFarReceivers);
        Check("scale", Stamp.Scale == Frame.Photometry.w);
        Check("fade", Stamp.FadeRadius == _FrameWorldScene.FadeRadiusRs);
        Check("frames", SameBytes(Stamp.Frames, Frame.PlanetFrames));
        Check("systems", SameBytes(Stamp.Systems, Frame.SystemPhotometries));
        std::cout << std::endl;
        for (std::size_t I = 0; I < std::min(Stamp.Frames.size(), Frame.PlanetFrames.size()); ++I)
        {
            const auto& A = Stamp.Frames[I];
            const auto& B = Frame.PlanetFrames[I];
            if (std::memcmp(&A, &B, sizeof(A)) == 0) continue;
            auto Field = [&](const char* Name, const auto& X, const auto& Y) {
                if (X == Y) return;
                std::cout << "PLANET_FAR_INPUT index=" << I << " field=" << Name << " delta="
                    << double(Y.x)-double(X.x) << ',' << double(Y.y)-double(X.y) << ','
                    << double(Y.z)-double(X.z) << ',' << double(Y.w)-double(X.w) << std::endl;
            };
            Field("PositionHigh", A.PositionHigh, B.PositionHigh);
            Field("PositionLow", A.PositionLow, B.PositionLow);
            Field("Velocity", A.Velocity, B.Velocity);
            Field("State", A.State, B.State);
            Field("Emission", A.Emission, B.Emission);
            Field("CameraEventHigh", A.CameraEventHigh, B.CameraEventHigh);
            Field("CameraEventLow", A.CameraEventLow, B.CameraEventLow);
            Field("FarRadiance", A.FarRadiance, B.FarRadiance);
            break;
        }
    }
    _PlanetFarReuse[CurrentFrame] = Reuse;
    if (Reuse)
    {
        // 只更新物体材质时钟，不覆盖此帧槽GPU写出的远景光度。
        for (auto Index : Frame.PlanetCandidates)
        {
            const auto& Entry = Frame.PlanetFrames[Index];
            const auto& Previous = Stamp.Frames[Index];
            if (Entry.SurfaceRotation != Previous.SurfaceRotation || Entry.WavePhases != Previous.WavePhases
                || Entry.Aurora != Previous.Aurora || Entry.CloudRotation != Previous.CloudRotation)
                PlanetFrameBuffers[CurrentFrame]->CopyData(0,
                    Index * sizeof(Entry) + offsetof(World::FPlanetFrameGpu, SurfaceRotation),
                    sizeof(Entry) - offsetof(World::FPlanetFrameGpu, SurfaceRotation), &Entry.SurfaceRotation);
        }
        Stamp.Frames = Frame.PlanetFrames;
        return;
    }
    Stamp.Valid = SameGeometry;
    if (Frame.PlanetFrames.empty()) return;
    auto& Buffer = PlanetFrameBuffers[CurrentFrame];
    Buffer->CopyData(0, 0, Frame.PlanetFrames.size() * sizeof(World::FPlanetFrameGpu), Frame.PlanetFrames.data());
    for (std::size_t Slot = 0; Slot < Frame.PlanetCandidates.size(); ++Slot)
    {
        auto Index = Frame.PlanetCandidates[Slot];
        auto Entry = Frame.PlanetFrames[Index];
        Entry.State.w = std::uint32_t(Slot * PlanetLightMinimumStride);
        Buffer->CopyData(0, Index * sizeof(Entry), sizeof(Entry), &Entry);
    }
    if (!Frame.Sky || !Frame.Planets || !Frame.Materials) return;
    Stamp.Generation = Frame.Generation;
    Stamp.Sky = Frame.Sky;
    if (!SameGeometry) Stamp.SkyVersion = Frame.Sky->Version;
    Stamp.Clock = Clock;
    Stamp.MotionRevision = _PlanetFarMotionRevisions[CurrentFrame];
    if (!SameGeometry) Stamp.Joints = Frame.JointMotions;
    if (!SameGeometry) Stamp.Worldlines = Frame.MotionWorldlines;
    Stamp.MaterialGeneration = Frame.Materials->Generation;
    Stamp.MaterialVersions = Frame.Materials->Versions;
    Stamp.PlanetVersions = Frame.Planets->Versions;
    Stamp.NearCandidates = Frame.PlanetCandidates;
    Stamp.Receivers = Frame.PlanetFarReceivers;
    Stamp.Scale = Frame.Photometry.w;
    Stamp.FadeRadius = _FrameWorldScene.FadeRadiusRs;
    Stamp.Frames = Frame.PlanetFrames;
    Stamp.Systems = Frame.SystemPhotometries;
}

void FBlackHoleRenderer::RecordPlanetFarPhotometry(vk::CommandBuffer CommandBuffer)
{
    const auto& Receivers = _CatalogFrame.PlanetFarReceivers;
    if (!_CatalogFrame.Sky || Receivers.empty() || _PlanetFarReuse[CurrentFrame]) return;
    auto Count = std::uint32_t(_CatalogFrame.Sky->Sources.size());
    auto Groups = (Count + 255u) / 256u;
    auto& Stamp = _PlanetFarStamps[CurrentFrame];
    const auto& Sky = *_CatalogFrame.Sky;
    bool ReuseBlocks = Stamp.Valid && (Stamp.SkyVersion == Sky.Version
        || (!Sky.Updates.empty() && Stamp.SkyVersion + 1 >= Sky.Updates.front().Version));
    std::vector<std::uint32_t> Blocks;
    if (ReuseBlocks && (Stamp.Joints != _CatalogFrame.JointMotions
        || Stamp.Worldlines != _CatalogFrame.MotionWorldlines))
    {
        // Only sources with a Joint ancestor consume the changed history packet.
        // Receiver events, material and Kepler parameters were
        // already compared in PreparePlanetFarUpload.
        const auto& Motions = *_CatalogFrame.Motions;
        for (std::uint32_t Source = 0; Source < Count; ++Source)
            for (auto Motion = Sky.Sources[Source].Star.Motion; Motion != 0; Motion = Motions[Motion].Parent)
                if (Motions[Motion].Kind != 0u)
                {
                    Blocks.push_back(Source / 256u);
                    break;
                }
    }
    if (ReuseBlocks)
    {
        for (const auto& Update : Sky.Updates)
        {
            if (Update.Version <= Stamp.SkyVersion) continue;
            if (!Update.EmissionOnly) { ReuseBlocks = false; break; }
            // Emission batches end with a node-refit marker; source rows precede it.
            if (Update.Source != 0xffffffffu) Blocks.push_back(Update.Source / 256u);
        }
        std::sort(Blocks.begin(), Blocks.end());
        Blocks.erase(std::unique(Blocks.begin(), Blocks.end()), Blocks.end());
    }
    std::uint32_t PartialBase = (4u + 4u * std::uint32_t(_CatalogFrame.PlanetCandidates.size())) * Count
        + 4u * 24576u * std::uint32_t(_CatalogFrame.PlanetCandidates.size());
    std::uint32_t BlockBase = PartialBase + std::uint32_t(Receivers.size()) * Groups;
    std::uint32_t WorkGroups = ReuseBlocks ? std::uint32_t(Blocks.size()) : Groups;
    if (std::getenv("NPGS_FRAME_PROFILE"))
        std::cout << "PLANET_FAR_BLOCKS slot=" << CurrentFrame << " reuse=" << ReuseBlocks
            << " blocks=" << WorkGroups << " total=" << Groups << std::endl;
    auto Barrier = [&] {
        vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eFragmentShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    };
    vk::MemoryBarrier2 Reset(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reset));
    // Only counts are shared with the near builder; its cached histories follow
    // the first source packet. Far partials occupy a disjoint tail region.
    glm::uvec2 Counts(Count, std::uint32_t(_CatalogFrame.PlanetCandidates.size()));
    CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(), 8, sizeof(Counts), &Counts);
    if (ReuseBlocks && !Blocks.empty())
    {
        std::vector<glm::uvec4> Packed;
        for (auto Block : Blocks) Packed.emplace_back(Block, 0u, 0u, 0u);
        for (std::size_t First = 0; First < Packed.size(); First += 4096)
        {
            auto Length = std::min<std::size_t>(4096, Packed.size() - First);
            CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(),
                32 + (BlockBase + First) * sizeof(glm::uvec4), Length * sizeof(glm::uvec4), Packed.data() + First);
        }
    }
    Barrier();
    auto Layout = PipelineManager->GetPipelineLayout("PlanetPhotonPipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("PlanetPhotonPipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
        CatalogComputeShaders[7]->GetDescriptorSets(CurrentFrame), {});
    auto Dispatch = [&](unsigned Phase, std::uint32_t X, std::uint32_t Y) {
        unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
        bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
        if (X) CommandBuffer.dispatch(X, Y, 1);
        Barrier();
        if (Timed)
        {
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
            WorldTimingPasses[CurrentFrame].push_back(50u + Phase - 11u);
        }
    };
    std::uint32_t PreviousSystem = UINT32_MAX;
    for (std::size_t First = 0; First < Receivers.size();)
    {
        std::size_t End = First + 1;
        auto Receiver = Receivers[First];
        if (Receiver.y != 0u)
            while (End < Receivers.size() && End - First < 65535u && Receivers[End].y == Receiver.y
                && Receivers[End].x == Receiver.x + End - First) ++End;
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reset));
        glm::vec3 Budget(std::numeric_limits<float>::max());
        for(std::size_t At=Receiver.y!=0u ? 0u : First;At<(Receiver.y!=0u ? Receivers.size() : End);++At)
        {
            if(Receivers[At].y!=Receiver.y) continue;
            const auto& Entry=_CatalogFrame.PlanetFrames[Receivers[At].x];
            const auto& Planet=_CatalogFrame.Planets->Entries[Receivers[At].x];
            auto Bound=PlanetPhotometry::PlanetFarMaterialEnvelope(Planet.Shape,Planet.Geometry,Planet.MeanSurface,Planet.Chemistry);
            float Speed=glm::length(glm::vec3(Entry.Velocity));
            float Boost=(1.0f+Speed)/(1.0f-Speed);
            auto Tolerance=glm::max(glm::vec3(Entry.FarRadiance),glm::vec3(0.0f))
                *(3.14159265359f*Entry.FarRadiance.w*1e-4f/float(Count));
            Budget=glm::min(Budget,0.99f*Tolerance/(Bound*Boost));
        }
        // Near consumers have committed their own count/field metadata. These
        // three source-packet header words now carry the shared far error budget.
        auto BudgetBits=glm::floatBitsToUint(Budget);
        CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(),0,8,&BudgetBits);
        CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(),16,4,&BudgetBits.z);
        glm::uvec3 Cache(std::uint32_t(First), ReuseBlocks ? WorkGroups : UINT32_MAX, BlockBase);
        CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(), 20, sizeof(Cache), &Cache);
        Barrier();
        glm::uvec4 Args(Receiver.x, 11u, Count, Receiver.y);
        if (PreviousSystem != Receiver.y || Receiver.y == 0u)
        {
            CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
            Dispatch(11u, WorkGroups, 1u);
        }
        Args.y = 12u;
        CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
        Dispatch(12u, WorkGroups, std::uint32_t(End - First));
        Args.y = 13u;
        CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
        Dispatch(13u, std::uint32_t(End - First), 1u);
        PreviousSystem = Receiver.y;
        First = End;
    }
    Stamp.Valid = true;
    Stamp.SkyVersion = Sky.Version;
    Stamp.Joints = _CatalogFrame.JointMotions;
    Stamp.Worldlines = _CatalogFrame.MotionWorldlines;
}

void FBlackHoleRenderer::RecordPlanetLighting(vk::CommandBuffer CommandBuffer)
{
    if (!_CatalogFrame.Sky || _CatalogFrame.PlanetCandidates.empty()) return;
    auto& Stamp = _PlanetLightingStamps[CurrentFrame];
    bool SameJoints = _PlanetLightJoints[CurrentFrame] == _CatalogFrame.JointMotions;
    const auto& Sky = _CatalogFrame.Sky;
    auto Versions = _CatalogFrame.Planets->Versions;
    Versions.push_back(std::uint32_t(Sky->Sources.size()));
    auto& PreviousSky = _PlanetLightSkies[CurrentFrame];
    auto& PreviousVersion = _PlanetLightSkyVersions[CurrentFrame];
    bool SameField = Stamp.Revision != 0 && PreviousSky == Sky
        && Stamp.Candidates == _CatalogFrame.PlanetCandidates && Stamp.Versions == Versions;
    auto& Regions=_PlanetLightRegions[CurrentFrame];
    auto& Inputs = _PlanetLightInputs[CurrentFrame];
    bool SameWorldlines = Inputs.Worldlines == _CatalogFrame.MotionWorldlines;
    glm::uvec4 Clock{};
    glm::vec2 ObservationMode{};
    bool HasClock = _CatalogFrame.Motions && !_CatalogFrame.Motions->empty();
    if (HasClock)
    {
        const auto& Header = _CatalogFrame.Motions->front();
        std::memcpy(&Clock, &Header.Anomaly, sizeof(Clock));
        ObservationMode = glm::vec2(Header.Timing.w, Header.Padding.x);
    }
    bool SamePhysical = Stamp.Revision != 0 && HasClock && Inputs.Clock == Clock
        && Inputs.MotionRevision == _CatalogFrame.MotionRevision
        && Inputs.ObservationRevision == _CatalogFrame.ObservationRevision
        && std::memcmp(&Inputs.ObservationMode, &ObservationMode, sizeof(ObservationMode)) == 0
        && Inputs.UnitsPerMeter == _CatalogFrame.Photometry.w
        && Inputs.MaterialGeneration == _CatalogFrame.Materials->Generation
        && Inputs.MaterialVersions == _CatalogFrame.Materials->Versions;
    if (SamePhysical)
        for (auto Index : _CatalogFrame.PlanetCandidates)
        {
            if (Index >= Inputs.Positions.size() || Index >= Inputs.Frames.size()
                || Inputs.Positions[Index] != _CatalogFrame.PlanetPositions[Index]
                || Inputs.Frames[Index].Velocity != _CatalogFrame.PlanetFrames[Index].Velocity
                || Inputs.Frames[Index].State != _CatalogFrame.PlanetFrames[Index].State)
            { SamePhysical = false; break; }
        }
    if (SameField)
    {
        for (auto Index:_CatalogFrame.PlanetCandidates)
        {
            if (Index>=Regions.size()) { SameField=false; break; }
            const auto& Previous=Regions[Index];
            const auto& Frame=_CatalogFrame.PlanetFrames[Index];
            const auto& Planet=_CatalogFrame.Planets->Entries[Index];
            auto Axis=glm::dvec3(Planet.SpinAxis);
            auto Density=[&](const World::FPlanetFrameGpu& F) {
                auto P=glm::dvec3(F.CameraEventHigh)+glm::dvec3(F.CameraEventLow);
                return P+Axis*(glm::dot(P,Axis)*(double(Planet.Geometry.z)+Planet.Geometry.w));
            };
            auto A=Density(Previous),B=Density(Frame);
            double Ra=glm::length(A),Rb=glm::length(B),R=Planet.Shape.x;
            double ExtentA=std::acos(R/std::max(R,Ra)),ExtentB=std::acos(R/std::max(R,Rb));
            double Shell=std::acos(R/(R+Planet.Shape.z));
            double StoredExtent=Planet.Shape.w>0.0f ? std::min(glm::pi<double>(),ExtentA+2.0*Shell+0.02) : glm::pi<double>();
            double RequiredExtent=Planet.Shape.w>0.0f ? std::min(glm::pi<double>(),ExtentB+2.0*Shell) : glm::pi<double>();
            double Shift=Ra>0.0 && Rb>0.0 ? std::atan2(glm::length(glm::cross(A/Ra,B/Rb)),glm::dot(A/Ra,B/Rb)) : 0.0;
            // Reuse the stored physical field whenever it covers all new queries.
            // Inward radial motion shrinks this domain; it does not alter illumination.
            bool Covered=StoredExtent>=glm::pi<double>() || Shift+RequiredExtent<=StoredExtent;
            if (!(Ra>0.0 && Rb>0.0) || !Covered || Previous.Velocity!=Frame.Velocity
                || Previous.State!=Frame.State)
            { SameField=false; break; }
        }
    }
    // 接收者局部光子不依赖相机原点；投影变化只由 SkyViews 读取本帧相机事件。
    if (SameField && SamePhysical && SameJoints && SameWorldlines && PreviousVersion == Sky->Version
        && std::getenv("NPGS_PLANET_FULL_UPDATE") == nullptr) return;
    struct alignas(16) FLightUpdate { glm::uvec4 Source; glm::vec4 Previous; };
    std::vector<FLightUpdate> Updates;
    bool Incremental = SameField && (PreviousVersion == Sky->Version
        || (!Sky->Updates.empty() && PreviousVersion + 1 >= Sky->Updates.front().Version));
    if (Incremental)
    {
        std::unordered_map<std::uint32_t, glm::vec3> First;
        for (const auto& Update : Sky->Updates)
        {
            if (Update.Version <= PreviousVersion) continue;
            if (!Update.EmissionOnly) { Incremental = false; break; }
            if (Update.Source != 0xffffffffu) First.try_emplace(Update.Source, Update.PreviousRadiance);
        }
        if (Incremental)
            for (const auto& [Source, Radiance] : First)
                Updates.push_back({glm::uvec4(Source, 0u, 0u, 0u), glm::vec4(Radiance, 0.0f)});
    }
    const bool ReuseResidual = SameField && std::getenv("NPGS_PLANET_FULL_UPDATE") == nullptr;
    const bool SparseSources = Incremental && ReuseResidual && SamePhysical;
    if (SparseSources && (!SameJoints || !SameWorldlines))
    {
        std::unordered_set<std::uint32_t> Changed;
        for (const auto& Update : Updates) Changed.insert(Update.Source.x);
        const auto& Motions = *_CatalogFrame.Motions;
        for (std::uint32_t Source = 0; Source < Sky->Sources.size(); ++Source)
            for (auto Motion = Sky->Sources[Source].Star.Motion; Motion != 0; Motion = Motions[Motion].Parent)
                if (Motions[Motion].Kind != 0u)
                {
                    if (Changed.insert(Source).second)
                        Updates.push_back({glm::uvec4(Source, 0u, 0u, 0u), glm::vec4(0.0f)});
                    // y=1 schedules the old angular bin if the source has moved.
                    Updates.push_back({glm::uvec4(Source, 1u, 0u, 0u), glm::vec4(0.0f)});
                    break;
                }
    }
    Incremental=SparseSources;
    if (Incremental && Updates.empty()) { PreviousVersion = Sky->Version; return; }
    if (Incremental)
    {
        auto Bytes = Updates.size() * sizeof(FLightUpdate);
        auto& Buffer = PlanetUpdateBuffers[CurrentFrame];
        if (Bytes > _PlanetUpdateBytes[CurrentFrame])
        {
            Buffer = MakeCatalogBuffer(Bytes, vk::BufferUsageFlagBits::eStorageBuffer);
            Buffer->EnablePersistentMapping();
            BindCatalogBuffer(CurrentFrame, 28, *Buffer);
            _PlanetUpdateBytes[CurrentFrame] = Bytes;
        }
        Buffer->CopyData(0, 0, Bytes, Updates.data());
    }
    const std::size_t PrefixBytes = World::PlanetAngularPrefix * sizeof(std::uint32_t);
    const auto AngularBytes = PrefixBytes
        + (19u * World::PlanetAngularBins + 256u + 3u * Sky->Sources.size()) * sizeof(std::uint32_t);
    if (AngularBytes > _PlanetAngularBytes[CurrentFrame])
    {
        PlanetAngularBuffers[CurrentFrame] = MakeCatalogBuffer(AngularBytes, vk::BufferUsageFlagBits::eStorageBuffer);
        BindCatalogBuffer(CurrentFrame, 30, *PlanetAngularBuffers[CurrentFrame]);
        _PlanetAngularBytes[CurrentFrame] = AngularBytes;
    }
    unsigned Timing = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Timing + 1 < WorldTimingStride;
    auto Layout = PipelineManager->GetPipelineLayout("PlanetLightingPipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("PlanetLightingPipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
        CatalogComputeShaders[5]->GetDescriptorSets(CurrentFrame), {});
    auto Barrier = [&] {
        vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eFragmentShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    };
    Barrier();
    auto Count = std::uint32_t(Sky->Sources.size());
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        Timing = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing);
        if (std::getenv("NPGS_FRAME_PROFILE"))
        {
            auto Anchor = _CatalogFrame.Camera.RelativeTo(Sky->Origin);
            const auto& Frame = _CatalogFrame.PlanetFrames[Index];
            auto Delta = Anchor + glm::dvec3(Frame.PositionHigh) + glm::dvec3(Frame.PositionLow);
            std::cout << "PLANET_LIGHT sources=" << Count << " incremental=" << Incremental
                << " anchor_m=" << glm::length(Delta) << " beta=" << glm::length(glm::vec3(Frame.Velocity))
                << " root_near_m=" << Sky->Nodes[0].Distance.x << std::endl;
        }
        glm::uvec4 Args(Index,0u,Count,(ReuseResidual ? 6u : 2u)|(SparseSources ? 8u : 0u)
            |(std::getenv("NPGS_LIGHT_DIRECT_COLUMNS") ? 0u : 32u));
        vk::MemoryBarrier2 Reset(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reset));
        std::array<glm::uvec4,2> Header{glm::uvec4(0u,0u,Count,std::uint32_t(_CatalogFrame.PlanetCandidates.size())),
            glm::uvec4(ReuseResidual ? 0u : 1u,0u,0u,0u)};
        CommandBuffer.updateBuffer(*PlanetPhotonBuffers[CurrentFrame]->GetBuffer(),0,sizeof(Header),Header.data());
        CommandBuffer.fillBuffer(*PlanetAngularBuffers[CurrentFrame]->GetBuffer(),
            PrefixBytes,World::PlanetAngularBins*sizeof(std::uint32_t),0u);
        if(SparseSources)
        {
            auto Flags=PrefixBytes
                +(18u*World::PlanetAngularBins+256u+2u*Sky->Sources.size())*sizeof(std::uint32_t);
            if(Count) CommandBuffer.fillBuffer(*PlanetAngularBuffers[CurrentFrame]->GetBuffer(),Flags,
                Sky->Sources.size()*sizeof(std::uint32_t),0u);
        }
        if(ReuseResidual)
        {
            auto Dirty=PrefixBytes
                +(18u*World::PlanetAngularBins+256u+3u*Sky->Sources.size())*sizeof(std::uint32_t);
            CommandBuffer.fillBuffer(*PlanetAngularBuffers[CurrentFrame]->GetBuffer(),Dirty,
                World::PlanetAngularBins*sizeof(std::uint32_t),0xffffffffu);
        }
        Barrier();
        auto PhotonLayout = PipelineManager->GetPipelineLayout("PlanetPhotonPipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetPhotonPipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,PhotonLayout,0,
            CatalogComputeShaders[7]->GetDescriptorSets(CurrentFrame),{});
        if(SparseSources)
        {
            auto MarkArgs=Args;
            MarkArgs.y=9u;MarkArgs.z=std::uint32_t(Updates.size());
            CommandBuffer.pushConstants(PhotonLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(MarkArgs),&MarkArgs);
            if(MarkArgs.z) CommandBuffer.dispatch((MarkArgs.z+255u)/256u,1,1);
            Barrier();
        }
        CommandBuffer.pushConstants(PhotonLayout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
        if (Count) CommandBuffer.dispatch((Count + 255u) / 256u, 1, 1);
        Barrier();
        if (Timed)
        {
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing + 1);
            WorldTimingPasses[CurrentFrame].push_back(47);
        }
        Timing = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetLightingPipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[5]->GetDescriptorSets(CurrentFrame),{});
        if (Timed) WorldTimingPasses[CurrentFrame].push_back(49);
        unsigned LightDetailTiming = 0;
        auto BeginLightDetail = [&] {
            LightDetailTiming = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
            if (Timed && LightDetailTiming + 1 < WorldTimingStride)
                CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                    _WorldTimingPool, WorldTimingStride * CurrentFrame + LightDetailTiming);
        };
        auto EndLightDetail = [&](unsigned Pass) {
            if (!Timed || LightDetailTiming + 1 >= WorldTimingStride) return;
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + LightDetailTiming + 1);
            WorldTimingPasses[CurrentFrame].push_back(Pass);
        };
        const std::array<std::uint32_t,6> AngularDispatch{96u,1u,(Count+255u)/256u,24576u,1u,96u};
        for (std::uint32_t Phase=2;Phase<=7;++Phase)
        {
            if(ReuseResidual && Phase==5u)
            {
                Args.y=10u;
                CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
                CommandBuffer.dispatch(96u,1,1);
                Barrier();
            }
            if (Phase == 6u)
            {
                BeginLightDetail();
                Args.y=11u;
                CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
                CommandBuffer.dispatch(96u,1,1);
                Barrier();
            }
            Args.y=Phase;
            Args.z=SparseSources && Phase==5u ? std::uint32_t(Updates.size()) : Count;
            CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
            auto Groups=SparseSources && Phase==5u ? std::uint32_t(Updates.size()) : AngularDispatch[Phase-2];
            if(Groups) CommandBuffer.dispatch(Groups,1,1);
            Barrier();
            if (Phase == 6u) EndLightDetail(60);
        }
        Args.y = 0;
        CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
        if (Count) CommandBuffer.dispatch((Count + 255u) / 256u,1,1);
        Barrier();
        BeginLightDetail();
        // Reduce the fine angular bins into positive moments for this receiver.
        Args.y=13u;
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
        CommandBuffer.dispatch(6u,1,1);
        Barrier();
        EndLightDetail(65);
        if((Args.w&32u)!=0u && _CatalogFrame.Planets->Entries[Index].Shape.z>0.0f)
        {
            BeginLightDetail();
            Args.y=12u;
            CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
            CommandBuffer.dispatch(18u,1,1);
            Barrier();
            EndLightDetail(66);
        }
        BeginLightDetail();
        Args.y = 1;
        const char* GroupOverride=std::getenv("NPGS_INCIDENT_GROUP_SIZE");
        unsigned GroupSize=GroupOverride ? unsigned(std::atoi(GroupOverride)) : 64u;
        unsigned IncidentPass=(Args.w&32u)==0u ? 5u : GroupSize==32u ? 16u : GroupSize==64u ? 17u : GroupSize==128u ? 18u : 5u;
        auto IncidentName=std::string(CatalogComputeNames[IncidentPass])+"Pipeline";
        auto IncidentLayout=PipelineManager->GetPipelineLayout(IncidentName);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline(IncidentName));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,IncidentLayout,0,
            CatalogComputeShaders[IncidentPass]->GetDescriptorSets(CurrentFrame),{});
        CommandBuffer.pushConstants(IncidentLayout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), &Args);
        const auto& Planet=_CatalogFrame.Planets->Entries[Index];
        auto Cells=PlanetHasIncidentVolume(Planet)
            ? PlanetLightCells
            : std::size_t(World::PlanetLightLongitude*World::PlanetLightLatitude);
        CommandBuffer.dispatch(std::uint32_t(Cells), 1, 1);
        Barrier();
        EndLightDetail(61);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetLightingPipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[5]->GetDescriptorSets(CurrentFrame),{});
        Args.y=8;
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
        CommandBuffer.dispatch((std::max(Count,24576u)+255u)/256u,1,1);
        Barrier();
        if (Timed)
        {
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing + 1);

        }
    }
    _PlanetSkyDeltaBaseRevision[CurrentFrame]=ReuseResidual ? Stamp.Revision : 0;
    Stamp = {++_PlanetLightRevision, _FrameWorldScene.FrameTime, _CatalogFrame.PlanetCandidates, Versions};
    _PlanetLightJoints[CurrentFrame] = _CatalogFrame.JointMotions;
    Inputs.Clock = Clock;
    Inputs.ObservationMode = ObservationMode;
    Inputs.MotionRevision = _CatalogFrame.MotionRevision;
    Inputs.ObservationRevision = _CatalogFrame.ObservationRevision;
    Inputs.Worldlines = _CatalogFrame.MotionWorldlines;
    Inputs.UnitsPerMeter = _CatalogFrame.Photometry.w;
    Inputs.MaterialGeneration = _CatalogFrame.Materials->Generation;
    Inputs.MaterialVersions = _CatalogFrame.Materials->Versions;
    Inputs.Positions = _CatalogFrame.PlanetPositions;
    Inputs.Frames = _CatalogFrame.PlanetFrames;
    if (!ReuseResidual) Regions=_CatalogFrame.PlanetFrames;
    PreviousSky = Sky;
    PreviousVersion = Sky->Version;
}

void FBlackHoleRenderer::InitializePlanetResponseResources(vk::CommandBuffer CommandBuffer)
{
    if (PlanetResponseImage) return;
    VmaAllocationCreateInfo Allocation{};
    Allocation.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    auto CreateImage = [&](vk::Format Format, unsigned Depth,
        std::unique_ptr<Grt::FVulkanImage>& Image, std::unique_ptr<Grt::FVulkanImageView>& View) {
        vk::ImageCreateInfo Info({}, vk::ImageType::e3D, Format, vk::Extent3D(PlanetPath::PlanetPathSuns*PlanetPath::PlanetPathAzimuths,PlanetPath::PlanetPathViews,Depth),
            1, 1, vk::SampleCountFlagBits::e1, vk::ImageTiling::eOptimal,
            vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled | vk::ImageUsageFlagBits::eTransferSrc);
        Image = std::make_unique<Grt::FVulkanImage>(Allocation, Info);
        View = std::make_unique<Grt::FVulkanImageView>(*Image, vk::ImageViewType::e3D, Format,
            vk::ComponentMapping{}, vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor,0,1,0,1));
        vk::ImageMemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eTopOfPipe, {},
            vk::PipelineStageFlagBits2::eComputeShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite,
            vk::ImageLayout::eUndefined, vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED, **Image,
            vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor,0,1,0,1));
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Barrier));
    };
    CreateImage(vk::Format::eR16G16B16A16Sfloat,PlanetPath::PlanetPathSlots*PlanetPath::PlanetPathSlotDepth,
        PlanetResponseImage,PlanetResponseView);
    PlanetPathGeometryBuffer=std::make_unique<Grt::FDeviceLocalBuffer>(
        std::size_t(PlanetPath::PlanetPathSlots)*PlanetPath::PlanetPathViews*PlanetPath::PlanetPathGeometryStride*sizeof(glm::vec4),
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc);
    vk::SamplerCreateInfo SamplerInfo({},vk::Filter::eLinear,vk::Filter::eLinear,
        vk::SamplerMipmapMode::eNearest,vk::SamplerAddressMode::eClampToEdge,
        vk::SamplerAddressMode::eClampToEdge,vk::SamplerAddressMode::eClampToEdge);
    PlanetResponseSampler = std::make_unique<Grt::FVulkanSampler>(SamplerInfo);
    PlanetRayMeasureBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(128*64*2*sizeof(glm::vec4),
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc);
    PlanetResidualBuffer = std::make_unique<Grt::FDeviceLocalBuffer>(128*64*6*sizeof(glm::vec4),
        vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferSrc);
    for (std::uint32_t Frame=0;Frame<Config::Graphics::kMaxFrameInFlight;++Frame)
    {
        BindCatalogBuffer(Frame,43,*PlanetRayMeasureBuffer);
        BindCatalogBuffer(Frame,44,*PlanetResidualBuffer);
        BindCatalogBuffer(Frame,41,*PlanetPathGeometryBuffer);
        auto Bind=[&](Art::FShader* Shader) {
            if(Shader->HasDescriptorBinding(0,40))
                Shader->WriteDynamicDescriptors(0,40,Frame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetResponseSampler,**PlanetResponseView,vk::ImageLayout::eGeneral}});
            if(Shader->HasDescriptorBinding(0,42))
                Shader->WriteDynamicDescriptors(0,42,Frame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**PlanetResponseView,vk::ImageLayout::eGeneral}});
        };
        for(auto* Shader:CatalogComputeShaders) Bind(Shader);
        for(auto* Shader:WorldTransportShaders) Bind(Shader);
        for(auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
            StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
    }
}

static std::array<glm::vec4,6> PlanetResponseKey(const World::FPlanetGpu& Planet)
{
    float Lower=Planet.Ocean.x>0.0f ? std::max(Planet.TerrainBounds.x,Planet.Terrain.z) : Planet.TerrainBounds.x;
    return {Planet.Shape,Planet.Rayleigh,Planet.MieScattering,Planet.MieExtinction,Planet.Absorption,glm::vec4(Lower,0,0,0)};
}

std::uint32_t FBlackHoleRenderer::RecordPlanetResponse(vk::CommandBuffer CommandBuffer, std::uint32_t Index)
{
    const auto& Planet = _CatalogFrame.Planets->Entries[Index];
    auto Key=PlanetResponseKey(Planet);
    float Lower=Key[5].x;
    if(!(Planet.Shape.w>0.0f && Planet.Shape.y>=0.95f && Planet.Shape.y<=1.0f
        && Planet.Shape.z>Lower && PlanetCommonGasProfile(Planet)
        && glm::vec3(Planet.Rayleigh)!=glm::vec3(0.0f)
        && glm::vec3(Planet.MieScattering)==glm::vec3(0.0f))) return PlanetPath::PlanetPathSlots;
    glm::vec3 Beta=glm::vec3(Planet.Rayleigh+Planet.MieExtinction+Planet.Absorption);
    float Tangent=std::sqrt(6.28318530718f*(Planet.Shape.x+Lower)*Planet.Rayleigh.w)
        *std::exp(-Lower/Planet.Rayleigh.w)*0.5f*(1.0f+Planet.Shape.y);
    // This is the error domain of the half-precision response, not a physical
    // atmosphere limit. Other profiles still use the finite transport solver.
    if(Tangent*std::max({Beta.r,Beta.g,Beta.b})>64.0f) return PlanetPath::PlanetPathSlots;
    for(std::uint32_t Slot=0;Slot<_PlanetResponseSlots.size();++Slot)
        if(_PlanetResponseSlots[Slot].Used && _PlanetResponseSlots[Slot].Key==Key)
        {
            _PlanetResponseSlots[Slot].Pinned=true;
            _PlanetResponseSlots[Slot].Used=++_PlanetResponseClock;
            return Slot;
        }
    auto Oldest=_PlanetResponseSlots.end();
    for(auto Slot=_PlanetResponseSlots.begin();Slot!=_PlanetResponseSlots.end();++Slot)
        if(!Slot->Pinned && (Oldest==_PlanetResponseSlots.end() || Slot->Used<Oldest->Used)) Oldest=Slot;
    if(Oldest==_PlanetResponseSlots.end()) return PlanetPath::PlanetPathSlots;
    std::uint32_t Slot=std::uint32_t(Oldest-_PlanetResponseSlots.begin());
    for(unsigned Pass : {25u,10u})
    {
        vk::MemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eComputeShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Barrier));
        auto Name=std::string(CatalogComputeNames[Pass])+"Pipeline";
        auto Layout=PipelineManager->GetPipelineLayout(Name);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline(Name));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[Pass]->GetDescriptorSets(CurrentFrame),{});
        std::array<std::uint32_t,2> Args{Index,Slot};
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),Args.data());
        CommandBuffer.dispatch(Pass==25 ? PlanetPath::PlanetPathViews
            : PlanetPath::PlanetPathSuns*PlanetPath::PlanetPathAzimuths,Pass==25 ? 1u : PlanetPath::PlanetPathViews,1);
    }
    Oldest->Key=Key;
    Oldest->Used=++_PlanetResponseClock;
    Oldest->Pinned=true;
    return Slot;
}

void FBlackHoleRenderer::RecordPlanetResponses(vk::CommandBuffer CommandBuffer)
{
    for(auto& Slot:_PlanetResponseSlots) Slot.Pinned=false;
    // Pin every still-needed model before selecting a victim. Candidate order
    // cannot evict a model that will be queried later in this same frame.
    for(auto Index:_CatalogFrame.PlanetCandidates)
        for(auto& Slot:_PlanetResponseSlots)
            if(Slot.Used && Slot.Key==PlanetResponseKey(_CatalogFrame.Planets->Entries[Index])) Slot.Pinned=true;
    std::vector<glm::uvec2> Mappings(std::max<std::size_t>(1,_CatalogFrame.PlanetCandidates.size()),
        glm::uvec2(0xffffffffu,PlanetPath::PlanetPathSlots));
    // PreparePlanetFarUpload writes this residency only into its GPU copy;
    // the catalog's physical frame retains its original State.w.
    for(std::size_t Receiver=0;Receiver<_CatalogFrame.PlanetCandidates.size();++Receiver)
    {
        auto Index=_CatalogFrame.PlanetCandidates[Receiver];
        Mappings[Receiver]=glm::uvec2(Index,RecordPlanetResponse(CommandBuffer,Index));
    }
    EnsureCatalogBuffer(59,Mappings.size()*sizeof(glm::uvec2),PlanetResponseMappingBuffers);
    PlanetResponseMappingBuffers[CurrentFrame]->CopyData(0,0,Mappings.size()*sizeof(glm::uvec2),Mappings.data());
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
}

void FBlackHoleRenderer::RecordPlanetResponseProjection(vk::CommandBuffer CommandBuffer, std::uint32_t Index)
{
    for (unsigned Pass=11;Pass<=12;++Pass)
    {
        vk::MemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eComputeShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Barrier));
        auto Name=std::string(CatalogComputeNames[Pass])+"Pipeline";
        auto Layout=PipelineManager->GetPipelineLayout(Name);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline(Name));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[Pass]->GetDescriptorSets(CurrentFrame),{});
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch(Pass==11 ? 128 : 64,Pass==11 ? 1 : 128,1);
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
}

void FBlackHoleRenderer::RecordPlanetSkyViews(vk::CommandBuffer CommandBuffer)
{
    if (!_CatalogFrame.Sky || _CatalogFrame.PlanetCandidates.empty()) return;
    InitializePlanetResponseResources(CommandBuffer);
    auto& Stamp = _PlanetSkyStamps[CurrentFrame];
    auto& Frames = _PlanetSkyFrames[CurrentFrame];
    const auto& LightStamp = _PlanetLightingStamps[CurrentFrame];
    const bool Volumetric=_FrameWorldScene.PlanetVolumetricClouds!=0;
    bool FluxChanged=_PlanetSkyFluxSerial[CurrentFrame]!=_PlanetCloudFluxSerial[CurrentFrame]
        || _PlanetSkyVolumeClouds[CurrentFrame]!=Volumetric;
    bool LightChanged = Stamp.Revision != LightStamp.Revision || Stamp.Time != LightStamp.Time
        || Stamp.Candidates != LightStamp.Candidates || Stamp.Versions != LightStamp.Versions;
    if (Frames.size() < _CatalogFrame.PlanetFrames.size()) Frames.resize(_CatalogFrame.PlanetFrames.size());
    unsigned Timing = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Timing + 1 < WorldTimingStride, Wrote = false;
    if (Timed) WorldTimingPasses[CurrentFrame].push_back(48);
    unsigned DetailTiming=0;
    auto BeginDetail=[&]()
    {
        DetailTiming=2+2*unsigned(WorldTimingPasses[CurrentFrame].size());
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool,WorldTimingStride*CurrentFrame+DetailTiming);
    };
    auto EndDetail=[&](unsigned Pass)
    {
        if (!Timed) return;
        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool,WorldTimingStride*CurrentFrame+DetailTiming+1);
        WorldTimingPasses[CurrentFrame].push_back(Pass);
    };
    for (auto Index : _CatalogFrame.PlanetCandidates)
    {
        const auto& Frame = _CatalogFrame.PlanetFrames[Index];
        if (!LightChanged && !FluxChanged && SamePlanetNearFrame(Frame, Frames[Index])) continue;
        const auto& Planet = _CatalogFrame.Planets->Entries[Index];
        bool CameraSky = PlanetUsesCameraSky(Planet);
        bool FiniteSource = PlanetCommonGasProfile(Planet);
        if (!CameraSky && !FiniteSource)
        {
            Frames[Index] = Frame;
            continue;
        }
        if (Timed && !Wrote) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing);
        Wrote = true;
        if (!CameraSky)
        {
            // Only the finite source along camera rays is consumed. Its angular
            // grid reads the incident field directly and has no ground projection.
            BeginDetail();
            auto Layout = PipelineManager->GetPipelineLayout("PlanetSkyViewPipeline");
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("PlanetSkyViewPipeline"));
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
                CatalogComputeShaders[6]->GetDescriptorSets(CurrentFrame), {});
            std::array<std::uint32_t,3> Args{Index, PlanetPath::PlanetPathSlots, 8u};
            CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Args), Args.data());
            CommandBuffer.dispatch(16, 8, 1);
            EndDetail(58);
            Frames[Index] = Frame;
            continue;
        }
        BeginDetail();
        std::uint32_t ResponseSlot=RecordPlanetResponse(CommandBuffer,Index);
        if (ResponseSlot<4) RecordPlanetResponseProjection(CommandBuffer,Index);
        EndDetail(56);
        BeginDetail();
        auto GroundLayout=PipelineManager->GetPipelineLayout("PlanetGroundBoundsPipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetGroundBoundsPipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,GroundLayout,0,
            CatalogComputeShaders[14]->GetDescriptorSets(CurrentFrame),{});
        CommandBuffer.pushConstants(GroundLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch(64,64,1);
        EndDetail(57);
        BeginDetail();
        bool SharedResponse=ResponseSlot<4;
        bool Ocean=World::PlanetHasWaterReflection(Planet);
        unsigned Pass=SharedResponse ? 13 : 6;
        auto Name=std::string(CatalogComputeNames[Pass])+"Pipeline";
        auto ActiveLayout=PipelineManager->GetPipelineLayout(Name);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline(Name));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,ActiveLayout,0,
            CatalogComputeShaders[Pass]->GetDescriptorSets(CurrentFrame),{});
        bool Linear=(ResponseSlot<4 || (Planet.Shape.w>0.0f && Planet.Shape.z==0.0f))
            && !Ocean;
        bool Incremental=Linear && LightChanged && Stamp.Revision!=0
            && Stamp.Revision==_PlanetSkyDeltaBaseRevision[CurrentFrame]
            && Stamp.Candidates==LightStamp.Candidates && Stamp.Versions==LightStamp.Versions
            && SamePlanetNearFrame(Frame,Frames[Index])
            && std::getenv("NPGS_SKY_FORCE_FULL")==nullptr;
        bool ResidualOnly=Linear && FluxChanged && !LightChanged && Stamp.Revision!=0
            && SamePlanetNearFrame(Frame,Frames[Index])
            && std::getenv("NPGS_SKY_FORCE_FULL")==nullptr;
        std::array<std::uint32_t,3> Args{Index,ResponseSlot,
            Linear ? (ResidualOnly ? 7u : Incremental ? 3u : 2u) : 0u};
        CommandBuffer.pushConstants(ActiveLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),Args.data());
        CommandBuffer.dispatch(64, 16, 1);
        EndDetail(58);
        bool DiffuseOcean=Planet.Shape.w>0.0f && Planet.Ocean.w>0.0f && PlanetHasDiffuseField(Planet);
        if (SharedResponse && Ocean && !DiffuseOcean)
        {
            auto Barrier=[&](bool Indirect) {
                vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,
                    vk::AccessFlagBits2::eShaderWrite,
                    vk::PipelineStageFlagBits2::eComputeShader | (Indirect ? vk::PipelineStageFlagBits2::eDrawIndirect : vk::PipelineStageFlagBits2::eNone),
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite
                        | (Indirect ? vk::AccessFlagBits2::eIndirectCommandRead : vk::AccessFlagBits2::eNone));
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
            };
            auto Bind=[&](unsigned Stage) {
                auto StageName=std::string(CatalogComputeNames[Stage])+"Pipeline";
                auto Layout=PipelineManager->GetPipelineLayout(StageName);
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline(StageName));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
                    CatalogComputeShaders[Stage]->GetDescriptorSets(CurrentFrame),{});
                CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),Args.data());
            };
            Barrier(false);
            BeginDetail();
            Bind(20);
            CommandBuffer.dispatch(1,1,1);
            EndDetail(62);
            Barrier(true);
            for(unsigned Stage=0;Stage<4;++Stage)
            {
                BeginDetail();
                Bind(Stage<3 ? 21+Stage : 19);
                CommandBuffer.dispatchIndirect(*PlanetOceanWorkBuffers[CurrentFrame]->GetBuffer(),16u*Stage);
                EndDetail(63+Stage);
                Barrier(false);
            }
        }
        BeginDetail();
        vk::MemoryBarrier2 SkyReady(vk::PipelineStageFlagBits2::eComputeShader,
            vk::AccessFlagBits2::eShaderWrite,vk::PipelineStageFlagBits2::eComputeShader,
            vk::AccessFlagBits2::eShaderRead);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(SkyReady));
        auto SlopeLayout=PipelineManager->GetPipelineLayout("PlanetSkySlopePipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetSkySlopePipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,SlopeLayout,0,
            CatalogComputeShaders[15]->GetDescriptorSets(CurrentFrame),{});
        CommandBuffer.pushConstants(SlopeLayout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch(64,16,1);
        EndDetail(59);
        Frames[Index] = Frame;
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    Stamp = LightStamp;
    _PlanetSkyFluxSerial[CurrentFrame]=_PlanetCloudFluxSerial[CurrentFrame];
    _PlanetSkyVolumeClouds[CurrentFrame]=Volumetric;
    if (Timed && !Wrote) WorldTimingPasses[CurrentFrame].pop_back();
    if (Timed && Wrote)
    {
        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing + 1);

    }
}

void FBlackHoleRenderer::RecordCatalog(vk::CommandBuffer CommandBuffer)
{
    std::array<glm::uvec4, 4> Commands{glm::uvec4(6, 0, 0, 0), glm::uvec4(6, 0, 0, _CatalogGpuCapacity[CurrentFrame]), glm::uvec4(6 * 32 * 32 * 6, 0, 0, 2 * _CatalogGpuCapacity[CurrentFrame]), glm::uvec4(0)};
    auto Work = *CatalogWorkBuffers[CurrentFrame]->GetBuffer();
    if (!_CatalogInitialized[CurrentFrame])
    {
        CommandBuffer.fillBuffer(Work, sizeof(Commands), VK_WHOLE_SIZE, 0);
        _CatalogInitialized[CurrentFrame] = true;
    }
    CommandBuffer.updateBuffer(Work, 0, sizeof(Commands), Commands.data());
    auto Barrier = [&](vk::PipelineStageFlags2 Source, vk::AccessFlags2 Access,
                       vk::PipelineStageFlags2 Target, vk::AccessFlags2 TargetAccess) {
        vk::MemoryBarrier2 Ready(Source, Access, Target, TargetAccess);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    };
    Barrier(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    auto Dispatch = [&](unsigned Pass, std::uint32_t Count) {
        auto Name = std::string(CatalogComputeNames[Pass]) + "Pipeline";
        auto Layout = PipelineManager->GetPipelineLayout(Name);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline(Name));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
            CatalogComputeShaders[Pass]->GetDescriptorSets(CurrentFrame), {});
        CommandBuffer.dispatch((Count + 127) / 128, 1, 1);
    };
    auto DrawSources = _CatalogResidentSlots + _CatalogFrame.UnresolvedSourceCount()
        + std::uint32_t(_CatalogFrame.SystemPhotometries.size());
    if (DrawSources > 0) Dispatch(0, DrawSources);
    Barrier(vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eVertexShader | vk::PipelineStageFlagBits2::eFragmentShader
            | vk::PipelineStageFlagBits2::eDrawIndirect,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eIndirectCommandRead);
}

void FBlackHoleRenderer::RecordWorldSkyCache(vk::CommandBuffer CommandBuffer)
{
    auto& Rebuild = _SkyBoundsRebuild[CurrentFrame];
    auto& Updates = _SkyBoundsUpdates[CurrentFrame];
    if (!Rebuild && Updates.empty()) return;
    unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
    if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
    auto Barrier = [&](vk::PipelineStageFlags2 Source, vk::AccessFlags2 Access,
                       vk::PipelineStageFlags2 Target, vk::AccessFlags2 TargetAccess) {
        vk::MemoryBarrier2 Ready(Source, Access, Target, TargetAccess);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    };
    Barrier(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    auto Layout = PipelineManager->GetPipelineLayout("WorldSkyCachePipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("WorldSkyCachePipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
        CatalogComputeShaders[1]->GetDescriptorSets(CurrentFrame), {});
    auto CopyNodes = [&](std::uint32_t First, std::uint32_t Count) {
        if (Count == 0) return;
        std::array<std::uint32_t, 2> Range{First, Count};
        CommandBuffer.pushConstants(Layout, vk::ShaderStageFlagBits::eCompute, 0, sizeof(Range), Range.data());
        CommandBuffer.dispatch((Count + 127) / 128, 1, 1);
    };
    if (Rebuild)
        CopyNodes(0, static_cast<std::uint32_t>(_CatalogFrame.Sky->Nodes.size()));
    else
    {
        std::sort(Updates.begin(), Updates.end());
        std::uint32_t First = Updates.front(), Last = First;
        for (auto Index : Updates)
        {
            // 合并间隔不足一个工作组的节点，避免逐祖先 dispatch。
            if (Index - Last > 128)
            {
                CopyNodes(First, Last - First + 1);
                First = Index;
            }
            Last = Index;
        }
        CopyNodes(First, Last - First + 1);
    }
    Barrier(vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eAllGraphics,
        vk::AccessFlagBits2::eShaderRead);
    Rebuild = false;
    Updates.clear();
    if (Timed)
    {
        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
        WorldTimingPasses[CurrentFrame].push_back(22);
    }
}

void FBlackHoleRenderer::RecordWorldScene(vk::CommandBuffer CommandBuffer)
{
    bool PlanetMaterials = _CatalogFrame.Planets && !_CatalogFrame.Planets->Entries.empty();
    unsigned TerminalPass = PlanetMaterials ? FinishPass : FinishNonplanetPass;
    if (!_WorldTransportRegions.empty()) CreateWorldTransportPipelines();
    if (_DemoBackground == 0)
    {
        RecordPlanetCaches(CommandBuffer);
        RecordPlanetResponses(CommandBuffer);
        if (_CatalogFrame.Sky) RecordWorldSkyCache(CommandBuffer);
        RecordPlanetLighting(CommandBuffer);
        RecordPlanetCloudShape(CommandBuffer);
        RecordPlanetWeather(CommandBuffer);
        RecordPlanetCloudShadows(CommandBuffer);
        RecordPlanetCloudFlux(CommandBuffer);
        RecordPlanetFarPhotometry(CommandBuffer);
        RecordPlanetSkyViews(CommandBuffer);
        if (_CatalogFrame.StarCount > 0) RecordCatalog(CommandBuffer);
    }
    else if (_CatalogFrame.Sky) RecordWorldSkyCache(CommandBuffer);
    RecordWorldFarCache(CommandBuffer);
    const bool hasTransport = !_WorldTransportRegions.empty();
    const auto& CoverageLayout = WorldCoverageLayouts[CurrentFrame];
    if (CoverageLayout.ProxyBytes || CoverageLayout.OrbitBytes)
    {
        const auto DepthBytes = CoverageLayout.OrbitBytes
            ? CoverageLayout.OrbitOffset + CoverageLayout.OrbitBytes - CoverageLayout.MaskBytes
            : CoverageLayout.ProxyBytes;
        vk::BufferMemoryBarrier2 ProxyReset(vk::PipelineStageFlagBits2::eFragmentShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite,
            vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *WorldCoverageBuffers[CurrentFrame]->GetBuffer(),
            CoverageLayout.MaskBytes, DepthBytes);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setBufferMemoryBarriers(ProxyReset));
        CommandBuffer.fillBuffer(*WorldCoverageBuffers[CurrentFrame]->GetBuffer(),
            CoverageLayout.MaskBytes, DepthBytes, 0x3f800000u);
        vk::MemoryBarrier2 ProxyReady(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eFragmentShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(ProxyReady));
    }
    vk::ImageMemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone,
        vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
        vk::ImageLayout::eUndefined, vk::ImageLayout::eColorAttachmentOptimal,
        vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *BlackHoleAttachment->GetImage(), SubresourceRange);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Barrier));
    vk::ImageMemoryBarrier2 DepthReady(
        vk::PipelineStageFlagBits2::eEarlyFragmentTests | vk::PipelineStageFlagBits2::eLateFragmentTests,
        vk::AccessFlagBits2::eDepthStencilAttachmentWrite,
        vk::PipelineStageFlagBits2::eEarlyFragmentTests | vk::PipelineStageFlagBits2::eLateFragmentTests,
        vk::AccessFlagBits2::eDepthStencilAttachmentRead | vk::AccessFlagBits2::eDepthStencilAttachmentWrite,
        vk::ImageLayout::eUndefined, vk::ImageLayout::eDepthStencilAttachmentOptimal,
        vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *WorldDepthAttachment->GetImage(),
        vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eDepth | vk::ImageAspectFlagBits::eStencil, 0, 1, 0, 1));
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(DepthReady));
    vk::RenderingAttachmentInfo DepthInfo;
    DepthInfo.setImageView(*WorldDepthAttachment->GetImageView())
        .setImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eClear).setStoreOp(vk::AttachmentStoreOp::eStore)
        .setClearValue(vk::ClearValue(vk::ClearDepthStencilValue(1.0f, 0)));
    vk::RenderingInfo RenderingInfo = vk::RenderingInfo()
        .setRenderArea(vk::Rect2D({0, 0}, _WindowSize)).setLayerCount(1)
        .setColorAttachments(BlackHoleAttachmentInfo).setPDepthAttachment(&DepthInfo);
    RenderingInfo.setPStencilAttachment(&DepthInfo);
    vk::Viewport Viewport(0.0f, float(_WindowSize.height), float(_WindowSize.width),
                          -float(_WindowSize.height), 0.0f, 1.0f);
    vk::Rect2D Scissor({0, 0}, _WindowSize);
    CommandBuffer.setViewport(0, 1, &Viewport);
    CommandBuffer.setScissor(0, 1, &Scissor);
    CommandBuffer.beginRendering(RenderingInfo);
    CommandBuffer.bindVertexBuffers(0, *QuadOnlyVertexBuffer->GetBuffer(), Offset);
    // 屏幕外包矩形覆盖全屏不代表每条光线都进入引力域。
    bool FullTransport = (_FrameWorldScene.CameraDomain != 0 || _FrameWorldScene.OtherUniverse())
        && _WorldTransportRegions.size() == 1
        && _WorldTransportRegions.front().Width == int(_WindowSize.width)
        && _WorldTransportRegions.front().Height == int(_WindowSize.height);
    // Catalog radiance is drawn by the source lists. Its empty background is
    // exactly black, including the zero-crossing debug view.
    const bool texturedSky = _DemoBackground == 1 || (_DemoBackground == 0 && _CatalogFrame.StarCount == 0);
    if (!FullTransport && (texturedSky || _FrameWorldScene.Debug != 0))
    {
        // 平直背景与均匀云独立编译，不让未覆盖像素进入黑洞积分程序。
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, WorldFlatPipeline);
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldFlatPipelineLayout, 0,
                                         WorldFlatShader->GetDescriptorSets(CurrentFrame), {});
        CommandBuffer.draw(6, 1, 0, 0);
    }
    CommandBuffer.endRendering();
    DepthInfo.setLoadOp(vk::AttachmentLoadOp::eLoad);
    auto ColorLoad = BlackHoleAttachmentInfo;
    ColorLoad.setLoadOp(vk::AttachmentLoadOp::eLoad);
    RenderingInfo.setColorAttachments(ColorLoad).setPDepthAttachment(nullptr);
    vk::MemoryBarrier2 StateReady(
        vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eColorAttachmentOutput
            | vk::PipelineStageFlagBits2::eEarlyFragmentTests | vk::PipelineStageFlagBits2::eLateFragmentTests,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eColorAttachmentWrite
            | vk::AccessFlagBits2::eDepthStencilAttachmentWrite,
        vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eColorAttachmentOutput
            | vk::PipelineStageFlagBits2::eEarlyFragmentTests | vk::PipelineStageFlagBits2::eLateFragmentTests
            | vk::PipelineStageFlagBits2::eVertexShader | vk::PipelineStageFlagBits2::eDrawIndirect,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eIndirectCommandRead |
            vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite
            | vk::AccessFlagBits2::eDepthStencilAttachmentRead | vk::AccessFlagBits2::eDepthStencilAttachmentWrite);
    const auto LocalKinds = WorldLocalKinds();
    bool LocalQueued = true;
    if (const char* Override = std::getenv("NPGS_WORLD_LOCAL_QUEUE")) LocalQueued = std::atoi(Override) != 0;
    const std::array<std::size_t, 11> PassOrder{InitPass, StationaryPass, SeparatedPass, BinaryPass, ResumePass,
        PlanetMaterials ? SegmentPass : SegmentNonplanetPass,
        StationaryPass, SeparatedPass, BinaryPass, TerminalPass, SkyPass};
    bool Precompute = _FrameBlackHoleArgs.Prepass != 0;
    if (const char* Override = std::getenv("NPGS_WORLD_PREPASS")) Precompute = std::atoi(Override) != 0;
    // 这些模式需要逐像素追踪；直接用原路径，避免粗采样后再补齐的额外调度。
    Precompute = Precompute && _FrameWorldScene.Debug == 0 && _FrameBlackHoleArgs.Grid == 0;
    bool StagedSingle = _CatalogFrame.Materials && _CatalogFrame.Materials->StagedCount != 0;
    for (const auto& Object : _FrameWorldScene.Domains)
        StagedSingle = StagedSingle || (Object.Active && Object.Motion != World::EDomainMotion::Binary
            && Object.Method == 0 && (Object.Content & 1) != 0);
    // 相机已在单洞内时，以首个传播域的材质能力选择调度；远处目录盘不应强制本地无盘积分拆阶段。
    if (_FrameWorldScene.CameraDomain > 0
        && _FrameWorldScene.CameraDomain <= int(_FrameWorldScene.Domains.size()))
    {
        const auto& Owner = _FrameWorldScene.Domains[_FrameWorldScene.CameraDomain - 1];
        if (Owner.Active)
            StagedSingle = Owner.Motion != World::EDomainMotion::Binary
                && Owner.Method == 0 && (Owner.Content & 1) != 0;
    }
    if (const char* Override = std::getenv("NPGS_WORLD_SINGLE_STAGED"))
        StagedSingle = std::atoi(Override) != 0;
    bool EarlySingle = false;
    if (Precompute && _FrameWorldScene.CameraDomain > 0
        && _FrameWorldScene.CameraDomain <= int(_FrameWorldScene.Domains.size()))
    {
        const auto& Owner = _FrameWorldScene.Domains[_FrameWorldScene.CameraDomain - 1];
        EarlySingle = Owner.Active && Owner.Motion != World::EDomainMotion::Binary && Owner.Method == 0;
    }
    auto DrawEarly = [&](unsigned Stage, vk::Rect2D Coverage, const std::array<std::uint32_t, 8>& Tile) {
        CommandBuffer.setScissor(0, 1, &Coverage);
        CommandBuffer.pushConstants(WorldTransportLayouts[Stage], vk::ShaderStageFlagBits::eFragment,
            0, sizeof(Tile), Tile.data());
        if (Stage==BinaryCameraPass && (Tile[3]==10u || Tile[3]==12u))
        {
            unsigned mode=(Tile[7]&255u) | (Tile[3]==12u ? 256u : 0u)
                | ((Tile[7]&0x04000000u)!=0u ? 512u : 0u);
            CommandBuffer.draw(6,1,0,mode);
        }
        else
            CommandBuffer.draw(3,1,6,0);
    };
    auto DrawStagedFallback = [&](unsigned Stage, vk::Rect2D Coverage,
        const std::array<std::uint32_t, 8>& Tile)
    {
        CommandBuffer.setScissor(0, 1, &Coverage);
        CommandBuffer.pushConstants(WorldTransportLayouts[Stage], vk::ShaderStageFlagBits::eFragment,
            0, sizeof(Tile), Tile.data());
        if (LocalQueued) CommandBuffer.drawIndirect(*WorldLocalQueueBuffer->GetBuffer(), 0, 1, 16);
        else CommandBuffer.draw(3, 1, 0, 0);
    };
    // 直线离开匀速凸域后不会再入射同一域。其余天体、轨道遮挡和光栅星空都需要完整出口。
    const auto& Domains = _FrameWorldScene.Domains;
    const int CameraDomain = _FrameWorldScene.CameraDomain;
    bool DirectSeparated = false;
    bool SingleSky = FullTransport && texturedSky && !_CatalogFrame.Sky && _CatalogFrame.StarCount == 0
        && _FrameWorldSurfaces.Count == 0 && !CoverageLayout.OrbitBytes && _FrameWorldScene.Debug == 0
        && CameraDomain > 0 && CameraDomain <= int(Domains.size());
    if (SingleSky)
    {
        const auto& Owner = Domains[CameraDomain - 1];
        SingleSky = Owner.Active && Owner.Motion == World::EDomainMotion::Inertial
            && std::count_if(Domains.begin(), Domains.end(), [](const auto& Object) { return Object.Active != 0; }) == 1;
        DirectSeparated = SingleSky && Owner.Method == 1;
    }

    // 粗采样只缓存首个引力域出口，平直段光源在完整分辨率阶段采样。
    auto TraceTile = [&](vk::Rect2D Coverage, std::array<std::uint32_t, 8> Tile)
    {
        // 分离变量直接从相机起算。只有按粗格重建时才需要登记补算队列。
        if (DirectSeparated) Tile[7] |= 0x02000000u;
        const bool DirectTrace = DirectSeparated && Tile[3] != 2u;
        const bool Queue = LocalQueued && !DirectTrace;
        CommandBuffer.setScissor(0, 1, &Coverage);
        RenderingInfo.setRenderArea(Coverage);
        {
            CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
            RenderingInfo.setPDepthAttachment(&DepthInfo);
            CommandBuffer.beginRendering(RenderingInfo);
            bool Unbounded = _DemoBackground == 2 || _FrameWorldScene.OtherUniverse()
                || _FrameWorldScene.CameraDomain != 0 || _FrameWorldScene.CausalSign != -1;
            vk::ClearAttachment Clear(vk::ImageAspectFlagBits::eDepth | vk::ImageAspectFlagBits::eStencil,
                0, vk::ClearValue(vk::ClearDepthStencilValue(1.0f, Unbounded ? 1 : 0)));
            CommandBuffer.clearAttachments(Clear, vk::ClearRect(Coverage, 0, 1));
            if (Unbounded) CommandBuffer.endRendering();
            else
            {
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(GateResetPass));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[GateResetPass], 0,
                    WorldTransportShaders[GateResetPass]->GetDescriptorSets(CurrentFrame), {});
                CommandBuffer.pushConstants(WorldTransportLayouts[GateResetPass], vk::ShaderStageFlagBits::eFragment,
                    0, sizeof(Tile), Tile.data());
                CommandBuffer.draw(3, 1, 6, 0);
                if (_CatalogFrame.StarCount > 0)
                {
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(OpaqueDepthPass));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[OpaqueDepthPass], 0,
                        WorldTransportShaders[OpaqueDepthPass]->GetDescriptorSets(CurrentFrame), {});
                    CommandBuffer.pushConstants(WorldTransportLayouts[OpaqueDepthPass], vk::ShaderStageFlagBits::eVertex,
                        0, sizeof(Tile), Tile.data());
                    CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 0, 1, 16);
                    if (!StarGateDepthPipeline)
                        StarGateDepthPipeline = PipelineManager->GetPipeline("WorldStarGateDepthPipeline");
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, StarGateDepthPipeline);
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, StarGateDepthLayout, 0,
                        StarGateDepthShader->GetDescriptorSets(CurrentFrame), {});
                    CommandBuffer.pushConstants(StarGateDepthLayout, vk::ShaderStageFlagBits::eVertex, 0, sizeof(Tile), Tile.data());
                    CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 32, 1, 16);
                }
                CommandBuffer.endRendering();
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
                CommandBuffer.beginRendering(RenderingInfo);
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(GatePass));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[GatePass], 0,
                    WorldTransportShaders[GatePass]->GetDescriptorSets(CurrentFrame), {});
                struct alignas(16) GatePush
                {
                    std::array<std::uint32_t, 8> Tile;
                    glm::vec4 Sphere;
                    glm::vec4 Velocity;
                } Push{Tile};
                std::vector<std::array<glm::vec4, 2>> Shells;
                float MinimumEntry = 1e30f;
                auto DrawShell = [&](glm::dvec3 Relative, glm::vec3 Velocity, float Radius)
                {
                    if (!(Radius > 0.0f)) return;
                    float Distance = float(glm::length(Relative));
                    float PixelWidth = Distance * 2.0f * std::tan(0.5f * _FrameWorldScene.FovRadians) / _FrameWorldScene.Resolution.y;
                    if (Radius < 2.0f * PixelWidth) Radius += 2.0f * PixelWidth;
                    World::FScreenRegion Bounds;
                    if (!World::FindWorldSphereRegion(World::SceneParameterCast<double>(_FrameWorldScene),
                        glm::dvec3(_FrameWorldScene.CameraEvent) + Relative, glm::dvec3(Velocity), Radius * 1.004, Bounds)) return;
                    if (Bounds.X >= Coverage.offset.x + int(Coverage.extent.width)
                        || Bounds.Y >= Coverage.offset.y + int(Coverage.extent.height)
                        || Bounds.X + Bounds.Width <= Coverage.offset.x || Bounds.Y + Bounds.Height <= Coverage.offset.y)
                    {
                        if (Tile[3] != 1) return;
                    }
                    MinimumEntry = std::min(MinimumEntry, std::max(0.0f, Distance - Radius * 1.004f) / (1.0f + glm::length(Velocity)));
                    Shells.push_back({glm::vec4(Relative, Distance <= Radius * 1.004 ? -1.0f : Radius), glm::vec4(Velocity, 0.0f)});
                };
                const auto& Scene = _FrameWorldScene;
                {
                    auto Parameters = World::SceneParameterCast<double>(Scene);
                    for (const auto& Object : Parameters.Domains)
                    {
                        if (!Object.Active) continue;
                        auto Bound = World::WorldDomainBounds(Parameters, Object, &_CatalogFrame);
                        DrawShell(Bound.Center - glm::dvec3(Scene.CameraEvent),
                            glm::vec3(Bound.Velocity), float(Bound.Radius));
                    }
                    for (const auto& Star : _FrameCatalogStars)
                    {
                        if ((int(Star.Properties.x) != 2 && int(Star.Properties.x) != 3) || Star.PositionRadius.w <= 0.0f
                            || Star.ObjectId == _CatalogFrame.Options.y) continue;
                        auto Bound = World::WorldCatalogDomainBounds(Parameters, Star, _CatalogFrame);
                        if (6.28318530718 * Bound.GravityRadius < 0.1 * double(_CatalogFrame.Photometry.z)
                            * std::max(0.0, glm::length(Bound.Center - glm::dvec3(Scene.CameraEvent)) - Bound.Radius)) continue;
                        DrawShell(Bound.Center - glm::dvec3(Scene.CameraEvent), glm::vec3(Bound.Velocity), float(Bound.Radius));
                    }
                }
                for (const auto& Shell : Shells)
                {
                    Push.Sphere = Shell[0];
                    Push.Velocity = glm::vec4(glm::vec3(Shell[1]), MinimumEntry);
                    CommandBuffer.pushConstants(WorldTransportLayouts[GatePass], vk::ShaderStageFlagBits::eVertex,
                        0, sizeof(Push), &Push);
                    CommandBuffer.draw(Push.Sphere.w < 0.0f ? 3 : 6 * 16 * 16 * 6, 1, 0, 0);
                }
                CommandBuffer.endRendering();
            }
        }

        for (std::size_t Pass : PassOrder)
        {
            if (DirectSeparated && Pass == ResumePass && Tile[3] == 1u) break;
            if (Pass == InitPass || (Pass == ResumePass && Tile[3] != 1 && !SingleSky))
            {
                vk::BufferMemoryBarrier2 Reuse(vk::PipelineStageFlagBits2::eAllGraphics,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eIndirectCommandRead,
                    vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                    vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *WorldLocalQueueBuffer->GetBuffer(), 0, VK_WHOLE_SIZE);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setBufferMemoryBarriers(Reuse));
                std::uint32_t Columns = (Tile[0] + Coverage.extent.width + 7) / 8 - Tile[0] / 8;
                std::uint32_t Rows = (Tile[1] + Coverage.extent.height + 7) / 8 - Tile[1] / 8;
                std::array<std::uint32_t, 24> Header{
                    6, 0, 0, 0, 6, 0, 0, 0, 6, 0, 0, 0, 6, 0, 0, 0,
                    Tile[0], Tile[1], Coverage.extent.width, Coverage.extent.height,
                    _WindowSize.width, _WindowSize.height, Queue ? Columns : 0u, Columns * Rows};
                CommandBuffer.updateBuffer(*WorldLocalQueueBuffer->GetBuffer(), 0, sizeof(Header), Header.data());
                if (Queue) CommandBuffer.fillBuffer(*WorldLocalQueueBuffer->GetBuffer(), 96, Columns * Rows * 4ull, 0);
                vk::BufferMemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
                    vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eVertexShader
                        | vk::PipelineStageFlagBits2::eDrawIndirect,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eIndirectCommandRead,
                    vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, *WorldLocalQueueBuffer->GetBuffer(), 0, VK_WHOLE_SIZE);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setBufferMemoryBarriers(Ready));
            }
            if (Pass == InitPass && DirectTrace) continue;
            if (Pass == StationaryPass && !LocalKinds[0]) continue;
            if (Pass == BinaryPass && !LocalKinds[2]) continue;
            if (Pass == SeparatedPass && !LocalKinds[3]) continue;
            if (Pass == SkyPass && !_CatalogFrame.Sky) continue;
            bool ProjectSky = Pass == SkyPass && std::getenv("NPGS_SKY_PROJECT_OFF") == nullptr
                && ((Tile[0] | Tile[1]) & 1u) == 0u;
            unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
            bool Timed = _WorldTimingPool && Stamp + (Pass == SkyPass ? 9 : 1) < WorldTimingStride;
            if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
            if (Pass == SkyPass)
            {
                vk::MemoryBarrier2 ResetReady(vk::PipelineStageFlagBits2::eAllCommands,
                    vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
                    vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(ResetReady));
                std::array<std::uint32_t, 8> Header{0,256,1,0,0,256,1,0};
                CommandBuffer.updateBuffer(*SkyWorkBuffer->GetBuffer(), 0, sizeof(Header), Header.data());
                std::array<std::uint32_t, 8> ProjectionHeader{6, 0, 0, 0, 0, 0, 0, 0};
                CommandBuffer.updateBuffer(*SkyProjectionBuffer->GetBuffer(), 0,
                    sizeof(ProjectionHeader), ProjectionHeader.data());
                vk::MemoryBarrier2 QueueReady(vk::PipelineStageFlagBits2::eTransfer | vk::PipelineStageFlagBits2::eFragmentShader,
                    vk::AccessFlagBits2::eTransferWrite | vk::AccessFlagBits2::eShaderWrite,
                    vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eFragmentShader,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(QueueReady));
                auto ProjectLayout = PipelineManager->GetPipelineLayout("WorldSkyProjectPipeline");
                auto SkyTile = Tile;
                SkyTile[4] = Coverage.extent.height;
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,
                    PipelineManager->GetPipeline("WorldSkyProjectPipeline"));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, ProjectLayout, 0,
                    CatalogComputeShaders[3]->GetDescriptorSets(CurrentFrame), {});
                CommandBuffer.pushConstants(ProjectLayout, vk::ShaderStageFlagBits::eCompute,
                    0, sizeof(SkyTile), SkyTile.data());
                if (ProjectSky)
                    CommandBuffer.dispatch((Coverage.extent.width + SkyPatchWidth - 1) / SkyPatchWidth,
                        (Coverage.extent.height + SkyPatchWidth - 1) / SkyPatchWidth, 1);
                vk::MemoryBarrier2 ProjectReady(vk::PipelineStageFlagBits2::eComputeShader,
                    vk::AccessFlagBits2::eShaderWrite,
                    vk::PipelineStageFlagBits2::eVertexShader | vk::PipelineStageFlagBits2::eFragmentShader
                        | vk::PipelineStageFlagBits2::eComputeShader
                        | vk::PipelineStageFlagBits2::eDrawIndirect,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eIndirectCommandRead);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(ProjectReady));
                if (Timed)
                {
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                    WorldTimingPasses[CurrentFrame].push_back(23);
                    Stamp += 2;
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
                }
            }
            // 网格版都能画图片盘。关闭网格时单独选择图片盘，减少普通体积渲染的寄存器占用。
            if (Pass == SeparatedPass) Pass += std::size_t(std::clamp(_FrameBlackHoleArgs.Grid, 0, 2));
            if (Pass == SeparatedPass && _FrameBlackHoleArgs.UseImageDisk != 0) Pass = SeparatedImagePass;
            if (Pass == StationaryPass && StagedSingle)
            {
                auto StageTile = Tile;
                StageTile[3] |= 8u;
                for (unsigned Stage : {SingleEntryPass, SingleCorePass, SingleExitPass})
                {
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
                    RenderingInfo.setPDepthAttachment(&DepthInfo);
                    CommandBuffer.beginRendering(RenderingInfo);
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,
                        PipelineManager->GetPipeline(std::string(WorldTransportNames[Stage]) + "StagedGatePipeline"));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[Stage], 0,
                        WorldTransportShaders[Stage]->GetDescriptorSets(CurrentFrame), {});
                    DrawStagedFallback(Stage, Coverage, StageTile);
                    if (Stage == SingleCorePass)
                    {
                        // 两个核心读同一输入，各自只写互斥的域，无需中间屏障。
                        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,
                            PipelineManager->GetPipeline("WorldScene_single_uniformStagedGatePipeline"));
                        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[SingleUniformPass], 0,
                            WorldTransportShaders[SingleUniformPass]->GetDescriptorSets(CurrentFrame), {});
                        DrawStagedFallback(SingleUniformPass, Coverage, StageTile);
                    }
                    CommandBuffer.endRendering();
                    if (Timed && std::getenv("NPGS_STAGE_TIMING"))
                    {
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                        WorldTimingPasses[CurrentFrame].push_back(Stage == SingleEntryPass ? 28 : Stage == SingleCorePass ? 29 : 30);
                        Stamp += 2;
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
                    }
                }
            }
            else
            {
            CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
            RenderingInfo.setPDepthAttachment(&DepthInfo);
            CommandBuffer.beginRendering(RenderingInfo);
            auto passTile = Tile;
            const bool firstExit = Pass == ResumePass && Tile[3] != 1u;
            const auto program = firstExit ? (SingleSky ? CameraSkyPass : TerminalPass)
                : (DirectSeparated && Pass == InitPass ? CameraCellPass : Pass);
            if (firstExit) passTile[3] = 12u;
            if (program == CameraCellPass)
            {
                vk::Rect2D Cells(Coverage.offset, {(Coverage.extent.width + (Tile[0] & 1u) + 1) / 2,
                                                   (Coverage.extent.height + (Tile[1] & 1u) + 1) / 2});
                CommandBuffer.setScissor(0, 1, &Cells);
            }
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(static_cast<unsigned>(program)));
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[program], 0,
                WorldTransportShaders[program]->GetDescriptorSets(CurrentFrame), {});
            CommandBuffer.pushConstants(WorldTransportLayouts[program], vk::ShaderStageFlagBits::eFragment,
                0, sizeof(passTile), passTile.data());
            if (Pass == SegmentPass || Pass == SegmentNonplanetPass || (Pass >= StationaryPass && Pass <= BinaryPass)
                || (Pass >= SeparatedPass && Pass <= SeparatedImagePass))
            {
                unsigned Kind = Pass == SegmentPass || Pass == SegmentNonplanetPass ? 1
                    : Pass == StationaryPass ? 0 : Pass == BinaryPass ? 2 : 3;
                // 域参数已由每条光线携带；共用双洞管线不再为每个实例重画同一队列。
                if (Queue) CommandBuffer.drawIndirect(*WorldLocalQueueBuffer->GetBuffer(), Kind * 16, 1, 16);
                else CommandBuffer.draw(3, 1, 0, 0);
            }
            else if (!ProjectSky) CommandBuffer.draw(3, 1, 6, 0);
            CommandBuffer.endRendering();
            if (program == CameraCellPass) CommandBuffer.setScissor(0, 1, &Coverage);
            }
            if (Pass == SkyPass)
            {
                if (Timed)
                {
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                    WorldTimingPasses[CurrentFrame].push_back(10);
                    Stamp += 2;
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
                }
                vk::MemoryBarrier2 WideReady(vk::PipelineStageFlagBits2::eFragmentShader,
                    vk::AccessFlagBits2::eShaderWrite,
                    vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eDrawIndirect,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eIndirectCommandRead);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(WideReady));
                auto Layout = PipelineManager->GetPipelineLayout("WorldSkyWidePipeline");
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("WorldSkyWidePipeline"));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
                    CatalogComputeShaders[2]->GetDescriptorSets(CurrentFrame), {});
                CommandBuffer.dispatchIndirect(*SkyWorkBuffer->GetBuffer(), 0);
                if(ProjectSky && BatchedWorldSky)
                {
                    if(Timed && Stamp+3<WorldTimingStride)
                    {
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool,WorldTimingStride*CurrentFrame+Stamp+1);
                        WorldTimingPasses[CurrentFrame].push_back(WideSkyTiming);
                        Stamp+=2;
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool,WorldTimingStride*CurrentFrame+Stamp);
                    }
                    auto Independent=PipelineManager->GetPipelineLayout("WorldSkyIndependentPipeline");
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,
                        PipelineManager->GetPipeline("WorldSkyIndependentPipeline"));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Independent,0,
                        CatalogComputeShaders[IndependentSkyShader]->GetDescriptorSets(CurrentFrame),{});
                    CommandBuffer.dispatchIndirect(*SkyWorkBuffer->GetBuffer(),16);
                }
                if (Timed)
                {
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                    WorldTimingPasses[CurrentFrame].push_back(20);
                    Stamp += 2;
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
                }
                vk::MemoryBarrier2 WideDone(
                    vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eColorAttachmentOutput,
                    vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eColorAttachmentWrite,
                    vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eColorAttachmentOutput,
                    vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite);
                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(WideDone));
                CommandBuffer.beginRendering(RenderingInfo);
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(SkyResolvePass));
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[SkyResolvePass], 0,
                    WorldTransportShaders[SkyResolvePass]->GetDescriptorSets(CurrentFrame), {});
                CommandBuffer.pushConstants(WorldTransportLayouts[SkyResolvePass], vk::ShaderStageFlagBits::eFragment,
                    0, sizeof(Tile), Tile.data());
                CommandBuffer.draw(3, 1, 6, 0);
                CommandBuffer.endRendering();
                if (Timed)
                {
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                    WorldTimingPasses[CurrentFrame].push_back(21);
                    Stamp += 2;
                    CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
                }
                if (!BatchedWorldSky && ProjectSky)
                {
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
                    CommandBuffer.beginRendering(RenderingInfo);
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(SkyPointsPass));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[SkyPointsPass], 0,
                        WorldTransportShaders[SkyPointsPass]->GetDescriptorSets(CurrentFrame), {});
                    CommandBuffer.pushConstants(WorldTransportLayouts[SkyPointsPass], vk::ShaderStageFlagBits::eFragment,
                        0, sizeof(Tile), Tile.data());
                    CommandBuffer.drawIndirect(*SkyProjectionBuffer->GetBuffer(), 0, 1, 16);
                    CommandBuffer.endRendering();
                }
            }
            if (Timed)
            {
                CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                    _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
                WorldTimingPasses[CurrentFrame].push_back(Pass == SkyPass ? 24 : WorldTransportTimingIds[Pass] + (Tile[3] == 1 ? 10 : 0));
            }
            // 首个出口已写入 Coarse；后续光源与跨域传播由完整分辨率阶段执行。
            if ((Tile[3] == 1 || SingleSky) && Pass == ResumePass) break;
        }
    };
    auto ValidateCells = [&](unsigned Width, unsigned Height, unsigned Domain, unsigned Base,
                             unsigned X=0, unsigned Y=0, bool Unmasked=false, unsigned Mode=9u) {
        if(Unmasked && !WorldVacuumCellPipeline)
            WorldVacuumCellPipeline=PipelineManager->GetPipeline("WorldVacuumCellPipeline");
        unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
        bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
        if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
        const bool Local=(Domain & 0x40000000u)!=0u;
        if(!Unmasked || Local)
        {
            // Masked strips can leave holes. A complete resident grid writes every flag itself.
            vk::MemoryBarrier2 Prepare(vk::PipelineStageFlagBits2::eAllCommands,
                vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
                vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
            CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Prepare));
            CommandBuffer.fillBuffer(*WorldCoarseCellBuffer->GetBuffer(), NPGS_WORLD_CRITICAL_FRAME_BYTES + Base * 4ull, Width * Height * 4ull, 0);
        }
        vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eAllCommands,
            vk::AccessFlagBits2::eMemoryWrite, vk::PipelineStageFlagBits2::eFragmentShader,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
        RenderingInfo.setRenderArea(Scissor).setPDepthAttachment(&DepthInfo);
        CommandBuffer.beginRendering(RenderingInfo);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,
            Unmasked ? WorldVacuumCellPipeline : GetWorldTransportPipeline(InitPass));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[InitPass], 0,
            WorldTransportShaders[InitPass]->GetDescriptorSets(CurrentFrame), {});
        if (!Local || (Width>1 && Height>1))
            DrawEarly(0, vk::Rect2D({int(X), int(Y)}, {Width-unsigned(Local), Height-unsigned(Local)}),
                {X, Y, Width, Mode, X, Y, Width, Domain});
        CommandBuffer.endRendering();
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
        if (Timed)
        {
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
            WorldTimingPasses[CurrentFrame].push_back(0);
        }
    };
    bool coarseVacuum = false;
    if (EarlySingle && !StagedSingle)
    {
        const auto slot = _FrameWorldScene.CameraDomain - 1;
        const auto& owner = _FrameWorldScene.Domains[slot];
        float surfaceRadius = _FrameBlackHoleArgs.DensestarsurfaceR;
        const auto source = _FrameWorldScene.CatalogSources[slot];
        if (_CatalogFrame.Sky && source < _CatalogFrame.Sky->Sources.size())
        {
            const auto& star = _CatalogFrame.Sky->Sources[source].Star;
            if (star.ObjectId == static_cast<unsigned>(owner.Reserved) && _CatalogFrame.Materials)
            {
                const auto& entries = _CatalogFrame.Materials->Entries;
                const auto material = static_cast<std::size_t>(star.RadianceTemperature.w);
                if (material != 0 && material <= entries.size())
                {
                    const auto& surface = entries[material - 1].Surface;
                    surfaceRadius = std::max(surface.Radius, surface.ApparentRadius);
                }
                // Only skip the shader's stage-dependent source test when every possible surface is empty.
                if (star.Motion && _CatalogFrame.Motions && _CatalogFrame.JointMotions)
                {
                    const auto& motion = (*_CatalogFrame.Motions)[star.Motion];
                    if (motion.Kind == std::uint32_t(World::ECatalogOrbitKind::Joint))
                    {
                        const auto joint = std::bit_cast<std::uint32_t>(motion.Padding.x);
                        if (joint < _CatalogFrame.JointMotions->size())
                        {
                            const auto base = (*_CatalogFrame.JointMotions)[joint].Sources.w;
                            if (base && std::size_t(base) + 1 < entries.size())
                                for (unsigned i = 0; i < 3; ++i)
                                {
                                    const auto& surface = entries[base - 1u + i].Surface;
                                    surfaceRadius = std::max({surfaceRadius, surface.Radius, surface.ApparentRadius});
                                }
                        }
                    }
                }
            }
        }
        coarseVacuum = (owner.Content & 1) == 0 && surfaceRadius == 0.0f;
    }
    const unsigned CoarseStride = coarseVacuum || (_FrameWorldScene.CameraDomain > 0
        && _FrameWorldScene.CameraDomain <= int(_FrameWorldScene.Domains.size())
        && _FrameWorldScene.Domains[_FrameWorldScene.CameraDomain - 1].Motion == World::EDomainMotion::Binary) ? 4u : 2u;
    auto GridStep=[](const char* Key,unsigned Default) {
        const char* Value=std::getenv(Key);
        const unsigned Step=Value ? unsigned(std::atoi(Value)) : Default;
        return Step>=2u && Step<=32u && (Step&(Step-1u))==0u ? Step : Default;
    };
    const unsigned ParentStride=std::max(4u,GridStep("NPGS_BINARY_PARENT_STRIDE",8u));
    const unsigned ChildStride=std::min(ParentStride/2u,GridStep("NPGS_BINARY_CHILD_STRIDE",4u));
    const unsigned ParentWidth = (_WindowSize.width + ParentStride - 1) / ParentStride;
    const unsigned ParentHeight = (_WindowSize.height + ParentStride - 1) / ParentStride;
    const unsigned ChildWidth = (_WindowSize.width + ChildStride - 1) / ChildStride;
    const unsigned ChildHeight = (_WindowSize.height + ChildStride - 1) / ChildStride;
    const bool FullViewportRegion = _WorldTransportRegions.size() == 1
        && _WorldTransportRegions[0].X == 0 && _WorldTransportRegions[0].Y == 0
        && _WorldTransportRegions[0].Width == int(_WindowSize.width)
        && _WorldTransportRegions[0].Height == int(_WindowSize.height);
    const bool HierarchicalBinary = !std::getenv("NPGS_BINARY_NO_HIERARCHY") && Precompute
        && LocalKinds[2] && FullViewportRegion
        && WorldRayCapacity >= _WindowSize.width * _WindowSize.height
        && WorldCoarseCapacity >= ParentWidth * ParentHeight + ((_WindowSize.width + 1) / 2) * ((_WindowSize.height + 1) / 2);
    for (const auto& Region : _WorldTransportRegions)
    {
        const bool ResidentBinary=HierarchicalBinary && _FrameWorldScene.CameraDomain>0
            && _FrameWorldScene.CameraDomain<=int(_FrameWorldScene.Domains.size())
            && _FrameWorldScene.Domains[_FrameWorldScene.CameraDomain-1].Motion==World::EDomainMotion::Binary;
        const bool ResidentMaterial=EarlySingle && StagedSingle && !std::getenv("NPGS_SINGLE_STAGED_RASTER");
        if((coarseVacuum || ResidentBinary || ResidentMaterial) && FullViewportRegion && WorldRayCapacity>=_WindowSize.width*_WindowSize.height)
        {
            const unsigned ParentStep=ResidentMaterial ? 4u : ResidentBinary ? ParentStride : std::max(4u,GridStep("NPGS_SINGLE_PARENT_STRIDE",8u));
            const unsigned ChildStep=ResidentMaterial ? 2u : ResidentBinary ? ChildStride
                : std::min(ParentStep/2u,GridStep("NPGS_SINGLE_CHILD_STRIDE",4u));
            const unsigned Stage=ResidentMaterial ? SingleMaterialCameraPass : ResidentBinary ? BinaryCameraPass : PrecomputePass;
            const unsigned FineWidth=(_WindowSize.width+ChildStep-1u)/ChildStep;
            const unsigned FineHeight=(_WindowSize.height+ChildStep-1u)/ChildStep;
            const unsigned Base=((_WindowSize.width+1u)/2u)*((_WindowSize.height+1u)/2u);
            const unsigned Width=(_WindowSize.width+ParentStep-1u)/ParentStep;
            const unsigned Height=(_WindowSize.height+ParentStep-1u)/ParentStep;
            if(WorldCoarseCapacity>=Base+Width*Height)
            {
                // Each true parent sample is also a child anchor. Refine the
                // rejected parents on the nested lattice before tracing residual rays.
                // A stride-four child grid leaves room before the parent plane
                // for a count and one index per rejected cell.
                const bool ThreeLevels=ResidentBinary && ParentStep==8u && ChildStep==4u
                    && _WindowSize.width%4u==0u && _WindowSize.height%4u==0u
                    && WorldCoarseCapacity>=Base+FineWidth*FineHeight+Width*Height
                    && !std::getenv("NPGS_BINARY_TWO_LEVELS");
                const bool PackResidual=ResidentBinary && _WindowSize.width%ChildStep==0u
                    && _WindowSize.height%ChildStep==0u && (ThreeLevels || 2ull*FineWidth*FineHeight+1u<=Base)
                    && !std::getenv("NPGS_BINARY_RASTER_RESIDUAL");
                const unsigned GridMode=ResidentBinary ? (ThreeLevels ? 0x84000000u : 0x80000000u)
                    : ResidentMaterial ? 0x98000000u : 0x90000000u;
                const unsigned Parent=GridMode|(ParentStep<<8u)|ParentStep;
                const unsigned Child=GridMode|(ParentStep<<8u)|ChildStep;
                const unsigned CoarsestBase=Base+(ThreeLevels ? FineWidth*FineHeight : 0u);
                auto TraceCameraDomain=[&](unsigned W,unsigned H,const std::array<std::uint32_t,8>& Tile) {
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
                    RenderingInfo.setRenderArea(Scissor).setPDepthAttachment(&DepthInfo);
                    const unsigned Stamp=2+2*unsigned(WorldTimingPasses[CurrentFrame].size());
                    const bool Timed=_WorldTimingPool && Stamp+1<WorldTimingStride;
                    if(Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool,WorldTimingStride*CurrentFrame+Stamp);
                    CommandBuffer.beginRendering(RenderingInfo);
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,GetWorldTransportPipeline(Stage));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics,WorldTransportLayouts[Stage],0,
                        WorldTransportShaders[Stage]->GetDescriptorSets(CurrentFrame),{});
                    DrawEarly(Stage,vk::Rect2D({0,0},{W,H}),Tile);
                    CommandBuffer.endRendering();
                    if(Timed)
                    {
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool,WorldTimingStride*CurrentFrame+Stamp+1);
                        WorldTimingPasses[CurrentFrame].push_back(Tile[3]!=1u && Tile[3]!=12u ? 31u : W==Width ? ParentTraceTiming : ChildTraceTiming);
                    }
                };
                TraceCameraDomain(Width,Height,{0,0,Width,1,0,0,Width,Parent});
                ValidateCells(Width,Height,Parent,CoarsestBase,0,0,true);
                TraceCameraDomain(FineWidth,FineHeight,{0,0,FineWidth,1,0,0,FineWidth,Child});
                unsigned FinalGrid=Child;
                unsigned FinalWidth=FineWidth, FinalHeight=FineHeight;
                unsigned QueueOffset=FineWidth*FineHeight;
                auto ResetQueue=[&]() {
                    vk::MemoryBarrier2 Reuse(vk::PipelineStageFlagBits2::eAllCommands,
                        vk::AccessFlagBits2::eMemoryRead|vk::AccessFlagBits2::eMemoryWrite,
                        vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite);
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reuse));
                    CommandBuffer.fillBuffer(*WorldCoarseCellBuffer->GetBuffer(),
                        NPGS_WORLD_CRITICAL_FRAME_BYTES+4ull*QueueOffset,4,0);
                };
                if(ThreeLevels)
                {
                    ValidateCells(FineWidth,FineHeight,Child,Base,0,0,true);
                    FinalGrid=GridMode|(ChildStep<<8u)|2u;
                    FinalWidth=(_WindowSize.width+1u)/2u;
                    FinalHeight=(_WindowSize.height+1u)/2u;
                    QueueOffset=CoarsestBase+Width*Height;
                    ResetQueue();
                    ValidateCells(FinalWidth,FinalHeight,FinalGrid,0,0,0,true,11u);
                    TraceCameraDomain(FinalWidth,FinalHeight,{0,0,FinalWidth,12,0,0,FinalWidth,FinalGrid});
                }
                if(PackResidual)
                {
                    ResetQueue();
                    FinalGrid|=0x20000000u;
                }
                ValidateCells(FinalWidth,FinalHeight,FinalGrid,0,0,0,true);
                const std::array<std::uint32_t,8> Tile{0,0,_WindowSize.width,3,0,0,FinalWidth,FinalGrid};
                auto Residual=Tile;
                if(PackResidual) Residual[3]=10u;
                TraceCameraDomain(_WindowSize.width,_WindowSize.height,Residual);
                TraceTile(vk::Rect2D({0,0},_WindowSize),Tile);
                continue;
            }
        }
        if (HierarchicalBinary)
        {
            // 全视口的联合传播共用分层重建，不按常驻槽或目录来源选择算法。
            // 父采样与精确子采样分开；重建的子采样不能再成为插值锚点。
            TraceTile(vk::Rect2D({0, 0}, {ParentWidth, ParentHeight}),
                {0, 0, ParentWidth, 1, 0, 0, ParentWidth, (0x80000000u | (ParentStride << 8) | ParentStride)});
            ValidateCells(ParentWidth, ParentHeight, 0x80000000u | (ParentStride << 8) | ParentStride,
                ((_WindowSize.width + 1) / 2) * ((_WindowSize.height + 1) / 2));
            TraceTile(vk::Rect2D({0, 0}, {ChildWidth, ChildHeight}),
                {0, 0, ChildWidth, 1, 0, 0, ChildWidth, (0x80000000u | (ParentStride << 8) | ChildStride)});
            ValidateCells(ChildWidth, ChildHeight, 0x80000000u | (ParentStride << 8) | ChildStride, 0);
            TraceTile(vk::Rect2D({0, 0}, _WindowSize),
                {0, 0, _WindowSize.width, 2, 0, 0, ChildWidth, (0x80000000u | (ParentStride << 8) | ChildStride)});
            continue;
        }
        std::uint32_t Width = std::uint32_t(Region.Width);
        std::uint32_t Rows = WorldRayCapacity / Width;
        if (Precompute)
        {
            std::uint32_t CoarseWidth = std::min((std::uint32_t(Region.X) + Width) / CoarseStride + 1,
                (_WindowSize.width + CoarseStride - 1) / CoarseStride) - std::uint32_t(Region.X) / CoarseStride;
            Rows = std::min(Rows, std::uint32_t(std::max(1, int(CoarseStride) * int(WorldCoarseCapacity / CoarseWidth) - 2 * int(CoarseStride))));
        }
        // 状态条带同样不能把下一条的原点推到奇数行。
        if (Rows >= CoarseStride) Rows -= Rows % CoarseStride;
        for (std::uint32_t Row = 0; Row < std::uint32_t(Region.Height); Row += Rows)
        {
            std::uint32_t Height = std::min(Rows, std::uint32_t(Region.Height) - Row);
            std::array<std::uint32_t, 8> Tile{std::uint32_t(Region.X), std::uint32_t(Region.Y) + Row,
                Width, Precompute ? 2u : 0u, 0, 0, 0};
            vk::Rect2D Coverage({Region.X, Region.Y + int(Row)}, {Width, Height});
            if (Precompute)
            {
                // 相邻粗点一同计算；后续完整像素不会跨条读取已覆盖的缓存。
                std::uint32_t X = Tile[0] / CoarseStride, Y = Tile[1] / CoarseStride;
                std::uint32_t EndX = std::min((Tile[0] + Width) / CoarseStride + 1, (_WindowSize.width + CoarseStride - 1) / CoarseStride);
                std::uint32_t EndY = std::min((Tile[1] + Height) / CoarseStride + 1, (_WindowSize.height + CoarseStride - 1) / CoarseStride);
                std::uint32_t CoarseWidth = EndX - X, CoarseHeight = EndY - Y;
                Tile[4] = X;
                Tile[5] = Y;
                Tile[6] = CoarseWidth;
                if (EarlySingle)
                {
                    unsigned EarlyStamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
                    bool EarlyTimed = _WorldTimingPool && EarlyStamp + 1 < WorldTimingStride;
                    if (EarlyTimed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                        _WorldTimingPool, WorldTimingStride * CurrentFrame + EarlyStamp);
                    Tile[3] = 3u;
                    Tile[7] = CoarseStride;
                    const bool MaterialEntry = StagedSingle
                        || (_FrameWorldScene.Domains[_FrameWorldScene.CameraDomain - 1].Content & 1) != 0;
                    std::array<unsigned, 4> Stages = MaterialEntry
                        ? std::array<unsigned, 4>{SingleEntryPass, SingleCorePass, SingleUniformPass, SingleExitPass}
                        : std::array<unsigned, 4>{PrecomputePass, InitPass, InitPass, InitPass};
                    for (unsigned StageIndex = 0; StageIndex < (MaterialEntry ? 4u : 1u); ++StageIndex)
                    {
                        unsigned Stage = Stages[StageIndex];
                        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
                        RenderingInfo.setRenderArea(Scissor).setPDepthAttachment(&DepthInfo);
                        CommandBuffer.beginRendering(RenderingInfo);
                        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(Stage));
                        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[Stage], 0,
                            WorldTransportShaders[Stage]->GetDescriptorSets(CurrentFrame), {});
                        DrawEarly(Stage, vk::Rect2D({int(X), int(Y)}, {CoarseWidth, CoarseHeight}),
                            {X, Y, CoarseWidth, 1, X, Y, CoarseWidth, CoarseStride});
                        DrawEarly(Stage, Coverage, Tile);
                        CommandBuffer.endRendering();
                        if (EarlyTimed && std::getenv("NPGS_STAGE_TIMING"))
                        {
                            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                                _WorldTimingPool, WorldTimingStride * CurrentFrame + EarlyStamp + 1);
                            WorldTimingPasses[CurrentFrame].push_back(Stage == SingleEntryPass || Stage == PrecomputePass ? 31 : (Stage == SingleCorePass || Stage == SingleUniformPass) ? 32 : 33);
                            EarlyStamp += 2;
                            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                                _WorldTimingPool, WorldTimingStride * CurrentFrame + EarlyStamp);
                        }
                    }
                    if (EarlyTimed)
                    {
                        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                            _WorldTimingPool, WorldTimingStride * CurrentFrame + EarlyStamp + 1);
                        WorldTimingPasses[CurrentFrame].push_back(16);
                    }
                    if (coarseVacuum)
                    {
                        Tile[7]|=0x40000000u;
                        ValidateCells(CoarseWidth,CoarseHeight,Tile[7],0u,X,Y,true);
                    }
                }
                else
                {
                TraceTile(vk::Rect2D({int(X), int(Y)}, {CoarseWidth, CoarseHeight}),
                    {X, Y, CoarseWidth, 1, X, Y, CoarseWidth});
                }
            }
            TraceTile(Coverage, Tile);
        }
    }
    if (!FullTransport && (_FrameWorldSurfaces.Count > 0 || _CatalogFrame.StarCount > 0))
    {
        auto BeginDirectTiming = [&](unsigned Pass) {
            unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
            if (!_WorldTimingPool || Stamp + 1 >= WorldTimingStride) return ~0u;
            CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
            WorldTimingPasses[CurrentFrame].push_back(Pass);
            return Stamp;
        };
        auto EndDirectTiming = [&](unsigned Stamp) {
            if (Stamp != ~0u) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
        };
        const bool FullPlanetSegments = _WorldTransportRegions.empty()
            && !std::getenv("NPGS_PLANET_GENERAL_SEGMENTS");
        if (!FullPlanetSegments)
        {
            if (!CatalogSurfacePipeline)
                CatalogSurfacePipeline = PipelineManager->GetPipeline("WorldCatalogSurfacePipeline");
            if (!StarRasterPipeline)
                StarRasterPipeline = PipelineManager->GetPipeline("WorldStarPipeline");
            if (std::getenv("NPGS_CATALOG_GENERIC_MATERIALS") && !CatalogPointPipeline)
                CatalogPointPipeline = PipelineManager->GetPipeline("WorldCatalogPointPipeline");
        }
        const auto DirectSurfacePipeline = FullPlanetSegments
            ? PipelineManager->GetPipeline("WorldCatalogFullSurfacePipeline") : CatalogSurfacePipeline;
        const bool SpecializedMaterials=!std::getenv("NPGS_CATALOG_GENERIC_MATERIALS");
        const auto DirectPointPipeline = SpecializedMaterials
            ? PipelineManager->GetPipeline("WorldCatalogPointsPipeline")
            : FullPlanetSegments ? PipelineManager->GetPipeline("WorldCatalogFullPointPipeline") : CatalogPointPipeline;
        const auto DirectStarPipeline = FullPlanetSegments
            ? PipelineManager->GetPipeline("WorldStarFullPipeline") : StarRasterPipeline;
        if (std::getenv("NPGS_PLANET_SEGMENT_TRACE"))
            NpgsCoreInfo("PLANET_SEGMENTS full={} regions={}", FullPlanetSegments, _WorldTransportRegions.size());
        unsigned DirectStamp = BeginDirectTiming(53);
        // 代理保留首个入射深度；直达前景在完整透镜画面之后按正常深度合成。
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(StateReady));
        CommandBuffer.setScissor(0, 1, &Scissor);
        RenderingInfo.setRenderArea(Scissor).setPDepthAttachment(&DepthInfo);
        CommandBuffer.beginRendering(RenderingInfo);
        if (hasTransport)
        {
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GetWorldTransportPipeline(GateRestorePass));
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldTransportLayouts[GateRestorePass], 0,
                WorldTransportShaders[GateRestorePass]->GetDescriptorSets(CurrentFrame), {});
            CommandBuffer.draw(3, 1, 6, 0);
        }
        const std::array<std::uint32_t, 8> StarTile{};
        if (_CatalogFrame.StarCount > 0)
        {
            if (!StarDepthPipeline)
                StarDepthPipeline = PipelineManager->GetPipeline("WorldStarDepthPipeline");
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, StarDepthPipeline);
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, StarDepthLayout, 0,
                StarDepthShader->GetDescriptorSets(CurrentFrame), {});
            CommandBuffer.pushConstants(StarDepthLayout, vk::ShaderStageFlagBits::eVertex, 0, sizeof(StarTile), StarTile.data());
            CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 32, 1, 16);
        }
        const glm::vec4 NoLayer(0.0f);
        struct FLayerPush { glm::vec4 Sphere; glm::vec4 Bounds; std::uint32_t Source; };
        const FLayerPush EmptyLayer{NoLayer, NoLayer, 0xffffffffu};
        if (_CatalogFrame.StarCount > 0)
        {
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, CatalogRasterLayout, 0,
                CatalogRasterShader->GetDescriptorSets(CurrentFrame), {});
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, DirectSurfacePipeline);
            CommandBuffer.pushConstants(CatalogRasterLayout, vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eFragment,
                0, 36, &EmptyLayer);
            CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 0, 1, 16);
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, DirectStarPipeline);
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, StarRasterLayout, 0,
                StarRasterShader->GetDescriptorSets(CurrentFrame), {});
            CommandBuffer.pushConstants(StarRasterLayout, vk::ShaderStageFlagBits::eVertex, 0, sizeof(StarTile), StarTile.data());
            CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 32, 1, 16);
        }
        // 光照网格复用后四个暂存平面。双线性邻域在条带两侧各多读一行。
        constexpr auto LightStep = World::CloudLightGridStep;
        const auto LightWidth = (_WindowSize.width + LightStep - 1u) / LightStep;
        const auto LightHeight = (_WindowSize.height + LightStep - 1u) / LightStep;
        const auto PixelRows = WorldRayCapacity / _WindowSize.width;
        const auto StripLightRows = (std::uint64_t(PixelRows) * LightHeight + _WindowSize.height - 1u)
            / _WindowSize.height + 2u;
        const auto LightRows = std::min<std::uint64_t>(LightHeight, StripLightRows);
        const bool LightGridFits = PixelRows >= 64u
            && LightRows * LightWidth * World::CloudLightGridStride <= 4ull * WorldRayCapacity;

        struct FLayer
        {
            glm::vec4 Sphere;
            glm::vec4 Bounds;
            std::uint32_t Index;
            bool Catalog;
            bool Reflect = false, Planet = false, Matte = false;
            bool ViewSource = false, Reconstruct = false, Column = false;
            bool CachedGas = false, SharedLighting = false, Emission = true;
            float CloudTop = 0.0f;
            bool LiquidPlume = false, WaterCloudPair = false, BareTerrain = false;
            glm::vec3 GroundCone{1.0f, 0.0f, 0.0f};
            bool IndependentGiant = false, OrbitalWater = false, AboveWaterClouds = false;
        };
        std::vector<FLayer> Layers;
        for (const auto& Source : _CatalogFrame.Transparent)
        {
            // 帧输入保留逻辑身份；截图可以重复上传同一帧，不能原地二次映射。
            auto Page = Source.ResidentIndex / World::FCatalogResidency::SlotsPerPage;
            auto Index = _CatalogResidency[CurrentFrame].Slot(Page) * World::FCatalogResidency::SlotsPerPage
                + Source.ResidentIndex % World::FCatalogResidency::SlotsPerPage;
            bool Reflect = false, PlanetLayer = false, MatteLayer = false, ViewSource = false, Reconstruct = false, Column = false, CachedGas = false, SharedLighting = false;
            bool Emission=true;
            double CloudTop=0.0;
            bool LiquidPlume=false, WaterCloudPair=false, BareTerrain=false;
            bool IndependentGiant=false, OrbitalWater=false, AboveWaterClouds=false;
            glm::vec3 GroundCone(1.0f, 0.0f, 0.0f);
            auto Offset = Source.ResidentIndex % World::FCatalogResidency::SlotsPerPage;
            if (Page < _CatalogPayloads.size() && Offset < _CatalogPayloads[Page].size() && _CatalogFrame.Planets)
            {
                const auto& Star = _CatalogPayloads[Page][Offset].Star;
                if (int(Star.Properties.x) == 5 && Star.SurfaceIndex != 0u
                    && Star.SurfaceIndex <= _CatalogFrame.Planets->Entries.size())
                {
                    PlanetLayer = true;
                    const auto& Planet = _CatalogFrame.Planets->Entries[Star.SurfaceIndex - 1u];
                    MatteLayer=!World::PlanetHasWaterReflection(Planet);
                    const auto PlanetIndex=Star.SurfaceIndex-1u;
                    const auto& PlanetFrame=_CatalogFrame.PlanetFrames[PlanetIndex];
                    glm::dvec3 Origin=glm::dvec3(PlanetFrame.CameraEventHigh)+glm::dvec3(PlanetFrame.CameraEventLow);
                    glm::dvec3 Axis(Planet.SpinAxis);
                    glm::dvec3 DensityOrigin=Origin+Axis*(glm::dot(Origin,Axis)
                        *(double(Planet.Geometry.z)+Planet.Geometry.w));
                    bool SourceOnly = PlanetHasDiffuseField(Planet) && !PlanetUsesCameraSky(Planet);
                    // The specialized material consumes finite gas sources and current
                    // ground/cloud lighting; legacy sky products have no reader here.
                    ViewSource=((SourceOnly && Planet.Shape.w>0.0f && PlanetCommonGasProfile(Planet)
                        && glm::length(DensityOrigin)>=double(Planet.Shape.x)+Planet.Geometry.x
                            +(Planet.Ocean.x>0.0f ? std::max(Planet.TerrainBounds.x,Planet.Terrain.z) : Planet.TerrainBounds.x)
                        ) || (Planet.Shape.w==0.0f && Planet.State.w>0u))
                        && std::find(_CatalogFrame.PlanetCandidates.begin(),_CatalogFrame.PlanetCandidates.end(),PlanetIndex)
                            !=_CatalogFrame.PlanetCandidates.end();
                    if (ViewSource && Planet.Shape.w > 0.0f)
                        GroundCone = PlanetTerrainSkyCone(Planet, PlanetFrame, DensityOrigin);

                    // Orbital smooth media can share subpixel source evaluation;
                    // inside views and resolved rings retain the existing full path.
                    Reconstruct=ViewSource && Planet.RingShape.w==0.0f
                        && WorldRayCapacity/_WindowSize.width>=8u;
                    CachedGas=ViewSource && Planet.Shape.w>0.0f
                        && !std::getenv("NPGS_PLANET_GENERAL_GAS");
                    Emission=_CatalogFrame.PlanetFrames[PlanetIndex].Aurora.x>0.0f;
                    for(const auto& Line : _CatalogFrame.Planets->Emission[PlanetIndex].Airglow)
                        Emission=Emission || (Line.Profile.y>0.0f && glm::any(glm::notEqual(glm::vec3(Line.Spectrum),glm::vec3(0.0f))));
                    // 地形包围壳也有正高度。消光、发光、环和相机天空均缺席时才省去介质。
                    BareTerrain = Planet.Shape.w > 0.0f && Planet.Terrain.x > 0.0f && MatteLayer
                        && !PlanetHasIncidentVolume(Planet) && !Emission && Planet.RingShape.w == 0.0f;
                    const auto& Clouds=_CatalogFrame.Planets->Clouds[PlanetIndex];
                    unsigned ActiveClouds=0, LiquidRoots=0;
                    double LiquidThickness=0.0;
                    WaterCloudPair=true;
                    bool IndependentClouds=true;
                    for(const auto& Cloud : Clouds)
                    {
                        if(!(Cloud.Shape.z>0.0f)) continue;
                        IndependentClouds=IndependentClouds
                            && (Cloud.State.w==0u || Cloud.State.w==1u || Cloud.State.w==3u);
                        CloudTop=std::max(CloudTop,double(Cloud.Shape.y));
                        if(Cloud.State.w==0u)
                        {
                            ++LiquidRoots;
                            LiquidThickness=double(Cloud.Shape.y)-Cloud.Shape.x;
                        }
                        ++ActiveClouds;
                        bool LinkedIce=Cloud.State.w==2u && Cloud.State.y<Clouds.size()
                            && Clouds[Cloud.State.y].State.w==0u && Clouds[Cloud.State.y].Shape.z>0.0f;
                        WaterCloudPair=WaterCloudPair && (Cloud.State.w==0u || LinkedIce);
                    }
                    LiquidPlume=LiquidRoots>0u;
                    WaterCloudPair=WaterCloudPair && LiquidRoots==1u && ActiveClouds<=2u && Planet.Shape.w>0.0f;
                    if(std::getenv("NPGS_PLANET_SEGMENT_TRACE") && _WorldTimingFrames[CurrentFrame]==1)
                        NpgsCoreInfo("PLANET_SCALES radius={} polar={} atmosphere={} cloud_top={} scale_height={} camera_distance={} rayleigh={},{},{}",
                            Planet.Shape.x,Planet.Shape.y,Planet.Shape.z,CloudTop,Planet.Rayleigh.w,glm::length(DensityOrigin),
                            Planet.Rayleigh.x,Planet.Rayleigh.y,Planet.Rayleigh.z);
                    // A liquid column reuses the light at occupied locations along one ray.
                    // It does not need the angular grid or its separate raster pass.
                    double AboveClouds=glm::length(DensityOrigin)-double(Planet.Shape.x)-CloudTop;
                    AboveWaterClouds=WaterCloudPair && AboveClouds>0.0;
                    double CloudPixel=2.0*std::tan(0.5*double(_FrameWorldScene.FovRadians))
                        *AboveClouds/_WindowSize.height;
                    SharedLighting=Reconstruct && CloudTop>0.0
                        && (WaterCloudPair ? CloudPixel<LiquidThickness/24.0 : (AboveClouds<0.0 && LightGridFits))
                        && _FrameWorldScene.PlanetVolumetricClouds!=0
                        && !std::getenv("NPGS_PLANET_DISABLE_SHARED_LIGHT_GRID");
                    // 只有独立的液云柱（允许联动冰相）支持原生像素透射率拟合。
                    // 近轨道上，像素已覆盖细小云头，但仍能分辨随风伸长的云丝。
                    if(Reconstruct && MatteLayer && LiquidRoots==1u && WaterCloudPair
                        && !SharedLighting && Planet.Shape.w>0.0f && _FrameWorldScene.PlanetVolumetricClouds!=0)
                    {
                        double PixelAngle=2.0*std::tan(0.5*double(_FrameWorldScene.FovRadians))/_WindowSize.height;
                        double Footprint=PixelAngle*(glm::length(DensityOrigin)-Planet.Shape.x-CloudTop);
                        // 与 PlanetWaterGuide 和 PlanetCloudBanks 的完整细节区间一致。
                        // 云内和远轨道仍用原来的采样格，球边不会因步距过大而大量回退。
                        OrbitalWater=Footprint>=0.17*LiquidThickness
                            && Footprint<=0.00057*double(Planet.Shape.x);
                    }
                    // Keep liquid, aerosol and independent crystal layers. A linked
                    // ice child or an unknown material requires the general variant.
                    IndependentGiant=Reconstruct && Planet.Shape.w==0.0f && MatteLayer
                        && !SharedLighting && !Emission && _FrameWorldScene.PlanetVolumetricClouds!=0
                        && IndependentClouds && ActiveClouds>0u;
                    if(Reconstruct && Planet.Shape.w==0.0f)
                    {
                        double PixelAngle=2.0*std::tan(0.5*double(_FrameWorldScene.FovRadians))/_WindowSize.height;
                        double Footprint=PixelAngle*std::max(0.0,glm::length(DensityOrigin)
                            -double(Planet.Shape.x)-Planet.Shape.z);
                        for(const auto& Cloud : _CatalogFrame.Planets->Clouds[PlanetIndex])
                            if(Cloud.State.w==1u && Cloud.Shape.z>0.0f)
                                Column=Column || Footprint>0.125*std::max(
                                    0.6*double(Cloud.Shape.y-Cloud.Shape.x),0.004*double(Cloud.Shape.w));
                    }
                    Reflect = Planet.Shape.w > 0.0f && Planet.Ocean.y > 0.0f && Planet.Ocean.w == 0.0f;
                }
            }
            Layers.push_back({Source.Sphere, NoLayer, Index, true, Reflect, PlanetLayer, MatteLayer,
                ViewSource, Reconstruct, Column, CachedGas, SharedLighting, Emission, float(CloudTop),
                LiquidPlume, WaterCloudPair, BareTerrain, GroundCone, IndependentGiant, OrbitalWater, AboveWaterClouds});
        }
        for (int I = 0; I < _FrameWorldSurfaces.Count; ++I)
        {
            const auto& Surface = _FrameWorldSurfaces.Objects[I];
            Layers.push_back({glm::vec4(glm::vec3(Surface.Position),
                World::WorldSurfaceBound(Surface)), Surface.ScreenBounds, std::uint32_t(I), false});
        }
        std::sort(Layers.begin(), Layers.end(), [](const auto& A, const auto& B) {
            return glm::length(glm::vec3(A.Sphere)) > glm::length(glm::vec3(B.Sphere));
        });
        auto DrawPoints = [&](const glm::vec4& Sphere, const glm::vec4& Bounds, std::uint32_t Source) {
            if (_CatalogFrame.StarCount == 0) return;
            unsigned PointStamp = BeginDirectTiming(54);
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, DirectPointPipeline);
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, CatalogRasterLayout, 0,
                CatalogRasterShader->GetDescriptorSets(CurrentFrame), {});
            FLayerPush Push{Sphere, Bounds, Source};
            CommandBuffer.pushConstants(CatalogRasterLayout, vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eFragment,
                0, 36, &Push);
            CommandBuffer.drawIndirect(*CatalogWorkBuffers[CurrentFrame]->GetBuffer(), 16, 1, 16);
            EndDirectTiming(PointStamp);
        };
        auto PlanetPipeline = [&](const char* Name,bool SharedLighting=false,bool Emission=true,bool WaterCloudPair=false) {
            std::string Variant=std::string(Name)+(_FrameWorldScene.PlanetVolumetricClouds==0
                ? "CloudsOff" : (SharedLighting ? "LightingGrid" : ""));
            if(SharedLighting && WaterCloudPair) Variant+="WaterPair";
            return PipelineManager->GetPipeline(Variant+(Emission ? "" : "NoEmission"));
        };
        for (const auto& Layer : Layers)
        {
            // 先画当前体积后方的星点。之前写入的深度排除已合成的更远层。
            DrawPoints(Layer.Sphere, Layer.Bounds, Layer.Catalog ? Layer.Index : (Layer.Index | 0x80000000u));
            if (Layer.Catalog)
            {
                unsigned SurfaceStamp = BeginDirectTiming(55);
                auto MaterialPipeline=DirectSurfacePipeline;
                if (SpecializedMaterials && Layer.BareTerrain)
                    MaterialPipeline=PipelineManager->GetPipeline("WorldPlanetLayerPipelineBareTerrain");
                else if (SpecializedMaterials && Layer.Planet)
                    MaterialPipeline=FullPlanetSegments && Layer.ViewSource && Layer.Reconstruct
                        ? PlanetPipeline(Layer.Matte
                            ? "WorldPlanetMatteReconstructedLayerPipeline" : "WorldPlanetReconstructedLayerPipeline")
                        : FullPlanetSegments && Layer.ViewSource
                        ? PlanetPipeline(Layer.CachedGas
                            ? (Layer.Matte ? "WorldPlanetMatteCachedGasFullLayerPipeline" : "WorldPlanetCachedGasFullLayerPipeline")
                            : (Layer.Matte ? "WorldPlanetMatteFullLayerPipeline" : "WorldPlanetFullLayerPipeline"),false,Layer.Emission)
                        : PlanetPipeline("WorldPlanetLayerPipeline",false,Layer.Emission);
                auto DrawMaterial = [&](vk::Pipeline Pipeline) {
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,Pipeline);
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics,CatalogRasterLayout,0,
                        CatalogRasterShader->GetDescriptorSets(CurrentFrame),{});
                    CommandBuffer.draw(6,1,0,Layer.Index|0x80000000u);
                };
                if (SpecializedMaterials && FullPlanetSegments && Layer.ViewSource && Layer.Planet)
                {
                    auto PreparePipeline=PlanetPipeline(Layer.Matte
                        ? "WorldPlanetMatteGroundPreparePipeline" : "WorldPlanetGroundPreparePipeline");
                    std::uint32_t Rows=WorldRayCapacity/_WindowSize.width;
                    unsigned Spacing=2u;
                    float ViewCellBudget=128.0f;
                    bool Diamond=false;
                    if((Layer.SharedLighting || (Layer.Column && !Layer.Emission)) && _FrameWorldScene.PlanetVolumetricClouds!=0)
                    {
                        const char* Value=std::getenv("NPGS_PLANET_GRID_SPACING");
                        unsigned Requested=Value ? unsigned(std::atoi(Value)) : 4u;
                        // Four-pixel columns preserve the transverse weather gradients at orbital distances.
                        // Retain the interleaved grid for extended non-droplet clouds around the observer.
                        Diamond=!Value && Layer.SharedLighting && !Layer.LiquidPlume
                            && Rows>=24u && _WindowSize.width>=8u && _WindowSize.height>=8u;
                        const bool WaterGrid=Layer.SharedLighting && Layer.WaterCloudPair && !Diamond;
                        if(!Value && WaterGrid)
                        {
                            // 近景以画幅为准选步距，避免视线移过云底时整屏换格。
                            constexpr std::uint64_t RayBudget=144u*1024u;
                            const std::uint64_t Pixels=std::uint64_t(_WindowSize.width)*_WindowSize.height;
                            Requested=Pixels>25u*RayBudget ? 6u
                                : Pixels>16u*RayBudget ? 5u
                                : Pixels>9u*RayBudget ? 4u : 3u;
                        }
                        if(Diamond) Requested=8u;
                        const bool WaterSpacing=WaterGrid && (Requested==3u || Requested==5u || Requested==6u);
                        if((Requested==4u || Requested==8u || WaterSpacing) && Rows>=3u*Requested)
                            Spacing=Requested;
                        // 在每个保留的方向上增加沿程采样，抑制稀疏网格放大的云中亮斑。
                        if(WaterSpacing && Spacing>4u) ViewCellBudget=32.0f*float(Spacing);
                    }
                    // 3×3 重建在最近格点两侧各读一格，条带末端可能跨入下一个格点。
                    if(Layer.OrbitalWater && Rows>=16u)
                    {
                        const char* Value=std::getenv("NPGS_PLANET_GRID_SPACING");
                        if(!Value || std::atoi(Value)==4) Spacing=4u;
                    }
                    const bool FilteredGrid=Layer.OrbitalWater || (Layer.Column && !Layer.Emission) || (Layer.SharedLighting && !Diamond);
                    unsigned TopHalo=Spacing;
                    unsigned BottomHalo=Spacing;
                    unsigned StripLead=0u;
                    if(Layer.Reconstruct)
                    {
                        // 沿等深线查找时，上下条带要能读到相同的格点。首行与格点对齐，
                        // 末行在下一条带前一行，最后可达的格点比上侧少一个步距。
                        const bool ThinLimb=Spacing==2u && !Layer.SharedLighting;
                        if(!Diamond && (ThinLimb || Layer.AboveWaterClouds) && Layer.CloudTop>0.0f
                            && _FrameWorldScene.PlanetVolumetricClouds!=0)
                        {
                            const unsigned Radius=Spacing==2u ? 8u : 2u*Spacing;
                            if(Spacing==2u) BottomHalo=2u*Spacing;
                            if(Rows>=2u*Radius+Spacing)
                            {
                                TopHalo=Radius;
                                BottomHalo=Radius-Spacing+1u;
                            }
                        }
                        if(Rows>=_WindowSize.height) Rows=_WindowSize.height;
                        else
                        {
                            // 二次核的中心为 round(y/Spacing)。把条带切在最近格点分界上，
                            // 从中心前一格读至末中心后一格，半开区间的末格只占一行。
                            // 菱形网格和沿等深线重建的条带保持格点对齐。
                            if(FilteredGrid && !Diamond && TopHalo==Spacing)
                            {
                                StripLead=Spacing/2u;
                                BottomHalo=1u;
                            }
                            Rows=((Rows-TopHalo-BottomHalo)/Spacing)*Spacing;
                        }
                    }
                    for (std::uint32_t Row=0;Row<_WindowSize.height;Row+=Rows)
                    {
                        CommandBuffer.endRendering();
                        vk::MemoryBarrier2 Reuse(vk::PipelineStageFlagBits2::eAllCommands,
                            vk::AccessFlagBits2::eMemoryRead|vk::AccessFlagBits2::eMemoryWrite,
                            vk::PipelineStageFlagBits2::eFragmentShader
                                |vk::PipelineStageFlagBits2::eEarlyFragmentTests|vk::PipelineStageFlagBits2::eLateFragmentTests,
                            vk::AccessFlagBits2::eShaderWrite
                                |vk::AccessFlagBits2::eDepthStencilAttachmentRead|vk::AccessFlagBits2::eDepthStencilAttachmentWrite);
                        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reuse));
                        std::uint32_t FirstRow=Row-std::min(Row,StripLead);
                        std::uint32_t LastRow=Row+Rows>=_WindowSize.height ? _WindowSize.height : Row+Rows-StripLead;
                        vk::Rect2D Strip({0,int(FirstRow)},{_WindowSize.width,LastRow-FirstRow});
                        std::uint32_t HaloFirst=Layer.Reconstruct ? Row-std::min(Row,TopHalo) : Row;
                        std::uint32_t HaloLast=std::min(_WindowSize.height,Row+Rows+(Layer.Reconstruct ? BottomHalo : 0u));
                        vk::Rect2D Halo({0,int(HaloFirst)},{_WindowSize.width,HaloLast-HaloFirst});
                        CommandBuffer.setScissor(0,1,&Halo);
                        CommandBuffer.beginRendering(RenderingInfo);
                        FLayerPush GroundArgs{glm::vec4(Layer.GroundCone, 0.0f), NoLayer, Layer.Index};
                        CommandBuffer.pushConstants(CatalogRasterLayout,
                            vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eFragment, 0, 36, &GroundArgs);
                        unsigned GroundStamp=BeginDirectTiming(62);
                        DrawMaterial(PreparePipeline);
                        EndDirectTiming(GroundStamp);
                        CommandBuffer.endRendering();
                        // Entry depth and the fallback mask cross rendering scopes with the scratch data.
                        auto MaterialStages=vk::PipelineStageFlagBits2::eFragmentShader
                            |vk::PipelineStageFlagBits2::eEarlyFragmentTests|vk::PipelineStageFlagBits2::eLateFragmentTests;
                        vk::MemoryBarrier2 Ready(MaterialStages,
                            vk::AccessFlagBits2::eShaderWrite|vk::AccessFlagBits2::eDepthStencilAttachmentWrite,
                            MaterialStages,vk::AccessFlagBits2::eShaderRead
                                |vk::AccessFlagBits2::eDepthStencilAttachmentRead|vk::AccessFlagBits2::eDepthStencilAttachmentWrite);
                        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
                        if(Layer.Reconstruct)
                        {
                            if(Layer.SharedLighting && !Layer.WaterCloudPair)
                            {
                                std::uint32_t First=std::uint32_t(std::max(0.0,
                                    std::floor(double(HaloFirst)*LightHeight/_WindowSize.height-0.5)));
                                std::uint32_t Last=std::min(LightHeight,std::uint32_t(std::ceil(
                                    double(HaloLast)*LightHeight/_WindowSize.height+0.5)));
                                vk::Viewport LightViewport(0.0f,float(LightHeight),float(LightWidth),
                                    -float(LightHeight),0.0f,1.0f);
                                vk::Rect2D LightStrip({0,int(First)},{LightWidth,Last-First});
                                CommandBuffer.setViewport(0,1,&LightViewport);
                                CommandBuffer.setScissor(0,1,&LightStrip);
                                CommandBuffer.beginRendering(RenderingInfo);
                                unsigned LightStamp=BeginDirectTiming(66);
                                DrawMaterial(PipelineManager->GetPipeline("WorldPlanetCloudLightGridPipeline"));
                                EndDirectTiming(LightStamp);
                                CommandBuffer.endRendering();
                                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
                            }
                            auto MediumPipeline=Layer.IndependentGiant
                                ? PipelineManager->GetPipeline("WorldPlanetMediumPreparePipelineGiantNoEmission")
                                : PlanetPipeline(Layer.CachedGas
                                    ? "WorldPlanetCachedGasMediumPreparePipeline" : "WorldPlanetMediumPreparePipeline",
                                    Layer.SharedLighting,Layer.Emission,Layer.WaterCloudPair);
                            const char* CellBudget=std::getenv("NPGS_CLOUD_VIEW_CELLS");
                            float Capacity=CellBudget ? float(std::clamp(std::atoi(CellBudget),2,256)) : ViewCellBudget;
                            FLayerPush Grid{glm::vec4(Capacity,float(HaloFirst),float(HaloLast),0),glm::vec4(float(Spacing),Layer.CloudTop,
                                Layer.Column && !Layer.Emission && Spacing>2u ? 1.0f : 0.0f,Diamond ? 1.0f : 0.0f),Layer.Index};
                            const float Shift=0.5f-0.5f/float(Spacing);
                            auto DrawGrid=[&](vk::Pipeline Pipeline) {
                                for(unsigned Phase=0;Phase<(Diamond ? 2u : 1u);++Phase)
                                {
                                    // A sample of this phase lies at Spacing*k + Phase*Spacing/2.
                                    // Clip the two lattices separately at a partial row or column.
                                    unsigned Inset=Phase*Spacing/2;
                                    unsigned Width=(_WindowSize.width+Spacing-1u-Inset)/Spacing;
                                    unsigned Last=(HaloLast+Spacing-1u-Inset)/Spacing;
                                    vk::Rect2D MediumStrip({0,int(HaloFirst/Spacing)},
                                        {Width,Last-HaloFirst/Spacing});
                                    CommandBuffer.setScissor(0,1,&MediumStrip);
                                    Grid.Bounds.w=Diamond ? float(Phase+1) : 0.0f;
                                    CommandBuffer.pushConstants(CatalogRasterLayout,
                                        vk::ShaderStageFlagBits::eVertex|vk::ShaderStageFlagBits::eFragment,0,36,&Grid);
                                    float Offset=Shift-0.5f*Phase;
                                    vk::Viewport View(Offset,float(_WindowSize.height)/Spacing+Offset,
                                        float(_WindowSize.width)/Spacing,-float(_WindowSize.height)/Spacing,0.0f,1.0f);
                                    CommandBuffer.setViewport(0,1,&View);
                                    DrawMaterial(Pipeline);
                                }
                            };
                            if(Layer.Column && _FrameWorldScene.PlanetVolumetricClouds!=0)
                            {
                                CommandBuffer.beginRendering(RenderingInfo);
                                unsigned ColumnStamp=BeginDirectTiming(65);
                                DrawGrid(PipelineManager->GetPipeline(Layer.IndependentGiant
                                    ? "WorldPlanetColumnPreparePipelineGiantNoEmission" : "WorldPlanetColumnPreparePipeline"));
                                EndDirectTiming(ColumnStamp);
                                CommandBuffer.endRendering();
                                CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
                            }
                            CommandBuffer.beginRendering(RenderingInfo);
                            unsigned PrepareStamp=BeginDirectTiming(63);
                            DrawGrid(MediumPipeline);
                            EndDirectTiming(PrepareStamp);
                            CommandBuffer.endRendering();
                            CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
                            vk::Viewport FullViewport(0.0f,float(_WindowSize.height),float(_WindowSize.width),
                                -float(_WindowSize.height),0.0f,1.0f);
                            CommandBuffer.setViewport(0,1,&FullViewport);
                        }
                        CommandBuffer.setScissor(0,1,&Strip);
                        CommandBuffer.beginRendering(RenderingInfo);
                        unsigned MediumStamp=BeginDirectTiming(Layer.Reconstruct ? 64u : 63u);
                        DrawMaterial(MaterialPipeline);
                        if(Layer.Reconstruct)
                        {
                            unsigned FallbackStamp = BeginDirectTiming(PlanetFallbackTiming);
                            if(Layer.IndependentGiant)
                                DrawMaterial(PipelineManager->GetPipeline("WorldPlanetMatteMediumFallbackPipelineGiantNoEmission"));
                            else
                                DrawMaterial(PlanetPipeline(Layer.CachedGas
                                    ? (Layer.Matte ? "WorldPlanetMatteCachedGasMediumFallbackPipeline" : "WorldPlanetCachedGasMediumFallbackPipeline")
                                    : (Layer.Matte ? "WorldPlanetMatteMediumFallbackPipeline" : "WorldPlanetMediumFallbackPipeline"),false,Layer.Emission));
                            EndDirectTiming(FallbackStamp);
                        }
                        EndDirectTiming(MediumStamp);
                    }
                    CommandBuffer.setScissor(0,1,&Scissor);
                }
                else DrawMaterial(MaterialPipeline);
                EndDirectTiming(SurfaceStamp);
                if (Layer.Reflect && _CatalogFrame.Sky)
                {
                    unsigned ReflectionStamp = BeginDirectTiming(56);
                    // Project once per source; each visible layer reuses this frame-local queue.
                    CommandBuffer.endRendering();
                    auto& Work = *PlanetReflectionBuffers[CurrentFrame]->GetBuffer();
                    vk::MemoryBarrier2 Reuse(vk::PipelineStageFlagBits2::eAllCommands,
                        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
                        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite);
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Reuse));
                    const std::array<std::uint32_t, 4> Draw{6, 0, 0, 0x40000000u};
                    CommandBuffer.updateBuffer(Work, 0, sizeof(Draw), Draw.data());
                    vk::MemoryBarrier2 Start(vk::PipelineStageFlagBits2::eTransfer,
                        vk::AccessFlagBits2::eTransferWrite, vk::PipelineStageFlagBits2::eComputeShader,
                        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Start));
                    auto ProjectionLayout = PipelineManager->GetPipelineLayout("PlanetReflectionProjectPipeline");
                    const std::array<std::uint32_t, 2> Projection{Layer.Index, std::uint32_t(_CatalogFrame.Sky->Sources.size())};
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,
                        PipelineManager->GetPipeline("PlanetReflectionProjectPipeline"));
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, ProjectionLayout, 0,
                        CatalogComputeShaders[9]->GetDescriptorSets(CurrentFrame), {});
                    CommandBuffer.pushConstants(ProjectionLayout, vk::ShaderStageFlagBits::eCompute,
                        0, sizeof(Projection), Projection.data());
                    CommandBuffer.dispatch((Projection[1] + 63u) / 64u, 1, 1);
                    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,
                        vk::AccessFlagBits2::eShaderWrite,
                        vk::PipelineStageFlagBits2::eVertexShader | vk::PipelineStageFlagBits2::eFragmentShader
                            | vk::PipelineStageFlagBits2::eDrawIndirect,
                        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eIndirectCommandRead);
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
                    CommandBuffer.beginRendering(RenderingInfo);
                    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, CatalogRasterLayout, 0,
                        CatalogRasterShader->GetDescriptorSets(CurrentFrame), {});
                    FLayerPush Reflection{NoLayer, NoLayer, Layer.Index};
                    unsigned PrepareStamp = BeginDirectTiming(59);
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,
                        PipelineManager->GetPipeline("WorldCatalogReflectionPreparePipeline"));
                    CommandBuffer.pushConstants(CatalogRasterLayout,
                        vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eFragment, 0, 36, &Reflection);
                    CommandBuffer.draw(6, 1, 0, 0x7fffffffu);
                    CommandBuffer.endRendering();
                    vk::MemoryBarrier2 SurfaceReady(vk::PipelineStageFlagBits2::eFragmentShader,
                        vk::AccessFlagBits2::eShaderWrite, vk::PipelineStageFlagBits2::eFragmentShader,
                        vk::AccessFlagBits2::eShaderRead);
                    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(SurfaceReady));
                    CommandBuffer.beginRendering(RenderingInfo);
                    EndDirectTiming(PrepareStamp);
                    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics,
                        PipelineManager->GetPipeline("WorldCatalogReflectionPipeline"));
                    CommandBuffer.pushConstants(CatalogRasterLayout,
                        vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eFragment, 0, 36, &Reflection);
                    CommandBuffer.drawIndirect(Work, 0, 1, 16);
                    EndDirectTiming(ReflectionStamp);
                }
            }
            else
            {
                if (!WorldSurfacePipeline) WorldSurfacePipeline=PipelineManager->GetPipeline("WorldSurfacePipeline");
                CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, WorldSurfacePipeline);
                CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, WorldSurfacePipelineLayout, 0,
                    WorldSurfaceShader->GetDescriptorSets(CurrentFrame), {});
                CommandBuffer.draw(6, 1, 0, Layer.Index);
            }
        }
        DrawPoints(NoLayer, NoLayer, 0xffffffffu);
        CommandBuffer.endRendering();
        EndDirectTiming(DirectStamp);
    }
}

void FBlackHoleRenderer::RecordPrepass(vk::CommandBuffer CommandBuffer)
{
    vk::Extent2D CurrentHalfSize = {_WindowSize.width / 2, _WindowSize.height / 2};
    if (CurrentHalfSize.width == 0)
        CurrentHalfSize.width = 1;
    if (CurrentHalfSize.height == 0)
        CurrentHalfSize.height = 1;

    // 同一缓冲跨帧复用，下一次写入等待前一帧 composite 读取完成。
    vk::MemoryBarrier2 PhaseWriteBarrier(vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(PhaseWriteBarrier));

    // 定义视口和裁剪
    vk::Viewport PrepassViewport(0.0f, static_cast<float>(CurrentHalfSize.height),
                                 static_cast<float>(CurrentHalfSize.width), -static_cast<float>(CurrentHalfSize.height),
                                 0.0f, 1.0f);
    vk::Rect2D PrepassScissor({0, 0}, CurrentHalfSize);

    {
        vk::ImageMemoryBarrier2 b1(vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone,
                                   vk::PipelineStageFlagBits2::eColorAttachmentOutput,
                                   vk::AccessFlagBits2::eColorAttachmentWrite, vk::ImageLayout::eUndefined,
                                   vk::ImageLayout::eColorAttachmentOptimal, vk::QueueFamilyIgnored,
                                   vk::QueueFamilyIgnored, *DistortionAttachment->GetImage(), SubresourceRange);
        vk::ImageMemoryBarrier2 b2(vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone,
                                   vk::PipelineStageFlagBits2::eColorAttachmentOutput,
                                   vk::AccessFlagBits2::eColorAttachmentWrite, vk::ImageLayout::eUndefined,
                                   vk::ImageLayout::eColorAttachmentOptimal, vk::QueueFamilyIgnored,
                                   vk::QueueFamilyIgnored, *VolumetricAttachment->GetImage(), SubresourceRange);
        std::array barriers = {b1, b2};
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo()
                                           .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                           .setImageMemoryBarriers(barriers));
    }

    std::array<vk::RenderingAttachmentInfo, 2> PrepassAttachments = {DistortionAttachmentInfo,
                                                                     VolumetricAttachmentInfo};

    vk::RenderingInfo PrepassRenderingInfo = vk::RenderingInfo()
                                                 .setRenderArea(vk::Rect2D({0, 0}, CurrentHalfSize))
                                                 .setLayerCount(1)
                                                 .setColorAttachments(PrepassAttachments); // 或者使用

    CommandBuffer.setViewport(0, 1, &PrepassViewport);
    CommandBuffer.setScissor(0, 1, &PrepassScissor);
    CommandBuffer.beginRendering(PrepassRenderingInfo);
    CommandBuffer.bindVertexBuffers(0, *QuadOnlyVertexBuffer->GetBuffer(), Offset);
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, PrepassPipeline);
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, PrepassPipelineLayout, 0,
                                     PrepassShader->GetDescriptorSets(CurrentFrame), {});
    CommandBuffer.draw(6, 1, 0, 0);
    CommandBuffer.endRendering();
}
void FBlackHoleRenderer::RecordComposite(vk::CommandBuffer CommandBuffer)
{
    // PASS 2: Composite (Render to BlackHoleAttachment, Reading Prepass)
    vk::MemoryBarrier2 PhaseReadBarrier(vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderWrite, vk::PipelineStageFlagBits2::eFragmentShader,
        vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(PhaseReadBarrier));

    // 1. Barrier: Transition Prepass Attachments to ShaderReadOnly
    //    Barrier: Transition Composite Output (BlackHole) to ColorAttachmentOptimal
    {
        // Distortion & Volumetric: Write -> Read
        vk::ImageMemoryBarrier2 b1(
            vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
            vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
            vk::ImageLayout::eColorAttachmentOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *DistortionAttachment->GetImage(), SubresourceRange);
        vk::ImageMemoryBarrier2 b2(
            vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
            vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
            vk::ImageLayout::eColorAttachmentOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *VolumetricAttachment->GetImage(), SubresourceRange);
        // BlackHole: Undef -> Write
        vk::ImageMemoryBarrier2 b3(vk::PipelineStageFlagBits2::eTopOfPipe, vk::AccessFlagBits2::eNone,
                                   vk::PipelineStageFlagBits2::eColorAttachmentOutput,
                                   vk::AccessFlagBits2::eColorAttachmentWrite, vk::ImageLayout::eUndefined,
                                   vk::ImageLayout::eColorAttachmentOptimal, vk::QueueFamilyIgnored,
                                   vk::QueueFamilyIgnored, *BlackHoleAttachment->GetImage(), SubresourceRange);

        std::array barriers = {b1, b2, b3};
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo()
                                           .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                           .setImageMemoryBarriers(barriers));
    }

    vk::RenderingInfo CompositeRenderingInfo = vk::RenderingInfo()
                                                   .setRenderArea(vk::Rect2D({0, 0}, _WindowSize))
                                                   .setLayerCount(1)
                                                   .setColorAttachments(BlackHoleAttachmentInfo);

    vk::Viewport FullViewport(0.0f, float(_WindowSize.height), float(_WindowSize.width), -float(_WindowSize.height),
                              0.0f, 1.0f);
    vk::Rect2D FullScissor({0, 0}, _WindowSize);
    CommandBuffer.setViewport(0, 1, &FullViewport);
    CommandBuffer.setScissor(0, 1, &FullScissor);
    CommandBuffer.beginRendering(CompositeRenderingInfo);
    CommandBuffer.bindVertexBuffers(0, *QuadOnlyVertexBuffer->GetBuffer(), Offset);
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, CompositePipeline);
    // 注意：Composite Shader 的 Descriptor Set 包含了 Prepass 的结果
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, CompositePipelineLayout, 0,
                                     CompositeShader->GetDescriptorSets(CurrentFrame), {});
    CommandBuffer.draw(6, 1, 0, 0);
    CommandBuffer.endRendering();
}
void FBlackHoleRenderer::RecordHistoryCopy(vk::CommandBuffer CommandBuffer)
{
    vk::ImageMemoryBarrier2 PreCopySrcBarrier(
        vk::PipelineStageFlagBits2::eColorAttachmentOutput, vk::AccessFlagBits2::eColorAttachmentWrite,
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
        vk::ImageLayout::eColorAttachmentOptimal, vk::ImageLayout::eTransferSrcOptimal, vk::QueueFamilyIgnored,
        vk::QueueFamilyIgnored, *BlackHoleAttachment->GetImage(), SubresourceRange);

    vk::ImageMemoryBarrier2 PreCopyDstBarrier(
        vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::ImageLayout::eShaderReadOnlyOptimal, vk::ImageLayout::eTransferDstOptimal, vk::QueueFamilyIgnored,
        vk::QueueFamilyIgnored, *HistoryAttachment->GetImage(), SubresourceRange);

    std::array PreCopyBarriers{PreCopySrcBarrier, PreCopyDstBarrier};
    vk::DependencyInfo PreCopyDependencyInfo = vk::DependencyInfo()
                                                   .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                                   .setImageMemoryBarriers(PreCopyBarriers);

    vk::ImageCopy HistoryCopyRegion =
        vk::ImageCopy()
            .setSrcSubresource(vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1))
            .setDstSubresource(vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1))
            .setExtent(vk::Extent3D(_WindowSize.width, _WindowSize.height, 1));

    CommandBuffer.pipelineBarrier2(PreCopyDependencyInfo);
    CommandBuffer.copyImage(*BlackHoleAttachment->GetImage(), vk::ImageLayout::eTransferSrcOptimal,
                            *HistoryAttachment->GetImage(), vk::ImageLayout::eTransferDstOptimal, HistoryCopyRegion);

    vk::ImageMemoryBarrier2 PostCopySrcBarrier(
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferRead,
        vk::PipelineStageFlagBits2::eComputeShader, vk::AccessFlagBits2::eShaderRead,
        vk::ImageLayout::eTransferSrcOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
        vk::QueueFamilyIgnored, *BlackHoleAttachment->GetImage(), SubresourceRange);

    vk::ImageMemoryBarrier2 PostCopyDstBarrier(
        vk::PipelineStageFlagBits2::eTransfer, vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eFragmentShader, vk::AccessFlagBits2::eShaderRead,
        vk::ImageLayout::eTransferDstOptimal, vk::ImageLayout::eShaderReadOnlyOptimal, vk::QueueFamilyIgnored,
        vk::QueueFamilyIgnored, *HistoryAttachment->GetImage(), SubresourceRange);

    std::array PostCopyBarriers{PostCopySrcBarrier, PostCopyDstBarrier};
    vk::DependencyInfo PostCopyDependencyInfo = vk::DependencyInfo()
                                                    .setDependencyFlags(vk::DependencyFlagBits::eByRegion)
                                                    .setImageMemoryBarriers(PostCopyBarriers);

    CommandBuffer.pipelineBarrier2(PostCopyDependencyInfo);
    //CurrentBuffer.End();

    //_VulkanContext->ExecuteGraphicsCommands(CurrentBuffer);

    //// Record PreBloom rendering commands
    //// ----------------------------------
    //CurrentBuffer = PreBloomCommandBuffers[CurrentFrame];
    //CurrentBuffer.Begin(vk::CommandBufferUsageFlagBits::eOneTimeSubmit);
}
void FBlackHoleRenderer::RecordBlend(vk::CommandBuffer CommandBuffer)
{
    bool Initialized = _SceneColorLayout != vk::ImageLayout::eUndefined;
    auto PreviousLayout = _SceneColorLayout;
    _SceneColorLayout = vk::ImageLayout::eColorAttachmentOptimal;
    // 7. Blend Pass: 渲染到 SceneColorAttachment
    {
        vk::ImageMemoryBarrier2 sceneColorInitBarrier(
            vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
            vk::PipelineStageFlagBits2::eColorAttachmentOutput,
            vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite,
            PreviousLayout, vk::ImageLayout::eColorAttachmentOptimal, vk::QueueFamilyIgnored,
            vk::QueueFamilyIgnored, *SceneColorAttachment->GetImage(), SubresourceRange);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(sceneColorInitBarrier));

        auto Color = SceneColorAttachmentInfo;
        Color.setLoadOp(Initialized ? vk::AttachmentLoadOp::eLoad : vk::AttachmentLoadOp::eClear);
        vk::RenderingInfo sceneRenderingInfo = vk::RenderingInfo()
                                                   .setRenderArea(vk::Rect2D({0, 0}, _WindowSize))
                                                   .setLayerCount(1)
                                                   .setColorAttachments(Color);

        CommandBuffer.beginRendering(sceneRenderingInfo);
        // 世界传播会缩小动态裁剪区；最终合成必须重新覆盖整个附件。
        vk::Viewport Viewport(0.0f, float(_WindowSize.height), float(_WindowSize.width),
                              -float(_WindowSize.height), 0.0f, 1.0f);
        vk::Rect2D Scissor({0, 0}, _WindowSize);
        CommandBuffer.setViewport(0, 1, &Viewport);
        CommandBuffer.setScissor(0, 1, &Scissor);
        CommandBuffer.bindVertexBuffers(0, *QuadOnlyVertexBuffer->GetBuffer(), Offset);
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, BlendPipeline);
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, BlendPipelineLayout, 0,
                                         BlendShader->GetDescriptorSets(CurrentFrame), {});
        struct
        {
            FLensOptics::FCameraSettings Camera;
            int Spacelike;
        } Display{_CameraSettings, _FrameWorldScene.CameraTopology.x != 0 && _FrameWorldScene.CausalSign > 0};
        if (_DemoBackground != 0) Display.Camera.HdrMode = -1;
        CommandBuffer.pushConstants(BlendPipelineLayout, vk::ShaderStageFlagBits::eFragment,
            0, sizeof(Display), &Display);
        CommandBuffer.draw(6, 1, 0, 0);
        CommandBuffer.endRendering();
    }
}
void FBlackHoleRenderer::SetWorldGuides(std::vector<World::FGuideSegment> Segments)
{
    std::erase_if(Segments, [this](const auto& Segment) {
        return (_GuideSettings.EnabledCategories & (1u << unsigned(Segment.Category))) == 0;
    });
    auto Earlier = [](const auto& A, const auto& B) { return A.Priority < B.Priority; };
    if (!std::is_sorted(Segments.begin(), Segments.end(), Earlier))
    {
        std::vector<std::size_t> Order(Segments.size());
        for (std::size_t I = 0; I < Order.size(); ++I) Order[I] = I;
        std::stable_sort(Order.begin(), Order.end(), [&](auto A, auto B) { return Earlier(Segments[A], Segments[B]); });
        std::vector<World::FGuideSegment> Sorted;
        Sorted.reserve(Segments.size());
        for (auto Index : Order) Sorted.push_back(Segments[Index]);
        Segments = std::move(Sorted);
    }
    _GuideSegments = std::move(Segments);
}

void FBlackHoleRenderer::RecordGuides(vk::CommandBuffer CommandBuffer)
{
    if (_GuideSegments.empty()) return;
    unsigned Stamp = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Stamp + 1 < WorldTimingStride;
    if (Timed) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
        _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp);
    auto& Buffer = GuideBuffers[CurrentFrame];
    auto& Capacity = _GuideCapacities[CurrentFrame];
    if (_GuideSegments.size() > Capacity)
    {
        Capacity = std::bit_ceil(_GuideSegments.size());
        Buffer = MakeCatalogBuffer(Capacity * sizeof(World::FGuideSegment),
            vk::BufferUsageFlagBits::eStorageBuffer);
        Buffer->EnablePersistentMapping();
        GuideShader->WriteDynamicDescriptors(0, 0, CurrentFrame, vk::DescriptorType::eStorageBuffer,
            std::vector<vk::DescriptorBufferInfo>{{*Buffer->GetBuffer(), 0, Capacity * sizeof(World::FGuideSegment)}});
    }
    Buffer->CopyData(0, 0, _GuideSegments.size() * sizeof(World::FGuideSegment), _GuideSegments.data());
    vk::MemoryBarrier2 Ready(
        vk::PipelineStageFlagBits2::eColorAttachmentOutput | vk::PipelineStageFlagBits2::eLateFragmentTests
            | vk::PipelineStageFlagBits2::eEarlyFragmentTests,
        vk::AccessFlagBits2::eColorAttachmentWrite | vk::AccessFlagBits2::eDepthStencilAttachmentWrite,
        vk::PipelineStageFlagBits2::eColorAttachmentOutput | vk::PipelineStageFlagBits2::eEarlyFragmentTests
            | vk::PipelineStageFlagBits2::eLateFragmentTests,
        vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite
            | vk::AccessFlagBits2::eDepthStencilAttachmentRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    auto Color = SceneColorAttachmentInfo;
    Color.setLoadOp(vk::AttachmentLoadOp::eLoad);
    vk::RenderingAttachmentInfo Depth;
    Depth.setImageView(*WorldDepthAttachment->GetImageView())
        .setImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eLoad).setStoreOp(vk::AttachmentStoreOp::eStore);
    vk::RenderingInfo Rendering;
    Rendering.setRenderArea(vk::Rect2D({0, 0}, _WindowSize)).setLayerCount(1)
        .setColorAttachments(Color).setPDepthAttachment(&Depth).setPStencilAttachment(&Depth);
    CommandBuffer.beginRendering(Rendering);
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eGraphics, GuidePipeline);
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, GuideLayout, 0,
        GuideShader->GetDescriptorSets(CurrentFrame), {});
    struct FCamera { glm::mat4 InverseFrame; glm::vec4 View; };
    FCamera Camera{glm::mat4(glm::inverse(glm::dmat4(_FrameWorldScene.CameraFrame))),
        {_FrameWorldScene.Resolution.x, _FrameWorldScene.Resolution.y,
            std::tan(0.5f * _FrameWorldScene.FovRadians), float(_FrameWorldScene.CausalSign)}};
    CommandBuffer.pushConstants(GuideLayout, vk::ShaderStageFlagBits::eVertex, 0, sizeof(Camera), &Camera);
    CommandBuffer.draw(6, std::uint32_t(_GuideSegments.size()), 0, 0);
    CommandBuffer.endRendering();
    if (Timed)
    {
        CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
            _WorldTimingPool, WorldTimingStride * CurrentFrame + Stamp + 1);
        WorldTimingPasses[CurrentFrame].push_back(25);
    }
}
void FBlackHoleRenderer::InitializeAttachments()
{
    DistortionAttachmentInfo =
        vk::RenderingAttachmentInfo()
            .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
            .setLoadOp(vk::AttachmentLoadOp::eClear)
            .setStoreOp(vk::AttachmentStoreOp::eStore)
            .setClearValue(vk::ClearValue(vk::ClearColorValue(std::array<float, 4>{0.0f, 0.0f, 0.0f, 0.0f})));

    // Prepass 输出 1
    VolumetricAttachmentInfo =
        vk::RenderingAttachmentInfo()
            .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
            .setLoadOp(vk::AttachmentLoadOp::eClear)
            .setStoreOp(vk::AttachmentStoreOp::eStore)
            .setClearValue(vk::ClearValue(vk::ClearColorValue(std::array<float, 4>{0.0f, 0.0f, 0.0f, 0.0f})));

    // Composite 输出
    BlackHoleAttachmentInfo = vk::RenderingAttachmentInfo()
                                  .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
                                  .setLoadOp(vk::AttachmentLoadOp::eClear)
                                  .setClearValue(vk::ClearValue(vk::ClearColorValue(std::array<float, 4>{0, 0, 0, 1})))
                                  .setStoreOp(vk::AttachmentStoreOp::eStore);

    HistoryAttachmentInfo = vk::RenderingAttachmentInfo()
                                .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
                                .setLoadOp(vk::AttachmentLoadOp::eClear)
                                .setStoreOp(vk::AttachmentStoreOp::eStore);




    SceneColorAttachmentInfo = vk::RenderingAttachmentInfo()
                                   .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
                                   .setLoadOp(vk::AttachmentLoadOp::eClear)
                                   .setStoreOp(vk::AttachmentStoreOp::eStore);

    vk::Extent2D HalfWindowSize = {_WindowSize.width / 2, _WindowSize.height / 2};
    if (HalfWindowSize.width == 0)
        HalfWindowSize.width = 1;
    if (HalfWindowSize.height == 0)
        HalfWindowSize.height = 1;

    CreateFramebuffers();

    _VulkanContext->RegisterAutoRemovedCallbacks(Grt::FVulkanContext::ECallbackType::kCreateSwapchain,
                                                 "CreateFramebuffers", [this]()
                                                 {
                                                     _WindowSize = _VulkanContext->GetSwapchainCreateInfo().imageExtent;
                                                     CreateFramebuffers();
                                                     UpdatePresentSemaphores();
                                                 });
    _VulkanContext->RegisterAutoRemovedCallbacks(Grt::FVulkanContext::ECallbackType::kDestroySwapchain,
                                                 "DestroyFramebuffers", [this]() { DestroyFramebuffers(); });

    // Create pipeline layout
}
void FBlackHoleRenderer::LoadAssets()
{
    AssetManager = Art::FAssetManager::GetInstance();

    Art::FShader::FResourceInfo QuadResourceInfo{{{0, sizeof(FQuadOnlyVertex), false}},
                                                 {{0, 0, offsetof(FQuadOnlyVertex, Position)}},
                                                 {{0, 0, false}, {0, 1, false}}};

    Art::FShader::FResourceInfo BlendResourceInfo{
        {{0, sizeof(FQuadOnlyVertex), false}}, {{0, 0, offsetof(FQuadOnlyVertex, Position)}}, {}};
    BlendResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eFragment,
        {"ExposureEV", "SensorBloom", "ArtisticBloom", "LocalContrast", "SensorEnabled", "HdrMode", "Glow", "MeteringMode", "ExposureCompensation",
            "AdaptBright", "AdaptDark", "MeterCenterX", "MeterCenterY", "MeterRadius", "DeltaSeconds", "SensorMode", "MaxShadowBoost", "LocalRange", "LocalAdaptSeconds", "PupilTransmission", "ScatterDisplayLimit", "DirectTransmission", "HdrBeforeLens", "Spacelike"}}};
    std::vector<std::string> PrepassShaderFiles({"ScreenQuad.vert.spv", PrepassShaderFile});
    std::vector<std::string> CompositeShaderFiles({"ScreenQuad.vert.spv", CompositeShaderFile});
    std::vector<std::string> BlendShaderFiles({"ScreenQuad.vert.spv", "ColorBlend.frag.spv"});

    VmaAllocationCreateInfo TextureAllocationCreateInfo{.flags = VMA_ALLOCATION_CREATE_DEDICATED_MEMORY_BIT,
                                                        .usage = VMA_MEMORY_USAGE_GPU_ONLY};
    AssetManager->AddAsset<Art::FShader>("BlackHolePrepass", PrepassShaderFiles, QuadResourceInfo);
    AssetManager->AddAsset<Art::FShader>("BlackHoleComposite", CompositeShaderFiles, QuadResourceInfo);
#ifdef NPGS_SINGLE_FILE_DEMO
    AssetManager->AddAsset<Art::FShader>("SeparatedPrepass",
        std::vector<std::string>{"ScreenQuad.vert.spv", "BlackHole_separated_prepass.frag.spv"}, QuadResourceInfo);
    AssetManager->AddAsset<Art::FShader>("SeparatedComposite",
        std::vector<std::string>{"ScreenQuad.vert.spv", "BlackHole_separated_composite.frag.spv"}, QuadResourceInfo);
#endif
    Art::FShader::FResourceInfo WorldResourceInfo{{{0, sizeof(FQuadOnlyVertex), false}},
        {{0, 0, offsetof(FQuadOnlyVertex, Position)}}, {{0, 2, false}, {0, 3, false}}};
    // 材质复用原单洞的 GameArgs、BlackHoleArgs；平直背景不绑定这些资源。
    Art::FShader::FResourceInfo WorldSingleResourceInfo{{{0, sizeof(FQuadOnlyVertex), false}},
        {{0, 0, offsetof(FQuadOnlyVertex, Position)}}, {{0, 0, false}, {0, 1, false}, {0, 2, false}, {0, 3, false}}};
    WorldSingleResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eFragment,
        {"TileOrigin", "TileWidth", "Sampling", "CoarseOrigin", "CoarseWidth", "Domain"}}};
    for (const char* Name : WorldTransportNames)
    {
        auto ResourceInfo = WorldSingleResourceInfo;
        std::string_view View(Name);
        int LocalKind = View == "WorldScene_stationary" ? 0
            : View.starts_with("WorldScene_segment") ? 1 : View == "WorldScene_binary" ? 2 : View.starts_with("WorldScene_separated") ? 3 : -1;
        bool StagedQueued = View.starts_with("WorldScene_single_");
        bool Points = View == "WorldSkyPoints";
        bool Gate = std::string_view(Name) == "WorldGate";
        bool Opaque = std::string_view(Name) == "WorldOpaqueDepth";
        if (Points || Gate || Opaque)
        {
            ResourceInfo = Art::FShader::FResourceInfo{{}, {}, {{0, 2, false}}};
            ResourceInfo.PushConstantInfos = WorldSingleResourceInfo.PushConstantInfos;
        }
        bool packedBinaryCamera = View == "WorldScene_binary_precompute";
        if (LocalKind >= 0 || StagedQueued || packedBinaryCamera)
        {
            ResourceInfo.VertexBufferInfos.clear();
            ResourceInfo.VertexAttributeInfos.clear();
        }
        if (Gate) ResourceInfo.PushConstantInfos = {
            {vk::ShaderStageFlagBits::eVertex, {"TileOrigin", "TileWidth", "Sampling", "CoarseOrigin", "CoarseWidth", "Domain", "Sphere", "Velocity"}}};
        if (Opaque) ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eVertex,
            {"TileOrigin", "TileWidth", "Sampling", "CoarseOrigin", "CoarseWidth", "Domain"}}};
        AssetManager->AddAsset<Art::FShader>(Name,
            std::vector<std::string>{packedBinaryCamera ? "WorldBinaryQueue.vert.spv" : StagedQueued ? "WorldStaged.vert.spv" : LocalKind >= 0 ? "WorldLocal" + std::to_string(LocalKind) + ".vert.spv"
                : Gate ? "WorldGate.vert.spv" : Opaque ? "WorldOpaqueDepth.vert.spv" : Points ? "WorldSkyPoints.vert.spv" : "ScreenQuad.vert.spv",
                std::string(Name) + ".frag.spv"}, ResourceInfo);
    }
    AssetManager->AddAsset<Art::FShader>("WorldFlat",
        std::vector<std::string>{"ScreenQuad.vert.spv", "WorldScene_flat.frag.spv"}, WorldResourceInfo);
    Art::FShader::FResourceInfo SurfaceResourceInfo{{}, {}, {{0, 2, false}, {0, 3, false}}};
    AssetManager->AddAsset<Art::FShader>("WorldSurface",
        std::vector<std::string>{"WorldSurface.vert.spv", "WorldSurface.frag.spv"}, SurfaceResourceInfo);
    Art::FShader::FResourceInfo FarResourceInfo{{}, {}, {{0, 1, false}, {0, 2, false}, {0, 3, false}}};
    FarResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"StarMask"}}};
    AssetManager->AddAsset<Art::FShader>("WorldFarCache",
        std::vector<std::string>{"WorldFarCache.comp.spv"}, FarResourceInfo);
    Art::FShader::FResourceInfo CatalogResourceInfo{{}, {}, {{0, 2, false}}};
    for (const auto* Name : CatalogComputeNames)
    {
        auto ResourceInfo = CatalogResourceInfo;
        if (std::string_view(Name) == "PlanetTransmittance")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos.clear();
        }
        if (std::string_view(Name) == "PlanetLighting" || std::string_view(Name) == "PlanetPhoton" || std::string_view(Name).starts_with("PlanetIncident"))
        {
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"PlanetIndex", "Phase", "SourceCount", "Incremental"}}};
            if (std::string_view(Name) != "PlanetPhoton") ResourceInfo.UniformBufferInfos.clear();
        }
        if (std::string_view(Name) == "PlanetReflectionProject")
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"CatalogIndex", "SourceCount"}}};
        if (std::string_view(Name) == "PlanetSkyView" || std::string_view(Name) == "PlanetResponseSky" || std::string_view(Name).starts_with("PlanetOcean"))
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"PlanetIndex", "ResponseSlot", "UpdateMode"}}};
        if (std::string_view(Name) == "PlanetResponse" || std::string_view(Name) == "PlanetPathGeometry")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"PlanetIndex", "ResponseSlot"}}};
        }
        if (std::string_view(Name) == "PlanetWeather" || std::string_view(Name) == "PlanetGasSources" || std::string_view(Name) == "PlanetGasResponse" || std::string_view(Name) == "PlanetCloudFlux" || std::string_view(Name) == "PlanetRayMeasure" || std::string_view(Name) == "PlanetResidualProject" || std::string_view(Name) == "PlanetGroundBounds" || std::string_view(Name) == "PlanetSkySlope")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"PlanetIndex"}}};
        }
        if (std::string_view(Name) == "PlanetCloudShadowPrepare" || std::string_view(Name) == "PlanetCloudShadow")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute,
                {std::string_view(Name) == "PlanetCloudShadowPrepare" ? "Count" : "Map"}}};
        }
        if (std::string_view(Name) == "WorldSkyCache")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"FirstNode", "NodeCount"}}};
        }
        if (std::string_view(Name) == "PlanetCloudShape")
        {
            ResourceInfo.UniformBufferInfos.clear();
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute, {"Mode"}}};
        }
        if (std::string_view(Name) == "WorldSkyProject")
            ResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eCompute,
                {"TileOrigin", "TileWidth", "Sampling", "CoarseOrigin", "CoarseWidth", "Domain"}}};
        std::string Module = std::string_view(Name) == "WorldSkyProject" && BatchedWorldSky
            ? (SkyPatchWidth == 8 ? "WorldSkyBatched8.comp.spv" : "WorldSkyBatched.comp.spv")
            : std::string(Name) + ".comp.spv";
        AssetManager->AddAsset<Art::FShader>(Name, std::vector<std::string>{Module}, ResourceInfo);
    }
    auto CatalogRasterResourceInfo = CatalogResourceInfo;
    CatalogRasterResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eVertex, {"LayerSphere", "LayerBounds", "LayerSource"}}, {vk::ShaderStageFlagBits::eFragment,
        {"LayerSphere", "LayerBounds", "LayerSource"}}};
    AssetManager->AddAsset<Art::FShader>("WorldCatalog",
        std::vector<std::string>{"WorldCatalog.vert.spv", "WorldCatalog.frag.spv"}, CatalogRasterResourceInfo);
    AssetManager->AddAsset<Art::FShader>("WorldCatalogFull",
        std::vector<std::string>{"WorldCatalog.vert.spv", "WorldCatalogFull.frag.spv"}, CatalogRasterResourceInfo);
    AssetManager->AddAsset<Art::FShader>("WorldPlanetCloudLightGrid",
        std::vector<std::string>{"PlanetCloudLightGrid.vert.spv","PlanetCloudLightGrid.frag.spv"},CatalogRasterResourceInfo);
    for (const char* Name : {"WorldCatalogPoints", "WorldPlanetLayer", "WorldPlanetFullLayer", "WorldPlanetMatteFullLayer",
        "WorldPlanetMediumPrepare", "WorldPlanetColumnPrepare", "WorldPlanetReconstructedLayer", "WorldPlanetMatteReconstructedLayer",
        "WorldPlanetMediumFallback", "WorldPlanetMatteMediumFallback",
        "WorldPlanetGroundPrepare", "WorldPlanetMatteGroundPrepare",
        "WorldCatalogSurface", "WorldCatalogReflection", "WorldCatalogReflectionPrepare"})
        AssetManager->AddAsset<Art::FShader>(Name,
            std::vector<std::string>{"WorldCatalog.vert.spv",std::string(Name)+".frag.spv"},CatalogRasterResourceInfo);
    auto StarResourceInfo = CatalogResourceInfo;
    StarResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eVertex,
        {"TileOrigin", "TileWidth", "Sampling", "CoarseOrigin", "CoarseWidth", "Domain"}}};
    for (const char* Name : {"WorldStar", "WorldStarDepth", "WorldStarGateDepth"})
        AssetManager->AddAsset<Art::FShader>(Name, std::vector<std::string>{"WorldStar.vert.spv",
            std::string_view(Name) == "WorldStarGateDepth" ? "WorldOpaqueDepth.frag.spv" : std::string(Name) + ".frag.spv"}, StarResourceInfo);
    AssetManager->AddAsset<Art::FShader>("WorldStarFull",
        std::vector<std::string>{"WorldStar.vert.spv", "WorldStarFull.frag.spv"}, StarResourceInfo);
    AssetManager->AddAsset<Art::FShader>("Blend", BlendShaderFiles, BlendResourceInfo);
    Art::FShader::FResourceInfo GuideResourceInfo{{}, {}, {{0, 0, false}, {0, 1, false}}};
    GuideResourceInfo.PushConstantInfos = {{vk::ShaderStageFlagBits::eVertex, {"InverseFrame", "View"}}};
    AssetManager->AddAsset<Art::FShader>("WorldGuides",
        std::vector<std::string>{"WorldGuides.vert.spv", "WorldGuides.frag.spv"}, GuideResourceInfo);
    // 天空 JPEG/PNG 是 sRGB 图片；硬件在线性空间过滤并生成 mip。
    AssetManager->AddAsset<Art::FTextureCube>("Background0", TextureAllocationCreateInfo, "Universe0Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTextureCube>("Antiground0", TextureAllocationCreateInfo, "Antiverse0Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTextureCube>("Background1", TextureAllocationCreateInfo, "Universe1Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTextureCube>("Antiground1", TextureAllocationCreateInfo, "Antiverse1Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTextureCube>("Background2", TextureAllocationCreateInfo, "Universe2Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTextureCube>("Antiground2", TextureAllocationCreateInfo, "Antiverse2Skybox",
                                              vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                              vk::ImageCreateFlagBits::eMutableFormat, true, false);
    AssetManager->AddAsset<Art::FTexture2D>("RKKV", TextureAllocationCreateInfo, "ButtonMap/rkkv0.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);
    AssetManager->AddAsset<Art::FTexture2D>("stage0", TextureAllocationCreateInfo, "stage0.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);
    AssetManager->AddAsset<Art::FTexture2D>("stage1", TextureAllocationCreateInfo, "stage1.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);
    AssetManager->AddAsset<Art::FTexture2D>("stage2", TextureAllocationCreateInfo, "stage2.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);
    AssetManager->AddAsset<Art::FTexture2D>("stage3", TextureAllocationCreateInfo, "stage3.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);
    AssetManager->AddAsset<Art::FTexture2D>("stage4", TextureAllocationCreateInfo, "stage4.png",
                                            vk::Format::eR8G8B8A8Unorm, vk::Format::eR8G8B8A8Unorm,
                                            vk::ImageCreateFlags(), false, false);

    std::string diskPath = "Assets/Textures/Disk";
    if (std::filesystem::exists(diskPath))
    {
        for (const auto& entry : std::filesystem::directory_iterator(diskPath))
        {
            if (entry.path().extension() == ".png" || entry.path().extension() == ".jpg")
            {
                std::string filename = entry.path().filename().string();
                std::string texName = "DiskTex_" + filename;
                AssetManager->AddAsset<Art::FTexture2D>(texName, TextureAllocationCreateInfo, "Disk/" + filename,
                                                        vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                                        vk::ImageCreateFlags(), false, false);
                _DiskTextures.push_back(texName);
            }
        }
    }

    AssetManager->AddAsset<Art::FTexture2D>("NPGSTexture", TextureAllocationCreateInfo, "nw.png",
                                            vk::Format::eR8G8B8A8Srgb, vk::Format::eR8G8B8A8Srgb,
                                            vk::ImageCreateFlags(), false, false);

    PrepassShader = AssetManager->GetAsset<Art::FShader>("BlackHolePrepass");
    CompositeShader = AssetManager->GetAsset<Art::FShader>("BlackHoleComposite");
    for (std::size_t Pass = 0; Pass < WorldTransportShaders.size(); ++Pass)
        WorldTransportShaders[Pass] = AssetManager->GetAsset<Art::FShader>(WorldTransportNames[Pass]);
    WorldFlatShader = AssetManager->GetAsset<Art::FShader>("WorldFlat");
    WorldFarShader = AssetManager->GetAsset<Art::FShader>("WorldFarCache");
    WorldSurfaceShader = AssetManager->GetAsset<Art::FShader>("WorldSurface");
    for (unsigned I = 0; I < CatalogComputeNames.size(); ++I)
        CatalogComputeShaders[I] = AssetManager->GetAsset<Art::FShader>(CatalogComputeNames[I]);
    CatalogRasterShader = AssetManager->GetAsset<Art::FShader>("WorldCatalog");
    StarRasterShader = AssetManager->GetAsset<Art::FShader>("WorldStar");
    StarDepthShader = AssetManager->GetAsset<Art::FShader>("WorldStarDepth");
    StarGateDepthShader = AssetManager->GetAsset<Art::FShader>("WorldStarGateDepth");
    BlendShader = AssetManager->GetAsset<Art::FShader>("Blend");
    GuideShader = AssetManager->GetAsset<Art::FShader>("WorldGuides");
    Background0 = AssetManager->GetAsset<Art::FTextureCube>("Background0");
    Antiground0 = AssetManager->GetAsset<Art::FTextureCube>("Antiground0");
    Background1 = AssetManager->GetAsset<Art::FTextureCube>("Background1");
    Antiground1 = AssetManager->GetAsset<Art::FTextureCube>("Antiground1");
    Background2 = AssetManager->GetAsset<Art::FTextureCube>("Background2");
    Antiground2 = AssetManager->GetAsset<Art::FTextureCube>("Antiground2");
    RKKV = AssetManager->GetAsset<Art::FTexture2D>("RKKV");
    stage0 = AssetManager->GetAsset<Art::FTexture2D>("stage0");
    stage1 = AssetManager->GetAsset<Art::FTexture2D>("stage1");
    stage2 = AssetManager->GetAsset<Art::FTexture2D>("stage2");
    stage3 = AssetManager->GetAsset<Art::FTexture2D>("stage3");
    stage4 = AssetManager->GetAsset<Art::FTexture2D>("stage4");
    NPGSTexture = AssetManager->GetAsset<Art::FTexture2D>("NPGSTexture");
    Grt::FShaderResourceManager::FUniformBufferCreateInfo GameArgsCreateInfo{.Name = "GameArgs",
                                                                             .Fields =
                                                                                 {
#define GAME_ARG(Type, Name) #Name,
#include "GameArgsFields.inc"
#undef GAME_ARG
                                                                                 },
                                                                             .Set = 0,
                                                                             .Binding = 0,
                                                                             .Usage =
                                                                                 vk::DescriptorType::eUniformBuffer};
    Grt::FShaderResourceManager::FUniformBufferCreateInfo PrepassGameArgsCreateInfo = GameArgsCreateInfo;
    PrepassGameArgsCreateInfo.Name = "GameArgsPrepass";

    Grt::FShaderResourceManager::FUniformBufferCreateInfo BlackHoleArgsCreateInfo{
        .Name = "BlackHoleArgs",
        .Fields =
            {
#define BLACK_HOLE_ARG(Type, Name) #Name,
#include "BlackHoleArgsFields.inc"
#undef BLACK_HOLE_ARG
            },
        .Set = 0,
        .Binding = 1,
        .Usage = vk::DescriptorType::eUniformBuffer};

    ShaderResourceManager = Grt::FShaderResourceManager::GetInstance();
    ShaderResourceManager->CreateBuffers<FGameArgs>(GameArgsCreateInfo);
    ShaderResourceManager->CreateBuffers<FGameArgs>(PrepassGameArgsCreateInfo);
    ShaderResourceManager->CreateBuffers<FBlackHoleArgs>(BlackHoleArgsCreateInfo);
#ifdef NPGS_SINGLE_FILE_DEMO
    auto ViewerInfo = BlackHoleArgsCreateInfo;
    ViewerInfo.Name = "ViewerArgs";
    ViewerInfo.Fields = {
#define BLACK_HOLE_ARG(Type, Name) #Name,
#define NPGS_COMPACT_CAMERA_ARGS
#include "BlackHoleArgsFields.inc"
#undef NPGS_COMPACT_CAMERA_ARGS
#undef BLACK_HOLE_ARG
    };
    ShaderResourceManager->CreateBuffers<FViewerArgs>(ViewerInfo);
#endif
    Grt::FShaderResourceManager::FUniformBufferCreateInfo WorldArgsCreateInfo{
        "WorldSceneArgs", {"CameraFrame", "CameraEvent", "FrameTime", "CatalogTimeScale", "Quality",
        "FovRadians", "Resolution", "CausalSign", "CameraDomain", "MaxSteps",
        "Debug", "FadeRadiusRs", "CameraEnergyScale", "LensedStarArcs", "BinaryOrbitFilter",
        "VolumeJitterTime", "BackgroundBrightness", "CameraRayBasis", "CameraRayRotation", "CameraRayBoost",
        "MaterialSecondsHigh", "MaterialSecondsLow", "LensedStarArcThreshold", "PlanetVolumetricClouds", "CatalogSources", "Domains",
        "CameraTopology", "CameraSinglePosition", "BackgroundShiftMax", "CameraKerr", "CameraPenrose"},
        0, 2, vk::DescriptorType::eUniformBuffer};
    ShaderResourceManager->CreateBuffers<World::FWorldSceneGpu>(WorldArgsCreateInfo);
}
std::array<bool, 4> FBlackHoleRenderer::WorldLocalKinds() const
{
    std::array<bool, 4> Kinds{};
    for (const auto& Object : _FrameWorldScene.Domains)
    {
        if (!Object.Active) continue;
        unsigned Kind = Object.Motion == World::EDomainMotion::Binary ? 2 : Object.Method == 1 ? 3 : 0;
        Kinds[Kind] = true;
    }
    if (_CatalogFrame.Sky && _CatalogFrame.Materials)
    {
        Kinds[0] = Kinds[0] || _CatalogFrame.Materials->MethodCounts[0] != 0;
        Kinds[3] = Kinds[3] || _CatalogFrame.Materials->MethodCounts[1] != 0;
    }
    if (_CatalogFrame.Motions)
        for (const auto& Star : _FrameCatalogStars)
        {
            if (!Star.Motion || (*_CatalogFrame.Motions)[Star.Motion].Kind != std::uint32_t(World::ECatalogOrbitKind::Joint)) continue;
            Kinds[2] = true;
            auto Slot = std::bit_cast<std::uint32_t>((*_CatalogFrame.Motions)[Star.Motion].Padding.x);
            if (_CatalogFrame.JointMotions && Slot < _CatalogFrame.JointMotions->size())
                for (int I = 0; I < 3; ++I)
                    Kinds[(*_CatalogFrame.JointMotions)[Slot].Methods[I] == 1 ? 3 : 0] = true;
        }
    return Kinds;
}

vk::Pipeline FBlackHoleRenderer::GetWorldTransportPipeline(unsigned Pass)
{
    auto& Pipeline=WorldTransportPipelines[Pass];
    if(!Pipeline) Pipeline=PipelineManager->GetPipeline(std::string(WorldTransportNames[Pass])+"Pipeline");
    return Pipeline;
}

void FBlackHoleRenderer::CreateWorldTransportPipelines(bool Full)
{
    // Depth restore also serves ordinary foreground draws. The other
    // programs are created when a propagation region first needs them.
    std::vector<vk::DynamicState> dynamicStates{vk::DynamicState::eViewport,vk::DynamicState::eScissor};
    vk::PipelineColorBlendAttachmentState ColorBlendAttachmentState;
    ColorBlendAttachmentState.setColorWriteMask(vk::ColorComponentFlagBits::eR
        | vk::ColorComponentFlagBits::eG | vk::ColorComponentFlagBits::eB | vk::ColorComponentFlagBits::eA);
    std::array<vk::Format,1> Formats{vk::Format::eR32G32B32A32Sfloat};
    vk::PipelineRenderingCreateInfo ProxyRenderingInfo;
    ProxyRenderingInfo.setColorAttachmentFormats(Formats)
        .setDepthAttachmentFormat(vk::Format::eD32SfloatS8Uint)
        .setStencilAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    Grt::FGraphicsPipelineCreateInfoPack CompositeCreateInfoPack;
    CompositeCreateInfoPack.InputAssemblyStateCreateInfo.setTopology(vk::PrimitiveTopology::eTriangleList);
    CompositeCreateInfoPack.ColorBlendAttachmentStates.emplace_back(ColorBlendAttachmentState);
    CompositeCreateInfoPack.DynamicStates=dynamicStates;
    auto TransportCreateInfo = CompositeCreateInfoPack;
    bool PlanetMaterials = _CatalogFrame.Planets && !_CatalogFrame.Planets->Entries.empty();
    const auto Kinds = WorldLocalKinds();
    for (std::size_t Pass = 0; Pass < WorldTransportNames.size(); ++Pass)
    {
        if ((!Full && Pass != GateRestorePass) || WorldTransportLayouts[Pass]) continue;
        if (!PlanetMaterials && (Pass == FinishPass || Pass == SegmentPass)) continue;
        if (PlanetMaterials && (Pass == FinishNonplanetPass || Pass == SegmentNonplanetPass)) continue;
        if ((Pass == StationaryPass || (Pass >= SingleEntryPass && Pass <= SingleExitPass)) && !Kinds[0]) continue;
        if ((Pass == BinaryPass || Pass == BinaryCameraPass) && !Kinds[2]) continue;
        if (Pass >= SeparatedPass && Pass <= SeparatedImagePass && !Kinds[3]) continue;
        if (Pass >= SkyPass && Pass <= SkyPointsPass && !_CatalogFrame.Sky) continue;
        // Finish is optimized and fully inlined offline; avoid the driver's pathological second optimization.
        TransportCreateInfo.GraphicsPipelineCreateInfo.setFlags(Pass == FinishPass
            ? vk::PipelineCreateFlagBits::eDisableOptimization : vk::PipelineCreateFlags{});
        TransportCreateInfo.GraphicsPipelineCreateInfo.setPNext(&ProxyRenderingInfo);
        TransportCreateInfo.DepthStencilStateCreateInfo.setDepthTestEnable(Pass == InitPass)
            .setDepthWriteEnable(Pass == InitPass).setDepthCompareOp(vk::CompareOp::eAlways);
        TransportCreateInfo.DynamicStates = dynamicStates;
        TransportCreateInfo.DepthStencilStateCreateInfo.setStencilTestEnable(false);
        if (Pass < GatePass || Pass >= SingleEntryPass)
        {
            vk::StencilOpState Mask(vk::StencilOp::eKeep, vk::StencilOp::eKeep, vk::StencilOp::eKeep,
                vk::CompareOp::eEqual, 255, 0, 1);
            TransportCreateInfo.DepthStencilStateCreateInfo.setDepthTestEnable(false).setDepthWriteEnable(false)
                .setStencilTestEnable(true).setFront(Mask).setBack(Mask);
        }
        if (Pass == PrecomputePass || Pass == BinaryCameraPass || Pass == SingleMaterialCameraPass || (Pass >= SingleEntryPass && Pass <= SingleExitPass)) TransportCreateInfo.DepthStencilStateCreateInfo.setStencilTestEnable(false);
        if (Pass >= GatePass && Pass <= GateRestorePass)
        {
            TransportCreateInfo.DepthStencilStateCreateInfo.setDepthTestEnable(Pass != GateResetPass)
                .setDepthWriteEnable(Pass != GateResetPass).setDepthCompareOp(Pass == GateRestorePass ? vk::CompareOp::eAlways : vk::CompareOp::eLessOrEqual);
            if (Pass == GatePass)
            {
                vk::StencilOpState Mark(vk::StencilOp::eKeep, vk::StencilOp::eReplace, vk::StencilOp::eKeep,
                    vk::CompareOp::eAlways, 255, 255, 1);
                TransportCreateInfo.DepthStencilStateCreateInfo.setStencilTestEnable(true).setFront(Mark).setBack(Mark);
            }
        }
        TransportCreateInfo.RasterizationStateCreateInfo.setCullMode(Pass == GatePass ? vk::CullModeFlagBits::eBack : vk::CullModeFlagBits::eNone)
            .setFrontFace(vk::FrontFace::eClockwise);
        TransportCreateInfo.ColorBlendAttachmentStates[0].setBlendEnable(false);
        TransportCreateInfo.ColorBlendAttachmentStates[0].setColorWriteMask(
            Pass == FinishPass || Pass == FinishNonplanetPass || Pass == CameraSkyPass
                || (Pass >= SkyPass && Pass < GatePass)
                ? ColorBlendAttachmentState.colorWriteMask : vk::ColorComponentFlags{});
        if (Pass == SkyPointsPass)
            TransportCreateInfo.ColorBlendAttachmentStates[0].setBlendEnable(true)
                .setSrcColorBlendFactor(vk::BlendFactor::eOne).setDstColorBlendFactor(vk::BlendFactor::eOne)
                .setColorBlendOp(vk::BlendOp::eAdd).setSrcAlphaBlendFactor(vk::BlendFactor::eZero)
                .setDstAlphaBlendFactor(vk::BlendFactor::eOne).setAlphaBlendOp(vk::BlendOp::eAdd);
        std::string Name = std::string(WorldTransportNames[Pass]) + "Pipeline";
        PipelineManager->CreateGraphicsPipeline(Name,WorldTransportNames[Pass],TransportCreateInfo,false,true);
        WorldTransportLayouts[Pass] = PipelineManager->GetPipelineLayout(Name);
        if(Pass==InitPass)
        {
            // These samples were generated before the screen-space transport stencil.
            TransportCreateInfo.DepthStencilStateCreateInfo.setStencilTestEnable(false);
            PipelineManager->CreateGraphicsPipeline("WorldVacuumCellPipeline",WorldTransportNames[Pass],
                TransportCreateInfo,false,true);
        }
        if (Pass >= SingleEntryPass && Pass <= SingleExitPass)
        {
            TransportCreateInfo.DepthStencilStateCreateInfo.setStencilTestEnable(true);
            PipelineManager->CreateGraphicsPipeline(std::string(WorldTransportNames[Pass]) + "StagedGatePipeline",
                WorldTransportNames[Pass], TransportCreateInfo, false, true);
        }

    }
}

void FBlackHoleRenderer::CreatePipelines()
{
    vk::Extent2D HalfWindowSize{std::max(1u, _WindowSize.width / 2), std::max(1u, _WindowSize.height / 2)};
    std::vector<vk::DynamicState> dynamicStates = {vk::DynamicState::eViewport, vk::DynamicState::eScissor};

    PipelineManager = Grt::FPipelineManager::GetInstance();
    vk::PipelineColorBlendAttachmentState ColorBlendAttachmentState =
        vk::PipelineColorBlendAttachmentState().setColorWriteMask(
            vk::ColorComponentFlagBits::eR | vk::ColorComponentFlagBits::eG | vk::ColorComponentFlagBits::eB |
            vk::ColorComponentFlagBits::eA);

    // 1. Prepass Pipeline (2 Outputs)
    std::array<vk::Format, 2> PrepassFormats{
        vk::Format::eR32G32B32A32Sfloat, // Distortion
        vk::Format::eR32G32B32A32Sfloat  // Volumetric
    };
    vk::PipelineRenderingCreateInfo PrepassRenderingCreateInfo =
        vk::PipelineRenderingCreateInfo().setColorAttachmentCount(2).setColorAttachmentFormats(PrepassFormats);

    Grt::FGraphicsPipelineCreateInfoPack PrepassCreateInfoPack;
    PrepassCreateInfoPack.GraphicsPipelineCreateInfo.setPNext(&PrepassRenderingCreateInfo);
    PrepassCreateInfoPack.InputAssemblyStateCreateInfo.setTopology(vk::PrimitiveTopology::eTriangleList);
    PrepassCreateInfoPack.ColorBlendAttachmentStates = {
        ColorBlendAttachmentState, ColorBlendAttachmentState}; // 两个附件都需要 Blend State (虽然通常 Disable Blend)
    PrepassCreateInfoPack.Viewports.emplace_back(0.0f, static_cast<float>(HalfWindowSize.height),
                                                 static_cast<float>(HalfWindowSize.width),
                                                 -static_cast<float>(HalfWindowSize.height), 0.0f, 1.0f);
    PrepassCreateInfoPack.Scissors.emplace_back(vk::Offset2D(), HalfWindowSize);
    PrepassCreateInfoPack.DynamicStates = dynamicStates;
    // [可选] 建议将原本的 Viewports 和 Scissors 清空，因为它们会被动态设置覆盖
    PrepassCreateInfoPack.Viewports.clear();
    PrepassCreateInfoPack.Scissors.clear();
    // 固定离屏格式和动态 viewport/scissor 不依赖 swapchain；创建参数只在本函数内有效。
    PipelineManager->CreateGraphicsPipeline("BlackHolePrepassPipeline", "BlackHolePrepass", PrepassCreateInfoPack, false);
#ifdef NPGS_SINGLE_FILE_DEMO
    PipelineManager->CreateGraphicsPipeline("SeparatedPrepassPipeline", "SeparatedPrepass", PrepassCreateInfoPack, false);
#endif

    // 2. Composite Pipeline (1 Output)
    std::array<vk::Format, 1> CompositeFormat{vk::Format::eR32G32B32A32Sfloat};
    vk::PipelineRenderingCreateInfo CompositeRenderingCreateInfo =
        vk::PipelineRenderingCreateInfo().setColorAttachmentCount(1).setColorAttachmentFormats(CompositeFormat);

    Grt::FGraphicsPipelineCreateInfoPack CompositeCreateInfoPack;
    CompositeCreateInfoPack.GraphicsPipelineCreateInfo.setPNext(&CompositeRenderingCreateInfo);
    CompositeCreateInfoPack.InputAssemblyStateCreateInfo.setTopology(vk::PrimitiveTopology::eTriangleList);
    CompositeCreateInfoPack.ColorBlendAttachmentStates.emplace_back(ColorBlendAttachmentState);
    CompositeCreateInfoPack.Viewports.emplace_back(0.0f, static_cast<float>(_WindowSize.height),
                                                   static_cast<float>(_WindowSize.width),
                                                   -static_cast<float>(_WindowSize.height), 0.0f, 1.0f);
    CompositeCreateInfoPack.Scissors.emplace_back(vk::Offset2D(), _WindowSize);
    CompositeCreateInfoPack.DynamicStates = dynamicStates;
    CompositeCreateInfoPack.Viewports.clear();
    CompositeCreateInfoPack.Scissors.clear();
    PipelineManager->CreateGraphicsPipeline("BlackHoleCompositePipeline", "BlackHoleComposite",
                                            CompositeCreateInfoPack, false);
#ifdef NPGS_SINGLE_FILE_DEMO
    PipelineManager->CreateGraphicsPipeline("SeparatedCompositePipeline", "SeparatedComposite",
                                            CompositeCreateInfoPack, false);
#endif
    auto ProxyRenderingInfo = CompositeRenderingCreateInfo;
    ProxyRenderingInfo.setDepthAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    ProxyRenderingInfo.setStencilAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    CreateWorldTransportPipelines(false);
    auto FlatCreateInfo = CompositeCreateInfoPack;
    FlatCreateInfo.GraphicsPipelineCreateInfo.setPNext(&ProxyRenderingInfo);
    PipelineManager->CreateGraphicsPipeline("WorldFlatPipeline", "WorldFlat", FlatCreateInfo, false);
    PipelineManager->CreateComputePipeline("WorldFarCachePipeline", "WorldFarCache");
    vk::PipelineRenderingCreateInfo SurfaceRenderingInfo = CompositeRenderingCreateInfo;
    SurfaceRenderingInfo.setDepthAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    SurfaceRenderingInfo.setStencilAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    Grt::FGraphicsPipelineCreateInfoPack SurfaceCreateInfo = CompositeCreateInfoPack;
    SurfaceCreateInfo.GraphicsPipelineCreateInfo.setPNext(&SurfaceRenderingInfo);
    SurfaceCreateInfo.DepthStencilStateCreateInfo.setDepthTestEnable(true).setDepthWriteEnable(true)
        .setDepthCompareOp(vk::CompareOp::eLessOrEqual);
    SurfaceCreateInfo.ColorBlendAttachmentStates[0].setBlendEnable(true)
        .setSrcColorBlendFactor(vk::BlendFactor::eOne).setDstColorBlendFactor(vk::BlendFactor::eSrc1Color)
        .setColorBlendOp(vk::BlendOp::eAdd).setSrcAlphaBlendFactor(vk::BlendFactor::eOne)
        .setDstAlphaBlendFactor(vk::BlendFactor::eZero).setAlphaBlendOp(vk::BlendOp::eAdd);
    PipelineManager->CreateGraphicsPipeline("WorldSurfacePipeline", "WorldSurface", SurfaceCreateInfo, false, true);
    for (const auto* Name : CatalogComputeNames)
        PipelineManager->CreateComputePipeline(std::string(Name) + "Pipeline", Name, nullptr, true);
    // The existing proxy depth is reset to infinity each frame. Without transport
    // regions no shader writes a finite cutoff, so full planet segments need no integrator.
    auto CreateFullPlanetPipeline = [&](const char* Name, auto* Shader, Grt::FGraphicsPipelineCreateInfoPack Info,
        const char* VariantName=nullptr) {
        auto Sets = Shader->GetDescriptorSetLayouts();
        auto Push = Shader->GetPushConstantRanges();
        vk::PipelineLayoutCreateInfo Layout;
        Layout.setSetLayouts(Sets).setPushConstantRanges(Push);
        Info.GraphicsPipelineCreateInfo.setLayout(_VulkanContext->GetDevice().createPipelineLayout(Layout));
        // The variant uses the original descriptor sets and layout. Its resources are a subset.
        if (!VariantName) VariantName=Shader==CatalogRasterShader ? "WorldCatalogFull" : "WorldStarFull";
        Info.ShaderStages=AssetManager->GetAsset<Art::FShader>(VariantName)->CreateShaderStageCreateInfo();
        PipelineManager->CreateGraphicsPipeline(Name, "", Info, false, true);
    };
    auto CatalogCreateInfo = SurfaceCreateInfo;
    CatalogCreateInfo.ColorBlendAttachmentStates[0].setBlendEnable(true)
        .setSrcColorBlendFactor(vk::BlendFactor::eOne).setDstColorBlendFactor(vk::BlendFactor::eSrc1Color)
        .setColorBlendOp(vk::BlendOp::eAdd).setSrcAlphaBlendFactor(vk::BlendFactor::eOne)
        .setDstAlphaBlendFactor(vk::BlendFactor::eZero).setAlphaBlendOp(vk::BlendOp::eAdd);
    bool GenericMaterials=std::getenv("NPGS_CATALOG_GENERIC_MATERIALS")!=nullptr;
    // CatalogDraw[0] and nonplanet transparent layers have no planet material.
    // Finite planet segments use their dedicated layer; the diagnostic path remains explicit.
    CreateFullPlanetPipeline("WorldCatalogSurfacePipeline", CatalogRasterShader, CatalogCreateInfo,
        GenericMaterials ? "WorldCatalog" : "WorldCatalogSurface");
    CreateFullPlanetPipeline("WorldCatalogFullSurfacePipeline", CatalogRasterShader, CatalogCreateInfo,
        GenericMaterials ? "WorldCatalogFull" : "WorldCatalogSurface");
    CatalogCreateInfo.DepthStencilStateCreateInfo.setDepthWriteEnable(false);
    CatalogCreateInfo.ColorBlendAttachmentStates[0].setDstColorBlendFactor(vk::BlendFactor::eSrc1Color);
    if (std::getenv("NPGS_CATALOG_GENERIC_MATERIALS"))
    {
        PipelineManager->CreateGraphicsPipeline("WorldCatalogPointPipeline", "WorldCatalog", CatalogCreateInfo, false, true);
        CreateFullPlanetPipeline("WorldCatalogFullPointPipeline", CatalogRasterShader, CatalogCreateInfo);
    }
    auto CreateCatalogMaterialPipeline = [&](const char* Name,const char* Variant,bool DepthWrite,bool Prepare=false,bool CachedGas=false) {
        auto Info=CatalogCreateInfo;
        Info.DepthStencilStateCreateInfo.setDepthWriteEnable(DepthWrite);
        if (Prepare)
        {
            Info.DepthStencilStateCreateInfo.setDepthTestEnable(false).setStencilTestEnable(false);
            Info.ColorBlendAttachmentStates[0].setBlendEnable(false).setColorWriteMask(vk::ColorComponentFlags{});
        }
        // Direct material work follows world transport. Bit 7 is transient
        // per-layer reconstruction coverage; preserve transport bits 0..6.
        std::string_view VariantView(Variant);
        if(VariantView.find("GroundPrepare")!=std::string_view::npos)
        {
            // Publish the same true entry depth as final composition. A
            // foreground depth failure marks this pixel as unavailable to fallback.
            vk::StencilOpState Reset(vk::StencilOp::eKeep,vk::StencilOp::eZero,vk::StencilOp::eReplace,
                vk::CompareOp::eAlways,0x80u,0x80u,0x80u);
            Info.DepthStencilStateCreateInfo.setDepthTestEnable(true).setDepthWriteEnable(true)
                .setDepthCompareOp(vk::CompareOp::eLessOrEqual)
                .setStencilTestEnable(true).setFront(Reset).setBack(Reset);
        }
        else if(VariantView.find("ReconstructedLayer")!=std::string_view::npos)
        {
            vk::StencilOpState Mark(vk::StencilOp::eKeep,vk::StencilOp::eReplace,vk::StencilOp::eKeep,
                vk::CompareOp::eAlways,0x80u,0x80u,0x80u);
            Info.DepthStencilStateCreateInfo.setStencilTestEnable(true).setFront(Mark).setBack(Mark);
        }
        else if(VariantView.find("MediumFallback")!=std::string_view::npos)
        {
            vk::StencilOpState Missing(vk::StencilOp::eKeep,vk::StencilOp::eKeep,vk::StencilOp::eKeep,
                vk::CompareOp::eEqual,0x80u,0u,0u);
            // Ground preparation already published this layer's actual depth.
            // Early stencil rejection can now skip the complete medium shader.
            Info.DepthStencilStateCreateInfo.setDepthTestEnable(false).setDepthWriteEnable(false)
                .setStencilTestEnable(true).setFront(Missing).setBack(Missing);
        }
        auto Sets=CatalogRasterShader->GetDescriptorSetLayouts();
        auto Push=CatalogRasterShader->GetPushConstantRanges();
        vk::PipelineLayoutCreateInfo Layout;
        Layout.setSetLayouts(Sets).setPushConstantRanges(Push);
        Info.ShaderStages=AssetManager->GetAsset<Art::FShader>(Variant)->CreateShaderStageCreateInfo();
        std::array<std::uint32_t,6> Values{CachedGas ? 1u : 0u,1u,0u,1u,4u,0u};
        const std::array<vk::SpecializationMapEntry,6> Entries{{
            {2u,0u,4u},{3u,4u,4u},{4u,8u,4u},{5u,12u,4u},{6u,16u,4u},{7u,20u,4u}}};
        const bool GiantVariant=!CachedGas && (VariantView=="WorldPlanetMediumPrepare"
            || VariantView=="WorldPlanetColumnPrepare" || VariantView=="WorldPlanetMatteMediumFallback");
        const unsigned Count=VariantView=="WorldPlanetLayer" || GiantVariant ? 6u : 5u;
        vk::SpecializationInfo Specialization;
        Specialization.setMapEntryCount(Count).setPMapEntries(Entries.data())
            .setDataSize(Count*sizeof(Values[0])).setPData(Values.data());
        for(auto& Stage : Info.ShaderStages)
            if(Stage.stage==vk::ShaderStageFlagBits::eFragment) Stage.setPSpecializationInfo(&Specialization);
        bool HasMedium=VariantView=="WorldPlanetLayer" || VariantView=="WorldPlanetFullLayer"
            || VariantView=="WorldPlanetMatteFullLayer" || VariantView=="WorldPlanetMediumPrepare"
            || VariantView=="WorldPlanetMediumFallback" || VariantView=="WorldPlanetMatteMediumFallback";
        // The manager owns each layout and copies the specialization payload.
        // Only the physically applicable variant is compiled on first use.
        auto RegisterMaterial=[&](const std::string& PipelineName, bool Emission) {
            Values[3]=Emission ? 1u : 0u;
            Info.GraphicsPipelineCreateInfo.setLayout(_VulkanContext->GetDevice().createPipelineLayout(Layout));
            PipelineManager->CreateGraphicsPipeline(PipelineName,"",Info,false,true);
        };
        auto RegisterVariant=[&](const std::string& PipelineName) {
            RegisterMaterial(PipelineName,true);
            if(HasMedium) RegisterMaterial(PipelineName+"NoEmission",false);
        };
        RegisterVariant(Name);
        if(GiantVariant)
        {
            Values[5]=1u;
            RegisterMaterial(std::string(Name)+"GiantNoEmission",false);
            Values[5]=0u;
        }
        if(VariantView=="WorldPlanetLayer")
        {
            Values[5]=1u;
            RegisterMaterial(std::string(Name)+"BareTerrain",false);
            Values[5]=0u;
        }
        if(VariantView.starts_with("WorldPlanet"))
        {
            Values[1]=0u;
            RegisterVariant(std::string(Name)+"CloudsOff");
        }
        if(VariantView=="WorldPlanetMediumPrepare")
        {
            Values[1]=1u;
            Values[2]=1u;
            RegisterVariant(std::string(Name)+"LightingGrid");
            Values[4]=2u;
            RegisterVariant(std::string(Name)+"LightingGridWaterPair");
        }
    };
    CreateCatalogMaterialPipeline("WorldCatalogPointsPipeline","WorldCatalogPoints",false);
    CreateCatalogMaterialPipeline("WorldPlanetLayerPipeline","WorldPlanetLayer",true);
    CreateCatalogMaterialPipeline("WorldPlanetFullLayerPipeline","WorldPlanetFullLayer",true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteFullLayerPipeline","WorldPlanetMatteFullLayer",true);
    CreateCatalogMaterialPipeline("WorldPlanetGroundPreparePipeline","WorldPlanetGroundPrepare",false,true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteGroundPreparePipeline","WorldPlanetMatteGroundPrepare",false,true);
    CreateCatalogMaterialPipeline("WorldPlanetMediumPreparePipeline","WorldPlanetMediumPrepare",false,true);
    CreateCatalogMaterialPipeline("WorldPlanetCloudLightGridPipeline","WorldPlanetCloudLightGrid",false,true);
    CreateCatalogMaterialPipeline("WorldPlanetColumnPreparePipeline","WorldPlanetColumnPrepare",false,true);
    CreateCatalogMaterialPipeline("WorldPlanetMediumFallbackPipeline","WorldPlanetMediumFallback",true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteMediumFallbackPipeline","WorldPlanetMatteMediumFallback",true);
    CreateCatalogMaterialPipeline("WorldPlanetCachedGasFullLayerPipeline","WorldPlanetFullLayer",true,false,true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteCachedGasFullLayerPipeline","WorldPlanetMatteFullLayer",true,false,true);
    CreateCatalogMaterialPipeline("WorldPlanetCachedGasMediumPreparePipeline","WorldPlanetMediumPrepare",false,true,true);
    CreateCatalogMaterialPipeline("WorldPlanetCachedGasMediumFallbackPipeline","WorldPlanetMediumFallback",true,false,true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteCachedGasMediumFallbackPipeline","WorldPlanetMatteMediumFallback",true,false,true);
    CreateCatalogMaterialPipeline("WorldPlanetReconstructedLayerPipeline","WorldPlanetReconstructedLayer",true);
    CreateCatalogMaterialPipeline("WorldPlanetMatteReconstructedLayerPipeline","WorldPlanetMatteReconstructedLayer",true);
    // The same descriptor sets and push constants feed a specialized reflection draw.
    // The manager owns a fresh compatible layout; no buffer or material state is copied.
    auto ReflectionInfo = CatalogCreateInfo;
    vk::PipelineLayoutCreateInfo ReflectionLayout;
    auto ReflectionSets = CatalogRasterShader->GetDescriptorSetLayouts();
    auto ReflectionPush = CatalogRasterShader->GetPushConstantRanges();
    ReflectionLayout.setSetLayouts(ReflectionSets).setPushConstantRanges(ReflectionPush);
    ReflectionInfo.GraphicsPipelineCreateInfo.setLayout(_VulkanContext->GetDevice().createPipelineLayout(ReflectionLayout));
    ReflectionInfo.ShaderStages=AssetManager->GetAsset<Art::FShader>("WorldCatalogReflection")
        ->CreateShaderStageCreateInfo();
    PipelineManager->CreateGraphicsPipeline("WorldCatalogReflectionPipeline", "", ReflectionInfo, false);
    auto PrepareInfo = ReflectionInfo;
    PrepareInfo.GraphicsPipelineCreateInfo.setLayout(_VulkanContext->GetDevice().createPipelineLayout(ReflectionLayout));
    PrepareInfo.DepthStencilStateCreateInfo.setDepthTestEnable(false).setDepthWriteEnable(false).setStencilTestEnable(false);
    PrepareInfo.ColorBlendAttachmentStates[0].setColorWriteMask(vk::ColorComponentFlags{});
    PrepareInfo.ShaderStages=AssetManager->GetAsset<Art::FShader>("WorldCatalogReflectionPrepare")
        ->CreateShaderStageCreateInfo();
    PipelineManager->CreateGraphicsPipeline("WorldCatalogReflectionPreparePipeline", "", PrepareInfo, false);


    auto StarInfo = SurfaceCreateInfo;
    // 与世界球面网格的外向绕序一致；深度须来自近侧表面。
    StarInfo.RasterizationStateCreateInfo.setCullMode(vk::CullModeFlagBits::eBack).setFrontFace(vk::FrontFace::eCounterClockwise);
    StarInfo.DepthStencilStateCreateInfo.setDepthWriteEnable(false).setDepthCompareOp(vk::CompareOp::eEqual);
    PipelineManager->CreateGraphicsPipeline("WorldStarPipeline", "WorldStar", StarInfo, false, true);
    CreateFullPlanetPipeline("WorldStarFullPipeline", StarRasterShader, StarInfo);
    StarInfo.DepthStencilStateCreateInfo.setDepthWriteEnable(true).setDepthCompareOp(vk::CompareOp::eLessOrEqual);
    StarInfo.ColorBlendAttachmentStates[0].setBlendEnable(false).setColorWriteMask(vk::ColorComponentFlags{});
    PipelineManager->CreateGraphicsPipeline("WorldStarDepthPipeline", "WorldStarDepth", StarInfo, false, true);
    PipelineManager->CreateGraphicsPipeline("WorldStarGateDepthPipeline", "WorldStarGateDepth", StarInfo, false, true);

    // 3. Other Pipelines
    std::array<vk::Format, 1> SceneColorFormat{vk::Format::eR8G8B8A8Unorm};
    vk::PipelineRenderingCreateInfo BlendRenderingCreateInfo =
        vk::PipelineRenderingCreateInfo().setColorAttachmentCount(1).setColorAttachmentFormats(SceneColorFormat);
    Grt::FGraphicsPipelineCreateInfoPack BlendCreateInfoPack = CompositeCreateInfoPack; // 复用配置
    // 3. 修改 BlendPipeline 配置
    BlendCreateInfoPack.DynamicStates = dynamicStates;
    BlendCreateInfoPack.Viewports.clear();
    BlendCreateInfoPack.Scissors.clear();
    BlendCreateInfoPack.GraphicsPipelineCreateInfo.setPNext(&BlendRenderingCreateInfo);

    PipelineManager->CreateGraphicsPipeline("BlendPipeline", "Blend", BlendCreateInfoPack, false);
    auto GuideInfo = BlendCreateInfoPack;
    auto GuideRendering = BlendRenderingCreateInfo;
    GuideRendering.setDepthAttachmentFormat(vk::Format::eD32SfloatS8Uint)
        .setStencilAttachmentFormat(vk::Format::eD32SfloatS8Uint);
    GuideInfo.GraphicsPipelineCreateInfo.setPNext(&GuideRendering);
    GuideInfo.RasterizationStateCreateInfo.setCullMode(vk::CullModeFlagBits::eNone);
    GuideInfo.DepthStencilStateCreateInfo.setDepthTestEnable(true).setDepthWriteEnable(false)
        .setStencilTestEnable(false).setDepthCompareOp(vk::CompareOp::eLessOrEqual);
    GuideInfo.ColorBlendAttachmentStates[0].setBlendEnable(true)
        .setSrcColorBlendFactor(vk::BlendFactor::eOne).setDstColorBlendFactor(vk::BlendFactor::eOneMinusSrcAlpha)
        .setColorBlendOp(vk::BlendOp::eAdd).setSrcAlphaBlendFactor(vk::BlendFactor::eZero)
        .setDstAlphaBlendFactor(vk::BlendFactor::eOne).setAlphaBlendOp(vk::BlendOp::eAdd);
    PipelineManager->CreateGraphicsPipeline("WorldGuidesPipeline", "WorldGuides", GuideInfo, false);
}
} // namespace Npgs


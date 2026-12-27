#include "PipelineManager.h"

#include <algorithm>
#include <array>
#include <functional>
#include <utility>
#include <fstream>
#include <cstring>
#include <chrono>
#include <stdexcept>
#include "Engine/Utils/Logger.h"

#include "Engine/Core/Runtime/AssetLoaders/AssetManager.h"
#include "Engine/Core/Runtime/AssetLoaders/Shader.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/Context.h"

_NPGS_BEGIN
_RUNTIME_BEGIN
_GRAPHICS_BEGIN

const FVulkanPipelineCache* FPipelineManager::GetCache()
{
    if (_Cache) return **_Cache ? _Cache.get() : nullptr;
    auto* Context = FVulkanContext::GetClassInstance();
    const auto& Properties = Context->GetPhysicalDeviceProperties();
    std::string Key;
    constexpr char Digits[] = "0123456789abcdef";
    for (auto Byte : Properties.pipelineCacheUUID)
    {
        Key += Digits[Byte >> 4];
        Key += Digits[Byte & 15];
    }
    _CachePath = std::filesystem::path("Cache") / ("VulkanPipeline-" + Key + ".bin");
    std::vector<std::byte> Initial;
    std::ifstream File(_CachePath, std::ios::binary | std::ios::ate);
    if (File && File.tellg() >= std::streamoff(sizeof(VkPipelineCacheHeaderVersionOne)))
    {
        auto Size = std::size_t(File.tellg());
        File.seekg(0);
        VkPipelineCacheHeaderVersionOne Header{};
        File.read(reinterpret_cast<char*>(&Header), sizeof(Header));
        if (Header.headerSize == sizeof(Header) && Header.headerVersion == VK_PIPELINE_CACHE_HEADER_VERSION_ONE
            && Header.vendorID == Properties.vendorID && Header.deviceID == Properties.deviceID
            && std::memcmp(Header.pipelineCacheUUID, Properties.pipelineCacheUUID.data(), VK_UUID_SIZE) == 0)
        {
            Initial.resize(Size);
            File.seekg(0);
            File.read(reinterpret_cast<char*>(Initial.data()), Initial.size());
            if (!File) Initial.clear();
        }
    }
    File.close();
    _Cache = std::make_unique<FVulkanPipelineCache>(Context->GetDevice(), vk::PipelineCacheCreateFlags{}, Initial);
    if (!(**_Cache) && !Initial.empty())
    {
        NpgsCoreWarn("Driver rejected pipeline cache ({} bytes); rebuilding an empty cache", Initial.size());
        _Cache = std::make_unique<FVulkanPipelineCache>(Context->GetDevice(), vk::PipelineCacheCreateFlags{});
        Initial.clear();
    }
    if (!(**_Cache))
    {
        NpgsCoreWarn("Pipeline cache unavailable; continuing without cache");
        return nullptr;
    }
    if (!Initial.empty()) NpgsCoreInfo("Pipeline cache loaded: {} bytes", Initial.size());
    else NpgsCoreInfo("Empty pipeline cache created");
    return _Cache.get();
}

void FPipelineManager::SaveCache()
{
    if (!_CacheDirty || !_Cache || !(**_Cache)) return;
    _CompileSecondsSinceCheckpoint = 0.0;
    std::vector<uint8_t> Data;
    try
    {
        Data = FVulkanContext::GetClassInstance()->GetDevice().getPipelineCacheData(**_Cache);
    }
    catch (const vk::SystemError& Exception)
    {
        NpgsCoreWarn("Could not read pipeline cache for saving: {}", Exception.what());
        return;
    }
    std::error_code Error;
    if (std::filesystem::file_size(_CachePath, Error) == Data.size() && !Error)
    {
        std::ifstream Existing(_CachePath, std::ios::binary);
        std::array<char, 32768> Block;
        std::size_t Offset = 0;
        while (Offset < Data.size())
        {
            auto Count = std::min(Block.size(), Data.size() - Offset);
            if (!Existing.read(Block.data(), Count)
                || std::memcmp(Block.data(), Data.data() + Offset, Count) != 0) break;
            Offset += Count;
        }
        if (Offset == Data.size())
        {
            _CacheDirty = false;
            return;
        }
    }
    std::filesystem::create_directories(_CachePath.parent_path(), Error);
    auto Pending = _CachePath;
    Pending += "." + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".tmp";
    std::ofstream File(Pending, std::ios::binary | std::ios::trunc);
    File.write(reinterpret_cast<const char*>(Data.data()), Data.size());
    File.close();
    if (File)
    {
        std::filesystem::rename(Pending, _CachePath, Error);
        if (!Error)
        {
            _CacheDirty = false;
            NpgsCoreInfo("Pipeline cache saved: {} bytes", Data.size());
            return;
        }
    }
    NpgsCoreWarn("Could not replace pipeline cache; previous file retained: {}", _CachePath.string());
    std::filesystem::remove(Pending, Error);
}

void FPipelineManager::CheckpointCache()
{
    // Cold driver compilation may take minutes; preserve completed pipelines before startup finishes.
    if (_CompileSecondsSinceCheckpoint >= 30.0)
    {
        auto Started = std::chrono::steady_clock::now();
        SaveCache();
        _CreationSeconds += std::chrono::duration<double>(std::chrono::steady_clock::now() - Started).count();
    }
}

void FPipelineManager::RecordCreation(const std::string& Name, std::chrono::steady_clock::time_point Started)
{
    double Seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - Started).count();
    _CreationSeconds += Seconds;
    _CompileSecondsSinceCheckpoint += Seconds;
    _CacheDirty = true;
    NpgsCoreInfo("Pipeline {} created in {:.3f} ms", Name, 1000.0 * Seconds);
}

void FPipelineManager::CreateGraphicsPipeline(const std::string& PipelineName, const std::string& ShaderName,
                                              FGraphicsPipelineCreateInfoPack& GraphicsPipelineCreateInfoPack,
                                              bool RecreateWithSwapchain, bool Deferred)
{
    if (Deferred && RecreateWithSwapchain)
        throw std::invalid_argument("Deferred graphics pipelines require dynamic viewport/scissor and no swapchain recreation");
    NpgsCoreInfo("Creating graphics pipeline {}", PipelineName);
    auto* AssetManager  = Asset::FAssetManager::GetInstance();
    auto* Shader        = AssetManager->GetAsset<Asset::FShader>(ShaderName);

    if (ShaderName == "")
    {
        GraphicsPipelineCreateInfoPack.Update();
        FVulkanPipelineLayout PipelineLayout(GraphicsPipelineCreateInfoPack.GraphicsPipelineCreateInfo.layout, "Pipeline layout");
        _PipelineLayouts.emplace(PipelineName, std::move(PipelineLayout));

        if (Deferred)
        {
            RegisterDeferredGraphics(PipelineName, GraphicsPipelineCreateInfoPack);
            return;
        }

        auto Started = std::chrono::steady_clock::now();
        FVulkanPipeline Pipeline(GraphicsPipelineCreateInfoPack, GetCache());
        RecordCreation(PipelineName, Started);
        _Pipelines.emplace(PipelineName, std::move(Pipeline));
        CheckpointCache();

        if (RecreateWithSwapchain)
        {
            _GraphicsPipelineCreateInfoPacks.emplace(PipelineName, GraphicsPipelineCreateInfoPack);
            RegisterCallback(PipelineName, EPipelineType::kGraphics);
        }

        return;
    }

    vk::PipelineLayoutCreateInfo PipelineLayoutCreateInfo;
    auto NativeArray = Shader->GetDescriptorSetLayouts();
    PipelineLayoutCreateInfo.setSetLayouts(NativeArray);
    auto PushConstantRanges = Shader->GetPushConstantRanges();
    PipelineLayoutCreateInfo.setPushConstantRanges(PushConstantRanges);

    FVulkanPipelineLayout PipelineLayout(PipelineLayoutCreateInfo);
    GraphicsPipelineCreateInfoPack.GraphicsPipelineCreateInfo.setLayout(*PipelineLayout);
    GraphicsPipelineCreateInfoPack.ShaderStages = Shader->CreateShaderStageCreateInfo();
    _PipelineLayouts.emplace(PipelineName, std::move(PipelineLayout));

    GraphicsPipelineCreateInfoPack.VertexInputBindings.clear();
    GraphicsPipelineCreateInfoPack.VertexInputBindings.append_range(Shader->GetVertexInputBindings());
    GraphicsPipelineCreateInfoPack.VertexInputAttributes.clear();
    GraphicsPipelineCreateInfoPack.VertexInputAttributes.append_range(Shader->GetVertexInputAttributes());
    GraphicsPipelineCreateInfoPack.Update();
    if (Deferred)
    {
        RegisterDeferredGraphics(PipelineName, GraphicsPipelineCreateInfoPack);
        return;
    }
    if (RecreateWithSwapchain)
        _GraphicsPipelineCreateInfoPacks.emplace(PipelineName, GraphicsPipelineCreateInfoPack);

    auto Started = std::chrono::steady_clock::now();
    FVulkanPipeline Pipeline(GraphicsPipelineCreateInfoPack, GetCache());
    RecordCreation(PipelineName, Started);
    _Pipelines.emplace(PipelineName, std::move(Pipeline));
    CheckpointCache();

    if (RecreateWithSwapchain)
        RegisterCallback(PipelineName, EPipelineType::kGraphics);
}

void FPipelineManager::CreateComputePipeline(const std::string& PipelineName, const std::string& ShaderName,
                                             vk::ComputePipelineCreateInfo* ComputePipelineCreateInfo, bool Deferred)
{
    if (Deferred && (ShaderName.empty() || (ComputePipelineCreateInfo && ComputePipelineCreateInfo->pNext)))
        throw std::invalid_argument("Deferred compute pipeline requires an asset-owned stage and no extension chain");
    if (!Deferred) NpgsCoreInfo("Creating compute pipeline {}", PipelineName);
    auto* AssetManager  = Asset::FAssetManager::GetInstance();
    auto* Shader        = AssetManager->GetAsset<Asset::FShader>(ShaderName);

    if (ShaderName == "" && ComputePipelineCreateInfo != nullptr)
    {
        FVulkanPipelineLayout PipelineLayout(ComputePipelineCreateInfo->layout, "Pipeline layout");
        _PipelineLayouts.emplace(PipelineName, std::move(PipelineLayout));

        auto Started=std::chrono::steady_clock::now();
        FVulkanPipeline Pipeline(*ComputePipelineCreateInfo, GetCache());
        RecordCreation(PipelineName, Started);
        _Pipelines.emplace(PipelineName, std::move(Pipeline));
        CheckpointCache();

        RegisterCallback(PipelineName, EPipelineType::kCompute);

        return;
    }

    vk::ComputePipelineCreateInfo DefaultInfo;
    ComputePipelineCreateInfo = ComputePipelineCreateInfo == nullptr ? &DefaultInfo : ComputePipelineCreateInfo;

    vk::PipelineLayoutCreateInfo PipelineLayoutCreateInfo;
    auto NativeArray = Shader->GetDescriptorSetLayouts();
    PipelineLayoutCreateInfo.setSetLayouts(NativeArray);
    auto PushConstantRanges = Shader->GetPushConstantRanges();
    PipelineLayoutCreateInfo.setPushConstantRanges(PushConstantRanges);

    FVulkanPipelineLayout PipelineLayout(PipelineLayoutCreateInfo);
    ComputePipelineCreateInfo->setLayout(*PipelineLayout);
    ComputePipelineCreateInfo->setStage(Shader->CreateShaderStageCreateInfo().front());
    _PipelineLayouts.emplace(PipelineName, std::move(PipelineLayout));

    _ComputePipelineCreateInfos.emplace(PipelineName, *ComputePipelineCreateInfo);
    if (Deferred) return;

    auto Started=std::chrono::steady_clock::now();
    FVulkanPipeline Pipeline(*ComputePipelineCreateInfo, GetCache());
    RecordCreation(PipelineName, Started);
    _Pipelines.emplace(PipelineName, std::move(Pipeline));
    CheckpointCache();

    RegisterCallback(PipelineName, EPipelineType::kCompute);
}

void FPipelineManager::RegisterDeferredGraphics(const std::string& Name, const FGraphicsPipelineCreateInfoPack& Info)
{
    auto Pending = std::make_unique<FDeferredGraphics>();
    Pending->Info = Info;
    if (Info.GraphicsPipelineCreateInfo.pNext)
    {
        auto* Extension = static_cast<const vk::PipelineRenderingCreateInfo*>(Info.GraphicsPipelineCreateInfo.pNext);
        if (Extension->sType != vk::StructureType::ePipelineRenderingCreateInfo || Extension->pNext)
            throw std::invalid_argument("Deferred graphics pipeline has an unsupported extension chain");
        Pending->Rendering = *Extension;
        if (Extension->colorAttachmentCount)
            Pending->ColorFormats.assign(Extension->pColorAttachmentFormats,
                Extension->pColorAttachmentFormats + Extension->colorAttachmentCount);
        Pending->Rendering.setColorAttachmentFormats(Pending->ColorFormats);
        Pending->Info.GraphicsPipelineCreateInfo.setPNext(&Pending->Rendering);
    }
    // Modules stay asset-owned; entry points and specialization payloads may
    // belong to a caller's stack and must survive until the first actual use.
    auto Count=Pending->Info.ShaderStages.size();
    Pending->Specializations.resize(Count);
    Pending->SpecializationMaps.resize(Count);
    Pending->SpecializationData.resize(Count);
    Pending->EntryPoints.resize(Count);
    for (std::size_t I=0;I<Count;++I)
    {
        auto& Stage=Pending->Info.ShaderStages[I];
        Pending->EntryPoints[I]=Stage.pName;
        Stage.setPName(Pending->EntryPoints[I].c_str());
        if (!Stage.pSpecializationInfo) continue;
        const auto& Original=*Stage.pSpecializationInfo;
        auto& Map=Pending->SpecializationMaps[I];
        auto& Data=Pending->SpecializationData[I];
        if (Original.mapEntryCount)
            Map.assign(Original.pMapEntries,Original.pMapEntries+Original.mapEntryCount);
        Data.resize(Original.dataSize);
        if (!Data.empty()) std::memcpy(Data.data(),Original.pData,Data.size());
        Pending->Specializations[I].setMapEntries(Map).setDataSize(Data.size()).setPData(Data.data());
        Stage.setPSpecializationInfo(&Pending->Specializations[I]);
    }
    _DeferredGraphics.emplace(Name, std::move(Pending));
}

vk::Pipeline FPipelineManager::GetPipeline(const std::string& Name)
{
    if (auto Existing = _Pipelines.find(Name); Existing != _Pipelines.end()) return *Existing->second;
    if (auto Compute = _ComputePipelineCreateInfos.find(Name); Compute != _ComputePipelineCreateInfos.end())
    {
        auto Started = std::chrono::steady_clock::now();
        NpgsCoreInfo("Creating deferred compute pipeline {}", Name);
        FVulkanPipeline Pipeline(Compute->second, GetCache());
        auto [Created, Added] = _Pipelines.emplace(Name, std::move(Pipeline));
        RecordCreation(Name, Started);
        CheckpointCache();
        return *Created->second;
    }
    auto Pending = _DeferredGraphics.find(Name);
    if (Pending == _DeferredGraphics.end()) throw std::out_of_range("Unknown pipeline: " + Name);
    auto Started = std::chrono::steady_clock::now();
    Pending->second->Info.Update();
    NpgsCoreInfo("Creating deferred graphics pipeline {}", Name);
    FVulkanPipeline Pipeline(Pending->second->Info, GetCache());
    auto [Created, Added] = _Pipelines.emplace(Name, std::move(Pipeline));
    _DeferredGraphics.erase(Pending);
    RecordCreation(Name, Started);
    CheckpointCache();
    return *Created->second;
}

void FPipelineManager::RemovePipeline(const std::string& Name)
{
    _Pipelines.erase(Name);
    _DeferredGraphics.erase(Name);
}

FPipelineManager* FPipelineManager::GetInstance()
{
    static FPipelineManager kInstance;
    return &kInstance;
}

void FPipelineManager::RegisterCallback(const std::string& Name, EPipelineType Type)
{
    auto VulkanContext = FVulkanContext::GetClassInstance();
    std::function<void()> CreatePipeline;
    std::function<void()> DestroyPipeline;

    if (Type == EPipelineType::kGraphics)
    {
        CreatePipeline = [this, Name, VulkanContext]() -> void
        {
            VulkanContext->WaitIdle();

            auto& SwapchainExtent = VulkanContext->GetSwapchainCreateInfo().imageExtent;
            auto& PipelineCreateInfoPack = _GraphicsPipelineCreateInfoPacks.at(Name);

            if (PipelineCreateInfoPack.DynamicStates.empty())
            {
                vk::Viewport Viewport(0.0f, static_cast<float>(SwapchainExtent.height),
                                      static_cast<float>(SwapchainExtent.width), -static_cast<float>(SwapchainExtent.height),
                                      0.0f, 1.0f);

                PipelineCreateInfoPack.Viewports.clear();
                PipelineCreateInfoPack.Viewports.push_back(Viewport);

                vk::Rect2D Scissor(vk::Offset2D(), SwapchainExtent);

                PipelineCreateInfoPack.Scissors.clear();
                PipelineCreateInfoPack.Scissors.push_back(Scissor);
            }

            PipelineCreateInfoPack.Update();

            auto it = _Pipelines.find(Name);
            _Pipelines.erase(it);
            auto Started = std::chrono::steady_clock::now();
            _Pipelines.emplace(Name, std::move(FVulkanPipeline(PipelineCreateInfoPack, GetCache())));
            RecordCreation(Name, Started);
        };

        DestroyPipeline = [this, Name]() -> void
        {
            FVulkanPipeline Pipeline = std::move(_Pipelines.at(Name));
        };
    }
    else
    {
        CreatePipeline  = []() -> void {};
        DestroyPipeline = []() -> void {};
    }

    VulkanContext->RegisterAutoRemovedCallbacks(FVulkanContext::ECallbackType::kCreateSwapchain, Name, CreatePipeline);
    VulkanContext->RegisterAutoRemovedCallbacks(FVulkanContext::ECallbackType::kDestroySwapchain, Name, DestroyPipeline);
}

_GRAPHICS_END
_RUNTIME_END
_NPGS_END

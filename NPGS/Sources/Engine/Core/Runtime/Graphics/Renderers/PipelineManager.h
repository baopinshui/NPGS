#pragma once

#include <cstdint>
#include <cstddef>
#include <chrono>
#include <string>
#include <memory>
#include <filesystem>
#include <unordered_map>
#include <vector>

#include <vulkan/vulkan_handles.hpp>

#include "Engine/Core/Base/Base.h"
#include "Engine/Core/Runtime/Graphics/Vulkan/Wrappers.h"

_NPGS_BEGIN
_RUNTIME_BEGIN
_GRAPHICS_BEGIN

class FPipelineManager
{
private:
    enum class EPipelineType
    {
        kGraphics,
        kCompute
    };

public:
    void CreateGraphicsPipeline(const std::string& PipelineName, const std::string& ShaderName,
                                FGraphicsPipelineCreateInfoPack& GraphicsPipelineCreateInfoPack,
                                bool RecreateWithSwapchain = true, bool Deferred = false);

    void CreateComputePipeline(const std::string& PipelineName, const std::string& ShaderName,
                               vk::ComputePipelineCreateInfo* ComputePipelineCreateInfo = nullptr, bool Deferred = false);

    const FVulkanPipelineCache* GetCache();
    void SaveCache();
    double GetCreationSeconds() const { return _CreationSeconds; }

    void RemovePipeline(const std::string& Name);
    vk::PipelineLayout GetPipelineLayout(const std::string& Name) const;
    vk::Pipeline GetPipeline(const std::string& Name);

    static FPipelineManager* GetInstance();

private:
    FPipelineManager()                        = default;
    FPipelineManager(const FPipelineManager&) = delete;
    FPipelineManager(FPipelineManager&&)      = delete;
    ~FPipelineManager()                       = default;

    FPipelineManager& operator=(const FPipelineManager&) = delete;
    FPipelineManager& operator=(FPipelineManager&&)      = delete;

    void CheckpointCache();
    void RecordCreation(const std::string& Name, std::chrono::steady_clock::time_point Started);
    void RegisterDeferredGraphics(const std::string& Name, const FGraphicsPipelineCreateInfoPack& Info);
    void RegisterCallback(const std::string& Name, EPipelineType Type);

private:
    std::unique_ptr<FVulkanPipelineCache> _Cache;
    std::filesystem::path _CachePath;
    double _CompileSecondsSinceCheckpoint = 0.0;
    bool _CacheDirty = false;
    double _CreationSeconds = 0.0;
    std::unordered_map<std::string, FGraphicsPipelineCreateInfoPack> _GraphicsPipelineCreateInfoPacks;
    std::unordered_map<std::string, vk::ComputePipelineCreateInfo>   _ComputePipelineCreateInfos;
    std::unordered_map<std::string, FVulkanPipelineLayout>           _PipelineLayouts;
    std::unordered_map<std::string, FVulkanPipeline>                 _Pipelines;
    struct FDeferredGraphics
    {
        FGraphicsPipelineCreateInfoPack Info;
        vk::PipelineRenderingCreateInfo Rendering;
        std::vector<vk::Format> ColorFormats;
        std::vector<vk::SpecializationInfo> Specializations;
        std::vector<std::vector<vk::SpecializationMapEntry>> SpecializationMaps;
        std::vector<std::vector<std::byte>> SpecializationData;
        std::vector<std::string> EntryPoints;
    };
    std::unordered_map<std::string, std::unique_ptr<FDeferredGraphics>> _DeferredGraphics;
};

_GRAPHICS_END
_RUNTIME_END
_NPGS_END

#include "PipelineManager.inl"

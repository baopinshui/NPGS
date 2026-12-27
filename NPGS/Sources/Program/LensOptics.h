#pragma once

#include "LuminanceCurve.h"
#include <filesystem>
#include <array>
#include <memory>
#include <vulkan/vulkan.hpp>
#include <vma/vk_mem_alloc.h>

namespace Npgs
{
// 镜头输入/输出为曝光前 SI 线性 RGB；可选先应用原始像素亮度曲线。
// 内部资源不参与原始场景历史累积。
class FLensOptics
{
public:
    struct FSettings
    {
        float Diffraction = 0.082f;
        float Ghosts = 0.005f;
        bool Enabled = true;
        float ApertureDiameterMeters = 0.000033f;
        float WavelengthNanometers = 550.0f;
    };

    struct FCameraSettings
    {
        float ExposureEV = 20.0f;
        float SensorBloom = 0.02f;
        float ArtisticBloom = 0.08f;
        float LocalContrast = 1.0f;
        int SensorEnabled = 0;
        int HdrMode = 1;
        float Glow = 0.0f;
        int MeteringMode = 1;
        float ExposureCompensation = 3.4f;
        float AdaptBright = 0.108f;
        float AdaptDark = 0.155f;
        float MeterCenterX = 0.5f;
        float MeterCenterY = 0.5f;
        float MeterRadius = 0.15f;
        float DeltaSeconds = 1.0f / 60.0f;
        int SensorMode = 1;
        float MaxShadowBoost = 12.0f;
        float LocalRange = 3.0f;
        float LocalAdaptSeconds = 0.25f;
        float PupilTransmission = 1.0f;
        float ScatterDisplayLimit = 0.02f;
        float DirectTransmission = 1.0f;
        int HdrBeforeLens = 0;
    };
    void RecordDemoBloom(vk::CommandBuffer Commands);
    void RecordLuminanceCurve(vk::CommandBuffer Commands, const FLuminanceCurve& Curve);
    void RecordCamera(vk::CommandBuffer Commands, const FCameraSettings& Settings);
    std::array<vk::ImageView, 16> GetCameraInputViews() const;
    vk::Sampler GetCameraSampler() const;
    vk::Buffer GetMeterBuffer() const;
    vk::ImageView GetCameraHistoryView() const;
    void ConfigureDiffraction(const FSettings& Settings, float VerticalFovRadians);
    float GetPupilTransmission() const;
    float GetDirectTransmission() const;
    vk::ImageView GetCameraOutputView() const;
    vk::Image GetCameraOutputImage() const;

    FLensOptics(vk::Device Device, VmaAllocator Allocator,
                const std::filesystem::path& ShaderDirectory = "Assets/Shaders", vk::PipelineCache Cache = {});
    ~FLensOptics();
    FLensOptics(const FLensOptics&) = delete;
    FLensOptics& operator=(const FLensOptics&) = delete;
    void Resize(vk::Extent2D Size, vk::ImageView SceneView);
    void Record(vk::CommandBuffer Commands, float HaloStrength, const FSettings& Settings, bool PreMapped = false);
    vk::ImageView GetOutputView() const;
    vk::Image GetOutputImage() const;

private:
    struct FImplementation;
    std::unique_ptr<FImplementation> _Impl;
};
}

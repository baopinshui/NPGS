#include "LensOptics.h"
#include "LensProfiles.h"
#include "DiffractionKernel.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace Npgs
{
namespace
{
constexpr int SpectrumSize = 1024;
constexpr int HaloSpectrumSize = 512;
constexpr vk::DeviceSize MeterStateBytes = 16;
constexpr vk::DeviceSize MeterHistogramBytes = 256 * sizeof(std::uint32_t);
struct FCameraMeterParameters
{
    FLensOptics::FCameraSettings Camera;
    int Pass;
};
static_assert(sizeof(FCameraMeterParameters) == 96);
using EDescriptor = vk::DescriptorType;
constexpr auto Sampled = EDescriptor::eCombinedImageSampler;
constexpr auto Storage = EDescriptor::eStorageImage;
constexpr auto StorageBuffer = EDescriptor::eStorageBuffer;

struct FPrepareParameters
{
    std::array<int, 2> Canvas, Padded{SpectrumSize, SpectrumSize};
    int WeightMode = 0;
    float Gain = 1.0f;
    float SourceScale = 1.0f;
    alignas(16) std::array<int, 4> Support{}; // signed lower corner and extent of nonzero spatial input.
};
struct FFftParameters
{
    std::array<int, 2> Size{SpectrumSize, SpectrumSize};
    int Inverse = 0, Layers = 3;
    std::array<int, 4> Support{};
};
static_assert(offsetof(FPrepareParameters, Support) == 32 && offsetof(FFftParameters, Support) == 16);
struct FBakeParameters
{
    float Width;
    int Mode;
    float Amplitude, Zoom;
    int Ring, Layers;
    float Gain = 1.0f;
    int SpectrumLength = SpectrumSize;
};
struct FAffineParameters
{
    std::array<float, 3> Tint;
    int Clear = 0;
    std::array<int, 2> Size{SpectrumSize, SpectrumSize};
    int Scalar = 0;
};
struct FCompositeParameters
{
    std::array<int, 2> CoreSize, HaloSize;
    float DirectGain, CoreGain;
    int Enabled;
    float Transmission = 1.0f;
};
static_assert(sizeof(FAffineParameters) == 28 && sizeof(FCompositeParameters) == 32);

void ComputeBarrier(vk::CommandBuffer Commands)
{
    vk::MemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryWrite | vk::AccessFlagBits2::eMemoryRead,
        vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite);
    Commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Barrier));
}
}

struct FLensOptics::FImplementation
{
    struct FImage
    {
        vk::Image Image;
        vk::ImageView View;
        VmaAllocation Allocation = nullptr;
        std::uint32_t Layers = 1;
        bool Persistent = false;
    };
    struct FPipeline
    {
        vk::Pipeline Pipeline;
        vk::PipelineLayout Layout;
        vk::DescriptorSetLayout SetLayout;
        std::vector<EDescriptor> Types;
    };
    struct FOperation
    {
        int Pipeline, Group = 0;
        vk::DescriptorSet Set;
        std::array<std::uint32_t, 3> Dispatch;
        std::array<std::byte, 128> Parameters{};
        std::uint32_t ParameterSize = 0;
        bool ScaledTint = false;
    };

    vk::Device Device;
    VmaAllocator Allocator;
    vk::Sampler Sampler, CameraSampler;
    vk::DescriptorPool Pool;
    std::vector<FPipeline> Pipelines;
    std::vector<FImage> Images;
    std::vector<FOperation> Initialization, Operations;
    vk::Extent2D Size;
    std::array<int, 2> CoreSize{}, HaloSize{};
    int Output = -1, Composite = -1;
    FImage DiffractionSpectrum;
    int DiffractionPipeline = -1;
    vk::PipelineCache PipelineCache;
    FDiffractionPupil Pupil;
    std::array<double, 3> DiffractionKey{};
    std::vector<FOperation> DiffractionInitialization;
    bool DiffractionReady = false;
    bool Initialized = false;
    vk::Buffer PupilBuffer;
    VmaAllocation PupilAllocation = nullptr;
    int CameraOutput = -1;
    std::array<std::vector<FOperation>, 10> CameraFilters;
    FOperation CurveOperation;
    int DemoPipeline = -1;
    std::array<FOperation, 3> DemoBloom;
    bool LayoutsReady = false;
    std::array<int, 16> CameraInputs{};
    vk::Buffer MeterBuffer;
    VmaAllocation MeterAllocation = nullptr;
    FOperation MeterOperation;
    FOperation PreMappedResample, PreMappedComposite;
    int LocalPrevious = -1, LocalCurrent = -1;
    std::array<int, 2> LocalSize{};
    bool MeterInitialized = false;
    std::array<std::array<int, 4>, 2> RealFftPipelines{};

    FImplementation(vk::Device InDevice, VmaAllocator InAllocator, const std::filesystem::path& Directory, vk::PipelineCache Cache)
        : Device(InDevice), Allocator(InAllocator), PipelineCache(Cache)
    {
        vk::BufferCreateInfo MeterCreate({}, MeterStateBytes + MeterHistogramBytes,
            vk::BufferUsageFlagBits::eStorageBuffer | vk::BufferUsageFlagBits::eTransferDst | vk::BufferUsageFlagBits::eTransferSrc);
        VmaAllocationCreateInfo MeterAllocate{};
        MeterAllocate.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        VkBuffer MeterHandle;
        if (vmaCreateBuffer(Allocator, reinterpret_cast<const VkBufferCreateInfo*>(&MeterCreate),
            &MeterAllocate, &MeterHandle, &MeterAllocation, nullptr) != VK_SUCCESS)
            throw std::runtime_error("Cannot allocate metering state");
        MeterBuffer = MeterHandle;
        Sampler = Device.createSampler(vk::SamplerCreateInfo()
            .setMinFilter(vk::Filter::eLinear).setMagFilter(vk::Filter::eLinear)
            .setMipmapMode(vk::SamplerMipmapMode::eNearest)
            .setAddressModeU(vk::SamplerAddressMode::eRepeat)
            .setAddressModeV(vk::SamplerAddressMode::eRepeat)
            .setAddressModeW(vk::SamplerAddressMode::eRepeat).setMaxLod(0.0f));
        CameraSampler = Device.createSampler(vk::SamplerCreateInfo()
            .setMinFilter(vk::Filter::eLinear).setMagFilter(vk::Filter::eLinear).setMaxLod(0.0f)
            .setAddressModeU(vk::SamplerAddressMode::eClampToEdge)
            .setAddressModeV(vk::SamplerAddressMode::eClampToEdge)
            .setAddressModeW(vk::SamplerAddressMode::eClampToEdge));
        AddPipeline(Directory, "Resample", {Sampled, Storage});             // 0
        Pipelines.emplace_back(); // 1：保留编号，旧变形阶段不再创建。
        AddPipeline(Directory, "PrepareSpectrum", {Sampled, Storage});      // 2
        Pipelines.emplace_back(); // 3：旧变形输入阶段不再创建。
        AddPipeline(Directory, "FftRows", {Sampled, Storage});              // 4
        AddPipeline(Directory, "Bake", {Storage});                         // 5
        AddPipeline(Directory, "AffineSpectrum", {Sampled, Sampled, Storage}); // 6
        AddPipeline(Directory, "Composite", {Sampled, Sampled, Sampled, Storage}); // 7
        AddPipeline(Directory, "CameraFilter", {Sampled, Storage, StorageBuffer}); // 8
        AddPipeline(Directory, "CameraComposite", {Sampled, Sampled, Sampled, Sampled,
            Sampled, Sampled, Sampled, Sampled, Sampled, Sampled, Sampled, Sampled,
            Sampled, Sampled, Sampled, Sampled, Storage, StorageBuffer, Sampled, Sampled}); // 9
        AddPipeline(Directory, "Meter", {Sampled, StorageBuffer, StorageBuffer}); // 10
        AddPipeline(Directory, "CameraTemporal", {Sampled, Sampled, Sampled, Sampled,
            Sampled, Sampled, Storage, StorageBuffer}); // 11
        DemoPipeline = int(Pipelines.size());
        AddPipeline(Directory, "DemoBloom", {Sampled, Storage});
        DiffractionPipeline = int(Pipelines.size());
        AddPipeline(Directory, "Diffraction", {StorageBuffer, Storage});
        for (int SizeIndex = 0; SizeIndex < 2; ++SizeIndex)
            for (int Mode = 2; Mode <= 5; ++Mode)
            {
                RealFftPipelines[SizeIndex][Mode - 2] = int(Pipelines.size());
                AddPipeline(Directory, "FftRows", {Sampled, Storage},
                    SizeIndex == 0 ? SpectrumSize : HaloSpectrumSize, Mode);
            }
    }

    ~FImplementation()
    {
        ReleaseImages();
        vmaDestroyBuffer(Allocator, MeterBuffer, MeterAllocation);
        if (PupilBuffer) vmaDestroyBuffer(Allocator, PupilBuffer, PupilAllocation);
        for (const auto& P : Pipelines)
        {
            Device.destroyPipeline(P.Pipeline);
            Device.destroyPipelineLayout(P.Layout);
            Device.destroyDescriptorSetLayout(P.SetLayout);
        }
        Device.destroySampler(Sampler);
        if (DiffractionSpectrum.Image)
        {
            Device.destroyImageView(DiffractionSpectrum.View);
            vmaDestroyImage(Allocator, DiffractionSpectrum.Image, DiffractionSpectrum.Allocation);
        }
        Device.destroySampler(CameraSampler);
    }

    void ReleaseImages()
    {
        if (Pool) Device.destroyDescriptorPool(Pool);
        Pool = nullptr;
        for (const auto& Image : Images)
        {
            if (Image.Persistent) continue;
            Device.destroyImageView(Image.View);
            vmaDestroyImage(Allocator, Image.Image, Image.Allocation);
        }
        Images.clear();
        LayoutsReady = false;
        DiffractionInitialization.clear();
        for (auto& Level : CameraFilters) Level.clear();
        Initialization.clear();
        Operations.clear();
        Initialized = false;
    }

    void AddPipeline(const std::filesystem::path& Directory, const char* Name, std::vector<EDescriptor> Types,
        std::uint32_t FftLength = 0, int FftMode = -1)
    {
        std::ifstream File(Directory / (std::string("Lens_") + Name + ".comp.spv"), std::ios::binary | std::ios::ate);
        if (!File) throw std::runtime_error(std::string("Missing lens shader: ") + Name);
        auto Length = std::size_t(File.tellg());
        if (Length % 4) throw std::runtime_error("Invalid lens shader size");
        std::vector<std::uint32_t> Code(Length / 4);
        File.seekg(0);
        File.read(reinterpret_cast<char*>(Code.data()), Length);
        auto Module = Device.createShaderModule(vk::ShaderModuleCreateInfo().setCode(Code));
        FPipeline Pipeline;
        Pipeline.Types = std::move(Types);
        std::vector<vk::DescriptorSetLayoutBinding> Bindings;
        for (std::uint32_t i = 0; i < Pipeline.Types.size(); ++i)
            Bindings.emplace_back(i, Pipeline.Types[i], 1, vk::ShaderStageFlagBits::eCompute);
        Pipeline.SetLayout = Device.createDescriptorSetLayout(vk::DescriptorSetLayoutCreateInfo().setBindings(Bindings));
        vk::PushConstantRange Push(vk::ShaderStageFlagBits::eCompute, 0, 128);
        Pipeline.Layout = Device.createPipelineLayout(vk::PipelineLayoutCreateInfo()
            .setSetLayouts(Pipeline.SetLayout).setPushConstantRanges(Push));
        vk::PipelineShaderStageCreateInfo Stage({}, vk::ShaderStageFlagBits::eCompute, Module, "main");
        std::array<std::uint32_t, 3> Constants{
            FftLength == 0 ? SpectrumSize : (FftMode == 2 || FftMode == 5 ? FftLength / 2 : FftLength),
            std::uint32_t(FftMode), FftLength};
        std::array<vk::SpecializationMapEntry, 3> Entries{
            vk::SpecializationMapEntry(0, 0, 4), vk::SpecializationMapEntry(1, 4, 4),
            vk::SpecializationMapEntry(2, 8, 4)};
        vk::SpecializationInfo Specialization(std::uint32_t(Entries.size()), Entries.data(),
            sizeof(Constants), Constants.data());
        if (std::string_view(Name) == "FftRows") Stage.setPSpecializationInfo(&Specialization);
        Pipeline.Pipeline = Device.createComputePipeline(PipelineCache, vk::ComputePipelineCreateInfo({}, Stage, Pipeline.Layout)).value;
        Device.destroyShaderModule(Module);
        Pipelines.push_back(std::move(Pipeline));
    }

    int AddImage(vk::Format Format, std::array<int, 2> Extent, int Layers = 1, bool Array = false)
    {
        vk::ImageCreateInfo Create({}, vk::ImageType::e2D, Format,
            vk::Extent3D(Extent[0], Extent[1], 1), 1, Layers, vk::SampleCountFlagBits::e1,
            vk::ImageTiling::eOptimal, vk::ImageUsageFlagBits::eSampled | vk::ImageUsageFlagBits::eStorage
                | vk::ImageUsageFlagBits::eTransferDst | vk::ImageUsageFlagBits::eTransferSrc);
        VmaAllocationCreateInfo AllocationInfo{};
        AllocationInfo.usage = VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        VkImage Handle;
        FImage Image;
        if (vmaCreateImage(Allocator, reinterpret_cast<const VkImageCreateInfo*>(&Create),
                &AllocationInfo, &Handle, &Image.Allocation, nullptr) != VK_SUCCESS)
            throw std::runtime_error("Cannot allocate lens image");
        Image.Image = Handle;
        Image.Layers = Layers;
        Image.View = Device.createImageView(vk::ImageViewCreateInfo({}, Image.Image,
            Array ? vk::ImageViewType::e2DArray : vk::ImageViewType::e2D, Format, {},
            vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor, 0, 1, 0, Layers)));
        Images.push_back(Image);
        return int(Images.size() - 1);
    }

    template<class T>
    FOperation MakeOperation(int Pipeline, std::initializer_list<int> Resources,
        std::array<std::uint32_t, 3> Dispatch, const T& Parameters, int Group = 0)
    {
        static_assert(sizeof(T) <= 128 && sizeof(T) % 4 == 0);
        FOperation Op;
        Op.Pipeline = Pipeline;
        Op.Dispatch = Dispatch;
        Op.Group = Group;
        Op.ParameterSize = sizeof(T);
        std::memcpy(Op.Parameters.data(), &Parameters, sizeof(T));
        auto& P = Pipelines[Pipeline];
        Op.Set = Device.allocateDescriptorSets(vk::DescriptorSetAllocateInfo(Pool, 1, &P.SetLayout))[0];
        std::vector<vk::DescriptorImageInfo> Infos(P.Types.size());
        vk::DescriptorBufferInfo MeterInfo(MeterBuffer, 0, 16);
        vk::DescriptorBufferInfo PupilInfo(PupilBuffer, 0, VK_WHOLE_SIZE);
        vk::DescriptorBufferInfo HistogramInfo(MeterBuffer, 0, MeterStateBytes + MeterHistogramBytes);
        std::vector<vk::WriteDescriptorSet> Writes;
        auto Resource = Resources.begin();
        for (std::uint32_t I = 0; I < P.Types.size(); ++I)
        {
            if (P.Types[I] == StorageBuffer)
                Writes.emplace_back(Op.Set, I, 0, 1, StorageBuffer, nullptr,
                    Pipeline == DiffractionPipeline ? &PupilInfo : (Pipeline == 10 && I == 2 ? &HistogramInfo : &MeterInfo));
            else
            {
                int Index = *Resource++;
                Infos[I] = vk::DescriptorImageInfo(Pipeline >= 8 ? CameraSampler : Sampler,
                    Images[Index].View, vk::ImageLayout::eGeneral);
                Writes.emplace_back(Op.Set, I, 0, 1, P.Types[I], &Infos[I]);
            }
        }
        Device.updateDescriptorSets(Writes, {});
        return Op;
    }

    void SetExternalScene(FOperation& Op, vk::ImageView Scene, int Binding = 0)
    {
        vk::DescriptorImageInfo Info(Sampler, Scene, vk::ImageLayout::eShaderReadOnlyOptimal);
        Device.updateDescriptorSets(vk::WriteDescriptorSet(Op.Set, Binding, 0, 1, Sampled, &Info), {});
    }

    void Resize(vk::Extent2D NewSize, vk::ImageView Scene)
    {
        ReleaseImages(); // 宿主已等待相关帧完成，描述符在使用期间始终不变。
        Size = NewSize;
        float Scale = 480.0f / float(std::max(Size.width, Size.height));
        CoreSize = {std::max(2, int(std::round(Size.width * Scale / 2.0f)) * 2),
                    std::max(2, int(std::round(Size.height * Scale / 2.0f)) * 2)};
        HaloSize = {std::max(1, CoreSize[0] / 2), std::max(1, CoreSize[1] / 2)};
        std::array PoolSizes{vk::DescriptorPoolSize(Sampled, 512), vk::DescriptorPoolSize(Storage, 256),
            vk::DescriptorPoolSize(StorageBuffer, 64)};
        Pool = Device.createDescriptorPool(vk::DescriptorPoolCreateInfo({}, 256).setPoolSizes(PoolSizes));
        auto Complex = [&](int Layers = 3, int Length = SpectrumSize) {
            return AddImage(vk::Format::eR32G32Sfloat, {Length, Length}, Layers, true);
        };
        int Fine = AddImage(vk::Format::eR32G32B32A32Sfloat, CoreSize);
        int Coarse = AddImage(vk::Format::eR32G32B32A32Sfloat, HaloSize);
        int Ping = Complex(), Scratch = Complex(), Source = Complex(), Accumulated = Complex();
        int Core = Complex(), Halo = Complex(3, HaloSpectrumSize);
        Output = AddImage(vk::Format::eR32G32B32A32Sfloat, {int(Size.width), int(Size.height)});
        auto Grid = [](std::array<int, 2> S) {
            return std::array<std::uint32_t, 3>{std::uint32_t((S[0] + 7) / 8), std::uint32_t((S[1] + 7) / 8), 1};
        };
        auto Fft = [&](std::vector<FOperation>& List, int Input, int Target, int Inverse, int Layers, int Group,
            int Length = SpectrumSize, bool Real = false, std::array<int, 4> Support = {}) {
            FFftParameters P{{Length, Length}, Real ? (Inverse ? 4 : 2) : Inverse, Layers, Support};
            auto FirstRows = std::uint32_t(Real && Inverse ? Length / 2 + 1 : Support[3] ? Support[3] : Length);
            auto SecondRows = std::uint32_t(Real && !Inverse ? Length / 2 + 1 : Support[3] ? Support[3] : Length);
            List.push_back(MakeOperation(Real ? RealFftPipelines[Length == SpectrumSize ? 0 : 1][P.Inverse - 2] : 4,
                {Input, Scratch}, {FirstRows, std::uint32_t(Layers), 1}, P, Group));
            if (Real) P.Inverse = Inverse ? 5 : 3;
            List.push_back(MakeOperation(Real ? RealFftPipelines[Length == SpectrumSize ? 0 : 1][P.Inverse - 2] : 4,
                {Scratch, Target}, {SecondRows, std::uint32_t(Layers), 1}, P, Group));
        };
        std::vector<int> Kernels;
        for (const auto& Profile : kLensProfiles)
        {
            int Length = Profile.Mode == 0 ? SpectrumSize : HaloSpectrumSize;
            int Kernel;
            if (Profile.Mode == 0 && DiffractionSpectrum.Image)
            {
                Kernel = int(Images.size());
                Images.push_back(DiffractionSpectrum);
            }
            else
            {
                Kernel = Complex(Profile.Layers, Length);
                if (Profile.Mode == 0)
                {
                    Images[Kernel].Persistent = true;
                    DiffractionSpectrum = Images[Kernel];
                }
            }
            Kernels.push_back(Kernel);
            FBakeParameters P{float(Profile.Mode == 0 ? CoreSize[0] : HaloSize[0]),
                Profile.Mode, Profile.Amplitude, Profile.Zoom, Profile.Ring, Profile.Layers};
            P.SpectrumLength = Length;
            if (Profile.Mode == 0)
            {
                if (!PupilBuffer)
                {
                    Pupil = LoadDiffractionPupil(SpectrumSize);
                    const vk::DeviceSize Bytes = Pupil.Power.size()*sizeof(float);
                    vk::BufferCreateInfo Create({},Bytes,vk::BufferUsageFlagBits::eStorageBuffer);
                    VmaAllocationCreateInfo Allocate{};
                    Allocate.usage = VMA_MEMORY_USAGE_AUTO;
                    Allocate.flags = VMA_ALLOCATION_CREATE_HOST_ACCESS_SEQUENTIAL_WRITE_BIT | VMA_ALLOCATION_CREATE_MAPPED_BIT;
                    VmaAllocationInfo Info{};
                    VkBuffer Buffer;
                    if (vmaCreateBuffer(Allocator,reinterpret_cast<const VkBufferCreateInfo*>(&Create),
                        &Allocate,&Buffer,&PupilAllocation,&Info)!=VK_SUCCESS)
                        throw std::runtime_error("Cannot allocate optical pupil power buffer");
                    PupilBuffer=Buffer;
                    auto* Power=static_cast<float*>(Info.pMappedData);
                    const double Scale=1.0/Pupil.Power.front();
                    std::transform(Pupil.Power.begin(),Pupil.Power.end(),Power,[Scale](double V){return float(V*Scale);});
                    vmaFlushAllocation(Allocator,PupilAllocation,0,Bytes);
                    std::vector<double>().swap(Pupil.Power);
                    DiffractionKey={0.000032,550.0,2.0*std::tan(0.5*1.0471975512)/CoreSize[1]};
                }
                DiffractionInitialization.push_back(MakeOperation(DiffractionPipeline,{Ping},
                    {SpectrumSize/8,SpectrumSize/8,3},0.0f));
                Fft(DiffractionInitialization, Ping, Kernel, 0, Profile.Layers, 0, Length);
                continue;
            }
            else Initialization.push_back(MakeOperation(5, {Ping}, {std::uint32_t(Length / 8), std::uint32_t(Length / 8), 1}, P));
            Fft(Initialization, Ping, Kernel, 0, Profile.Layers, 0, Length);
        }
        // 缩小对源像素解析积分帐篷核，不提取亮区、不依赖曝光或亮像素个数。
        Operations.push_back(MakeOperation(0, {Output, Fine}, Grid(CoreSize), 0));
        SetExternalScene(Operations.back(), Scene);
        Operations.push_back(MakeOperation(0, {Fine, Coarse}, Grid(HaloSize), 0, 4));
        auto TransformSource = [&](int Input, FPrepareParameters P, int Group) {
            for (int axis = 0; axis < 2; ++axis)
            {
                int first = -P.Canvas[axis] / 2;
                int last = first + P.Canvas[axis] - 1;
                float a = P.SourceScale * first, b = P.SourceScale * last;
                int lower = std::max(-P.Padded[axis] / 2, int(std::floor(std::min(a, b))));
                int upper = std::min(P.Padded[axis] / 2, int(std::ceil(std::max(a, b))) + 1);
                P.Support[axis] = lower;
                P.Support[axis + 2] = upper - lower;
            }
            Operations.push_back(MakeOperation(2, {Input, Ping},
                Grid({P.Support[2], P.Support[3]}), P, Group));
            Fft(Operations, Ping, Source, 0, 3, Group, P.Padded[0], true, P.Support);
        };
        TransformSource(Fine, FPrepareParameters{CoreSize}, 1);
        auto Affine = [&](int Index, bool Clear) {
            const auto& Profile = kLensProfiles[Index];
            FAffineParameters P;
            P.Size = Index == 0 ? std::array{SpectrumSize, SpectrumSize} : std::array{HaloSpectrumSize, HaloSpectrumSize};
            for (int c = 0; c < 3; ++c) P.Tint[c] = Profile.Weight * Profile.Tint[c];
            P.Size[0] = P.Size[0] / 2 + 1;
            P.Clear = Clear;
            P.Scalar = Profile.Mode == 0 ? -1 : int(Profile.Layers == 1);
            auto Op = MakeOperation(6, {Source, Kernels[Index], Accumulated},
                {std::uint32_t((P.Size[0] + 7) / 8), std::uint32_t(P.Size[1] / 8), 3}, P, Profile.Group);
            Op.ScaledTint = Profile.Group != 1;
            Operations.push_back(Op);
        };
        Affine(0, true);
        // Composite samples through a bilinear footprint at the edge of the finite sensor.
        auto SensorSupport = [](std::array<int, 2> Sensor, int length) {
            std::array<int, 4> support{};
            for (int axis = 0; axis < 2; ++axis)
            {
                int center = Sensor[axis] / 2;
                support[axis] = std::max(-length / 2, -center - 1);
                support[axis + 2] = std::min(length / 2, Sensor[axis] - center + 1) - support[axis];
            }
            return support;
        };
        Fft(Operations, Accumulated, Core, 1, 3, 1, SpectrumSize, true, SensorSupport(CoreSize, SpectrumSize));
        // 首个活动分量覆盖当前半频谱，光环和鬼影合用一次逆变换。
        // 非整数中心映射先以非负权重搬移通量，再作普通卷积，避免频谱缩放的振铃。
        // 512 填充覆盖光环支持域；画外鬼影源可裁掉，不应折回 FFT 周期边界。
        for (int i = 1; i < int(Kernels.size()); ++i)
        {
            const auto& Profile = kLensProfiles[i];
            int Weight = i < 3 ? 0 : i == 3 ? 2 : 1;
            TransformSource(Coarse,
                FPrepareParameters{HaloSize, {HaloSpectrumSize, HaloSpectrumSize}, Weight, 1.0f, Profile.Scale}, Profile.Group);
            Affine(i, false);
        }
        Fft(Operations, Accumulated, Halo, 1, 3, 4, HaloSpectrumSize, true,
            SensorSupport(HaloSize, HaloSpectrumSize));
        Composite = int(Operations.size());
        Operations.push_back(MakeOperation(7, {Output, Core, Halo, Output},
            Grid({int(Size.width), int(Size.height)}), FCompositeParameters{CoreSize, HaloSize, 1, 0, 0}));
        SetExternalScene(Operations.back(), Scene);
        MeterOperation = MakeOperation(10, {Output}, {1, 1, 1}, FCameraMeterParameters{});
        SetExternalScene(MeterOperation, Scene);
        std::array<int, 7> Levels;
        auto LevelSize = std::array{int(Size.width), int(Size.height)};
        int Previous = Output;
        struct FFilter { int Mode; float ExposureEV; };
        for (int I = 0; I < 7; ++I)
        {
            LevelSize = {std::max(1, (LevelSize[0]+1)/2), std::max(1, (LevelSize[1]+1)/2)};
            Levels[I] = AddImage(vk::Format::eR32G32B32A32Sfloat, LevelSize);
            CameraFilters[I].push_back(MakeOperation(8, {Previous, Levels[I]}, Grid(LevelSize), FFilter{I == 0 ? 0 : 1, 0}));
            Previous = Levels[I];
        }
        LocalSize = {std::max(1, (int(Size.width) + 7) / 8), std::max(1, (int(Size.height) + 7) / 8)};
        LocalPrevious = AddImage(vk::Format::eR32G32B32A32Sfloat, LocalSize);
        LocalCurrent = AddImage(vk::Format::eR32G32B32A32Sfloat, LocalSize);
        CameraFilters[6].push_back(MakeOperation(11, {Output, Levels[2], Levels[3], Levels[4], Levels[5],
            LocalPrevious, LocalCurrent}, Grid(LocalSize), FCameraSettings{}, 2));
        std::array<int, 8> Art;
        LevelSize = {int(Size.width), int(Size.height)};
        Previous = Output;
        for (int I = 0; I < 8; ++I)
        {
            LevelSize = {std::max(1, (LevelSize[0]+1)/2), std::max(1, (LevelSize[1]+1)/2)};
            int Down = AddImage(vk::Format::eR32G32B32A32Sfloat, LevelSize);
            int Temp = AddImage(vk::Format::eR32G32B32A32Sfloat, LevelSize);
            Art[I] = AddImage(vk::Format::eR32G32B32A32Sfloat, LevelSize);
            CameraFilters[I].push_back(MakeOperation(8, {Previous, Down}, Grid(LevelSize), FFilter{I == 0 ? 2 : 1, 0}, 1));
            CameraFilters[I + 1].push_back(MakeOperation(8, {Down, Temp}, Grid(LevelSize), FFilter{3, 0}, 1));
            CameraFilters[I + 2].push_back(MakeOperation(8, {Temp, Art[I]}, Grid(LevelSize), FFilter{4, 0}, 1));
            Previous = Down;
        }
        CameraOutput = AddImage(vk::Format::eR32G32B32A32Sfloat, {int(Size.width), int(Size.height)});
        auto FullGrid = Grid({int(Size.width), int(Size.height)});
        DemoBloom[0] = MakeOperation(DemoPipeline, {Output, Output}, FullGrid, 0);
        SetExternalScene(DemoBloom[0], Scene);
        DemoBloom[1] = MakeOperation(DemoPipeline, {Output, CameraOutput}, FullGrid, 1);
        DemoBloom[2] = MakeOperation(DemoPipeline, {CameraOutput, Output}, FullGrid, 2);
        CameraInputs[0] = Output;
        for (int I = 0; I < 7; ++I) CameraInputs[I + 1] = Levels[I];
        for (int I = 0; I < 8; ++I) CameraInputs[I + 8] = Art[I];
        CurveOperation = MakeOperation(9, {Output, Levels[0], Levels[1], Levels[2], Levels[3],
            Levels[4], Levels[5], Levels[6], Art[0], Art[1], Art[2], Art[3], Art[4], Art[5], Art[6], Art[7], CameraOutput, LocalCurrent, Output}, Grid({int(Size.width), int(Size.height)}), FLuminanceCurve::FGpu{});
        SetExternalScene(CurveOperation, Scene, 19);
        // 两套固定描述符只选择输入，运行中不改写正在使用的 descriptor。
        PreMappedResample = MakeOperation(0, {CameraOutput, Fine}, Grid(CoreSize), 0);
        PreMappedComposite = MakeOperation(7, {CameraOutput, Core, Halo, Output},
            Grid({int(Size.width), int(Size.height)}), FCompositeParameters{CoreSize, HaloSize, 1, 0, 0});
    }

    float DirectTransmission = 1.0f;

    void Clear(vk::CommandBuffer Commands, int Index)
    {
        const auto& Image = Images[Index];
        ComputeBarrier(Commands);
        Commands.clearColorImage(Image.Image, vk::ImageLayout::eGeneral, vk::ClearColorValue(std::array<float, 4>{}),
            vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor, 0, 1, 0, Image.Layers));
        ComputeBarrier(Commands);
    }

    void RecordDispatch(vk::CommandBuffer Commands, const FOperation& Op, float Gain = 1.0f, bool FirstContribution = false)
    {
        const auto& Pipeline = Pipelines[Op.Pipeline];
        Commands.bindPipeline(vk::PipelineBindPoint::eCompute, Pipeline.Pipeline);
        Commands.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Pipeline.Layout, 0, Op.Set, {});
        auto Parameters = Op.Parameters;
        if (Op.ScaledTint)
        {
            FAffineParameters P;
            std::memcpy(&P, Parameters.data(), sizeof(P));
            for (int c = 0; c < 3; ++c) P.Tint[c] *= Gain;
            P.Clear = FirstContribution;
            std::memcpy(Parameters.data(), &P, sizeof(P));
        }
        Commands.pushConstants(Pipeline.Layout, vk::ShaderStageFlagBits::eCompute, 0, Op.ParameterSize, Parameters.data());
        Commands.dispatch(Op.Dispatch[0], Op.Dispatch[1], Op.Dispatch[2]);
    }

    void Dispatch(vk::CommandBuffer Commands, const FOperation& Op, float Gain = 1.0f, bool FirstContribution = false)
    {
        RecordDispatch(Commands, Op, Gain, FirstContribution);
        ComputeBarrier(Commands);
    }

    void PrepareLayouts(vk::CommandBuffer Commands)
    {
        if (!LayoutsReady)
        {
            for (const auto& Image : Images)
            {
                if (Image.Persistent && DiffractionReady) continue;
                vk::ImageMemoryBarrier2 Barrier(vk::PipelineStageFlagBits2::eTopOfPipe, {},
                    vk::PipelineStageFlagBits2::eAllCommands, vk::AccessFlagBits2::eMemoryWrite,
                    vk::ImageLayout::eUndefined, vk::ImageLayout::eGeneral,
                    vk::QueueFamilyIgnored, vk::QueueFamilyIgnored, Image.Image,
                    vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor, 0, 1, 0, Image.Layers));
                Commands.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Barrier));
            }
            LayoutsReady = true;
        }
    }

    void InitializeResources(vk::CommandBuffer Commands)
    {
        PrepareLayouts(Commands);
        if (!Initialized)
        {
            for (int i = 0; i < int(Images.size()); ++i)
                if (!(Images[i].Persistent && DiffractionReady)) Clear(Commands, i);
            for (const auto& Op : Initialization) Dispatch(Commands, Op);
            Initialized = true;
        }
        if (!DiffractionReady)
        {
            float Scale=float(DiffractionKey[2]*Pupil.Size*DiffractionKey[0]
                /(Pupil.Samples*DiffractionKey[1]*1e-9));
            std::memcpy(DiffractionInitialization.front().Parameters.data(),&Scale,sizeof(Scale));
            ComputeBarrier(Commands);
            for (const auto& Op : DiffractionInitialization) Dispatch(Commands, Op);
            DiffractionReady = true;
        }
    }

    void Record(vk::CommandBuffer Commands, float HaloStrength, const FSettings& Settings, bool PreMapped)
    {
        InitializeResources(Commands);
        float Core = Settings.Enabled ? std::clamp(Settings.Diffraction, 0.0f, 0.25f) : 0.0f;
        float Halo = Settings.Enabled ? std::clamp(HaloStrength, 0.0f, 0.5f) : 0.0f;
        float Ghost = Settings.Enabled ? std::clamp(Settings.Ghosts, 0.0f, 0.25f) : 0.0f;
        bool Enabled = Core + Halo + Ghost > 0.0f;
        std::array<float, 5> Gains{1, Core, Halo, Ghost, Halo + Ghost};
        if (Enabled)
        {
            bool HaloStarted = false;
            for (int i = 0; i < Composite; ++i)
            {
                const auto& Op = PreMapped && i == 0 ? PreMappedResample : Operations[i];
                if (Gains[Op.Group] <= 0.0f) continue;
                Dispatch(Commands, Op, Gains[Op.Group], Op.ScaledTint && !HaloStarted);
                HaloStarted = HaloStarted || Op.ScaledTint;
            }
        }
        auto Op = PreMapped ? PreMappedComposite : Operations[Composite];
        FCompositeParameters P{CoreSize, HaloSize, 1.0f - Core - Halo - Ghost, Core,
            (Enabled ? 1 : 0) | (Halo + Ghost > 0.0f ? 2 : 0),
            Settings.Enabled ? float(Pupil.Transmission) : 1.0f};
        DirectTransmission = P.DirectGain * P.Transmission;
        std::memcpy(Op.Parameters.data(), &P, sizeof(P));
        Dispatch(Commands, Op);
    }
};

FLensOptics::FLensOptics(vk::Device Device, VmaAllocator Allocator, const std::filesystem::path& Directory, vk::PipelineCache Cache)
    : _Impl(std::make_unique<FImplementation>(Device, Allocator, Directory, Cache)) {}
FLensOptics::~FLensOptics() = default;
void FLensOptics::Resize(vk::Extent2D Size, vk::ImageView SceneView) { _Impl->Resize(Size, SceneView); }
void FLensOptics::ConfigureDiffraction(const FSettings& Settings, float VerticalFovRadians)
{
    double Angle = 2.0 * std::tan(0.5 * std::clamp(double(VerticalFovRadians), 0.001, 3.0)) / _Impl->CoreSize[1];
    std::array<double, 3> Key{std::max(double(Settings.ApertureDiameterMeters), 1e-7),
        std::clamp(double(Settings.WavelengthNanometers), 100.0, 2000.0), Angle};
    if (Key == _Impl->DiffractionKey) return;
    // Each submitted command buffer captures its own pupil sampling scale.
    _Impl->DiffractionKey = Key;
    _Impl->DiffractionReady = false;
}
float FLensOptics::GetPupilTransmission() const { return float(_Impl->Pupil.Transmission); }
void FLensOptics::Record(vk::CommandBuffer Commands, float HaloStrength, const FSettings& Settings, bool PreMapped)
{
    _Impl->Record(Commands, HaloStrength, Settings, PreMapped);
}
void FLensOptics::RecordDemoBloom(vk::CommandBuffer Commands)
{
    _Impl->PrepareLayouts(Commands);
    ComputeBarrier(Commands);
    for (const auto& Pass : _Impl->DemoBloom) _Impl->Dispatch(Commands, Pass);
}

void FLensOptics::RecordLuminanceCurve(vk::CommandBuffer Commands, const FLuminanceCurve& Curve)
{
    _Impl->InitializeResources(Commands);
    auto Op = _Impl->CurveOperation;
    auto Parameters = Curve.Prepare();
    std::memcpy(Op.Parameters.data(), &Parameters, sizeof(Parameters));
    _Impl->Dispatch(Commands, Op);
}
float FLensOptics::GetDirectTransmission() const { return _Impl->DirectTransmission; }

void FLensOptics::RecordCamera(vk::CommandBuffer Commands, const FCameraSettings& InputSettings)
{
    auto Settings = InputSettings;
    Settings.DirectTransmission = _Impl->DirectTransmission;
    if (!_Impl->MeterInitialized)
    {
        Commands.fillBuffer(_Impl->MeterBuffer, 0, 16, 0);
        ComputeBarrier(Commands);
        _Impl->MeterInitialized = true;
    }
    ComputeBarrier(Commands);
    auto Meter = _Impl->MeterOperation;
    FCameraMeterParameters MeterParameters{Settings, 0};
    bool NeedsHistogram = Settings.MeteringMode != 0
        || (Settings.HdrMode == 2 && (Settings.SensorEnabled == 0 || Settings.SensorMode != 0));
    if (NeedsHistogram)
    {
        Commands.fillBuffer(_Impl->MeterBuffer, MeterStateBytes, MeterHistogramBytes, 0);
        ComputeBarrier(Commands);
        std::memcpy(Meter.Parameters.data(), &MeterParameters, sizeof(MeterParameters));
        Meter.Dispatch = {(_Impl->Size.width * _Impl->Size.height + 1023u) / 1024u, 1, 1};
        _Impl->Dispatch(Commands, Meter);
    }
    MeterParameters.Pass = 1;
    std::memcpy(Meter.Parameters.data(), &MeterParameters, sizeof(MeterParameters));
    Meter.Dispatch = {1, 1, 1};
    _Impl->Dispatch(Commands, Meter);
    bool Local = Settings.HdrMode == 2 && (Settings.SensorEnabled == 0 || Settings.SensorMode != 0);
    // Level i downsamples its predecessor. Its horizontal and vertical Gaussian
    // filters can run alongside the next two levels of both image pyramids.
    for (const auto& Level : _Impl->CameraFilters)
    {
        bool Written = false;
        for (const auto& Filter : Level)
        {
            if (Filter.Group == 0 && !Local && Settings.Glow == 0.0f) continue;
            if (Filter.Group == 1 && Settings.ArtisticBloom == 0.0f) continue;
            if (Filter.Group == 2)
            {
                if (!Local) continue;
                auto Temporal = Filter;
                std::memcpy(Temporal.Parameters.data(), &Settings, sizeof(Settings));
                _Impl->RecordDispatch(Commands, Temporal);
            }
            else _Impl->RecordDispatch(Commands, Filter);
            Written = true;
        }
        if (Written) ComputeBarrier(Commands);
    }
    if (Local)
    {
        vk::ImageCopy Copy;
        Copy.setSrcSubresource(vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1))
            .setDstSubresource(Copy.srcSubresource)
            .setExtent(vk::Extent3D(_Impl->LocalSize[0], _Impl->LocalSize[1], 1));
        Commands.copyImage(_Impl->Images[_Impl->LocalCurrent].Image, vk::ImageLayout::eGeneral,
            _Impl->Images[_Impl->LocalPrevious].Image, vk::ImageLayout::eGeneral, Copy);
        ComputeBarrier(Commands);
    }
}
vk::ImageView FLensOptics::GetCameraOutputView() const { return _Impl->Images[_Impl->CameraOutput].View; }
std::array<vk::ImageView, 16> FLensOptics::GetCameraInputViews() const
{
    std::array<vk::ImageView, 16> Views;
    for (int I = 0; I < 16; ++I) Views[I] = _Impl->Images[_Impl->CameraInputs[I]].View;
    return Views;
}
vk::Sampler FLensOptics::GetCameraSampler() const { return _Impl->CameraSampler; }
vk::Buffer FLensOptics::GetMeterBuffer() const { return _Impl->MeterBuffer; }
vk::ImageView FLensOptics::GetCameraHistoryView() const { return _Impl->Images[_Impl->LocalCurrent].View; }
vk::Image FLensOptics::GetCameraOutputImage() const { return _Impl->Images[_Impl->CameraOutput].Image; }
vk::ImageView FLensOptics::GetOutputView() const { return _Impl->Images[_Impl->Output].View; }
vk::Image FLensOptics::GetOutputImage() const { return _Impl->Images[_Impl->Output].Image; }
}

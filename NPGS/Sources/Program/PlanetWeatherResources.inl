void FBlackHoleRenderer::RecordPlanetWeather(vk::CommandBuffer CommandBuffer)
{
    constexpr std::uint32_t FaceSize=World::PlanetWeatherFaceSize;
    auto Required=std::max<std::size_t>(1,_CatalogFrame.PlanetCandidates.size());
    if (!_PlanetWeatherAtlas || Required > _PlanetWeatherAtlas->Capacity
        || _PlanetWeatherAtlas->Capacity > 4 * Required)
    {
        auto MaximumExtent=_VulkanContext->GetPhysicalDeviceProperties().limits.maxImageDimension3D;
        auto Columns=std::min(std::uint32_t(std::ceil(std::sqrt(double(Required)))),MaximumExtent/(3*FaceSize));
        if (Columns==0u) throw std::length_error("Planet weather face exceeds device image extent");
        auto Rows=std::uint32_t((Required+Columns-1)/Columns);
        vk::Extent3D Extent(3*FaceSize*Columns,World::PlanetWeatherRows*Rows,4);
        if (std::max(Extent.width,Extent.height)>MaximumExtent)
            throw std::length_error("Planet weather atlas exceeds device image extent");
        VmaAllocationCreateInfo Allocation{};
        Allocation.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        constexpr auto Format=vk::Format::eR16G16B16A16Sfloat;
        vk::ImageCreateInfo Info({},vk::ImageType::e3D,Format,Extent,1,1,vk::SampleCountFlagBits::e1,
            vk::ImageTiling::eOptimal,vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled
                | vk::ImageUsageFlagBits::eTransferDst);
        auto Image=std::make_unique<Grt::FVulkanImage>(Allocation,Info);
        vk::ImageSubresourceRange Range(vk::ImageAspectFlagBits::eColor,0,1,0,1);
        auto View=std::make_unique<Grt::FVulkanImageView>(*Image,vk::ImageViewType::e3D,Format,vk::ComponentMapping{},Range);
        vk::ImageMemoryBarrier2 Initialize(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**Image,Range);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Initialize));
        CommandBuffer.clearColorImage(**Image,vk::ImageLayout::eGeneral,vk::ClearColorValue(std::array<float,4>{}),Range);
        auto Atlas = std::make_shared<FPlanetWeatherAtlas>();
        Atlas->Image = std::move(Image);
        Atlas->View = std::move(View);
        Atlas->Capacity = std::size_t(Columns) * Rows;
        _PlanetWeatherAtlas = std::move(Atlas);
    }
    if (_PlanetWeatherBindings[CurrentFrame] != _PlanetWeatherAtlas)
    {
        // Only this frame's fence has retired. Other descriptor sets keep
        // their previous image and view alive across a resize.
        const auto& View = _PlanetWeatherAtlas->View;
        auto Bind=[&](Art::FShader* Shader) {
            if (Shader->HasDescriptorBinding(0,64))
                Shader->WriteDynamicDescriptors(0,64,CurrentFrame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudFluxSampler,**View,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,65))
                Shader->WriteDynamicDescriptors(0,65,CurrentFrame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**View,vk::ImageLayout::eGeneral}});
        };
        for (auto* Shader:CatalogComputeShaders) Bind(Shader);
        for (auto* Shader:WorldTransportShaders) Bind(Shader);
        for (auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
            StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
        _PlanetWeatherBindings[CurrentFrame] = _PlanetWeatherAtlas;
    }
    auto& Stamp = _PlanetWeatherAtlas->Stamp;
    const auto& Candidates = _CatalogFrame.PlanetCandidates;
    if (Stamp.Revision == _CatalogFrame.Generation && Stamp.Candidates == Candidates
        && std::equal(Candidates.begin(), Candidates.end(), Stamp.Versions.begin(), Stamp.Versions.end(),
            [&](std::uint32_t Index, std::uint32_t Version) {
                return _CatalogFrame.Planets->Versions[Index] == Version;
            })) return;

    std::vector<std::uint32_t> Versions;
    Versions.reserve(Candidates.size());
    for (auto Index : Candidates) Versions.push_back(_CatalogFrame.Planets->Versions[Index]);
    // All weather writers and consumers submit on the graphics queue. This
    // dependency includes reads of the same atlas by earlier submissions.
    vk::MemoryBarrier2 Before(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Before));
    unsigned Timing = 2 + 2 * unsigned(WorldTimingPasses[CurrentFrame].size());
    bool Timed = _WorldTimingPool && Timing + 1 < WorldTimingStride;
    bool Dispatched = false;
    auto Layout = PipelineManager->GetPipelineLayout("PlanetWeatherPipeline");
    for (std::size_t Slot=0;Slot<Candidates.size();++Slot)
    {
        auto Index=Candidates[Slot];
        if (Stamp.Revision==_CatalogFrame.Generation && Slot<Stamp.Candidates.size()
            && Stamp.Candidates[Slot]==Index && Stamp.Versions[Slot]==Versions[Slot]) continue;
        if (_CatalogFrame.Planets->Entries[Index].State.w==0u) continue;
        if (!Dispatched)
        {
            if (Timed)
            {
                CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
                    _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing);
                WorldTimingPasses[CurrentFrame].push_back(WeatherTiming);
            }
            CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute, PipelineManager->GetPipeline("PlanetWeatherPipeline"));
            CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute, Layout, 0,
                CatalogComputeShaders[28]->GetDescriptorSets(CurrentFrame), {});
            Dispatched = true;
        }
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Index),&Index);
        CommandBuffer.dispatch((FaceSize+7)/8,(FaceSize+7)/8,24);
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eTransfer,
        vk::AccessFlagBits2::eShaderWrite | vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
    if (Timed && Dispatched) CommandBuffer.writeTimestamp2(vk::PipelineStageFlagBits2::eAllCommands,
        _WorldTimingPool, WorldTimingStride * CurrentFrame + Timing + 1);
    Stamp = {_CatalogFrame.Generation, 0.0f, Candidates, std::move(Versions)};
}

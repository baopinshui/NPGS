void FBlackHoleRenderer::RecordPlanetCloudShadows(vk::CommandBuffer CommandBuffer)
{
    constexpr std::uint32_t Sources=World::PlanetAnalyticCapacity, Layers=4, Nodes=37, Face=34;
    if (PlanetCloudShadowRequests.empty())
    {
        PlanetCloudShadowRequests.resize(Config::Graphics::kMaxFrameInFlight);
        PlanetCloudShadowStates.resize(Config::Graphics::kMaxFrameInFlight);
        PlanetCloudShadowSamples.resize(Config::Graphics::kMaxFrameInFlight);
    }
    auto Count=std::uint32_t(_CatalogFrame.PlanetCandidates.size())*Sources*Layers;
    std::uint32_t ActivePlanets=0;
    for (auto Index:_CatalogFrame.PlanetCandidates)
        ActivePlanets+=_CatalogFrame.Planets->Entries[Index].State.w>0u;
    auto Required=ActivePlanets;
    auto& Capacity=_PlanetShadowCapacity[CurrentFrame];
    bool ImageReset=!PlanetCloudShadowImages[CurrentFrame] || Required>Capacity || Capacity>4u*Required;
    if(ImageReset)
    {
        auto Columns=std::max(1u,std::uint32_t(std::ceil(std::sqrt(double(Required)))));
        auto Rows=std::max(1u,(Required+Columns-1u)/Columns);
        vk::Extent3D Extent=Required>0 ? vk::Extent3D(3u*Face*Columns,2u*Face*Rows,Sources*Nodes)
            : vk::Extent3D(1,1,1);
        VmaAllocationCreateInfo Allocation{};
        Allocation.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
        constexpr auto Format=vk::Format::eR32G32B32A32Sfloat;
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
        CommandBuffer.clearColorImage(**Image,vk::ImageLayout::eGeneral,
            vk::ClearColorValue(std::array<float,4>{1,1,1,1}),Range);
        auto Bind=[&](Art::FShader* Shader) {
            if(Shader->HasDescriptorBinding(0,68))
                Shader->WriteDynamicDescriptors(0,68,CurrentFrame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudFluxSampler,**View,vk::ImageLayout::eGeneral}});
            if(Shader->HasDescriptorBinding(0,69))
                Shader->WriteDynamicDescriptors(0,69,CurrentFrame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**View,vk::ImageLayout::eGeneral}});
        };
        for(auto* Shader:CatalogComputeShaders) Bind(Shader);
        for(auto* Shader:WorldTransportShaders) Bind(Shader);
        for(auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
            StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
        PlanetCloudShadowViews[CurrentFrame]=std::move(View);
        PlanetCloudShadowImages[CurrentFrame]=std::move(Image);
        Capacity=Required>0 ? std::size_t(Columns)*Rows : 0u;
    }
    std::vector<glm::uvec4> Requests(2u*std::max(Count,1u));
    std::vector<std::uint32_t> Active;
    std::uint32_t Slot=0;
    for (std::uint32_t Receiver=0;Receiver<_CatalogFrame.PlanetCandidates.size();++Receiver)
    {
        auto Index=_CatalogFrame.PlanetCandidates[Receiver];
        bool Cloudy=_CatalogFrame.Planets->Entries[Index].State.w>0u;
        for (std::uint32_t Source=0;Source<Sources;++Source)
            for (std::uint32_t Layer=0;Layer<Layers;++Layer)
            {
                auto Map=(Receiver*Sources+Source)*Layers+Layer;
                Requests[2u*Map]=glm::uvec4(Index,Layer,Source,_CatalogFrame.Planets->Versions[Index]);
                if (!Cloudy || Layer!=0u) continue;
                Requests[2u*Map+1u]=glm::uvec4(0u,Face,Slot,Nodes);
                Active.push_back(Map);
            }
        if(Cloudy) ++Slot;
    }
    EnsureCatalogBuffer(60,Requests.size()*sizeof(glm::uvec4),PlanetCloudShadowRequests);
    bool Reset=EnsureCatalogBuffer(61,std::max(Count,1u)*64u,PlanetCloudShadowStates,
        vk::BufferUsageFlagBits::eIndirectBuffer);
    Reset=Reset || ImageReset || _PlanetShadowLayouts[CurrentFrame]!=Requests
        || _PlanetShadowGenerations[CurrentFrame]!=_CatalogFrame.Generation;
    if (Reset)
    {
        PlanetCloudShadowRequests[CurrentFrame]->CopyData(0,0,Requests.size()*sizeof(glm::uvec4),Requests.data());
        CommandBuffer.fillBuffer(*PlanetCloudShadowStates[CurrentFrame]->GetBuffer(),0,std::max(Count,1u)*64u,0);
        _PlanetShadowLayouts[CurrentFrame]=std::move(Requests);
        _PlanetShadowGenerations[CurrentFrame]=_CatalogFrame.Generation;
    }
    vk::MemoryBarrier2 Before(vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eMemoryRead | vk::AccessFlagBits2::eMemoryWrite,
        vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eShaderWrite);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Before));
    if (Count>0)
    {
        auto Layout=PipelineManager->GetPipelineLayout("PlanetCloudShadowPreparePipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetCloudShadowPreparePipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[29]->GetDescriptorSets(CurrentFrame),{});
        // The count is a multiple of 64. The top bit only gates the local
        // volume of light-space transmittance, never the global shadow map.
        const std::uint32_t Args=Count|(_FrameWorldScene.PlanetVolumetricClouds==0 ? 0x80000000u : 0u);
        CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Args),&Args);
        CommandBuffer.dispatch((Count+63u)/64u,1,1);
        vk::MemoryBarrier2 Prepared(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
            vk::PipelineStageFlagBits2::eComputeShader | vk::PipelineStageFlagBits2::eDrawIndirect,
            vk::AccessFlagBits2::eShaderRead | vk::AccessFlagBits2::eIndirectCommandRead);
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Prepared));
        Layout=PipelineManager->GetPipelineLayout("PlanetCloudShadowPipeline");
        CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetCloudShadowPipeline"));
        CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
            CatalogComputeShaders[30]->GetDescriptorSets(CurrentFrame),{});
        for (auto Map:Active)
        {
            CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Map),&Map);
            CommandBuffer.dispatchIndirect(*PlanetCloudShadowStates[CurrentFrame]->GetBuffer(),64u*Map+48u);
        }
    }
    vk::MemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(Ready));
}

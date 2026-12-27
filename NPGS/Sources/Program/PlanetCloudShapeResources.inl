void FBlackHoleRenderer::CreatePlanetCloudShapeResources(vk::CommandBuffer CommandBuffer)
{
    PlanetLiquidMeanBuffer=MakeCatalogBuffer(sizeof(World::PlanetLiquidMeanTable),vk::BufferUsageFlagBits::eStorageBuffer);
    PlanetLiquidMeanBuffer->CopyData(0,0,sizeof(World::PlanetLiquidMeanTable),World::PlanetLiquidMeanTable.data());
    VmaAllocationCreateInfo Allocation{};
    Allocation.usage=VMA_MEMORY_USAGE_AUTO_PREFER_DEVICE;
    constexpr auto Format=vk::Format::eR16G16B16A16Sfloat;
    constexpr unsigned MipLevels=7;
    vk::ImageCreateInfo Info({},vk::ImageType::e3D,Format,vk::Extent3D(64,64,64),MipLevels,1,
        vk::SampleCountFlagBits::e1,vk::ImageTiling::eOptimal,
        vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled |
        vk::ImageUsageFlagBits::eTransferSrc | vk::ImageUsageFlagBits::eTransferDst);
    PlanetCloudShapeImage=std::make_unique<Grt::FVulkanImage>(Allocation,Info);
    vk::ImageSubresourceRange Range(vk::ImageAspectFlagBits::eColor,0,MipLevels,0,1);
    vk::ImageSubresourceRange BaseRange(vk::ImageAspectFlagBits::eColor,0,1,0,1);
    PlanetCloudShapeView=std::make_unique<Grt::FVulkanImageView>(*PlanetCloudShapeImage,
        vk::ImageViewType::e3D,Format,vk::ComponentMapping{},Range);
    PlanetCloudShapeStorageView=std::make_unique<Grt::FVulkanImageView>(*PlanetCloudShapeImage,
        vk::ImageViewType::e3D,Format,vk::ComponentMapping{},BaseRange);
    vk::SamplerCreateInfo Sampler({},vk::Filter::eLinear,vk::Filter::eLinear,
        vk::SamplerMipmapMode::eLinear,vk::SamplerAddressMode::eRepeat,
        vk::SamplerAddressMode::eRepeat,vk::SamplerAddressMode::eRepeat);
    Sampler.maxLod=float(MipLevels-1);
    PlanetCloudShapeSampler=std::make_unique<Grt::FVulkanSampler>(Sampler);
    vk::ImageCreateInfo OctaveInfo({},vk::ImageType::e3D,Format,vk::Extent3D(128,128,128),1,1,
        vk::SampleCountFlagBits::e1,vk::ImageTiling::eOptimal,
        vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled);
    PlanetCloudOctaveImage=std::make_unique<Grt::FVulkanImage>(Allocation,OctaveInfo);
    PlanetCloudOctaveView=std::make_unique<Grt::FVulkanImageView>(*PlanetCloudOctaveImage,
        vk::ImageViewType::e3D,Format,vk::ComponentMapping{},BaseRange);
    vk::ImageCreateInfo BillowInfo({},vk::ImageType::e3D,Format,vk::Extent3D(64,64,64),1,1,
        vk::SampleCountFlagBits::e1,vk::ImageTiling::eOptimal,
        vk::ImageUsageFlagBits::eStorage | vk::ImageUsageFlagBits::eSampled);
    PlanetCloudBillowImage=std::make_unique<Grt::FVulkanImage>(Allocation,BillowInfo);
    PlanetCloudBillowView=std::make_unique<Grt::FVulkanImageView>(*PlanetCloudBillowImage,
        vk::ImageViewType::e3D,Format,vk::ComponentMapping{},BaseRange);
    PlanetCloudBillowOctaveImage=std::make_unique<Grt::FVulkanImage>(Allocation,OctaveInfo);
    PlanetCloudBillowOctaveView=std::make_unique<Grt::FVulkanImageView>(*PlanetCloudBillowOctaveImage,
        vk::ImageViewType::e3D,Format,vk::ComponentMapping{},BaseRange);
    auto Bind=[&](Art::FShader* Shader) {
        for (unsigned Frame=0;Frame<Config::Graphics::kMaxFrameInFlight;++Frame)
        {
            if (Shader->HasDescriptorBinding(0,74))
                Shader->WriteDynamicDescriptors(0,74,Frame,vk::DescriptorType::eStorageBuffer,
                    std::vector<vk::DescriptorBufferInfo>{{*PlanetLiquidMeanBuffer->GetBuffer(),0,sizeof(World::PlanetLiquidMeanTable)}});
            if (Shader->HasDescriptorBinding(0,66))
                Shader->WriteDynamicDescriptors(0,66,Frame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudShapeSampler,**PlanetCloudShapeView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,67))
                Shader->WriteDynamicDescriptors(0,67,Frame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**PlanetCloudShapeStorageView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,70))
                Shader->WriteDynamicDescriptors(0,70,Frame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudShapeSampler,**PlanetCloudOctaveView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,71))
                Shader->WriteDynamicDescriptors(0,71,Frame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**PlanetCloudOctaveView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,72))
                Shader->WriteDynamicDescriptors(0,72,Frame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudShapeSampler,**PlanetCloudBillowView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,73))
                Shader->WriteDynamicDescriptors(0,73,Frame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**PlanetCloudBillowView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,75))
                Shader->WriteDynamicDescriptors(0,75,Frame,vk::DescriptorType::eCombinedImageSampler,
                    std::vector<vk::DescriptorImageInfo>{{**PlanetCloudShapeSampler,**PlanetCloudBillowOctaveView,vk::ImageLayout::eGeneral}});
            if (Shader->HasDescriptorBinding(0,76))
                Shader->WriteDynamicDescriptors(0,76,Frame,vk::DescriptorType::eStorageImage,
                    std::vector<vk::DescriptorImageInfo>{{{},**PlanetCloudBillowOctaveView,vk::ImageLayout::eGeneral}});
        }
    };
    for (auto* Shader:CatalogComputeShaders) Bind(Shader);
    for (auto* Shader:WorldTransportShaders) Bind(Shader);
    for (auto* Shader:{WorldFlatShader,WorldSurfaceShader,WorldFarShader,CatalogRasterShader,
        StarRasterShader,StarDepthShader,StarGateDepthShader}) Bind(Shader);
    std::array<vk::ImageMemoryBarrier2,5> Initialize={
        vk::ImageMemoryBarrier2(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,BaseRange),
        vk::ImageMemoryBarrier2(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderRead,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,
            vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor,1,MipLevels-1,0,1)),
        vk::ImageMemoryBarrier2(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudOctaveImage,BaseRange),
        vk::ImageMemoryBarrier2(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudBillowImage,BaseRange),
        vk::ImageMemoryBarrier2(vk::PipelineStageFlagBits2::eTopOfPipe,{},
            vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
            vk::ImageLayout::eUndefined,vk::ImageLayout::eGeneral,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudBillowOctaveImage,BaseRange)};
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Initialize));
}

void FBlackHoleRenderer::RecordPlanetCloudShape(vk::CommandBuffer CommandBuffer)
{
    if (_CloudShapeState == ECloudShapeState::Ready) return;
    // All statically referenced slots and layouts are valid before the first draw.
    // The catalog's first cloudy material requests the immutable noise fields.
    if (!PlanetCloudShapeImage) CreatePlanetCloudShapeResources(CommandBuffer);
    if (_CloudShapeState == ECloudShapeState::Unrequested) return;

    constexpr unsigned MipLevels=7;
    vk::ImageSubresourceRange Range(vk::ImageAspectFlagBits::eColor,0,MipLevels,0,1);
    vk::ImageSubresourceRange BaseRange(vk::ImageAspectFlagBits::eColor,0,1,0,1);
    auto Layout=PipelineManager->GetPipelineLayout("PlanetCloudShapePipeline");
    CommandBuffer.bindPipeline(vk::PipelineBindPoint::eCompute,PipelineManager->GetPipeline("PlanetCloudShapePipeline"));
    CommandBuffer.bindDescriptorSets(vk::PipelineBindPoint::eCompute,Layout,0,
        CatalogComputeShaders[31]->GetDescriptorSets(CurrentFrame),{});
    unsigned Mode=0;
    CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Mode),&Mode);
    CommandBuffer.dispatch(16,16,16);
    vk::ImageMemoryBarrier2 BaseReady(vk::PipelineStageFlagBits2::eComputeShader,vk::AccessFlagBits2::eShaderWrite,
        vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferRead,
        vk::ImageLayout::eGeneral,vk::ImageLayout::eTransferSrcOptimal,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,BaseRange);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(BaseReady));
    vk::ImageMemoryBarrier2 MipDestinations(vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderRead,vk::PipelineStageFlagBits2::eTransfer,
        vk::AccessFlagBits2::eTransferWrite,vk::ImageLayout::eGeneral,vk::ImageLayout::eTransferDstOptimal,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,
        vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor,1,MipLevels-1,0,1));
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(MipDestinations));
    // Build the shared shape hierarchy once. Explicit LOD zero preserves the
    // existing liquid field; cirrus filters its warped gradient bands by footprint.
    for(unsigned Mip=1;Mip<MipLevels;++Mip)
    {
        int SourceSide=64>>(Mip-1),DestinationSide=64>>Mip;
        vk::ImageBlit Region(vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor,Mip-1,0,1),
            {vk::Offset3D(),vk::Offset3D(SourceSide,SourceSide,SourceSide)},
            vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor,Mip,0,1),
            {vk::Offset3D(),vk::Offset3D(DestinationSide,DestinationSide,DestinationSide)});
        CommandBuffer.blitImage(**PlanetCloudShapeImage,vk::ImageLayout::eTransferSrcOptimal,
            **PlanetCloudShapeImage,vk::ImageLayout::eTransferDstOptimal,Region,vk::Filter::eLinear);
        vk::ImageMemoryBarrier2 Next(vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferWrite,
            vk::PipelineStageFlagBits2::eTransfer,vk::AccessFlagBits2::eTransferRead,
            vk::ImageLayout::eTransferDstOptimal,vk::ImageLayout::eTransferSrcOptimal,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,
            vk::ImageSubresourceRange(vk::ImageAspectFlagBits::eColor,Mip,1,0,1));
        CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Next));
    }
    vk::ImageMemoryBarrier2 Ready(vk::PipelineStageFlagBits2::eTransfer,
        vk::AccessFlagBits2::eTransferRead | vk::AccessFlagBits2::eTransferWrite,
        vk::PipelineStageFlagBits2::eAllCommands,vk::AccessFlagBits2::eShaderRead,
        vk::ImageLayout::eTransferSrcOptimal,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudShapeImage,Range);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(Ready));
    // Group three periodic octaves once; all planets and light paths share it.
    // Stars, camera motion and weather do not invalidate this shape resource.
    Mode=1;
    CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Mode),&Mode);
    CommandBuffer.dispatch(32,32,32);
    vk::ImageMemoryBarrier2 OctavesReady(vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderWrite,vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eShaderRead,vk::ImageLayout::eGeneral,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudOctaveImage,BaseRange);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(OctavesReady));
    Mode=2;
    CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Mode),&Mode);
    CommandBuffer.dispatch(16,16,16);
    vk::ImageMemoryBarrier2 BillowsReady(vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderWrite,vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eShaderRead,vk::ImageLayout::eGeneral,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudBillowImage,BaseRange);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(BillowsReady));
    Mode=3;
    CommandBuffer.pushConstants(Layout,vk::ShaderStageFlagBits::eCompute,0,sizeof(Mode),&Mode);
    CommandBuffer.dispatch(32,32,32);
    vk::ImageMemoryBarrier2 BillowOctavesReady(vk::PipelineStageFlagBits2::eComputeShader,
        vk::AccessFlagBits2::eShaderWrite,vk::PipelineStageFlagBits2::eAllCommands,
        vk::AccessFlagBits2::eShaderRead,vk::ImageLayout::eGeneral,vk::ImageLayout::eGeneral,
        VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,**PlanetCloudBillowOctaveImage,BaseRange);
    CommandBuffer.pipelineBarrier2(vk::DependencyInfo().setImageMemoryBarriers(BillowOctavesReady));
    _CloudShapeState = ECloudShapeState::Ready;
}

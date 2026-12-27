// 两套管线及描述符在初始化时一次建好。切换方法只改变下一帧录制使用的句柄。
void FBlackHoleRenderer::SelectSingleMethod(bool Separated)
{
    if (PrepassPipeline && CompositePipeline && _Separated == Separated) return;
    const char* Pre = Separated ? "SeparatedPrepass" : "BlackHolePrepass";
    const char* Composite = Separated ? "SeparatedComposite" : "BlackHoleComposite";
    auto PreName = std::string(Pre) + "Pipeline";
    auto CompositeName = std::string(Composite) + "Pipeline";
    PrepassShader = AssetManager->GetAsset<Art::FShader>(Pre);
    CompositeShader = AssetManager->GetAsset<Art::FShader>(Composite);
    PrepassPipeline = PipelineManager->GetPipeline(PreName);
    CompositePipeline = PipelineManager->GetPipeline(CompositeName);
    PrepassPipelineLayout = PipelineManager->GetPipelineLayout(PreName);
    CompositePipelineLayout = PipelineManager->GetPipelineLayout(CompositeName);
    _Separated = Separated;
}

void FBlackHoleRenderer::BindDemoTextures()
{
    std::vector<vk::DescriptorImageInfo> ImageInfos;
    for (bool Separated : {false, true})
    {
        auto* Pre = AssetManager->GetAsset<Art::FShader>(Separated ? "SeparatedPrepass" : "BlackHolePrepass");
        auto* Composite = AssetManager->GetAsset<Art::FShader>(Separated ? "SeparatedComposite" : "BlackHoleComposite");
        if (Separated)
        {
            std::vector<vk::DescriptorBufferInfo> PhaseInfos{
                vk::DescriptorBufferInfo(*GridPhaseBuffer->GetBuffer(), 0, VK_WHOLE_SIZE)};
            Pre->WriteSharedDescriptors(1, 10, vk::DescriptorType::eStorageBuffer, PhaseInfos);
            Composite->WriteSharedDescriptors(1, 10, vk::DescriptorType::eStorageBuffer, PhaseInfos);
        }

        auto BindTexture = [&](unsigned Binding, vk::DescriptorImageInfo Info)
        {
            ImageInfos = {Info};
            for (auto* Shader : {Pre, Composite})
                if (Shader->HasDescriptorBinding(1, Binding))
                    Shader->WriteSharedDescriptors(1, Binding, vk::DescriptorType::eCombinedImageSampler, ImageInfos);
        };
        BindTexture(1, Background0->CreateDescriptorImageInfo(*Sampler));
        BindTexture(2, Antiground0->CreateDescriptorImageInfo(*Sampler));
        BindTexture(3, Background1->CreateDescriptorImageInfo(*Sampler));
        BindTexture(4, Antiground1->CreateDescriptorImageInfo(*Sampler));
        BindTexture(5, Background2->CreateDescriptorImageInfo(*Sampler));
        BindTexture(6, Antiground2->CreateDescriptorImageInfo(*Sampler));
        BindTexture(7, vk::DescriptorImageInfo(**PointSampler, *DistortionAttachment->GetImageView(),
                                               vk::ImageLayout::eShaderReadOnlyOptimal));
        BindTexture(8, vk::DescriptorImageInfo(**PointSampler, *VolumetricAttachment->GetImageView(),
                                               vk::ImageLayout::eShaderReadOnlyOptimal));
        BindTexture(9, AssetManager->GetAsset<Art::FTexture2D>(_DiskTexture)->CreateDescriptorImageInfo(*Sampler));
        ImageInfos = {vk::DescriptorImageInfo(nullptr, *HistoryAttachment->GetImageView(),
                                              vk::ImageLayout::eShaderReadOnlyOptimal)};
        Composite->WriteSharedDescriptors(1, 0, vk::DescriptorType::eSampledImage, ImageInfos);
    }
}

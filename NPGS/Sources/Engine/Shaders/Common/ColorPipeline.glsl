#ifndef NPGS_COLOR_PIPELINE
#define NPGS_COLOR_PIPELINE

// 场景 RGB 使用 Radiometry.h 规定的绝对辐射三刺激值；1 不是存储上限。
// 普通颜色图片由 sRGB 纹理格式解码，数据纹理与已线性的发光系数不再解码。
vec3 LinearToSrgb(vec3 color)
{
    color = max(color, vec3(0.0));
    return mix(1.055 * pow(color, vec3(1.0 / 2.4)) - 0.055,
               12.92 * color, lessThanEqual(color, vec3(0.0031308)));
}

// 唯一的场景到 SDR 显示变换；光学合成和历史累积都在调用之前完成。
// 关闭色调映射只用于查看曝光后的线性值，最终 UNORM 显示仍会裁剪到 [0,1]。
vec3 SceneToDisplayLinear(vec3 radiance, float exposureEV, int toneMapping)
{
    vec3 scene = max(radiance, vec3(0.0));
    // EV 是相对 1 W m^-2 sr^-1 参考尺度的增益档数，不是摄影 EV100。
    float inverseExposure = exp2(-exposureEV);
    // 分别用亮度比和其倒数计算，避免曝光溢出及极大分母倒数被清零。
    vec3 displayLinear;
    if (toneMapping != 0)
    {
        float peak = max(max(scene.r, scene.g), scene.b);
        vec3 chroma = scene / max(peak, 1e-30);
        // 极亮输入先作等比二进制缩放，避免 GPU 将 1 / peak 的次正规数清零。
        if (toneMapping == 3 && peak > 1e30)
            chroma = (scene * exp2(-64.0)) / (peak * exp2(-64.0));
        float chromaY = dot(chroma, vec3(0.2126, 0.7152, 0.0722));
        float luminance = peak * chromaY;
        float ratio = min(luminance, inverseExposure) / max(luminance, inverseExposure);
        // 简化 Naka–Rushton 响应：Yd = (E Y)^0.74 / (1 + (E Y)^0.74)，全屏共用曝光。
        if (toneMapping == 3) ratio = pow(ratio, 0.74);
        float mapped = (luminance > inverseExposure ? 1.0 : ratio) / (1.0 + ratio);
        displayLinear = chroma * (mapped / max(chromaY, 1e-30));
        float displayPeak = max(max(displayLinear.r, displayLinear.g), displayLinear.b);
        // 先按亮度压缩保留 RGB 比值，超出 SDR 色域时向等亮度中性色平滑收敛。
        float neutral = max(0.0, displayPeak - 1.0) / max(displayPeak - mapped, 1e-20);
        displayLinear = mix(displayLinear, vec3(mapped), clamp(neutral, 0.0, 1.0));
    }
    else displayLinear = min(scene, vec3(inverseExposure)) / inverseExposure;
    return displayLinear;
}

vec3 SceneToDisplay(vec3 radiance, float exposureEV, int toneMapping)
{
    return LinearToSrgb(SceneToDisplayLinear(radiance, exposureEV, toneMapping));
}

// 历史保存场景亮度，不保存曝光或显示编码。重新开始时不读取旧样本。
vec3 AccumulateRadiance(vec3 current, vec3 previous, float weight)
{
    return weight >= 1.0 ? current : mix(previous, current, weight);
}

#endif

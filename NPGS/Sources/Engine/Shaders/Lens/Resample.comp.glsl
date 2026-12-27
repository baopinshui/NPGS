#version 450
#pragma shader_stage(compute)

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D SceneImage;
layout(rgba32f, set = 0, binding = 1) uniform writeonly image2D ReducedImage;

vec2 TentIntegral(vec2 Position)
{
    vec2 Edge = max(1.0 - abs(Position), vec2(0.0));
    return mix(0.5 * Edge * Edge, 1.0 - 0.5 * Edge * Edge, greaterThanEqual(Position, vec2(0.0)));
}

void main()
{
    ivec2 Pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 Size = imageSize(ReducedImage);
    if (any(greaterThanEqual(Pixel, Size))) return;
    ivec2 SourceSize = textureSize(SceneImage, 0);
    vec2 Scale = vec2(SourceSize) / vec2(Size);
    vec2 Center = (vec2(Pixel) + 0.5) * Scale;
    vec2 Low = Center - Scale;
    vec2 High = Center + Scale;
    vec3 Color = vec3(0.0);
    for (int y = int(floor(Low.y)); y < int(ceil(High.y)); ++y)
    {
        for (int x = int(floor(Low.x)); x < int(ceil(High.x)); ++x)
        {
            // 对称延拓维持边缘常量与总光量，不将最外像素重复铺满整个核。
            ivec2 Source = ivec2(x, y);
            Source = max(Source, -Source - 1);
            Source = min(Source, 2 * SourceSize - Source - 1);
            // 对源像素面积解析积分帐篷核；相邻输出共享光量和位置矩，避免箱式缩小的格间跳动。
            vec2 Coverage = TentIntegral((vec2(x + 1, y + 1) - Center) / Scale)
                - TentIntegral((vec2(x, y) - Center) / Scale);
            vec3 Sample = texelFetch(SceneImage, Source, 0).rgb;
            // 无效光线只影响本像素，不能经 FFT 污染全画面；原始场景读回仍保留诊断值。
            for (int Channel = 0; Channel < 3; ++Channel)
                if (isnan(Sample[Channel]) || isinf(Sample[Channel])) Sample[Channel] = 0.0;
            Color += Sample * (Coverage.x * Coverage.y);
        }
    }
    imageStore(ReducedImage, Pixel, vec4(Color, 1.0));
}

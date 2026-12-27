#version 450
#pragma shader_stage(compute)

layout(local_size_x = 8, local_size_y = 8) in;
#ifdef WARPED_INPUT
layout(set = 0, binding = 0) uniform usampler2DArray BrightImage;
#else
layout(set = 0, binding = 0) uniform sampler2D BrightImage;
#endif
layout(rg32f, set = 0, binding = 1) uniform writeonly image2DArray SpatialComplex;

layout(push_constant) uniform Parameters
{
    ivec2 CanvasSize;
    ivec2 PaddedSize;
    int WeightMode;
    float Gain;
    float SourceScale;
    ivec4 Support;
};

vec3 SourceColor(ivec2 Offset)
{
    ivec2 Pixel = Offset + CanvasSize / 2;
    if (any(lessThan(Pixel, ivec2(0))) || any(greaterThanEqual(Pixel, CanvasSize)))
        return vec3(0.0);
    vec3 Color;
#ifdef WARPED_INPUT
    for (int Channel = 0; Channel < 3; ++Channel)
        Color[Channel] = uintBitsToFloat(texelFetch(BrightImage, ivec3(Pixel, Channel), 0).r);
#else
    Color = texelFetch(BrightImage, Pixel, 0).rgb;
#endif
    vec2 Q = vec2(Offset) / float(CanvasSize.x);
    float RadiusSquared = dot(Q, Q);
    if (WeightMode == 1)
        Color *= RadiusSquared > 0.0 ? exp(-0.0004 / RadiusSquared) : 0.0;
    else if (WeightMode == 2)
    {
        float Weight = smoothstep(0.0, 1.0, exp(-200.0 * RadiusSquared)
            + 0.18 * exp(-500.0 * RadiusSquared * RadiusSquared));
        Color *= Weight * Weight;
    }
    return Color * Gain;
}

void main()
{
    ivec2 local = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(local, Support.zw))) return;
    ivec2 Offset = Support.xy + local;
    ivec2 Pixel = Offset & (PaddedSize - 1);
    vec3 Color = vec3(0.0);
    if (SourceScale == 1.0)
        Color = SourceColor(Offset);
    else
    {
        // 等价于将每个源样本以非负双线性权重分给目标四邻格，权重和为 1。
        // 按目标格收集，既避免浮点原子，也不在 Nyquist 边界分数缩放频谱。
        vec2 A = (vec2(Offset) - 1.0) / SourceScale;
        vec2 B = (vec2(Offset) + 1.0) / SourceScale;
        ivec2 First = max(ivec2(ceil(min(A, B))), -CanvasSize / 2);
        ivec2 Last = min(ivec2(floor(max(A, B))), CanvasSize - 1 - CanvasSize / 2);
        for (int Y = First.y; Y <= Last.y; ++Y)
        {
            for (int X = First.x; X <= Last.x; ++X)
            {
                ivec2 Source = ivec2(X, Y);
                vec2 Weight = max(vec2(0.0), 1.0 - abs(vec2(Offset) - SourceScale * vec2(Source)));
                Color += (Weight.x * Weight.y) * SourceColor(Source);
            }
        }
    }
    for (int Channel = 0; Channel < 3; ++Channel)
        imageStore(SpatialComplex, ivec3(Pixel, Channel), vec4(Color[Channel], 0.0, 0.0, 0.0));
}

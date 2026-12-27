#version 450
#pragma shader_stage(compute)
layout(local_size_x=8, local_size_y=8) in;
layout(set=0, binding=19) uniform sampler2D SceneRadiance;
layout(rgba32f, set=0, binding=16) uniform writeonly image2D OutputImage;
layout(push_constant) uniform Parameters
{
    float X[8];
    float Y[8];
    float Slope[8];
    float Minimum;
    float Range;
    int Count;
};

float CurveGain(float x)
{
    if (x <= X[0]) return Y[0] - X[0];
    int last = Count - 1;
    if (x >= X[last]) return Y[last] - X[last];
    int i = 0;
    while (i + 1 < last && x > X[i + 1]) ++i;
    float h = X[i + 1] - X[i];
    float t = (x - X[i]) / h;
    float delta = Y[i + 1] - Y[i];
    float a = h * Slope[i];
    float b = h * Slope[i + 1];
    float y = Y[i] + t * (a + t * (3.0 * delta - 2.0 * a - b
        + t * (a + b - 2.0 * delta)));
    return y - x;
}

void main()
{
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(p, imageSize(OutputImage)))) return;
    vec4 color = texelFetch(SceneRadiance, p, 0);
    float luminance = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
    // 恒等映射逐位复制；范围外延续端点增益，黑色保持为黑色。
    if (Count != 0 && luminance > 0.0)
    {
        float logY = log2(luminance);
        float x = (logY - Minimum) / Range;
        // 先归一化色度，避免极暗输入的增益溢出；只约束 FP32 输出上界。
        float outputY = exp2(min(logY + Range * CurveGain(x), 120.0));
        color.rgb = (color.rgb / luminance) * outputY;
    }
    imageStore(OutputImage, p, color);
}

#version 450
#pragma shader_stage(compute)

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2DArray SourceSpectrum;
layout(set = 0, binding = 1) uniform sampler2DArray KernelSpectrum;
layout(rg32f, set = 0, binding = 2) uniform image2DArray AccumulatedSpectrum;

layout(push_constant) uniform Parameters
{
    vec3 Tint;
    int ClearOutput;
    ivec2 Size;
    int ScalarKernel;
};

void main()
{
    ivec2 Pixel = ivec2(gl_GlobalInvocationID.xy);
    int Channel = int(gl_GlobalInvocationID.z);
    if (any(greaterThanEqual(Pixel, Size)) || Channel >= 3) return;
    int KernelChannel = ScalarKernel > 0 ? 0 : Channel;
    vec2 Kernel = texelFetch(KernelSpectrum, ivec3(Pixel, KernelChannel), 0).rg;
    float Normalization = texelFetch(KernelSpectrum, ivec3(0, 0, ScalarKernel < 0 ? Channel : 0), 0).r;
    if (ScalarKernel == 0)
    {
        Normalization = max(Normalization, texelFetch(KernelSpectrum, ivec3(0, 0, 1), 0).r);
        Normalization = max(Normalization, texelFetch(KernelSpectrum, ivec3(0, 0, 2), 0).r);
    }
    Kernel /= max(Normalization, 1e-30);
    // 源的位置映射在空间域完成，这里只做逐频率复数乘法。
    vec2 Source = texelFetch(SourceSpectrum, ivec3(Pixel, Channel), 0).rg;
    vec2 Contribution = Tint[Channel] * vec2(Source.x * Kernel.x - Source.y * Kernel.y,
                                            Source.x * Kernel.y + Source.y * Kernel.x);
    ivec3 Coordinate = ivec3(Pixel, Channel);
    vec2 Previous = ClearOutput != 0 ? vec2(0.0) : imageLoad(AccumulatedSpectrum, Coordinate).rg;
    imageStore(AccumulatedSpectrum, Coordinate, vec4(Previous + Contribution, 0.0, 0.0));
}

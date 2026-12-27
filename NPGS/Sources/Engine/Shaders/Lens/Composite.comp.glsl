#version 450
#pragma shader_stage(compute)

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D SceneImage;
layout(set = 0, binding = 1) uniform sampler2DArray CoreSpatial;
layout(set = 0, binding = 2) uniform sampler2DArray HaloSpatial;
layout(rgba32f, set = 0, binding = 3) uniform writeonly image2D OutputImage;

layout(push_constant) uniform Parameters
{
    ivec2 CoreSize;
    ivec2 HaloSize;
    float DirectGain;
    float CoreGain;
    int Enabled;
    float Transmission;
};

void main()
{
    ivec2 Pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 Size = imageSize(OutputImage);
    if (any(greaterThanEqual(Pixel, Size))) return;
    vec4 Scene = texelFetch(SceneImage, Pixel, 0);
    if (Enabled == 0)
    {
        imageStore(OutputImage, Pixel, vec4(Transmission * Scene.rgb, Scene.a));
        return;
    }
    vec2 CoreP = (vec2(Pixel) + 0.5) * vec2(CoreSize) / vec2(Size) - 0.5 - vec2(CoreSize / 2);
    vec2 Q = CoreP / float(CoreSize.x);
    vec2 F = Q;
    vec2 CoreUv = (F * float(CoreSize.x) + 0.5) / vec2(textureSize(CoreSpatial, 0).xy);
    vec2 HaloP = (vec2(Pixel) + 0.5) * vec2(HaloSize) / vec2(Size) - 0.5 - vec2(HaloSize / 2);
    vec2 HaloUv = (HaloP + 0.5) / vec2(textureSize(HaloSpatial, 0).xy);
    vec3 Optics;
    for (int Channel = 0; Channel < 3; ++Channel)
    {
        Optics[Channel] = (CoreGain > 0.0 ? CoreGain * textureLod(CoreSpatial, vec3(CoreUv, Channel), 0.0).r : 0.0)
            + ((Enabled & 2) != 0 ? textureLod(HaloSpatial, vec3(HaloUv, Channel), 0.0).r : 0.0);
    }
    // FFT 舍入可产生微小负值；不裁剪正辐亮度，也不在此应用曝光。
    imageStore(OutputImage, Pixel, vec4(Transmission * (DirectGain * Scene.rgb + max(Optics, vec3(0.0))), Scene.a));
}

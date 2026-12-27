#version 450
#pragma shader_stage(compute)

layout(local_size_x = 8, local_size_y = 8) in;
layout(set = 0, binding = 0) uniform sampler2D BrightImage;
layout(r32ui, set = 0, binding = 1) uniform uimage2DArray WarpedBrightBits;

void AddFloat(ivec3 Pixel, float Value)
{
    uint Previous = imageAtomicAdd(WarpedBrightBits, Pixel, 0u);
    for (;;)
    {
        uint Expected = Previous;
        uint Sum = floatBitsToUint(uintBitsToFloat(Expected) + Value);
        Previous = imageAtomicCompSwap(WarpedBrightBits, Pixel, Expected, Sum);
        if (Previous == Expected) break;
    }
}

void main()
{
    ivec2 Pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 Size = textureSize(BrightImage, 0);
    if (any(greaterThanEqual(Pixel, Size))) return;
    vec3 Color = texelFetch(BrightImage, Pixel, 0).rgb;
    if (all(equal(Color, vec3(0.0)))) return;

    vec2 Q = vec2(Pixel - Size / 2) / float(Size.x);
    vec2 F = vec2(1.41421356237 * atan(Q.x / 1.41421356237), Q.y * exp(-0.65 * Q.x * Q.x));
    vec2 Destination = F * float(Size.x) + vec2(Size / 2);
    ivec2 Base = ivec2(floor(Destination));
    vec2 T = fract(Destination);
    for (int y = 0; y < 2; ++y)
    {
        for (int x = 0; x < 2; ++x)
        {
            ivec2 Target = Base + ivec2(x, y);
            if (any(lessThan(Target, ivec2(0))) || any(greaterThanEqual(Target, Size))) continue;
            float Weight = (x == 0 ? 1.0 - T.x : T.x) * (y == 0 ? 1.0 - T.y : T.y);
            for (int Channel = 0; Channel < 3; ++Channel)
            {
                AddFloat(ivec3(Target, Channel), Weight * Color[Channel]);
            }
        }
    }
}

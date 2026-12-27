#version 450
#pragma shader_stage(compute)
layout(local_size_x=8, local_size_y=8) in;
layout(set=0, binding=0) uniform sampler2D InputImage;
layout(rgba32f, set=0, binding=1) uniform writeonly image2D OutputImage;
layout(std430, set=0, binding=2) readonly buffer CameraMeterBuffer { vec4 Meter; };
layout(push_constant) uniform Parameters { int Mode; float ExposureEV; };

void main()
{
    ivec2 p = ivec2(gl_GlobalInvocationID.xy);
    ivec2 size = imageSize(OutputImage);
    if (any(greaterThanEqual(p, size))) return;
    vec2 uv = (vec2(p) + 0.5) / vec2(size);
    vec2 stepSize = 1.0 / vec2(textureSize(InputImage, 0));
    if (Mode == 1)
    {
        // Convolve the bilinear reconstruction with [1,2,1]/4. Four adjacent
        // texels per axis collapse into two filtered reads even on odd levels.
        vec2 position = uv / stepSize - 0.5;
        vec2 base = floor(position), f = position - base;
        vec2 low = 3.0 - 2.0*f, high = 1.0 + 2.0*f;
        vec2 a = (base - 0.5 + (2.0-f)/low) * stepSize;
        vec2 b = (base + 1.5 + f/high) * stepSize;
        a = clamp(a,0.5*stepSize,1.0-0.5*stepSize);
        b = clamp(b,0.5*stepSize,1.0-0.5*stepSize);
        vec4 lower = low.x*textureLod(InputImage,a,0.0)
            + high.x*textureLod(InputImage,vec2(b.x,a.y),0.0);
        vec4 upper = low.x*textureLod(InputImage,vec2(a.x,b.y),0.0)
            + high.x*textureLod(InputImage,b,0.0);
        imageStore(OutputImage,p,(low.y*lower+high.y*upper)/16.0);
        return;
    }
    if (Mode >= 3)
    {
        const float weights[5] = float[5](0.19638062,0.29675293,0.09442139,0.01037598,0.00025940);
        const float offsets[5] = float[5](0.0,1.41176471,3.29411765,5.17647059,7.05882353);
        vec2 axis = Mode == 3 ? vec2(stepSize.x,0) : vec2(0,stepSize.y);
        vec4 color = weights[0]*textureLod(InputImage,uv,0);
        float total = weights[0];
        for (int i=1; i<5; ++i)
        {
            color += weights[i]*(textureLod(InputImage,clamp(uv+offsets[i]*axis,0.5*stepSize,1.0-0.5*stepSize),0)
                +textureLod(InputImage,clamp(uv-offsets[i]*axis,0.5*stepSize,1.0-0.5*stepSize),0));
            total += 2.0*weights[i];
        }
        imageStore(OutputImage,p,color/total);
        return;
    }
    vec4 value = vec4(0.0);
    // 每层使用归一化 tent；边缘钳制，不让画面另一侧的光绕回。
    for (int y=-1; y<=1; ++y)
        for (int x=-1; x<=1; ++x)
        {
            vec2 q = clamp(uv + vec2(x,y) * stepSize, 0.5 * stepSize, 1.0 - 0.5 * stepSize);
            vec4 sampleValue = textureLod(InputImage, q, 0.0);
            if (Mode == 0 || Mode == 2)
            {
                vec3 exposed = min(max(sampleValue.rgb, vec3(0.0)), vec3(1e30 * exp2(-Meter.x))) * exp2(Meter.x);
                float luminance = dot(exposed, vec3(0.2126,0.7152,0.0722));
                sampleValue = vec4(Mode == 2 ? exposed : max(exposed - vec3(1.0), vec3(0.0)), log2(max(luminance, 1e-20)));
            }
            value += sampleValue * float((x==0 ? 2 : 1) * (y==0 ? 2 : 1)) / 16.0;
        }
    imageStore(OutputImage, p, value);
}

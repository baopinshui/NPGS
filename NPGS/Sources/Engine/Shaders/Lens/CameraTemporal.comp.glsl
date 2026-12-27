#version 450
#pragma shader_stage(compute)
#define NPGS_MOTION_REQUESTS_READ_ONLY
#include "../Common/MotionRequests.glsl"
layout(local_size_x=8, local_size_y=8) in;
layout(set=0, binding=0) uniform sampler2D Optical;
layout(set=0, binding=1) uniform sampler2D Level3;
layout(set=0, binding=2) uniform sampler2D Level4;
layout(set=0, binding=3) uniform sampler2D Level5;
layout(set=0, binding=4) uniform sampler2D Level6;
layout(set=0, binding=5) uniform sampler2D Previous;
layout(rgba32f, set=0, binding=6) uniform writeonly image2D Result;
layout(std430, set=0, binding=7) readonly buffer CameraMeterBuffer { vec4 Meter; };
#include "CameraSettings.glsl"

void main()
{
    ivec2 p = ivec2(gl_GlobalInvocationID.xy), size = imageSize(Result);
    if (any(greaterThanEqual(p, size))) return;
    vec2 uv = (vec2(p) + 0.5) / vec2(size);
    vec3 radiance = max(textureLod(Optical, uv, 0).rgb, vec3(0.0));
    float logarithm = log2(max(dot(min(radiance, vec3(1e35)), vec3(0.2126,0.7152,0.0722)), 1e-30));
    vec4 levels = vec4(textureLod(Level3,uv,0).a, textureLod(Level4,uv,0).a,
        textureLod(Level5,uv,0).a, textureLod(Level6,uv,0).a) - Meter.x;
    vec4 difference = levels - logarithm;
    vec4 weights = vec4(0.2,0.4,0.25,0.15) * exp2(-2.0 * difference * difference);
    float base = (dot(weights, levels) + 0.02 * logarithm) / (dot(weights, vec4(1.0)) + 0.02);
    vec4 previous = texelFetch(Previous, p, 0);
    float blend = 1.0 - exp(-clamp(DeltaSeconds, 0.0, 0.25) / max(LocalAdaptSeconds, 0.001));
    // 未重投影历史只用于小变化；明显明暗边界/切镜直接重置，避免留下拖影。
    if (previous.a == 0.0 || previous.g != float(HdrBeforeLens) || abs(previous.r - base) > 3.0) blend = 1.0;
    imageStore(Result, p, vec4(mix(previous.r, base, blend), float(HdrBeforeLens), 0, 1));
}

#version 450
#pragma shader_stage(fragment)
#define NPGS_MOTION_REQUESTS_READ_ONLY
#include "Common/MotionRequests.glsl"
#include "Common/WorldDepth.h"

layout(location = 0) flat in vec4 StartPixel;
layout(location = 1) flat in vec4 EndPixel;
layout(location = 2) flat in vec3 StartWorld;
layout(location = 3) flat in vec3 EndWorld;
layout(location = 4) flat in vec4 ColorWidth;
layout(location = 5) flat in uint Through;
layout(location = 0) out vec4 FragColor;

void main()
{
    vec2 edge = EndPixel.xy - StartPixel.xy;
    float square = dot(edge, edge);
    float t = square > 0.0 ? dot(gl_FragCoord.xy - StartPixel.xy, edge) / square : -1.0;
    // 半开端点避免相邻线段的端帽重复混合，在细分接头处形成亮点。
    if (t < 0.0 || t >= 1.0) discard;
    float distance = length(gl_FragCoord.xy - mix(StartPixel.xy, EndPixel.xy, t));
    float coverage = 1.0 - smoothstep(max(0.0, 0.5 * ColorWidth.w - 0.5), 0.5 * ColorWidth.w + 0.5, distance);
    float weight = t * EndPixel.z / mix(StartPixel.z, EndPixel.z, t);
    float alpha = coverage * mix(StartPixel.w, EndPixel.w, weight);
    if (alpha <= 0.0) discard;
    vec3 relative = mix(StartWorld, EndWorld, weight);
    gl_FragDepth = Through != 0u ? 0.0 : WorldDepthEncode(length(relative));
    FragColor = vec4(ColorWidth.rgb * alpha, alpha);
}

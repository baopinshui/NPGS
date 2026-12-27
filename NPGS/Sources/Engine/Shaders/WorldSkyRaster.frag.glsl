#version 450
#pragma shader_stage(fragment)
layout(location = 0) flat in vec3 Flux;
layout(location = 1) flat in vec2 Center;
layout(location = 0) out vec4 Color;
void main()
{
    vec2 weight = max(vec2(0.0), 1.0 - abs(gl_FragCoord.xy - Center));
    // 面边缘截断的帐篷仍归一到完整光量，mip 的 RGB 与立体角分别累加。
    vec2 normalization = min(vec2(1.0), min(Center + 0.5, 2048.5 - Center));
    Color = vec4(Flux * (weight.x * weight.y / (normalization.x * normalization.y)), 0.0);
}

#version 450
#pragma shader_stage(fragment)
layout(location = 0) out vec4 Color;
void main()
{
    vec2 uv = gl_FragCoord.xy / 1024.0 - 1.0;
    float solidAngle = 1.0 / (1024.0 * 1024.0 * pow(1.0 + dot(uv, uv), 1.5));
    Color = vec4(0.0, 0.0, 0.0, solidAngle);
}

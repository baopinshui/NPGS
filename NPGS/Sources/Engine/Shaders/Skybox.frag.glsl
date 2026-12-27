#version 450
#pragma shader_stage(fragment)

#include "Common/Radiometry.h"

layout(location = 0) out vec4 FragColor;
layout(location = 0) in  vec3 TexCoord;

layout(set = 1, binding = 0) uniform samplerCube iSkybox;

// 天空颜色纹理使用 sRGB 格式，采样结果已经在线性工作空间。

void main()
{
	FragColor = texture(iSkybox, TexCoord);
    FragColor.rgb *= kSkyRadianceScale;
}

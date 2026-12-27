#version 450
#pragma shader_stage(fragment)

#include "Common/ColorPipeline.glsl"

layout(location = 0) out vec4 FragColor;
layout(location = 0) in  vec2 TexCoordFromVert;

layout(set = 0, binding = 0) uniform sampler2D iTextures[2];

void main()
{
    vec4 LinearColor = texture(iTextures[0], TexCoordFromVert);
    // 旧光栅演示的独立显示出口，不串接在 ColorBlend 后面。
    FragColor = vec4(SceneToDisplay(LinearColor.rgb, 0.0, 1), LinearColor.a);
	// float DepthValue = texture(iTextures[1], TexCoordFromVert).r;
	// FragColor = vec4(vec3(DepthValue), 1.0);
}

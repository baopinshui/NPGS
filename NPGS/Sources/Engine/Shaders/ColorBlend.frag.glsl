#version 450
#pragma shader_stage(fragment)
#define NPGS_MOTION_REQUESTS_READ_ONLY
#include "Common/MotionRequests.glsl"
#include "Common/ColorPipeline.glsl"
#define NPGS_CAMERA_SET 0
#define NPGS_DISPLAY_PASS
#include "Lens/CameraCommon.glsl"
#include "Lens/DemoDisplay.glsl"
layout(location = 0) out vec4 FragColor;
void main()
{
    if (HdrMode == -1)
    {
        vec3 display = DemoDisplay();
        FragColor = vec4(Spacelike != 0 ? SpacelikeDisplayColor(display) : display, 1.0);
        return;
    }
    ivec2 size = textureSize(Optical, 0);
    vec2 uv = gl_FragCoord.xy / vec2(size);
    vec3 color = EvaluateCamera(uv, size);
    int mapHdr = (SensorEnabled == 0 || SensorMode != 0) ? HdrMode : 0;
    vec3 display = SceneToDisplay(color, 0.0, mapHdr);
    FragColor = vec4(Spacelike != 0 ? SpacelikeDisplayColor(display) : display, 1.0);
}

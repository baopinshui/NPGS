//BlackHole_prepass.frag.glsl
#version 450
#pragma shader_stage(fragment)



// 输出定义
// Layout 0: xyz = Dir * Shift, w = Status Flag
layout(location = 0) out vec4 OutDistortionFlag; 
// Layout 1: 吸积盘预计算结果 (必须保留，否则平滑区域没有吸积盘)
layout(location = 1) out vec4 OutVolumetric;

#define GRID_PHASE_WRITE
#include "BlackHole_selected_common.glsl"



void main()
{
    // uniform 保留完整尺寸的一半（奇数尺寸也不取整）。
    vec2 FullResolution = 2.0 * iResolution;
    vec2 FragUv = (2.0 * floor(gl_FragCoord.xy) + 0.5) / FullResolution;
    
#ifndef NPGS_BH_HAMILTON
    InitializeSingleParameters();
    ivec2 PhaseSize = max(ivec2(iResolution), ivec2(1));
    ivec2 PhasePixel = ivec2(gl_FragCoord.xy);
    GridPhasePixel = uint(PhasePixel.y * PhaseSize.x + PhasePixel.x);
    GridPhaseEnabled = iPrepass != 0 && iGrid == 2 && !gl_HelperInvocation
        && GridPhasePixel < uint(GridPhaseRays.length());
    GridPhaseCount = 0;
#endif
    SingleTraceResult res = TraceRay(FragUv, FullResolution);
#ifndef NPGS_BH_HAMILTON
    if (GridPhaseEnabled) GridPhaseRays[GridPhasePixel].Count = GridPhaseCount;
#endif

    // 将频移编码进方向向量的长度
    OutDistortionFlag.xyz = res.EscapeDir * res.FreqShift;
    OutDistortionFlag.w   = res.Status;

    // RGB 为辐亮度，A 直接存透射率，避免 1-opacity 的消减误差。
    OutVolumetric = vec4(res.AccumColor.rgb, MaterialTransmission);
}

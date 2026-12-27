// BlackHole_prepass.frag.glsl
#version 450
#pragma shader_stage(fragment)
#extension GL_GOOGLE_include_directive : require

// 两遍使用相同的编译选项。默认哈密顿方程，定义 NPGS_BH_SEPARATED 选用分离变量。
// 将 Shaders 目录加入 include 搜索路径，供 common 引用 Common 下的工具函数。
#if defined(NPGS_BH_SEPARATED) && defined(NPGS_BH_HAMILTON)
#error Select only one single black hole method
#elif defined(NPGS_BH_SEPARATED)
#define GRID_PHASE_WRITE
#include "BlackHole_common分离变量.glsl"
#else
#include "BlackHole_common哈密顿方程.glsl"
#endif

// 两张半分辨率 RGBA32F，合成时分别绑定到 set 1 的 7、8。
layout(location = 0) out vec4 OutDistortionFlag; // xyz = 逸出方向 * 频移，w = 观者类型和光路状态
layout(location = 1) out vec4 OutVolumetric;     // rgb = 沿途辐亮度，a = 透射率

void main()
{
    // iResolution 传完整分辨率的一半，奇数尺寸也不取整。采样点对齐原图的偶数行、偶数列。
    vec2 FullResolution = 2.0 * iResolution;
    vec2 FragUv = (2.0 * floor(gl_FragCoord.xy) + 0.5) / FullResolution;

#ifdef GRID_PHASE_WRITE
    // 分离变量版额外记录网格交点，供合成时判断相邻光线之间是否夹着网格线。
    ivec2 PhaseSize = max(ivec2(iResolution), ivec2(1));
    ivec2 PhasePixel = ivec2(gl_FragCoord.xy);
    GridPhasePixel = uint(PhasePixel.y * PhaseSize.x + PhasePixel.x);
    GridPhaseEnabled = iPrepass != 0 && iGrid == 1 && !gl_HelperInvocation
                    && GridPhasePixel < uint(GridPhaseRays.length());
    GridPhaseCount = 0;
#endif

    TraceResult Ray = TraceRay(FragUv, FullResolution);

#ifdef GRID_PHASE_WRITE
    if (GridPhaseEnabled) GridPhaseRays[GridPhasePixel].Count = GridPhaseCount;
#endif

    // 类空观者用 -(Status + 1)，使 Status = 0 的终止光线也能保留观者类型。
    // Status 自身的小数位仍表示发射、接收投影异号。
    OutDistortionFlag.xyz = Ray.EscapeDir * Ray.FreqShift;
    OutDistortionFlag.w = Ray.Spacelike ? -(Ray.Status + 1.0) : Ray.Status;

    // 直接存 T，避免微弱透射在 1 - (1 - T) 中丢失。
    OutVolumetric = vec4(Ray.AccumColor.rgb, Ray.Transmission);
}

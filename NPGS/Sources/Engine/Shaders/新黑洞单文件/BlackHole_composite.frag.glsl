// BlackHole_composite.frag.glsl
#version 450
#pragma shader_stage(fragment)
#extension GL_GOOGLE_include_directive : require

// 与预计算使用同一份 common。默认哈密顿方程，定义 NPGS_BH_SEPARATED 选用分离变量。
#if defined(NPGS_BH_SEPARATED) && defined(NPGS_BH_HAMILTON)
#error Select only one single black hole method
#elif defined(NPGS_BH_SEPARATED)
#define GRID_PHASE_READ
#include "BlackHole_common分离变量.glsl"
#else
#include "BlackHole_common哈密顿方程.glsl"
#endif

layout(location = 0) out vec4 FragColor;

// 以整数像素坐标读取，状态位不参与插值。
layout(set = 1, binding = 7) uniform sampler2D iPrepassDistortion;
layout(set = 1, binding = 8) uniform sampler2D iPrepassVolumetric;

// =============================================================================
// 预计算采样和边界判定
// =============================================================================
TraceResult DecodePrepass(vec4 Distortion, vec4 Volumetric)
{
    TraceResult Ray;
    Ray.Spacelike = Distortion.w < 0.0;
    Ray.Status = Ray.Spacelike ? -Distortion.w - 1.0 : Distortion.w;
    Ray.FreqShift = length(Distortion.xyz);
    Ray.EscapeDir = Ray.FreqShift > 0.0 ? Distortion.xyz / Ray.FreqShift : vec3(0.0);

    // 只有逸出光线的 Status 记录了最终所在的正、反宇宙。
    bool Antiverse = mod(round(Ray.Status), 3.0) == 2.0;
    Ray.CurrentSign = Ray.FreqShift > 0.0 ? (Antiverse ? -1.0 : 1.0) : 0.0;
    Ray.Transmission = Volumetric.a;
    Ray.AccumColor = vec4(Volumetric.rgb, 1.0 - Ray.Transmission);
    return Ray;
}

const float EDGE_NORMAL_THRESHOLD = 0.99;

// 不能跨宇宙、能量符号或背景可见性的边界插值。未逸出的光线没有天空方向。
bool IsRayBoundary(vec4 A, vec4 B)
{
    if (A.w != B.w) return true;
    return dot(A.xyz, B.xyz) < EDGE_NORMAL_THRESHOLD * length(A.xyz) * length(B.xyz);
}

#ifdef GRID_PHASE_READ
// 比较同一网格交点的相位范围。水平或竖直插值只用两个端点，双线性插值用四角。
// 任一方向的范围加上线宽后覆盖半整数，就可能有网格线穿过该像素。
bool GridPhaseNeedsTrace(ivec2 p00, ivec2 p10, ivec2 p01, ivec2 p11, int Stride, vec2 Weight)
{
    uint Ids[4] = uint[4](uint(p00.y * Stride + p00.x), uint(p10.y * Stride + p10.x),
                          uint(p01.y * Stride + p01.x), uint(p11.y * Stride + p11.x));
    int Corners = Weight.x > 0.0 && Weight.y > 0.0 ? 4 : 2;
    if (Weight.x == 0.0) Ids[1] = Ids[2];

    for (int c = 0; c < Corners; c++) {
        if (Ids[c] >= uint(GridPhaseRays.length())) return true;
    }

    int Count = GridPhaseRays[Ids[0]].Count;
    if (Count < 0 || Count > GridPhaseCapacity) return true;
    for (int c = 1; c < Corners; c++) {
        if (GridPhaseRays[Ids[c]].Count != Count) return true;
    }

    for (int j = 0; j < Count; j++) {
        GridPhaseHit Hit = GridPhaseRays[Ids[0]].Hits[j];
        vec2 Lo = vec2(Hit.U, Hit.V);
        vec2 Hi = Lo;
        vec2 Width = vec2(Hit.WidthU, Hit.WidthV);
        uint Tag = Hit.Tag;

        for (int c = 1; c < Corners; c++) {
            Hit = GridPhaseRays[Ids[c]].Hits[j];
            if (Hit.Tag != Tag) return true;

            vec2 Phase = vec2(Hit.U, Hit.V);
            Lo = min(Lo, Phase);
            Hi = max(Hi, Phase);
            Width = max(Width, vec2(Hit.WidthU, Hit.WidthV));
        }
        if (any(lessThanEqual(ceil(Lo - Width - 0.5), floor(Hi + Width - 0.5)))) return true;
    }
    return false;
}
#endif

// 返回 false 时，当前像素按完整分辨率重新追踪。
bool ReadPrepass(ivec2 Pixel, out TraceResult Ray)
{
    ivec2 TexSize = textureSize(iPrepassDistortion, 0);
    ivec2 Base = Pixel / 2;
    ivec2 Offset = Pixel % 2;

    // 末行、末列缺少插值端点时不向外推。已有的采样点即使位于边界也直接复用。
    if (any(greaterThanEqual(Base + Offset, TexSize))) return false;
    if (Offset == ivec2(0)) {
        Ray = DecodePrepass(texelFetch(iPrepassDistortion, Base, 0),
                            texelFetch(iPrepassVolumetric, Base, 0));
        return true;
    }

    // DEBUG 6 对相邻光线的逸出方向求偏导，不能用插值方向代替实际采样。
    if (iDEBUG == 6) return false;

#ifndef GRID_PHASE_READ
    // 哈密顿版没有交点相位，开网格时逐条追踪其余光线，避免漏掉细线。
    if (iGrid == 1) return false;
#endif

    ivec2 p00 = Base;
    ivec2 p10 = Base + ivec2(Offset.x, 0);
    ivec2 p01 = Base + ivec2(0, Offset.y);
    ivec2 p11 = Base + Offset;
    vec4 d00 = texelFetch(iPrepassDistortion, p00, 0);
    vec4 d10 = texelFetch(iPrepassDistortion, p10, 0);
    vec4 d01 = texelFetch(iPrepassDistortion, p01, 0);
    vec4 d11 = texelFetch(iPrepassDistortion, p11, 0);

    // 端点在同一行或同一列时，p00、p11 就是参与插值的两个样本。
    if (IsRayBoundary(d00, d11)) return false;
    if (Offset == ivec2(1) && (IsRayBoundary(d00, d10) || IsRayBoundary(d00, d01)
                            || IsRayBoundary(d10, d01) || IsRayBoundary(d10, d11)
                            || IsRayBoundary(d01, d11))) return false;

    vec2 f = 0.5 * vec2(Offset);
#ifdef GRID_PHASE_READ
    if (iGrid == 1 && GridPhaseNeedsTrace(p00, p10, p01, p11, TexSize.x, f)) return false;
#endif

    vec3 Distortion = mix(mix(d00.xyz, d10.xyz, f.x), mix(d01.xyz, d11.xyz, f.x), f.y);
    vec4 v00 = texelFetch(iPrepassVolumetric, p00, 0);
    vec4 v10 = texelFetch(iPrepassVolumetric, p10, 0);
    vec4 v01 = texelFetch(iPrepassVolumetric, p01, 0);
    vec4 v11 = texelFetch(iPrepassVolumetric, p11, 0);
    vec4 Volumetric = mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
    Ray = DecodePrepass(vec4(Distortion, d00.w), Volumetric);
    return true;
}

// =============================================================================
// 全分辨率合成
// =============================================================================
void main()
{
    vec2 FragUv = gl_FragCoord.xy / iResolution;
    TraceResult Ray;
    if (iPrepass == 0 || !ReadPrepass(ivec2(gl_FragCoord.xy), Ray)) {
        Ray = TraceRay(FragUv, iResolution);
    }

    // 所有像素取得最终方向后再求屏幕偏导，包含预计算复用和重新追踪的光线。
    float ScreenSolidAngle = 0.0;
    float Magnification = 1.0;
    if (iDEBUG == 6) {
        vec2 Uv = vec2(FragUv.x, 1.0 - FragUv.y);
        vec3 View = CameraViewDirection(Uv, tan(0.5 * iFovRadians), iResolution, Ray.Spacelike);
        ScreenSolidAngle = length(cross(dFdx(View), dFdy(View)));
        float SkySolidAngle = length(cross(dFdx(Ray.EscapeDir), dFdy(Ray.EscapeDir)));
        Magnification = ScreenSolidAngle / max(SkySolidAngle, 1e-12);
    }

    // common 统一处理背景频移、反色、分通道消光和类空观者色相。
    vec4 FinalColor = CompositeRay(Ray, Magnification, ScreenSolidAngle);
    FinalColor = ApplyToneMapping(FinalColor, Ray.FreqShift);

    // TAA 混合
    vec4 PrevColor = texelFetch(iHistoryTex, ivec2(gl_FragCoord.xy), 0);
    FragColor = mix(PrevColor, FinalColor, iBlendWeight);
}

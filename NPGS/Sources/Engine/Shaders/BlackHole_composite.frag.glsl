//BlackHole_composite.frag.glsl
#version 450
#pragma shader_stage(fragment)

#include "Common/ColorPipeline.glsl"

layout(location = 0) out vec4 FragColor;

// 绑定低分辨率预计算结果 (必须在外部设置为 Nearest)
layout(set = 1, binding = 7) uniform sampler2D iPrepassDistortion; // Point Filter: XYZ=Dir*Shift, W=Flag，不要插值！不然会破坏标志位
layout(set = 1, binding = 8) uniform sampler2D iPrepassVolumetric; // Point Filter: RGBA=Volumetric

#define GRID_PHASE_READ
#include "BlackHole_selected_common.glsl"

// 边缘检测阈值
const float EDGE_NORMAL_THRESHOLD = 0.99; // 方向向量点积阈值
const float EDGE_STATUS_TOLERANCE = 0.1;  // 状态位必须一致



// Opaque 边界沿用插值；其余区域和能量符号必须一致。
bool IsSensitiveBoundary(float sA, float sB)
{
    if (round(sA) == 3.0 || round(sB) == 3.0) return false;
    return abs(sA - sB) > EDGE_STATUS_TOLERANCE;
}

bool IsDirectionBoundary(vec4 a, vec4 b)
{
    if (round(a.w) == 3.0 || round(b.w) == 3.0) return false;
    return dot(normalize(a.xyz + 1e-6), normalize(b.xyz + 1e-6)) < EDGE_NORMAL_THRESHOLD;
}

// 对应交点的四角相位范围加线宽；不额外扩张相位跨度。
bool GridPhaseNeedsTrace(ivec2 p00, ivec2 p10, ivec2 p01, ivec2 p11, int stride, vec2 weight) {
#ifdef NPGS_BH_HAMILTON
    // 留档没有相位缓存，网格模式下对缺失的像素直接追踪。
    return iGrid == 2;
#else
    if (iGrid != 2) return false;
    uint ids[4] = uint[4](uint(p00.y * stride + p00.x), uint(p10.y * stride + p10.x),
                         uint(p01.y * stride + p01.x), uint(p11.y * stride + p11.x));
    int corners = weight.x > 0.0 && weight.y > 0.0 ? 4 : 2;
    if (weight.x == 0.0) ids[1] = ids[2];
    for (int c = 0; c < corners; c++) if (ids[c] >= uint(GridPhaseRays.length())) return true;
    int count = GridPhaseRays[ids[0]].Count;
    if (count < 0 || count > GridPhaseCapacity) return true;
    for (int c = 1; c < corners; c++) if (GridPhaseRays[ids[c]].Count != count) return true;
    for (int j = 0; j < count; j++) {
        GridPhaseHit hit = GridPhaseRays[ids[0]].Hits[j];
        vec2 lo = vec2(hit.U, hit.V), hi = lo, width = vec2(hit.WidthU, hit.WidthV);
        uint tag = hit.Tag;
        for (int c = 1; c < corners; c++) {
            hit = GridPhaseRays[ids[c]].Hits[j];
            if (hit.Tag != tag) return true;
            vec2 phase = vec2(hit.U, hit.V);
            lo = min(lo, phase); hi = max(hi, phase);
            width = max(width, vec2(hit.WidthU, hit.WidthV));
        }
        if (any(lessThanEqual(ceil(lo - width - 0.5), floor(hi + width - 0.5)))) return true;
    }
    return false;
#endif
}

void main()
{
    InitializeSingleParameters();
    vec2 Uv = gl_FragCoord.xy / iResolution.xy;
    vec4 FinalColor = vec4(0.0);
    float CurrentStatus;
    vec3 CurrentDir;
    float CurrentShift;
    bool Retrace = iPrepass == 0;

    if (!Retrace)
    {
        ivec2 TexSize = textureSize(iPrepassDistortion, 0);
        ivec2 Pixel = ivec2(gl_FragCoord.xy);
        ivec2 Base = Pixel / 2;
        bool HasSample = all(equal(Pixel % 2, ivec2(0))) && all(lessThan(Base, TexSize));

        if (HasSample)
        {
            // 此光线已在预计算追踪，边界也直接复用。
            vec4 Data = texelFetch(iPrepassDistortion, Base, 0);
            FinalColor = texelFetch(iPrepassVolumetric, Base, 0);
            CurrentStatus = Data.w;
            CurrentShift = length(Data.xyz);
            CurrentDir = Data.xyz / (CurrentShift + 1e-9);
        }
        else
        {
            // 两阶段抖动相同，目标和采样格的偏移相消。
            vec2 f = 0.5 * vec2(Pixel % 2);
            ivec2 Last = TexSize - 1;
            ivec2 p00 = clamp(Base, ivec2(0), Last);
            ivec2 p10 = clamp(Base + ivec2(1, 0), ivec2(0), Last);
            ivec2 p01 = clamp(Base + ivec2(0, 1), ivec2(0), Last);
            ivec2 p11 = clamp(Base + ivec2(1, 1), ivec2(0), Last);
            vec4 d00 = texelFetch(iPrepassDistortion, p00, 0);
            vec4 d10 = texelFetch(iPrepassDistortion, p10, 0);
            vec4 d01 = texelFetch(iPrepassDistortion, p01, 0);
            vec4 d11 = texelFetch(iPrepassDistortion, p11, 0);

            // 不外推屏幕末端；仅检查权重非零的插值样本。
            Retrace = any(greaterThan(vec2(Base) + f, vec2(Last)))
                || (f.x > 0.0 && (IsSensitiveBoundary(d00.w, d10.w) || IsDirectionBoundary(d00, d10)))
                || (f.y > 0.0 && (IsSensitiveBoundary(d00.w, d01.w) || IsDirectionBoundary(d00, d01)))
                || (f.x > 0.0 && f.y > 0.0 && (
                    IsSensitiveBoundary(d00.w, d11.w) || IsDirectionBoundary(d00, d11)
                    || IsSensitiveBoundary(d10.w, d01.w) || IsDirectionBoundary(d10, d01)
                    || IsSensitiveBoundary(d10.w, d11.w) || IsDirectionBoundary(d10, d11)
                    || IsSensitiveBoundary(d01.w, d11.w) || IsDirectionBoundary(d01, d11)));

            if (!Retrace) Retrace = GridPhaseNeedsTrace(p00, p10, p01, p11, TexSize.x, f);

            if (!Retrace)
            {
                vec3 Distortion = mix(mix(d00.xyz, d10.xyz, f.x), mix(d01.xyz, d11.xyz, f.x), f.y);
                FinalColor = mix(mix(texelFetch(iPrepassVolumetric, p00, 0), texelFetch(iPrepassVolumetric, p10, 0), f.x),
                                 mix(texelFetch(iPrepassVolumetric, p01, 0), texelFetch(iPrepassVolumetric, p11, 0), f.x), f.y);
                CurrentStatus = d00.w;
                CurrentShift = length(Distortion);
                CurrentDir = Distortion / (CurrentShift + 1e-9);
            }
        }
    }

    if (Retrace)
    {
        SingleTraceResult res = TraceRay(Uv, iResolution);
        FinalColor = vec4(res.AccumColor.rgb, MaterialTransmission);
        CurrentStatus = res.Status;
        CurrentDir = res.EscapeDir;
        CurrentShift = res.FreqShift;
    }

    // -------------------------------------------------------------------------
    // 背景采样
    // -------------------------------------------------------------------------

       // -------------------------------------------------------------------------
    // 背景采样
    // -------------------------------------------------------------------------

    // =========================================================
    // [新增] 屏幕空间偏导数计算立体角与放大率
    // =========================================================
    // 1. 透镜后光线在天空球上张开的立体角 (Lensed Solid Angle)
    vec3 dDdx = dFdx(CurrentDir);
    vec3 dDdy = dFdy(CurrentDir);
    float LensedSolidAngle = length(cross(dDdx, dDdy));

    // 2. 透镜前相机初始发出的光线张开的基准立体角 (Screen Solid Angle)
    float Fov = tan(iFovRadians / 2.0);
#ifdef NPGS_BH_HAMILTON
    vec3 ViewDirLocal = FragUvToDir(Uv, Fov, iResolution.xy);
#else
    vec3 ViewDirLocal = CameraViewDirection(Uv, Fov, iResolution.xy);
#endif
    vec3 dVdx = dFdx(ViewDirLocal);
    vec3 dVdy = dFdy(ViewDirLocal);
    float ScreenSolidAngle = length(cross(dVdx, dVdy));

    // 3. 计算物理面积放大率 M = 原始立体角 / 变形后的立体角
    float Magnification = ScreenSolidAngle / max(LensedSolidAngle, 1e-12);
    // =========================================================

    if (FinalColor.a > 0.0 && ((CurrentStatus > 0.5 && CurrentStatus < 2.5) || CurrentStatus > 3.5)) 
    {

        // 将放大率和屏幕立体角传入背景采样器
        vec4 Bg = SampleBackground(CurrentDir, CurrentShift, CurrentStatus, Magnification, ScreenSolidAngle);
        
        float rawStatus = CurrentStatus;            
        CurrentStatus   = round(rawStatus);         
        bool IsPositiveEnergy = abs(rawStatus - CurrentStatus) < 0.1;
        if (!IsPositiveEnergy) 
        {
            float cMax = max(max(Bg.r, Bg.g), Bg.b);
            float cMin = min(min(Bg.r, Bg.g), Bg.b);
            Bg.rgb = vec3(cMax + cMin) - Bg.rgb;
            if(iWhitehole==0) Bg=vec4(0.0);
        }
        float invA = FinalColor.a;
        vec4 colorFactor = vec4(pow(invA, 1.0), pow(invA, 1.6), pow(invA, 2.5), 1.0);
        
        FinalColor += 0.9999999 * Bg * colorFactor;
    }

    
    // 如果原始值和整数的差值极小 (< 0.1)，说明小数部分是 0.0，即正能量
    // 如果差值较大 (约为 0.2)，则为负能量


    // -------------------------------------------------------------------------
    // 3. 场景线性亮度的历史累积
    // -------------------------------------------------------------------------
    // 透明度只参与沿途合成；完成天空合成后，场景附件的 alpha 恒为 1。
    vec3 PrevColor = iBlendWeight < 1.0
        ? texelFetch(iHistoryTex, ivec2(gl_FragCoord.xy), 0).rgb : vec3(0.0);
    FragColor = vec4(AccumulateRadiance(FinalColor.rgb, PrevColor, iBlendWeight), 1.0);
}

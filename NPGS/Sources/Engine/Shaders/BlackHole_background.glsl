#ifndef NPGS_BLACK_HOLE_BACKGROUND
#define NPGS_BLACK_HOLE_BACKGROUND

#include "BlackHole_background_shift.glsl"
#include "Common/Radiometry.h"

vec4 SampleBackground(vec3 Dir, float Shift, float Status, float Magnification, float ScreenSolidAngle)
{
#if defined(NPGS_BH_GEODESIC_ONLY) || defined(NPGS_BH_CAUSAL_CAMERA)
    if (HasCausalCamera() && Shift == 0.0)
        return vec4(0.0);
#endif
    vec4 Backcolor;

    float rStatus = round(Status);
    int offset = 0;
    if (rStatus > 3.0)
    {
        offset = int(round((rStatus - 1.0) / 3.0));
    }
    int useContground = -offset;

    //  Background 和 Antiground 逻辑
    bool isNegativeMass = (iBlackHoleMassSol < 0.0);
    bool isAntiverse = (mod(rStatus, 3.0) == 2.0);

    if (isNegativeMass != isAntiverse)
    {
        if (int(iInWhichUniverse + 3 + useContground) % 3 == 0)
            Backcolor = textureLod(iAntiground0, Dir, min(1.0, textureQueryLod(iAntiground0, Dir).x));
        else if (int(iInWhichUniverse + 3 + useContground) % 3 == 1)
            Backcolor = textureLod(iAntiground1, Dir, min(1.0, textureQueryLod(iAntiground1, Dir).x));
        else if (int(iInWhichUniverse + 3 + useContground) % 3 == 2)
            Backcolor = textureLod(iAntiground2, Dir, min(1.0, textureQueryLod(iAntiground2, Dir).x));
    }
    else
    {
        if (int(iInWhichUniverse + 3 + useContground) % 3 == 0)
            Backcolor = textureLod(iBackground0, Dir, min(1.0, textureQueryLod(iBackground0, Dir).x));
        else if (int(iInWhichUniverse + 3 + useContground) % 3 == 1)
            Backcolor = textureLod(iBackground1, Dir, min(1.0, textureQueryLod(iBackground1, Dir).x));
        else if (int(iInWhichUniverse + 3 + useContground) % 3 == 2)
            Backcolor = textureLod(iBackground2, Dir, min(1.0, textureQueryLod(iBackground2, Dir).x));
    }

    // 立体角放大对点光源的增亮
    // 1. 估算纹理单像素的固有立体角 (假设天空盒每个面是方形)
    ivec2 skyTexSize = textureSize(iBackground0, 0);
    float Omega_texel = (4.0 * kPi) / float(skyTexSize.x * skyTexSize.y * 6);

    // 2. 使用亮度区分“密铺背景”和“独立亮星”
    // (这里的阈值 0.5 可根据你的星空贴图实际亮度去微调)
    float Lum = max(max(Backcolor.r, Backcolor.g), Backcolor.b);
    float BgThreshold = 0.5;
    float PointSourceMask = smoothstep(BgThreshold, BgThreshold + 0.2, Lum);

    // 3. 临界点计算：当点光源放大到覆盖 1 个完整的屏幕像素时，它转变为面光源。
    // 这时它达到了表面的最大极限亮度。
    float MaxMagnification = ScreenSolidAngle / max(Omega_texel, 1e-12);

    // 4. 解析行为：
    // 当 M < MaxMagnification 时，星点是未分辨的点源，亮度正比于面积放大率 Magnification。
    // 当 M >= MaxMagnification 时，星点变为面源，亮度维持在 MaxMagnification 不变 (面积继续变大)。
    float StarMultiplier = min(Magnification, MaxMagnification);

    // 5. 应用乘数：背景由于其本身就是密铺的，保持 1.0；点光源应用计算出的乘数。
    if (gl_FragCoord.y / iResolution.y > 0.5 && iDEBUG == 6)
        Backcolor.rgb *= Magnification; // mix(1.0, StarMultiplier, PointSourceMask);
    // =================================================================

    vec3 Scolor = BackgroundShift(Backcolor.rgb, Shift);

    return vec4(kSkyRadianceScale * iBackgroundBrightmut * Scolor * pow(Shift, 4.0), Backcolor.a);
}

#endif

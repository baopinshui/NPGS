#ifndef NPGS_CAMERA_COMMON
#define NPGS_CAMERA_COMMON
#ifndef NPGS_CAMERA_SET
#define NPGS_CAMERA_SET 0
#endif
layout(set=NPGS_CAMERA_SET, binding=0) uniform sampler2D Optical;
layout(set=NPGS_CAMERA_SET, binding=1) uniform sampler2D Level1;
layout(set=NPGS_CAMERA_SET, binding=2) uniform sampler2D Level2;
layout(set=NPGS_CAMERA_SET, binding=3) uniform sampler2D Level3;
layout(set=NPGS_CAMERA_SET, binding=4) uniform sampler2D Level4;
layout(set=NPGS_CAMERA_SET, binding=5) uniform sampler2D Level5;
layout(set=NPGS_CAMERA_SET, binding=6) uniform sampler2D Level6;
layout(set=NPGS_CAMERA_SET, binding=7) uniform sampler2D Level7;
layout(set=NPGS_CAMERA_SET, binding=8) uniform sampler2D Art1;
layout(set=NPGS_CAMERA_SET, binding=9) uniform sampler2D Art2;
layout(set=NPGS_CAMERA_SET, binding=10) uniform sampler2D Art3;
layout(set=NPGS_CAMERA_SET, binding=11) uniform sampler2D Art4;
layout(set=NPGS_CAMERA_SET, binding=12) uniform sampler2D Art5;
layout(set=NPGS_CAMERA_SET, binding=13) uniform sampler2D Art6;
layout(set=NPGS_CAMERA_SET, binding=14) uniform sampler2D Art7;
layout(set=NPGS_CAMERA_SET, binding=15) uniform sampler2D Art8;
#include "CameraSettings.glsl"
layout(std430, set=NPGS_CAMERA_SET, binding=17) readonly buffer CameraMeterBuffer { vec4 Meter; };
layout(set=NPGS_CAMERA_SET, binding=18) uniform sampler2D LocalHistory;
layout(set=NPGS_CAMERA_SET, binding=19) uniform sampler2D SceneRadiance;
layout(set=NPGS_CAMERA_SET, binding=20) uniform sampler2D CurvedRadiance;

vec3 ReadExposed(vec2 uv)
{
    vec2 halfPixel = 0.5 / vec2(textureSize(Optical, 0));
    vec3 color = max(textureLod(Optical, clamp(uv, halfPixel, 1.0-halfPixel), 0.0).rgb, vec3(0));
    return min(color, vec3(1e30 * exp2(-Meter.x))) * exp2(Meter.x);
}

vec3 ReadSmoothBloom(sampler2D image, vec2 uv)
{
    vec2 size = vec2(textureSize(image, 0));
    vec2 position = uv * size - 0.5;
    vec2 base = floor(position);
    vec2 f = position - base;
    vec2 g = 1.0 - f;
    vec2 w0 = g * g * g / 6.0;
    vec2 w1 = (3.0 * f * f * f - 6.0 * f * f + 4.0) / 6.0;
    vec2 w2 = (-3.0 * f * f * f + 3.0 * f * f + 3.0 * f + 1.0) / 6.0;
    vec2 w3 = f * f * f / 6.0;
    vec2 a = w0 + w1;
    vec2 b = w2 + w3;
    vec2 p0 = (base - 0.5 + w1 / a) / size;
    vec2 p1 = (base + 1.5 + w3 / b) / size;
    // 四次双线性读取重建非负三次 B 样条；跨低分辨率格边界的一阶、二阶导数连续。
    return a.y * (a.x * textureLod(image, p0, 0.0).rgb
        + b.x * textureLod(image, vec2(p1.x, p0.y), 0.0).rgb)
        + b.y * (a.x * textureLod(image, vec2(p0.x, p1.y), 0.0).rgb
        + b.x * textureLod(image, p1, 0.0).rgb);
}

// Nonnegative, compact profile. Its value and slope vanish at three texels.
vec2 GlowWeight(vec2 offset)
{
    vec2 u = offset * offset / 9.0;
    vec2 edge = 1.0 - u;
    return edge * edge * (edge + 1.5 * u * u);
}

vec3 ReadGlowCore(sampler2D image, vec2 uv)
{
    vec2 size = vec2(textureSize(image, 0));
    vec2 position = uv * size - 0.5;
    vec2 base = floor(position);
    vec2 f = position - base;
    // Pair adjacent positive weights along both axes. Each pair has
    // nonzero mass even when the outside tap lies on the support edge.
    vec2 w1 = GlowWeight(f + 1.0);
    vec2 w3 = GlowWeight(f - 1.0);
    vec2 w5 = GlowWeight(f - 3.0);
    vec2 a = GlowWeight(f + 2.0) + w1;
    vec2 b = GlowWeight(f) + w3;
    vec2 c = GlowWeight(f - 2.0) + w5;
    vec2 p0 = (base - 1.5 + w1 / a) / size;
    vec2 p1 = (base + 0.5 + w3 / b) / size;
    vec2 p2 = (base + 2.5 + w5 / c) / size;
    vec2 total = a + b + c;
    a /= total;
    b /= total;
    c /= total;
    return a.y * (a.x * textureLod(image, p0, 0.0).rgb
        + b.x * textureLod(image, vec2(p1.x, p0.y), 0.0).rgb
        + c.x * textureLod(image, vec2(p2.x, p0.y), 0.0).rgb)
        + b.y * (a.x * textureLod(image, vec2(p0.x, p1.y), 0.0).rgb
        + b.x * textureLod(image, p1, 0.0).rgb
        + c.x * textureLod(image, vec2(p2.x, p1.y), 0.0).rgb)
        + c.y * (a.x * textureLod(image, vec2(p0.x, p2.y), 0.0).rgb
        + b.x * textureLod(image, vec2(p1.x, p2.y), 0.0).rgb
        + c.x * textureLod(image, p2, 0.0).rgb);
}

vec3 EvaluateCamera(vec2 uv, ivec2 size)
{
    vec3 color = ReadExposed(uv);
    bool localHdr = HdrMode == 2 && (SensorEnabled == 0 || SensorMode != 0);
    vec3 effects = vec3(0.0);
    if (localHdr)
    {
        vec3 source = HdrBeforeLens != 0 ? textureLod(CurvedRadiance, uv, 0.0).rgb
            : textureLod(SceneRadiance, uv, 0.0).rgb;
        vec3 direct = max(source, vec3(0.0)) * DirectTransmission;
        direct = min(direct, vec3(1e30 * exp2(-Meter.x))) * exp2(Meter.x);
        effects = max(color - direct, vec3(0.0));
        color = direct;
    }
    if (SensorEnabled != 0)
    {
        // 满阱容量归一为 1；泄漏份额向同列邻像素分配，其余由抗溢出排走。
        if (SensorBloom != 0.0)
        {
            vec3 leaked = vec3(0);
            for (int i=-4; i<=4; ++i)
                leaked += max(ReadExposed(uv+vec2(0,float(i)*2.0/float(size.y)))-vec3(1),vec3(0))
                    * float(5-abs(i))/25.0;
            effects += SensorBloom * leaked;
        }
        // 饱和模拟丢失高光；可视化支路保留原辐亮度，溢出只作为附加外观。
        color = SensorMode == 0 ? min(color,vec3(1)) : color;
    }
    // 饱和后的大圆亮区：阈值驱动的各向同性扩散近似，与线性镜头核分离。
    if (Glow > 0.0)
    {
        // Fit the original radial falloff while preserving DC and width.
        vec3 glow = 0.47878020 * ReadGlowCore(Level4, uv)
            + 0.42873156 * ReadSmoothBloom(Level6, uv)
            + 0.09248824 * ReadSmoothBloom(Level7, uv);
        effects += Glow * glow;
    }
    // 旧 Bloom 的八级权重及无阈值输入，独立于满阱溢出与统一色调映射。
    if (ArtisticBloom > 0.0)
        effects += ArtisticBloom * (textureLod(Art1, uv, 0.0).rgb + 1.5 * textureLod(Art2, uv, 0.0).rgb
            + textureLod(Art3, uv, 0.0).rgb + 1.5 * ReadSmoothBloom(Art4, uv) + 1.8 * ReadSmoothBloom(Art5, uv)
            + ReadSmoothBloom(Art6, uv) + ReadSmoothBloom(Art7, uv) + ReadSmoothBloom(Art8, uv));
    if (localHdr)
    {
        // 局部 log 亮度压缩：保留细节层，压缩大尺度明暗差异。
        float base = clamp(textureLod(LocalHistory, uv, 0).r + Meter.x, -96.0, 96.0);
        // 低分辨率历史可能漏掉细像；逐像素约束细节跨度，避免漏压高光或暗边反转。
        float pixelLog = log2(max(dot(color, vec3(0.2126,0.7152,0.0722)), 1e-30));
        base = clamp(base, pixelLog - 1.5, pixelLog + 1.5);
        // 围绕测得的全局亮度压缩局部差异，均匀暗天空不会被自动拉到中灰。
        float anchor = clamp(Meter.y + Meter.x, -96.0, 96.0);
        float relative = base - anchor;
        float compressed = anchor + relative / (1.0 + abs(relative) / max(LocalRange, 0.1));
        if (relative >= 0.0)
        {
            // 大片黑天空不应把明亮天体压回黑色；高光压缩锚点至少为显示中灰。
            float highlight = max(0.0, base - max(anchor, log2(0.18)));
            compressed = base - highlight + highlight / (1.0 + highlight / max(LocalRange, 0.1));
        }
        float gain = exp2(clamp(LocalContrast * (compressed - base), -96.0, MaxShadowBoost));
        color = min(color, vec3(1e30 / max(gain,1.0))) * gain;
        if (ScatterDisplayLimit > 0.0)
        {
            // 只在 HDR 可视化中约束镜头/过曝外观，避免物理散射遮住整片暗背景。
            float luminance = dot(effects, vec3(0.2126,0.7152,0.0722));
            effects *= ScatterDisplayLimit / (ScatterDisplayLimit + luminance);
        }
    }
    return color + effects;
}

#endif

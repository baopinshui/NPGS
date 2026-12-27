#ifndef NPGS_GIANT_STAR
#define NPGS_GIANT_STAR

#include "GiantStarNoise.glsl"

// wcKSzG「任意温度低密度巨星」。颜色为原作经验模板，尚未标定为 SI 辐射亮度。
const float GiantStarPi = 3.141592653589;
const float GiantStarFlareRatio = 0.2;
const float GiantStarNoiseExtent = 0.675;

struct GiantStarParameters
{
    float BaseRadius;
    float Temperature;   // K；高温颜色沿用原作的 HSV 映射和 15000 K 上限。
    float Density;       // 原作 Rho，无量纲效果参数。
    float Time;          // 原作 iTime；由调用方提供，不读取全局 uniform。
    float TimeScale;
};

struct GiantStarSample
{
    vec3 Emission;
    float Opacity;       // 每单位归一化路径长度的原作 alpha 增量系数。
};

struct GiantStarResult
{
    vec3 Color;
    float Opacity;
    float Transmission;
};

float GiantStarBoundRadius(float baseRadius)
{
    return baseRadius * (1.0 + GiantStarNoiseExtent * GiantStarFlareRatio);
}

vec3 GiantStarRgbToHsv(vec3 color)
{
    vec4 k = vec4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    vec4 p = mix(vec4(color.bg, k.wz), vec4(color.gb, k.xy), step(color.b, color.g));
    vec4 q = mix(vec4(p.xyw, color.r), vec4(color.r, p.yzx), step(p.x, color.r));
    float difference = q.x - min(q.w, q.y);
    const float epsilon = 1e-10;
    return vec3(abs(q.z + (q.w - q.y) / (6.0 * difference + epsilon)),
                difference / (q.x + epsilon), q.x);
}

vec3 GiantStarHsvToRgb(vec3 color)
{
    vec4 k = vec4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
    vec3 p = abs(fract(color.xxx + k.xyz) * 6.0 - k.www);
    return color.z * mix(k.xxx, clamp(p - k.xxx, 0.0, 1.0), color.y);
}

vec3 GiantStarTemperatureColor(float temperature)
{
    if (temperature < 700.01)
    {
        return vec3(0.0);
    }

    float exponent = (temperature - 6500.0) / (6500.0 * temperature * 2.2);
    vec3 color = exp(vec3(2.05539304e4, 2.63463675e4, 3.30145739e4) * exponent);
    float scale = 1.0 / max(max(color.r, color.g), color.b);
    if (temperature < 1000.0)
    {
        scale *= (temperature - 700.0) / 300.0;
    }
    return color * scale;
}

// position 是以恒星中心为原点、沿恒星自身轴的坐标，与 BaseRadius 使用相同长度单位。
GiantStarSample SampleGiantStar(vec3 position, GiantStarParameters parameters)
{
    GiantStarSample sampleValue = GiantStarSample(vec3(0.0), 0.0);
    if (!(parameters.BaseRadius > 0.0) || parameters.Density < 0.0
        || parameters.Temperature < 0.0)
    {
        return sampleValue;
    }

    float radius = length(position) / parameters.BaseRadius;
    if (radius >= 1.0 + GiantStarNoiseExtent * GiantStarFlareRatio)
    {
        return sampleValue;
    }

    vec3 normalizedPosition = position / parameters.BaseRadius;
    float time = parameters.TimeScale * parameters.Time;
    float noiseTime = 0.3 * (time - 10.0 * radius);
    float noise = 0.4 * GiantStarNoise(6.1145 * vec4(normalizedPosition, noiseTime));
    noise += 0.5 * GiantStarNoise(3.1919 * vec4(normalizedPosition, noiseTime));
    noise += 0.2 * GiantStarNoise(10.8101 * vec4(normalizedPosition, noiseTime));
    noise += 0.25 * GiantStarNoise(20.8101 * vec4(normalizedPosition, 0.5 * noiseTime));
    noise *= 0.5;

    // 1 - (noise - (r/R - 1)/flareRatio)*flareRatio = r/R - noise*flareRatio。
    float effectiveRadius = radius - GiantStarFlareRatio * noise;
    if (effectiveRadius >= 1.0)
    {
        return sampleValue;
    }

    float temperature = min(parameters.Temperature, 3500.0);
    float densityRoot = sqrt(parameters.Density);
    float densityFourthRoot = sqrt(densityRoot);
    float intensity = (0.5 + noise) * (1.0 - effectiveRadius);
    if (effectiveRadius > 0.7)
    {
        float edge = (8.8 * 2.0 / 3.0) * GiantStarPi * (effectiveRadius - 0.7);
        intensity *= max(1.0 - 0.2 * floor(edge), 0.0);
    }

    // 基础气体、外侧亮光与外壳。
    vec3 emission = intensity * 12.0 * effectiveRadius
        * vec3(min(1.0, 0.0003333 * temperature), 0.0, 0.0);
    if (effectiveRadius > 0.78)
    {
        emission += intensity * 10.0 * pow(0.8 + noise, 8.0)
            * vec3(1.0, 0.0001 * temperature, 0.0);
    }
    if (effectiveRadius < 0.9)
    {
        float shellOffset = 0.78 - effectiveRadius;
        emission += 0.3 / (1000.0 * shellOffset * shellOffset + 1.0)
            * 3.6 * GiantStarTemperatureColor(0.56 * temperature);
    }

    float opacity = 0.0;
    if (effectiveRadius < 0.78)
    {
        float modulation = 800.0 / (1.0 + pow(16.0 * radius, 4.0));
        float corePhase = -20.0 * effectiveRadius * effectiveRadius + 10.0 * 0.78 * 0.78;
        // 原作在球心除零；仅该点取固定径向，不改变非零半径的噪声坐标。
        vec3 radial = radius > 0.0 ? normalizedPosition / radius : vec3(0.0, 0.0, 1.0);

        float broadNoise = GiantStarNoise(vec4(8.434 * sqrt(densityFourthRoot) * radial,
            94.87 * densityRoot * corePhase - 10.0 * 0.78 * 0.78 + time));
        emission += 7900.0 * densityRoot
            * min(5.0, modulation * max(1.0 - 10.0 * radius * abs(broadNoise), 0.0))
            * 3.2 * GiantStarTemperatureColor(0.6 * temperature);

        float fineNoise = GiantStarNoise(vec4(53.35 * densityFourthRoot * radial,
            10.67 * densityFourthRoot * corePhase - 10.0 * 0.78 * 0.78 + time));
        emission += 270.0 * densityFourthRoot
            * min(0.08, modulation * max(1.0 - 8.0 * abs(fineNoise), 0.0))
            * 3.2 * GiantStarTemperatureColor(0.54 * temperature);

        float core = 9.0 * (0.78001 - effectiveRadius);
        emission += core * GiantStarTemperatureColor(0.425 * temperature);
        opacity = core * pow(1e5 * parameters.Density, 0.36);
    }

    float densityScale = max(0.7, 0.7 * pow(1e5 * parameters.Density, 0.3));
    sampleValue.Emission = emission * densityScale;
    sampleValue.Opacity = opacity * densityScale;
    return sampleValue;
}

// HSV 中的 epsilon 使调色与步长缩放不能逐位交换；保留先乘步长、再调色的顺序。
void AccumulateGiantStar(GiantStarSample sampleValue, float stepLength,
                        GiantStarParameters parameters, inout GiantStarResult result)
{
    float normalizedStep = stepLength / parameters.BaseRadius;
    vec3 color = sampleValue.Emission * normalizedStep;
    float opacity = sampleValue.Opacity * normalizedStep;
    if (parameters.Temperature > 3500.0)
    {
        vec3 referenceHsv = GiantStarRgbToHsv(GiantStarTemperatureColor(3500.0));
        vec3 targetHsv = GiantStarRgbToHsv(
            GiantStarTemperatureColor(min(parameters.Temperature, 15000.0)));
        vec3 hsv = GiantStarRgbToHsv(color);
        hsv.x = mod(hsv.x + 1.15 * (targetHsv.x - referenceHsv.x), 1.0);
        hsv.y *= min(1.0, pow(targetHsv.y / referenceHsv.y, 0.8));
        color = GiantStarHsvToRgb(hsv);
    }

    result.Color += color * result.Transmission;
    result.Transmission *= 1.0 - clamp(opacity, 0.0, 1.0);
    result.Opacity = 1.0 - result.Transmission;
}

// 正式场景按当前光路弦段积分；不越过下一个时空/物体边界，不用固定透射率截止。
GiantStarResult TraceGiantStarSegment(vec3 origin, vec3 direction, float maximum,
                                    GiantStarParameters parameters, float firstStepFraction)
{
    GiantStarResult result = GiantStarResult(vec3(0.0), 0.0, 1.0);
    vec3 normalizedOrigin = origin / parameters.BaseRadius;
    float along = dot(direction, normalizedOrigin);
    vec3 perpendicular = normalizedOrigin - direction * along;
    float bound = GiantStarBoundRadius(1.0);
    float discriminant = bound * bound - dot(perpendicular, perpendicular);
    if (discriminant <= 0.0) return result;
    float halfChord = sqrt(discriminant);
    float first = max(along, -halfChord);
    float last = min(halfChord, along + maximum / parameters.BaseRadius);
    for (int index = 0; index < 24 && first < last && result.Transmission > 0.0; ++index)
    {
        float stepLength = min(0.1 * (index == 0 ? firstStepFraction : 1.0), last - first);
        vec3 position = perpendicular + direction * (first + 0.5 * stepLength);
        GiantStarSample sampleValue = SampleGiantStar(position * parameters.BaseRadius, parameters);
        AccumulateGiantStar(sampleValue, stepLength * parameters.BaseRadius, parameters, result);
        first += stepLength;
    }
    return result;
}
#endif

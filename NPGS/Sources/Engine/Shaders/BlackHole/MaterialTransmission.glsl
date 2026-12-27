#ifndef NPGS_MATERIAL_TRANSMISSION
#define NPGS_MATERIAL_TRANSMISSION
#include "../Common/Radiometry.h"

// 单独保存剩余透射率，不能从接近 1 的 float 不透明度相减恢复微弱透光。
// 未知后方辐亮度上界时，只允许严格不透光终止，不采用固定 1%/0.1% 阈值。
float MaterialTransmission = 1.0;

vec3 MaterialReddenedEmission(vec3 emission, float transmission, float reddening, float saturation)
{
    float peak = max(max(emission.r, emission.g), emission.b);
    if (!(peak > 0.0) || !(transmission > 0.0)) return vec3(0.0);
    vec3 exponent = vec3(1.0, 1.0 + 2.0 * reddening, 1.0 + 5.0 * reddening);
    float commonExponent = min(min(exponent.r, exponent.g), exponent.b);
    // 颜色比例先约去共同透射因子；不能用接近下溢的累计亮度作除数。
    vec3 weight = (emission / max(peak, 1e-30)) * pow(vec3(transmission), exponent - commonExponent);
    weight /= max(max(max(weight.r, weight.g), weight.b), 1e-30);
    vec3 color = weight / max(dot(weight, vec3(1.0)), 1e-30);
    color = ThermalSaturation(color, saturation);
    return color * (dot(emission, vec3(1.0)) * pow(transmission, exponent.g));
}

bool MaterialIsOpaque()
{
    return MaterialTransmission <= 0.0;
}

void ApplyMaterialOpacity(inout vec4 color, float opacity)
{
    MaterialTransmission *= 1.0 - clamp(opacity, 0.0, 1.0);
    color.a = 1.0 - MaterialTransmission;
}
#endif

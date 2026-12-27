#pragma once
#include <algorithm>

#include <cmath>

namespace Npgs::World
{
// R Dor 表面重整约 33 天（arXiv:2409.06785）。固定相对胞元尺度、速度按
// sqrt(T) 缩放是巨星渲染标定；保留原模板 TimeScale=0.5 和所有无量纲噪声系数。
inline double GiantAnimationInputRate(double RadiusMeters, double Temperature)
{
    double TurnoverSeconds = (33.0 * 86400.0) * (RadiusMeters / (298.0 * 6.957e8))
        * std::sqrt(2710.0 / Temperature);
    return 2.0 / (1.83435 * TurnoverSeconds);
}

inline float GiantAnimationClockRatio(double RadiusMeters, double Temperature)
{
    return float((RadiusMeters / 299792458.0) * GiantAnimationInputRate(RadiusMeters, Temperature));
}

template <typename Scalar>
struct alignas(sizeof(Scalar) * 4) TWorldSingleMaterial
{
    Scalar InnerRadius = 0.0;
    Scalar OuterRadius = 0.0;
    Scalar Thickness = 0.0;
    Scalar Flare = 0.0;
    Scalar AccretionRate = 0.0;
    Scalar DiskBrightness = 0.0;
    Scalar DiskOpacity = 0.0;
    Scalar DiskSaturation = 0.0;
    Scalar JetBrightness = 0.0;
    Scalar JetSaturation = 0.0;
    Scalar MaterialCharge = 0.0;
    Scalar PhotonRingBoost = 0.0;
    Scalar Reddening = 0.0;
    Scalar RedshiftColor = 0.0;
    Scalar RedshiftIntensity = 0.0;
    Scalar Enabled = 0.0;
};

inline float CompactSourceRadius(const TWorldSingleMaterial<float>& Material)
{
    float Radius = Material.OuterRadius > Material.InnerRadius
        ? std::max(1.2f * Material.OuterRadius, Material.Thickness + std::max(0.0f, Material.Flare * Material.OuterRadius)) : 0.0f;
    if (Material.AccretionRate >= 0.01f && Material.JetBrightness > 0.0f)
        Radius = std::max(Radius, std::hypot(30.0f * Material.InnerRadius, 8.8f * Material.InnerRadius));
    return Radius;
}

}

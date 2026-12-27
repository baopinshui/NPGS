#pragma once
#include "DenseSurfaceParameters.h"
#include "Engine/Shaders/Common/Radiometry.h"
#include <glm/glm.hpp>

namespace Npgs::World
{
// B(T*g) 的解析对数导数；只求谱的二阶 Doppler 矩，不追踪或采样光路。
inline glm::dvec3 DenseSurfaceMeanRadiance(double Temperature, double Shift, double Variance,
    const FDenseSurfaceRadiometry& Settings)
{
    if (!(Temperature > 0.0) || Settings.Brightness == 0.0) return glm::dvec3(0.0);
    double C = Settings.ShiftColorExponent;
    double Q = Settings.ShiftIntensityExponent - 4.0 * C;
    double Observed = Temperature * std::pow(Shift, C);
    constexpr double K = 4.08540708401;
    double Coordinate = (std::log2(std::max(Observed, 100.0)) - 6.64385618977) * K;
    int Index = int(std::clamp(std::floor(Coordinate), 0.0, 94.0));
    double T = std::clamp(Coordinate - Index, 0.0, 1.0);
    glm::dvec3 A = Radiometry::ThermalLogXyz[Index], B = Radiometry::ThermalLogXyz[Index + 1];
    glm::dvec3 DA = Radiometry::ThermalLogSlope[Index], DB = Radiometry::ThermalLogSlope[Index + 1];
    glm::dvec3 C2 = 3.0 * (B - A) - 2.0 * DA - DB;
    glm::dvec3 C3 = 2.0 * (A - B) + DA + DB;
    glm::dvec3 Logarithm = A + T * (DA + T * (C2 + T * C3));
    glm::dvec3 Slope = K * (DA + T * (2.0 * C2 + 3.0 * T * C3));
    glm::dvec3 Curvature = (K * K / std::log(2.0)) * (2.0 * C2 + 6.0 * T * C3);
    if (Observed < 100.0) { Slope = glm::dvec3(0.0); Curvature = glm::dvec3(0.0); }
    if (Observed > 1e9) { Slope = glm::dvec3(1.0); Curvature = glm::dvec3(0.0); }
    glm::dvec3 Power = Q + C * Slope;
    glm::dvec3 Xyz = glm::exp2(Logarithm) * std::max(1.0, Observed / 1e9)
        * (1.0 + 0.5 * Variance * (Power * (Power + 1.0) + C * C * Curvature));
    glm::dvec3 Color(3.2404542 * Xyz.x - 1.5371385 * Xyz.y - 0.4985314 * Xyz.z,
        -0.9692660 * Xyz.x + 1.8760108 * Xyz.y + 0.0415560 * Xyz.z,
        0.0556434 * Xyz.x - 0.2040259 * Xyz.y + 1.0572252 * Xyz.z);
    return glm::max(Color, glm::dvec3(0.0)) * double(Settings.Brightness)
        * std::pow(Temperature / 6000.0, Settings.BlackbodyExponent - 4.0) * std::pow(Shift, Q);
}

inline glm::dvec4 DenseSurfaceEstimate(double Radius, double A, double Temperature, double Cosine,
    const FDenseSurfaceRadiometry& Settings)
{
    if (Radius <= 0.0 || (std::abs(A) <= 0.5 && Radius <= 0.5 + std::sqrt(0.25 - A * A)))
        return glm::dvec4(0.0); // 与单洞表面相同的外部可见条件。

    // 远景用 Kerr 径向势的解析投影椭圆估计面积；小表面用外层包络避免切向式的极点。
    auto Image = DenseSurfaceEllipse(std::max(Radius, 1.5), A, Cosine);
    double Area = 3.14159265358979323846 * Image.Horizontal * Image.Vertical;
    double Delta = Radius * Radius - Radius + A * A;
    double SigmaMean = Radius * Radius + 0.25 * A * A * (1.0 + Cosine * Cosine);
    double Sine = std::sqrt(1.0 - Cosine * Cosine);
    double Denominator = Radius * Radius + A * A;
    double Shift = std::sqrt(Delta * SigmaMean) / (Denominator + A * Sine * Image.Center);

    // 表面角速度仍为 a/(R²+a²)。未分辨盘面的 Doppler 二阶矩同时作用于色温和光量。
    double Velocity = A * std::sqrt(Delta) * Sine / Denominator;
    double Variance = Velocity * Velocity * 0.25;
    // 与近景纹理的零噪声模板相同，温度调制为 0.8；不声称精确平均非线性纹理。
    auto Radiance = DenseSurfaceMeanRadiance(0.8 * Temperature, Shift, Variance, Settings);
    return glm::dvec4(Radiance, 1.0) * Area;
}
}

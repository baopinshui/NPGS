#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <stdexcept>
#include "Engine/Shaders/Materials/PlanetTerrain.h"

namespace Npgs::World
{
struct FPlanetGeologyPhysical
{
    float ContinentalFraction = -1.0f; // 负值启用类型先验；不是由矿脉质量反演地壳。
    float ContinentalThickness = 35000.0f;
    float OceanicThickness = 7000.0f;
    float ContinentalTransitionWidth = 0.5203957f; // SRTM15+全球高度分布标定的陆架过渡先验。
    float ContinentalDensity = 2840.361f;
    float OceanicDensity = 2900.0f;
    float MantleDensity = 3300.0f;
    float WaterLoadRelaxation = 1.0f; // 0刚性/1完全均衡；海水负载只降低岩面。
    std::uint32_t Provenance = 0;
};

inline glm::vec4 MakePlanetGeology(const FPlanetGeologyPhysical& Physical, std::uint32_t Seed,
    double Radius, double Relief, double Gravity, int Type)
{
    double Fraction = Physical.ContinentalFraction >= 0 ? Physical.ContinentalFraction
        : (Type == 1 || Type == 4 ? 0.4 : 0.0);
    if (!(Fraction >= 0 && Fraction <= 1 && Physical.MantleDensity > 0
        && Physical.WaterLoadRelaxation >= 0 && Physical.WaterLoadRelaxation <= 1
        && Physical.ContinentalTransitionWidth > 0))
        throw std::invalid_argument("Invalid planetary crust model");
    if (!(Fraction > 0 && Relief > 0)) return glm::vec4(0);
    // 地壳承载厚度以相同岩静压连续缩放；端元厚度/密度是显式先验，可输入覆盖。
    double ThicknessScale = 9.80665 / Gravity;
    double Continental = Physical.ContinentalThickness * ThicknessScale;
    double Oceanic = Physical.OceanicThickness * ThicknessScale;
    Continental /= 1.0 + 8.0 * Continental / Radius;
    Oceanic /= 1.0 + 8.0 * Oceanic / Radius;
    double Contrast = Continental * (1.0 - Physical.ContinentalDensity / Physical.MantleDensity)
        - Oceanic * (1.0 - Physical.OceanicDensity / Physical.MantleDensity);
    if (!(Contrast > 0)) return glm::vec4(0);
    constexpr unsigned Samples = 2048;
    std::array<float, Samples> Field;
    for (unsigned I = 0; I < Samples; ++I)
    {
        double Z = 1.0 - 2.0 * (I + .5) / Samples;
        double R = std::sqrt((1-Z)*(1+Z)), Phi = 2.39996322972865332 * I;
        Field[I] = PlanetTerrain::PlanetContinentField(glm::vec3(R*std::cos(Phi), R*std::sin(Phi), Z), Seed).w;
    }
    std::sort(Field.begin(), Field.end());
    // 解平滑端元的面积均值；过渡陆架不额外创造大陆面积。
    float Width = Physical.ContinentalTransitionWidth;
    float Lower = Field.front() - Width, Upper = Field.back() + Width;
    for (unsigned Iteration = 0; Iteration < 32; ++Iteration)
    {
        float Threshold = .5f * (Lower + Upper);
        double Area = 0;
        for (float Value : Field)
        {
            double U = std::clamp(double((Value - Threshold) / Width + .5f), 0.0, 1.0);
            Area += U*U*U*(U*(6*U-15)+10) / Samples;
        }
        if (Area > Fraction) Lower = Threshold;
        else Upper = Threshold;
    }
    return glm::vec4(Contrast / Relief, .5f*(Lower+Upper), Width, Fraction);
}

struct FPlanetHypsometry
{
    double Mean = 0.0;
    double SeaLevel = 0.0;
    double OceanFraction = 0.0;
    double Minimum = 0.0;
    double Maximum = 0.0;
};

// 地形空间统计只在物理模型改变时构造；等立体角节点对应同心密度椭球的体积雅可比。
// 海量以每立体角的完整径向体积计算，不能以 sqrt(水深/起伏) 任意指定覆盖率。
inline FPlanetHypsometry MakePlanetHypsometry(std::uint32_t Seed, double Radius,
    double Relief, double EquivalentDepth, glm::vec4 Geology = glm::vec4(0), double LoadAmplification = 1.0,
    glm::vec4 Evolution = glm::vec4(0))
{
    constexpr unsigned Samples = 2048;
    constexpr double GoldenAngle = 2.39996322972865332;
    std::array<double, Samples> Heights;
    FPlanetHypsometry Result;
    for (unsigned I = 0; I < Samples; ++I)
    {
        double Z = 1.0 - 2.0 * (double(I) + 0.5) / Samples;
        double R = std::sqrt((1.0 - Z) * (1.0 + Z));
        double Phi = GoldenAngle * I;
        Heights[I] = PlanetTerrain::PlanetTerrainSurface(
            glm::vec3(R * std::cos(Phi), R * std::sin(Phi), Z), Seed, 0.0f, Geology, Evolution).Height * Relief;
        Result.Mean += Heights[I] / Samples;
    }
    for (auto& Height : Heights) Height -= Result.Mean;
    std::sort(Heights.begin(), Heights.end());
    Result.Minimum = Heights.front();
    Result.Maximum = Heights.back();
    if (!(EquivalentDepth > 0.0))
    {
        Result.SeaLevel = Result.Minimum;
        return Result;
    }

    // 有海时半径就是海平面。每个湿柱沿径向向内，d=水深/R，V/(q R^3)=d-d²+d³/3。
    // 从低到高扫描，前缀三阶矩使改变湿区面积时不必重新求和。
    const double A = LoadAmplification / Radius;
    double D = EquivalentDepth / Radius;
    double Volume = Samples * D * (1.0 - D * (1.0 - D / 3.0));
    double P1 = 0.0, P2 = 0.0, P3 = 0.0;
    unsigned Wet = 0;
    for (double Height : Heights)
    {
        double V = (Height - Heights.front()) * A;
        double Capacity = V * (Wet + 2.0 * P1 + P2 - V * (Wet + P1 - V * Wet / 3.0))
            - P1 - P2 - P3 / 3.0;
        if (Capacity >= Volume) break;
        ++Wet;
        P1 += V;
        P2 += V * V;
        P3 += V * V * V;
    }
    // 已知湿区后，令 y 为平均海底半径/R，三次方程化为 y³+3 Var y=K。
    // 先求正实根，再用原多项式的因式分解恢复薄层深度，避免 1-y 相消。
    double Mean = P1 / Wet;
    double Variance = std::max(0.0, P2 / Wet - Mean * Mean);
    double Third = P3 / Wet - Mean * (3.0 * P2 / Wet - 2.0 * Mean * Mean);
    double K = 1.0 - 3.0 * Volume / Wet - Third;
    double U = std::cbrt(0.5 * K + std::hypot(0.5 * K, Variance * std::sqrt(Variance)));
    double V = 1.0 + Mean - (U - Variance / U);
    V = (Volume + P1 + P2 + P3 / 3.0) / (Wet + 2.0 * P1 + P2 - V * (Wet + P1 - V * Wet / 3.0));
    double Datum = Heights.front() + V / A;
    Result.Mean += Datum;
    Result.Minimum = LoadAmplification * (Heights.front() - Datum);
    Result.Maximum = Heights.back() - Datum;
    Result.OceanFraction = double(Wet) / Samples;
    return Result;
}
}

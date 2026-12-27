#pragma once
#include "PlanetDropletOptics.h"
#include "PlanetCondensate.h"
#include "Engine/Shaders/Materials/PlanetDropletLayout.h"
#include <array>
#include <map>
#include <tuple>
#include <glm/glm.hpp>

namespace Npgs::World
{
using FPlanetDropletKey = std::tuple<EPlanetCondensate, float, float>;

struct FPlanetDropletTable
{
    std::map<FPlanetDropletKey, std::uint32_t> Indices;
    std::vector<glm::vec4> Values;
    std::vector<FPlanetDropletKey> Keys;
};

inline glm::dvec3 PlanetLiquidRefraction(EPlanetCondensate Species)
{
    // 680/550/440nm：水保留可见色散；NH3/N2仅有标称可见数据，当前不虚构色散。
    switch (Species)
    {
    case EPlanetCondensate::Water: return {1.331, 1.335, 1.340};
    case EPlanetCondensate::Ammonia: return glm::dvec3(1.325);
    case EPlanetCondensate::Nitrogen: return glm::dvec3(1.205);
    case EPlanetCondensate::Methane: return {1.2822, 1.28375, 1.2854};
    }
    return glm::dvec3(1.0);
}

inline std::uint32_t AcquirePlanetDroplet(FPlanetDropletTable& Table, EPlanetCondensate Species,
    float EffectiveRadius, float EffectiveVariance)
{
    FPlanetDropletKey Key{Species, EffectiveRadius, EffectiveVariance};
    if (auto It = Table.Indices.find(Key); It != Table.Indices.end()) return It->second;
    if (!(EffectiveVariance >= 0.0f)) throw std::invalid_argument("Negative droplet effective variance");
    constexpr double Pi = 3.14159265358979323846;
    const glm::dvec3 Wavelength(680e-9, 550e-9, 440e-9);
    auto Refraction = PlanetLiquidRefraction(Species);
    std::array<glm::dvec3, PlanetDropletAngles> Phase{};
    glm::dvec3 Extinction(0.0), Scattering(0.0), Asymmetry(0.0);
    double Volume = 0.0;
    double Sigma2 = std::log1p(double(EffectiveVariance));
    double Sigma = std::sqrt(Sigma2);
    double Center = std::log(double(EffectiveRadius)) - 2.5 * Sigma2;
    unsigned Samples = EffectiveVariance > 0.0f ? 128 : 1;
    for (unsigned Sample = 0; Sample < Samples; ++Sample)
    {
        double U = Samples > 1 ? -8.0 + 16.0 * (Sample + 0.5) / Samples : 0.0;
        double Radius = std::exp(Center + Sigma * U);
        double Weight = Samples > 1 ? std::exp(-0.5 * U * U) * 16.0 / Samples : 1.0;
        Volume += Weight * (4.0 / 3.0) * Radius * Radius * Radius;
        for (unsigned Channel = 0; Channel < 3; ++Channel)
        {
            auto Optical = MakePlanetDropletOptics(2.0 * Pi * Radius / Wavelength[Channel],
                std::complex<double>(Refraction[Channel], 0.0));
            double CrossSection = Weight * Radius * Radius;
            Extinction[Channel] += CrossSection * Optical.Extinction;
            Scattering[Channel] += CrossSection * Optical.Scattering;
            Asymmetry[Channel] += CrossSection * Optical.Scattering * Optical.Asymmetry;
            for (unsigned Angle = 0; Angle < PlanetDropletAngles; ++Angle)
            {
                double T = double(Angle) / (PlanetDropletAngles - 1);
                Phase[Angle][Channel] += CrossSection * Optical.Scattering * Optical.Phase(std::cos(Pi * T * T));
            }
        }
    }
    Asymmetry /= Scattering;
    for (auto& Value : Phase) Value = glm::log(Value / Scattering);
    // 归一化实际shader的对数插值，不只归一化离散Mie节点。
    glm::dvec3 Integral(0.0), FirstMoment(0.0), SecondMoment(0.0);
    const std::array<double, 8> Nodes{.0198550717512319,.101666761293187,
        .237233795041836,.408282678752175,.591717321247825,.762766204958164,
        .898333238706813,.980144928248768};
    const std::array<double, 8> Weights{.0506142681451881,.111190517226687,
        .156853322938944,.181341891689181,.181341891689181,.156853322938944,
        .111190517226687,.0506142681451881};
    for (unsigned Cell = 0; Cell + 1 < PlanetDropletAngles; ++Cell)
        for (unsigned I = 0; I < Nodes.size(); ++I)
        {
            double T = (Cell + Nodes[I]) / (PlanetDropletAngles - 1);
            double Theta = Pi * T * T;
            auto Value = glm::exp(glm::mix(Phase[Cell], Phase[Cell + 1], Nodes[I]));
            auto Measure = Value * (4.0 * Pi * Pi * T * std::sin(Theta) * Weights[I] / (PlanetDropletAngles - 1));
            double Cosine = std::cos(Theta);
            Integral += Measure;
            FirstMoment += Measure * Cosine;
            SecondMoment += Measure * (0.5 * (3.0 * Cosine * Cosine - 1.0));
        }
    std::uint32_t Index = std::uint32_t(Table.Values.size() / PlanetDropletStride);
    Table.Values.emplace_back(Extinction / Volume, glm::dot(Asymmetry, glm::dvec3(1.0/3.0)));
    Table.Values.emplace_back(Scattering / Volume, 0.0);
    Table.Values.emplace_back(1.0 / Integral, 0.0);
    for (auto Value : Phase) Table.Values.emplace_back(Value, 0.0);
    Table.Values.emplace_back(FirstMoment / Integral, 0.0);
    Table.Values.emplace_back(SecondMoment / Integral, 0.0);
    Table.Keys.push_back(Key);
    Table.Indices.emplace(Key, Index);
    return Index;
}
}

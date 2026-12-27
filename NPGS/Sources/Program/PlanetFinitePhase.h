#pragma once
#include "PlanetPhaseIntegral.h"
#include "Engine/Shaders/Materials/PlanetDropletLayout.h"
#include <execution>
#include <numeric>
#include <vector>

namespace Npgs::World
{
struct FPlanetFinitePhase
{
    std::vector<glm::vec4> Values;
    double AngleScale = 0.0;
    double RadiusScale = 0.0;
};

inline double PlanetFiniteRadius(const FPlanetFinitePhase& Data, double Coordinate)
{
    return Data.AngleScale * std::sqrt(std::expm1(Data.RadiusScale * Coordinate * Coordinate));
}

// Align the angular coordinate with the stellar limb. A Cartesian angle/radius
// grid must otherwise resolve the translation of the narrow forward peak.
inline glm::dvec3 PlanetFiniteRow(const FPlanetFinitePhase& Data, unsigned Row, double LimbCoordinate)
{
    double X = 0.5 * (PlanetFiniteAngles - 1) * (1.0 + LimbCoordinate);
    unsigned First = std::min(PlanetFiniteAngles - 2, unsigned(std::max(0.0, X)));
    unsigned Base = Row * PlanetFiniteAngles;
    return glm::exp(glm::mix(glm::dvec3(Data.Values[Base + First]),
        glm::dvec3(Data.Values[Base + First + 1]), X - First));
}

inline glm::dvec3 PlanetFiniteIntegral(const FPlanetFinitePhase& Data, unsigned Row,
    double Fraction, double Radius)
{
    constexpr double Pi = 3.14159265358979323846;
    const std::array<double, 4> Nodes{.0694318442029737,.330009478207572,.669990521792428,.930568155797026};
    const std::array<double, 4> Weights{.173927422568727,.326072577431273,.326072577431273,.173927422568727};
    double Minimum = -std::sqrt(Radius / Pi), Maximum = std::sqrt((Pi - Radius) / Pi);
    unsigned First = unsigned((PlanetFiniteAngles - 1) * (1.0 + Minimum) * 0.5);
    unsigned Last = std::min(PlanetFiniteAngles - 2,
        unsigned((PlanetFiniteAngles - 1) * (1.0 + Maximum) * 0.5));
    glm::dvec3 Integral(0.0);
    for (unsigned Cell = First; Cell <= Last; ++Cell)
    {
        double Begin = std::max(Minimum, 2.0 * Cell / (PlanetFiniteAngles - 1) - 1.0);
        double End = std::min(Maximum, 2.0 * (Cell + 1) / (PlanetFiniteAngles - 1) - 1.0);
        for (unsigned I = 0; I < Nodes.size(); ++I)
        {
            double U = Begin + (End - Begin) * Nodes[I];
            double Theta = Radius + Pi * U * std::abs(U);
            auto Phase = PlanetFiniteRow(Data, Row, U);
            if (Fraction > 0.0) Phase = glm::mix(Phase, PlanetFiniteRow(Data, Row + 1, U), Fraction);
            Integral += Phase * (4.0 * Pi * Pi * std::abs(U) * std::sin(Theta) * (End - Begin) * Weights[I]);
        }
    }
    return Integral;
}

inline FPlanetFinitePhase MakePlanetFinitePhase(std::span<const glm::vec4> LogPhase,
    glm::dvec3 Normalization, double EffectiveRadius)
{
    constexpr double Pi = 3.14159265358979323846;
    FPlanetFinitePhase Result;
    Result.AngleScale = 440e-9 / (2.0 * Pi * EffectiveRadius);
    Result.RadiusScale = std::log1p(std::pow((Pi / 2.0) / Result.AngleScale, 2.0));
    Result.Values.resize(PlanetFinitePhaseCount);
    std::array<unsigned, PlanetFiniteRadii> Rows;
    std::iota(Rows.begin(), Rows.end(), 0u);
    std::for_each(std::execution::par, Rows.begin(), Rows.end(), [&](unsigned Row) {
        double Radius = PlanetFiniteRadius(Result, double(Row) / (PlanetFiniteRadii - 1));
        double SolidAngle = 4.0 * Pi * std::pow(std::sin(Radius / 2.0), 2.0);
        unsigned Base = Row * PlanetFiniteAngles;
        for (unsigned Column = 0; Column < PlanetFiniteAngles; ++Column)
        {
            double U = 2.0 * Column / (PlanetFiniteAngles - 1) - 1.0;
            double Theta = std::clamp(Radius + Pi * U * std::abs(U), 0.0, Pi);
            glm::dvec3 Value;
            if (Row == 0)
            {
                double Coordinate = (LogPhase.size() - 1) * std::sqrt(Theta / Pi);
                unsigned First = std::min(unsigned(LogPhase.size() - 2), unsigned(Coordinate));
                Value = glm::exp(glm::mix(glm::dvec3(LogPhase[First]), glm::dvec3(LogPhase[First + 1]),
                    Coordinate - First)) * Normalization;
            }
            else Value = IntegratePlanetPhaseCap(LogPhase, Normalization, Theta, Radius) / SolidAngle;
            Result.Values[Base + Column] = glm::vec4(glm::log(Value), 0.0);
        }
        auto Integral = glm::log(PlanetFiniteIntegral(Result, Row, 0.0, Radius));
        for (unsigned Column = 0; Column < PlanetFiniteAngles; ++Column)
            Result.Values[Base + Column] -= glm::vec4(Integral, 0.0);
    });
    std::array<unsigned, PlanetFiniteNormalizations> Corrections;
    std::iota(Corrections.begin(), Corrections.end(), 0u);
    std::for_each(std::execution::par, Corrections.begin(), Corrections.end(), [&](unsigned I) {
        double Coordinate = double(I) / (PlanetFiniteNormalizations - 1);
        double Position = Coordinate * (PlanetFiniteRadii - 1);
        unsigned Row = std::min(PlanetFiniteRadii - 2, unsigned(Position));
        auto Integral = PlanetFiniteIntegral(Result, Row, Position - Row, PlanetFiniteRadius(Result, Coordinate));
        Result.Values[PlanetFiniteNormalizationOffset + I] = glm::vec4(1.0 / Integral, 0.0);
    });
    return Result;
}

inline glm::dvec3 ReadPlanetFinitePhase(const FPlanetFinitePhase& Data, double Theta, double Radius)
{
    constexpr double Pi = 3.14159265358979323846;
    double Coordinate = std::sqrt(std::log1p(std::pow(Radius / Data.AngleScale, 2.0)) / Data.RadiusScale);
    double Position = Coordinate * (PlanetFiniteRadii - 1);
    unsigned Row = std::min(PlanetFiniteRadii - 2, unsigned(Position));
    double Offset = (Theta - Radius) / Pi;
    double Limb = std::copysign(std::sqrt(std::abs(Offset)), Offset);
    auto Phase = glm::mix(PlanetFiniteRow(Data, Row, Limb), PlanetFiniteRow(Data, Row + 1, Limb), Position - Row);
    double N = Coordinate * (PlanetFiniteNormalizations - 1);
    unsigned First = std::min(PlanetFiniteNormalizations - 2, unsigned(N));
    return Phase * glm::mix(glm::dvec3(Data.Values[PlanetFiniteNormalizationOffset + First]),
        glm::dvec3(Data.Values[PlanetFiniteNormalizationOffset + First + 1]), N - First);
}
}

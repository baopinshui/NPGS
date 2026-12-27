#pragma once
#include <array>
#include <span>
#include <glm/glm.hpp>
#include <algorithm>
#include <cmath>

namespace Npgs::World
{
// Integral of an axisymmetric phase function over a spherical cap. Integrate
// rings around the scattering axis; the ring's covered azimuth is analytic.
// The phase interpolation is exactly the one used by PlanetCloudPhase.
inline glm::dvec3 IntegratePlanetPhaseCap(std::span<const glm::vec4> LogPhase, glm::dvec3 Normalization,
    double CenterAngle, double CapRadius)
{
    constexpr double Pi = 3.14159265358979323846;
    if (!(CapRadius > 0.0)) return glm::dvec3(0.0);
    if (CapRadius >= Pi) return glm::dvec3(1.0);
    unsigned Angles = unsigned(LogPhase.size());
    double Low = std::max(0.0, CenterAngle - CapRadius);
    double High = std::min(Pi, CenterAngle + CapRadius);
    double SinCenter = std::sin(CenterAngle);
    const std::array<double, 8> Nodes{.0198550717512319,.101666761293187,
        .237233795041836,.408282678752175,.591717321247825,.762766204958164,
        .898333238706813,.980144928248768};
    const std::array<double, 8> Weights{.0506142681451881,.111190517226687,
        .156853322938944,.181341891689181,.181341891689181,.156853322938944,
        .111190517226687,.0506142681451881};
    glm::dvec3 Result(0.0);
    auto First = unsigned(std::sqrt(Low / Pi) * (Angles - 1));
    auto Last = std::min(Angles - 2,
        unsigned(std::sqrt(High / Pi) * (Angles - 1)));
    for (unsigned Cell = First; Cell <= Last; ++Cell)
    {
        double U = double(Cell) / (Angles - 1);
        double V = double(Cell + 1) / (Angles - 1);
        double Begin = std::max(Low, Pi * U * U);
        double End = std::min(High, Pi * V * V);
        if (!(End > Begin)) continue;
        // A cap that contains a pole has an additional full-ring boundary.
        // Split there as well as at phase cells before removing endpoint cusps.
        const std::array<double, 4> Cuts{Begin, std::clamp(CapRadius - CenterAngle, Begin, End),
            std::clamp(2.0 * Pi - CenterAngle - CapRadius, Begin, End), End};
        for (unsigned Piece = 0; Piece < 3; ++Piece)
        {
            double Left = Cuts[Piece], Right = Cuts[Piece + 1];
            if (!(Right > Left)) continue;
            for (unsigned Sample = 0; Sample < Nodes.size(); ++Sample)
            {
                // This change of variables removes the square-root cap-edge cusp.
                double Phi = Pi * Nodes[Sample];
                double Theta = Left + 0.5 * (Right - Left) * (1.0 - std::cos(Phi));
                double Measure = 0.5 * (Right - Left) * Pi * std::sin(Phi) * Weights[Sample];
                double SinTheta = std::sin(Theta);
                double Ring = 1.0;
                if (CenterAngle > 0.0 && CenterAngle < Pi)
                {
                    double Difference = Theta - CenterAngle;
                    double HalfChord2 = std::sin(0.5 * (CapRadius + Difference))
                        * std::sin(0.5 * (CapRadius - Difference)) / (SinCenter * SinTheta);
                    // Compute the azimuth half chord directly. acos(1-epsilon)
                    // loses the entire angular measure of a small distant star.
                    Ring = 2.0 * std::asin(std::sqrt(std::clamp(HalfChord2, 0.0, 1.0))) / Pi;
                }
                double Coordinate = std::sqrt(Theta / Pi) * (Angles - 1);
                auto Phase = glm::exp(glm::mix(glm::dvec3(LogPhase[Cell]),
                    glm::dvec3(LogPhase[Cell + 1]), Coordinate - Cell));
                Result += Phase * (2.0 * Pi * SinTheta * Ring * Measure);
            }
        }
    }
    return Result * Normalization;
}
}

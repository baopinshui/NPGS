#pragma once
#include "PlanetSurface.h"
#include "Engine/Shaders/Materials/PlanetBrdf.h"
#include "Engine/Shaders/Common/Radiometry.h"

namespace Npgs::World
{
// Directional intensity divided by equatorial radius squared. This estimate
// reads the near material's coefficients, but does not allocate its light field.
inline glm::dvec3 PlanetFarLight(const FPlanetGpu& Planet, const glm::dvec3& Outgoing,
    const glm::dvec3& Incoming, const glm::dvec3& AngularEnergy)
{
    constexpr double Pi = 3.14159265358979323846;
    double Cosine = std::clamp(glm::dot(Outgoing, Incoming), -1.0, 1.0);
    double Sine = std::sqrt(std::max(0.0, (1.0 - Cosine) * (1.0 + Cosine)));
    double Beta = std::atan2(Sine, -Cosine);
    double Lambert;
    if (Beta < 0.25)
    {
        double Square = Beta * Beta;
        Lambert = Beta * Square / Pi * (1.0 / 3.0 + Square * (-1.0 / 30.0
            + Square * (1.0 / 840.0 - Square / 45360.0)));
    }
    else Lambert = (Sine + Beta * Cosine) / Pi;
    if (!(Planet.Shape.z > 0.0f) && !(Planet.Ocean.x > 0.0f) && Planet.Shape.w > 0.0f)
    {
        double Ratio = double(Planet.Shape.y) + Planet.Geometry.y;
        double AxisSquare = glm::dot(glm::dvec3(Planet.SpinAxis), glm::dvec3(Planet.SpinAxis));
        double AxisCosine = AxisSquare > 0.0 ? glm::dot(Outgoing, glm::dvec3(Planet.SpinAxis)) / std::sqrt(AxisSquare) : 0.0;
        double Projected = std::sqrt(Ratio * Ratio + (1.0 - Ratio * Ratio) * AxisCosine * AxisCosine);
        return AngularEnergy * glm::dvec3(Planet.Ground) * (Projected * (2.0 / 3.0) * Lambert);
    }
    double HalfSquare = 0.5 * (1.0 + Cosine);
    double SingleScatter;
    if (Cosine >= 1.0) SingleScatter = 1.0;
    else if (HalfSquare < 0.1)
        SingleScatter = HalfSquare * (2.0 / 3.0 + HalfSquare * (2.0 / 15.0
            + HalfSquare * (2.0 / 35.0 + HalfSquare * (2.0 / 63.0 + HalfSquare * 2.0 / 99.0))));
    else
    {
        double T = std::sqrt(HalfSquare), S = std::sqrt(0.5 * (1.0 - Cosine));
        SingleScatter = 1.0 - S * S / T * std::log((1.0 + T) / S);
    }
    bool Ground = Planet.Shape.w > 0.0f;
    double Water = PlanetHasWaterReflection(Planet) ? double(Planet.Ocean.y) : 0.0;
    auto Axis = glm::dvec3(Planet.SpinAxis);
    Axis = glm::dot(Axis, Axis) > 0.0 ? glm::normalize(Axis) : glm::dvec3(0.0, 0.0, 1.0);
    double Ratio = double(Planet.Shape.y) + Planet.Geometry.y;
    double AxisCosine = glm::dot(Outgoing, Axis);
    double Projected = std::sqrt(Ratio * Ratio + (1.0 - Ratio * Ratio) * AxisCosine * AxisCosine);
    auto RayleighDepth = glm::dvec3(Planet.Rayleigh) * double(Planet.Rayleigh.w);
    auto Extinction = RayleighDepth + glm::dvec3(Planet.MieExtinction) * double(Planet.MieScattering.w)
        + glm::dvec3(Planet.Absorption) * double(Planet.Absorption.w);
    glm::dvec3 Result(0.0);
    double CosineHalf = std::sqrt(HalfSquare);
    if (Ground && Lambert > 0.0 && Water < 1.0)
        Result += AngularEnergy * glm::dvec3(Planet.MeanSurface) * (Projected * (1.0 - Water) * (2.0 / 3.0) * Lambert)
            * glm::exp(-Extinction * (3.0 / CosineHalf));
    double Depolarization = Planet.Chemistry.y;
    double Phase = 3.0 / (16.0 * Pi) / (1.0 + 2.0 * Depolarization)
        * ((1.0 + 3.0 * Depolarization) + (1.0 - Depolarization) * Cosine * Cosine);
    double ThickArea = 0.5 * Pi * SingleScatter;
    if (ThickArea > 0.0)
        for (int Channel = 0; Channel < 3; ++Channel)
            if (Extinction[Channel] > 0.0)
            {
                // Finite-column interpolation has the correct thin and thick
                // limits. It is an estimate, including for an oblate atmosphere.
                double DepthFactor = Ground ? -std::expm1(-2.0 * Beta * Extinction[Channel] / ThickArea) : 1.0;
                Result[Channel] += AngularEnergy[Channel] * Projected * Phase * ThickArea
                    * DepthFactor * RayleighDepth[Channel] / Extinction[Channel];
            }
    if (Ground && Water > 0.0 && CosineHalf > 0.0)
    {
        auto Normal = glm::normalize(Outgoing + Incoming);
        double C = glm::dot(Axis, Normal);
        double Support = 1.0 + (Ratio * Ratio - 1.0) * C * C;
        double Measure = 0.25 * Ratio * Ratio / (Support * Support);
        double Fresnel = PlanetBrdf::PlanetDielectricFresnel(float(CosineHalf), Planet.Ocean.z);
        if (Planet.Ocean.w > 0.0f)
            Result += AngularEnergy * Water * glm::dvec3(PlanetBrdf::PlanetOceanFarReflection(
                glm::vec3(Outgoing), glm::vec3(Incoming), glm::vec3(Axis), float(Ratio),
                Planet.Ocean.w, Planet.Ocean.z, glm::vec3(Extinction)));
        else
            Result += AngularEnergy * glm::exp(-Extinction * (2.0 / CosineHalf)) * (Water * Fresnel * Measure);
    }
    return Result;
}

inline glm::dvec4 PlanetFarBoost(glm::dvec4 Value, glm::dvec3 Beta)
{
    double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Beta, Beta));
    double Projection = glm::dot(Beta, glm::dvec3(Value));
    return glm::dvec4(glm::dvec3(Value) + (Gamma * Gamma / (Gamma + 1.0) * Projection - Gamma * Value.w) * Beta,
        Gamma * (Value.w - Projection));
}
}

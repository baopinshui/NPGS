#pragma once
#include "PlanetCondensate.h"
#include <algorithm>

namespace Npgs::World
{
// Fray & Schmitt (2009): H2S solid fits, with P converted from bar to Pa.
inline FPlanetSaturation PlanetHydrogenSulfideSaturation(double T)
{
    if (!(T >= 20.0 && T <= 187.57)) return {};
    if (T <= 126.2)
        return {1e5 * std::exp(12.98 - 2707.0 / T), 2707.0 / (T * T), true};
    constexpr std::array A{8.933, -726.0, -350400.0, 27240000.0, -858200000.0};
    double Inverse = 1.0 / T, Power = 1.0, Value = A[0], Derivative = 0.0;
    for (unsigned I = 1; I < A.size(); ++I)
    {
        Power *= Inverse;
        Value += A[I] * Power;
        Derivative -= double(I) * A[I] * Power * Inverse;
    }
    return {1e5 * std::exp(Value), Derivative, true};
}

// Briggs & Sackett form as used by ARARE: ln(pNH3*pH2S) in Pa^2.
// Do not use 14.82-4705/T as a natural logarithm: that published form
// uses log10 with partial pressures in atmospheres.
inline double PlanetAmmoniumHydrosulfidePressureProduct(double T)
{
    if (!(T >= 180.0 && T <= 300.0)) return std::numeric_limits<double>::quiet_NaN();
    return std::exp(61.781 - 10834.0 / T) / 100.0;
}

inline double PlanetAmmoniumHydrosulfideExtent(double T, double P, double Ammonia, double Sulfide)
{
    if (!(P > 0.0 && Ammonia > 0.0 && Sulfide > 0.0)) return 0.0;
    double Product = PlanetAmmoniumHydrosulfidePressureProduct(T) / (P * P);
    if (!std::isfinite(Product)) return std::numeric_limits<double>::quiet_NaN();
    if (Ammonia * Sulfide <= Product) return 0.0;
    // Trace-species equilibrium at the supplied background pressure. The
    // rationalized root avoids cancellation as condensation first starts.
    double Difference = Ammonia - Sulfide;
    return 2.0 * (Ammonia * Sulfide - Product)
        / (Ammonia + Sulfide + std::sqrt(Difference * Difference + 4.0 * Product));
}

template<class Saturation>
inline FPlanetCondensationLevel PlanetTraceCloudLevel(double ReferenceT, double ReferenceP,
    double AbundanceProduct, double PressurePower, double Gravity, double Cp, double Rd,
    double MinimumT, double MaximumT, Saturation PressureProduct)
{
    if (!(ReferenceT > 0.0 && ReferenceP > 0.0 && AbundanceProduct > 0.0
        && Gravity > 0.0 && Cp > Rd && Rd > 0.0 && MaximumT > MinimumT)) return {};
    auto Residual = [&](double T) {
        double LogP = std::log(ReferenceP) + Cp / Rd * std::log(T / ReferenceT);
        return std::log(AbundanceProduct) + PressurePower * LogP - std::log(PressureProduct(T));
    };
    // Giant cloud decks may lie below the radius's reference pressure. Both
    // ends refer to the same adiabat; this is not another absolute altitude.
    if (!(Residual(MinimumT) >= 0.0 && Residual(MaximumT) <= 0.0)) return {};
    double Lower = MinimumT, Upper = MaximumT;
    for (unsigned I = 0; I < 48; ++I)
    {
        double Middle = 0.5 * (Lower + Upper);
        if (Residual(Middle) > 0.0) Lower = Middle;
        else Upper = Middle;
    }
    double T = 0.5 * (Lower + Upper);
    return {T, ReferenceP * std::pow(T / ReferenceT, Cp / Rd), Cp * (ReferenceT - T) / Gravity, true};
}

// Hueso et al., Eq.3. Saturation supplies L through Clausius-Clapeyron;
// q is a mass fraction, not the input molar fraction. Values above one
// indicate inhibition of saturated moist convection in a light background.
inline double PlanetCondensationInhibition(double VaporMolarMass, double DryMolarMass,
    double MoleFraction, double T, double LogSaturationDerivative)
{
    if (!(VaporMolarMass > DryMolarMass && MoleFraction > 0.0)) return 0.0;
    double MassFraction = MoleFraction * VaporMolarMass
        / ((1.0 - MoleFraction) * DryMolarMass + MoleFraction * VaporMolarMass);
    return (1.0 - DryMolarMass / VaporMolarMass) * MassFraction * T * LogSaturationDerivative;
}
}

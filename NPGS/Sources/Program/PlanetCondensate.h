#pragma once
#include <cmath>
#include <array>
#include <cstdint>
#include <limits>

namespace Npgs::World
{
enum class EPlanetCondensate : std::uint32_t { Water, Ammonia, Nitrogen, Methane };

struct FPlanetCondensateProperties
{
    double MolarMass;
    double TripleTemperature;
    double TriplePressure;
    double CriticalTemperature;
    double CriticalPressure;
};

inline FPlanetCondensateProperties PlanetCondensateProperties(EPlanetCondensate Species)
{
    switch (Species)
    {
    case EPlanetCondensate::Water: return {0.01801528, 273.16, 611.657, 647.096, 22.064e6};
    case EPlanetCondensate::Ammonia: return {0.0170305, 195.495, 6055.81, 405.56, 11.365e6};
    case EPlanetCondensate::Nitrogen: return {0.02801348, 63.151, 12523.0, 126.192, 3.3958e6};
    case EPlanetCondensate::Methane: return {0.0160425, 90.6941, 11696.06, 190.564, 4.5992e6};
    }
    return {};
}

// Mulero et al. JPCRD2012的纯流体表面张力拟合；水为IAPWS2014，单位N/m。
inline double PlanetLiquidSurfaceTension(EPlanetCondensate Species,double Temperature)
{
    double Critical = Species == EPlanetCondensate::Ammonia ? 405.4
        : PlanetCondensateProperties(Species).CriticalTemperature;
    double Tau=1-Temperature/Critical;
    if (!(Tau>0)) return 0;
    if (Species==EPlanetCondensate::Water) return .2358*std::pow(Tau,1.256)*(1-.625*Tau);
    if (Species==EPlanetCondensate::Ammonia) return .1028*std::pow(Tau,1.211)-.09453*std::pow(Tau,5.585);
    if (Species==EPlanetCondensate::Nitrogen) return .02898*std::pow(Tau,1.246);
    return .03825*std::pow(Tau,1.191)-.006024*std::pow(Tau,5.422)-.0007065*std::pow(Tau,.6161);
}

struct FPlanetSaturation
{
    double Pressure;
    double LogPressureDerivative; // d(log Psat)/dT；用于凝结潜热及隐式相界。
    bool Valid;
};

template<std::size_t Count>
inline FPlanetSaturation PlanetWagnerSaturation(double T, double Tc, double Pc,
    const std::array<double, Count>& A, const std::array<double, Count>& B)
{
    double Tau = 1.0 - T/Tc, F = 0, Derivative = 0;
    for (std::size_t I = 0; I < Count; ++I)
    {
        F += A[I] * std::pow(Tau, B[I]);
        Derivative += A[I] * B[I] * std::pow(Tau, B[I]-1);
    }
    return {Pc * std::exp(Tc*F/T), -Tc*F/(T*T)-Derivative/T, true};
}

// 水IAPWS、N2 Span2000 Eq4、NH3 Gao2023/CH4完整共存线数值拟合。
// 后两组系数来源及拟合误差保留于任务thermodynamic-sources；不是外推Antoine片段。
inline FPlanetSaturation PlanetLiquidSaturation(EPlanetCondensate Species, double T)
{
    if (Species == EPlanetCondensate::Water && T >= 273.16 && T <= 647.096)
    {
        constexpr double Tc = 647.096;
        double Tau = 1.0 - T / Tc;
        double Root = std::sqrt(Tau);
        double F = Tau * (-7.85951783 + 1.84408259 * Root)
            + Tau * Tau * Tau * (-11.7866497 + 22.6807411 * Root
                + Tau * (-15.9618719 + 1.80122502 * Tau * Tau * Tau * Root));
        double D = -7.85951783 + 2.766123885 * Root
            + Tau * Tau * (-35.3599491 + 79.38259385 * Root
                + Tau * (-63.8474876 + 13.50918765 * Tau * Tau * Tau * Root));
        return {22.064e6 * std::exp(Tc * F / T), -Tc * F / (T * T) - D / T, true};
    }
    if (Species == EPlanetCondensate::Ammonia && T >= 195.495 && T < 405.56)
        return PlanetWagnerSaturation(T, 405.56, 11.365e6,
            std::array{-7.2257, 1.4263, -0.59642, -2.798, -3.7869}, std::array{1.0, 1.5, 2.0, 3.6, 15.5});
    if (Species == EPlanetCondensate::Nitrogen && T >= 63.151 && T <= 126.192)
        return PlanetWagnerSaturation(T, 126.192, 3.3958e6,
            std::array{-6.12445284, 1.26327220, -0.765910082, -1.77570564}, std::array{1.0, 1.5, 2.5, 5.0});
    if (Species == EPlanetCondensate::Methane && T >= 90.6941 && T < 190.564)
        return PlanetWagnerSaturation(T, 190.564, 4.5992e6,
            std::array{-0.36511751226395045, -7.477611035699516, 2.8218785804602344,
                -0.3138277099613026, -14.181166200304828, 13.10811727353235},
            std::array{0.935, 1.03, 1.204, 3.176, 5.616, 5.744});
    return {0.0, 0.0, false};
}

enum class EPlanetWaterPhase : std::uint32_t { Ice, Liquid, Vapor, Supercritical, Unresolved };

// Murphy & Koop (2005), Eq.10. Explicit metastable liquid, not the stable
// phase selector above. This cloud closure only uses the 235--273.16 K range.
inline FPlanetSaturation PlanetSupercooledWaterSaturation(double T)
{
    if (!(T >= 235.0 && T <= 273.16)) return {0.0, 0.0, false};
    double A = 53.878 - 1331.22 / T - 9.44523 * std::log(T) + 0.014025 * T;
    double B = std::tanh(0.0415 * (T - 218.8));
    double LogPressure = 54.842763 - 6763.22 / T - 4.210 * std::log(T) + 0.000367 * T + B * A;
    double Derivative = 6763.22 / (T * T) - 4.210 / T + 0.000367
        + 0.0415 * (1.0 - B * B) * A
        + B * (1331.22 / (T * T) - 9.44523 / T + 0.014025);
    return {std::exp(LogPressure), Derivative, true};
}

// IAPWS SR1-86(1992)，三相点至临界点的饱和蒸气压，Pa。
inline double PlanetWaterSaturationPressure(double Temperature)
{
    constexpr double CriticalTemperature = 647.096;
    double Tau = 1.0 - Temperature / CriticalTemperature;
    double Root = std::sqrt(Tau);
    double Polynomial = Tau * (-7.85951783 + Root * 1.84408259)
        + Tau * Tau * Tau * (-11.7866497 + Root * 22.6807411
            + Tau * (-15.9618719 + Tau * Tau * Tau * Root * 1.80122502));
    return 22.064e6 * std::exp(CriticalTemperature / Temperature * Polynomial);
}

// IAPWS R14-08(2011)：Ih、III、V、VI、VII 的熔化边界。仅在其标定温压域求值。
inline double PlanetWaterMeltingTemperature(double Pressure)
{
    if (Pressure <= 611.657) return 273.16;
    if (Pressure < 208.566e6)
    {
        double Low = 251.165, High = 273.16;
        for (unsigned I = 0; I < 40; ++I)
        {
            double Middle = 0.5 * (Low + High), T = Middle / 273.16;
            double P = 611.657 * (1.0 + 1195393.37 * (1.0 - std::pow(T, 3.0))
                + 80818.3159 * (1.0 - std::pow(T, 25.75)) + 3338.26860 * (1.0 - std::pow(T, 103.75)));
            if (P > Pressure) Low = Middle;
            else High = Middle;
        }
        return 0.5 * (Low + High);
    }
    if (Pressure < 350.1e6) return 251.165 * std::pow(1.0 + (Pressure / 208.566e6 - 1.0) / 0.299948, 1.0 / 60.0);
    if (Pressure < 632.4e6) return 256.164 * std::pow(1.0 + (Pressure / 350.1e6 - 1.0) / 1.18721, 1.0 / 8.0);
    if (Pressure < 2216e6) return 273.31 * std::pow(1.0 + (Pressure / 632.4e6 - 1.0) / 1.07476, 1.0 / 4.6);
    auto IceSevenPressure = [](double Temperature) {
        double T = Temperature / 355.0;
        return 2216e6 * std::exp(1.73683 * (1.0 - 1.0 / T)
            - 0.0544606 * (1.0 - std::pow(T, 5.0)) + 0.806106e-7 * (1.0 - std::pow(T, 22.0)));
    };
    if (Pressure > IceSevenPressure(715.0)) return std::numeric_limits<double>::quiet_NaN();
    double Low = 355.0, High = 715.0;
    for (unsigned I = 0; I < 40; ++I)
    {
        double Middle = 0.5 * (Low + High);
        if (IceSevenPressure(Middle) < Pressure) Low = Middle;
        else High = Middle;
    }
    return 0.5 * (Low + High);
}

inline EPlanetWaterPhase PlanetWaterPhase(double Temperature, double Pressure)
{
    double Melting = PlanetWaterMeltingTemperature(Pressure);
    if (!std::isfinite(Melting)) return Temperature <= 715.0 ? EPlanetWaterPhase::Ice : EPlanetWaterPhase::Unresolved;
    if (Temperature < Melting) return EPlanetWaterPhase::Ice;
    if (Temperature >= 647.096) return Pressure >= 22.064e6 ? EPlanetWaterPhase::Supercritical : EPlanetWaterPhase::Vapor;
    if (Temperature >= 273.16 && Pressure < PlanetWaterSaturationPressure(Temperature)) return EPlanetWaterPhase::Vapor;
    return EPlanetWaterPhase::Liquid;
}

struct FPlanetMeltingBoundary
{
    double Temperature = 0.0;
    bool Valid = false;
    bool Estimated = false;
};

inline FPlanetMeltingBoundary PlanetCondensateMelting(EPlanetCondensate Species, double Pressure)
{
    if (!(Pressure >= 0)) return {};
    auto Properties = PlanetCondensateProperties(Species);
    // 凝聚库存允许在低环境蒸气压下暂存；此处只给固液界，升华/沸腾另算质量交换。
    if (Pressure < Properties.TriplePressure) return {Properties.TripleTemperature, true, true};
    if (Species == EPlanetCondensate::Water)
    {
        double Temperature = PlanetWaterMeltingTemperature(Pressure);
        return {Temperature, std::isfinite(Temperature), false};
    }
    if (Species == EPlanetCondensate::Nitrogen)
    {
        double Temperature = 63.151 * std::pow(1.0 + (Pressure/12523.0-1)/12798.61, 1/1.78963);
        return {Temperature, Temperature <= 273.0, false}; // Span2000表5的观测温区。
    }
    if (Species == EPlanetCondensate::Methane)
    {
        double Temperature = 90.6941 * std::pow(1.0 + (Pressure-11700.0)/208e6, 1/1.698);
        return {Temperature, Temperature <= 600.0, false}; // Abramson2011；采用已整理参数的600K范围。
    }
    if (Pressure < 307e6)
    {
        // NH3-I低压段以两个已知三相点作对数T插值，明确标为估计，非高压式外推。
        double Fraction = (Pressure-6055.81)/(307e6-6055.81);
        return {195.495 * std::exp(Fraction * std::log(217.34/195.495)), true, true};
    }
    double Temperature = 217.34 * std::pow(1.0 + (Pressure-307e6)/1135e6, 1/1.510);
    return {Temperature, Pressure <= 9e9, false}; // Ninet/Datchi2008 Eq4，观测至9GPa。
}

inline FPlanetSaturation PlanetWaterSublimation(double T)
{
    if (!(T >= 50 && T <= 273.16)) return {};
    constexpr std::array A{-21.2144006, 27.3203819, -6.10598130};
    constexpr std::array B{0.00333333333, 1.20666667, 1.70333333};
    double Theta = T/273.16, F = 0, D = 0;
    for (std::size_t I = 0; I < A.size(); ++I)
    {
        F += A[I] * std::pow(Theta, B[I]-1);
        D += A[I] * (B[I]-1) * std::pow(Theta, B[I]-2) / 273.16;
    }
    return {611.657 * std::exp(F), D, true};
}

struct FPlanetCondensationLevel
{
    double Temperature = 0.0;
    double Pressure = 0.0;
    double Height = 0.0;
    bool Valid = false;
};

// Fray & Schmitt (2009), ln(P/bar) polynomial in 1/T. Only the
// tabulated solid-temperature domains are used; liquid fits remain separate.
inline FPlanetSaturation PlanetSolidSaturation(EPlanetCondensate Species, double T)
{
    if (Species == EPlanetCondensate::Water) return PlanetWaterSublimation(T);
    std::array<double, 6> A{};
    if (Species == EPlanetCondensate::Ammonia && T >= 15.0 && T <= 195.41)
        A = {15.96, -3537.0, -33100.0, 1742000.0, -29950000.0, 0.0};
    else if (Species == EPlanetCondensate::Methane && T >= 20.6 && T <= 90.68)
        A = {10.51, -1110.0, -4341.0, 103500.0, -791000.0, 0.0};
    else if (Species == EPlanetCondensate::Nitrogen && T >= 10.0 && T <= 63.14)
        A = T <= 35.61
            ? std::array{12.40, -807.4, -3926.0, 62970.0, -463300.0, 1325000.0}
            : std::array{8.514, -458.4, -19870.0, 480000.0, -4524000.0, 0.0};
    else return {};
    double Inverse = 1.0 / T, Power = 1.0, LogPressure = A[0], Derivative = 0.0;
    for (unsigned I = 1; I < A.size(); ++I)
    {
        Power *= Inverse;
        LogPressure += A[I] * Power;
        Derivative -= double(I) * A[I] * Power * Inverse;
    }
    return {1e5 * std::exp(LogPressure), Derivative, true};
}

inline FPlanetCondensationLevel PlanetSolidCondensationLevel(EPlanetCondensate Species,
    double ReferenceTemperature, double ReferencePressure, double MoleFraction,
    double Gravity, double SpecificHeat, double GasConstant, double MinimumTemperature)
{
    if (!(ReferenceTemperature > 0.0 && ReferencePressure > 0.0 && MoleFraction > 0.0
        && MoleFraction <= 1.0 && Gravity > 0.0 && SpecificHeat > GasConstant && GasConstant > 0.0)) return {};
    constexpr std::array LowerLimit{50.0, 15.0, 10.0, 20.6};
    constexpr std::array UpperLimit{273.16, 195.41, 63.14, 90.68};
    auto I = unsigned(Species);
    double Lower = std::max(LowerLimit[I], MinimumTemperature);
    double Upper = std::min(UpperLimit[I], ReferenceTemperature);
    if (!(Upper > Lower)) return {};
    double Exponent = SpecificHeat / GasConstant;
    auto Residual = [&](double T) {
        auto Saturation = PlanetSolidSaturation(Species, T);
        return std::log(MoleFraction * ReferencePressure / Saturation.Pressure)
            + Exponent * std::log(T / ReferenceTemperature);
    };
    if (Residual(Upper) >= 0.0)
    {
        // A warm parcel already saturated before entering the solid domain
        // belongs to the liquid/mixed-phase branch, not another independent deck.
        if (Upper != ReferenceTemperature) return {};
        Lower = Upper;
    }
    else
    {
        if (Residual(Lower) < 0.0) return {};
        for (unsigned Iteration = 0; Iteration < 48; ++Iteration)
        {
            double Middle = 0.5 * (Lower + Upper);
            if (Residual(Middle) > 0.0) Lower = Middle;
            else Upper = Middle;
        }
    }
    double T = 0.5 * (Lower + Upper);
    return {T, ReferencePressure * std::pow(T / ReferenceTemperature, Exponent),
        SpecificHeat * (ReferenceTemperature - T) / Gravity, true};
}

// 在干绝热抬升线上解 x P = Psat(T)。只求液体有效域中的根，冰晶云走独立能力。
inline FPlanetCondensationLevel PlanetCondensationLevel(EPlanetCondensate Species,
    double ReferenceTemperature, double ReferencePressure, double MoleFraction,
    double Gravity, double SpecificHeat, double GasConstant)
{
    if (!(ReferenceTemperature > 0.0 && ReferencePressure > 0.0 && MoleFraction > 0.0
        && MoleFraction <= 1.0 && Gravity > 0.0 && SpecificHeat > GasConstant && GasConstant > 0.0)) return {};
    auto Properties = PlanetCondensateProperties(Species);
    double Lower = Properties.TripleTemperature, Upper = ReferenceTemperature;
    double Limit = std::nextafter(Properties.CriticalTemperature, 0.0);
    if (Upper > Limit) Upper = Limit;
    if (!(Upper > Lower)) return {};
    double Exponent = SpecificHeat / GasConstant;
    auto Residual = [&](double T) {
        auto Saturation = PlanetLiquidSaturation(Species, T);
        return std::log(MoleFraction * ReferencePressure / Saturation.Pressure)
            + Exponent * std::log(T / ReferenceTemperature);
    };
    double LowValue = Residual(Lower), HighValue = Residual(Upper);
    if (HighValue >= 0.0)
    {
        // 参考事件已饱和；只有该事件位于已标定液相域才返回局部云底。
        if (Upper != ReferenceTemperature) return {};
        Lower = Upper;
    }
    else
    {
        if (!(LowValue >= 0.0)) return {};
        for (unsigned Iteration = 0; Iteration < 48; ++Iteration)
        {
            double Middle = 0.5 * (Lower + Upper);
            if (Residual(Middle) > 0.0) Lower = Middle;
            else Upper = Middle;
        }
    }
    double Temperature = 0.5 * (Lower + Upper);
    double Pressure = ReferencePressure * std::pow(Temperature / ReferenceTemperature, Exponent);
    return {Temperature, Pressure, SpecificHeat * (ReferenceTemperature - Temperature) / Gravity, true};
}
}

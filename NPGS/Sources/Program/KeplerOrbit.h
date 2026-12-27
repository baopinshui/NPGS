#pragma once

#include "WorldCoordinates.h"
#include <algorithm>
#include <limits>
#include <numbers>
#include <glm/geometric.hpp>

namespace Npgs::World
{
constexpr double OrbitPi = std::numbers::pi_v<double>;
constexpr double OrbitTau = 2.0 * OrbitPi;
constexpr double GravityConstant = 6.67430e-11;

// 近心点附近用 E-sin(E) 的级数，避免 e 接近 1 时两大数相减。
inline double KeplerMean(double E, double Eccentricity)
{
    if (std::abs(E) >= 0.25) return E - Eccentricity * std::sin(E);
    double X = E * E;
    double Difference = E * X * (1.0 / 6.0 + X * (-1.0 / 120.0
        + X * (1.0 / 5040.0 + X * (-1.0 / 362880.0 + X / 39916800.0))));
    return (1.0 - Eccentricity) * E + Eccentricity * Difference;
}

inline double KeplerEccentricAnomaly(double Mean, double Eccentricity)
{
    Mean = std::remainder(Mean, OrbitTau);
    if (Eccentricity == 0.0 || Mean == 0.0) return Mean;
    double M = std::abs(Mean);
    double E = M + Eccentricity * std::sin(M);
    if (Eccentricity > 0.8 && M < 0.5)
    {
        // 解 (1-e)E + e E³/6 = M；双曲形式在近圆/近抛物端均无相消。
        double P = 2.0 * (1.0 - Eccentricity) / Eccentricity;
        E = 2.0 * std::sqrt(P) * std::sinh(std::asinh(3.0 * M
            / (Eccentricity * P * std::sqrt(P))) / 3.0);
    }
    for (int I = 0; I < 12; ++I)
    {
        double S = std::sin(E), H = std::sin(0.5 * E);
        double F = KeplerMean(E, Eccentricity) - M;
        double D = (1.0 - Eccentricity) + 2.0 * Eccentricity * H * H;
        double Step = F / (D - 0.5 * F * Eccentricity * S / D);
        E -= Step;
        if (std::abs(Step) <= 4.0 * std::numeric_limits<double>::epsilon() * std::abs(E)) break;
    }
    return std::copysign(E, Mean);
}

struct FOrbitState
{
    glm::dvec3 Position{0.0};
    glm::dvec3 Velocity{0.0};
    bool Ready = true;
};

struct FKeplerOrbit
{
    glm::dvec3 SemiMajorAxis{1.0, 0.0, 0.0}; // 世界轴，正方向指向近心点，m。
    glm::dvec3 Normal{0.0, 0.0, 1.0};       // 右手法线，不携带长度。
    double Eccentricity = 0.0;
    FInstant Epoch;
    double MeanAtEpoch = 0.0;
    double PeriodSeconds = OrbitTau;
    glm::dvec3 SemiMinorAxis{0.0, 1.0, 0.0};

    void Prepare(double TotalMassKg)
    {
        double A = glm::length(SemiMajorAxis);
        double N = glm::length(Normal);
        if (!(A > 0.0) || !std::isfinite(A) || !(N > 0.0) || !std::isfinite(N)
            || !(Eccentricity >= 0.0 && Eccentricity < 1.0)
            || !(TotalMassKg > 0.0) || !std::isfinite(TotalMassKg))
            throw std::invalid_argument("Invalid elliptic orbit");
        Normal /= N;
        if (std::abs(glm::dot(Normal, SemiMajorAxis)) > 1e-10 * A)
            throw std::invalid_argument("Orbital major axis must be perpendicular to normal");
        SemiMinorAxis = glm::cross(Normal, SemiMajorAxis)
            * std::sqrt((1.0 - Eccentricity) * (1.0 + Eccentricity));
        PeriodSeconds = OrbitTau * A * std::sqrt(A / (GravityConstant * TotalMassKg));
        MeanAtEpoch = std::remainder(MeanAtEpoch, OrbitTau);
    }

    double MeanFromTrueAnomaly(double TrueAnomaly) const
    {
        double E = std::atan2(std::sqrt((1.0 - Eccentricity) * (1.0 + Eccentricity))
            * std::sin(TrueAnomaly), Eccentricity + std::cos(TrueAnomaly));
        return KeplerMean(E, Eccentricity);
    }

    void SetTrueAnomaly(double TrueAnomaly) { MeanAtEpoch = MeanFromTrueAnomaly(TrueAnomaly); }

    // 返回历元之后指定周次的相位时刻；相位为按右手法线增加的真近点角。
    FInstant TimeAtTrueAnomaly(double TrueAnomaly, std::int64_t Revolution = 0) const
    {
        double Phase = std::remainder(MeanFromTrueAnomaly(TrueAnomaly) - MeanAtEpoch, OrbitTau);
        if (Phase < 0.0) Phase += OrbitTau;
        auto Count = std::uint64_t(Revolution);
        auto Cycles = FDuration::FromDouble(PeriodSeconds).ScaledBy(Revolution < 0 ? 0ull - Count : Count);
        return Epoch + (Revolution < 0 ? -Cycles : Cycles) + FDuration::FromDouble(PeriodSeconds * Phase / OrbitTau);
    }

    double MeanAt(FInstant Time) const
    {
        // 先从定点时间中分离整数秒，再分别模周期；不先舍入巨大绝对时间。
        double Remainder = DurationRemainder(Time - Epoch, PeriodSeconds);
        return std::remainder(MeanAtEpoch + OrbitTau * (Remainder / PeriodSeconds), OrbitTau);
    }

    FOrbitState EvaluateEccentricAnomaly(double E) const
    {
        double S = std::sin(E), H = std::sin(0.5 * E);
        double C = 1.0 - 2.0 * H * H;
        double D = (1.0 - Eccentricity) + 2.0 * Eccentricity * H * H;
        return {SemiMajorAxis * ((1.0 - Eccentricity) - 2.0 * H * H) + SemiMinorAxis * S,
            (OrbitTau / PeriodSeconds / D) * (-SemiMajorAxis * S + SemiMinorAxis * C)};
    }

    FOrbitState EvaluateMean(double Mean) const
    {
        return EvaluateEccentricAnomaly(KeplerEccentricAnomaly(Mean, Eccentricity));
    }

    FOrbitState Evaluate(FInstant Time) const { return EvaluateMean(MeanAt(Time)); }
    double Bound() const { return glm::length(SemiMajorAxis) * (1.0 + Eccentricity); }
};
}

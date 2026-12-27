#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <glm/glm.hpp>

namespace Npgs::World
{
// A derived directional intensity, in W/sr. Coefficients add without visiting
// members during a query. This degree-four approximation is not a bound on
// arbitrary narrow lobes; the caller must retain its approximation error.
struct FDirectionalPhotometry
{
    static constexpr unsigned Degree = 4, Count = (Degree + 1) * (Degree + 1);
    static constexpr double Pi = 3.1415926535897932384626433832795;
    std::array<glm::dvec3, Count> Coefficients{};
    glm::dvec3 AbsoluteErrorBound{0.0};

    static std::array<double, Count> Basis(glm::dvec3 Direction)
    {
        std::array<double, Count> Result{};
        double Radial = std::hypot(Direction.x, Direction.y);
        double Cosine = Radial > 0.0 ? Direction.x / Radial : 1.0;
        double Sine = Radial > 0.0 ? Direction.y / Radial : 0.0;
        double CosM = 1.0, SinM = 0.0, Diagonal = 1.0;
        for (unsigned M = 0; M <= Degree; ++M)
        {
            if (M)
            {
                Diagonal *= -(2.0 * M - 1.0) * Radial;
                double NextCos = CosM * Cosine - SinM * Sine;
                SinM = SinM * Cosine + CosM * Sine;
                CosM = NextCos;
            }
            double Previous = 0.0, Current = Diagonal;
            for (unsigned L = M; L <= Degree; ++L)
            {
                if (L != M)
                {
                    double Next = ((2.0 * L - 1.0) * Direction.z * Current
                        - (L + M - 1.0) * Previous) / (L - M);
                    Previous = Current;
                    Current = Next;
                }
                double FactorialRatio = 1.0;
                for (unsigned K = L - M + 1; K <= L + M; ++K) FactorialRatio /= K;
                double Normal = std::sqrt((2.0 * L + 1.0) * FactorialRatio / (4.0 * Pi)
                    * (M ? 2.0 : 1.0));
                Result[L * L + L + M] = Normal * Current * CosM;
                if (M) Result[L * L + L - M] = Normal * Current * SinM;
            }
        }
        return Result;
    }

    void AddConstant(glm::dvec3 Intensity)
    {
        Coefficients[0] += Intensity * std::sqrt(4.0 * Pi);
    }

    void AddLambert(glm::dvec3 Incoming, glm::dvec3 FullPhaseIntensity)
    {
        // Exact Legendre coefficients through degree four of
        // [sin(alpha) + (pi-alpha) cos(alpha)] / pi.
        constexpr std::array<double, 5> Phase{3.0/8.0, 1.0/2.0, 15.0/128.0, 0.0, 3.0/512.0};
        // Lambert's disk law is a spherical autocorrelation of clamped cosine.
        // Its Legendre coefficients are nonnegative. The omitted tail sums to
        // 1/512 at full phase; |P_l| <= 1 bounds the error in every direction.
        AbsoluteErrorBound += glm::abs(FullPhaseIntensity) / 512.0;
        auto Values = Basis(Incoming);
        for (unsigned L = 0; L <= Degree; ++L)
            for (unsigned I = L * L; I < (L + 1) * (L + 1); ++I)
                Coefficients[I] += FullPhaseIntensity * (4.0 * Pi / (2.0 * L + 1.0) * Phase[L] * Values[I]);
    }

    template<class Function> void AddProjected(Function&& Intensity)
    {
        // A general sampled projection has no certified truncation bound yet.
        // It cannot silently become an accepted system-level approximation.
        AbsoluteErrorBound = glm::dvec3(std::numeric_limits<double>::infinity());
        // Projection quadrature; no directional table is stored per system.
        constexpr std::array<double, 8> Nodes{-0.9602898564975363,-0.7966664774136267,
            -0.5255324099163290,-0.1834346424956498,0.1834346424956498,0.5255324099163290,
            0.7966664774136267,0.9602898564975363};
        constexpr std::array<double, 8> Weights{0.1012285362903763,0.2223810344533745,
            0.3137066458778873,0.3626837833783620,0.3626837833783620,0.3137066458778873,
            0.2223810344533745,0.1012285362903763};
        for (unsigned Row = 0; Row < Nodes.size(); ++Row)
            for (unsigned Column = 0; Column < 16; ++Column)
            {
                double Angle = (Column + 0.5) * (2.0 * Pi / 16.0);
                double Radial = std::sqrt(1.0 - Nodes[Row] * Nodes[Row]);
                glm::dvec3 Direction(Radial * std::cos(Angle), Radial * std::sin(Angle), Nodes[Row]);
                auto Values = Basis(Direction);
                auto Weighted = Intensity(Direction) * (Weights[Row] * 2.0 * Pi / 16.0);
                for (unsigned I = 0; I < Count; ++I) Coefficients[I] += Weighted * Values[I];
            }
    }

    FDirectionalPhotometry& operator+=(const FDirectionalPhotometry& Other)
    {
        for (unsigned I = 0; I < Count; ++I) Coefficients[I] += Other.Coefficients[I];
        AbsoluteErrorBound += Other.AbsoluteErrorBound;
        return *this;
    }

    glm::dvec3 EvaluateRaw(glm::dvec3 Direction) const
    {
        auto Values = Basis(Direction);
        glm::dvec3 Intensity(0.0);
        for (unsigned I = 0; I < Count; ++I) Intensity += Coefficients[I] * Values[I];
        return Intensity;
    }

    glm::dvec3 Evaluate(glm::dvec3 Direction) const
    {
        return glm::max(EvaluateRaw(Direction), glm::dvec3(0.0));
    }
};
}

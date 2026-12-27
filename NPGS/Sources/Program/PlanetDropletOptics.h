#pragma once
#include <algorithm>
#include <cmath>
#include <complex>
#include <stdexcept>
#include <vector>

namespace Npgs::World
{
struct FPlanetDropletOptics
{
    double SizeParameter = 0.0;
    double Extinction = 0.0;
    double Scattering = 0.0;
    double Asymmetry = 0.0;
    std::vector<std::complex<double>> Electric;
    std::vector<std::complex<double>> Magnetic;

    double Phase(double Cosine) const
    {
        if (!(Scattering > 0.0)) return 0.0;
        std::complex<double> S1{}, S2{};
        double Previous = 0.0, Current = 1.0;
        for (std::size_t I = 0; I < Electric.size(); ++I)
        {
            double N = double(I + 1);
            double Tau = N * Cosine * Current - (N + 1.0) * Previous;
            double Weight = (2.0 * N + 1.0) / (N * (N + 1.0));
            S1 += Weight * (Electric[I] * Current + Magnetic[I] * Tau);
            S2 += Weight * (Electric[I] * Tau + Magnetic[I] * Current);
            double Next = ((2.0 * N + 1.0) * Cosine * Current - (N + 1.0) * Previous) / N;
            Previous = Current;
            Current = Next;
        }
        return (std::norm(S1) + std::norm(S2))
            / (6.2831853071795864769 * SizeParameter * SizeParameter * Scattering);
    }
};

// 球形液滴的Lorenz-Mie级数；n+i*k对应exp(-i wt)，k>=0为吸收。
// 只在物性模型改变时求解，渲染阶段读取共享角响应，不在像素中求特殊函数。
inline FPlanetDropletOptics MakePlanetDropletOptics(double X, std::complex<double> RefractiveIndex)
{
    if (!(X > 0.0 && std::isfinite(X) && RefractiveIndex.real() > 0.0 && RefractiveIndex.imag() >= 0.0))
        throw std::invalid_argument("Invalid droplet size or refractive index");
    using Complex = std::complex<double>;
    const std::size_t Terms = std::size_t(std::ceil(X + 4.05 * std::cbrt(X) + 8.0));
    double InternalSize = std::abs(RefractiveIndex * X);
    const std::size_t Order = std::max(Terms, std::size_t(std::ceil(InternalSize
        + 4.05 * std::cbrt(InternalSize) + 8.0))) + 32;
    std::vector<Complex> D(Order + 1);
    for (std::size_t N = Order; N > 0; --N)
    {
        auto Ratio = double(N) / (RefractiveIndex * X);
        D[N - 1] = Ratio - 1.0 / (D[N] + Ratio);
    }
    // Miller递推避免在小尺寸参数处向上递推j_n时放大舍入误差。
    std::vector<double> Psi(Order + 2);
    Psi[Order] = 1.0;
    for (std::size_t N = Order; N > 0; --N)
    {
        Psi[N - 1] = (2.0 * N + 1.0) / X * Psi[N] - Psi[N + 1];
        if (std::abs(Psi[N - 1]) > 1e150)
            for (std::size_t K = N - 1; K <= Order + 1; ++K) Psi[K] *= 1e-150;
    }
    double Psi0 = std::sin(X);
    double Psi1 = X < 0.1 ? X * X / 3.0 * (1.0 - X * X * (0.1 - X * X / 280.0))
        : Psi0 / X - std::cos(X);
    double Scale = std::abs(Psi0) > std::abs(Psi1) ? Psi0 / Psi[0] : Psi1 / Psi[1];
    for (auto& Value : Psi) Value *= Scale;
    double ChiPrevious = std::cos(X), Chi = ChiPrevious / X + std::sin(X);
    Complex XiPrevious(Psi0, -ChiPrevious);
    FPlanetDropletOptics Result;
    Result.SizeParameter = X;
    Result.Electric.reserve(Terms);
    Result.Magnetic.reserve(Terms);
    for (std::size_t N = 1; N <= Terms; ++N)
    {
        Complex Xi(Psi[N], -Chi);
        Complex ElectricRatio = D[N] / RefractiveIndex + double(N) / X;
        Complex MagneticRatio = D[N] * RefractiveIndex + double(N) / X;
        Complex A = (ElectricRatio * Psi[N] - Psi[N - 1]) / (ElectricRatio * Xi - XiPrevious);
        Complex B = (MagneticRatio * Psi[N] - Psi[N - 1]) / (MagneticRatio * Xi - XiPrevious);
        Result.Electric.push_back(A);
        Result.Magnetic.push_back(B);
        Result.Extinction += (2.0 * N + 1.0) * std::real(A + B);
        Result.Scattering += (2.0 * N + 1.0) * (std::norm(A) + std::norm(B));
        double Next = (2.0 * N + 1.0) / X * Chi - ChiPrevious;
        ChiPrevious = Chi;
        Chi = Next;
        XiPrevious = Xi;
    }
    Result.Extinction *= 2.0 / (X * X);
    Result.Scattering *= 2.0 / (X * X);
    double Moment = 0.0;
    for (std::size_t I = 0; I < Terms; ++I)
    {
        double N = double(I + 1);
        auto A = Result.Electric[I], B = Result.Magnetic[I];
        Moment += (2.0 * N + 1.0) / (N * (N + 1.0)) * std::real(A * std::conj(B));
        if (I + 1 < Terms)
            Moment += N * (N + 2.0) / (N + 1.0) * std::real(
                A * std::conj(Result.Electric[I + 1]) + B * std::conj(Result.Magnetic[I + 1]));
    }
    if (Result.Scattering > 0.0) Result.Asymmetry = 4.0 * Moment / (X * X * Result.Scattering);
    return Result;
}
}

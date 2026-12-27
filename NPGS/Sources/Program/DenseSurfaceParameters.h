#pragma once
#include <algorithm>
#include <cmath>

namespace Npgs::World
{
// Rs=1, M=1/2. The finite surface and its angular velocity are the same as DensestarColor.
struct FDenseSurfaceEllipse
{
    double Center, Horizontal, Vertical;
};

inline FDenseSurfaceEllipse DenseSurfaceEllipse(double R, double A, double Cosine)
{
    double Sine2 = 1.0 - Cosine * Cosine;
    double Delta = R * R - R + A * A;
    double Q = R * R - R + A * A * Cosine * Cosine;
    double B = std::pow(R * R + A * A, 2) - Delta * A * A * Sine2
        + A * A * R * R * Sine2 / Q;
    return {A * R * std::sqrt(Sine2) / Q, std::sqrt(B / Q), std::sqrt(B / Delta)};
}

inline double DenseSurfaceBound(double Radius, double A)
{
    if (Radius <= 0.0) return 0.0;
    // Positive-definite Kerr impact ellipse used as a conservative far-source envelope.
    double R = std::max(Radius, 1.5);
    double Delta = R * R - R + A * A;
    double Q = R * R - R;
    double B = std::pow(R * R + A * A, 2) - Delta * A * A + A * A * R * R / Q;
    return std::abs(A * R / Q) + std::sqrt(B / Q);
}

struct FDenseSurfaceRadiometry
{
    float BlackbodyExponent = 4.0f;
    float ShiftColorExponent = 1.0f;
    float ShiftIntensityExponent = 4.0f;
    float Brightness = 1.0f;
    bool ExtendedEmission = true;
    bool operator==(const FDenseSurfaceRadiometry&) const = default;
};

}

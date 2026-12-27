#pragma once

#include <array>
#include <algorithm>
#include <cmath>
#include <glm/geometric.hpp>
#include "BlackbodyRadiance.h"

namespace Npgs
{
struct FLuminanceCurve
{
    static constexpr int Capacity = 8;
    struct FPoint { float X, Y; };
    std::array<FPoint, Capacity> Points{{{0.0f, 0.0f}, {1.0f, 1.0f}}};
    int Count = 2;
    int Selected = -1;
    // 坐标是 log2(CIE Y / (1 W m^-2 sr^-1))；恒星温度仅作黑体参考。
    float Minimum = TenLightYears(2000.0, 0.08, 1.1431184e-6);
    float Maximum = TenLightYears(250000.0, 20.0, 1.1431184e-6);

    static float Reference(double Temperature)
    {
        auto RGB = Radiometry::BlackbodyRadiance(Temperature);
        return float(std::log2(glm::dot(RGB, glm::dvec3(0.2126, 0.7152, 0.0722))));
    }

    static float TenLightYears(double Temperature, double SolarRadii, double PixelSolidAngle)
    {
        double AngularRadius = SolarRadii * 6.957e8 / 9.4607304725808e16;
        double Coverage = std::min(1.0, 3.141592653589793 * AngularRadius * AngularRadius / PixelSolidAngle);
        return Reference(Temperature) + float(std::log2(Coverage));
    }

    struct FGpu
    {
        std::array<float, Capacity> X{}, Y{}, Slope{};
        float Minimum, Range;
        int Count;
    };

    FGpu Prepare() const
    {
        FGpu Result{};
        Result.Minimum = Minimum;
        Result.Range = Maximum - Minimum;
        Result.Count = Count;
        bool Identity = true;
        std::array<float, Capacity - 1> Width{}, Secant{};
        for (int I = 0; I < Count; ++I)
        {
            Result.X[I] = Points[I].X;
            Result.Y[I] = Points[I].Y;
            Identity &= Points[I].X == Points[I].Y;
            if (I + 1 < Count)
            {
                Width[I] = Points[I + 1].X - Points[I].X;
                Secant[I] = (Points[I + 1].Y - Points[I].Y) / Width[I];
            }
        }
        Result.Slope[0] = Secant[0];
        Result.Slope[Count - 1] = Secant[Count - 2];
        // 分段保形 Hermite；控制点转向时导数为零，避免插值自行过冲。
        for (int I = 1; I + 1 < Count; ++I)
        {
            if (Secant[I - 1] * Secant[I] <= 0.0f) continue;
            float A = 2.0f * Width[I] + Width[I - 1];
            float B = Width[I] + 2.0f * Width[I - 1];
            Result.Slope[I] = (A + B) / (A / Secant[I - 1] + B / Secant[I]);
        }
        if (Identity) Result.Count = 0;
        return Result;
    }

    static float Evaluate(const FGpu& Curve, float X)
    {
        if (Curve.Count == 0) return X;
        if (X <= Curve.X[0]) return X + Curve.Y[0] - Curve.X[0];
        int Last = Curve.Count - 1;
        if (X >= Curve.X[Last]) return X + Curve.Y[Last] - Curve.X[Last];
        int I = 0;
        while (I + 1 < Last && X > Curve.X[I + 1]) ++I;
        float H = Curve.X[I + 1] - Curve.X[I];
        float T = (X - Curve.X[I]) / H;
        float Delta = Curve.Y[I + 1] - Curve.Y[I];
        float A = H * Curve.Slope[I];
        float B = H * Curve.Slope[I + 1];
        return Curve.Y[I] + T * (A + T * (3.0f * Delta - 2.0f * A - B
            + T * (A + B - 2.0f * Delta)));
    }
};
static_assert(sizeof(FLuminanceCurve::FGpu) == 108);
}

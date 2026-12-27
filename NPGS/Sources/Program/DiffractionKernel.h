#pragma once
#include <algorithm>
#include <cmath>
#include <complex>
#include <numbers>
#include <stdexcept>
#include <vector>
#include <stb_image.h>

namespace Npgs
{
struct FDiffractionPupil
{
    int Size = 0;
    int Samples = 0;
    double Transmission = 1.0;
    std::vector<double> Power;
};

// 保留振幅透射面积的像素覆盖重采样；总进光量单独按原图的 |A|² 积分。
inline FDiffractionPupil LoadDiffractionPupil(int Size)
{
    int Width, Height, Channels;
    auto* Pixels = stbi_load("Assets/Textures/Optics/Aperture.png", &Width, &Height, &Channels, 4);
    if (!Pixels) throw std::runtime_error("Cannot read Assets/Textures/Optics/Aperture.png");
    using Complex = std::complex<double>;
    std::vector<Complex> Field(std::size_t(Size) * Size), Line(Size);
    int Pupil = Size / 4;
    auto Amplitude = [&](int X, int Y)
    {
        const auto* P = Pixels + 4 * (Y * Width + X);
        return (0.2126 * P[0] + 0.7152 * P[1] + 0.0722 * P[2]) * P[3] / 65025.0;
    };
    double Transmission = 0.0;
    for (int Y = 0; Y < Height; ++Y)
        for (int X = 0; X < Width; ++X)
        {
            double A = Amplitude(X, Y);
            Transmission += A * A / (double(Width) * Height);
        }
    for (int Y = 0; Y < Pupil; ++Y)
        for (int X = 0; X < Pupil; ++X)
        {
            double X0 = double(X) * Width / Pupil, X1 = double(X + 1) * Width / Pupil;
            double Y0 = double(Y) * Height / Pupil, Y1 = double(Y + 1) * Height / Pupil;
            double A = 0.0;
            for (int Sy = int(std::floor(Y0)); Sy < int(std::ceil(Y1)); ++Sy)
                for (int Sx = int(std::floor(X0)); Sx < int(std::ceil(X1)); ++Sx)
                    A += Amplitude(std::min(Sx, Width - 1), std::min(Sy, Height - 1))
                        * (std::min(X1, double(Sx + 1)) - std::max(X0, double(Sx)))
                        * (std::min(Y1, double(Sy + 1)) - std::max(Y0, double(Sy)));
            Field[(Y + (Size - Pupil) / 2) * Size + X + (Size - Pupil) / 2] = A / ((X1 - X0) * (Y1 - Y0));
        }
    stbi_image_free(Pixels);
    auto Transform = [&]()
    {
        for (int I = 1, J = 0; I < Size; ++I)
        {
            int Bit = Size >> 1;
            for (; J & Bit; Bit >>= 1) J ^= Bit;
            J ^= Bit;
            if (I < J) std::swap(Line[I], Line[J]);
        }
        for (int Length = 2; Length <= Size; Length *= 2)
        {
            Complex Step = std::polar(1.0, -2.0 * std::numbers::pi / Length);
            for (int I = 0; I < Size; I += Length)
            {
                Complex Weight = 1.0;
                for (int J = 0; J < Length / 2; ++J)
                {
                    auto A = Line[I + J], B = Weight * Line[I + J + Length / 2];
                    Line[I + J] = A + B;
                    Line[I + J + Length / 2] = A - B;
                    Weight *= Step;
                }
            }
        }
    };
    for (int Axis = 0; Axis < 2; ++Axis)
        for (int I = 0; I < Size; ++I)
        {
            for (int J = 0; J < Size; ++J) Line[J] = Field[Axis == 0 ? I * Size + J : J * Size + I];
            Transform();
            for (int J = 0; J < Size; ++J) Field[Axis == 0 ? I * Size + J : J * Size + I] = Line[J];
        }
    FDiffractionPupil Result;
    Result.Size = Size;
    Result.Samples = Pupil;
    Result.Transmission = Transmission;
    Result.Power.resize(Field.size());
    for (std::size_t I = 0; I < Field.size(); ++I) Result.Power[I] = std::norm(Field[I]);
    if (!(Transmission > 0.0)) throw std::runtime_error("Aperture PNG must contain a transmitting region");
    return Result;
}

inline std::vector<float> MakeDiffractionKernel(const FDiffractionPupil& Pupil,
    double DiameterMeters, double WavelengthNanometers, double PixelAngle)
{
    int Size = Pupil.Size;
    // theta = lambda * k * pupilSamples / (fftSize * D)。像素角尺寸由视场决定。
    double FrequencyPerPixel = PixelAngle * double(Size) * DiameterMeters
        / (double(Pupil.Samples) * WavelengthNanometers * 1e-9);
    std::vector<float> Kernel(std::size_t(Size) * Size * 6, 0.0f);
    // 三个代表波长；色散尺度近似，不宣称完整光谱光学。
    constexpr double Wavelengths[]{650.0 / 550.0, 1.0, 450.0 / 550.0};
    for (int C = 0; C < 3; ++C)
        for (int Y = 0; Y < Size; ++Y)
            for (int X = 0; X < Size; ++X)
            {
                double Fx = (X < Size / 2 ? X : X - Size) * FrequencyPerPixel / Wavelengths[C];
                double Fy = (Y < Size / 2 ? Y : Y - Size) * FrequencyPerPixel / Wavelengths[C];
                if (std::abs(Fx) >= Size / 2 - 1 || std::abs(Fy) >= Size / 2 - 1) continue;
                int Ix = int(std::floor(Fx)), Iy = int(std::floor(Fy));
                double Tx = Fx - Ix, Ty = Fy - Iy, Value = 0.0;
                for (int Dy = 0; Dy < 2; ++Dy)
                    for (int Dx = 0; Dx < 2; ++Dx)
                    {
                        int Sx = (Ix + Dx + Size) % Size, Sy = (Iy + Dy + Size) % Size;
                        Value += Pupil.Power[Sy * Size + Sx] * (Dx ? Tx : 1.0 - Tx) * (Dy ? Ty : 1.0 - Ty);
                    }
                Kernel[2 * (C * Size * Size + Y * Size + X)] = float(Value / (Wavelengths[C] * Wavelengths[C]));
            }
    for (int C = 0; C < 3; ++C)
    {
        double Sum = 0.0;
        for (int I = 0; I < Size * Size; ++I) Sum += Kernel[2 * (C * Size * Size + I)];
        for (int I = 0; I < Size * Size; ++I) Kernel[2 * (C * Size * Size + I)] /= float(Sum);
    }
    return Kernel;
}

// 独立核检查保留一个明确的单位频率网格入口。
inline std::vector<float> MakeDiffractionKernel(int Size)
{
    auto Pupil = LoadDiffractionPupil(Size);
    return MakeDiffractionKernel(Pupil, 550e-9 * Pupil.Samples / Size, 550.0, 1.0);
}
}

#pragma once
#include "PlanetCondensate.h"
#include <array>
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <limits>
#include <glm/glm.hpp>

namespace Npgs::World
{
struct FPlanetClimatePhysical
{
    float HeatTransport = -1.0f; // W m^-2 K^-1；负值采用有标记的环流先验。
    float ObliquityCosine = 2.0f; // [-1,1]为显式倾角，其他值从轨道与自转轴派生。
    float DragTime = 1e5f; // s；低自转率时限制科氏主导输热标度的线性阻力时间先验。
    float LapseRate = -1.0f; // K/m；负值从干/湿绝热梯度推定。
    float InternalFlux = 0.0f; // W/m2。
    float SurfaceEmissivity = 0.95f; // 可见热辐射的灰体先验，与温室有效OLR系数分别维护。
    float FrostMassColumn = -1.0f; // kg/m2；负值按可凝结大气柱估计季节库存。
    float SnowGrainRadius = 300e-6f;
    float IceGrainRadius = 5e-3f;
    float SnowAsymmetry = 0.89f;
    float SolidDensity = -1.0f;
    glm::vec3 FrozenAbsorption{-1.0f}; // m^-1；负值使用已说明来源的光学模型。
    std::uint32_t SurfaceCondensate = 0; // EPlanetCondensate；生成器水库存之外的分子组成须明确输入。
    std::uint32_t Provenance = 0;
};

inline constexpr unsigned PlanetClimateSamples = 64;
using FPlanetClimateProfile = std::array<double, PlanetClimateSamples>;

// 日平均入射的解析时角积分；端点包括极昼、极夜。x=sin(latitude)。
inline double PlanetDailyInsolation(double X, double DeclinationSine)
{
    constexpr double Pi = 3.14159265358979323846;
    double A = X * DeclinationSine;
    double B = std::sqrt(std::max(0.0, (1-X*X)*(1-DeclinationSine*DeclinationSine)));
    if (!(B > 0)) return std::max(0.0, A);
    double H = std::acos(std::clamp(-A/B, -1.0, 1.0));
    return (A*H+B*std::sin(H))/Pi;
}

inline FPlanetClimateProfile PlanetAnnualInsolation(double ObliquityCosine)
{
    constexpr double Pi = 3.14159265358979323846;
    FPlanetClimateProfile Result{};
    double Tilt = std::sqrt(std::max(0.0,1-ObliquityCosine*ObliquityCosine));
    double Mean = 0;
    for (unsigned I = 0; I < Result.size(); ++I)
    {
        double X = -1+2*(I+.5)/Result.size();
        for (unsigned J = 0; J < 128; ++J)
            Result[I] += PlanetDailyInsolation(X,Tilt*std::sin(2*Pi*(J+.5)/128))/128;
        Mean += Result[I]/Result.size();
    }
    for (double& Value : Result) Value /= Mean;
    return Result;
}

// 同步行星以平均星下点为极轴。dt/r² 正比于真近点角增量，故按真近点角等距平均。
// f-M 是光学天平动。每环沿方位的正入射余弦积分与日平均时角积分同形。
inline FPlanetClimateProfile PlanetLockedInsolation(double Eccentricity)
{
    FPlanetClimateProfile Result{};
    constexpr unsigned Nodes = 64;
    double Mean = 0.0;
    for (unsigned J = 0; J < (Eccentricity == 0.0 ? 1u : Nodes); ++J)
    {
        double F = 6.283185307179586 * (J + 0.5) / Nodes;
        double E = std::atan2(std::sqrt(1.0 - Eccentricity * Eccentricity) * std::sin(F),
            Eccentricity + std::cos(F));
        double Projection = std::cos(F - E + Eccentricity * std::sin(E));
        for (unsigned I = 0; I < Result.size(); ++I)
        {
            double X = (2.0 * I + 1.0) / Result.size() - 1.0;
            double Flux = Eccentricity == 0.0 ? std::max(X, 0.0) : PlanetDailyInsolation(X, Projection);
            Result[I] += Flux;
            Mean += Flux / Result.size();
        }
    }
    for (double& Value : Result) Value /= Mean;
    return Result;
}

// 保守等面积有限体积EBM：c*T^4-D*d_x[(1-x^2)*d_x T]=Q。
// 从全域上解开始，凸辐射项与M矩阵保证Newton迭代正性；不需要钳制温度。
inline FPlanetClimateProfile PlanetSolveClimate(const FPlanetClimateProfile& Heating,
    double RadiationCoefficient, double HeatTransport)
{
    if (!(RadiationCoefficient > 0 && HeatTransport >= 0))
        throw std::invalid_argument("Invalid planetary climate transport");
    double Maximum = *std::max_element(Heating.begin(),Heating.end());
    if (*std::min_element(Heating.begin(),Heating.end()) < 0)
        throw std::invalid_argument("Negative climate heating");
    FPlanetClimateProfile Temperature{}, Upper{}, Right{};
    if (!(Maximum > 0)) return Temperature;
    if (HeatTransport == 0.0)
    {
        for (unsigned I = 0; I < Temperature.size(); ++I)
            Temperature[I] = std::sqrt(std::sqrt(Heating[I] / RadiationCoefficient));
        return Temperature;
    }
    Temperature.fill(std::pow(Maximum/RadiationCoefficient,.25));
    constexpr unsigned N = PlanetClimateSamples;
    constexpr double Dx = 2.0/N;
    for (unsigned Iteration = 0; Iteration < 64; ++Iteration)
    {
        double Residual = 0;
        for (unsigned I = 0; I < N; ++I)
        {
            double LeftX = -1+I*Dx, RightX = LeftX+Dx;
            double L = HeatTransport*(1-LeftX*LeftX)/(Dx*Dx);
            double R = HeatTransport*(1-RightX*RightX)/(Dx*Dx);
            double T = Temperature[I], Radiation = RadiationCoefficient*T*T*T*T;
            double Diffusion = (I ? L*(T-Temperature[I-1]) : 0)
                + (I+1<N ? R*(T-Temperature[I+1]) : 0);
            Residual = std::max(Residual,std::abs(Radiation+Diffusion-Heating[I]));
            double Diagonal = 4*RadiationCoefficient*T*T*T+L+R;
            double Value = Heating[I]+3*Radiation;
            if (I)
            {
                Diagonal -= L*Upper[I-1];
                Value += L*Right[I-1];
            }
            Upper[I] = R/Diagonal;
            Right[I] = Value/Diagonal;
        }
        double Roundoff = 16*std::numeric_limits<double>::epsilon()
            * HeatTransport*Temperature.front()/(Dx*Dx);
        if (Residual <= 1e-11*Maximum+Roundoff) return Temperature;
        Temperature[N-1] = Right[N-1];
        for (unsigned I = N-1; I-- > 0;) Temperature[I] = Right[I]+Upper[I]*Temperature[I+1];
    }
    throw std::runtime_error("Planetary climate equilibrium did not converge");
}

inline FPlanetClimateProfile MakePlanetClimate(const FPlanetClimatePhysical& Physical,
    double MeanTemperature, double ReferenceIrradiance, double BondAlbedo, double Emissivity,
    double Pressure, double MolarMass, double SpinRate, double ObliquityCosine,
    double SynchronousEccentricity = -1.0)
{
    FPlanetClimateProfile Result{};
    if (!(MeanTemperature > 0)) return Result;
    double MeanHeating = ReferenceIrradiance > 0
        ? ReferenceIrradiance*(1-BondAlbedo)/4 : std::max(0.0,Emissivity)*5.670374419e-8*std::pow(MeanTemperature,4);
    MeanHeating += Physical.InternalFlux;
    if (!(MeanHeating > 0)) { Result.fill(MeanTemperature); return Result; }
    double Radiative = MeanHeating/std::pow(MeanTemperature,4);
    auto Forcing = SynchronousEccentricity >= 0.0
        ? PlanetLockedInsolation(SynchronousEccentricity) : PlanetAnnualInsolation(ObliquityCosine);
    for (double& Value : Forcing) Value = (MeanHeating-Physical.InternalFlux)*Value+Physical.InternalFlux;
    double D = Physical.HeatTransport;
    if (D < 0)
    {
        // Williams/Kasting族的P*Cp*M^-2*Omega^-2标度；低转速阻力项是显式扩展先验。
        double Drag = 1.0/Physical.DragTime, EarthSpin = 7.2921159e-5;
        double CpRatio = MolarMass > 0 ? (3.5*8.31446261815324/MolarMass)/1004.0 : 0;
        double MassRatio = MolarMass > 0 ? .028965/MolarMass : 0;
        D = .5394*(Pressure/101325)*CpRatio*MassRatio*MassRatio
            *(EarthSpin*EarthSpin+Drag*Drag)/(SpinRate*SpinRate+Drag*Drag);
    }
    return PlanetSolveClimate(Forcing,Radiative,D);
}

inline double PlanetBoilingTemperature(EPlanetCondensate Species, double Pressure)
{
    auto Properties = PlanetCondensateProperties(Species);
    if (Pressure < Properties.TriplePressure) return Properties.TripleTemperature;
    if (Pressure >= Properties.CriticalPressure) return Properties.CriticalTemperature;
    double Lower = Properties.TripleTemperature;
    double Upper = std::nextafter(Properties.CriticalTemperature,0.0);
    for (unsigned I = 0; I < 48; ++I)
    {
        double Middle = .5*(Lower+Upper);
        if (PlanetLiquidSaturation(Species,Middle).Pressure < Pressure) Lower = Middle;
        else Upper = Middle;
    }
    return .5*(Lower+Upper);
}
}

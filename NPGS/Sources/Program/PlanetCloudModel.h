#pragma once
#include "PlanetCondensate.h"
#include "PlanetCloudChemistry.h"
#include <array>
#include <algorithm>
#include <glm/glm.hpp>

namespace Npgs::World
{
struct FPlanetWeatherPhysical
{
    // 负值表示采用明确标记的成分先验；零表示该物种不存在。
    std::array<float, 4> CondensableMoleFraction{-1.0f, -1.0f, -1.0f, -1.0f};
    float HydrogenSulfideMoleFraction = -1.0f;
    float RelativeHumidity = 0.75f;
    float DropletRadius = 12e-6f;
    float DropletVariance = 0.1f;
    float RetainedCondensate = 0.05f;
    float LayerLogPressureExtent = 0.5f; // 缺少逆温/夹卷数据时的混合层厚度先验。
    // 数密度边缘0→1的米制尺度。20m为暖水云先验；其余物种暂沿用，非观测拟合。
    std::array<float, 4> NumberDensityTransitionMeters{20.0f, 20.0f, 20.0f, 20.0f};
    std::uint32_t Enabled = 1;
    std::uint32_t Provenance = 0;
};

struct alignas(16) FPlanetCloudLayerGpu
{
    glm::vec4 Shape{};       // 底/顶高度m、平均粒子质量密度kg/m3、水平相关长度m。
    glm::vec4 Extinction{};  // RGB体消光m^-1、平均相函数g。
    glm::vec4 Scattering{};  // RGB体散射m^-1、覆盖率。
    glm::vec4 Microphysics{};// 粒子半径m、有效方差、材料密度kg/m3、参考温度K。
    glm::uvec4 State{};      // 物种、角响应索引(2族为母层索引)、来源、族(0液滴/1光球/2混合冰/3凝华冰)。
    glm::vec4 Dynamics{};   // x: 凝结对流抑制ξ；y: 液滴数密度边缘尺度m；z: 巨行星深层甲烷摩尔分数。
};
static_assert(sizeof(FPlanetCloudLayerGpu) == 96);

inline double PlanetGiantCloudAbundance(const FPlanetWeatherPhysical& Weather, unsigned Species,
    double IceGiantFraction)
{
    if (Species < 4 && Weather.CondensableMoleFraction[Species] >= 0.0f)
        return Weather.CondensableMoleFraction[Species];
    if (Species == 4 && Weather.HydrogenSulfideMoleFraction >= 0.0f)
        return Weather.HydrogenSulfideMoleFraction;
    // Composition endmembers, explicitly inferred when no abundance is given.
    // Type is a prior only; temperature still decides which phases can exist.
    constexpr std::array Gas{0.003, 0.0003, 0.0, 0.002, 0.00006};
    constexpr std::array Ice{0.03, 0.00017, 0.0, 0.04, 0.00087};
    return Gas[Species] + IceGiantFraction * (Ice[Species] - Gas[Species]);
}

inline FPlanetCondensationLevel PlanetSulfurReactionLevel(const FPlanetWeatherPhysical& Weather,
    double IceGiantFraction,double Temperature,double Pressure,double Gravity,double Cp,double Rd)
{
    return PlanetTraceCloudLevel(Temperature, Pressure,
        PlanetGiantCloudAbundance(Weather,1,IceGiantFraction)*PlanetGiantCloudAbundance(Weather,4,IceGiantFraction),
        2.0,Gravity,Cp,Rd,180.0,300.0,PlanetAmmoniumHydrosulfidePressureProduct);
}

// 饱和伪绝热梯度的非稀释形式；用蒸气摩尔分数消去P-Psat分母，保留纯蒸气极限。
inline double PlanetMoistGradient(EPlanetCondensate Species, double Temperature, double Pressure,
    double DryGasConstant, double DrySpecificHeat)
{
    auto Saturation = PlanetLiquidSaturation(Species, Temperature);
    if (!Saturation.Valid) return 0.0;
    double VaporConstant = 8.31446261815324 / PlanetCondensateProperties(Species).MolarMass;
    double VaporHeat = (Species == EPlanetCondensate::Nitrogen ? 3.5 : 4.0) * VaporConstant;
    double Fraction = std::min(1.0, Saturation.Pressure / Pressure);
    double Dry = 1.0 - Fraction, Ratio = DryGasConstant / VaporConstant;
    double LatentHeat = VaporConstant * Temperature * Temperature * Saturation.LogPressureDerivative;
    double Numerator = DryGasConstant * Temperature * Dry + LatentHeat * Ratio * Fraction;
    double Denominator = DrySpecificHeat * Dry * Dry + Ratio * Fraction * VaporHeat * Dry
        + LatentHeat * Ratio * Fraction * Saturation.LogPressureDerivative;
    return Numerator / Denominator;
}

inline FPlanetCloudLayerGpu MakePlanetSolidCloud(const FPlanetWeatherPhysical& Weather,
    EPlanetCondensate Species, double X, bool Inferred, double T, double P,
    double Gravity, double Cp, double Rd, double Correlation, double ReferenceHeight,
    double MinimumTemperature)
{
    auto Base = PlanetSolidCondensationLevel(Species, T, P, X, Gravity, Cp, Rd, MinimumTemperature);
    if (!Base.Valid) return {};
    double TopTemperature = std::max(MinimumTemperature,
        Base.Temperature * std::exp(-Rd / Cp * Weather.LayerLogPressureExtent));
    if (!PlanetSolidSaturation(Species, TopTemperature).Valid) return {};
    double Height = Cp * (Base.Temperature - TopTemperature) / Gravity;
    if (!(Height > 0.0)) return {};
    double Column = 0.0;
    auto Properties = PlanetCondensateProperties(Species);
    for (unsigned Step = 0; Step < 64; ++Step)
    {
        double LocalT = Base.Temperature - (Base.Temperature - TopTemperature) * (Step + 0.5) / 64.0;
        double LocalP = Base.Pressure * std::pow(LocalT / Base.Temperature, Cp / Rd);
        double Vapor = PlanetSolidSaturation(Species, LocalT).Pressure / LocalP;
        // Suspended crystal retention is a sedimentation prior, not a solved
        // precipitation budget. Geometry uses a unit-integral vertical profile.
        Column += 0.2 * Weather.RetainedCondensate * std::max(0.0, X - Vapor)
            * Properties.MolarMass * LocalP / (8.31446261815324 * LocalT) * Height / 64.0;
    }
    if (!(Column > 0.0)) return {};
    constexpr std::array SolidDensity{917.0, 817.0, 1026.0, 520.0};
    double ParticleRadius = std::max(Weather.DropletRadius * 2.5, 10e-6);
    double Density = SolidDensity[unsigned(Species)];
    double Extinction = 1.5 * Column / (Height * Density * ParticleRadius);
    FPlanetCloudLayerGpu Layer;
    Layer.Shape = glm::vec4(ReferenceHeight + Base.Height, ReferenceHeight + Base.Height + Height,
        Column / Height, Correlation);
    Layer.Extinction = glm::vec4(Extinction, Extinction, Extinction, 0.75);
    Layer.Scattering = glm::vec4(glm::vec3(float(0.999 * Extinction)), Weather.RelativeHumidity);
    Layer.Microphysics = glm::vec4(ParticleRadius, Weather.DropletVariance, Density, Base.Temperature);
    Layer.State = glm::uvec4(unsigned(Species), 0u, Inferred ? 1u : 2u, 3u);
    Layer.Dynamics.x = float(PlanetCondensationInhibition(Properties.MolarMass,8.31446261815324/Rd,
        X,Base.Temperature,PlanetSolidSaturation(Species,Base.Temperature).LogPressureDerivative));
    return Layer;
}

inline std::array<FPlanetCloudLayerGpu, 4> MakePlanetCloudLayers(const FPlanetWeatherPhysical& Weather,
    double Radius, double Gravity, double Temperature, double Pressure, double MolarMass,
    double OceanMass, double SpinRate, double Wind, bool Giant, double ReferenceHeight = 0.0,
    double IceGiantFraction = 0.0)
{
    std::array<FPlanetCloudLayerGpu, 4> Result{};
    if (!Weather.Enabled || !(Temperature > 0.0 && Pressure > 0.0 && MolarMass > 0.0
        && Weather.DropletRadius > 0.0 && Weather.RetainedCondensate > 0.0)) return Result;
    constexpr double Gas = 8.31446261815324;
    double Rd = Gas / MolarMass, Cp = 3.5 * Rd;
    // 高温/深包层需要完整EOS；这里给出可见低压理想气体天气模型，不把核心质量混入云。
    if (MolarMass > 0.04) Cp = 4.5 * Rd;
    double Rhines = std::abs(SpinRate) > 0.0 && Wind > 0.0
        ? std::sqrt(Wind * Radius / (2.0 * std::abs(SpinRate))) : Radius;
    double Correlation = Radius * Rhines / std::hypot(Radius, Rhines);
    const std::array<double, 4> LiquidDensity{1000.0, 681.8, 808.0, 422.6};
    FPlanetCloudLayerGpu WaterIce{};
    glm::vec2 MixedLiquid{};
    for (unsigned I = 0; I < 4; ++I)
    {
        auto Species = EPlanetCondensate(I);
        auto Properties = PlanetCondensateProperties(Species);
        double X = Weather.CondensableMoleFraction[I];
        bool Inferred = X < 0.0;
        if (Inferred)
        {
            X = Giant ? PlanetGiantCloudAbundance(Weather,I,IceGiantFraction) : 0.0;
            auto Saturation = PlanetLiquidSaturation(Species, Temperature);
            if (Species == EPlanetCondensate::Water && !Saturation.Valid)
                Saturation = PlanetWaterSublimation(Temperature);
            if (!Giant && I == 0 && OceanMass > 0.0 && Saturation.Valid)
                X = std::min(1.0, Weather.RelativeHumidity * Saturation.Pressure / Pressure);
        }
        if (!(X > 0.0 && X <= 1.0)) continue;
        double ParcelTemperature = Temperature, ParcelPressure = Pressure, ParcelHeight = 0.0;
        if (Giant && Temperature < 1.25 * Properties.TripleTemperature)
        {
            // 从同一对流温压曲线上的暖侧抬升，允许液水层位于一巴面以下。
            ParcelTemperature = 1.25 * Properties.TripleTemperature;
            ParcelPressure *= std::pow(ParcelTemperature / Temperature, Cp / Rd);
            ParcelHeight = Cp * (Temperature - ParcelTemperature) / Gravity;
        }
        auto Base = PlanetCondensationLevel(Species, ParcelTemperature, ParcelPressure, X, Gravity, Cp, Rd);
        if (Giant && I == 1)
        {
            auto Reaction=PlanetSulfurReactionLevel(Weather,IceGiantFraction,Temperature,Pressure,Gravity,Cp,Rd);
            if (Reaction.Valid && (!Base.Valid || Base.Temperature<Reaction.Temperature))
            {
                // Upper-deck complete rainout closure. A deeper liquid layer
                // must retain the abundance before the sulfur reaction occurs.
                X=std::max(0.0,X-PlanetGiantCloudAbundance(Weather,4,IceGiantFraction));
                if (!(X>0.0)) continue;
                Base=PlanetCondensationLevel(Species,ParcelTemperature,ParcelPressure,X,Gravity,Cp,Rd);
            }
        }
        auto Melting = PlanetCondensateMelting(Species, Base.Pressure);
        if (!Base.Valid || !Melting.Valid || Base.Temperature <= Melting.Temperature)
        {
            // A dry adiabat has no tropopause. Limit its extrapolation with an
            // explicit temperature-floor prior rather than creating methane
            // ice above a warm Jovian stratosphere. A retrieved T(P) can replace it.
            constexpr std::array FitMinimum{50.0, 15.0, 10.0, 20.6};
            double Minimum = std::max(FitMinimum[I], Giant ? 0.6 * Temperature : 0.7 * Temperature);
            Result[I] = MakePlanetSolidCloud(Weather, Species, X, Inferred, ParcelTemperature,
                ParcelPressure, Gravity, Cp, Rd, Correlation, ReferenceHeight + ParcelHeight, Minimum);
            continue;
        }
        double Bottom = ParcelHeight + Base.Height;
        double T = Base.Temperature, P = Base.Pressure, Height = Bottom;
        double LiquidColumn = 0.0;
        bool FrozenBoundary = false;
        double DLog = double(Weather.LayerLogPressureExtent) / 128.0;
        if (!(DLog > 0.0)) continue;
        for (unsigned Step = 0; Step < 128; ++Step)
        {
            double Gradient = PlanetMoistGradient(Species, T, P, Rd, Cp);
            if (!(Gradient > 0.0)) break;
            // 压力相关熔点与饱和曲线的有效域同时限制液滴层，不能沿用固定三相点截断。
            auto EndTemperature = [&](double StepSize) {
                return T - StepSize * PlanetMoistGradient(Species,
                    T - 0.5 * StepSize * Gradient, P * std::exp(-0.5 * StepSize), Rd, Cp);
            };
            auto LiquidMargin = [&](double StepSize) {
                auto Boundary = PlanetCondensateMelting(Species, P * std::exp(-StepSize));
                return Boundary.Valid ? EndTemperature(StepSize)
                    - std::max(Properties.TripleTemperature, Boundary.Temperature) : -1.0;
            };
            double Actual = std::min(DLog, (T - Properties.TripleTemperature) / Gradient);
            if (!(Actual > 0.0)) break;
            bool ReachedBoundary = LiquidMargin(Actual) <= 0.0;
            if (ReachedBoundary)
            {
                double Lower = 0.0, Upper = Actual;
                for (unsigned Iteration = 0; Iteration < 40; ++Iteration)
                {
                    double Middle = 0.5 * (Lower + Upper);
                    if (LiquidMargin(Middle) > 0.0) Lower = Middle;
                    else Upper = Middle;
                }
                Actual = 0.5 * (Lower + Upper);
            }
            double MiddleT = T - 0.5 * Actual * Gradient, MiddleP = P * std::exp(-0.5 * Actual);
            auto Saturation = PlanetLiquidSaturation(Species, MiddleT);
            if (!Saturation.Valid) break;
            double Vapor = std::min(X, Saturation.Pressure / MiddleP);
            double Liquid = Weather.RetainedCondensate * (X - Vapor) * Properties.MolarMass * MiddleP / (Gas * MiddleT);
            double GasMolar = (1.0 - Vapor) * MolarMass + Vapor * Properties.MolarMass;
            double DeltaHeight = Gas * MiddleT / (GasMolar * Gravity) * Actual;
            LiquidColumn += Liquid * DeltaHeight;
            Height += DeltaHeight;
            T -= Actual * PlanetMoistGradient(Species, MiddleT, MiddleP, Rd, Cp);
            P *= std::exp(-Actual);
            if (ReachedBoundary)
            {
                FrozenBoundary = true;
                break;
            }
        }
        if (!(Height > Bottom && LiquidColumn > 0.0 && Radius + Bottom > 0.0)) continue;
        auto& Layer = Result[I];
        Layer.Shape = glm::vec4(ReferenceHeight + Bottom, ReferenceHeight + Height, LiquidColumn / (Height - Bottom), Correlation);
        Layer.Microphysics = glm::vec4(Weather.DropletRadius, Weather.DropletVariance, LiquidDensity[I], Base.Temperature);
        Layer.State = glm::uvec4(I, 0u, Inferred ? 1u : 2u, 0u);
        Layer.Scattering.w = Weather.RelativeHumidity;
        Layer.Dynamics.y = std::max(0.0f, Weather.NumberDensityTransitionMeters[I]);
        // 实际消光与相函数由共享液滴模型填入，不预设Qext=2或固定HG参数。
        if (Species == EPlanetCondensate::Water && FrozenBoundary && !Giant)
        {
            // The unresolved upper-troposphere temperature is a morphology
            // prior, not a diagnosed tropopause. Ice continues the same plume
            // above the liquid freezing boundary rather than clipping its anvil.
            double IceTopTemperature = std::min(T, 205.0);
            double IceHeight = Cp * (T - IceTopTemperature) / Gravity;
            if (!(IceHeight > 0.0)) continue;
            // No freezing nucleus population is available. A smooth phase
            // fraction from the freezing level to 235 K is an explicit prior.
            // Both phases share geometry; their optical coefficients use
            // phase-weighted thickness, so the shader applies this weight once.
            double MixedHeight = std::min(IceHeight, Cp * std::max(0.0, T - 235.0) / Gravity);
            double IceColumn = 0.0, MixedColumn = 0.0;
            for (unsigned Step = 0; Step < 128; ++Step)
            {
                double Z = IceHeight * (Step + 0.5) / 128.0;
                double IceT = T - Gravity * Z / Cp;
                double IceP = P * std::pow(IceT / T, Cp / Rd);
                double Phase = MixedHeight > 0.0 ? std::min(1.0, Z / MixedHeight) : 1.0;
                Phase = Phase * Phase * (3.0 - 2.0 * Phase);
                auto IceSaturation = PlanetWaterSublimation(IceT);
                auto LiquidSaturation = PlanetSupercooledWaterSaturation(IceT);
                double SaturationPressure = IceSaturation.Pressure;
                if (LiquidSaturation.Valid)
                    SaturationPressure = (1.0 - Phase) * LiquidSaturation.Pressure
                        + Phase * IceSaturation.Pressure;
                double Vapor = SaturationPressure / IceP;
                // Sedimentation retains less suspended mass than in the
                // liquid plume. This factor remains an explicit prior.
                double Mass = Weather.RetainedCondensate * std::max(0.0, X - Vapor)
                    * Properties.MolarMass * IceP / (Gas * IceT);
                IceColumn += 0.2 * Phase * Mass * IceHeight / 128.0;
                MixedColumn += (1.0 - Phase) * Mass * IceHeight / 128.0;
            }
            constexpr double IceRadius = 30e-6, IceDensity = 917.0;
            double MeanDensity = IceColumn / (IceHeight - 0.5 * MixedHeight);
            MixedLiquid = glm::vec2(ReferenceHeight + Height + MixedHeight,
                (LiquidColumn + MixedColumn) / (Height - Bottom + 0.5 * MixedHeight));
            double Extinction = 1.5 * MeanDensity / (IceDensity * IceRadius);
            WaterIce.Shape = glm::vec4(ReferenceHeight + Height, ReferenceHeight + Height + IceHeight,
                MeanDensity, Correlation);
            WaterIce.Extinction = glm::vec4(Extinction, Extinction, Extinction, 0.75);
            WaterIce.Scattering = glm::vec4(glm::vec3(float(0.999 * Extinction)), Weather.RelativeHumidity);
            WaterIce.Microphysics = glm::vec4(IceRadius, 0.1, IceDensity, T);
            WaterIce.State = glm::uvec4(I, I, Inferred ? 1u : 2u, 2u);
        }
    }
    if (WaterIce.Shape.z > 0.0f)
    {
        auto Free = std::find_if(Result.rbegin(), Result.rend(),
            [](const auto& Layer) { return !(Layer.Shape.z > 0.0f); });
        if (Free != Result.rend())
        {
            *Free = WaterIce;
            auto& Parent = Result[WaterIce.State.y];
            Parent.Shape.y = MixedLiquid.x;
            Parent.Shape.z = MixedLiquid.y;
        }
    }
    return Result;
}
}

#pragma once

#include <array>
#include <cstdint>
#include <type_traits>
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <limits>
#include <vector>
#include "PlanetSurfaceModel.h"
#include "Engine/Shaders/Materials/PlanetTerrainRay.h"
#include "PlanetCloudModel.h"
#include "PlanetSurfaceClimate.h"
#include "PlanetAurora.h"
#include "PlanetDropletTable.h"
#include "Engine/Shaders/Materials/PlanetWaveSpectrum.h"
#include "Engine/Shaders/Materials/PlanetLiquidOptics.h"
#include <glm/glm.hpp>

namespace Npgs::World
{
// 环属于行星物理描述；源生成器只给质量与平均轨道，宽度/粒径/厚度为显式模型先验。
struct FPlanetRingPhysical
{
    double MassKg = 0.0;
    double InnerRadius = 0.0;
    double OuterRadius = 0.0;
    float HalfThickness = 10.0f;
    float ParticleRadius = 1.0f;
    float ParticleDensity = 1000.0f;
    glm::vec3 SingleScatteringAlbedo{0.6f};
    std::uint32_t Provenance = 0; // 0: 无环；1: 生成数据+推定结构；2: 显式输入。
};

// 保留生成器的质量分类；Z/Volatiles 并不是分子混合比。
struct FPlanetPhysical
{
    std::array<double, 3> AtmosphereMass{}; // Z、Volatiles、EnergeticNuclide，kg。
    std::array<double, 3> CoreMass{};
    std::array<double, 3> OceanMass{};
    double CrustMineralMass = 0.0;
    double OrganismBiomassKg = 0.0; // 只有实际生成或明确给出的生物量驱动生物色素。
    float BondAlbedo = 0.0f;
    float EffectiveEmissivity = 0.0f;
    float ReferenceIrradiance = 0.0f;
    float AtmosphereReferencePressure = -1.0f; // Pa；负值：固体按气体库存，巨行星半径采用一巴面。
    float Oblateness = 0.0f;
    float MagneticField = 0.0f;
    float EscapeVelocity = 0.0f;
    std::uint32_t Migrated = 0;
    std::uint32_t Provenance = 0; // 0: 未提供详细数据；1: 生成器；2: 显式编辑。
    FPlanetRingPhysical Rings;
    FPlanetWeatherPhysical Weather;
    FPlanetAuroraPhysical Aurora;
    FPlanetAirglowPhysical Airglow;
    FPlanetGeologyPhysical Geology;
    FPlanetClimatePhysical Climate;
    float WindSpeed19m = 7.0f; // 缺天气数据时的充分发展风浪先验，不代表测量。
    float ReliefStress = 1e8f; // Pa；地形高度的有效承载应力先验。
    std::uint32_t SurfaceModel = 1; // 1: 由质量与稳定种子生成；不伪称构造演化模拟。

    double AtmosphereMassKg() const
    {
        return AtmosphereMass[0] + AtmosphereMass[1] + AtmosphereMass[2];
    }

    double OceanMassKg() const
    {
        return OceanMass[0] + OceanMass[1] + OceanMass[2];
    }
};

static_assert(std::is_trivially_copyable_v<FPlanetPhysical>);

// 与 Materials/PlanetData.glsl 保持 std430 布局；长度 m，系数 m^-1。
struct alignas(16) FPlanetGpu
{
    glm::vec4 Shape{};             // 赤道半径、极轴/赤道轴、介质支撑高度、实体半径。
    glm::vec4 Rayleigh{};          // RGB 散射系数、标高。
    glm::vec4 MieScattering{};      // RGB 散射系数、标高。
    glm::vec4 MieExtinction{};      // RGB 消光系数、相函数 g。
    glm::vec4 Absorption{};         // RGB 吸收系数、标高。
    glm::vec4 Ground{};             // 线性反照率、微表面粗糙度。
    glm::vec4 Ocean{};              // 等效凝聚层深度、气候平均液体面积、折射率、微表面粗糙度（负值仅漫射）。
    glm::vec4 Thermal{};            // 平均温度、Bond反照率、表面灰体发射率、气压Pa。
    glm::vec4 SpinAxis{};
    glm::vec4 Geometry{};          // 半径低位、极轴比例低位、椭球伸缩系数高/低位。
    glm::vec4 Chemistry{};          // 推定平均摩尔质量、去偏振率、相态、保留。
    glm::uvec4 State{};             // 类型、数据来源、稳定种子、保留。
    glm::uvec4 Lighting{};          // 照明起点、数量、遮挡起点、数量。
    glm::vec4 Terrain{};           // 起伏尺度、未居中高度均值、海平面、平均水体覆盖。
    glm::vec4 OceanWaves{};        // g、19.5m风速、液体表面张力、液体密度，SI。
    glm::vec4 RingShape{};         // 内/外半径、半厚度、法向光深。
    glm::vec4 RingOptics{};        // RGB单次散射反照率、相函数g。
    glm::vec4 Geology{}; // 端元高差/起伏、面积阈值、过渡宽、分异面积。
    glm::vec4 TerrainBounds{}; // 保守高度下/上界、海水负载放大率、沿光线曲率界。
    glm::vec4 Evolution{}; // 年龄 Gyr、内源活动、液态水侵蚀、生物量响应。
    glm::vec4 MeanSurface{}; // 未分辨漫反射的面积均值 RGB、凝聚物的冻结面积。
    std::array<glm::vec4, 12> WaveModes{}; // 物体轴波矢(cycle/m)、高度幅度m。
    std::array<glm::vec4, 3> WaveFrequencies{}; // cycle/s，与WaveModes顺序一致。
    FPlanetClimateGpu Climate;
};

static_assert(sizeof(FPlanetGpu) == 1424);
static_assert(offsetof(FPlanetGpu, Climate) == 576);

inline bool PlanetHasWaterReflection(const FPlanetGpu& Planet)
{
    return Planet.Ocean.w >= 0.0f && Planet.Ocean.y > 0.0f;
}

// 每帧近景入口独立于静态材质表；位置以相机为原点，长度 m，速度为 v/c。
struct alignas(16) FPlanetFrameGpu
{
    glm::vec4 PositionHigh{};
    glm::vec4 PositionLow{};
    glm::vec4 Velocity{};
    glm::uvec4 State{};
    glm::vec4 Emission{}; // 额外表面自发光，独立于温度和反射。
    glm::vec4 CameraEventHigh{}; // 观测事件相对推迟轨道参考事件，行星局部 xyz, ct，m。
    glm::vec4 CameraEventLow{};
    glm::vec4 FarRadiance{}; // RGB: rest-frame disk mean; w: projected area / (pi R^2).
    glm::vec4 SurfaceRotation{}; // 参考事件自转cos/sin高位及低位。
    std::array<glm::vec4, 3> WavePhases{}; // 参考事件的波周期相位。
    glm::vec4 Aurora{}; // 沉降能流、椭圆cos边界、漂移相位。
    glm::vec4 CloudRotation{}; // 自转与云层平均平流的组合cos/sin高低位；天气图不因平流重建。
};

static_assert(sizeof(FPlanetFrameGpu) == 224);

struct FPlanetTable
{
    std::vector<FPlanetGpu> Entries;
    std::vector<std::array<FPlanetCloudLayerGpu, 4>> Clouds;
    FPlanetDropletTable Droplets;
    std::vector<FPlanetEmissionGpu> Emission;
    std::vector<std::uint32_t> Owners;
    std::vector<std::uint32_t> Versions;
    std::vector<std::uint32_t> Changes;
};

// NASA PDS Planetary Atmospheres Node, Rayleigh Optical Depth (Allen 系数)。
// 只推定气体家族；生成器未提供 O3/气溶胶时不凭空加入地球臭氧或雾霾。
inline glm::dvec3 PlanetRayleighCrossSection(double A, double B, double Depolarization)
{
    constexpr double Pi = 3.14159265358979323846;
    constexpr double StandardNumberDensity = 2.686780111e25;
    const glm::dvec3 Wavelength(680e-9, 550e-9, 440e-9);
    auto Refractivity = A * (1.0 + B * 1e-12 / (Wavelength * Wavelength));
    double King = (6.0 + 3.0 * Depolarization) / (6.0 - 7.0 * Depolarization);
    return (32.0 * Pi * Pi * Pi * King / (3.0 * StandardNumberDensity * StandardNumberDensity))
        * Refractivity * Refractivity / glm::pow(Wavelength, glm::dvec3(4.0));
}

inline double PlanetAtmosphereSupport(double Radius, double Height, double Extinction)
{
    if (!(Extinction > 0.0)) return 0.0;
    constexpr double Pi = 3.14159265358979323846;
    // 光深容差不是可见度阈值；强源与HDR响应会显示很稀薄的指数尾部。
    constexpr double TailOpticalDepth = double(std::numeric_limits<float>::min());
    // 任意 r/H 的整条切线柱上界：2H + sqrt(2*pi*r*H)，不使用薄壳渐近式作保证。
    auto TailBound = [&](double Altitude) {
        return Extinction * std::exp(-Altitude / Height)
            * (2.0 * Height + std::sqrt(2.0 * Pi * (Radius + Altitude) * Height));
    };
    double Lower = 0.0, Upper = Height;
    while (TailBound(Upper) > TailOpticalDepth) Upper *= 2.0;
    for (unsigned I = 0; I < 48; ++I)
    {
        double Middle = 0.5 * (Lower + Upper);
        if (TailBound(Middle) > TailOpticalDepth) Lower = Middle;
        else Upper = Middle;
    }
    return Upper;
}

// PDS GBAT_0001, 1995low.tab. Equal-probability methane absorption bins
// in RGB bands 610-680, 510-580 and 430-490 nm, in (km amagat)^-1.
inline glm::dvec3 PlanetMethaneAbsorption(double NumberDensity,double Height)
{
    constexpr double AmagatPerKm=2.686780111e28;
    constexpr std::array<glm::dvec3,8> Bands{{
        {0.004150,0.001132,0.00002583},{0.010659,0.002614,0.00026689},
        {0.019723,0.003291,0.00042848},{0.034768,0.004895,0.00066159},
        {0.067068,0.008950,0.00102185},{0.108900,0.017632,0.00184172},
        {0.177091,0.035314,0.00448477},{0.505414,0.094041,0.01722384}
    }};
    double Column=NumberDensity*Height/AmagatPerKm;
    glm::dvec3 Result{};
    for(int Channel=0;Channel<3;++Channel)
    {
        // Match band-integrated transmission at the reference vertical column.
        double First=Bands.front()[Channel],Loss=0.0;
        for(const auto& Band : Bands)
            Loss+=std::expm1(-(Band[Channel]-First)*Column);
        Result[Channel]=First*NumberDensity/AmagatPerKm-std::log1p(Loss/Bands.size())/Height;
    }
    return Result;
}

inline bool PlanetHasHardSurface(int Type)
{
    return Type < 5 || Type > 10;
}

inline FPlanetGpu MakePlanetSurface(const FPlanetPhysical& Physical, double Mass, double Radius,
    float Temperature, int Type, std::uint32_t Seed, const glm::vec3& SpinAxis, float SpinPeriod = 0.0f,
    double OrbitObliquityCosine = 1.0, double AgeYears = 0.0, glm::dvec3 Substellar = glm::dvec3(0.0),
    double SynchronousEccentricity = -1.0)
{
    constexpr double Pi = 3.14159265358979323846;
    constexpr double Avogadro = 6.02214076e23;
    bool Giant = !PlanetHasHardSurface(Type);
    double PolarRatio = 1.0 - Physical.Oblateness;
    if (!(Radius > 0.0 && Mass > 0.0 && PolarRatio > 0.0 && PolarRatio <= 1.0))
        throw std::invalid_argument("Invalid planetary mass, radius or oblateness");
    if (!(AgeYears >= 0.0 && std::isfinite(AgeYears) && Physical.OrganismBiomassKg >= 0.0
        && std::isfinite(Physical.OrganismBiomassKg) && Physical.Weather.RelativeHumidity >= 0.0f))
        throw std::invalid_argument("Invalid planetary evolution inputs");
    FPlanetGpu Result;
    Result.Shape = glm::vec4(Radius, PolarRatio, 0.0, Giant ? 0.0 : Radius);
    Result.SpinAxis = glm::vec4(SpinAxis, SpinPeriod != 0.0f ? float(2.0 * Pi / SpinPeriod) : 0.0f);
    double AxisSquare = glm::dot(glm::dvec3(SpinAxis), glm::dvec3(SpinAxis));
    if (Physical.Oblateness != 0.0f && !(AxisSquare > 0.0))
        throw std::invalid_argument("Oblate planet needs a spin axis");
    double Stretch = Physical.Oblateness != 0.0f ? Physical.Oblateness / (PolarRatio * AxisSquare) : 0.0;
    Result.Geometry = glm::vec4(Radius - double(Result.Shape.x), PolarRatio - double(Result.Shape.y),
        float(Stretch), Stretch - double(float(Stretch)));
    Result.State = glm::uvec4(Type, Physical.Provenance, Seed, 0);
    Result.Thermal = glm::vec4(Temperature, Physical.BondAlbedo, Physical.Climate.SurfaceEmissivity, 0.0f);
    double Gravity = 6.67430e-11 * Mass / (Radius * Radius);
    double AtmosphereMass = Physical.AtmosphereMassKg();
    if (AtmosphereMass > 0.0 || Physical.AtmosphereReferencePressure > 0.0)
    {
        if (!(Temperature > 0.0)) throw std::invalid_argument("Atmosphere needs a positive temperature");
        double MolarMass, Depolarization;
        glm::dvec3 CrossSection;
        if (Giant)
        {
            // 富挥发物包层采用 H2/He 数目比 0.85/0.15；金属质量不等于气溶胶质量。
            MolarMass = 0.85 * 0.00201588 + 0.15 * 0.004002602;
            Depolarization = 0.85 * 0.02;
            CrossSection = 0.85 * PlanetRayleighCrossSection(13.58e-5, 7.52e-3, 0.02)
                + 0.15 * PlanetRayleighCrossSection(3.48e-5, 2.30e-3, 0.0);
        }
        else if (Type == 0 || Type == 3)
        {
            MolarMass = 0.0440095;
            Depolarization = 0.09;
            CrossSection = PlanetRayleighCrossSection(43.9e-5, 6.4e-3, Depolarization);
        }
        else
        {
            MolarMass = 0.0280134;
            Depolarization = 0.030;
            CrossSection = PlanetRayleighCrossSection(29.06e-5, 7.7e-3, Depolarization);
        }
        double Height = 8.31446261815324 * Temperature / (MolarMass * Gravity);
        // 同心扁椭球的体积雅可比为 PolarRatio，保留有限 H/R 的总质量归一。
        double Volume = 4.0 * Pi * PolarRatio * Height
            * (Radius * Radius + 2.0 * Radius * Height + 2.0 * Height * Height);
        // 巨行星总包层包含深部高压流体，不能把全部质量压进可见气氛的指数标高。
        // 总半径视为一巴等压面的先验；显式参考压力同时适用于所有来源的行星。
        double ReferencePressure = Physical.AtmosphereReferencePressure >= 0.0f
            ? Physical.AtmosphereReferencePressure : (Giant ? 1e5 : -1.0);
        double NumberDensity = ReferencePressure >= 0.0
            ? ReferencePressure / (1.380649e-23 * Temperature)
            : AtmosphereMass / Volume * Avogadro / MolarMass;
        auto Coefficient = CrossSection * NumberDensity;
        glm::dvec3 GasAbsorption{};
        if(Giant)
        {
            double Methane=PlanetGiantCloudAbundance(Physical.Weather,3,Type!=7 && Type!=10 ? 1.0 : 0.0);
            auto Saturation=Temperature<90.6941 ? PlanetSolidSaturation(EPlanetCondensate::Methane,Temperature)
                : PlanetLiquidSaturation(EPlanetCondensate::Methane,Temperature);
            if(Saturation.Valid)
                Methane=std::min(Methane,Saturation.Pressure/(NumberDensity*1.380649e-23*Temperature));
            GasAbsorption=PlanetMethaneAbsorption(Methane*NumberDensity,Height);
            Result.Absorption=glm::vec4(GasAbsorption,Height);
        }
        Result.Rayleigh = glm::vec4(Coefficient, Height);
        Result.Shape.z = float(PlanetAtmosphereSupport(Radius, Height,
            std::max({Coefficient.x+GasAbsorption.x,Coefficient.y+GasAbsorption.y,Coefficient.z+GasAbsorption.z})));
        Result.Chemistry.x = float(MolarMass);
        Result.Chemistry.y = float(Depolarization);
        // 压强与实际质量归一的剖面一致；厚壳不继续套用薄壳 gM/(4*pi*R^2)。
        Result.Thermal.w = float(NumberDensity * 1.380649e-23 * Temperature);
    }
    // 地表谱形只是假定，不从总 Z 质量虚构特定矿物或生物。
    glm::vec3 Color = Type == 2 ? glm::vec3(0.94f, 0.97f, 1.0f) : glm::vec3(1.0f, 0.88f, 0.74f);
    float Y = glm::dot(Color, glm::vec3(0.2126f, 0.7152f, 0.0722f));
    float Albedo = Physical.Provenance ? Physical.BondAlbedo : (Type == 2 ? 0.4f : 0.12f);
    // 固定亮度的谱形向灰轴退饱和：保持给定反照率，避免高反照率冰面产生 RGB>1。
    auto Chroma = Color / Y - glm::vec3(1.0f);
    float Peak = std::max({Chroma.x, Chroma.y, Chroma.z});
    float Saturation = Albedo > 0.0f && Peak > 0.0f ? std::min(1.0f, (1.0f / Albedo - 1.0f) / Peak) : 1.0f;
    Result.Ground = glm::vec4(Albedo * (glm::vec3(1.0f) + Saturation * Chroma), Type == 2 ? 0.35f : 0.85f);
    if (Physical.Climate.SurfaceCondensate >= 4) throw std::invalid_argument("Unknown surface condensate");
    auto Species = EPlanetCondensate(Physical.Climate.SurfaceCondensate);
    double LiquidDensity = PlanetCondensateDensity(Species);
    // 有海天体的目录半径已经包含海洋。水与其余质量按低压液体密度和整体平均密度
    // 分配相对体积，薄层极限 dM/dh=4πqR²ρ，纯凝聚物的内半径为零。不是深部 EOS。
    double OceanMass = Giant ? 0.0 : Physical.OceanMassKg();
    double WaterDepth = 0.0;
    if (OceanMass > 0.0)
    {
        double BulkDensity = 3.0 * Mass / (4.0 * Pi * PolarRatio * Radius * Radius * Radius);
        double OtherMass = Mass - OceanMass;
        if (OtherMass < 0.0) throw std::invalid_argument("Condensed mass exceeds body mass");
        WaterDepth = OtherMass > 0.0
            ? -Radius * std::expm1(-std::log1p((OceanMass / OtherMass) * (BulkDensity / LiquidDensity)) / 3.0)
            : Radius;
    }
    double ObliquityCosine = std::abs(Physical.Climate.ObliquityCosine) <= 1
        ? Physical.Climate.ObliquityCosine : OrbitObliquityCosine;
    FPlanetClimateProfile Profile;
    if (Giant) Profile.fill(Temperature);
    else Profile = MakePlanetClimate(Physical.Climate, Temperature, Physical.ReferenceIrradiance,
        Physical.BondAlbedo, Physical.EffectiveEmissivity, Result.Thermal.w, Result.Chemistry.x,
        Result.SpinAxis.w, ObliquityCosine, SynchronousEccentricity);

    auto Melting = PlanetCondensateMelting(Species, Result.Thermal.w);
    double Boiling = PlanetBoilingTemperature(Species, Result.Thermal.w);
    double Temperate = 0.0;
    if (Melting.Valid && Species == EPlanetCondensate::Water && WaterDepth > 0.0)
        for (double T : Profile)
            if (T > Melting.Temperature && T < Boiling) Temperate += 1.0 / Profile.size();

    // 冷却时间随体积/面积变化。局地地质活动、侵蚀和生物量响应只作形态先验。
    double Age = AgeYears * 1e-9;
    double CoolingTime = 4.5 * Radius / 6371000.0;
    double Activity = Physical.Climate.InternalFlux / 0.08 + (Age > 0.0 ? std::exp(-Age / CoolingTime) : 0.0);
    double Hydrology = Temperate * std::min(1.0f, Physical.Weather.RelativeHumidity) * WaterDepth / (WaterDepth + 1.0);
    double Biomass = Physical.OrganismBiomassKg / (4.0 * Pi * Radius * Radius);
    Result.Evolution = glm::vec4(Age, Activity / (1.0 + Activity), Hydrology, Biomass / (1.0 + Biomass));
    // 有效承载应力/岩石静压给出起伏尺度；小天体以曲率尺度连续过渡。
    double StressHeight = Physical.ReliefStress / (3000.0 * Gravity);
    double Relief = Physical.SurfaceModel && !Giant ? StressHeight / (1.0 + 16.0 * StressHeight / Radius) : 0.0;
    double Amplification = 1.0;
    if (WaterDepth > 0.0 && Relief > 0.0)
    {
        if (!(Physical.Geology.MantleDensity > LiquidDensity && Physical.Geology.WaterLoadRelaxation >= 0.0f
            && Physical.Geology.WaterLoadRelaxation <= 1.0f))
            throw std::invalid_argument("Invalid planetary water load");
        Amplification = 1.0 / (1.0 - Physical.Geology.WaterLoadRelaxation * LiquidDensity / Physical.Geology.MantleDensity);
    }
    constexpr double BandSum = (1.0 - .48 * .48 * .48 * .48 * .48 * .48) / (1.0 - .48);
    double Rough = BandSum * Relief;
    if (Relief > 0.0)
    {
        Result.Geology = MakePlanetGeology(Physical.Geology, Seed, Radius, Relief, Gravity, Type);
        if (Result.Geology.x > 0) Rough *= .2375166;
        // 等效水深不大于最深柱。扣除全域起伏界后仍为深海时，不再求交或采样海床。
        double Span = Amplification * (2.0 * Rough + Relief * Result.Geology.x);
        if (WaterDepth > Span + 1400.0 || WaterDepth == Radius) Relief = 0.0;
    }
    if (Relief > 0.0)
    {
        auto Hypsometry = MakePlanetHypsometry(Seed, Radius, Relief, WaterDepth, Result.Geology,
            Amplification, Result.Evolution);
        Result.Terrain = glm::vec4(Relief, Hypsometry.Mean, Hypsometry.SeaLevel, Hypsometry.OceanFraction);
        // 保守界覆盖解析形态及所有滤波层，不使用采样极值裁剪。
        double Minimum = -Rough - Hypsometry.Mean;
        double Maximum = Rough + Relief * Result.Geology.x - Hypsometry.Mean;
        Minimum = std::min(Minimum, Amplification * Minimum + (1 - Amplification) * Hypsometry.SeaLevel);
        double SolidMinimum = WaterDepth > 0 ? std::max(Minimum, Hypsometry.SeaLevel) : Minimum;
        double Inner = Radius + SolidMinimum - 9.53674316e-7 * Radius;
        auto Derivatives = PlanetTerrainRay::PlanetTerrainDerivativeBounds(Result.Geology, Result.Evolution) * float(Relief);
        double Curvature = (1 / Inner + (Derivatives.y + 2.0 * Derivatives.x) / (Inner * Inner)) * 1.00001;
        Result.TerrainBounds = glm::vec4(Minimum, std::max(Maximum, Hypsometry.SeaLevel), Amplification, Curvature);
    }
    else
    {
        Result.Terrain = glm::vec4(0.0, 0.0, 0.0, WaterDepth > 0.0 ? 1.0 : 0.0);
        if (!Giant) Result.TerrainBounds = glm::vec4(0.0, 0.0, 1.0, 0.0);
    }
    Result.Shape.z = std::max(Result.Shape.z, Result.TerrainBounds.y);
    Result.OceanWaves = glm::vec4(Gravity, Result.Thermal.w > 0.0 ? Physical.WindSpeed19m : 0.0f,
        float(PlanetLiquidSurfaceTension(Species,std::max(double(Temperature),
            PlanetCondensateProperties(Species).TripleTemperature))),float(LiquidDensity));
    const auto& Rings = Physical.Rings;
    if (Rings.MassKg > 0.0)
    {
        if (!(Rings.OuterRadius > Rings.InnerRadius && Rings.InnerRadius > Radius
            && Rings.HalfThickness > 0.0f && Rings.ParticleRadius > 0.0f && Rings.ParticleDensity > 0.0f))
            throw std::invalid_argument("Invalid planetary ring geometry or particles");
        double Area = Pi * (Rings.OuterRadius - Rings.InnerRadius) * (Rings.OuterRadius + Rings.InnerRadius);
        double OpticalDepth = 1.5 * Rings.MassKg / (Rings.ParticleDensity * Rings.ParticleRadius * Area);
        Result.RingShape = glm::vec4(Rings.InnerRadius, Rings.OuterRadius, Rings.HalfThickness, OpticalDepth);
        Result.RingOptics = glm::vec4(Rings.SingleScatteringAlbedo, 0.0f);
    }
    // 大面积海洋采用漫反射水柱。非负粗糙度的反射接口留给有明确几何的小水体。
    Result.Ocean = glm::vec4(WaterDepth, 0.0, PlanetLiquidRefraction(Species).y, -1.0f);
    Result.Chemistry.z = !Melting.Valid ? 4.0f : Temperature < Melting.Temperature ? 0.0f
        : Temperature < Boiling ? 1.0f : 2.0f;
    Result.Chemistry.w = float(Physical.Climate.SurfaceCondensate);
    Result.Climate = MakePlanetSurfaceClimate(Physical.Climate, Physical.Weather, Result, Profile, Substellar);
    Result.Ocean.y = float(Result.Terrain.w * PlanetClimateLiquidFraction(Result.Climate, Result.Terrain.z,
        Result.Thermal.w, Result.Rayleigh.w, Species));
    Result.MeanSurface = glm::vec4(glm::vec3(Result.Ground), 0.0f);
    if (Result.Terrain.w > 0.0f)
    {
        float Ice = 0.0f;
        if (Melting.Valid)
            for (double T : Profile)
                if (T < Melting.Temperature) Ice += 1.0f / Profile.size();
        Ice = std::min(Ice * Result.Terrain.w, Result.Terrain.w - Result.Ocean.y);
        auto Bed = glm::vec3(Result.Ground);
        auto Liquid = PlanetLiquid::PlanetLiquidAlbedo(unsigned(Species), Result.Ocean.z,
            Result.Ocean.x / Result.Terrain.w, 0.0f, Bed, 0.0f, Result.Evolution.w);
        auto Mean = Bed + Result.Ocean.y * (Liquid - Bed) + Ice * (glm::vec3(Result.Climate.IceOptics) - Bed);
        Result.MeanSurface = glm::vec4(Mean, Ice);
    }
    if (Result.OceanWaves.y > 0.0f && WaterDepth > 0.0 && Result.Ocean.w > 0.0f)
    {
        double Wind = Result.OceanWaves.y;
        double K = 0.25 * 0.877 * 0.877 * Gravity / (Wind * Wind);
        double SlopeEnergy = 0.0;
        for (unsigned I = 0; I < Result.WaveModes.size(); ++I)
        {
            double Z = 1.0 - 2.0 * (I + 0.5) / Result.WaveModes.size();
            double Phi = 2.399963229728653 * I + double(Seed % 1024) * (2.0 * Pi / 1024.0);
            double R = std::sqrt((1.0 - Z) * (1.0 + Z));
            double Spectrum = PlanetWaves::PlanetGravityWaveSpectrum(float(K), float(Gravity), float(Wind));
            // 波矢在整个物体中连续；这是局部短波的统计表示，不模拟全球海流或海岸破碎。
            double Amplitude = std::sqrt(2.0 * Spectrum * K * std::log(2.2));
            Result.WaveModes[I] = glm::vec4(glm::dvec3(R * std::cos(Phi), R * std::sin(Phi), Z) * (K / (2.0 * Pi)), Amplitude);
            Result.WaveFrequencies[I / 4][I % 4] = PlanetWaves::PlanetWaveFrequency(float(K), float(Gravity),
                float(WaterDepth), Result.OceanWaves.z, Result.OceanWaves.w) / float(2.0 * Pi);
            SlopeEnergy += 0.5 * K * K * Amplitude * Amplitude;
            K *= 2.2;
        }
        // 保留微表面未解析尾部；现有GGX的alpha只作有效坡度尺度，并非有限二阶矩。
        double Scale = SlopeEnergy > 0.0 ? std::min(1.0, std::sqrt(0.6 * Result.Ocean.w * Result.Ocean.w / SlopeEnergy)) : 0.0;
        for (auto& Mode : Result.WaveModes) Mode.w *= float(Scale);
    }
    return Result;
}

}

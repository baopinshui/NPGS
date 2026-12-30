#pragma once
#include "PlanetClimate.h"
#include "PlanetCloudModel.h"
#include "Engine/Shaders/Common/Radiometry.h"
#include <glm/glm.hpp>

namespace Npgs::World
{
struct alignas(16) FPlanetClimateGpu
{
    glm::vec4 Control{}; // lapse K/m、相表起始高度、逆高度范围、霜雪柱kg/m2。
    glm::vec4 SnowOptics{}; // RGB半无限反照率、质量消光m2/kg。
    glm::vec4 IceOptics{}; // RGB粗粒冰反照率、形态g。
    glm::vec4 ThermalEmission{}; // RGB平均可见热谱、最大表面温度的辐亮度分量上界。
    glm::vec4 Substellar{}; // 同步气候的物体系平均星下点，w=1。非同步时为零。
    std::array<glm::vec4,16> Temperature{}; // 等面积纬带的气候平均温度。
    std::array<glm::vec4,32> Phase{}; // 每节点(熔点、沸点)，64个高度节点。
};
static_assert(sizeof(FPlanetClimateGpu) == 848);

inline double PlanetCondensateDensity(EPlanetCondensate Species)
{
    constexpr std::array Density{1000.0,681.8,808.0,422.6};
    return Density[unsigned(Species)]; // 低压可见层密度先验；不作为深部EOS。
}

inline glm::vec4 PlanetFrozenOptics(const FPlanetClimatePhysical& Physical,
    EPlanetCondensate Species, double GrainRadius)
{
    // Warren/Brandt2008的Ih吸收系数，680/550/440nm；非水默认透明介质先验，可显式覆盖。
    glm::dvec3 Absorption = Species == EPlanetCondensate::Water
        ? glm::dvec3(.38623109682368606,.05229894970230564,.001790136613881896) : glm::dvec3(0);
    if (Physical.FrozenAbsorption.x >= 0) Absorption = Physical.FrozenAbsorption;
    double Density = Physical.SolidDensity > 0 ? Physical.SolidDensity
        : (Species == EPlanetCondensate::Water ? 917.0 : PlanetCondensateDensity(Species));
    // 几何光学平均弦长4a/3与半球双流闭合；g和粒径是形态参数，非球形冰晶Mie。
    auto Omega = glm::exp(-Absorption*(4*GrainRadius/3));
    double G = Physical.SnowAsymmetry;
    auto A = 2.0-Omega*(1+G);
    auto B = Omega*(1-G);
    auto K = 2.0*glm::sqrt((1.0-Omega)*(1.0-Omega*G));
    return glm::vec4(B/(A+K),3.0/(2*Density*GrainRadius));
}

template<class TMaterial>
inline FPlanetClimateGpu MakePlanetSurfaceClimate(const FPlanetClimatePhysical& Physical,
    const FPlanetWeatherPhysical& Weather, const TMaterial& Material,
    const FPlanetClimateProfile& Profile, glm::dvec3 Substellar)
{
    FPlanetClimateGpu Result;
    if (!(Physical.SurfaceCondensate < 4 && Physical.DragTime > 0 && Physical.SnowGrainRadius > 0
        && Physical.IceGrainRadius > 0 && Physical.SnowAsymmetry >= 0 && Physical.SnowAsymmetry < 1
        && Physical.InternalFlux >= 0 && Physical.SurfaceEmissivity >= 0 && Physical.SurfaceEmissivity <= 1)) throw std::invalid_argument("Invalid surface climate model");
    if (!(glm::all(glm::lessThan(Physical.FrozenAbsorption,glm::vec3(0)))
        || glm::all(glm::greaterThanEqual(Physical.FrozenAbsorption,glm::vec3(0)))))
        throw std::invalid_argument("Frozen absorption must be a complete physical spectrum or automatic");
    auto Species = EPlanetCondensate(Physical.SurfaceCondensate);
    auto Properties = PlanetCondensateProperties(Species);
    double Pressure = Material.Thermal.w, Temperature = Material.Thermal.x;
    Result.Substellar = glm::vec4(Substellar, glm::dot(Substellar, Substellar) > 0.0 ? 1.0 : 0.0);
    for (unsigned I=0; I<Profile.size(); ++I) Result.Temperature[I/4][I%4]=float(Profile[I]);
    double Lapse = Physical.LapseRate;
    double Rd = Material.Chemistry.x > 0 ? 8.31446261815324/Material.Chemistry.x : 0;
    double Cp = (Material.Chemistry.x > .04 ? 4.5 : 3.5)*Rd;
    if (Lapse < 0)
    {
        Lapse = Pressure > 0 && Cp > 0 ? Material.OceanWaves.x/Cp : 0;
        auto Saturation = PlanetLiquidSaturation(Species,Temperature);
        if (Pressure > 0 && Saturation.Valid && Material.Ocean.x > 0)
        {
            double Moist = PlanetMoistGradient(Species,Temperature,Pressure,Rd,Cp)
                *Material.OceanWaves.x/(Rd*Temperature);
            Lapse += Weather.RelativeHumidity*(Moist-Lapse);
        }
    }
    double Frost = Physical.FrostMassColumn;
    if (Frost < 0)
    {
        double MoleFraction = Weather.CondensableMoleFraction[Physical.SurfaceCondensate];
        auto Saturation = PlanetLiquidSaturation(Species,Temperature);
        if (MoleFraction < 0)
            MoleFraction = Material.Ocean.x > 0 && Saturation.Valid && Pressure > 0
                ? std::min(1.0,Weather.RelativeHumidity*Saturation.Pressure/Pressure) : 0;
        double MassFraction = Rd > 0 ? MoleFraction*Properties.MolarMass
            / ((1-MoleFraction)*Material.Chemistry.x+MoleFraction*Properties.MolarMass) : 0;
        Frost = Weather.RetainedCondensate*MassFraction*Pressure/Material.OceanWaves.x;
    }
    // 海底不参与大气相表或温度发射包络。湿地形的第一个节点严格落在海面。
    double Minimum = Material.Ocean.x > 0 ? Material.Terrain.z : Material.TerrainBounds.x;
    double Maximum = Material.TerrainBounds.y;
    Result.Control = glm::vec4(Lapse,Minimum,Maximum>Minimum ? 1/(Maximum-Minimum) : 0,Frost);
    for (unsigned I=0; I<64; ++I)
    {
        double Height=Minimum+(Maximum-Minimum)*I/63;
        double LogP=Pressure>0 ? std::log(Pressure)-Height/Material.Rayleigh.w : -std::numeric_limits<double>::infinity();
        double P=std::exp(LogP);
        auto Melting=PlanetCondensateMelting(Species,P);
        Result.Phase[I/2][2*(I%2)]=Melting.Valid ? float(Melting.Temperature) : -1.0f;
        Result.Phase[I/2][2*(I%2)+1]=float(PlanetBoilingTemperature(Species,P));
    }
    Result.SnowOptics=PlanetFrozenOptics(Physical,Species,Physical.SnowGrainRadius);
    Result.IceOptics=PlanetFrozenOptics(Physical,Species,Physical.IceGrainRadius);
    Result.IceOptics.w=Physical.SnowAsymmetry;
    glm::dvec3 MeanEmission(0);
    double MaximumTemperature=0;
    for (double T : Profile)
    {
        MeanEmission += glm::dvec3(Radiometry::ThermalRadiance(float(T)))/double(Profile.size());
        double Reference = Material.Ocean.x > 0 ? Material.Terrain.z : 0;
        double H = std::min(0.0,Minimum-Reference);
        double Peak = T > 0 ? T*std::exp(-Lapse*H/T) : 0;
        MaximumTemperature=std::max(MaximumTemperature,Peak);
    }
    auto Envelope=Radiometry::ThermalRadiance(float(MaximumTemperature))*Physical.SurfaceEmissivity;
    Result.ThermalEmission=glm::vec4(MeanEmission*double(Physical.SurfaceEmissivity),
        std::max({Envelope.x,Envelope.y,Envelope.z}));
    return Result;
}

// 与 GPU 的 64 个等面积温区一致。两端各有半格常值区，节点间按线性温度积分。
// 同一段的冰和液体互斥，恰在相界上的整段按各半分配。
struct FPlanetSeaFractions
{
    double Ice = 0.0;
    double Liquid = 0.0;
};

inline FPlanetSeaFractions PlanetClimateSeaFractions(const FPlanetClimateProfile& Profile,
    float Melting, float Boiling)
{
    if (!(Melting > 0.0f)) return {};
    auto Below = [](double T, double Low, double High) {
        if (High == Low) return T == Low ? 0.5 : double(T > Low);
        if (T <= Low) return 0.0;
        if (T >= High) return 1.0;
        return (T - Low) / (High - Low);
    };
    FPlanetSeaFractions Result;
    auto Accumulate = [&](double A, double B, double Area) {
        double Low = std::min(A, B), High = std::max(A, B);
        double Frozen = Below(Melting, Low, High);
        Result.Ice += Area * Frozen;
        if (Boiling > Melting) Result.Liquid += Area * (Below(Boiling, Low, High) - Frozen);
    };
    double Area = 1.0 / Profile.size();
    Accumulate(float(Profile.front()), float(Profile.front()), 0.5 * Area);
    for (std::size_t I = 1; I < Profile.size(); ++I)
        Accumulate(float(Profile[I - 1]), float(Profile[I]), Area);
    Accumulate(float(Profile.back()), float(Profile.back()), 0.5 * Area);
    return Result;
}
}

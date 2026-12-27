#pragma once
#include <array>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <stdexcept>
#include <glm/glm.hpp>
#include "PlanetAirglow.h"

namespace Npgs::World
{
struct FPlanetAuroraPhysical
{
    glm::vec3 DipoleAxis{0.0f}; // 物体参考轴；零表示与自转轴同向。
    float WindCoupling = 0.01f; // 入射动能到沉降粒子的效率先验，Luger et al. 2017。
    float ElectronEnergyKeV = 1.8f;
    float OvalWidth = 0.0872664626f;
    float OxygenResponse = 0.0f; // 生成器没有氧丰度；须由成分模型/输入提供。
    float NitrogenResponse = -1.0f; // 负值从已有N2气体家族推定。
    float ExternalPressure = 0.0f; // 额外外部等离子体，Pa。
    float ExternalEnergyFlux = 0.0f; // W/m2，不是恒星光子辐照度。
    float DriftPeriod = 240.0f; // 稳定粒子幕形态的漂移先验，s。
    std::uint32_t Enabled = 1;
    std::uint32_t Provenance = 0;
};

struct alignas(16) FPlanetAuroraGpu
{
    glm::vec4 Axis{};
    glm::vec4 Profile{}; // H、log(y0)、归一化系数、支撑高度。
    glm::vec4 DepositionA{}, DepositionB{};
    glm::vec4 Green{}, Red{}, Blue{}; // 谱线RGB响应/4pi、碰撞猝灭参考柱kg/m2。
    glm::vec4 Control{}; // B/T、耦合效率、椭圆宽rad、漂移周期s。
};
static_assert(sizeof(FPlanetAuroraGpu) == 128);

struct alignas(16) FPlanetEmissionGpu
{
    FPlanetAuroraGpu Aurora;
    std::array<FPlanetAirglowLineGpu, 3> Airglow;
};
static_assert(sizeof(FPlanetEmissionGpu) == 224);

inline FPlanetAuroraGpu MakePlanetAurora(const FPlanetAuroraPhysical& Input, double Field,
    glm::vec3 SpinAxis, double ScaleHeight, double Column, double MolarMass)
{
    FPlanetAuroraGpu Result;
    if (!Input.Enabled || !(Field > 0 && ScaleHeight > 0 && Column > 0)) return Result;
    double Nitrogen = Input.NitrogenResponse >= 0 ? Input.NitrogenResponse
        : (std::abs(MolarMass - 0.0280134) < 1e-6 ? 1.0 : 0.0);
    if (!(Input.OxygenResponse > 0 || Nitrogen > 0)) return Result;
    // Fang 2010表1，仅适用于N/O族。H2/He不外推地球碰撞拟合，也不伪造可见绿光。
    if (!(Input.ElectronEnergyKeV >= 0.1f && Input.ElectronEnergyKeV <= 1000.0f))
        throw std::invalid_argument("Auroral N/O electron fit requires 0.1--1000 keV");
    if (!(Input.OvalWidth > 0 && Input.OvalWidth < 1.57079632679f
        && Input.WindCoupling >= 0 && Input.WindCoupling <= 1))
        throw std::invalid_argument("Invalid auroral oval width or energy coupling");
    constexpr double P[8][4] = {
        {1.24616,1.45903,-.242269,.0595459}, {2.23976,-4.22918e-7,.0136458,.00253332},
        {1.41754,.144597,.0170433,.000639717}, {.248775,-.150890,6.30894e-9,.00123707},
        {-.465119,-.105081,-.0895701,.0122450}, {.386019,.00175430,-.000742960,.000460881},
        {-.645454,.000849555,-.0428581,-.00299302}, {.948930,.197385,-.00250660,-.00206938}};
    double LogEnergy = std::log(Input.ElectronEnergyKeV);
    std::array<double,8> C;
    for (unsigned I = 0; I < C.size(); ++I)
        C[I] = std::exp(P[I][0] + LogEnergy * (P[I][1] + LogEnergy * (P[I][2] + LogEnergy * P[I][3])));
    double Integral = 0;
    for (unsigned I : {0u,4u})
        Integral += C[I] / (0.7 * C[I+3]) * std::exp(std::lgamma(C[I+1] / C[I+3])
            - C[I+1] / C[I+3] * std::log(C[I+2]));
    double LogY = std::log(2.0 / Input.ElectronEnergyKeV) + 0.7 * std::log(Column / 6e-5);
    // 解析指数尾的单边光度界；留到1e-8总功率，避免按显示亮度截掉夜侧发光。
    double LogTailY = 0;
    for (unsigned I : {0u,4u})
        LogTailY = std::min(LogTailY,
            std::log(5e-9 * 0.7 * C[I+1] * Integral / C[I]) / C[I+1]);
    double Top = std::max(0.0, ScaleHeight * (LogY - LogTailY) / 0.7);
    auto Axis = glm::dot(Input.DipoleAxis, Input.DipoleAxis) > 0 ? Input.DipoleAxis : SpinAxis;
    Result.Axis = glm::vec4(glm::normalize(Axis), Column);
    Result.Profile = glm::vec4(ScaleHeight, LogY, 1.0 / Integral, Top);
    Result.DepositionA = glm::vec4(C[0], C[1], C[2], C[3]);
    Result.DepositionB = glm::vec4(C[4], C[5], C[6], C[7]);
    // CIE1931标准表谱线响应；保留窄谱线在sRGB基底中的负分量，最后统一映射色域。
    // 绿线效率由1.48 kR/(erg cm^-2 s^-1)换成能量比；红/蓝为可覆盖的低阶谱先验。
    constexpr double Pi = 3.14159265358979323846;
    double GreenEfficiency = 1.48e13 * 6.62607015e-34 * 299792458.0 / (557.7e-9 * .001);
    Result.Green = glm::vec4(glm::dvec3(.26520399,1.33444811,-.16782639)
        * (GreenEfficiency * Input.OxygenResponse / (4*Pi)), 1e-3);
    Result.Red = glm::vec4(glm::dvec3(1.67437851,-.12533229,-.01822547)
        * (0.0008 * Input.OxygenResponse / (4*Pi)), 1e-5);
    Result.Blue = glm::vec4(glm::dvec3(.19447845,-.17840206,1.32741886)
        * (0.00047 * Nitrogen / (4*Pi)), 0.0);
    Result.Control = glm::vec4(Field, Input.WindCoupling, Input.OvalWidth, Input.DriftPeriod);
    return Result;
}

inline glm::vec4 PlanetAuroraFrame(const FPlanetAuroraGpu& Model, double Pressure, double EnergyFlux, double Phase)
{
    if (!(Model.Axis.w > 0 && Pressure > 0 && EnergyFlux > 0)) return glm::vec4(0);
    constexpr double Mu0 = 1.2566370614359173e-6;
    // 轴对称磁压平衡与偶极场线r=L sin^2(theta)；受压至实体内时无此磁层椭圆解。
    double StandOff = std::pow(2.0 * Model.Control.x * Model.Control.x / (Mu0 * Pressure), 1.0/6.0);
    if (!(StandOff > 1)) return glm::vec4(0);
    double Pole = std::asin(1.0 / std::sqrt(StandOff));
    double Edge = std::min(1.5707963267948966, Pole + double(Model.Control.z));
    double LowCos = std::cos(Edge), HighCos = std::cos(Pole);
    // 两半球4pi R^2 delta(cos)，截获截面pi Rmp^2；R^2解析消去。
    double Flux = Model.Control.y * EnergyFlux * StandOff * StandOff / (4.0 * (HighCos - LowCos));
    return glm::vec4(Flux, LowCos, HighCos, Phase);
}
}

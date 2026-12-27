#pragma once
#include "StellarCatalog.h"
#include "BlackbodyRadiance.h"
#include <array>

namespace Npgs::World
{
// NASA planetary facts / JPL satellite parameters. Fixed illustrative phases, not an ephemeris.
// Parent index, mass kg, equatorial radius km, separation km, spin h, temperature K,
// Bond albedo, flattening, atmospheric mass kg, water mass kg, generator family.
struct FSolarTestBody
{
    const char* Name;
    int Parent;
    double Mass, RadiusKm, DistanceKm, SpinHours, Temperature, Albedo, Flattening, Atmosphere, Water;
    int Type;
    double ObliquityDegrees = 0.0;
    double RingMass = 0.0, RingInnerKm = 0.0, RingOuterKm = 0.0;
    double OxygenAirglowResponse = 0.0;
    double SodiumAirglowResponse = 0.0;
};
inline constexpr FSolarTestBody SolarTestBodies[]{
    {"太阳",-1,1.98847e30,695700,0,609.12,5772,0,0.000009,0,0,-1},
    {"水星",0,3.3011e23,2439.7,57909050,1407.6,440,.088,0,0,0,0},
    {"金星",0,4.8675e24,6051.8,108208000,-5832.5,737,.77,0,4.8e20,0,0},
    {"地球",0,5.9722e24,6378.137,149598023,23.9345,288,.294,.00335281,5.148e18,1.4e21,1,
        0,0,0,0,1.0,1.0},
    {"火星",0,6.4171e23,3396.2,227939200,24.6229,210,.25,.00589,2.5e16,0,0},
    {"木星",0,1.89813e27,71492,778570000,9.925,165,.503,.06487,2.6e20,0,7},
    {"土星",0,5.6834e26,60268,1433530000,10.656,134,.342,.09796,4.4e20,0,7,
        26.73,1.54e19,74491,136770},
    {"天王星",0,8.681e25,25559,2872460000,-17.24,76,.3,.02293,9.4e19,0,6},
    {"海王星",0,1.02413e26,24764,4495060000,16.11,72,.29,.01708,6.9e19,0,6},
    {"冥王星",0,1.303e22,1188.3,5906380000,-153.2928,44,.72,0,1.3e14,0,2},
    {"月球",3,7.342e22,1737.4,384400,655.728,220,.11,0,0,0,0},
    {"火卫一",4,1.0659e16,11.267,9376,7.6536,233,.02,0,0,0,0},
    {"火卫二",4,1.4762e15,6.2,23463,30.2986,233,.03,0,0,0,0},
    {"木卫一 Io",5,8.932e22,1821.6,421800,42.4593,110,.52,0,0,0,0},
    {"木卫二 Europa",5,4.7998e22,1560.8,671100,85.228,102,.67,0,0,0,2},
    {"木卫三 Ganymede",5,1.4819e23,2634.1,1070400,171.709,110,.43,0,0,0,2},
    {"木卫四 Callisto",5,1.0759e23,2410.3,1882700,400.536,134,.22,0,0,0,2},
    {"土卫六 Titan",6,1.3452e23,2574.73,1221870,382.6896,94,.265,0,9e18,0,2},
    {"土卫五 Rhea",6,2.3065e21,763.8,527108,108.424,76,.67,0,0,0,2},
    {"土卫八 Iapetus",6,1.8056e21,734.5,3560820,1903.992,100,.22,0,0,0,2},
    {"土卫四 Dione",6,1.0955e21,561.4,377396,65.685,87,.67,0,0,0,2},
    {"天卫三 Titania",7,3.527e21,788.9,435910,208.941,70,.27,0,0,0,2},
    {"天卫四 Oberon",7,3.014e21,761.4,583520,323.118,70,.23,0,0,0,2},
    {"天卫二 Umbriel",7,1.172e21,584.7,266000,99.46,75,.1,0,0,0,2},
    {"天卫一 Ariel",7,1.251e21,578.9,190900,60.489,70,.23,0,0,0,2},
    {"海卫一 Triton",8,2.139e22,1353.4,354759,-141.044,38,.76,0,2e13,0,2},
    {"海卫八 Proteus",8,4.4e19,210,117647,26.935,51,.096,0,0,0,2},
    {"海卫二 Nereid",8,2.7e19,170,5513818,11.52,50,.16,0,0,0,2},
    {"海卫七 Larissa",8,4.2e18,97,73548,13.32,51,.09,0,0,0,2},
    {"冥卫一 Charon",9,1.586e21,606,19596,153.2928,53,.25,0,0,0,2},
    {"冥卫三 Hydra",9,4.8e16,20.9,64738,10.31,45,.56,0,0,0,2},
    {"冥卫二 Nix",9,4.5e16,19.3,48694,43.9,45,.56,0,0,0,2},
    {"冥卫四 Kerberos",9,1.6e16,6,57783,127.2,45,.5,0,0,0,2}
};
inline double ExponentialFlashPower(double Seconds)
{
    return Seconds<0.0 ? 0.0 : 1e28*(std::log(2.0)/10.0)*std::exp2(-Seconds/10.0);
}
inline glm::vec3 ExponentialFlashRadiance(double RadiusMeters,double Seconds,double Flattening=0.0)
{
    constexpr double Temperature=6000.0, Sigma=5.670374419e-8;
    double Power=ExponentialFlashPower(Seconds);
    double Q=1.0-Flattening, E=std::sqrt((1.0-Q)*(1.0+Q));
    double Shape=E>0.0 ? 0.5*(1.0+Q*Q*std::atanh(E)/E) : 1.0;
    double Scale=Power/(4.0*3.14159265358979323846*RadiusMeters*RadiusMeters*Shape*Sigma*std::pow(Temperature,4));
    return glm::vec3(Scale*Radiometry::BlackbodyRadiance(Temperature));
}
}

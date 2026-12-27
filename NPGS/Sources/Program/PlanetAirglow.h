#pragma once
#include <array>
#include <algorithm>
#include <cmath>
#include <glm/glm.hpp>

namespace Npgs::World
{
struct FPlanetAirglowPhysical
{
    // Effective emitting-parent availability, not bulk atmospheric metallicity.
    float OxygenResponse = 0.0f;
    float SodiumResponse = 0.0f;
    float Activity = 1.0f; // Excited/chemical reservoir relative to the supplied column rates.
    std::array<float, 3> ZenithRayleigh{150.0f, 30.0f, 20.0f}; // O 557.7, O 630, Na 589.3 nm.
    std::array<float, 3> PeakPressurePa{1.0f, 1e-7f, 2.0f};
    std::array<float, 3> LogPressureHalfWidth{1.2f, 3.0f, 1.0f};
    std::array<float, 3> PeakAltitudeMeters{-1.0f, -1.0f, -1.0f}; // Negative: pressure/scale-height prior.
};

struct alignas(16) FPlanetAirglowLineGpu
{
    glm::vec4 Spectrum{}; // Vertical radiance in SI linear-sRGB; w unused.
    glm::vec4 Profile{}; // Centre m, half-width m, lower and upper support m.
};
static_assert(sizeof(FPlanetAirglowLineGpu) == 32);

inline std::array<FPlanetAirglowLineGpu, 3> MakePlanetAirglow(
    const FPlanetAirglowPhysical& Input, double Pressure, double ScaleHeight)
{
    std::array<FPlanetAirglowLineGpu, 3> Result{};
    if (!(Pressure > 0.0 && ScaleHeight > 0.0 && Input.Activity > 0.0f)) return Result;
    constexpr double Wavelength[]{557.7e-9, 630e-9, 589.3e-9};
    // CIE 1931 1nm table, linearly interpolated and transformed to linear sRGB.
    constexpr glm::dvec3 Spectra[]{
        {.26520399, 1.33444811, -.16782639},
        {1.67437851, -.12533229, -.01822547},
        {2.12971032, .44723035, -.09812492}};
    constexpr double PhotonRadiance = 1e10 * 6.62607015e-34 * 299792458.0 / (4.0 * 3.141592653589793);
    for (unsigned I = 0; I < Result.size(); ++I)
    {
        double Species = I == 2 ? Input.SodiumResponse : Input.OxygenResponse;
        if (!(Species > 0.0 && Input.ZenithRayleigh[I] > 0.0f && Input.LogPressureHalfWidth[I] > 0.0f)) continue;
        double Centre = Input.PeakAltitudeMeters[I];
        if (Centre < 0.0)
        {
            if (!(Input.PeakPressurePa[I] > 0.0f && Pressure > Input.PeakPressurePa[I])) continue;
            Centre = ScaleHeight * std::log(Pressure / Input.PeakPressurePa[I]);
        }
        double Width = ScaleHeight * Input.LogPressureHalfWidth[I];
        if (!(Centre > Width)) continue;
        Result[I].Spectrum = glm::vec4(Spectra[I]
            * (PhotonRadiance * Species * Input.Activity * Input.ZenithRayleigh[I] / Wavelength[I]), 0.0);
        Result[I].Profile = glm::vec4(Centre, Width, Centre - Width, Centre + Width);
    }
    return Result;
}

inline glm::dvec3 PlanetAirglowFarMean(const std::array<FPlanetAirglowLineGpu, 3>& Lines, double Radius)
{
    glm::dvec3 Result(0.0);
    for (const auto& Line : Lines)
    {
        if (!(Line.Profile.y > 0.0f)) continue;
        double Ratio = 1.0 + Line.Profile.x / Radius;
        Result += 2.0 * Ratio * Ratio * (1.0 + std::sqrt(std::max(0.0, 1.0 - 1.0 / (Ratio * Ratio))))
            * glm::dvec3(Line.Spectrum);
    }
    return Result;
}
}

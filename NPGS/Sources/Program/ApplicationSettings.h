#pragma once

#include "DataStructures.h"
#include "DenseSurfaceParameters.h"

namespace Npgs
{
inline World::FDenseSurfaceRadiometry DenseSurfaceSettings(const FBlackHoleArgs& Args)
{
    return {Args.DensestarBlackbodyIntensityExponent, Args.DensestarRedShiftColorExponent,
        Args.DensestarRedShiftIntensityExponent, Args.DensestarBrightmut, Args.Whitehole != 0};
}

inline void InitializeDenseSurfaceParameters(FBlackHoleArgs& Args)
{
    const World::FDenseSurfaceRadiometry Defaults;
    Args.DensestarBlackbodyIntensityExponent = Defaults.BlackbodyExponent;
    Args.DensestarRedShiftColorExponent = Defaults.ShiftColorExponent;
    Args.DensestarRedShiftIntensityExponent = Defaults.ShiftIntensityExponent;
    Args.DensestarBrightmut = Defaults.Brightness;
}

struct FApplicationSettings
{
    FGameArgs GameArgs{};
    FBlackHoleArgs BlackHoleArgs = [] {
        FBlackHoleArgs Args{};
        InitializeDenseSurfaceParameters(Args);
        Args.BackShiftMax = 1.5f;
        return Args;
    }();
    float Fov = 80.0f;
    float CameraSmoothing = 30.0f;
    bool AutoOrbitOnGeodesicFailure = true;
    bool LensedStarArcs = true;
    bool PlanetVolumetricClouds = true;
    float LensedStarArcThresholdMicroradians = 50.0f;
    bool RefineDiskOnPrepass = false; // Retained for snapshot compatibility; material variation no longer rejects coarse reuse.
    float CameraCharge = 0.0f;
    double ElectricCharge = 0.0;
    double MagneticCharge = 0.0;
    int ImaginaryCharges = 0; // 0: Q、P、q 均为实数；1: 均乘 i。

    double MassSign() const { return BlackHoleArgs.BlackHoleMassSol<0.0f?-1.0:1.0; }
    double PhysicalSheet() const { return MassSign()*BlackHoleArgs.UniverseSign; }

    double ChargeSquared() const
    {
        return (ImaginaryCharges == 1 ? -1.0 : 1.0) *
               (ElectricCharge * ElectricCharge + MagneticCharge * MagneticCharge);
    }
};
} // namespace Npgs

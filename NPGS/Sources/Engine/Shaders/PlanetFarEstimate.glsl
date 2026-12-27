#include "Materials/PlanetBrdf.h"
#include "Common/Radiometry.h"
float PlanetFarExpm1(float x)
{
    if (abs(x) < 0.01) return x * (1.0 + x * (0.5 + x * (1.0/6.0 + x/24.0)));
    return exp(x) - 1.0;
}
vec3 PlanetFarLight(PlanetData Planet, vec3 Outgoing,
    vec3 Incoming, vec3 AngularEnergy)
{
    const float Pi = 3.14159265358979323846;
    float Cosine = clamp(dot(Outgoing, Incoming), -1.0, 1.0);
    float Sine = sqrt(max(0.0, (1.0 - Cosine) * (1.0 + Cosine)));
    float Beta = atan(Sine, -Cosine);
    float Lambert;
    if (Beta < 0.25)
    {
        float Square = Beta * Beta;
        Lambert = Beta * Square / Pi * (1.0 / 3.0 + Square * (-1.0 / 30.0
            + Square * (1.0 / 840.0 - Square / 45360.0)));
    }
    else Lambert = (Sine + Beta * Cosine) / Pi;
    if (!(Planet.Shape.z > 0.0f) && !(Planet.Ocean.x > 0.0f) && Planet.Shape.w > 0.0f)
    {
        float Ratio = float(Planet.Shape.y) + Planet.Geometry.y;
        float AxisSquare = dot(vec3(Planet.SpinAxis), vec3(Planet.SpinAxis));
        float AxisCosine = AxisSquare > 0.0 ? dot(Outgoing, vec3(Planet.SpinAxis)) / sqrt(AxisSquare) : 0.0;
        float Projected = sqrt(Ratio * Ratio + (1.0 - Ratio * Ratio) * AxisCosine * AxisCosine);
        return AngularEnergy * vec3(Planet.Ground) * (Projected * (2.0 / 3.0) * Lambert);
    }
    float HalfSquare = 0.5 * (1.0 + Cosine);
    float SingleScatter;
    if (Cosine >= 1.0) SingleScatter = 1.0;
    else if (HalfSquare < 0.1)
        SingleScatter = HalfSquare * (2.0 / 3.0 + HalfSquare * (2.0 / 15.0
            + HalfSquare * (2.0 / 35.0 + HalfSquare * (2.0 / 63.0 + HalfSquare * 2.0 / 99.0))));
    else
    {
        float T = sqrt(HalfSquare), S = sqrt(0.5 * (1.0 - Cosine));
        SingleScatter = 1.0 - S * S / T * log((1.0 + T) / S);
    }
    bool Ground = Planet.Shape.w > 0.0f;
    float Water = PlanetHasWaterReflection(Planet) ? Planet.Ocean.y : 0.0;
    vec3 Axis = vec3(Planet.SpinAxis);
    Axis = dot(Axis, Axis) > 0.0 ? normalize(Axis) : vec3(0.0, 0.0, 1.0);
    float Ratio = float(Planet.Shape.y) + Planet.Geometry.y;
    float AxisCosine = dot(Outgoing, Axis);
    float Projected = sqrt(Ratio * Ratio + (1.0 - Ratio * Ratio) * AxisCosine * AxisCosine);
    vec3 RayleighDepth = vec3(Planet.Rayleigh) * float(Planet.Rayleigh.w);
    vec3 Extinction = RayleighDepth + vec3(Planet.MieExtinction) * float(Planet.MieScattering.w)
        + vec3(Planet.Absorption) * float(Planet.Absorption.w);
    vec3 Result = vec3(0.0);
    float CosineHalf = sqrt(HalfSquare);
    if (Ground && Lambert > 0.0 && Water < 1.0)
        Result += AngularEnergy * vec3(Planet.MeanSurface) * (Projected * (1.0 - Water) * (2.0 / 3.0) * Lambert)
            * exp(-Extinction * (3.0 / CosineHalf));
    float Depolarization = Planet.Chemistry.y;
    float Phase = 3.0 / (16.0 * Pi) / (1.0 + 2.0 * Depolarization)
        * ((1.0 + 3.0 * Depolarization) + (1.0 - Depolarization) * Cosine * Cosine);
    float ThickArea = 0.5 * Pi * SingleScatter;
    if (ThickArea > 0.0)
        for (int Channel = 0; Channel < 3; ++Channel)
            if (Extinction[Channel] > 0.0)
            {
                // Finite-column interpolation has the correct thin and thick
                // limits. It is an estimate, including for an oblate atmosphere.
                float DepthFactor = Ground ? -PlanetFarExpm1(-2.0 * Beta * Extinction[Channel] / ThickArea) : 1.0;
                Result[Channel] += AngularEnergy[Channel] * Projected * Phase * ThickArea
                    * DepthFactor * RayleighDepth[Channel] / Extinction[Channel];
            }
    if (Ground && Water > 0.0 && CosineHalf > 0.0)
    {
        vec3 Normal = normalize(Outgoing + Incoming);
        float C = dot(Axis, Normal);
        float Support = 1.0 + (Ratio * Ratio - 1.0) * C * C;
        float Measure = 0.25 * Ratio * Ratio / (Support * Support);
        float Fresnel = PlanetDielectricFresnel(float(CosineHalf), Planet.Ocean.z);
        if (Planet.Ocean.w > 0.0)
            Result += AngularEnergy * Water * PlanetOceanFarReflection(Outgoing, Incoming, Axis,
                Ratio, Planet.Ocean.w, Planet.Ocean.z, Extinction);
        else
            Result += AngularEnergy * exp(-Extinction * (2.0 / CosineHalf)) * (Water * Fresnel * Measure);
    }
    return Result;
}


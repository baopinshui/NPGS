#ifndef NPGS_WORLD_BINARY_DATA
#define NPGS_WORLD_BINARY_DATA

struct WorldBinaryData
{
    vec4 ConicParameters;
    vec4 ConicRange;
    vec4 PrimarySpin;
    vec4 SecondarySpin;
    float PrimaryMass;
    float SecondaryMass;
    float InitialSeparation;
    float PrimaryCharge;
    float SecondaryCharge;
    float RemnantMass;
    vec2 WorldlineTimeOffset;
    vec2 WorldlineTimeScale;
    float MotionTimeOffset;
    float ClockPrepared;
    vec2 OrbitalCoefficients;
    float MotionBegin;
    float MotionEnd;
    float MergerTime;
    float MinimumLag;
    float OrbitFilter;
    uint CatalogJoint;
    vec4 MergerCenter;
    vec4 KickVelocity;
    vec4 FinalSpin;
    float TotalMass;
    float SymmetricMassRatio;
    float MassDifference;
    float EffectiveSpin;
    float EffectiveGravity;
    float IscoRadius;
    float PrecessionRate;
    float InitialTimeRoot;
};

#endif

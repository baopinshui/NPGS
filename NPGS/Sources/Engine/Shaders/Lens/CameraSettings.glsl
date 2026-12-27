layout(push_constant) uniform Parameters
{
    float ExposureEV;
    float SensorBloom;
    float ArtisticBloom;
    float LocalContrast;
    int SensorEnabled;
    int HdrMode;
    float Glow;
    int MeteringMode;
    float ExposureCompensation;
    float AdaptBright;
    float AdaptDark;
    float MeterCenterX;
    float MeterCenterY;
    float MeterRadius;
    float DeltaSeconds;
    int SensorMode;
    float MaxShadowBoost;
    float LocalRange;
    float LocalAdaptSeconds;
    float PupilTransmission;
    float ScatterDisplayLimit;
    float DirectTransmission;
    int HdrBeforeLens;
#ifdef NPGS_METER_PASS
    int MeterPass;
#elif defined(NPGS_DISPLAY_PASS)
    int Spacelike;
#endif
};

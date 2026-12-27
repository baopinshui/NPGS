#ifndef NPGS_STAR_SURFACE_DATA
#define NPGS_STAR_SURFACE_DATA
struct StarSurfaceData
{
    vec4 Thermal;
    vec4 Grain;
    vec4 Spots;
    vec4 Activity;
    vec4 Limb1;
    vec4 Limb2;
    vec4 Orientation;
    vec4 Normalization;
    vec4 QuietMean;
    double Epoch;
    double Rotation;
    double Granulation;
    double Groups;
    double Omega;
    double Shear;
    double GranRate;
    double GroupRate;
    float SpotLongitude[20];
};
layout(std430, set = 0, binding = 16) readonly buffer StarSurfaceBuffer
{
    vec4 StarBlackbodyLog[4096];
    StarSurfaceData StarSurfaces[];
};
vec3 starBlackbodyRGB(float temperature)
{
    float x = clamp(log(temperature / 100.0) / log(1e6), 0.0, 1.0) * 4095.0;
    uint i = min(uint(x), 4094u);
    return exp(mix(StarBlackbodyLog[i].rgb, StarBlackbodyLog[i + 1u].rgb, x - float(i)));
}
#endif

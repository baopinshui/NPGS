#ifndef NPGS_WORLD_CRITICAL_FRAME
#define NPGS_WORLD_CRITICAL_FRAME
// std430 layout shared by the camera-domain draw and coarse-cell validation.
#define NPGS_WORLD_CRITICAL_FRAME_BYTES 192u
#ifndef __cplusplus
struct WorldCriticalFrame
{
    mat4 ToLocal;
    vec4 FirstNull;
    vec4 SecondNull;
    vec3 LowerCoefficients;
    float Spin;
    mat3 ToAxes;
    vec3 Velocity;
    float Radius;
    vec3 Position;
    float ChargeSquared;
};
#endif
#endif

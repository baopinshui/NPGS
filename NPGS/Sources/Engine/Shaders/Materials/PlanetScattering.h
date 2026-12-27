#ifndef NPGS_PLANET_SCATTERING
#define NPGS_PLANET_SCATTERING

#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::PlanetScattering
{
using glm::vec3;
using glm::dot;
#define PLANET_SCATTER_INLINE inline
#define PLANET_SCATTER_INOUT(Type) Type&
#else
#define PLANET_SCATTER_INLINE
#define PLANET_SCATTER_INOUT(Type) inout Type
#endif

// 入射光已经完成当地消光与遮挡；对 Rayleigh 相函数只需对称二阶矩，J0=trace(J2)。
struct PlanetIncidentMoments
{
    vec3 XX;
    vec3 YY;
    vec3 ZZ;
    vec3 XY;
    vec3 XZ;
    vec3 YZ;
};

PLANET_SCATTER_INLINE PlanetIncidentMoments PlanetZeroIncident()
{
    PlanetIncidentMoments value;
    value.XX = value.YY = value.ZZ = vec3(0.0f);
    value.XY = value.XZ = value.YZ = vec3(0.0f);
    return value;
}

PLANET_SCATTER_INLINE void PlanetAddIncident(vec3 direction, vec3 angularEnergy,
    PLANET_SCATTER_INOUT(PlanetIncidentMoments) moments)
{
    moments.XX += angularEnergy * (direction.x * direction.x);
    moments.YY += angularEnergy * (direction.y * direction.y);
    moments.ZZ += angularEnergy * (direction.z * direction.z);
    moments.XY += angularEnergy * (direction.x * direction.y);
    moments.XZ += angularEnergy * (direction.x * direction.z);
    moments.YZ += angularEnergy * (direction.y * direction.z);
}

// 均匀有限圆盘、盘内透射和可见度恒定时的精确角积分；穿越地平线/日食时先划分可见域。
PLANET_SCATTER_INLINE void PlanetAddUniformDisk(vec3 direction, float cosineRadius, vec3 angularEnergy,
    PLANET_SCATTER_INOUT(PlanetIncidentMoments) moments)
{
    float parallel = (1.0f + cosineRadius + cosineRadius * cosineRadius) / 3.0f;
    float perpendicular = (1.0f - parallel) * 0.5f;
    vec3 axial = angularEnergy * (parallel - perpendicular);
    vec3 isotropic = angularEnergy * perpendicular;
    PlanetAddIncident(direction, axial, moments);
    moments.XX += isotropic;
    moments.YY += isotropic;
    moments.ZZ += isotropic;
}

// 有限圆盘的二阶张量先与视线收缩，再乘RGB能量。
PLANET_SCATTER_INLINE float PlanetRayleighDisk(vec3 direction, float cosineRadius,
    vec3 view, float depolarization)
{
    float parallel = (1.0f + cosineRadius + cosineRadius * cosineRadius) / 3.0f;
    float perpendicular = (1.0f - parallel) * 0.5f;
    float axial = parallel - perpendicular;
    float trace = axial * dot(direction, direction) + 3.0f * perpendicular;
    float cosine = dot(direction, view);
    float projected = axial * cosine * cosine + perpendicular * dot(view, view);
    return 0.05968310365946075f / (1.0f + 2.0f * depolarization)
        * ((1.0f + 3.0f * depolarization) * trace + (1.0f - depolarization) * projected);
}

PLANET_SCATTER_INLINE vec3 PlanetRayleighIncident(PlanetIncidentMoments moments, vec3 view, float depolarization)
{
    vec3 trace = moments.XX + moments.YY + moments.ZZ;
    vec3 projected = moments.XX * (view.x * view.x) + moments.YY * (view.y * view.y)
        + moments.ZZ * (view.z * view.z) + 2.0f * (moments.XY * (view.x * view.y)
        + moments.XZ * (view.x * view.z) + moments.YZ * (view.y * view.z));
    return 0.05968310365946075f / (1.0f + 2.0f * depolarization)
        * ((1.0f + 3.0f * depolarization) * trace + (1.0f - depolarization) * projected);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_SCATTER_INLINE
#undef PLANET_SCATTER_INOUT
#endif

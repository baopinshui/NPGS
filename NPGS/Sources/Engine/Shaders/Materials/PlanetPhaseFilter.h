#ifndef NPGS_PLANET_PHASE_FILTER
#define NPGS_PLANET_PHASE_FILTER
#include "PlanetScattering.h"

#ifdef __cplusplus
namespace Npgs::PlanetScattering
{
#define PLANET_PHASE_INLINE inline
#else
#define PLANET_PHASE_INLINE
#endif

struct PlanetFirstMoment
{
    vec3 X;
    vec3 Y;
    vec3 Z;
};

// 与正核K(mu)=3(1+mu)^2/(16pi)作球面卷积：l=0,1,2权重1,1/2,1/10。
// 对非负入射和归一非负相函数，结果非负且守恒；不靠截断SH后的max(0)补能量。
// 入射方向指向光源，所以散射余弦的一阶项相对朝观察者的view取负号。
PLANET_PHASE_INLINE vec3 PlanetFilteredPhaseIncident(PlanetIncidentMoments moments,
    PlanetFirstMoment first, vec3 view, vec3 beta1, vec3 beta2)
{
    vec3 trace = moments.XX + moments.YY + moments.ZZ;
    vec3 linear = -(first.X*view.x + first.Y*view.y + first.Z*view.z);
    vec3 quadratic = moments.XX*(view.x*view.x) + moments.YY*(view.y*view.y)
        + moments.ZZ*(view.z*view.z) + 2.0f*(moments.XY*(view.x*view.y)
        + moments.XZ*(view.x*view.z) + moments.YZ*(view.y*view.z));
    return 0.07957747154594767f*(trace + 1.5f*beta1*linear
        + 0.25f*beta2*(3.0f*quadratic-trace));
}

#ifdef __cplusplus
}
#endif
#undef PLANET_PHASE_INLINE
#endif

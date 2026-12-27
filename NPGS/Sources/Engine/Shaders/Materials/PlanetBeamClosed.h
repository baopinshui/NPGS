#ifndef NPGS_PLANET_BEAM_CLOSED
#define NPGS_PLANET_BEAM_CLOSED
#include "PlanetBeamTransport.h"

#ifdef __cplusplus
namespace Npgs::PlanetCloud
{
using glm::vec3;
#define PLANET_BEAM_CLOSED_INLINE inline
#else
#define PLANET_BEAM_CLOSED_INLINE
#endif

// Moments of x exp(-xu), u in [0,1]. The Taylor branch never subtracts
// nearly equal incomplete-gamma values; the other branch uses recurrence.
PLANET_BEAM_CLOSED_INLINE vec4 PlanetBeamMoments(float x)
{
    if (x < 1.0f)
    {
        vec4 result = vec4(0.0f);
        float coefficient = x;
        for (int term = 0; term < 12; ++term)
        {
            result += coefficient / (vec4(1.0f,2.0f,3.0f,4.0f) + float(term));
            coefficient *= -x / float(term + 1);
        }
        return result;
    }
    float boundary = x < 88.0f ? x * exp(-x) : 0.0f;
    vec4 result;
    result.x = PlanetBeamRemoved(x);
    result.y = (result.x - boundary) / x;
    result.z = (2.0f * result.y - boundary) / x;
    result.w = (3.0f * result.z - boundary) / x;
    return result;
}

// Integral of the two exponential modes at a beam/eigenvalue resonance.
// Factoring the smaller exponent keeps both terms non-growing.
PLANET_BEAM_CLOSED_INLINE float PlanetBeamModeDifference(float x, float z, float v, bool upward)
{
    float delta = abs(1.0f - v);
    float span = abs(x - z);
    float average = span < 0.01f
        ? x * (1.0f - span * (0.5f - span * (1.0f/6.0f - span/24.0f)))
        : PlanetBeamRemoved(span) / delta;
    return exp(-(upward ? min(x+z,2.0f*z) : min(x,z))) * average;
}

// Analytic beam Green integral of the same hemispheric closure as
// PlanetBeamLayer. It has no per-collision quadrature. D(t)=cosh(kt)+a*sinh(kt)/k;
// scaled endpoint modes avoid overflow and a moment series covers kD -> 0.
PLANET_BEAM_CLOSED_INLINE vec4 PlanetBeamLayerClosedLoss(float depth, float albedo, float absorption, float asymmetry,
    float incidenceCosine, float upwardFraction)
{
    vec2 layer = PlanetDiffuseLayerLoss(depth,albedo,absorption,asymmetry);
    if (!(depth > 0.0f && incidenceCosine > 0.0f && albedo > 0.0f))
        return vec4(layer,0.0f,0.0f);
    float x = depth / incidenceCosine;
    if (absorption == 0.0f)
    {
        float removed = PlanetBeamRemoved(x);
        float first = x < 0.01f
            ? incidenceCosine*x*x*(0.5f-x*(1.0f/3.0f-x*(0.125f-x/30.0f)))
            : incidenceCosine*(removed-(x<88.0f ? x*exp(-x) : 0.0f));
        float downward = ((1.0f-upwardFraction)*removed+(1.0f-asymmetry)*first)*layer.y;
        return vec4(layer,removed-downward,downward);
    }
    float a = 2.0f*absorption+albedo*(1.0f-asymmetry);
    float b = albedo*(1.0f-asymmetry);
    float eigenvalue = sqrt(4.0f*absorption*(absorption+albedo*(1.0f-asymmetry)));
    float z = eigenvalue*depth;
    float downFraction = 1.0f-upwardFraction;
    vec2 flux;
    if (z < 0.02f)
    {
        vec4 m = PlanetBeamMoments(x);
        vec3 n = vec3(m.x-m.y,m.x-2.0f*m.y+m.z,m.x-3.0f*m.y+3.0f*m.z-m.w);
        float square = z*z;
        float denominator = 1.0f+a*depth+square*(0.5f+a*depth/6.0f);
        flux.x = (upwardFraction*(m.x+0.5f*square*n.y)
            +(a*upwardFraction+b*downFraction)*depth*(n.x+square*n.z/6.0f))/denominator;
        flux.y = (downFraction*(m.x+0.5f*square*m.z)
            +(a*downFraction+b*upwardFraction)*depth*(m.y+square*m.w/6.0f))/denominator;
    }
    else
    {
        float v = eigenvalue*incidenceCosine;
        float first = PlanetBeamRemoved(x+z)/(1.0f+v);
        float second = PlanetBeamModeDifference(x,z,v,true);
        float denominator = eigenvalue*(1.0f+exp(-2.0f*z))+a*PlanetBeamRemoved(2.0f*z);
        flux.x = (eigenvalue*upwardFraction*(first+second)
            +(a*upwardFraction+b*downFraction)*(first-second))/denominator;
        float forward = PlanetBeamModeDifference(x,z,v,false);
        float reverse = exp(-z)*first;
        flux.y = (eigenvalue*downFraction*(forward+reverse)
            +(a*downFraction+b*upwardFraction)*(forward-reverse))/denominator;
    }
    return vec4(layer,albedo*flux);
}

PLANET_BEAM_CLOSED_INLINE vec4 PlanetBeamLayerClosed(float depth, float albedo, float asymmetry,
    float incidenceCosine, float upwardFraction)
{
    return PlanetBeamLayerClosedLoss(depth,albedo,1.0f-albedo,asymmetry,incidenceCosine,upwardFraction);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_BEAM_CLOSED_INLINE
#endif

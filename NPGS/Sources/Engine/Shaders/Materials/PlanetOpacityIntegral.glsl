#ifndef NPGS_PLANET_OPACITY_INTEGRAL
#define NPGS_PLANET_OPACITY_INTEGRAL
#include "PlanetColumnInverse.h"

vec2 PlanetOpacityPoint(PlanetData planet, bool outward,
    float begin, float end, float altitude, float mu, float normalizedColumn, float cdf)
{
    float origin = outward ? begin : end;
    float originAltitude = altitude;
    float originMu = mu;
    float fractionOfColumn = outward ? cdf : 1.0 - cdf;
    float amount = fractionOfColumn * normalizedColumn;
    float length = end - begin;
    float r = planet.Shape.x + originAltitude;
    float height = planet.Rayleigh.w;
    float variation = originMu * length + length * length / (2.0 * r);
    if (variation < 0.5 * height)
    {
        // The same four-node local column is well conditioned on a short
        // segment; inverse tail subtraction would amplify LUT interpolation.
        float distance = length * fractionOfColumn;
        float normalizedAmount = amount;
        for (int iteration = 0; iteration < 3; ++iteration)
        {
            float delta = PlanetAltitude(r, 0.0, originMu, distance);
            float value = PlanetFiniteColumn(r, 0.0, originMu, distance, height);
            distance += (normalizedAmount - value) * exp(delta / height);
        }
        return vec2(origin + (outward ? distance : -distance), originAltitude
            + PlanetAltitude(r, 0.0, originMu, distance));
    }
    float q = PlanetOutwardLookup(planet.Shape.x + originAltitude, planet.Rayleigh.w, originMu);
    float fraction = amount / q;
    float drop;
    if (fraction < 0.5)
        drop = fraction < 0.001 ? fraction * (1.0 + fraction * (0.5 + fraction / 3.0))
            : -log(1.0 - fraction);
    else
    {
        // The remaining outward tail is a positive mixture of the two
        // endpoint tails. An incoming ray carries its small entrance CDF
        // directly, including when 1 - CDF rounds to one.
        float delta = PlanetAltitude(r, 0.0, originMu, length);
        float farQ = PlanetOutwardLookup(r + delta, height, (r * originMu + length) / (r + delta));
        float farRatio = (farQ / q) * exp(-delta / height);
        float complement = outward ? 1.0 - cdf : cdf;
        if (complement == 0.0) return vec2(origin + (outward ? length : -length), originAltitude + delta);
        drop = -log(complement + fractionOfColumn * farRatio);
    }
    vec2 point = PlanetInverseTailKnown(planet.Shape.x, originAltitude,
        r * originMu, height, drop, q);
    return vec2(origin + (outward ? point.x : -point.x), originAltitude + point.y);
}

#ifdef NPGS_PLANET_FUSED_MEDIUM
    const int PlanetOpacityNodes=8;
    const float PlanetOpacityNode[8]=float[8](0.0198550717512319,0.101666761293187,0.237233795041836,0.408282678752175,0.591717321247825,0.762766204958164,0.898333238706813,0.980144928248768);
    const float PlanetOpacityWeight[8]=float[8](0.0506142681451883,0.111190517226687,0.156853322938944,0.181341891689181,0.181341891689181,0.156853322938944,0.111190517226687,0.0506142681451883);
#else
    const int PlanetOpacityNodes=32;
    const float PlanetOpacityNode[32]=float[32](0.00136806907526,0.00719424422737,0.0176188722062,0.0325469620311,0.051839422117,0.0753161931337,0.102758102016,0.13390894063,0.168477866535,0.20614212138,0.246550045534,0.289324361935,0.334065698859,0.380356318874,0.427764019209,0.475846167156,0.524153832844,0.572235980791,0.619643681126,0.665934301141,0.710675638065,0.753449954466,0.79385787862,0.831522133465,0.86609105937,0.897241897984,0.924683806866,0.948160577883,0.967453037969,0.982381127794,0.992805755773,0.998631930925);
    const float PlanetOpacityWeight[32]=float[32](0.00350930500473,0.00813719736545,0.0126960326546,0.0171369314565,0.0214179490111,0.0254990296312,0.0293420467393,0.0329111113882,0.0361728970544,0.0390969478935,0.0416559621135,0.0438260465022,0.0455869393479,0.0469221995404,0.0478193600396,0.0482700442574,0.0482700442574,0.0478193600396,0.0469221995404,0.0455869393479,0.0438260465022,0.0416559621135,0.0390969478935,0.0361728970544,0.0329111113882,0.0293420467393,0.0254990296312,0.0214179490111,0.0171369314565,0.0126960326546,0.00813719736545,0.00350930500473);
#endif

#endif

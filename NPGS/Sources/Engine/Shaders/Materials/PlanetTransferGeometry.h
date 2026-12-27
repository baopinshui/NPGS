#ifndef NPGS_PLANET_TRANSFER_GEOMETRY
#define NPGS_PLANET_TRANSFER_GEOMETRY

#ifdef __cplusplus
#include <glm/glm.hpp>
#include <cmath>
#include <algorithm>
namespace Npgs::PlanetTransfer
{
using glm::vec2;
using std::sqrt;
using std::max;
using std::min;
using std::asinh;
using std::sinh;
#define PLANET_TRANSFER_INLINE inline
#define PLANET_TRANSFER_CONSTANT inline constexpr unsigned
#else
#define PLANET_TRANSFER_INLINE
#define PLANET_TRANSFER_CONSTANT const uint
#endif

PLANET_TRANSFER_CONSTANT PlanetTransferHeights = 32u;
PLANET_TRANSFER_CONSTANT PlanetTransferViews = 128u;
PLANET_TRANSFER_CONSTANT PlanetTransferSuns = 64u;
PLANET_TRANSFER_CONSTANT PlanetTransferAzimuths = 8u;
PLANET_TRANSFER_CONSTANT PlanetTransferSlots = 4u;

// Height above the model's opaque lower boundary, in scale-height units.
// The rational map resolves the dense layers without discarding the tail.
PLANET_TRANSFER_INLINE float PlanetTransferHeight(float span, float scale, float u)
{
    float q = sqrt(span / scale);
    float x = u * q / (1.0f + q);
    float ratio = x / (1.0f - x);
    return u == 1.0f ? span : scale * ratio * ratio;
}

PLANET_TRANSFER_INLINE float PlanetTransferHeightCoordinate(float span, float scale, float height)
{
    float q = sqrt(span / scale);
    float x = sqrt(max(0.0f, height) / scale);
    return x / (1.0f + x) * (1.0f + q) / q;
}

// Two distance-to-boundary charts never interpolate across the ground limb.
// Return (cosine,sine) separately: a distant small disk can have cosine=-1
// in FP32 while its nonzero sine still resolves the entire disk.
PLANET_TRANSFER_INLINE vec2 PlanetTransferView(float radius, float span, float height,
    bool ground, float u)
{
    float h = height / radius, top = span / radius;
    float r = 1.0f + h;
    float horizon = sqrt(h * (2.0f + h));
    if (ground)
    {
        if (h == 0.0f) return vec2(-1.0f, 0.0f);
        float offset = u * (2.0f * h / (horizon + h));
        float d = h + offset;
        float cosine = -(h * (2.0f + h) + d * d) / (2.0f * r * d);
        float sine = sqrt(max(0.0f, offset * (2.0f * h + offset)))
            * sqrt(max(0.0f, (2.0f - offset) * (2.0f + 2.0f * h + offset)))
            / (2.0f * r * d);
        return vec2(cosine, sine) / sqrt(cosine * cosine + sine * sine);
    }
    float outerHorizon = sqrt(top * (2.0f + top));
    float delta = top - h;
    float offset = u * (horizon + outerHorizon - delta);
    float d = delta + offset;
    if (d == 0.0f) return vec2(1.0f, 0.0f);
    float cosine = (delta * (2.0f + top + h) - d * d) / (2.0f * r * d);
    float sine = sqrt(max(0.0f, offset * (2.0f * delta + offset)))
        * sqrt(max(0.0f, (2.0f * r - offset) * (2.0f * (1.0f + top) + offset)))
        / (2.0f * r * d);
    return vec2(cosine, sine) / sqrt(cosine * cosine + sine * sine);
}

PLANET_TRANSFER_INLINE float PlanetTransferViewCoordinate(float radius, float span, float height,
    vec2 angle, bool ground)
{
    float h = height / radius, top = span / radius;
    float r = 1.0f + h;
    float horizon = sqrt(h * (2.0f + h));
    if (ground)
    {
        if (h == 0.0f) return 0.0f;
        float impact = r * angle.y;
        // Near a tangent, sine rounds to one before cosine loses precision.
        // Near the radial direction the transverse coordinate is the accurate one.
        float along = -r * angle.x;
        float discriminant = angle.x > -0.5f
            ? (along - horizon) * (along + horizon)
            : (1.0f - impact) * (1.0f + impact);
        float root = sqrt(max(0.0f, discriminant));
        // d-h = h*(r*(1+mu)+(1-root))/(-r*mu+root).
        // 1+mu and 1-root are recovered from transverse squares.
        float gap = angle.y * angle.y / (1.0f - angle.x);
        float offset = h * (r * gap + impact * impact / (1.0f + root))
            / (-r * angle.x + root);
        return offset * (horizon + h) / (2.0f * h);
    }
    float delta = top - h;
    float along = r * angle.x;
    float square = delta * (2.0f + top + h);
    float root = sqrt(max(0.0f, along * along + square));
    float d = along > 0.0f ? square / (root + along) : root - along;
    float outerHorizon = sqrt(top * (2.0f + top));
    return (d - delta) / (horizon + outerHorizon - delta);
}

PLANET_TRANSFER_INLINE float PlanetTransferSun(float u)
{
    return sinh(6.0f * (2.0f * u - 1.0f)) / sinh(6.0f);
}

PLANET_TRANSFER_INLINE float PlanetTransferSunCoordinate(float cosine)
{
    return 0.5f * (1.0f + asinh(cosine * sinh(6.0f)) / 6.0f);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_TRANSFER_INLINE
#undef PLANET_TRANSFER_CONSTANT
#endif

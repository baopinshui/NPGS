#ifndef NPGS_PLANET_OPTICS
#define NPGS_PLANET_OPTICS

#ifdef __cplusplus
#include <cmath>
#include <glm/glm.hpp>
namespace Npgs::PlanetOptics
{
using glm::vec2;
using glm::vec3;
using glm::max;
using glm::min;
using glm::clamp;
using glm::exp;
using glm::sqrt;
using glm::log2;
using glm::exp2;
using glm::dot;
#define PLANET_INLINE inline
#else
#define PLANET_INLINE
#endif

// 高度单独保留，避免先计算 float(R+h) 再减 R 丢失近地面高度。
PLANET_INLINE float PlanetAltitude(float radius, float altitude, float mu, float distance)
{
    if (distance == 0.0f) return altitude;
    float r = radius + altitude;
    float change = distance * (distance + 2.0f * r * mu);
    return altitude + change / (sqrt(max(0.0f, r * r + change)) + r);
}

PLANET_INLINE float PlanetTopDistance(float radius, float top, float altitude, float mu)
{
    float rmu = (radius + altitude) * mu;
    float delta = (top - altitude) * (2.0f * radius + top + altitude);
    float root = sqrt(max(0.0f, rmu * rmu + delta));
    return rmu >= 0.0f ? delta / max(root + rmu, 1e-30f) : root - rmu;
}

PLANET_INLINE float PlanetGroundDistance(float radius, float altitude, float mu)
{
    float rmu = (radius + altitude) * mu;
    float delta = altitude * (2.0f * radius + altitude);
    float discriminant = rmu * rmu - delta;
    if (discriminant < 0.0f || (altitude >= 0.0f && mu >= 0.0f)) return -1.0f;
    float root = sqrt(discriminant);
    return altitude >= 0.0f ? delta / max(-rmu + root, 1e-30f) : -rmu + root;
}

// 先分部积分，将 ds/dh 的近切线边界层改写为连续距离 s(h)，再令 u=sqrt((h-h0)/H)。
PLANET_INLINE float PlanetOutwardColumn(float radius, float altitude, float mu, float top, float height)
{
    if (!(top > altitude)) return 0.0f;
    float r = radius + altitude;
    float rmu = r * mu;
    float upper = sqrt(min((top - altitude) / height, 64.0f));
    float step = upper / 32.0f;
    float column = 0.0f;
    for (int i = 0; i < 32; ++i)
    {
        for (int j = 0; j < 2; ++j)
        {
            float u = (float(i) + (j == 0 ? 0.2113248654051871f : 0.7886751345948129f)) * step;
            float delta = height * u * u;
            float square = delta * (2.0f * r + delta);
            float distance = square / (sqrt(rmu * rmu + square) + rmu);
            column += u * distance * exp(-u * u);
        }
    }
    float endDelta = height * upper * upper;
    float endSquare = endDelta * (2.0f * r + endDelta);
    float endDistance = endSquare / (sqrt(rmu * rmu + endSquare) + rmu);
    return (step * column + endDistance * exp(-upper * upper)) * exp(-altitude / height);
}

PLANET_INLINE float PlanetColumnToTop(float radius, float altitude, float mu, float top, float height)
{
    if (!(height > 0.0f)) return 0.0f;
    if (mu >= 0.0f) return PlanetOutwardColumn(radius, altitude, mu, top, height);
    float radial = sqrt(max(0.0f, 1.0f - mu * mu));
    float tangentAltitude = altitude - (radius + altitude) * mu * mu / (1.0f + radial);
    // 调用者先判定实体遮挡；无实体的深层气体允许负高度。
    return PlanetOutwardColumn(radius, tangentAltitude, 0.0f, altitude, height)
        + PlanetOutwardColumn(radius, tangentAltitude, 0.0f, top, height);
}

// Bruneton 的地平线加密参数化，所有半径差均用保留的高度展开。
PLANET_INLINE vec2 PlanetOpticalUv(float radius, float top, float altitude, float mu)
{
    float horizon = sqrt(top * (2.0f * radius + top));
    float rho = sqrt(max(0.0f, altitude * (2.0f * radius + altitude)));
    float distance = PlanetTopDistance(radius, top, altitude, mu);
    float minimum = top - altitude;
    float maximum = rho + horizon;
    return vec2((distance - minimum) / max(maximum - minimum, 1e-20f), rho / horizon);
}

PLANET_INLINE vec2 PlanetOpticalCoordinates(float radius, float top, vec2 uv)
{
    float horizon = sqrt(top * (2.0f * radius + top));
    float rho = horizon * uv.y;
    float altitude = rho * rho / (sqrt(radius * radius + rho * rho) + radius);
    float distance = (top - altitude) * (1.0f - uv.x) + (rho + horizon) * uv.x;
    float delta = (top - altitude) * (2.0f * radius + top + altitude);
    float mu = distance > 0.0f ? (delta - distance * distance)
        / (2.0f * (radius + altitude) * distance) : 1.0f;
    return vec2(altitude, clamp(mu, -1.0f, 1.0f));
}

// 指数球壳的无量纲外向柱 Q(x,mu)，x=r/H；归一后消除大 x 的地平线尖峰。
PLANET_INLINE vec2 PlanetChapmanUv(float x, float mu)
{
    float scale = sqrt(1.0f + x);
    return vec2(mu * scale / (1.0f + mu * (scale - 1.0f)), sqrt(log2(1.0f + x) / 40.0f));
}

PLANET_INLINE vec2 PlanetChapmanCoordinates(vec2 uv)
{
    float x = exp2(40.0f * uv.y * uv.y) - 1.0f;
    float scale = sqrt(1.0f + x);
    return vec2(x, uv.x / (scale * (1.0f - uv.x) + uv.x));
}

PLANET_INLINE float PlanetChapmanValue(float x, float mu)
{
    return PlanetOutwardColumn(x, 0.0f, mu, 64.0f, 1.0f) * (mu + 1.0f / sqrt(1.0f + x));
}

PLANET_INLINE float PlanetRayleighPhase(float cosine, float depolarization)
{
    return 0.05968310365946075f * ((1.0f + 3.0f * depolarization)
        + (1.0f - depolarization) * cosine * cosine) / (1.0f + 2.0f * depolarization);
}

PLANET_INLINE float PlanetMiePhase(float cosine, float g)
{
    float denominator = 1.0f + g * g - 2.0f * g * cosine;
    return 0.1193662073189215f * (1.0f - g * g) * (1.0f + cosine * cosine)
        / ((2.0f + g * g) * denominator * sqrt(denominator));
}

// (1-exp(-tau))/tau；薄光段不用两个接近的大响应相减。
PLANET_INLINE vec3 PlanetSegmentIntegral(vec3 depth)
{
    vec3 value;
    for (int channel = 0; channel < 3; ++channel)
    {
        float x = depth[channel];
        value[channel] = x < 0.01f ? 1.0f - x * (0.5f - x * (0.1666666666667f - x * 0.0416666666667f))
            : (1.0f - exp(-x)) / x;
    }
    return value;
}

// Finite exponential-column coordinates. Both thin shells and an opaque
// last cell keep their endpoints without subtracting nearly equal floats.
PLANET_INLINE float PlanetExponentialHeight(float span, float height, float fraction)
{
    if (fraction>=1.0f) return span;
    float depth=span/height;
    float mass=fraction*depth*PlanetSegmentIntegral(vec3(depth)).x;
    float integral=mass<0.01f ? mass*(1.0f+mass*(0.5f+mass*(1.0f/3.0f+mass*0.25f)))
        : -log(1.0f-mass);
    return height*integral;
}

PLANET_INLINE float PlanetExponentialFraction(float span, float height, float altitude)
{
    if (!(span>0.0f)) return 0.0f;
    float depth=span/height,part=clamp(altitude,0.0f,span)/height;
    return part*PlanetSegmentIntegral(vec3(part)).x
        /(depth*PlanetSegmentIntegral(vec3(depth)).x);
}

#ifdef __cplusplus
}
#endif
#undef PLANET_INLINE
#endif

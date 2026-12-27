#ifndef NPGS_SCALED_VECTOR
#define NPGS_SCALED_VECTOR

// 宇宙尺度的相机相对位置仍可能使 FP32 平方和溢出；先提取共同尺度。
float WorldVectorScale(vec3 value)
{
    return max(max(abs(value.x), abs(value.y)), abs(value.z));
}

float WorldLength(vec3 value)
{
    float scale = WorldVectorScale(value);
    return scale > 0.0 ? scale * length(value / scale) : 0.0;
}

vec3 WorldDirection(vec3 value)
{
    float scale = WorldVectorScale(value);
    return scale > 0.0 ? normalize(value / scale) : vec3(0.0);
}

// 两积相减保留乘法舍入余量，避免近共线切向差分丢失面积。
vec3 WorldPreciseCross(vec3 a, vec3 b)
{
    precise vec3 product = a.zxy * b.yzx;
    precise vec3 correction = fma(-a.zxy, b.yzx, product);
    return fma(a.yzx, b.zxy, -product) + correction;
}

vec2 WorldDifferentialWidths(vec3 dx, vec3 dy)
{
    float scale = max(WorldVectorScale(dx), WorldVectorScale(dy));
    if (scale == 0.0) return vec2(0.0);
    int exponent;
    frexp(scale, exponent);
    vec3 x = ldexp(dx, ivec3(-exponent)), y = ldexp(dy, ivec3(-exponent));
    float xx = dot(x, x), yy = dot(y, y), xy = dot(x, y);
    float major = sqrt(0.5 * (xx + yy + length(vec2(xx - yy, 2.0 * xy))));
    float minor = WorldLength(WorldPreciseCross(x, y)) / major;
    return ldexp(vec2(major, minor), ivec2(exponent));
}
#endif

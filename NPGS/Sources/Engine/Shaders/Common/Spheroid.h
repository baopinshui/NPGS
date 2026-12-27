#ifndef NPGS_SPHEROID
#define NPGS_SPHEROID
#ifdef __cplusplus
#include <glm/glm.hpp>
namespace Npgs::Spheroid
{
using glm::vec2;
using glm::vec3;
using glm::vec4;
using glm::mat2;
using glm::dot;
using glm::cross;
using glm::length;
using glm::normalize;
using glm::max;
using glm::sqrt;
using glm::abs;
#define SPHEROID_INLINE inline
#else
#define SPHEROID_INLINE
#endif

// vec3(shape) 是世界轴，w=k；S=I+k aa^T，外接球半径为赤道半径。
SPHEROID_INLINE vec3 SpheroidMap(vec3 value, vec4 shape)
{
    return value + vec3(shape) * (shape.w * dot(vec3(shape), value));
}
SPHEROID_INLINE vec3 SpheroidInverse(vec3 value, vec4 shape)
{
    return value - vec3(shape) * (shape.w * dot(vec3(shape), value)
        / (1.0f + shape.w * dot(vec3(shape), vec3(shape))));
}
SPHEROID_INLINE float SpheroidProjectedRatio(vec3 view, vec4 shape)
{
    float square = dot(vec3(shape), vec3(shape));
    float polar = 1.0f / (1.0f + shape.w * square);
    float cosine = dot(view, vec3(shape));
    return sqrt(polar * polar + (1.0f - polar * polar) * cosine * cosine / max(square, 1e-30f));
}

// P A A^T P 的二维正平方根：保持任意切平面基，不另构建旋转矩阵。
SPHEROID_INLINE mat2 SpheroidProjectedDisk(vec3 view, vec3 u, vec3 v, vec4 shape)
{
    float square = dot(vec3(shape), vec3(shape));
    float polar = 1.0f / (1.0f + shape.w * square);
    float ratio = SpheroidProjectedRatio(view, shape);
    vec2 axis = vec2(dot(u, vec3(shape)), dot(v, vec3(shape)));
    float coefficient = (1.0f - polar * polar) / ((1.0f + ratio) * max(square, 1e-30f));
    return mat2(1.0f) - coefficient * mat2(axis * axis.x, axis * axis.y);
}

// 在密度空间的最近点求弦；缩放后平方，避免天文距离平方溢出。
SPHEROID_INLINE vec3 SpheroidInterval(vec3 origin, vec3 direction, float radius, vec4 shape)
{
    vec3 mapped = SpheroidMap(origin, shape);
    vec3 tangent = SpheroidMap(direction, shape);
    float speed = length(tangent);
    tangent /= speed;
    float scale = max(radius, max(abs(mapped.x), max(abs(mapped.y), abs(mapped.z))));
    mapped /= scale;
    float r = radius / scale;
    float along = -dot(mapped, tangent);
    float impact = length(cross(mapped, tangent));
    float halfChord = sqrt(max(0.0f, (r - impact) * (r + impact)));
    return vec3((along - halfChord) * (scale / speed),
        (along + halfChord) * (scale / speed), impact <= r ? 1.0f : 0.0f);
}
#ifdef __cplusplus
}
#endif
#undef SPHEROID_INLINE
#endif

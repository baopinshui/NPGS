#ifndef NPGS_WORLD_FOOTPRINT
#define NPGS_WORLD_FOOTPRINT

#include "Common/ScaledVector.glsl"

#include "WorldScene_far.glsl"

float WorldSourcePixelStride = 1.0;
#ifdef NPGS_SKY_CONTENT_BUILD
vec3 WorldSkyBakeRelativeOrigin;
#endif

float WorldVolumeFirstStep(uint objectSeed)
{
#if defined(NPGS_VERTEX_SOURCE) && !defined(NPGS_SKY_CONTENT_BUILD)
    // 对象远景缓存保持固定积分，不向亚像素总光量引入时间噪声。
    return 1.0;
#else
#ifdef NPGS_SKY_CONTENT_BUILD
    uvec2 pixel = uvec2(gl_GlobalInvocationID.x, 0u);
#else
    uvec2 pixel = uvec2(WorldSourcePixelStride * floor(gl_FragCoord.xy));
#endif
    uint seed = pixel.x * 1597334677u ^ pixel.y * 3812015801u
        ^ floatBitsToUint(Scene.VolumeJitterTime) ^ objectSeed;
    seed ^= seed >> 16;
    seed *= 2246822519u;
    seed ^= seed >> 13;
    seed *= 3266489917u;
    seed ^= seed >> 16;
    return (float(seed >> 8) + 1.0) / 16777216.0;
#endif
}

float WorldTentIntegral(float x)
{
    if (x <= -1.0) return 0.0;
    if (x < 0.0) return 0.5 * (x + 1.0) * (x + 1.0);
    if (x < 1.0) return 1.0 - 0.5 * (1.0 - x) * (1.0 - x);
    return 1.0;
}

// 均匀矩形形状与像素帐篷核的解析卷积；屏幕全域权重和为一。
float WorldSourceAxisDistribution(float offset, float halfWidth)
{
    if (halfWidth < 0.001) return max(0.0, 1.0 - abs(offset));
    return (WorldTentIntegral(offset + halfWidth) - WorldTentIntegral(offset - halfWidth)) / (2.0 * halfWidth);
}

float WorldSourceDistribution(vec2 offset, vec2 halfWidth)
{
    return WorldSourceAxisDistribution(offset.x, halfWidth.x) * WorldSourceAxisDistribution(offset.y, halfWidth.y);
}

// 圆盘与二维帐篷核的解析卷积；映射保留源盘的旋转、剪切和面积。
float WorldDiskCross(vec2 a, vec2 b)
{
    return a.x * b.y - a.y * b.x;
}

float WorldDiskOriginSector(vec2 a, vec2 b, vec2 constant, vec2 linearX, vec2 linearY)
{
    a = normalize(a);
    b = normalize(b);
    float angle = atan(WorldDiskCross(a, b), dot(a, b));
    vec2 first = vec2(b.y - a.y, a.x - b.x) / 3.0;
    float diagonal = (b.x * b.y - a.x * a.y) / 8.0;
    vec3 second = vec3(angle / 8.0 + diagonal,
        (b.y * b.y - a.y * a.y) / 8.0, angle / 8.0 - diagonal);
    return constant.x * constant.y * (0.5 * angle)
        + dot(constant.x * linearY + constant.y * linearX, first)
        + dot(vec3(linearX.x * linearY.x,
            linearX.x * linearY.y + linearX.y * linearY.x,
            linearX.y * linearY.y), second);
}

float WorldDiskOriginTriangle(vec2 a, vec2 b, vec2 constant, vec2 linearX, vec2 linearY)
{
    vec3 x = vec3(constant.x, constant.x + dot(linearX, a), constant.x + dot(linearX, b));
    vec3 y = vec3(constant.y, constant.y + dot(linearY, a), constant.y + dot(linearY, b));
    return WorldDiskCross(a, b) / 24.0 * (dot(x, vec3(1.0)) * dot(y, vec3(1.0)) + dot(x, y));
}

float WorldDiskTriangle(vec2 a, vec2 b, vec2 side, float inverseArea)
{
    vec3 x = vec3(1.0, 1.0 - side.x * a.x, 1.0 - side.x * b.x);
    vec3 y = vec3(1.0, 1.0 - side.y * a.y, 1.0 - side.y * b.y);
    return WorldDiskCross(a, b) * inverseArea / 24.0
        * (dot(x, vec3(1.0)) * dot(y, vec3(1.0)) + dot(x, y));
}

float WorldDiskArc(vec2 a, vec2 b, vec2 offset, mat2 mapping, vec2 side, float inverseArea)
{
    a = normalize(a);
    b = normalize(b);
    float radiusSquared = dot(mapping[0], mapping[0]) + dot(mapping[1], mapping[1]);
    if (radiusSquared * inverseArea * inverseArea > 1.0)
        return WorldDiskOriginSector(a, b, vec2(1.0) - side * offset,
            -side.x * vec2(mapping[0].x, mapping[1].x), -side.y * vec2(mapping[0].y, mapping[1].y));
    float halfAngle = 0.5 * atan(WorldDiskCross(a, b), dot(a, b));
    vec2 normal = normalize(a + b);
    vec2 tangent = vec2(-normal.y, normal.x);
    float sine = sin(halfAngle), cosine = cos(halfAngle);
    float area, first, normalSecond, tangentSecond;
    // 薄圆弓先解析消去大项；各矩以弦中点为原点，避免远离源心的小像素相消。
    if (abs(halfAngle) < 0.5)
    {
        float h2 = halfAngle * halfAngle;
        float h3 = halfAngle * h2;
        float h5 = h3 * h2;
        area = h3 * (2.0 / 3.0 + h2 * (-2.0 / 15.0 + h2 * (4.0 / 315.0
            + h2 * (-2.0 / 2835.0 + h2 * (4.0 / 155925.0 - h2 * 4.0 / 6081075.0)))));
        first = h5 * (2.0 / 15.0 + h2 * (-11.0 / 315.0 + h2 * (17.0 / 3780.0
            + h2 * (-461.0 / 1247400.0 + h2 * 8303.0 / 389188800.0))));
        normalSecond = h5 * h2 * (4.0 / 105.0 + h2 * (-4.0 / 315.0
            + h2 * (4.0 / 1925.0 - h2 * 64.0 / 289575.0)));
        tangentSecond = h5 * (2.0 / 15.0 + h2 * (-4.0 / 63.0 + h2 * (2.0 / 135.0
            + h2 * (-68.0 / 31185.0 + h2 * 124.0 / 552825.0))));
    }
    else
    {
        area = halfAngle - sine * cosine;
        float centerFirst = 2.0 / 3.0 * sine * sine * sine;
        first = centerFirst - cosine * area;
        normalSecond = halfAngle / 4.0 - sin(4.0 * halfAngle) / 16.0
            - 2.0 * cosine * centerFirst + cosine * cosine * area;
        tangentSecond = halfAngle / 4.0 - sine * cosine / 4.0
            - sine * sine * sine * cosine / 6.0;
    }
    vec2 center = offset + mapping * (cosine * normal);
    vec2 value = vec2(1.0) - side * center;
    vec2 along = -side * (mapping * normal);
    vec2 across = -side * (mapping * tangent);
    float segment = value.x * value.y * area
        + (value.x * along.y + value.y * along.x) * first
        + along.x * along.y * normalSecond + across.x * across.y * tangentSecond;
    return WorldDiskTriangle(offset + mapping * a, offset + mapping * b, side, inverseArea) + segment;
}

float WorldDiskEdge(vec2 screenA, vec2 screenB, vec2 offset,
    mat2 mapping, mat2 inverseMapping, vec2 side, float inverseArea)
{
    vec2 a = inverseMapping * (screenA - offset);
    vec2 b = inverseMapping * (screenB - offset);
    vec2 delta = b - a;
    float lengthSquared = dot(delta, delta);
    float middle = -dot(a, delta) / lengthSquared;
    vec2 closest = a + middle * delta;
    float chordSquared = (1.0 - dot(closest, closest)) / lengthSquared;
    if (chordSquared <= 0.0)
        return WorldDiskArc(a, b, offset, mapping, side, inverseArea);
    float halfChord = sqrt(chordSquared);
    float first = max(0.0, middle - halfChord);
    float last = min(1.0, middle + halfChord);
    if (last <= first)
        return WorldDiskArc(a, b, offset, mapping, side, inverseArea);
    float radiusSquared = dot(mapping[0], mapping[0]) + dot(mapping[1], mapping[1]);
    float value;
    if (radiusSquared * inverseArea * inverseArea > 1.0)
        value = WorldDiskOriginTriangle(a + first * delta, a + last * delta, vec2(1.0) - side * offset,
            -side.x * vec2(mapping[0].x, mapping[1].x), -side.y * vec2(mapping[0].y, mapping[1].y));
    else value = WorldDiskTriangle(mix(screenA, screenB, first), mix(screenA, screenB, last), side, inverseArea);
    if (first > 0.0) value += WorldDiskArc(a, a + first * delta, offset, mapping, side, inverseArea);
    if (last < 1.0) value += WorldDiskArc(a + last * delta, b, offset, mapping, side, inverseArea);
    return value;
}

float WorldDiskSegmentDistance(vec2 a, vec2 b)
{
    vec2 delta = b - a;
    vec2 nearest = a + clamp(-dot(a, delta) / dot(delta, delta), 0.0, 1.0) * delta;
    return dot(nearest, nearest);
}

float WorldDiskDistribution(vec2 offset, mat2 screenFromDisk)
{
    vec2 radius = sqrt(screenFromDisk[0] * screenFromDisk[0] + screenFromDisk[1] * screenFromDisk[1]);
    if (any(greaterThanEqual(abs(offset), vec2(1.0) + radius))) return 0.0;
    vec2 tent = max(vec2(0.0), vec2(1.0) - abs(offset));
    if (max(radius.x, radius.y) < 0.001) return tent.x * tent.y;
    // 同一双线性分片只读圆盘二阶矩；未分辨星点不执行边界求积。
    if (all(greaterThanEqual(abs(offset), radius)) && all(lessThanEqual(abs(offset) + radius, vec2(1.0))))
    {
        float covariance = dot(vec2(screenFromDisk[0].x, screenFromDisk[1].x),
            vec2(screenFromDisk[0].y, screenFromDisk[1].y)) * 0.25;
        return tent.x * tent.y + sign(offset.x * offset.y) * covariance;
    }
    if (determinant(screenFromDisk) < 0.0) screenFromDisk[1] = -screenFromDisk[1];
    float inverseArea = 1.0 / determinant(screenFromDisk);
    mat2 diskFromScreen = inverse(screenFromDisk);
    vec2 center = -diskFromScreen * offset;
    vec2 u = diskFromScreen[0], v = diskFromScreen[1];
    if (max(max(dot(center + u + v, center + u + v), dot(center + u - v, center + u - v)),
        max(dot(center - u + v, center - u + v), dot(center - u - v, center - u - v))) <= 1.0)
        return inverseArea / 3.14159265359;
    float integral = 0.0;
    for (int quadrant = 0; quadrant < 4; ++quadrant)
    {
        vec2 side = vec2((quadrant & 1) == 0 ? -1.0 : 1.0, (quadrant & 2) == 0 ? -1.0 : 1.0);
        vec2 lower = min(side, vec2(0.0)), upper = max(side, vec2(0.0));
        if (any(greaterThanEqual(offset - radius, upper)) || any(lessThanEqual(offset + radius, lower))) continue;
        vec2 a = lower, b = vec2(upper.x, lower.y), c = upper, d = vec2(lower.x, upper.y);
        if (any(lessThan(offset, lower)) || any(greaterThan(offset, upper)))
        {
            vec2 qa = diskFromScreen * (a - offset), qb = diskFromScreen * (b - offset);
            vec2 qc = diskFromScreen * (c - offset), qd = diskFromScreen * (d - offset);
            float nearest = min(min(WorldDiskSegmentDistance(qa, qb), WorldDiskSegmentDistance(qb, qc)),
                min(WorldDiskSegmentDistance(qc, qd), WorldDiskSegmentDistance(qd, qa)));
            if (nearest >= 1.0) continue;
        }
        integral += WorldDiskEdge(a, b, offset, screenFromDisk, diskFromScreen, side, inverseArea)
            + WorldDiskEdge(b, c, offset, screenFromDisk, diskFromScreen, side, inverseArea)
            + WorldDiskEdge(c, d, offset, screenFromDisk, diskFromScreen, side, inverseArea)
            + WorldDiskEdge(d, a, offset, screenFromDisk, diskFromScreen, side, inverseArea);
    }
    return max(0.0, integral / 3.14159265359);
}

// 出口方向跨度估计细像的源平面覆盖；直视下限保留，不恢复像素内放大。
float WorldRelativePixelWidth(vec3 relative)
{
#ifdef NPGS_SKY_CONTENT_BUILD
    return max(1e-8, WorldLength(relative - WorldSkyBakeRelativeOrigin) * WorldSourceAngularWidth);
#else
    float directAngle = 2.0 * tan(0.5 * Scene.FovRadians) / Scene.Resolution.y;
    return max(1e-8, WorldLength(relative) * max(directAngle, WorldSourceAngularWidth));
#endif
}

float WorldPixelWidth(vec3 center)
{
    return WorldRelativePixelWidth(center - Scene.CameraEvent.xyz);
}

mat3 WorldSourceFrame(vec3 direction)
{
    vec3 reference = abs(direction.y) < 0.9 ? vec3(0, 1, 0) : vec3(1, 0, 0);
    vec3 right = normalize(cross(direction, reference));
    return mat3(right, cross(right, direction), direction);
}

float WorldTent(vec2 offset)
{
    vec2 weight = max(vec2(0.0), 1.0 - abs(offset));
    return weight.x * weight.y;
}

vec3 WorldCameraVector(vec4 vector)
{
    vec4 down = vec4(vector.xyz,-vector.w);
    return vec3(dot(down,Scene.CameraFrame[1]),dot(down,Scene.CameraFrame[2]),dot(down,Scene.CameraFrame[3]));
}

// 发射事件及源平面切向量经观者四标架投影，包含像差而非三维旋转近似。
float WorldSourceDisplacementShapeWeight(vec4 displacement, vec4 tangentU, vec4 tangentV, float area, vec2 halfWidth, bool circular)
{
#ifdef NPGS_VERTEX_SOURCE
    return 0.0;
#else
    vec3 camera = WorldCameraVector(displacement);
    float depth = -camera.z;
    if (depth <= 0.0) return 0.0;
    float focal = 0.5 * Scene.Resolution.y / tan(0.5 * Scene.FovRadians);
    vec2 pixel = 0.5 * Scene.Resolution + focal * vec2(camera.x, -camera.y) / depth;
    vec3 u = WorldCameraVector(tangentU), v = WorldCameraVector(tangentV);
    // 齐次投影先除深度，再合入源宽；避免 depth² 溢出和裸 Jacobian 下溢。
    vec2 plane = camera.xy / depth;
    vec2 du = (u.xy + plane * u.z) * (halfWidth.x / depth) * focal;
    vec2 dv = (v.xy + plane * v.z) * (halfWidth.y / depth) * focal;
    float jacobian = abs(du.x * dv.y - du.y * dv.x);
    vec2 projectedWidth = abs(du) + abs(dv);
    vec2 fragmentPixel = WorldSourcePixelStride * floor(gl_FragCoord.xy) + 0.5;
    float weight = circular ? WorldDiskDistribution(fragmentPixel - pixel,
        mat2(vec2(du.x, -du.y), vec2(dv.x, -dv.y)))
        : WorldSourceDistribution(fragmentPixel - pixel, projectedWidth);
    return area > 0.0 ? (area / halfWidth.x / halfWidth.y) * jacobian * weight : 0.0;
#endif
}

float WorldSourceDisplacementShapeWeight(vec4 displacement, vec4 tangentU, vec4 tangentV, float area, vec2 halfWidth)
{
    return WorldSourceDisplacementShapeWeight(displacement, tangentU, tangentV, area, halfWidth, false);
}

#include "Common/Spheroid.h"
float WorldRelativeSpheroidWeight(vec3 offset, vec3 normal, float radius, vec4 shape)
{
    vec3 direction = WorldDirection(offset);
    mat3 basis = WorldSourceFrame(normal);
    mat2 ellipse = SpheroidProjectedDisk(normal, basis[0], basis[1], shape);
    vec3 u = basis[0] * ellipse[0].x + basis[1] * ellipse[0].y;
    vec3 v = basis[0] * ellipse[1].x + basis[1] * ellipse[1].y;
    // 面积因子由变换后的切向量 Jacobian 给出，不能再次乘椭圆面积比。
    return WorldSourceDisplacementShapeWeight(vec4(offset, -WorldLength(offset)),
        vec4(u, -dot(direction, u)), vec4(v, -dot(direction, v)),
        3.14159265359 * radius * radius, vec2(radius), true);
}

float WorldRelativeSourceDiskWeight(vec3 offset, vec3 normal, float radius)
{
    vec3 direction = WorldDirection(offset);
    mat3 basis = WorldSourceFrame(normal);
    return WorldSourceDisplacementShapeWeight(vec4(offset, -WorldLength(offset)),
        vec4(basis[0], -dot(direction, basis[0])), vec4(basis[1], -dot(direction, basis[1])),
        3.14159265359 * radius * radius, vec2(radius), true);
}

float WorldSourceEventShapeWeight(vec4 event, vec4 tangentU, vec4 tangentV, float area, vec2 halfWidth)
{
    return WorldSourceDisplacementShapeWeight(event - Scene.CameraEvent, tangentU, tangentV, area, halfWidth);
}

float WorldRelativeSourceShapeWeight(vec3 offset, vec3 normal, float area, vec2 halfWidth)
{
    vec3 direction = WorldDirection(offset);
    mat3 basis = WorldSourceFrame(normal);
    return WorldSourceDisplacementShapeWeight(vec4(offset, -WorldLength(offset)),
        vec4(basis[0], -dot(direction, basis[0])), vec4(basis[1], -dot(direction, basis[1])), area, halfWidth);
}

float WorldSourceEventWeight(vec4 event, vec4 tangentU, vec4 tangentV, float area)
{
    return WorldSourceEventShapeWeight(event, tangentU, tangentV, area, vec2(0.0));
}

float WorldDirectSourceWeight(vec3 position, vec3 normal, float area)
{
    vec3 offset=position-Scene.CameraEvent.xyz;
    vec3 direction=WorldDirection(offset);
    mat3 basis=WorldSourceFrame(normal);
    vec4 event=vec4(position,Scene.CameraEvent.w-WorldLength(offset));
    return WorldSourceEventWeight(event,vec4(basis[0],-dot(direction,basis[0])),
        vec4(basis[1],-dot(direction,basis[1])),area);
}

float WorldDirectSourceShapeWeight(vec3 position, vec3 normal, float area, vec2 halfWidth)
{
    vec3 offset = position - Scene.CameraEvent.xyz;
    vec3 direction = WorldDirection(offset);
    mat3 basis = WorldSourceFrame(normal);
    return WorldSourceEventShapeWeight(vec4(position, Scene.CameraEvent.w - length(offset)),
        vec4(basis[0], -dot(direction, basis[0])), vec4(basis[1], -dot(direction, basis[1])), area, halfWidth);
}

#endif

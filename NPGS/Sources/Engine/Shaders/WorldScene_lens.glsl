#ifndef NPGS_WORLD_LENS
#define NPGS_WORLD_LENS

// 光线、偏振参考轴和未透镜化的像素立体角使用同一个屏幕投影。
vec3 WorldLensDirection(vec2 pixel, vec2 resolution, float fov, int causalSign)
{
    vec2 uv = vec2(2.0 * pixel.x / resolution.x - 1.0,
                    1.0 - 2.0 * pixel.y / resolution.y);
    vec2 plane = vec2(uv.x * resolution.x / resolution.y, uv.y);
    if (causalSign < 0) return normalize(vec3(plane, -1.0 / tan(0.5 * fov)));

    vec2 window = plane * asinh(tan(0.5 * fov));
    float radius = length(window);
    return vec3((radius > 1e-6 ? tanh(radius) / radius : 1.0) * window, -1.0 / cosh(radius));
}

#endif

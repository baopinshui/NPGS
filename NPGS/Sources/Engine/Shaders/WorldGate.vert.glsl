#version 450
#pragma shader_stage(vertex)
#define NPGS_VERTEX_SOURCE
#include "WorldScene_parameters.glsl"
#include "WorldScene_ray.glsl"
#include "WorldScene_footprint.glsl"
layout(push_constant) uniform GateArgs
{
    uvec2 TileOrigin;
    uint TileWidth;
    uint Sampling;
    uvec2 CoarseOrigin;
    uint CoarseWidth;
    uint Domain;
    vec4 Sphere;
    vec4 Velocity;
} Gate;
layout(location = 0) flat out uint GateSampling;
layout(location = 1) flat out float MinimumEntry;
layout(location = 2) flat out vec4 EntrySphere;
layout(location = 3) flat out vec3 EntryVelocity;

void main()
{
    GateSampling = Gate.Sampling;
    MinimumEntry = Gate.Velocity.w;
    EntrySphere = Gate.Sphere;
    EntryVelocity = Gate.Velocity.xyz;
    if (Gate.Sphere.w < 0.0)
    {
        // 与球网格保持同一正面绕序，不能被入口管线的背面剔除丢弃。
        vec2 corner = vec2(gl_VertexIndex & 2, (gl_VertexIndex << 1) & 2);
        gl_Position = vec4(corner * 2.0 - 1.0, 0.0, 1.0);
        return;
    }
    const int divisions = 16;
    const vec2 corners[6] = vec2[6](vec2(0,0), vec2(1,0), vec2(0,1),
        vec2(0,1), vec2(1,0), vec2(1,1));
    int cell = gl_VertexIndex / 6;
    int face = cell / (divisions * divisions);
    int corner = gl_VertexIndex % 6;
    if (face == 0 || face == 3 || face == 4)
        corner = corner / 3 * 3 + (corner % 3 == 1 ? 2 : corner % 3 == 2 ? 1 : 0);
    vec2 uv = (vec2(cell % divisions, (cell / divisions) % divisions)
        + corners[corner]) * (2.0 / float(divisions)) - 1.0;
    vec3 vertex = face < 2 ? vec3(face == 0 ? -1.0 : 1.0, uv)
        : face < 4 ? vec3(uv.x, face == 2 ? -1.0 : 1.0, uv.y)
        : vec3(uv, face == 4 ? -1.0 : 1.0);
    // 全网格统一外扩，保持共享边连续；最小三角面支撑距离经生成脚本验证。
    vec3 origin = WorldBoost(vec4(-Gate.Sphere.xyz, 0.0), Gate.Velocity.xyz).xyz;
    float distance = length(origin);
    vec3 direction = -origin / distance;
    float sine = Gate.Sphere.w / distance;
    float cosine = sqrt(max(0.0, 1.0 - sine * sine));
    vec4 observer = WorldBoost(Scene.CameraFrame[0], Gate.Velocity.xyz);
    float constant = -dot(direction, observer.xyz) - cosine * observer.w;
    vec3 coefficients;
    for (int axis = 0; axis < 3; ++axis)
    {
        vec4 basis = WorldBoost(Scene.CameraFrame[axis + 1], Gate.Velocity.xyz);
        coefficients[axis] = dot(direction, basis.xyz) + cosine * basis.w;
    }
    float norm = length(coefficients);
    float apparentSine = Scene.CameraEnergyScale * sine / norm;
    // Lorentz 像差把方向圆映为方向圆。先解析求其圆锥，再细分代理球，
    // 避免直接投影世界固定网格时，高速观者把三角边弯曲放大为漏缝。
    if (constant >= 0.0 || apparentSine * 1.004 >= 1.0)
    {
        vec2 corner = vec2(gl_VertexIndex & 2, (gl_VertexIndex << 1) & 2);
        gl_Position = gl_VertexIndex < 3 ? vec4(corner * 2.0 - 1.0, 0.0, 1.0) : vec4(2.0, 2.0, 0.0, 1.0);
        return;
    }
    vec3 camera = coefficients / norm * distance + normalize(vertex) * (distance * apparentSine * 1.004);
    float tangent = tan(0.5 * Scene.FovRadians);
    vec2 ndcNumerator = camera.xy / vec2(tangent * Scene.Resolution.x / Scene.Resolution.y, tangent);
    float depth = -camera.z;
    // 近裁剪面仅限制相机后方；入口的真实对数深度由轻量片元阶段写入。
    gl_Position = vec4(ndcNumerator, 0.0, depth);
    if (Gate.Sampling == 1u)
    {
        gl_Position.xy = 0.5 * gl_Position.xy + vec2(-0.5, 0.5) * depth
            + vec2(0.5, -0.5) * depth / Scene.Resolution;
    }
}

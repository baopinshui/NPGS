#version 450
#pragma shader_stage(vertex)

struct GuideSegment
{
    vec4 Start;
    vec4 End;
    vec4 ColorWidth;
    uint Category;
    uint Through;
    int Priority;
    uint Padding;
};
layout(std430, set = 0, binding = 0) readonly buffer GuideSegments { GuideSegment Segments[]; };
layout(push_constant) uniform GuideCamera
{
    mat4 InverseFrame;
    vec4 View; // width, height, tan(fov/2), causal sign
} Camera;
layout(location = 0) flat out vec4 StartPixel;
layout(location = 1) flat out vec4 EndPixel;
layout(location = 2) flat out vec3 StartWorld;
layout(location = 3) flat out vec3 EndWorld;
layout(location = 4) flat out vec4 ColorWidth;
layout(location = 5) flat out uint Through;
layout(location = 6) flat out uint OrbitStride;

vec3 Project(vec3 position)
{
    vec4 local = Camera.InverseFrame * vec4(-position, length(position));
    float scale = Camera.View.w < 0.0 ? local.x : local.w;
    vec3 direction = vec3(-local.y, -local.z, Camera.View.w < 0.0 ? -local.w : -local.x);
    direction *= scale < 0.0 ? -1.0 : 1.0;
    vec2 xy = direction.xy / Camera.View.z;
    if (Camera.View.w >= 0.0)
    {
        float radius = length(direction.xy);
        xy = radius > 0.0 ? direction.xy * asinh(radius / max(abs(direction.z), 1e-30))
            * abs(direction.z) / (radius * asinh(Camera.View.z)) : vec2(0.0);
    }
    return vec3(xy.x * Camera.View.y / Camera.View.x, xy.y, -direction.z);
}

void main()
{
    GuideSegment segment = Segments[gl_InstanceIndex];
    vec4 a = segment.Start, b = segment.End;
    vec3 p = Project(a.xyz), q = Project(b.xyz);
    ColorWidth = segment.ColorWidth;
    Through = segment.Through;
    OrbitStride = segment.Category == 0u && Through == 0u ? uint(Camera.View.x) : 0u;
    if (max(p.z, q.z) <= 0.0)
    {
        gl_Position = vec4(2.0, 2.0, 0.0, 1.0);
        return;
    }
    // 先截取近裁剪平面，再展开像素线宽，防止跨相机线段产生无界坐标。
    float nearW = max(abs(p.z), abs(q.z)) * 1e-6;
    if (p.z < nearW)
    {
        float t = (nearW - p.z) / (q.z - p.z);
        p = mix(p, q, t);
        a = mix(a, b, t);
    }
    if (q.z < nearW)
    {
        float t = (nearW - q.z) / (p.z - q.z);
        q = mix(q, p, t);
        b = mix(b, a, t);
    }
    vec2 screenA = (p.xy / p.z * vec2(0.5, -0.5) + 0.5) * Camera.View.xy;
    vec2 screenB = (q.xy / q.z * vec2(0.5, -0.5) + 0.5) * Camera.View.xy;
    StartPixel = vec4(screenA, 1.0 / p.z, a.w);
    EndPixel = vec4(screenB, 1.0 / q.z, b.w);
    StartWorld = a.xyz;
    EndWorld = b.xyz;
    vec2 delta = screenB - screenA;
    float distance = length(delta);
    vec2 tangent = distance > 0.0 ? delta / distance : vec2(1.0, 0.0);
    vec2 normal = vec2(-tangent.y, tangent.x);
    const vec2 corners[6] = vec2[6](vec2(0,-1),vec2(1,-1),vec2(0,1),vec2(0,1),vec2(1,-1),vec2(1,1));
    vec2 corner = corners[gl_VertexIndex];
    float radius = 0.5 * ColorWidth.w + 1.0;
    vec2 pixel = mix(screenA, screenB, corner.x)
        + radius * ((2.0 * corner.x - 1.0) * tangent + corner.y * normal);
    gl_Position = vec4((pixel / Camera.View.xy - 0.5) * vec2(2.0, -2.0), 0.0, 1.0);
}

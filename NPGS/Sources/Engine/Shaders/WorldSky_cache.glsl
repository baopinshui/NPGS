#ifndef NPGS_WORLD_SKY_CACHE
#define NPGS_WORLD_SKY_CACHE

// 常用查询字段连续排列；只有合并子树时才读取完整节点的方向矩。
struct WorldSkyBounds
{
    vec4 Cone;
    vec4 Flux; // RGB 光量；w 为实际材质支持半径，避免全局最大盘扩大每棵子树。
    vec4 Distance;
    uvec4 Links; // end, source, right child (internal nodes), angular extent bits
};

layout(std430, set = 0, binding = 12) buffer WorldSkyLightBuffer
{
    WorldSkyBounds SkyLight[];
};

WorldSkyBounds WorldSkyHotNode(uint index)
{
    return SkyLight[index];
}

// 节点是方向锥沿径向区间扫出的胶囊。保留观察点位移的方向，
// 避免大视差把每个节点都膨胀成全天空；补上同一查询块的出口位置范围。
bool WorldSkyCapsuleTouchesBeam(uint index, WorldSkyBounds node, vec3 origin, float originRadius,
    vec3 direction, float angularRadius)
{
    if (angularRadius >= 1.0) return true;
    float scale = max(node.Distance.y, max(max(abs(origin.x), abs(origin.y)), abs(origin.z)));
    if (!(scale > 0.0)) return true;
    vec3 first = (node.Distance.x / scale) * node.Cone.xyz - origin / scale;
    vec3 span = ((node.Distance.y - node.Distance.x) / scale) * node.Cone.xyz;
    float material = index >= SkyDimensions.y ? node.Flux.w : node.Distance.z;
    float bound = (node.Distance.y / scale) * node.Cone.w
        + (material + node.Distance.w + originRadius) / scale + 4e-7;
    float last = max(dot(first, direction), dot(first + span, direction)) + bound;
    if (last < 0.0) return false;
    vec3 perpendicular = cross(first, direction);
    vec3 delta = cross(span, direction);
    float squared = dot(delta, delta);
    float parameter = squared > 0.0 ? clamp(-dot(perpendicular, delta) / squared, 0.0, 1.0) : 0.0;
    vec3 closest = perpendicular + parameter * delta;
    // 方向弦长不小于 sin(theta)，以其构造圆锥是保守外包。
    float width = bound + last * angularRadius * inversesqrt(1.0 - angularRadius * angularRadius);
    return dot(closest, closest) <= width * width;
}

float WorldSkyAngularExtent(WorldSkyBounds node, float originDistance)
{
    float nearest = node.Distance.x - originDistance;
    if (nearest <= 0.0) return 2.0;
    // 对所有 d >= d_min，d/(d-t) <= d_min/(d_min-t)。外移几 ULP 保留浮点界。
    float extent = uintBitsToFloat(node.Links.w) * (node.Distance.x / nearest) * 1.00000048;
    return extent < 1.0 ? extent : 2.0;
}

#endif

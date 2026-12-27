#ifndef NPGS_WORLD_FAR
#define NPGS_WORLD_FAR

// 对象级远景数据，参数改变后由 compute 更新；不包含相机曝光。
layout(std430, set = 1, binding = 15) buffer WorldFarBuffer
{
    vec4 CloudMean[56]; // 六个世界轴方向和当前直视方向的 RGB 辐亮度。
    vec4 DiskMean[36]; // 每对象九个倾角：盘与喷流的投影光量、遮挡，除以代理截面积。
    vec4 SurfaceIntegral[8]; // RGB 辐亮度乘面积，A 遮挡面积。
    vec4 StarMean[8]; // GiantStar 近景归一化模板 RGB 与远景平均遮挡。
    vec4 CatalogGiantMean[32]; // 目录巨星固定密度的温度表，积分光量按 πR² 归一。
    vec4 CloudOpacity[56]; // RGB 平均遮挡；独立于辐亮度。
} FarSource;

vec4 WorldCompactMean(int domain, float cosine)
{
    float angle = clamp(cosine, 0.0, 1.0) * 8.0;
    int index = min(int(angle), 7);
    int base = 9 * (domain - 1);
    return mix(FarSource.DiskMean[base + index], FarSource.DiskMean[base + index + 1], angle - float(index));
}

vec4 WorldCatalogGiantTemplate(float temperature)
{
    float coordinate = clamp(log(max(temperature, 700.0) / 700.0) / log(15000.0 / 700.0), 0.0, 1.0) * 31.0;
    uint lower = min(uint(coordinate), 30u);
    return mix(FarSource.CatalogGiantMean[lower], FarSource.CatalogGiantMean[lower + 1u],
        coordinate - float(lower));
}

vec3 WorldCatalogGiantMean(float temperature)
{
    return max(WorldCatalogGiantTemplate(temperature).rgb, vec3(1e-8));
}

vec4 WorldCloudMean(int index, vec3 direction, bool direct)
{
    int offset = 7 * index;
    if (direct) return FarSource.CloudMean[offset + 6];
    vec3 weights = direction * direction;
    return weights.x * FarSource.CloudMean[offset + (direction.x >= 0.0 ? 0 : 1)]
        + weights.y * FarSource.CloudMean[offset + (direction.y >= 0.0 ? 2 : 3)]
        + weights.z * FarSource.CloudMean[offset + (direction.z >= 0.0 ? 4 : 5)];
}
vec3 WorldCloudOpacity(int index, vec3 direction, bool direct)
{
    int offset = 7 * index;
    if (direct) return FarSource.CloudOpacity[offset + 6].rgb;
    vec3 weights = direction * direction;
    return weights.x * FarSource.CloudOpacity[offset + (direction.x >= 0.0 ? 0 : 1)].rgb
        + weights.y * FarSource.CloudOpacity[offset + (direction.y >= 0.0 ? 2 : 3)].rgb
        + weights.z * FarSource.CloudOpacity[offset + (direction.z >= 0.0 ? 4 : 5)].rgb;
}
#endif

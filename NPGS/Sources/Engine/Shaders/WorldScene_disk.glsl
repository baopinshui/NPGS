#ifndef NPGS_WORLD_DISK_RADIANCE
#define NPGS_WORLD_DISK_RADIANCE
#include "Common/Radiometry.h"
#include "WorldScene_catalog_data.glsl"

// 目录黑洞的轴沿世界 Y；局部对象使用各自 TransportSpin。
// RGB 已积分发光面积和沿途消光，并按统一代理截面积存储。
vec3 WorldCatalogDiskRadiance(CatalogStar star, vec3 direction, float shift)
{
    return WorldCatalogDiskMean(star, abs(dot(direction, star.SpinAxis.xyz))).rgb;
}
#endif

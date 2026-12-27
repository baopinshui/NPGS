#pragma once

#include "WorldSceneGpu.h"
#include <vector>

namespace Npgs::World
{
struct FCatalogFrame;
struct FCatalogStarGpu;

struct FScreenRegion
{
    int X = 0;
    int Y = 0;
    int Width = 0;
    int Height = 0;
};

struct FDomainBounds
{
    glm::dvec3 Center{0.0};
    glm::dvec3 Velocity{0.0};
    double Radius = 0.0;
    double GravityRadius = 0.0;
};

FDomainBounds WorldDomainBounds(const FWorldSceneCpu& Scene, const TWorldDomain<double>& Object,
    const FCatalogFrame* Catalog = nullptr);
FDomainBounds WorldCatalogDomainBounds(const FWorldSceneCpu& Scene, const FCatalogStarGpu& Star,
    const FCatalogFrame& Catalog);

// 保守屏幕覆盖；域内和非类时投影返回全屏，不改变精确的世界管求交。
std::vector<FScreenRegion> FindWorldTransportRegions(const FWorldSceneCpu& Scene, const FCatalogFrame* Catalog = nullptr);
bool FindWorldSphereRegion(const FWorldSceneCpu& Scene, const glm::dvec3& Center,
                          const glm::dvec3& Velocity, double Radius, FScreenRegion& Region);
void BatchWorldTransportRegions(std::vector<FScreenRegion>& Regions, int Width, int Height);
std::vector<std::uint32_t> WorldTransportMask(const std::vector<FScreenRegion>& Regions, int Width, int Height);
}

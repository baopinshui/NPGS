#pragma once

#include "WorldSceneGpu.h"
#include <array>

namespace Npgs::World
{
constexpr std::size_t MaximumWorldSurfaces = 8;

struct alignas(16) FWorldSurfaceGpu
{
    glm::vec4 Position{0.0f};
    glm::vec4 Velocity{0.0f};
    glm::vec4 Emission{0.0f};
    glm::vec4 ScreenBounds{0.0f};
    float Radius = 0.0f;
    int Id = 0;
    float Temperature = 0.0f;
    float Density = 1e-4f;
    float MaterialTime = 0.0f;
    float MaterialTimeRate = 0.0f;
    EFlatMaterial Material = EFlatMaterial::Opaque;
    float Extinction = 0.0f;
    glm::vec4 PositionLow{0.0f};
    std::uint32_t SurfaceIndex = 0;
    float RotationPeriod = 0.0f;
    std::uint32_t ObservationSystem = 0;
    float Reserved = 0.0f;
    glm::vec4 ShapeAxis{0.0f}; // 世界轴及球化伸缩系数。
    glm::vec4 ObservationClock{0.0f};
};

inline float WorldSurfaceBound(const FWorldSurfaceGpu& Surface)
{
    return Surface.Radius * (Surface.Material == EFlatMaterial::Giant ? 1.135f : 1.0f);
}

struct alignas(16) FWorldSurfacesGpu
{
    int Count = 0;
    int Padding0 = 0;
    int Padding1 = 0;
    int Padding2 = 0;
    std::array<FWorldSurfaceGpu, MaximumWorldSurfaces> Objects{};
};

static_assert(sizeof(FWorldSurfaceGpu) == 160);
static_assert(offsetof(FWorldSurfaceGpu, Material) == 88);
static_assert(offsetof(FWorldSurfacesGpu, Objects) == 16);
static_assert(sizeof(FWorldSurfacesGpu) == 1296);

FWorldSurfacesGpu MakeWorldSurfaces(const FWorldScene& Scene, const FWorldObserver& Observer,
                                  const FWorldSceneGpu& Camera, double FrameTimeSeconds);
}

#pragma once
#include "DirectionalPhotometry.h"
#include "WorldCoordinates.h"
#include <cstdint>
#include <cstddef>
#include <vector>

namespace Npgs::World
{
// Derived emission and first-bounce internal reflection at a system event.
// External illumination and visibility are separate dependencies, not implicitly zero.
struct FCatalogSystemPhotometry
{
    std::uint32_t SystemId = 0, RepresentativeId = 0;
    std::uint64_t Version = 0;
    FPosition Center;
    FInstant Event;
    double RadiusMeters = 0.0;
    double AdditionalVisualIntensity = 0.0;
    std::vector<std::uint32_t> LightIds; // Derived intrinsic emitters; rebuilt by catalog refit.
    FDirectionalPhotometry Emission;
    FDirectionalPhotometry Reflection;
    std::uint32_t Members = 0, LightPairs = 0;
    bool Ready = true;
    bool Moving = false;
    bool ContainsCompact = false;
    bool SampledMaterial = false;

    glm::dvec3 UnoccludedIntensity(glm::dvec3 Outgoing) const
    {
        return glm::max(Emission.EvaluateRaw(Outgoing) + Reflection.EvaluateRaw(Outgoing), glm::dvec3(0.0));
    }
};

struct alignas(16) FCatalogSystemPhotometryGpu
{
    glm::vec4 CenterHighRadius{}; // Anchor-relative center and system bound, scene units.
    glm::vec4 CenterLow{};
    glm::uvec4 Identity{}; // Stable system ID, representative member ID, capabilities (bit 3: pending), visibility.
    std::array<glm::vec4, FDirectionalPhotometry::Count> Coefficients{};
};
static_assert(sizeof(FCatalogSystemPhotometryGpu) == 448);
static_assert(offsetof(FCatalogSystemPhotometryGpu, Coefficients) == 48);

inline FCatalogSystemPhotometryGpu PackSystemPhotometry(const FCatalogSystemPhotometry& Source,
    const FPosition& Anchor, double UnitMeters)
{
    FCatalogSystemPhotometryGpu Result;
    auto Relative = Source.Center.RelativeTo(Anchor) / UnitMeters;
    Result.CenterHighRadius = glm::vec4(Relative, Source.RadiusMeters / UnitMeters);
    Result.CenterLow = glm::vec4(Relative - glm::dvec3(Result.CenterHighRadius), 0.0);
    Result.Identity = glm::uvec4(Source.SystemId, Source.RepresentativeId,
        unsigned(Source.Moving) | (unsigned(Source.ContainsCompact) << 1)
            | (unsigned(Source.SampledMaterial) << 2), 0u);
    // Normalize before FP32 conversion; intrinsic W/sr can exceed float range.
    // Consumers multiply by (radius/distance)^2, never reconstructing W/sr.
    for (unsigned I = 0; I < Result.Coefficients.size(); ++I)
        Result.Coefficients[I] = glm::vec4((Source.Emission.Coefficients[I]
            + Source.Reflection.Coefficients[I]) / Source.RadiusMeters / Source.RadiusMeters, 0.0);
    return Result;
}
}

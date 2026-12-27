#pragma once

#include <glm/glm.hpp>
#include <cstdint>

namespace Npgs::World
{
template <typename Scalar>
struct alignas(sizeof(Scalar) * 4) TWorldBinaryData
{
    glm::vec<4, Scalar> ConicParameters{0.0}; // Energy, L/(mu M), enabled, CPU cache handle.
    glm::vec<4, Scalar> ConicRange{0.0}; // GPU directory address (uint bits), block count, merger start, end low.
    glm::vec<4, Scalar> PrimarySpin{0.0};
    glm::vec<4, Scalar> SecondarySpin{0.0};
    Scalar PrimaryMass = 0.0;
    Scalar SecondaryMass = 0.0;
    Scalar InitialSeparation = 0.0;
    Scalar PrimaryCharge = 0.0;
    Scalar SecondaryCharge = 0.0;
    Scalar RemnantMass = 0.0;
    glm::vec<2, Scalar> WorldlineTimeOffset{0.0};
    glm::vec<2, Scalar> WorldlineTimeScale{0.0};
    Scalar MotionTimeOffset = 0.0;
    Scalar ClockPrepared = 0.0;
    glm::vec<2, Scalar> OrbitalCoefficients{0.0};
    Scalar MotionBegin = 0.0;
    Scalar MotionEnd = 0.0;
    Scalar MergerTime = 0.0;
    Scalar MinimumLag = 0.0;
    Scalar OrbitFilter = 0.0;
    std::uint32_t CatalogJoint = ~0u;
    glm::vec<4, Scalar> MergerCenter{0.0};
    glm::vec<4, Scalar> KickVelocity{0.0};
    glm::vec<4, Scalar> FinalSpin{0.0};
    Scalar TotalMass = 0.0;
    Scalar SymmetricMassRatio = 0.0;
    Scalar MassDifference = 0.0;
    Scalar EffectiveSpin = 0.0;
    Scalar EffectiveGravity = 0.0;
    Scalar IscoRadius = 0.0;
    Scalar PrecessionRate = 0.0;
    Scalar InitialTimeRoot = 0.0;
};

static_assert(sizeof(TWorldBinaryData<float>) == 224);
}

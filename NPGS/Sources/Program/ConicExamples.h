#pragma once
#include <array>

namespace Npgs::World
{
// Initial data only; all examples use the normal binary object and propagation interfaces.
struct FConicExample
{
    const char* Name;
    double Separation, Energy, AngularMomentum, Spin, ViewDistance;
    double PrimaryMass = 0.5, SecondaryMass = 0.5;
    double PrimaryCharge = 0.0, SecondaryCharge = 0.0;
    std::array<double, 3> PrimaryAxis{0.0, 1.0, 0.0}, SecondaryAxis{0.0, 1.0, 0.0};
    bool AutomaticInitialState = false;
};
inline constexpr std::array<FConicExample, 7> ConicExamples{{
    {"双曲擦过后逃逸", 2400, 0.003, 6, 0.3, 1500},
    {"高速正碰", 200, 0.5, 0, 0, 140},
    {"高速擦碰合并", 200, 0.5, 5, 0, 140},
    {"高速擦过逃逸", 200, 0.5, 12, 0, 140},
    {"捕获后五圈合并", 200, 5e-05, 4.5, 0.3, 140},
    {"椭圆圆化后合并", 30, -0.015, 5.8, 0, 40},
    {"2:1 异号电荷·正交自旋", 12, 0, 0, 0.8, 30,
        2.0 / 3.0, 1.0 / 3.0, 0.2, -0.2, {0, 1, 0}, {1, 0, 0}, true}
}};
}

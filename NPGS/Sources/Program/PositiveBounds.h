#pragma once
#include <bit>
#include <cstdint>

namespace Npgs::World
{
// 非负几何界的相邻FP32值；保留零、无穷和次正规值的 nextafter 结果。
inline float PositiveUpper(float Value)
{
    auto Bits = Value == 0.0f ? 0u : std::bit_cast<std::uint32_t>(Value);
    return std::bit_cast<float>(Bits + std::uint32_t(Bits < 0x7f800000u));
}

inline float PositiveLower(float Value)
{
    auto Bits = Value == 0.0f ? 0u : std::bit_cast<std::uint32_t>(Value);
    return std::bit_cast<float>(Bits - std::uint32_t(Bits > 0u && Bits <= 0x7f800000u));
}
}

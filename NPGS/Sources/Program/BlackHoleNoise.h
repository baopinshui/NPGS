#pragma once

#include <cstdint>
#include <vector>

namespace Npgs
{
// 周期格点值；双通道供盘和喷流共用，插值曲线仍由 shader 决定。
inline constexpr std::uint32_t BlackHoleNoiseSize = 128;

inline std::vector<std::uint16_t> MakeBlackHoleNoise()
{
    std::vector<std::uint16_t> Values(BlackHoleNoiseSize * BlackHoleNoiseSize * BlackHoleNoiseSize * 2);
    for (std::uint32_t Index = 0; Index < Values.size(); ++Index)
    {
        std::uint32_t Hash = Index + 0x9e3779b9u;
        Hash = (Hash ^ (Hash >> 16)) * 0x7feb352du;
        Hash = (Hash ^ (Hash >> 15)) * 0x846ca68bu;
        Hash ^= Hash >> 16;
        Values[Index] = static_cast<std::uint16_t>(Hash >> 16);
    }
    return Values;
}
} // namespace Npgs

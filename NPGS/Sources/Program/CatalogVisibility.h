#pragma once

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>

namespace Npgs::World
{
// 页面只需要判断是否越过加载阈值；先限幅再定点累加，避免强光相减吞掉别处的暗光。
template <int Columns, int Rows>
class TCatalogVisibility
{
public:
    using FRectangle = std::array<int, 4>;

    void Add(const FRectangle& Bounds, double Brightness, double Threshold)
    {
        if (Bounds[0] >= Bounds[2] || Bounds[1] >= Bounds[3]) return;
        // 每页向上取整最多增加阈值的 2^-40，不会低估加载需求。
        auto Value = Threshold > 0.0
            ? static_cast<std::int64_t>(std::ceil(std::clamp(Brightness / Threshold, 0.0, 1.0) * Scale))
            : Scale;
        _Difference[At(Bounds[0], Bounds[1])] += Value;
        _Difference[At(Bounds[2], Bounds[1])] -= Value;
        _Difference[At(Bounds[0], Bounds[3])] -= Value;
        _Difference[At(Bounds[2], Bounds[3])] += Value;
    }

    void Finish()
    {
        for (int Y = 0; Y < Rows; ++Y)
        {
            std::int64_t Row = 0;
            for (int X = 0; X < Columns; ++X)
            {
                Row += _Difference[At(X, Y)];
                auto Sum = Row + (Y > 0 ? _Difference[At(X, Y - 1)] : 0);
                _Difference[At(X, Y)] = Sum;
                _Coverage[At(X + 1, Y + 1)] = static_cast<std::uint32_t>(Sum >= Scale)
                    + _Coverage[At(X, Y + 1)] + _Coverage[At(X + 1, Y)] - _Coverage[At(X, Y)];
            }
        }
    }

    bool Intersects(const FRectangle& Bounds) const
    {
        auto Count = _Coverage[At(Bounds[2], Bounds[3])] + _Coverage[At(Bounds[0], Bounds[1])]
            - _Coverage[At(Bounds[0], Bounds[3])] - _Coverage[At(Bounds[2], Bounds[1])];
        return Count != 0;
    }

private:
    static constexpr std::int64_t Scale = std::int64_t(1) << 40;
    static constexpr int At(int X, int Y) { return Y * (Columns + 1) + X; }
    std::array<std::int64_t, (Columns + 1) * (Rows + 1)> _Difference{};
    std::array<std::uint32_t, (Columns + 1) * (Rows + 1)> _Coverage{};
};
}

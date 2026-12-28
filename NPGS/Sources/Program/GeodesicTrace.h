#pragma once
// Optional, read-only instrumentation of the numerical worldline.
// No renderer/ImGui/GLM dependencies; callbacks must not mutate the camera.
#include <array>
#include <cstdint>
#include <cmath>

namespace Npgs {
struct FGeodesicTraceEvent
{
    enum class EKind { Reset, ChartChange, AcceptedStep };
    EKind Kind = EKind::AcceptedStep;
    // Position 存子步多项式。快速绕转时先在起点子午面内插值，再绕 Y 轴转过 Azimuth(s)。
    // 固定 r 的曲面和穿盘判定只依赖 x²+z²、y，可直接用转动前的多项式求根。
    std::array<double,4> Azimuth{};
    std::array<std::array<double,4>,4> Position{};
    std::array<double,4> End{};
    double A = 0.0, Q2 = 0.0;
    double StartSign = 1.0, EndSign = 1.0;
    bool StartOutgoing = false, EndOutgoing = false;
    double ParameterStart = 0.0, ParameterEnd = 0.0;
    int CausalSign = -1;
    int UniverseDelta = 0; // accepted substep, NOT the whole frame's total
    std::uint64_t Serial = 0;

    std::array<double,4> PositionPolynomial(double s) const
    {
        std::array<double,4> x{};
        for (int i=0;i<4;++i)
            x[i]=((Position[i][3]*s+Position[i][2])*s+Position[i][1])*s+Position[i][0];
        return x;
    }

    std::array<double,4> At(double s) const
    {
        if (s==1.0) return End;
        auto x=PositionPolynomial(s);
        double angle=((Azimuth[3]*s+Azimuth[2])*s+Azimuth[1])*s;
        if (angle!=0.0)
        {
            double c=std::cos(angle), d=std::sin(angle);
            double z=x[2]*c-x[0]*d;
            x[0]=x[0]*c+x[2]*d;
            x[2]=z;
        }
        return x;
    }
};
} // namespace Npgs

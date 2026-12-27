#pragma once
// Optional, read-only instrumentation of the numerical worldline.
// No renderer/ImGui/GLM dependencies; callbacks must not mutate the camera.
#include <array>
#include <cstdint>

namespace Npgs {
struct FGeodesicTraceEvent
{
    enum class EKind { Reset, ChartChange, AcceptedStep };
    EKind Kind = EKind::AcceptedStep;
    // c[component][power], X(s)=sum c_i*s^i, 0<=s<=1.
    // AcceptedStep: Gauss cubic or explicit-midpoint quadratic position polynomial.
    std::array<std::array<double,4>,4> Position{};
    std::array<double,4> End{};
    double A = 0.0, Q2 = 0.0;
    double StartSign = 1.0, EndSign = 1.0;
    bool StartOutgoing = false, EndOutgoing = false;
    double ParameterStart = 0.0, ParameterEnd = 0.0;
    int CausalSign = -1;
    int UniverseDelta = 0; // accepted substep, NOT the whole frame's total
    std::uint64_t Serial = 0;

    std::array<double,4> At(double s) const
    {
        if (s==1.0) return End;
        std::array<double,4> x{};
        for (int i=0;i<4;++i)
            x[i]=((Position[i][3]*s+Position[i][2])*s+Position[i][1])*s+Position[i][0];
        return x;
    }
};
} // namespace Npgs

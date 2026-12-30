// Units are the initial total mass. Coefficients belong to the joint, since
// histories with equal charge products can have different net charges.
static constexpr int RingIntervals = 8;
static constexpr int RingCurveWords = RingIntervals * 6 * 3;

Conic::FJet RingParameters(const Conic::FJet& Jet, double Time) const
{
    using Conic::FSecond;
    const auto& Orbit = *ConicTrajectory;
    double Span = Orbit.MergerEnd - Orbit.MergerStart;
    FSecond U((Time - Orbit.MergerStart) / Span, 1.0 / Span);
    FSecond Phase = U * U * U * (10.0 + U * (6.0 * U - 15.0));
    // I_u(3,5) transfers the spin earlier as the orbital moment falls.
    // Its derivative is 105 u^2 (1-u)^4. Interpolate charge and capture
    // scale with the same weight to preserve the Kerr-Newman inequality.
    FSecond Transfer = U * U * U * (35.0 + U * (-105.0 + U * (126.0 + U * (-70.0 + 15.0 * U))));
    double FinalMass = SYS.M_fin / SYS.m;
    FSecond Total = 1.0 + (FinalMass - 1.0) * Phase;
    // Each coefficient stores (a1, mass1), (a2, mass2) and (Q1, Q2, scale1, scale2).
    Conic::FJet Result;
    auto Store = [&](int Index, FSecond Value) {
        Result.Position[Index] = Value.X;
        Result.Velocity[Index] = Value.V;
        Result.Acceleration[Index] = Value.A;
    };

    for (int I = 0; I < 2; ++I)
    {
        const auto& Body = I == 0 ? SYS.bh1 : SYS.bh2;
        double Fraction = Body.M / SYS.m;
        // Capture and fade use the full remnant scale, independent of the field weight.
        FSecond RadiusMass = Fraction + (FinalMass - Fraction) * Transfer;
        FSecond Scale(1.0 / Fraction);
        if (!Orbit.PlanarSymmetry)
        {
            auto S = Conic::ReadPath(Jet, 3 + 3 * I);
            double Chi2 = glm::dot(Body.a_star_up, Body.a_star_up);
            if (Chi2 > 0.0)
                Scale = Fraction * Conic::PathRoot(Chi2 / Conic::Dot(S, S));
        }
        for (int Axis = 0; Axis < 3; ++Axis)
        {
            int K = 3 + 3 * I + Axis;
            FSecond Spin(Jet.Position[K], Jet.Velocity[K], Jet.Acceleration[K]);
            FSecond A = Spin * Scale;
            FSecond Parameter = A + (FinalMass * SYS.a_fin_up[Axis] - A) * Transfer;
            Store(4 * I + Axis, Parameter);
        }
        // The two Kerr-Schild weights share the same fractional mass loss.
        Store(4 * I + 3, Fraction * Total);
        double Charge = Body.Q_star * Fraction;
        // The coefficient of Q² must sum to the remnant charge squared at coincidence.
        double FinalCharge = std::sqrt(Fraction) * SYS.Q_fin_star * FinalMass;
        Store(8 + I, Charge + (FinalCharge - Charge) * Transfer);
        Store(10 + I, RadiusMass);
    }
    return Result;
}

void AppendRingCurves(std::vector<glm::vec4>& Data) const
{
    const auto& Orbit = *ConicTrajectory;
    if (!Orbit.MergerContinuation) return;

    auto Sample = [&](double Time) {
        return RingParameters(Orbit.MergerContinuation->Evaluate(Time), Time);
    };

    double Begin = Orbit.MergerStart;
    auto Left = Sample(Begin);
    for (int I = 1; I <= RingIntervals; ++I)
    {
        double End = std::lerp(Orbit.MergerStart, Orbit.MergerEnd, double(I) / RingIntervals);
        auto Right = Sample(End);
        Conic::FSegment Segment(Begin, End, Left, Right);
        for (const auto& C : Segment.Coefficients)
        {
            for (int K = 0; K < 12; K += 4)
                Data.emplace_back(float(C[K]), float(C[K + 1]), float(C[K + 2]), float(C[K + 3]));
        }

        Left = Right;
        Begin = End;
    }
}

#include "WorldSpacetime.h"
#include "BinaryMotion.h"
#include "Engine/Shaders/BlackHole/SingleRadialFade.h"
#include <limits>

#include <algorithm>
#include <cmath>
#include <glm/gtc/matrix_inverse.hpp>

namespace Npgs::World
{
namespace
{
glm::dmat4 Flat()
{
    glm::dmat4 Result(1.0);
    Result[3][3] = -1.0;
    return Result;
}

glm::dvec4 LowerFlat(const glm::dvec4& Value)
{
    return glm::dvec4(glm::dvec3(Value), -Value.w);
}

struct FKerrTerm
{
    glm::dvec3 Center{0.0};
    glm::dvec3 Velocity{0.0};
    glm::dvec3 Spin{0.0};
    double Mass = 0.0;
    double ChargeSquared = 0.0;
    double FadeScale = 1.0;
    glm::dvec3 VelocityRate{0.0}, SpinRate{0.0};
    double MassRate = 0.0, FadeScaleRate = 0.0;
    int Domain = 0;
    bool Separated = false;
    bool Dynamic = false;
    bool Ready = true;
};

// 与 GPU 使用同一空间轨道平滑，避免观者标架和传播场不一致。
void FilterExteriorOrbit(Binary::FBinaryMotion& Binary, glm::dvec4 Event,
                         Binary::FBinaryMotion::Kinematics& State)
{
    if (!Binary.ConicTrajectory) return;
    State = Binary.FilterNumericalMotion(Event, State, Binary.ConicSourceCenter, Binary.ConicSourceVelocity);
}

std::array<FKerrTerm, 2 * MaximumResidentDomains> Motion(const FWorldSceneCpu& P, const glm::dvec4& Event,
                                                       bool FilterOrbit = true, int Domain = 0)
{
    std::array<FKerrTerm, 2 * MaximumResidentDomains> Terms;
    int Count = 0;
    for (int Index = 0; Index < MaximumResidentDomains; ++Index)
    {
        const auto& Object = P.Domains[Index];
        if (!Object.Active || (Domain && Index + 1 != Domain)) continue;
        glm::dvec3 Center = glm::dvec3(Object.Center) + glm::dvec3(Object.CenterLow);
        if (Object.Motion != EDomainMotion::BinaryMember && Object.Motion != EDomainMotion::Binary)
        {
            auto& Term = Terms[Count++];
            double Elapsed = (Event.w - P.FrameTime) + glm::length(glm::dvec3(P.CameraEvent) - Center);
            Term.Center = Center + Elapsed * glm::dvec3(Object.Velocity);
            Term.Velocity = glm::dvec3(Object.Velocity);
            if (Object.Motion == EDomainMotion::Kepler)
            {
                FKeplerOrbit Orbit;
                Orbit.SemiMajorAxis = glm::dvec3(Object.OrbitMajor);
                Orbit.SemiMinorAxis = glm::dvec3(Object.OrbitMinor);
                Orbit.Eccentricity = 1.0 - Object.OrbitMajor.w;
                Orbit.PeriodSeconds = Object.OrbitPhase.y;
                double Mean = Object.OrbitPhase.x + Object.OrbitMinor.w
                    * std::remainder(Elapsed, Object.OrbitPhase.y);
                auto State = Orbit.EvaluateMean(Mean);
                Term.Center = Center + State.Position - Orbit.EvaluateMean(Object.OrbitPhase.x).Position;
                Term.Velocity = State.Velocity;
                double D = glm::length(State.Position) / glm::length(Orbit.SemiMajorAxis);
                Term.VelocityRate = -Object.OrbitMinor.w * Object.OrbitMinor.w / (D * D * D) * State.Position;
            }
            Term.Mass = Object.Mass;
            Term.ChargeSquared = Object.ChargeSquared;
            Term.Spin = glm::dvec3(Object.Spin);
            Term.Domain = Index + 1;
            Term.Separated = Object.Method == 1;
            Term.Ready = P.ObservationReady[Index];
            continue;
        }
        glm::dquat Orientation(Object.Orientation.w, Object.Orientation.x, Object.Orientation.y, Object.Orientation.z);
        Binary::FBinaryMotion Binary(Object.Binary.InitialSeparation, Object.Binary.PrimaryMass,
            glm::conjugate(Orientation) * glm::dvec3(Object.Binary.PrimarySpin),
            glm::conjugate(Orientation) * glm::dvec3(Object.Binary.SecondarySpin), Object.Binary.SecondaryMass,
            Object.Binary.PrimaryCharge, Object.Binary.SecondaryCharge,
            {Object.Binary.ConicParameters.z == 1.0, Object.Binary.ConicParameters.x, Object.Binary.ConicParameters.y},
            P.Histories[Index]);
        Binary.WaitForHistory = false;
        Binary.ObservationMapped = true;
        Binary.ObservationOrigin = glm::conjugate(Orientation) * (glm::dvec3(P.CameraEvent) - Center);
        Binary.ObservationCenter = glm::conjugate(Orientation) * P.ObservationOffsets[Index];
        Binary.HistoryReady = P.ObservationReady[Index];
        auto LocalEvent = glm::dvec4(glm::conjugate(Orientation) * (glm::dvec3(Event) - Center),
            (Event.w - Object.Center.w) - Object.CenterLow.w);
        auto State = Binary.GetLienardWiechertKinematics(LocalEvent);
        if (Object.Motion == EDomainMotion::Binary
            && FilterOrbit && Object.Binary.OrbitFilter != 0.0)
            FilterExteriorOrbit(Binary, LocalEvent, State);
        for (int Member = 1; Member <= 2; ++Member)
        {
            if (Object.Motion == EDomainMotion::BinaryMember && Object.Member != Member) continue;
            auto& Term = Terms[Count++];
            Term.Center = Center + Orientation * (Member == 1 ? State.X1_up : State.X2_up);
            Term.Velocity = Orientation * (Member == 1 ? State.V1_up : State.V2_up);
            Term.Spin = Orientation * (Member == 1 ? State.a1_up : State.a2_up);
            Term.Mass = Member == 1 ? State.M1 : State.M2;
            double Charge = Member == 1 ? State.Q1 : State.Q2;
            Term.ChargeSquared = Charge * Charge;
            Term.FadeScale = State.InteractionMass[Member - 1] / Term.Mass;
            Term.Domain = Index + 1;
            Term.Dynamic = true;
            Term.Ready = Binary.HistoryReady;
        }
    }
    return Terms;
}

struct FKerrDyad
{
    glm::dvec4 L{0.0};
    double F = 0.0;
};

// 成像只需 KS 项本身。度规求值额外累加逆度规、导数和电磁场，二者共用推迟位置与淡出。
bool EvaluateKerrTerm(const FKerrTerm& Term, const glm::dvec3& Position, double FadeRadiusRs,
                      FKerrDyad& Dyad, FWorldMetric* Target = nullptr, bool CompleteDerivatives = false,
                      glm::dmat4* Field = nullptr, glm::dvec2 Charges = glm::dvec2(0.0))
{
    if (!(Term.Mass > 0.0))
    {
        return false;
    }
    double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Term.Velocity, Term.Velocity));
    double BoostK = Gamma * Gamma / (Gamma + 1.0);
    glm::dmat3 SpatialBoost = glm::dmat3(1.0) + BoostK * glm::outerProduct(Term.Velocity, Term.Velocity);
    glm::dvec3 Local = SpatialBoost * (Position - Term.Center);
    double Radius = glm::length(Local);
    double FadeArgument = std::clamp(1.0 - (Radius / (2.0 * Term.Mass * Term.FadeScale) - 100.0) / (std::max(FadeRadiusRs, 501.0) - 100.0), 0.0, 1.0);
    double Fade = FadeArgument * FadeArgument * (3.0 - 2.0 * FadeArgument);

    double Position2 = glm::dot(Local, Local);
    double Spin2 = glm::dot(Term.Spin, Term.Spin);
    double Axial = glm::dot(Term.Spin, Local);
    double HalfB = 0.5 * (Position2 - Spin2);
    double Root = std::sqrt(HalfB * HalfB + Axial * Axial);
    double R2 = HalfB >= 0.0 ? HalfB + Root : Axial * Axial / std::max(Root - HalfB, 1e-30);
    double R = std::sqrt(std::max(R2, 1e-24 * Term.Mass * Term.Mass));
    R2 = R * R;
    glm::dvec2 RadialFade(0.0);
    if (Term.Separated)
    {
        RadialFade = SingleRadialFade(R / (2.0 * Term.Mass), std::max(FadeRadiusRs, 501.0));
        Fade = RadialFade.x;
    }
    if (Fade == 0.0) return false;
    double Sigma = R2 + Axial * Axial / R2;
    double D = R2 + Spin2;
    double Numerator = 2.0 * Term.Mass * R - Term.ChargeSquared;
    double F = Numerator * Fade / Sigma;
    glm::dvec3 Null = (R * Local + glm::cross(Term.Spin, Local) + Term.Spin * (Axial / R)) / D;
    glm::dvec4 L(SpatialBoost * Null + Gamma * Term.Velocity, Gamma * (1.0 + glm::dot(Term.Velocity, Null)));
    Dyad = {L, F};
    if (!Target) return true;

    auto& Metric = *Target;
    Metric.Domain = Term.Domain;
    Metric.Inverse -= F * glm::outerProduct(L, L);
    double Height = Spin2 > 0.0 ? Axial / std::sqrt(Spin2) : 0.0;
    double Cylindrical = std::sqrt(std::max(0.0, Position2 - Height * Height));
    double Ring = std::hypot(Cylindrical - std::sqrt(Spin2), Height);
    Metric.NearestRing = std::min(Metric.NearestRing, Ring);

    if (CompleteDerivatives)
    {
        bool Electromagnetic = Field && Charges != glm::dvec2(0.0);
        glm::dmat4 PotentialDerivative;
        // 测地观者需要当前度规的完整导数，包括淡出和场源演化；光线核的冻结近似另留原路径。
        for (int Axis = 0; Axis < 4; ++Axis)
        {
            bool Time = Axis == 3;
            glm::dvec3 DV = Time ? Term.VelocityRate : glm::dvec3(0.0);
            glm::dvec3 DS = Time ? Term.SpinRate : glm::dvec3(0.0);
            double DM = Time ? Term.MassRate : 0.0;
            double DScale = Time ? Term.FadeScaleRate : 0.0;
            double DGamma = Gamma * Gamma * Gamma * glm::dot(Term.Velocity, DV);
            double DK = Gamma * (Gamma + 2.0) / ((Gamma + 1.0) * (Gamma + 1.0)) * DGamma;
            glm::dmat3 DB = DK * glm::outerProduct(Term.Velocity, Term.Velocity)
                + BoostK * (glm::outerProduct(DV, Term.Velocity) + glm::outerProduct(Term.Velocity, DV));
            glm::dvec3 DX = Time ? DB * (Position - Term.Center) - SpatialBoost * Term.Velocity
                                 : SpatialBoost[Axis];
            double DSpin2 = 2.0 * glm::dot(Term.Spin, DS);
            double DAxial = glm::dot(DS, Local) + glm::dot(Term.Spin, DX);
            double DHalfB = glm::dot(Local, DX) - 0.5 * DSpin2;
            double DR2 = (R2 * DHalfB + Axial * DAxial) / std::max(Root, 1e-30);
            double DR = 0.5 * DR2 / R;
            double DSigma = DR2 + 2.0 * Axial * DAxial / R2 - Axial * Axial * DR2 / (R2 * R2);
            double DRadius = glm::dot(Local, DX) / std::max(Radius, 1e-30);
            double DFraction = (-DRadius + Radius * (DM / Term.Mass + DScale / Term.FadeScale))
                / (2.0 * Term.Mass * Term.FadeScale * (std::max(FadeRadiusRs, 501.0) - 100.0));
            double DFade = Term.Separated
                ? RadialFade.y * (DR - R * DM / Term.Mass) / (2.0 * Term.Mass)
                : 6.0 * FadeArgument * (1.0 - FadeArgument) * DFraction;
            double DF = (2.0 * (DM * R + Term.Mass * DR) * Fade + Numerator * DFade) / Sigma
                - F * DSigma / Sigma;
            glm::dvec3 DN = (DR * Local + R * DX + glm::cross(DS, Local) + glm::cross(Term.Spin, DX)
                + DS * (Axial / R) + Term.Spin * (DAxial / R - Axial * DR / R2)
                - Null * (DR2 + DSpin2)) / D;
            glm::dvec4 DL(DB * Null + SpatialBoost * DN + DGamma * Term.Velocity + Gamma * DV,
                DGamma * (1.0 + glm::dot(Term.Velocity, Null))
                + Gamma * (glm::dot(DV, Null) + glm::dot(Term.Velocity, DN)));
            Metric.InverseDerivative[Axis] -= DF * glm::outerProduct(L, L)
                + F * (glm::outerProduct(DL, L) + glm::outerProduct(L, DL));
            if (Electromagnetic)
            {
                // 外向 Kerr-Schild 图，单位电荷 A_μ = (r fade / Σ) l_μ，静态时 A_t = -1/r。
                double Potential = R * Fade / Sigma;
                double DP = (DR * Fade + R * DFade - Potential * DSigma) / Sigma;
                PotentialDerivative[Axis] = LowerFlat(DP * L + Potential * DL);
            }
        }
        if (Electromagnetic)
        {
            glm::dmat4 Electric = glm::transpose(PotentialDerivative) - PotentialDerivative;
            *Field += Charges.x * Electric;
            if (Charges.y != 0.0)
            {
                // 单项 Kerr-Schild 的 det(g) = -1。沿用相机 xyz,ct 顺序的 Hodge 对偶。
                auto Inverse = Flat() - F * glm::outerProduct(L, L);
                auto Raised = Inverse * Electric * Inverse;
                glm::dmat4 Dual(0.0);
                Dual[1][0] =  Raised[3][2];
                Dual[2][0] = -Raised[3][1];
                Dual[3][0] =  Raised[2][1];
                Dual[2][1] =  Raised[3][0];
                Dual[3][1] = -Raised[2][0];
                Dual[3][2] =  Raised[1][0];
                *Field += Charges.y * (Dual - glm::transpose(Dual));
            }
        }
        return true;
    }

    glm::dvec3 GradR = (R2 * Local + Axial * Term.Spin) / (Sigma * R);
    glm::dvec3 GradSigma = 2.0 * ((Position2 - Spin2) * Local + 2.0 * Axial * Term.Spin) / Sigma;
    glm::dvec3 GradF = (2.0 * Term.Mass * Fade * GradR - F * GradSigma) / Sigma;
    glm::dmat3 GradNull(0.0);
    for (int Axis = 0; Axis < 3; ++Axis)
    {
        glm::dvec3 Unit(0.0);
        Unit[Axis] = 1.0;
        glm::dvec3 Numerator = GradR[Axis] * Local + R * Unit + glm::cross(Term.Spin, Unit)
            + (Term.Spin / R2) * (Term.Spin[Axis] * R - Axial * GradR[Axis]);
        GradNull[Axis] = (Numerator - Null * (2.0 * R * GradR[Axis])) / D;
    }
    GradF = SpatialBoost * GradF;
    GradNull *= SpatialBoost;
    for (int Axis = 0; Axis < 4; ++Axis)
    {
        double DF = Axis < 3 ? GradF[Axis] : -glm::dot(Term.Velocity, GradF);
        glm::dvec3 DN = Axis < 3 ? GradNull[Axis] : -(GradNull * Term.Velocity);
        glm::dvec4 DL(SpatialBoost * DN, Gamma * glm::dot(Term.Velocity, DN));
        // 与光线核一致：淡出冻结于一步，时间导数采用局部平动绝热近似。
        Metric.InverseDerivative[Axis] -= DF * glm::outerProduct(L, L)
            + F * (glm::outerProduct(DL, L) + glm::outerProduct(L, DL));
    }
    return true;
}

glm::dvec4 Connection(const FWorldMetric& Metric, const glm::dvec4& U, const glm::dvec4& V)
{
    glm::dvec4 UDown = Metric.Covariant * U;
    glm::dvec4 VDown = Metric.Covariant * V;
    glm::dvec4 First(0.0);
    glm::dvec4 Second(0.0);
    glm::dvec4 Last(0.0);
    for (int Axis = 0; Axis < 4; ++Axis)
    {
        First += U[Axis] * Metric.InverseDerivative[Axis] * VDown;
        Second += V[Axis] * Metric.InverseDerivative[Axis] * UDown;
        Last[Axis] = glm::dot(UDown, Metric.InverseDerivative[Axis] * VDown);
    }
    return 0.5 * (First + Second - Metric.Inverse * Last);
}

bool NormalizeFrame(glm::dmat4& Frame, const FWorldMetric& Metric, int CausalSign)
{
    for (int Axis = 0; Axis < 4; ++Axis)
    {
        for (int Previous = 0; Previous < Axis; ++Previous)
        {
            double Sign = Previous == 0 ? CausalSign : (Previous == 3 ? -CausalSign : 1);
            Frame[Axis] -= Sign * glm::dot(Frame[Previous], Metric.Covariant * Frame[Axis]) * Frame[Previous];
        }
        double Sign = Axis == 0 ? CausalSign : (Axis == 3 ? -CausalSign : 1);
        double Norm = glm::dot(Frame[Axis], Metric.Covariant * Frame[Axis]);
        if (!(Sign * Norm > 0.0) || !std::isfinite(Norm))
        {
            return false;
        }
        Frame[Axis] /= std::sqrt(Sign * Norm);
    }
    return true;
}

bool FiniteFrame(const glm::dmat4& Frame)
{
    for (int Column = 0; Column < 4; ++Column)
    {
        for (int Row = 0; Row < 4; ++Row)
        {
            if (!std::isfinite(Frame[Column][Row])) return false;
        }
    }
    return true;
}

bool OpticalComponents(const glm::dmat4& Anchor, const glm::dvec4& Direction,
                       double Time, const glm::dvec3& Space, FWorldObserver& Observer,
                       glm::dmat3* SpatialBasis)
{
    double Length = glm::length(Space);
    double Magnitude = std::max(std::abs(Time), Length);
    if (!(Magnitude > 0.0) || !std::isfinite(Magnitude)) return false;
    glm::dvec3 N = Length > 0.0 ? Space / Length : glm::dvec3(0, 0, 1);
    glm::dvec3 X(1, 0, 0), Y(0, 1, 0);
    if (SpatialBasis && N.z < 0.0)
    {
        // 南半球从 -Z 构造横轴，避免接近反向速度时 1+N.z 的相消。
        double Denominator = 1.0 - N.z;
        X = glm::dvec3(1.0 - N.x * N.x / Denominator, -N.x * N.y / Denominator, N.x);
        Y = glm::dvec3(N.x * N.y / Denominator, -1.0 + N.y * N.y / Denominator, -N.y);
    }
    else if (N.z > -1.0 + 1e-12)
    {
        // 从继承的纵轴到新方向的最小空间转动，仅用于首次构造或因果接续。
        glm::dvec3 Cross(-N.y, N.x, 0.0);
        X += glm::cross(Cross, X) + glm::cross(Cross, glm::cross(Cross, X)) / (1.0 + N.z);
        Y += glm::cross(Cross, Y) + glm::cross(Cross, glm::cross(Cross, Y)) / (1.0 + N.z);
    }
    else
    {
        Y = -Y;
    }
    auto Spatial = [&](const glm::dvec3& V) { return V.x * Anchor[1] + V.y * Anchor[2] + V.z * Anchor[3]; };
    double Norm = (Length - std::abs(Time)) * (Length + std::abs(Time));
    if (SpatialBasis && std::abs(Length - std::abs(Time)) <= 8.0 * std::numeric_limits<double>::epsilon() * Magnitude)
    {
        Norm = 0.0;
        Observer.CausalSign = -1;
    }
    Observer.OpticalScale = std::sqrt(std::abs(Norm)) / Magnitude;
    if (Norm != 0.0) Observer.CausalSign = Norm < 0.0 ? -1 : 1;
    Observer.Frame[0] = Direction / Magnitude;
    Observer.Frame[1] = Observer.OpticalScale * Spatial(X);
    Observer.Frame[2] = Observer.OpticalScale * Spatial(Y);
    Observer.Frame[3] = (Length * Anchor[0] + Time * Spatial(N)) / Magnitude;
    Observer.Carrier = Anchor;
    Observer.HasCarrier = true;
    if (SpatialBasis) *SpatialBasis = glm::dmat3(X, Y, N);
    return FiniteFrame(Observer.Frame);
}

bool FiniteOpticalFrame(const FWorldMetric& Metric, const glm::dmat4& Anchor,
                        const glm::dvec4& Direction, FWorldObserver& Observer,
                        glm::dmat3* SpatialBasis = nullptr)
{
    glm::dvec4 Down = Metric.Covariant * Direction;
    double Time = -glm::dot(Anchor[0], Down);
    glm::dvec3 Space(glm::dot(Anchor[1], Down), glm::dot(Anchor[2], Down), glm::dot(Anchor[3], Down));
    return OpticalComponents(Anchor, Direction, Time, Space, Observer, SpatialBasis);
}

glm::dmat4 ParallelDerivative(const FWorldMetric& Metric, const glm::dvec4& Tangent,
                              const glm::dmat4& Frame)
{
    glm::dmat4 Result(0.0);
    for (int Axis = 0; Axis < 4; ++Axis) Result[Axis] = Connection(Metric, Tangent, Frame[Axis]);
    return Result;
}

glm::dmat4 ParallelStep(const FWorldMetric& Start, const FWorldMetric& Middle, const FWorldMetric& End,
                       const glm::dvec4& Displacement, const glm::dmat4& Frame)
{
    glm::dmat4 K1 = ParallelDerivative(Start, Displacement, Frame);
    glm::dmat4 K2 = ParallelDerivative(Middle, Displacement, Frame + 0.5 * K1);
    glm::dmat4 K3 = ParallelDerivative(Middle, Displacement, Frame + 0.5 * K2);
    glm::dmat4 K4 = ParallelDerivative(End, Displacement, Frame + K3);
    return Frame + (K1 + 2.0 * K2 + 2.0 * K3 + K4) / 6.0;
}

double FlatTransportFraction(const FWorldSceneCpu& P, const glm::dvec4& Event, const glm::dvec4& Delta)
{
    // 双洞推迟解依赖空间事件，不能按等时单洞的固定中心处理。
    for (const auto& Object : P.Domains)
        if (Object.Active && (Object.Motion == EDomainMotion::Binary
            || Object.Motion == EDomainMotion::BinaryMember)) return 0.0;
    double Fraction = 1.0;
    auto IncludeSphere = [&](const glm::dvec3& Offset, const glm::dvec3& Displacement, double Radius) {
        if (!(Radius > 0.0)) return;
        double Length = glm::length(Displacement);
        double Distance = glm::length(Offset);
        if (Distance <= Radius) { Fraction = 0.0; return; }
        if (!(Length > 0.0)) return;
        auto Direction = Displacement / Length;
        double Along = -glm::dot(Offset, Direction);
        if (Along <= 0.0) return;
        double Impact = glm::length(glm::cross(Offset, Direction));
        if (Impact >= Radius) return;
        double HalfChord = std::sqrt((Radius - Impact) * (Radius + Impact));
        // 留在包围界外；下一步用既有输运穿过边缘，避免舍入越过非零联络。
        double Entry = std::max(0.0, Along - HalfChord - 1e-9 * Radius);
        Fraction = std::min(Fraction, Entry / Length);
    };
    auto IncludeSingle = [&](const glm::dvec3& Center, const glm::dvec3& Velocity,
                             double Mass, double Spin, bool Separated) {
        if (!(Mass > 0.0)) return;
        double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Velocity, Velocity));
        auto Boost = [&](const glm::dvec3& Value) {
            return Value + Gamma * Gamma / (Gamma + 1.0) * glm::dot(Velocity, Value) * Velocity;
        };
        double Radius = 2.0 * std::max(P.FadeRadiusRs, 501.0) * Mass;
        if (Separated) Radius = std::hypot(Radius, Spin);
        IncludeSphere(Boost(glm::dvec3(Event) - Center),
            Boost(glm::dvec3(Delta) - Delta.w * Velocity), Radius);
    };
    for (const auto& Term : Motion(P, Event))
    {
        if (!(Term.Mass > 0.0)) continue;
        const auto& Object = P.Domains[Term.Domain - 1];
        if (Object.Motion == EDomainMotion::Kepler && Delta.w != 0.0)
        {
            double Radius = 2.0 * std::max(P.FadeRadiusRs, 501.0) * Term.Mass;
            if (Term.Separated) Radius = std::hypot(Radius, glm::length(Term.Spin));
            double Eccentricity = 1.0 - Object.OrbitMajor.w;
            double MaximumSpeed = glm::length(glm::dvec3(Object.OrbitMajor)) * std::abs(Object.OrbitMinor.w)
                * std::sqrt((1.0 + Eccentricity) / (1.0 - Eccentricity));
            // 单洞共动球在等世界时切片上的支撑不超过 Radius。
            // 用轨道近日点最大速度界定整段的相对闭合距离，不把整条轨道当成引力区。
            double Clearance = std::max(0.0, glm::length(glm::dvec3(Event) - Term.Center) - Radius);
            double Closing = glm::length(glm::dvec3(Delta)) + std::abs(Delta.w) * MaximumSpeed;
            if (Closing > 0.0) Fraction = std::min(Fraction, Clearance / Closing);
        }
        else
        {
            // 等时导航中 Kepler 的位置和 boost 都不随空间路径改变，可精确求平直段。
            IncludeSingle(Term.Center, Term.Velocity, Term.Mass, glm::length(Term.Spin), Term.Separated);
        }
    }
    return Fraction;
}
}

FWorldSceneCpu MakeCpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds,
    const glm::dvec3& SpatialOriginMeters)
{
    const auto& P = Scene.GetParameters();
    auto Snapshot = Scene.Evaluate(FrameTimeSeconds, FrameTimeSeconds);
    FWorldSceneCpu Result;
    // 系统历史由 FrameTimeSeconds 选择；本帧事件标签绑定到观者自己的坐标时间。
    Result.FrameTime = (Camera.Event.TimeSeconds - P.EpochSeconds) / Scene.TimeUnitSeconds();
    Result.CatalogTimeScale = 1.0 / Scene.TimeUnitSeconds();
    Result.CameraFrame = glm::dmat4(Camera.Frame);
    Result.CameraEnergyScale = Camera.OpticalScale;
    Result.CameraRayBasis = Camera.RayBasis;
    Result.CameraRayRotation = Camera.RayRotation;
    Result.CameraRayBoost = Camera.RayBoost;
    Result.CameraEvent = glm::dvec4((Camera.Event.PositionMeters - SpatialOriginMeters) / P.HoleRadiusMeters,
        (Camera.Event.TimeSeconds - P.EpochSeconds) / Scene.TimeUnitSeconds());
    Result.FadeRadiusRs = P.FadeRadiusRs;
    Result.BinaryOrbitFilter = Scene.FilterBinaryOrbit ? 1.0 : 0.0;
    Result.CausalSign = Camera.CausalSign;
    if (Scene.ActiveBlackHole() != NoObject || P.SingleOnly)
        Result.BackgroundBrightness = 0.0;
    int Slot = 0;
    for (const auto& Source : Snapshot.Objects)
    {
        if (Source.Kind != EObjectKind::SingleBlackHole && Source.Kind != EObjectKind::BinaryBlackHole) continue;
        if (Slot == MaximumResidentDomains) throw std::length_error("Resident gravity object capacity exceeded");
        Result.Histories[Slot] = Source.History;
        Result.ObservationOffsets[Slot] = Source.ObservationOffsetMeters / P.HoleRadiusMeters;
        Result.ObservationReady[Slot] = Source.ObservationReady;
        auto& Object = Result.Domains[Slot++];
        double Scale = Source.CoordinateUnitMeters / P.HoleRadiusMeters;
        Object.Active = 1;
        Object.Reserved = int(Source.Id);
        if (const auto* Catalog = Scene.Catalog())
            if (const auto* Star = Catalog->Find(Source.Id))
                Result.CatalogSources[Slot - 1] = std::uint32_t(Star - Catalog->Stars().data());
        Object.Mass = Source.Mass * Scale;
        Object.Spin = glm::dvec4(Source.Spin * Scale, 0.0);
        Object.ChargeSquared = Source.ChargeSquared() * Scale * Scale;
        if (!Source.BinaryMember && Source.Kind == EObjectKind::SingleBlackHole)
            Result.FieldCharges[Slot - 1] = glm::dvec2(Source.Charge, Source.MagneticCharge) * Scale;
        Object.Method = Source.Method;
        Object.Content = Source.Content;
        Object.Orientation = glm::dvec4(Source.WorldFromLocal.x, Source.WorldFromLocal.y,
            Source.WorldFromLocal.z, Source.WorldFromLocal.w);
        Object.Center = glm::dvec4((Source.Motion.PositionMeters - SpatialOriginMeters) / P.HoleRadiusMeters, 0.0);
        Object.Velocity = glm::dvec4(Source.Motion.VelocityMetersPerSecond / SpeedOfLight, 0.0);
        if (Source.Kind == EObjectKind::BinaryBlackHole || Source.BinaryMember)
        {
            Object.Center = glm::dvec4((Source.SystemCenterMeters - SpatialOriginMeters) / P.HoleRadiusMeters,
                Result.FrameTime - Source.ObservationTimeSeconds / Scene.TimeUnitSeconds());
            Object.Velocity = glm::dvec4(0.0);
            Object.Motion = Source.BinaryMember ? EDomainMotion::BinaryMember : EDomainMotion::Binary;
            Object.Member = Source.Member;
            const auto& Data = Source.Binary;
            Object.Binary.ConicParameters = glm::dvec4(Data.Conic.Energy, Data.Conic.AngularMomentum, Data.Conic.Enabled ? 1.0 : 0.0, 0.0);
            Object.Binary.PrimaryMass = Data.PrimaryMass * Scale;
            Object.Binary.SecondaryMass = Data.SecondaryMass * Scale;
            Object.Binary.PrimarySpin = glm::dvec4(Source.WorldFromLocal * Data.PrimarySpin * Scale, 0.0);
            Object.Binary.SecondarySpin = glm::dvec4(Source.WorldFromLocal * Data.SecondarySpin * Scale, 0.0);
            Object.Binary.InitialSeparation = Data.Separation * Scale;
            Object.Binary.PrimaryCharge = Data.PrimaryCharge;
            Object.Binary.SecondaryCharge = Data.SecondaryCharge;
            Object.Binary.RemnantMass = Object.Mass;
            Object.Binary.OrbitFilter = Scene.FilterBinaryOrbit ? 1.0 : 0.0;
            Object.Binary.CatalogJoint = Scene.Catalog() ? Scene.Catalog()->JointSlot(Source.Id) : ~0u;
        }
        else if (Source.MotionSource != NoObject)
        {
            FKeplerOrbit Orbit;
            if (Scene.Catalog()->MotionOrbit(Source.MotionSource, Orbit, FrameTimeSeconds))
            {
                Object.Motion = EDomainMotion::Kepler;
                Object.OrbitMajor = glm::dvec4(Orbit.SemiMajorAxis / P.HoleRadiusMeters, 1.0 - Orbit.Eccentricity);
                Object.OrbitMinor = glm::dvec4(Orbit.SemiMinorAxis / P.HoleRadiusMeters,
                    OrbitTau / Orbit.PeriodSeconds * Scene.TimeUnitSeconds());
                double E = KeplerEccentricAnomaly(Orbit.MeanAtEpoch, Orbit.Eccentricity);
                Object.OrbitPhase = glm::dvec4(Orbit.MeanAtEpoch, Orbit.PeriodSeconds / Scene.TimeUnitSeconds(), std::sin(E), std::cos(E));
            }
        }
    }
    Result.CameraDomain = LocateWorldDomain(Result, Result.CameraEvent);
    return Result;
}

FWorldSceneCpu MakeCpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds)
{
    return MakeCpuScene(Scene, Camera, FrameTimeSeconds, Scene.GetParameters().OriginMeters);
}

void SetMaterialTime(FWorldSceneGpu& Parameters, double Seconds)
{
    Parameters.MaterialSecondsHigh = float(Seconds);
    Parameters.MaterialSecondsLow = float(Seconds - double(Parameters.MaterialSecondsHigh));
}

void PrepareBinaryReference(TWorldDomain<float>& Object, const TWorldDomain<double>& Source,
                            double ReferenceTime, const FConicHistory& History)
{
    const auto& Data = Source.Binary;
    glm::dquat Orientation(Source.Orientation.w, Source.Orientation.x,
        Source.Orientation.y, Source.Orientation.z);
    Binary::FBinaryMotion Motion(Data.InitialSeparation, Data.PrimaryMass,
        glm::conjugate(Orientation) * glm::dvec3(Data.PrimarySpin),
        glm::conjugate(Orientation) * glm::dvec3(Data.SecondarySpin),
        Data.SecondaryMass, Data.PrimaryCharge, Data.SecondaryCharge,
        {Data.ConicParameters.z == 1.0, Data.ConicParameters.x, Data.ConicParameters.y}, History);
    double Time = (ReferenceTime - Source.Center.w) - Source.CenterLow.w;
    if (Motion.ConicTrajectory)
    {
        // 参数适配只读已发布元数据，历史范围由公共目录请求与光路反馈负责。
        Motion.ConicTrajectory->CollectExtension(false);
        Motion.RefreshConicRemnant();
    }
    Motion.PrepareReferenceClock(Object.Binary, Time);
}

FWorldSceneGpu MakeGpuScene(const FWorldScene& Scene, const FWorldObserver& Camera, double FrameTimeSeconds)
{
    // 直接在相机附近求差，不能先绕到远处的静态目录中心再消去公共大数。
    auto Parameters = MakeCpuScene(Scene, Camera, FrameTimeSeconds, Camera.Event.PositionMeters);
    auto Result = SceneParameterCast<float>(Parameters);
    // 所有对象共用本帧相机空间原点；CPU 连续坐标图不变，世界轴不旋转。
    // GPU 的事件标签从零开始；绝对世界时刻和观者累计时钟不进入光线缓存。
    Result.CameraEvent = glm::vec4(0.0f);
    Result.FrameTime = 0.0f;
    for (int Index = 0; Index < MaximumResidentDomains; ++Index)
    {
        const auto& Source = Parameters.Domains[Index];
        auto Center = Source.Center;
        Center -= Parameters.CameraEvent;
        Center += Source.CenterLow;
        auto& Object = Result.Domains[Index];
        Object.Center = glm::vec4(Center);
        Object.CenterLow = glm::vec4(Center - glm::dvec4(Object.Center));
        if (Source.Motion == EDomainMotion::Binary || Source.Motion == EDomainMotion::BinaryMember)
            PrepareBinaryReference(Object, Source, Parameters.CameraEvent.w, Parameters.Histories[Index]);
    }
    SetMaterialTime(Result, FrameTimeSeconds - Scene.GetParameters().EpochSeconds);
    return Result;
}

FWorldMetric EvaluateWorldMetric(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                                 bool CompleteDerivatives, bool ApproximateBinary, glm::dmat4* Field)
{
    if (Field) *Field = glm::dmat4(0.0);
    FWorldMetric Result;
    Result.Inverse = Flat();
    for (auto& Derivative : Result.InverseDerivative)
    {
        Derivative = glm::dmat4(0.0);
    }
    for (const FKerrTerm& Term : Motion(Parameters, Event))
    {
        Result.Ready = Result.Ready && Term.Ready;
        FKerrDyad Dyad;
        bool Active = EvaluateKerrTerm(Term, glm::dvec3(Event), Parameters.FadeRadiusRs, Dyad, &Result,
                Term.Separated || ((CompleteDerivatives || Field) && !Term.Dynamic), Field,
                Field && Term.Domain > 0 ? Parameters.FieldCharges[Term.Domain - 1] : glm::dvec2(0.0));
        if (Active && Term.Dynamic)
        {
            const auto& Binary = Parameters.Domains[Term.Domain - 1].Binary;
            double Step = 0.01 * (Binary.PrimaryMass + Binary.SecondaryMass);
            Result.DynamicStep = Result.DynamicField ? std::min(Result.DynamicStep, Step) : Step;
            Result.DynamicField = true;
        }
    }
    // 双洞淡出为零处导数也为零；保留独立单洞的解析导数，避免对无贡献场做差分。
    if (CompleteDerivatives && Result.DynamicField && Result.Ready && !ApproximateBinary)
    {
        // 推迟解依赖完整事件，包括空间方向；测地相机对同一场取四阶中心差分。
        // 光线仍保留原作的冻结淡出/局部平动导数，不把它冒充完整联络。
        for (int Axis = 0; Axis < 4; ++Axis)
        {
            double Step = 2e-4 * std::max(1.0, std::min(Result.NearestRing, 100.0));
            glm::dvec4 Delta(0.0);
            Delta[Axis] = Step;
            auto Plus = EvaluateWorldMetric(Parameters, Event + Delta, false);
            auto Minus = EvaluateWorldMetric(Parameters, Event - Delta, false);
            auto Plus2 = EvaluateWorldMetric(Parameters, Event + 2.0 * Delta, false);
            auto Minus2 = EvaluateWorldMetric(Parameters, Event - 2.0 * Delta, false);
            Result.Ready = Result.Ready && Plus.Ready && Minus.Ready && Plus2.Ready && Minus2.Ready;
            Result.InverseDerivative[Axis] = (8.0 * (Plus.Inverse - Minus.Inverse)
                - (Plus2.Inverse - Minus2.Inverse)) / (12.0 * Step);
        }
    }
    double Determinant = glm::determinant(Result.Inverse);
    Result.Valid = std::isfinite(Determinant) && Determinant < 0.0;
    Result.Covariant = Result.Valid ? glm::inverse(Result.Inverse) : Flat();
    return Result;
}

double EvaluateWorldDomainClearance(const FWorldSceneCpu& Parameters, const glm::dvec4& Event, int Domain)
{
    const auto& Object = Parameters.Domains[Domain - 1];
    if (!Object.Active) return std::numeric_limits<double>::infinity();
    auto Terms = Motion(Parameters, Event, false);
    glm::dvec3 Center = glm::dvec3(Object.Center) + glm::dvec3(Object.CenterLow);
    double Extent = 0.0;
    for (const auto& Term : Terms)
    {
        if (Term.Domain != Domain) continue;
        double Radius = (2.0 * std::max(Parameters.FadeRadiusRs, 501.0)) * Term.Mass * Term.FadeScale;
        if (Object.Motion == EDomainMotion::Binary)
        {
            Extent = std::max(Extent, glm::length(Term.Center - Center) + Radius);
            continue;
        }
        double Gamma = 1.0 / std::sqrt(1.0 - glm::dot(Term.Velocity, Term.Velocity));
        glm::dvec3 Offset = glm::dvec3(Event) - Term.Center;
        glm::dvec3 Local = Offset + Gamma * Gamma / (Gamma + 1.0)
            * glm::dot(Term.Velocity, Offset) * Term.Velocity;
        if (Term.Separated) Radius = std::hypot(Radius, glm::length(Term.Spin));
        return glm::length(Local) - Radius;
    }
    return glm::length(glm::dvec3(Event) - Center) - 1.5 * Extent;
}

int LocateWorldDomain(const FWorldSceneCpu& Parameters, const glm::dvec4& Event)
{
    for (int Index = 0; Index < MaximumResidentDomains; ++Index)
        if (Parameters.Domains[Index].Active && EvaluateWorldDomainClearance(Parameters, Event, Index + 1) < 0.0)
            return Index + 1;
    return 0;
}

namespace
{
bool BuildWorldSeedFrame(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                        const glm::dvec4& Velocity, FWorldObserver& Observer,
                        const glm::dmat3& SpatialSeeds, const FInertialTransform& SeedChart)
{
    Observer.RayBoost = glm::dvec4(0.0);
    FWorldMetric Metric = EvaluateWorldMetric(Parameters, Event);
    Observer.Ready = Metric.Ready;
    if (!Metric.Valid)
    {
        return false;
    }
    glm::dmat4 Frame;
    Frame[0] = Velocity;
    for (int Axis = 0; Axis < 3; ++Axis)
        Frame[Axis + 1] = SeedChart.ToWorldMomentum(glm::dvec4(SpatialSeeds[Axis], 0.0));
    auto WorldComponents = [&](const glm::dmat4& SeedFrame) {
        // E * B^T：镜头方向先在种子所属坐标系的 B 上分解，再用世界物理基 E 合成。
        glm::dmat4 Result = SeedFrame;
        for (int Axis = 0; Axis < 3; ++Axis)
        {
            Result[Axis + 1] = SpatialSeeds[0][Axis] * SeedFrame[1]
                + SpatialSeeds[1][Axis] * SeedFrame[2] + SpatialSeeds[2][Axis] * SeedFrame[3];
        }
        return Result;
    };
    double Norm = glm::dot(Velocity, Metric.Covariant * Velocity);
    if (Norm < -1e-8 * glm::dot(Velocity, Velocity) && NormalizeFrame(Frame, Metric, -1))
    {
        Observer.Frame = WorldComponents(Frame);
        Observer.CausalSign = -1;
        Observer.OpticalScale = 1.0;
        Observer.Carrier = Observer.Frame;
        Observer.HasCarrier = true;
        return true;
    }
    // 类空/类光指定方向沿用有限光学表示，载体也按调用者指定的种子顺序构造。
    if (!(Metric.Inverse[3][3] < 0.0)) return false;
    Frame[0] = -Metric.Inverse[3] / std::sqrt(-Metric.Inverse[3][3]);
    for (int Axis = 0; Axis < 3; ++Axis)
        Frame[Axis + 1] = SeedChart.ToWorldMomentum(glm::dvec4(SpatialSeeds[Axis], 0.0));
    return NormalizeFrame(Frame, Metric, -1)
        && FiniteOpticalFrame(Metric, WorldComponents(Frame), Velocity, Observer);
}
}

bool BuildWorldObserver(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                        const glm::dvec4& Velocity, FWorldObserver& Observer, const glm::dmat3& SpatialSeeds)
{
    return BuildWorldSeedFrame(Parameters, Event, Velocity, Observer, SpatialSeeds, FInertialTransform{});
}

bool BuildWorldOrbitObserver(const FWorldSceneCpu& Parameters, const glm::dvec4& Event,
                            const glm::dvec3& ReferenceBeta, FWorldObserver& Observer,
                            const glm::dmat3& SpatialSeeds)
{
    FInertialTransform Chart;
    Chart.VelocityMetersPerSecond = SpeedOfLight * ReferenceBeta;
    return Chart.IsValid() && BuildWorldSeedFrame(Parameters, Event, glm::dvec4(ReferenceBeta, 1.0),
                                                Observer, SpatialSeeds, Chart);
}

bool FWorldFreeFrame::SetKerrObserver(const FWorldEvent& Event, const glm::dvec4& Direction,
                                       const glm::dvec3& Null, double F)
{
    // g = η + F l⊗l。I - F l^μ l_ν/2 将平直正交基等距送入 KS，
    // 无需 t=常数超曲面类空，也无需在 r=0 归一化三维位置。
    glm::dvec4 L(Null, 1.0);
    glm::dvec4 Shift(-0.5 * F * Null, 0.5 * F);
    _Anchor[0] = glm::dvec4(0, 0, 0, 1) + Shift;
    for (int I = 0; I < 3; ++I)
        _Anchor[I + 1] = glm::dmat4(1.0)[I] + Null[I] * Shift;

    // 分片由实际 U 在辅助标架中的空间方向决定。静态时沿 l 的伴轴为 B=((1-F)l,F)，
    // 与静态方向正交且模方相反。类空时它就是 H，穿越视界不再另换纵轴。
    // 两根横轴的任意转角在镜头回读中相消。反向播放只对类时接收者调整时间定向。
    double Projection = glm::dot(L, Direction);
    double Time = Direction.w - 0.5 * F * Projection;
    glm::dvec3 Space = glm::dvec3(Direction) + 0.5 * F * Projection * Null;
    return SetOpticalFrame(Event, Direction, Time, Space);
}

bool FWorldFreeFrame::SetBinaryObserver(const FWorldSceneCpu& Parameters, const FWorldEvent& Event,
                                        const glm::dvec4& Direction)
{
    // 只取相机所在传播域。分离成员、并合或任一项淡出时，空列自动给出单项或平直极限。
    glm::dmat2x4 L(0.0);
    glm::dmat4x2 B(0.0);
    int Column = 0;
    bool Ready = true;
    for (const auto& Term : Motion(Parameters, Parameters.CameraEvent, true, Parameters.CameraDomain))
    {
        if (!Term.Dynamic || Term.Domain != Parameters.CameraDomain) continue;
        // 与世界场景使用相同的临时轨道样本，历史就绪前禁止交给测地线。
        Ready = Ready && Term.Ready;
        FKerrDyad Dyad;
        if (!EvaluateKerrTerm(Term, glm::dvec3(Parameters.CameraEvent), Parameters.FadeRadiusRs, Dyad)) continue;
        L[Column] = Dyad.L;
        glm::dvec4 Row = Dyad.F * LowerFlat(Dyad.L);
        for (int I = 0; I < 4; ++I) B[I][Column] = Row[I];
        ++Column;
    }

    // g⁻¹η = I - LB。只在两列张成的子空间求主平方根，保留有限精度下的自内积。
    // K=BL, d=√det(I-K), c=tr√(I-K)。度规退化或实主根不存在时不构造标架。
    const glm::dmat2 I(1.0);
    glm::dmat2 K = B * L;
    double Trace = K[0][0] + K[1][1];
    double Determinant = glm::determinant(I - K);
    if (!(Determinant > 0.0)) return false;
    double D = std::sqrt(Determinant);
    double C2 = 2.0 - Trace + 2.0 * D;
    if (!(C2 > 0.0)) return false;
    double C = std::sqrt(C2);

    // E = √(I-LB) = I - L (I+√(I-K))⁻¹ B。无需对 L、K 求逆，平行零矢量也适用。
    double Sum = 1.0 + C + D;
    glm::dmat4x2 W = (((Sum - Trace) * I + K) / (C * Sum)) * B;
    glm::dmat4 E = glm::dmat4(1.0) - L * W;
    _Anchor = glm::dmat4(E[3], E[0], E[1], E[2]);

    // E⁻¹ U = U + L (I-K)⁻¹ᐟ² W U。用相同的二维不变量读出实际切向。
    glm::dmat2 InverseRoot = ((1.0 + D - Trace) * I + K) / (C * D);
    glm::dvec4 Local = Direction + L * (InverseRoot * (W * Direction));
    if (!SetOpticalFrame(Event, Direction, Local.w, glm::dvec3(Local))) return false;
    Observer.Ready = Ready;
    return true;
}

bool FWorldFreeFrame::SetOpticalFrame(const FWorldEvent& Event, const glm::dvec4& Direction,
                                      double Time, const glm::dvec3& Space)
{
    bool Reverse = Time < 0.0 && glm::dot(Space, Space) <= Time * Time;
    Observer = {};
    Observer.Event = Event;
    if (!OpticalComponents(_Anchor, Reverse ? -Direction : Direction, Reverse ? -Time : Time,
                           Reverse ? -Space : Space, Observer, &_OpticalBasis)) return false;
    if (Observer.CausalSign < 0) RestoreNavigationAxes();
    Initialized = true;
    return true;
}

void FWorldFreeFrame::Inherit(const FWorldObserver& Source)
{
    Observer = Source;
    Observer.RayBoost = glm::dvec4(0.0);
    Initialized = true;
    _OpticalBasis = glm::dmat3(1.0);
    if (Source.OpticalScale > 1e-4)
    {
        _Anchor = Source.Frame / Source.OpticalScale;
        if (Source.CausalSign > 0) std::swap(_Anchor[0], _Anchor[3]);
    }
    else if (Source.HasCarrier)
    {
        _Anchor = Source.Carrier;
    }
}

bool FWorldFreeFrame::AlignNavigation(const FWorldMetric& Metric)
{
    if (!Metric.Valid || !(Metric.Inverse[3][3] < 0.0)) return false;
    glm::dvec4 Normal = -Metric.Inverse[3] / std::sqrt(-Metric.Inverse[3][3]);
    if (!NormalizeFrame(_Anchor, Metric, -1)) return false;
    if (_Anchor[0].w < 0.0) _Anchor[0] = -_Anchor[0];
    double Product = glm::dot(_Anchor[0], Metric.Covariant * Normal);
    glm::dvec4 Sum = _Anchor[0] + Normal;
    // 仅对齐辅助类时轴；实际 U 的加速或因果切换不再转动下一帧的导航轴。
    for (int Axis = 1; Axis < 4; ++Axis)
        _Anchor[Axis] -= glm::dot(_Anchor[Axis], Metric.Covariant * Normal) / (Product - 1.0) * Sum;
    _Anchor[0] = Normal;
    // 等 t 切片的空间轴时间分量严格为零，避免往复输运累积残差。
    for (int Axis = 1; Axis < 4; ++Axis) _Anchor[Axis].w = 0.0;
    return NormalizeFrame(_Anchor, Metric, -1) && FiniteFrame(_Anchor);
}

bool FWorldFreeFrame::BuildOptics(const FWorldMetric& Metric, const glm::dvec4& Direction)
{
    if (!FiniteOpticalFrame(Metric, _Anchor, Direction, Observer, &_OpticalBasis)) return false;
    auto Spatial = [&](const glm::dvec3& V) { return V.x * _Anchor[1] + V.y * _Anchor[2] + V.z * _Anchor[3]; };
    glm::dvec4 H = Spatial(_OpticalBasis[2]);
    double Time = -glm::dot(_Anchor[0], Metric.Covariant * Observer.Frame[0]);
    double Length = glm::dot(H, Metric.Covariant * Observer.Frame[0]);
    double Large = Time + Length;
    Observer.RayBasis = glm::dmat4(_Anchor[0] + H, Spatial(_OpticalBasis[0]),
                                   Spatial(_OpticalBasis[1]), _Anchor[0] - H);
    Observer.RayRotation = glm::dmat4(_OpticalBasis);
    Observer.RayBoost = glm::dvec4(Large, Observer.OpticalScale * Observer.OpticalScale / Large,
                                  Observer.OpticalScale, 0.0);
    if (Observer.CausalSign < 0) RestoreNavigationAxes();
    return true;
}

void FWorldFreeFrame::RestoreNavigationAxes()
{
    // 类时纯 boost 的三根镜头轴仍以导航 XYZ 表达，避免随速度轴重复转头。
    glm::dmat4 Frame = Observer.Frame;
    for (int Axis = 0; Axis < 3; ++Axis)
        Observer.Frame[Axis + 1] = _OpticalBasis[0][Axis] * Frame[1]
            + _OpticalBasis[1][Axis] * Frame[2] + _OpticalBasis[2][Axis] * Frame[3];
    _OpticalBasis = glm::dmat3(1.0);
}

glm::dvec3 FWorldFreeFrame::NavigationDisplacement(const glm::dvec3& Input) const
{
    // 原相机输出每现实秒的局部导航量；lapse 转换到全局时间速率。
    glm::dvec4 Displacement = Input.x * _Anchor[1] + Input.y * _Anchor[2] + Input.z * _Anchor[3];
    return glm::dvec3(Displacement) / _Anchor[0].w;
}

glm::dmat3 FWorldFreeFrame::LensRotation(const glm::dquat& Orientation) const
{
    // 紧致类空镜头的分片相对于速度轴定义，而操控姿态相对于辅助导航轴定义。
    return glm::transpose(_OpticalBasis) * glm::mat3_cast(Orientation);
}

FWorldObserver FWorldFreeFrame::View(const glm::dquat& Orientation) const
{
    auto Result = ComposeWorldObserver(Observer, glm::quat_cast(LensRotation(Orientation)));
    Result.RayRotation = glm::dmat4(glm::transpose(glm::dmat3(Observer.RayRotation)) * glm::mat3_cast(Orientation));
    Result.RayBoost.w = Observer.RayBoost.x > 0.0 ? 1.0 : 0.0;
    return Result;
}

bool FWorldFreeFrame::Advance(const FWorldSceneCpu& Parameters, const FWorldEvent& Event,
                              const glm::dvec4& Direction, double LengthUnit, double TimeUnit,
                              const glm::dvec3& Origin, double Epoch)
{
    if (!Initialized) return false;
    auto Previous = *this;
    auto Pending = [&] { *this = Previous; Observer.Ready = false; return true; };
    auto Coordinates = [&](const FWorldEvent& E) {
        return glm::dvec4((E.PositionMeters - Origin) / LengthUnit, (E.TimeSeconds - Epoch) / TimeUnit);
    };
    glm::dvec4 Start = Coordinates(Observer.Event), End = Coordinates(Event);
    glm::dvec4 Delta = End - Start;
    FWorldMetric Metric = EvaluateWorldMetric(Parameters, Start, true);
    if (!Metric.Ready) return Pending();
    if (!AlignNavigation(Metric)) return false;
    double Progress = 0.0;
    double Distance = glm::length(Delta);
    for (int Step = 0; Progress < 1.0 && Step < 32768; ++Step)
    {
        if (Metric.Domain == 0)
        {
            double Remaining = 1.0 - Progress;
            double FlatFraction = FlatTransportFraction(Parameters, Start + Progress * Delta, Remaining * Delta);
            if (FlatFraction > 0.0)
            {
                double NextProgress = FlatFraction >= 1.0 ? 1.0 : Progress + Remaining * FlatFraction;
                if (NextProgress > Progress)
                {
                    // 平直坐标中的联络严格为零，标架在整段上保持不变。
                    Progress = NextProgress;
                    Metric = EvaluateWorldMetric(Parameters, Start + Progress * Delta, true);
                    if (!Metric.Ready) return Pending();
                    if (!Metric.Valid) return false;
                    if (Progress == 1.0) break;
                }
            }
        }
        double Fraction = Distance > 0.0
            ? std::min(1.0 - Progress, std::min(10.0, 0.02 * Metric.NearestRing) / Distance) : 1.0;
        if (!(Fraction > 0.0)) return false;
        glm::dvec4 Displacement = Fraction * Delta;
        auto Middle = EvaluateWorldMetric(Parameters, Start + (Progress + 0.5 * Fraction) * Delta, true);
        auto Next = EvaluateWorldMetric(Parameters, Start + (Progress + Fraction) * Delta, true);
        if (!Middle.Ready || !Next.Ready) return Pending();
        if (!Middle.Valid || !Next.Valid) return false;
        _Anchor = ParallelStep(Metric, Middle, Next, Displacement, _Anchor);
        if (!AlignNavigation(Next)) return false;
        Progress += Fraction;
        Metric = Next;
    }
    if (Progress < 1.0) return false;
    if (!BuildOptics(Metric, Direction)) return false;
    Observer.Event = Event;
    Observer.Ready = true;
    return true;
}

glm::dmat4 ComposeWorldLens(const FWorldObserver& Observer, const glm::dquat& Orientation)
{
    glm::dmat3 Rotation = glm::mat3_cast(Orientation);
    glm::dmat4 Result = Observer.Frame;
    if (Observer.CausalSign > 0)
    {
        // 类空镜头沿用紧致窗口：U 不混进观者的正交补；后三轴作共形 Lorentz 变换。
        // c=0 保留同一类光极限，基础费米标架不受这次镜头变换影响。
        glm::dvec3 D = Rotation[2];
        double C = std::abs(D.z) < 2e-14 ? 0.0 : D.z;
        double Sign = std::copysign(1.0, C);
        Result[0] = C * Observer.Frame[0];
        Result[3] = Observer.Frame[3] - D.x * Observer.Frame[1] - D.y * Observer.Frame[2];
        for (int Axis = 0; Axis < 2; ++Axis)
        {
            glm::dvec3 E = Rotation[Axis];
            Result[Axis + 1] = (std::abs(C) * E.x - Sign * E.z * D.x) * Observer.Frame[1]
                + (std::abs(C) * E.y - Sign * E.z * D.y) * Observer.Frame[2]
                + Sign * E.z * Observer.Frame[3];
        }
        return Result;
    }
    for (int Axis = 0; Axis < 3; ++Axis)
    {
        Result[Axis + 1] = Rotation[Axis].x * Observer.Frame[1]
            + Rotation[Axis].y * Observer.Frame[2] + Rotation[Axis].z * Observer.Frame[3];
    }
    return Result;
}

FWorldObserver ComposeWorldObserver(const FWorldObserver& Observer, const glm::dquat& Orientation)
{
    FWorldObserver Result = Observer;
    Result.Frame = ComposeWorldLens(Observer, Orientation);
    if (Observer.CausalSign > 0)
    {
        double C = glm::mat3_cast(Orientation)[2].z;
        Result.OpticalScale *= std::abs(C) < 2e-14 ? 0.0 : std::abs(C);
    }
    return Result;
}

void RebaseWorldGeometryTime(FGeodesicCamera& Camera, double Offset)
{
    Camera.State[3] -= Offset;
    if (Camera.Geometry)
        Camera.Geometry = [Previous = std::move(Camera.Geometry), Offset](glm::dvec4 Event) {
            Event.w += Offset;
            return Previous(Event);
        };
}

bool ConfigureWorldGeometry(FGeodesicCamera& Camera, const FWorldSceneCpu& Parameters, bool RebindObserver)
{
    auto Event = glm::dvec4(Camera.State[0], Camera.State[1], Camera.State[2], Camera.State[3]);
    auto Current = EvaluateWorldMetric(Parameters, Event);
    Camera.GeometryPending = !Current.Ready;
    if (RebindObserver && Camera.Geometry)
    {
        if (Camera.GeometryPending) return false;
        if (!Current.Valid)
        {
            Camera.IntegrationFailed = true;
            return false;
        }
        auto Previous = Camera.Geometry(Event);
        if (!Previous.Ready)
        {
            // 未就绪回调可能捕获了旧的观测状态。相机现有正交标架 B 已经保存
            // 其所在事件的度规：g = B^{-T} diag(s,1,1,-s) B^{-1}。
            // 用此旧标架恢复重绑定所需的度规，不让旧回调永久阻止新历史生效。
            glm::dmat4 Basis(0.0), Signature(1.0);
            for (int Column = 0; Column < 4; ++Column)
                for (int Row = 0; Row < 4; ++Row)
                    Basis[Column][Row] = Camera.State[4 + 4 * Column + Row];
            Signature[0][0] = Camera.CausalSign;
            Signature[3][3] = -Camera.CausalSign;
            auto InverseBasis = glm::inverse(Basis);
            Previous.Covariant = glm::transpose(InverseBasis) * Signature * InverseBasis;
            Previous.Inverse = Basis * Signature * glm::transpose(Basis);
        }
        if (Previous.Covariant != Current.Covariant)
        {
            // 观测重建更新场景，不是相机施加推力。等时切片法向及世界轴
            // 构造两边的参考标架，保留所有局部洛伦兹分量和因果桥接系数。
            auto ReferenceFrame = [](const FWorldMetric& Metric, glm::dmat4& Frame) {
                if (!Metric.Valid || !(Metric.Inverse[3][3] < 0.0)) return false;
                Frame = glm::dmat4(-Metric.Inverse[3] / std::sqrt(-Metric.Inverse[3][3]),
                    glm::dvec4(1,0,0,0), glm::dvec4(0,1,0,0), glm::dvec4(0,0,1,0));
                return NormalizeFrame(Frame, Metric, -1);
            };
            FWorldMetric Old;
            Old.Covariant = Previous.Covariant;
            Old.Inverse = Previous.Inverse;
            glm::dmat4 From, To;
            if (!ReferenceFrame(Old, From) || !ReferenceFrame(Current, To))
            {
                Camera.IntegrationFailed = true;
                return false;
            }
            auto InverseFrom = glm::transpose(From) * Old.Covariant;
            for (int Column = 0; Column < 4; ++Column) InverseFrom[Column][0] = -InverseFrom[Column][0];
            auto Map = To * InverseFrom;
            for (int Column = 0; Column < 4; ++Column)
            {
                auto Vector = Map * glm::dvec4(Camera.State[4 + 4 * Column], Camera.State[5 + 4 * Column],
                    Camera.State[6 + 4 * Column], Camera.State[7 + 4 * Column]);
                for (int Row = 0; Row < 4; ++Row) Camera.State[4 + 4 * Column + Row] = Vector[Row];
            }
        }
    }
    // 度规与联络会连续查询同一事件；仅复用完全相同的输入，每次配置场景时清空。
    Camera.Geometry = [Parameters, Charged = Camera.CameraCharge != 0.0, CachedEvent = glm::dvec4(0.0),
                       CachedGeometry = FGeodesicCamera::FGeometry{}, HasCache = false]
                      (const glm::dvec4& Event) mutable {
        if (HasCache && Event == CachedEvent) return CachedGeometry;
        FGeodesicCamera::FGeometry Result;
        auto Metric = EvaluateWorldMetric(Parameters, Event, true, true, Charged ? &Result.Field : nullptr);
        Result.Ready = Metric.Ready;
        Result.Covariant = Metric.Covariant;
        Result.Inverse = Metric.Inverse;
        Result.Distance = Metric.NearestRing;
        // 双洞沿用原解析梯度/平动近似；单洞与最终遗迹仍走完整导数和 Gauss。
        if (Metric.DynamicField) Result.ExplicitStep = Metric.DynamicStep;
        for (int Axis = 0; Axis < 4; ++Axis)
            Result.CovariantDerivative[Axis] = -Metric.Covariant * Metric.InverseDerivative[Axis] * Metric.Covariant;
        if (!Metric.Valid || !Metric.Ready) Result.Covariant = glm::dmat4(std::numeric_limits<double>::quiet_NaN());
        CachedEvent = Event;
        CachedGeometry = Result;
        HasCache = Metric.Ready;
        return Result;
    };
    return Current.Ready && Current.Valid;
}

FWorldObserver ReadWorldGeodesic(const FGeodesicCamera& Camera, const FWorldScene& Scene)
{
    const auto& P = Scene.GetParameters();
    FWorldObserver Result;
    Result.Ready = !Camera.GeometryPending;
    Result.Event = {P.OriginMeters + P.HoleRadiusMeters * glm::dvec3(Camera.State[0], Camera.State[1], Camera.State[2]),
                    P.EpochSeconds + Scene.TimeUnitSeconds() * Camera.State[3]};
    Result.Frame = Camera.OpticalFrame();
    Result.OpticalScale = Camera.OpticalScale();
    Result.CausalSign = Camera.UsesSpacelikeView() ? 1 : -1;
    Result.Carrier = Camera.CameraBaseFrame();
    if (Result.CausalSign > 0) std::swap(Result.Carrier[0], Result.Carrier[3]);
    Result.HasCarrier = true;
    return Result;
}
}

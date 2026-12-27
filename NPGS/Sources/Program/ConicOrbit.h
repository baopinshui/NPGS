#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <limits>
#include <stdexcept>
#include <vector>
#include <deque>
#include <list>
#include <future>
#include <chrono>
#include <memory>
#include <mutex>
#include <tuple>
#include <unordered_map>
#include <type_traits>
#include "Engine/Core/Runtime/Threads/ThreadPool.h"

// Object trajectory: G=c=M=1; canonical momenta per reduced mass.
// 2PN EOB + leading SO, SS and Kerr spin quadrupoles, with noncircular RR.
// CPU evolution only. Ray shaders evaluate a C2 polynomial cache.
namespace Npgs::World::Binary::Conic
{
    using FState = std::array<double, 21>;

    struct FDual
    {
        double Value = 0.0;
        double Derivative = 0.0;
        FDual() = default;
        FDual(double Value, double Derivative = 0.0) : Value(Value), Derivative(Derivative) {}
    };
    inline FDual operator+(FDual A, FDual B)
    {
        return {A.Value + B.Value, A.Derivative + B.Derivative};
    }
    inline FDual operator-(FDual A, FDual B)
    {
        return {A.Value - B.Value, A.Derivative - B.Derivative};
    }
    inline FDual operator-(FDual A)
    {
        return {-A.Value, -A.Derivative};
    }
    inline FDual operator*(FDual A, FDual B)
    {
        return {A.Value * B.Value, A.Derivative * B.Value + A.Value * B.Derivative};
    }
    inline FDual operator/(FDual A, FDual B)
    {
        double Quotient = A.Value / B.Value;
        return {Quotient, (A.Derivative - Quotient * B.Derivative) / B.Value};
    }
    inline double Root(double Value)
    {
        return std::sqrt(Value);
    }
    inline FDual Root(FDual Value)
    {
        double Result = std::sqrt(Value.Value);
        return {Result, Result == 0.0 && Value.Derivative == 0.0 ? 0.0 : Value.Derivative / (2.0 * Result)};
    }

    template <typename T> struct FVector
    {
        T x{}, y{}, z{};
        FVector() = default;
        FVector(T x, T y, T z) : x(x), y(y), z(z) {}
    };
    template <typename T> FVector<T> operator+(FVector<T> a, FVector<T> b)
    {
        return {a.x + b.x, a.y + b.y, a.z + b.z};
    }
    template <typename T> FVector<T> operator-(FVector<T> a, FVector<T> b)
    {
        return {a.x - b.x, a.y - b.y, a.z - b.z};
    }
    template <typename T> FVector<T> operator-(FVector<T> a)
    {
        return {-a.x, -a.y, -a.z};
    }
    template <typename T> FVector<T> operator*(FVector<T> a, T b)
    {
        return {a.x * b, a.y * b, a.z * b};
    }
    template <typename T> FVector<T> operator/(FVector<T> a, T b)
    {
        return a * (T(1.0) / b);
    }
    template <typename T> T Dot(FVector<T> a, FVector<T> b)
    {
        return a.x * b.x + a.y * b.y + a.z * b.z;
    }
    template <typename T> FVector<T> Cross(FVector<T> a, FVector<T> b)
    {
        return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
    }
    template <typename T> T Length(FVector<T> a)
    {
        return Root(Dot(a, a));
    }
    template <typename T> FVector<T> Read(const std::array<T, 21> &s, int i)
    {
        return {s[i], s[i + 1], s[i + 2]};
    }
    template <typename T> void Write(std::array<T, 21> &s, int i, FVector<T> v)
    {
        s[i] = v.x;
        s[i + 1] = v.y;
        s[i + 2] = v.z;
    }
    using FVec = FVector<double>;

    struct FEobOrbit
    {
        double SymmetricMassRatio = 0.25, PrimaryFraction = 0.5;
        double RadiationStrength = 1.0, ChargeProduct = 0.0, InitialMass = 1.0;
        bool LimitCaptureApocenter = true;
        FVec FirstSpin{}, SecondSpin{}; // S_i / M^2, in the object's inertial axes.
        FVec InitialNormal{0, 1, 0}, InitialRadial{-1, 0, 0};

        static double Scalar(double V) { return V; }
        static double Scalar(FDual V) { return V.Value; }
        template <typename T> std::array<T, 2> CaptureGate(T L2) const
        {
            if (!LimitCaptureApocenter || Scalar(L2) >= 200.0)
                return {T(0), T(0)};
            if (Scalar(L2) <= 100.0)
                return {T(1), T(0)};
            T U = (L2 - 100.0) / 100.0, V = 1.0 - U;
            return {1.0 - U * U * U * (10.0 + U * (-15.0 + 6.0 * U)), -0.3 * U * U * V * V};
        }
        template <typename T> std::array<T, 2> CaptureWindow(T R) const
        {
            if (Scalar(R) <= 400.0 || Scalar(R) >= 1600.0)
                return {T(0), T(0)};
            T U = (R - 1000.0) / 600.0, W = 1.0 - U * U;
            return {W * W * W, -0.01 * U * W * W};
        }
        template <typename T> T RadiationWindow(T R, T L2) const
        {
            if (Scalar(R) <= 400.0)
                return T(1);
            auto Gate = CaptureGate(L2);
            if (Scalar(R) >= 1000.0)
                return 1.0 - Gate[0];
            T U = (R - 400.0) / 600.0;
            return 1.0 - Gate[0] * U * U * U * (10.0 + U * (-15.0 + 6.0 * U));
        }

        template <typename T> std::array<T, 4> Potentials(T Radius) const
        {
            T U = 1.0 / Radius;
            T Numerator = 1.0 + (0.5 * SymmetricMassRatio - 2.0) * U;
            T Denominator = 1.0 + 0.5 * SymmetricMassRatio * U + SymmetricMassRatio * U * U;
            T A = Numerator / Denominator;
            T Au = ((0.5 * SymmetricMassRatio - 2.0) * Denominator -
                    Numerator * (0.5 * SymmetricMassRatio + 2.0 * SymmetricMassRatio * U)) /
                   (Denominator * Denominator);
            T InverseD = 1.0 + 6.0 * SymmetricMassRatio * U * U;
            T P = A * A * InverseD;
            T Pu = 2.0 * A * Au * InverseD + 12.0 * SymmetricMassRatio * U * A * A;
            return {A, -U * U * Au, P, -U * U * Pu};
        }

        template <typename T> T SpinPotential(FVector<T> N, FVector<T> S1, FVector<T> S2) const
        {
            T A = Dot(N, S1), B = Dot(N, S2);
            double Q = (1.0 - PrimaryFraction) / PrimaryFraction;
            return 3.0 * A * B - Dot(S1, S2) + 0.5 * Q * (3.0 * A * A - Dot(S1, S1)) +
                   0.5 / Q * (3.0 * B * B - Dot(S2, S2));
        }

        template <typename T> T Hamiltonian(const std::array<T, 21> &State, bool ApplyCapture = true) const
        {
            auto X = Read(State, 0), P = Read(State, 3), S1 = Read(State, 6), S2 = Read(State, 9);
            T R = Length(X), Pr = Dot(X, P) / R;
            auto N = X / R, L = Cross(X, P);
            auto [A, Ar, B, Br] = Potentials(R);
            T Effective = Root(A * (1.0 + Dot(P, P)) + (B - A) * Pr * Pr);
            T Binding = (Effective * Effective - 1.0) / (Effective + 1.0);
            T Real = Root(1.0 + 2.0 * SymmetricMassRatio * Binding);
            double Q = (1.0 - PrimaryFraction) / PrimaryFraction;
            auto EffectiveSpin = S1 * T(2.0 + 1.5 * Q) + S2 * T(2.0 + 1.5 / Q);
            T H = 2.0 * Binding / (Real + 1.0) + Dot(L, EffectiveSpin) / (R * R * R) +
                  SpinPotential(N, S1, S2) / (SymmetricMassRatio * R * R * R) + ChargeProduct / R;
            auto Window = CaptureWindow(R), Gate = CaptureGate(Dot(L, L));
            if (ApplyCapture && Scalar(Window[0] * Gate[0]) != 0.0)
            {
                auto Rest = State;
                Write(Rest, 3, P - N * Pr);
                H = H - Window[0] * Gate[0] * Hamiltonian(Rest, false);
            }
            return H;
        }
        double Energy(const FState &State) const { return Hamiltonian(State); }

        template <typename T>
        std::array<T, 21> Rate(const std::array<T, 21> &State, bool ApplyCapture = true,
                               bool ConservativeOnly = false) const
        {
            auto X = Read(State, 0), P = Read(State, 3), S1 = Read(State, 6), S2 = Read(State, 9);
            T R = Length(X), R2 = R * R, R3 = R2 * R, R4 = R3 * R;
            auto N = X / R, L = Cross(X, P);
            T Pr = Dot(N, P), P2 = Dot(P, P), Pt2 = P2 - Pr * Pr;
            auto Pt = P - N * Pr;
            auto [A, Ar, B, Br] = Potentials(R);
            T Effective = Root(A * (1.0 + P2) + (B - A) * Pr * Pr);
            T Real = Root(1.0 + 2.0 * SymmetricMassRatio * (Effective - 1.0));
            T Inverse = 1.0 / (Effective * Real);
            double Q = (1.0 - PrimaryFraction) / PrimaryFraction;
            double C1 = 2.0 + 1.5 * Q, C2 = 2.0 + 1.5 / Q;
            auto EffectiveSpin = S1 * T(C1) + S2 * T(C2);
            auto Velocity = (P * A + N * ((B - A) * Pr)) * Inverse + Cross(EffectiveSpin, X) / R3;
            auto Force = -N * (0.5 * (Ar * (1.0 + P2) + (Br - Ar) * Pr * Pr) * Inverse) -
                         Pt * ((B - A) * Pr * Inverse / R) + Cross(EffectiveSpin, P) / R3 +
                         N * (3.0 * Dot(L, EffectiveSpin) / R4 + ChargeProduct / R2);
            T NS1 = Dot(N, S1), NS2 = Dot(N, S2), Potential = SpinPotential(N, S1, S2);
            auto Gradient = (S1 * (NS2 + Q * NS1) + S2 * (NS1 + NS2 / Q)) * T(3.0);
            Force = Force + (N * (3.0 * Potential + Dot(N, Gradient)) - Gradient) / (SymmetricMassRatio * R4);
            // Spin brackets carry eta because p is normalized by mu while S_i is normalized by M^2.
            auto Omega1 = (L * T(SymmetricMassRatio * C1) + N * (3.0 * (NS2 + Q * NS1)) - S2 - S1 * T(Q)) / R3;
            auto Omega2 = (L * T(SymmetricMassRatio * C2) + N * (3.0 * (NS1 + NS2 / Q)) - S1 - S2 / T(Q)) / R3;
            auto SpinRate1 = Cross(Omega1, S1), SpinRate2 = Cross(Omega2, S2);
            auto Window = CaptureWindow(R), Gate = CaptureGate(Dot(L, L));
            if (ApplyCapture && Scalar(Window[0] * Gate[0]) != 0.0)
            {
                auto Rest = State;
                Write(Rest, 3, Pt);
                auto D = Rate(Rest, false, true);
                auto VP = Read(D, 0), GX = -Read(D, 3);
                T NV = Dot(N, VP), H = Hamiltonian(Rest, false), W = Window[0] * Gate[0];
                // Differentiate the radial projection p0=p-n(n.p), as well as the window's |L| gate.
                GX = GX - (VP * Pr + P * NV - N * (2.0 * Pr * NV)) / R;
                auto GP = VP - N * NV;
                auto WX = N * (Window[1] * Gate[0]) + Cross(P, L) * (2.0 * Window[0] * Gate[1]);
                auto WP = Cross(L, X) * (2.0 * Window[0] * Gate[1]);
                Velocity = Velocity - GP * W - WP * H;
                Force = Force + GX * W + WX * H;
                SpinRate1 = SpinRate1 - Read(D, 6) * W;
                SpinRate2 = SpinRate2 - Read(D, 9) * W;
            }
            if (ConservativeOnly)
            {
                std::array<T, 21> D{};
                Write(D, 0, Velocity);
                Write(D, 3, Force);
                Write(D, 6, SpinRate1);
                Write(D, 9, SpinRate2);
                return D;
            }
            T Radiation = RadiationStrength * RadiationWindow(R, Dot(L, L));
            T Strength = Radiation * SymmetricMassRatio / R3;
            auto Reaction = N * ((8.0 / 15.0) * Strength * Pr * (21.0 * Pt2 - 1.0 / R)) -
                            Pt * ((8.0 / 5.0) * Strength * (2.0 * Pt2 - Pr * Pr + 2.0 / R));
            T Dr = Dot(N, Velocity), V2 = Dot(Velocity, Velocity);
            T Flux = (8.0 / 15.0) * Radiation * SymmetricMassRatio / R4 * (12.0 * V2 - 11.0 * Dr * Dr);
            // Kidder 1995, (3.31): leading linear-momentum flux, evaluated in these EOB coordinates.
            // This is a PN recoil during inspiral; the regular merger continuation is separate.
            auto Delta = S2 / T(1.0 - PrimaryFraction) - S1 / T(PrimaryFraction);
            auto Recoil = (N * (Dr * (55.0 * V2 - 45.0 * Dr * Dr + 12.0 / R)) +
                           Velocity * (38.0 * Dr * Dr - 50.0 * V2 - 8.0 / R)) *
                          T(-(8.0 / 105.0) * (2.0 * PrimaryFraction - 1.0) * SymmetricMassRatio * SymmetricMassRatio) *
                          Radiation / R4;
            Recoil = Recoil + (Cross(Velocity, Delta) * (4.0 * Dr) - Cross(N, Delta) * (2.0 * V2) -
                               Cross(N, Velocity) * (3.0 * Dr * Dot(N, Delta) + 2.0 * Dot(Velocity, Delta))) *
                                  T(-(8.0 / 15.0) * SymmetricMassRatio * SymmetricMassRatio) * Radiation / (R4 * R);
            std::array<T, 21> Result{};
            Write(Result, 0, Velocity);
            Write(Result, 3, Force + Reaction);
            Write(Result, 6, SpinRate1);
            Write(Result, 9, SpinRate2);
            Result[12] = -Dot(Velocity, Reaction);
            Result[13] = Flux;
            Write(Result, 14, Recoil);
            Write(Result, 17, Read(State, 14) / (InitialMass - SymmetricMassRatio * State[13]));
            Result[20] = Length(Cross(N, Velocity)) / R;
            return Result;
        }

        FState Datum(double Radius, double Pr, double Angular) const
        {
            FState S{};
            auto N = InitialRadial / Length(InitialRadial);
            auto Axis = InitialNormal / Length(InitialNormal);
            auto Tangent = Cross(Axis, N);
            Write(S, 0, N * Radius);
            Write(S, 3, N * Pr + Tangent * (Angular / Radius));
            Write(S, 6, FirstSpin);
            Write(S, 9, SecondSpin);
            return S;
        }
        double RadialForce(double Radius, double Angular) const
        {
            auto S = Datum(Radius, 0, Angular), D = Rate(S);
            auto N = Read(S, 0) / Radius, P = Read(S, 3), V = Read(D, 0);
            return Dot(N, Read(D, 3)) + Dot(P, V - N * Dot(N, V)) / Radius;
        }
        double CircularAngular(double Radius) const
        {
            double Lower = 0, Upper = 2.0 * std::sqrt(Radius);
            if (!(RadialForce(Radius, Lower) < 0))
                throw std::invalid_argument("No attractive circular initial datum");
            while (RadialForce(Radius, Upper) < 0 && Upper < 1e6 * Radius)
                Upper *= 2;
            if (!(RadialForce(Radius, Upper) > 0))
                throw std::invalid_argument("No circular initial datum");
            for (int I = 0; I < 64; ++I)
            {
                double Mid = 0.5 * (Lower + Upper);
                if (RadialForce(Radius, Mid) < 0)
                    Lower = Mid;
                else
                    Upper = Mid;
            }
            return 0.5 * (Lower + Upper);
        }
        FState Initial(double Radius, double E, double Angular, bool Inward = true) const
        {
            if (!(Radius > 3.0))
                throw std::invalid_argument("Initial binary separation must exceed 3M");
            double Rest = Energy(Datum(Radius, 0, Angular));
            if (E < Rest)
                throw std::invalid_argument("Initial radial momentum is not real");
            double Low = 0, High = 1;
            while (Energy(Datum(Radius, High, Angular)) < E)
                High *= 2;
            for (int I = 0; I < 64; ++I)
            {
                double Mid = 0.5 * (Low + High);
                if (Energy(Datum(Radius, Mid, Angular)) < E)
                    Low = Mid;
                else
                    High = Mid;
            }
            return Datum(Radius, (Inward ? -1.0 : 1.0) * 0.5 * (Low + High), Angular);
        }
    };

    struct FSample
    {
        double Time = 0.0;
        FState State{};
    };
    inline FSample Sample(const FEobOrbit &, double Time, const FState &State)
    {
        return {Time, State};
    }
    struct FAdvance
    {
        FState Value{}, Error{};
    };

    // Adaptive steps belong to the CPU object trajectory. No ray shader rejection is introduced.
    inline FAdvance Advance(const FEobOrbit &Orbit, const FState &State, double Step)
    {
        static constexpr double A[7][7] = {
            {},
            {1.0 / 5.0},
            {3.0 / 40.0, 9.0 / 40.0},
            {44.0 / 45.0, -56.0 / 15.0, 32.0 / 9.0},
            {19372.0 / 6561.0, -25360.0 / 2187.0, 64448.0 / 6561.0, -212.0 / 729.0},
            {9017.0 / 3168.0, -355.0 / 33.0, 46732.0 / 5247.0, 49.0 / 176.0, -5103.0 / 18656.0},
            {35.0 / 384.0, 0.0, 500.0 / 1113.0, 125.0 / 192.0, -2187.0 / 6784.0, 11.0 / 84.0}};
        static constexpr double Lower[7] = {
            5179.0 / 57600.0, 0.0, 7571.0 / 16695.0, 393.0 / 640.0, -92097.0 / 339200.0, 187.0 / 2100.0, 1.0 / 40.0};
        std::array<FState, 7> K;
        K[0] = Orbit.Rate(State);
        FState Stage{};
        for (int I = 1; I < 7; ++I)
        {
            Stage = State;
            for (int Component = 0; Component < 21; ++Component)
            {
                double Delta = 0.0;
                for (int J = 0; J < I; ++J)
                    Delta += A[I][J] * K[J][Component];
                Stage[Component] += Step * Delta;
            }
            K[I] = Orbit.Rate(Stage);
        }
        FAdvance Result;
        Result.Value = Stage;
        for (int Component = 0; Component < 21; ++Component)
        {
            double Error = 0.0;
            for (int I = 0; I < 7; ++I)
                Error += (A[6][I] - Lower[I]) * K[I][Component];
            Result.Error[Component] = Step * Error;
        }
        return Result;
    }

    // Relative xyz, S1/M^2 xyz, S2/M^2 xyz, center xyz, merger phase, accumulated angle.
    struct FJet
    {
        std::array<double, 14> Position{}, Velocity{}, Acceleration{};
    };
    inline FJet Jet(const FEobOrbit &Model, const FSample &Value)
    {
        auto Rate = Model.Rate(Value.State);
        std::array<FDual, 21> Tangent;
        for (int I = 0; I < 21; ++I)
            Tangent[I] = {Value.State[I], Rate[I]};
        auto Second = Model.Rate(Tangent);
        FJet J;
        for (int I = 0; I < 12; ++I)
        {
            int K = I < 3 ? I : I < 9 ? I + 3 : I + 8;
            J.Position[I] = Value.State[K];
            J.Velocity[I] = Rate[K];
            J.Acceleration[I] = Second[K].Derivative;
        }
        J.Position[13] = Value.State[20];
        J.Velocity[13] = Rate[20];
        J.Acceleration[13] = Second[20].Derivative;
        return J;
    }
    struct FSegment
    {
        double Begin = 0.0, End = 0.0;
        std::array<std::array<double, 14>, 6> Coefficients{};

        FSegment(double Begin, double End, const FJet &A, const FJet &B) : Begin(Begin), End(End)
        {
            double Dt = End - Begin;
            for (int I = 0; I < 14; ++I)
            {
                auto &C = Coefficients;
                C[0][I] = A.Position[I];
                C[1][I] = Dt * A.Velocity[I];
                C[2][I] = 0.5 * Dt * Dt * A.Acceleration[I];
                double X = B.Position[I] - C[0][I] - C[1][I] - C[2][I];
                double V = Dt * B.Velocity[I] - C[1][I] - 2.0 * C[2][I];
                double Acc = Dt * Dt * B.Acceleration[I] - 2.0 * C[2][I];
                C[3][I] = 10.0 * X - 4.0 * V + 0.5 * Acc;
                C[4][I] = -15.0 * X + 7.0 * V - Acc;
                C[5][I] = 6.0 * X - 3.0 * V + 0.5 * Acc;
            }
        }

        FJet Evaluate(double Time) const
        {
            double Dt = End - Begin, U = (Time - Begin) / Dt;
            FJet Result;
            for (int I = 0; I < 14; ++I)
            {
                auto &C = Coefficients;
                double X = C[5][I], V = 5.0 * C[5][I], A = 20.0 * C[5][I];
                for (int K = 4; K >= 0; --K)
                {
                    X = X * U + C[K][I];
                    if (K >= 1)
                        V = V * U + K * C[K][I];
                    if (K >= 2)
                        A = A * U + K * (K - 1) * C[K][I];
                }
                Result.Position[I] = X;
                Result.Velocity[I] = V / Dt;
                Result.Acceleration[I] = A / (Dt * Dt);
            }
            return Result;
        }
    };

    // 五次多项式的 Bernstein 控制点凸包包住整个位置曲线，不能仅取段首/段尾。
    inline double BoundPosition(const FSegment& Segment, double MemberScale)
    {
        constexpr double Choose[6][6] = {{1}, {1,1}, {1,2,1}, {1,3,3,1}, {1,4,6,4,1}, {1,5,10,10,5,1}};
        std::array<FVec, 6> Power;
        double CoefficientMagnitude = 0.0;
        for (unsigned K = 0; K < Power.size(); ++K)
        {
            const auto& C = Segment.Coefficients[K];
            FVec Center(C[9], C[10], C[11]);
            FVec Separation(C[0], C[1], C[2]);
            Power[K] = Center + Separation * MemberScale;
            CoefficientMagnitude += Length(Center) + std::abs(MemberScale) * Length(Separation);
        }
        double Radius = 0.0;
        for (unsigned I = 0; I < Power.size(); ++I)
        {
            FVec Control{};
            for (unsigned K = 0; K <= I; ++K)
                Control = Control + Power[K] * (Choose[I][K] / Choose[5][K]);
            Radius = std::max(Radius, Length(Control));
        }
        // 留出 FP32 系数转换、Horner 和姿态读出的舍入尺度；不增加物理轨道半径。
        return Radius + 64.0 * std::numeric_limits<float>::epsilon() * CoefficientMagnitude;
    }

    // 压缩片段不可变；几何包络与片段一起生成，上传参考事件不使其失效。
    struct FBoundedSegment : FSegment
    {
        std::array<double, 3> Bounds;
        FBoundedSegment(const FSegment& Segment, double PrimaryFraction) : FSegment(Segment)
        {
            Bounds = {BoundPosition(Segment, 0.0), BoundPosition(Segment, 1.0 - PrimaryFraction),
                BoundPosition(Segment, -PrimaryFraction)};
        }
    };

    struct FHistoryData
    {
        std::vector<FSegment> Segments;
        std::vector<FBoundedSegment> Compressed;
        unsigned Attempts = 0;
        std::size_t Bytes() const
        {
            return sizeof(*this) + Segments.capacity() * sizeof(FSegment)
                + Compressed.capacity() * sizeof(FBoundedSegment);
        }
    };

    struct FHistoryBlock
    {
        // 保留积分起点、下一步长和原始停止条件，冷块可按同一路径精确重建。
        FSample Seed;
        double Step = 0.0, Target = 0.0, Begin = 0.0, End = 0.0;
        unsigned Attempts = 0, SegmentCount = 0, CompressedCount = 0;
        bool Forward = true;
        std::shared_ptr<const FHistoryData> Data;
        // Retain the smaller render polynomial when decoded integration segments are evicted.
        std::vector<FBoundedSegment> Compressed;
        std::list<FHistoryBlock*>::iterator Hot;
        const std::vector<FBoundedSegment>& RenderSegments() const { return Data ? Data->Compressed : Compressed; }
        std::size_t CompressedBytes() const { return Compressed.capacity() * sizeof(FBoundedSegment); }
    };

    inline std::atomic<std::uint64_t> HistoryPublication{0};
    inline std::atomic<std::uint64_t> HistoryAccess{0};

    struct FTrajectory;
    inline std::mutex HistoryCompletionMutex;
    inline std::vector<std::weak_ptr<FTrajectory>> CompletedHistories;

    template<class FWork>
    auto SubmitHistoryWork(std::weak_ptr<FTrajectory> Owner, FWork Work)
    {
        using TResult = std::invoke_result_t<FWork>;
        auto Completion = std::make_shared<std::promise<TResult>>();
        auto Future = Completion->get_future();
        Runtime::Thread::FThreadPool::GetInstance()->Submit(
            [Owner, Work = std::move(Work), Completion]() mutable {
                try { Completion->set_value(Work()); }
                catch (...) { Completion->set_exception(std::current_exception()); }
                // Publish the notification after the result becomes ready. The owner
                // thread can collect it without polling every off-screen trajectory.
                if (!Owner.expired())
                {
                    std::lock_guard Lock(HistoryCompletionMutex);
                    CompletedHistories.push_back(Owner);
                    HistoryPublication.fetch_add(1, std::memory_order_release);
                }
            });
        return Future;
    }

    struct FTrajectory : std::enable_shared_from_this<FTrajectory>
    {
        FEobOrbit Model;
        FSample First, Last;
        std::deque<FHistoryBlock> Blocks;
        double InitialEnergy = 0.0;
        double MergerStart = std::numeric_limits<double>::infinity();
        double MergerEnd = std::numeric_limits<double>::infinity();
        FVec FinalAngular{}, MergerCenter{}, KickVelocity{};
        FJet RemnantJet;
        double FinalEnergy = 0.0;
        bool PlanarSymmetry = false;
        unsigned Revision = 0;
        std::future<std::unique_ptr<FTrajectory>> PendingExtension;
        bool PendingForward = true;
        double ForwardStep = 0.01, BackwardStep = -0.01;
        std::list<FHistoryBlock*> HotBlocks;
        std::size_t HotBytes = 0, HotBudget = 8 * 1024 * 1024;
        std::uint64_t LastAccess = 0;
        bool Registered = false;
        std::future<std::shared_ptr<const FHistoryData>> PendingRead;
        FHistoryBlock* Reading = nullptr;

        // 后台任务只持有一个端点及不变的模型，不读取或修改前台轨道容器。
        FTrajectory(const FEobOrbit &Model, const FSample &Edge, double InitialEnergy, bool Planar)
            : Model(Model), First(Edge), Last(Edge), InitialEnergy(InitialEnergy), PlanarSymmetry(Planar)
        {
        }


        FTrajectory(const FEobOrbit &Model, const FState &Initial)
            : Model(Model), First(Sample(Model, 0.0, Initial)), Last(First), InitialEnergy(Model.Energy(Initial))
        {
            this->Model.InitialMass = 1.0 + Model.SymmetricMassRatio * InitialEnergy;
            PlanarSymmetry = Model.PrimaryFraction == 0.5 && Model.FirstSpin.x == 0.0 && Model.FirstSpin.z == 0.0 &&
                             Model.SecondSpin.x == 0.0 && Model.SecondSpin.z == 0.0 &&
                             Model.FirstSpin.y == Model.SecondSpin.y;
            // 只生成初值附近的连续段；显示需要的历史由 Request 提交到共享工作池。
            Extend(1.0, true);
            Extend(-1.0, false);
        }

        FTrajectory(const FEobOrbit &Model, double Radius, double Energy, double Angular)
            : FTrajectory(Model, Model.Initial(Radius, Energy, Angular))
        {
        }

        std::shared_ptr<const FHistoryData> Integrate(double Target, bool Forward, unsigned MaximumAttempts)
        {
            FSample Current = Forward ? Last : First;
            if (Forward && std::isfinite(MergerEnd))
                return {};
            if (Forward ? Target <= Current.Time : Target >= Current.Time)
                return {};
            double Sign = Forward ? 1.0 : -1.0;
            double Step = Forward ? ForwardStep : BackwardStep;
            std::vector<FSegment> Added;
            unsigned Attempts = 0;
            while (Sign * (Target - Current.Time) > 0.0 && Attempts < MaximumAttempts)
            {
                ++Attempts;
                Step = Sign * std::min(std::abs(Step), std::abs(Target - Current.Time));
                if (!(std::abs(Step) > 8.0 * std::numeric_limits<double>::epsilon() * std::abs(Current.Time)))
                    throw std::runtime_error("Conic trajectory time step underflow");
                FAdvance Next = Advance(Model, Current.State, Step);
                double Error = 0.0;
                for (int I = 0; I < 21; ++I)
                {
                    if (!std::isfinite(Next.Value[I]) || !std::isfinite(Next.Error[I]))
                    {
                        Error = std::numeric_limits<double>::infinity();
                        break;
                    }
                    double Scale = 2e-15 + 2e-13 * std::max(std::abs(Current.State[I]), std::abs(Next.Value[I]));
                    Error = std::max(Error, std::abs(Next.Error[I]) / Scale);
                }
                if (Error <= 1.0)
                {
                    bool Plunge = Forward && Length(Read(Next.Value, 0)) <= 3.0;
                    if (Plunge)
                    {
                        double Lower = 0.0, Upper = Step;
                        for (int I = 0; I < 45; ++I)
                        {
                            double Mid = 0.5 * (Lower + Upper);
                            if (Length(Read(Advance(Model, Current.State, Mid).Value, 0)) <= 3.0)
                                Upper = Mid;
                            else
                                Lower = Mid;
                        }
                        Step = 0.5 * (Lower + Upper);
                        Next = Advance(Model, Current.State, Step);
                    }
                    FSample End = Sample(Model, Current.Time + Step, Next.Value);
                    if (Forward)
                        Added.emplace_back(Current.Time, End.Time, Jet(Model, Current), Jet(Model, End));
                    else
                        Added.emplace_back(End.Time, Current.Time, Jet(Model, End), Jet(Model, Current));
                    Current = End;
                    if (Plunge)
                    {
                        MergerStart = Current.Time;
                        MergerEnd = MergerStart + 16.0;
                        FJet A = Jet(Model, Current), B = A;
                        auto X = Read(Current.State, 0), Momentum = Read(Current.State, 3);
                        FinalEnergy = InitialEnergy - Current.State[13];
                        FinalAngular = Cross(X, Momentum) * Model.SymmetricMassRatio + Read(Current.State, 6) +
                                       Read(Current.State, 9);
                        for (int I = 0; I < 14; ++I)
                            B.Velocity[I] = B.Acceleration[I] = 0.0;
                        for (int I = 0; I < 3; ++I)
                            B.Position[I] = 0.0;
                        for (int I = 9; I < 12; ++I)
                        {
                            // Match the PN recoil acceleration, then let the late impulse settle smoothly.
                            B.Velocity[I] = A.Velocity[I] + 8.0 * A.Acceleration[I];
                            B.Position[I] = A.Position[I] + 16.0 * A.Velocity[I] + (256.0 / 3.0) * A.Acceleration[I];
                        }
                        B.Position[12] = 1.0;
                        B.Position[13] = A.Position[13] + 16.0 * A.Velocity[13];
                        FSegment Values(MergerStart, MergerEnd, A, B);
                        FVec V{A.Velocity[0], A.Velocity[1], A.Velocity[2]};
                        FVec Acc{A.Acceleration[0], A.Acceleration[1], A.Acceleration[2]};
                        double Radius = Length(X), Dr = Dot(X, V) / Radius;
                        auto N = X / Radius;
                        auto DN = (V - N * Dr) / Radius;
                        double DDr = (Dot(V, V) + Dot(X, Acc) - Dr * Dr) / Radius;
                        auto DDN = (Acc - N * DDr - DN * (2.0 * Dr)) / Radius;
                        double Omega = Length(DN);
                        auto Tangent = Omega > 0.0 ? DN / Omega : FVec{1, 0, 0};
                        if (Omega == 0.0)
                        {
                            auto Perp = DDN - N * Dot(N, DDN);
                            if (Length(Perp) > 0.0)
                                Tangent = Perp / Length(Perp);
                            else
                            {
                                auto Seed = std::abs(N.x) < 0.9 ? FVec{1, 0, 0} : FVec{0, 1, 0};
                                Tangent = Cross(N, Seed);
                                Tangent = Tangent / Length(Tangent);
                            }
                        }
                        auto Normal = Cross(N, Tangent);
                        double Alpha = Dot(DDN, Tangent), Bend = Dot(DDN, Normal);
                        FJet RA, RB;
                        RA.Position[0] = Radius;
                        RA.Velocity[0] = Dr;
                        RA.Acceleration[0] = DDr;
                        FSegment Radial(MergerStart, MergerEnd, RA, RB);
                        auto Cartesian = [&](double Time) {
                            FJet J = Values.Evaluate(Time);
                            auto R = Radial.Evaluate(Time);
                            double T = Time - MergerStart, E = std::exp(-T / 8.0);
                            double Angle = Omega * T + 8.0 * Alpha * (T - 8.0 * (1.0 - E));
                            double W = Omega + 8.0 * Alpha * (1.0 - E), DW = Alpha * E;
                            double H = 0.5 * Bend * T * T * E;
                            double DH = Bend * (T - T * T / 16.0) * E;
                            double DDH = Bend * (1.0 - T / 4.0 + T * T / 128.0) * E;
                            auto Q = N * std::cos(Angle) + Tangent * std::sin(Angle);
                            auto Qp = -N * std::sin(Angle) + Tangent * std::cos(Angle);
                            auto DQ = Qp * W + Normal * DH;
                            auto DDQ = Qp * DW - Q * (W * W) + Normal * DDH;
                            Q = Q + Normal * H;
                            double Norm = Length(Q), DNorm = Dot(Q, DQ) / Norm;
                            double DDNorm = (Dot(DQ, DQ) + Dot(Q, DDQ) - DNorm * DNorm) / Norm;
                            auto Unit = Q / Norm;
                            auto DUnit = DQ / Norm - Q * (DNorm / (Norm * Norm));
                            auto DDUnit = DDQ / Norm - DQ * (2.0 * DNorm / (Norm * Norm)) +
                                          Q * (2.0 * DNorm * DNorm / (Norm * Norm * Norm) - DDNorm / (Norm * Norm));
                            auto Position = Unit * R.Position[0];
                            auto Velocity = Unit * R.Velocity[0] + DUnit * R.Position[0];
                            auto Acceleration =
                                Unit * R.Acceleration[0] + DUnit * (2.0 * R.Velocity[0]) + DDUnit * R.Position[0];
                            J.Position[0] = Position.x;
                            J.Position[1] = Position.y;
                            J.Position[2] = Position.z;
                            J.Velocity[0] = Velocity.x;
                            J.Velocity[1] = Velocity.y;
                            J.Velocity[2] = Velocity.z;
                            J.Acceleration[0] = Acceleration.x;
                            J.Acceleration[1] = Acceleration.y;
                            J.Acceleration[2] = Acceleration.z;
                            return J;
                        };
                        for (int I = 0; I < 64; ++I)
                        {
                            double Begin = MergerStart + 0.25 * I, End = Begin + 0.25;
                            Added.emplace_back(Begin, End, Cartesian(Begin), Cartesian(End));
                        }
                        MergerCenter = {B.Position[9], B.Position[10], B.Position[11]};
                        KickVelocity = {B.Velocity[9], B.Velocity[10], B.Velocity[11]};
                        break;
                    }
                }
                double Factor = Error > 0.0 ? 0.9 * std::pow(Error, -0.2) : 5.0;
                Step *= std::clamp(Factor, 0.2, 5.0);
            }
            if (Forward)
            {
                ForwardStep = Step;
                Last = Current;
            }
            else
            {
                BackwardStep = Step;
                First = Current;
                std::reverse(Added.begin(), Added.end());
            }
            if (Added.empty()) return {};
            auto Data = std::make_shared<FHistoryData>();
            Data->Segments = std::move(Added);
            Data->Attempts = Attempts;
            Compress(*Data);
            if (std::isfinite(MergerEnd)) RemnantJet = Data->Segments.back().Evaluate(MergerEnd);
            return Data;
        }

        void Compress(FHistoryData& Data) const
        {
            const auto& Segments = Data.Segments;
            auto& Compressed = Data.Compressed;
            auto Split = [&](auto &&Self, std::size_t Begin, std::size_t End) -> void {
                if (Begin + 1 == End)
                {
                    Compressed.emplace_back(Segments[Begin], Model.PrimaryFraction);
                    return;
                }
                const auto &A = Segments[Begin];
                const auto &B = Segments[End - 1];
                FSegment Fit(A.Begin, B.End, A.Evaluate(A.Begin), B.Evaluate(B.End));
                bool Accepted = true;
                for (std::size_t I = Begin; I < End && Accepted; ++I)
                    for (double Fraction : {0.0, 0.5, 1.0})
                    {
                        double Time = std::lerp(Segments[I].Begin, Segments[I].End, Fraction);
                        auto Exact = Segments[I].Evaluate(Time), Value = Fit.Evaluate(Time);
                        bool Failed = false;
                        for (int K = 0; K < 14; ++K)
                        {
                            double Tolerance = K < 3 || (K >= 9 && K < 12) ? 2e-6 : 2e-8;
                            Failed = Failed || std::abs(Exact.Position[K] - Value.Position[K]) > Tolerance ||
                                     std::abs(Exact.Velocity[K] - Value.Velocity[K]) > 0.1 * Tolerance;
                        }
                        if (Failed)
                        {
                            Accepted = false;
                            break;
                        }
                    }
                if (Accepted)
                    Compressed.emplace_back(Fit, Model.PrimaryFraction);
                else
                {
                    auto Middle = Begin + (End - Begin) / 2;
                    Self(Self, Begin, Middle);
                    Self(Self, Middle, End);
                }
            };
            auto Append = [&](std::size_t Begin, std::size_t End) {
                // 合并多项式的端点不能被普通轨道拟合跨过。
                auto Plunge = std::lower_bound(Segments.begin() + Begin, Segments.begin() + End, MergerStart,
                    [](const FSegment &Segment, double Time) { return Segment.Begin < Time; });
                auto Middle = std::size_t(Plunge - Segments.begin());
                if (Begin < Middle) Split(Split, Begin, Middle);
                if (Middle < End) Split(Split, Middle, End);
            };
            if (!Segments.empty()) Append(0, Segments.size());
        }

        void Touch(FHistoryBlock& Block)
        {
            LastAccess = HistoryAccess.fetch_add(1, std::memory_order_relaxed) + 1;
            HotBlocks.erase(Block.Hot);
            HotBlocks.push_back(&Block);
            Block.Hot = std::prev(HotBlocks.end());
        }

        void TrimHistory(const FHistoryBlock* Protected = nullptr,
            std::size_t MaximumBytes = std::numeric_limits<std::size_t>::max())
        {
            auto Budget = std::min(HotBudget, MaximumBytes);
            for (auto* Block : HotBlocks)
            {
                if (HotBytes <= Budget) break;
                if (Block == Protected || Block == &Blocks.front() || Block == &Blocks.back()
                    || !Block->Data || Block->Data.use_count() > 1) continue;
                Block->Compressed = Block->Data->Compressed;
                HotBytes -= Block->Data->Bytes();
                HotBytes += Block->CompressedBytes();
                Block->Data.reset();
            }
            for (auto It = HotBlocks.begin(); HotBytes > Budget && It != HotBlocks.end();)
            {
                auto* Block = *It++;
                if (Block == Protected || Block == &Blocks.front() || Block == &Blocks.back() || Block->Data) continue;
                HotBytes -= Block->CompressedBytes();
                std::vector<FBoundedSegment>().swap(Block->Compressed);
                HotBlocks.erase(Block->Hot);
            }
        }

        void Attach(FHistoryBlock& Block, std::shared_ptr<const FHistoryData> Data)
        {
            if (!Block.Compressed.empty())
            {
                HotBytes -= Block.CompressedBytes();
                HotBlocks.erase(Block.Hot);
                std::vector<FBoundedSegment>().swap(Block.Compressed);
            }
            Block.Data = std::move(Data);
            HotBytes += Block.Data->Bytes();
            HotBlocks.push_back(&Block);
            Block.Hot = std::prev(HotBlocks.end());
            ++Revision;
            LastAccess = HistoryAccess.fetch_add(1, std::memory_order_relaxed) + 1;
            if (Registered) HistoryPublication.fetch_add(1, std::memory_order_relaxed);
            TrimHistory(&Block);
        }

        void Publish(FHistoryBlock Block, std::shared_ptr<const FHistoryData> Data)
        {
            if (Data)
            {
                Block.Begin = Data->Segments.front().Begin;
                Block.End = Data->Segments.back().End;
                Block.SegmentCount = unsigned(Data->Segments.size());
                Block.CompressedCount = unsigned(Data->Compressed.size());
            }
            bool Forward = Block.Forward;
            if (Forward) Blocks.push_back(std::move(Block));
            else Blocks.push_front(std::move(Block));
            auto& Published = Forward ? Blocks.back() : Blocks.front();
            if (!Published.Compressed.empty())
            {
                HotBytes += Published.CompressedBytes();
                HotBlocks.push_back(&Published);
                Published.Hot = std::prev(HotBlocks.end());
                ++Revision;
                if (Registered) HistoryPublication.fetch_add(1, std::memory_order_relaxed);
            }
            if (Data) Attach(Published, std::move(Data));
            else TrimHistory(&Published);
        }

        void Extend(double Target, bool Forward, unsigned MaximumAttempts = ~0u)
        {
            while (Forward ? Target > Last.Time && !std::isfinite(MergerEnd) : Target < First.Time)
            {
                if (!MaximumAttempts) break;
                FHistoryBlock Block;
                Block.Seed = Forward ? Last : First;
                Block.Step = Forward ? ForwardStep : BackwardStep;
                Block.Target = Target;
                Block.Forward = Forward;
                Block.Attempts = std::min(256u, MaximumAttempts);
                auto Data = Integrate(Target, Forward, Block.Attempts);
                if (!Data) break;
                MaximumAttempts -= Data->Attempts;
                Publish(std::move(Block), std::move(Data));
            }
        }

        void CollectRead(bool Wait)
        {
            if (!PendingRead.valid()) return;
            if (!Wait && PendingRead.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
            auto Data = PendingRead.get();
            auto* Block = Reading;
            Reading = nullptr;
            Attach(*Block, std::move(Data));
        }

        void RequestRead(FHistoryBlock& Block, bool Wait)
        {
            CollectRead(false);
            if (Block.Data) { Touch(Block); return; }
            if (PendingRead.valid())
            {
                if (!Wait) return;
                CollectRead(true);
                if (Block.Data) { Touch(Block); return; }
            }
            auto Seed = std::make_unique<FTrajectory>(Model, Block.Seed, InitialEnergy, PlanarSymmetry);
            Seed->ForwardStep = Seed->BackwardStep = Block.Step;
            double Target = Block.Target;
            bool Forward = Block.Forward;
            unsigned Attempts = Block.Attempts;
            Reading = &Block;
            PendingRead = SubmitHistoryWork(weak_from_this(),
                [Seed = std::move(Seed), Target, Forward, Attempts]() mutable {
                    return Seed->Integrate(Target, Forward, Attempts);
                });
            if (Wait) CollectRead(true);
        }

        void CollectExtension(bool Wait)
        {
            CollectRead(false);
            if (!PendingExtension.valid()) return;
            if (!Wait && PendingExtension.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
            auto Added = PendingExtension.get();
            if (PendingForward)
            {
                Last = Added->Last;
                ForwardStep = Added->ForwardStep;
                if (std::isfinite(Added->MergerEnd))
                {
                    MergerStart = Added->MergerStart;
                    MergerEnd = Added->MergerEnd;
                    FinalAngular = Added->FinalAngular;
                    MergerCenter = Added->MergerCenter;
                    KickVelocity = Added->KickVelocity;
                    FinalEnergy = Added->FinalEnergy;
                    RemnantJet = Added->RemnantJet;
                }
            }
            else
            {
                First = Added->First;
                BackwardStep = Added->BackwardStep;
            }
            auto PublishBlock = [&](FHistoryBlock& Block) {
                auto Data = std::move(Block.Data);
                Publish(std::move(Block), std::move(Data));
            };
            if (PendingForward)
                for (auto& Block : Added->Blocks) PublishBlock(Block);
            else
                for (auto It = Added->Blocks.rbegin(); It != Added->Blocks.rend(); ++It) PublishBlock(*It);
        }

        FHistoryBlock& BlockAt(double Time)
        {
            auto It = std::lower_bound(Blocks.begin(), Blocks.end(), Time,
                [](const auto& Block, double Value) { return Block.End < Value; });
            return It == Blocks.end() ? Blocks.back() : *It;
        }

        void Ensure(double Begin, double End)
        {
            CollectExtension(false);
            if (Begin < First.Time)
            {
                if (PendingExtension.valid() && !PendingForward) CollectExtension(true);
                if (Begin < First.Time) Extend(Begin - 16384.0, false);
            }
            if (End > Last.Time && !std::isfinite(MergerEnd))
            {
                if (PendingExtension.valid() && PendingForward) CollectExtension(true);
                if (End > Last.Time && !std::isfinite(MergerEnd)) Extend(End + 16384.0, true);
            }
            if (Begin == End && Begin < MergerEnd) RequestRead(BlockAt(Begin), true);
            Request(Begin, End);
        }

        // 显示请求不等待积分或冷块重建；全局覆盖与 CPU 热驻留是两个独立状态。
        void Request(double Begin, double End, bool Read = true)
        {
            CollectExtension(false);
            if (Read && Begin <= Blocks.back().End && End >= Blocks.front().Begin)
            {
                auto It = std::lower_bound(Blocks.begin(), Blocks.end(), Begin,
                    [](const auto& Block, double Value) { return Block.End < Value; });
                for (; It != Blocks.end() && It->Begin <= End; ++It)
                {
                    if (It->Data) Touch(*It);
                    else { RequestRead(*It, false); break; }
                }
            }
            if (PendingExtension.valid()) return;
            double Before = Begin - First.Time;
            double After = std::isfinite(MergerEnd) ? std::numeric_limits<double>::infinity() : Last.Time - End;
            if (std::min(Before, After) >= 8192.0) return;
            PendingForward = After < Before;
            bool Forward = PendingForward;
            auto Seed = std::make_unique<FTrajectory>(Model, Forward ? Last : First, InitialEnergy, PlanarSymmetry);
            Seed->ForwardStep = ForwardStep;
            Seed->BackwardStep = BackwardStep;
            double Target = Forward ? Last.Time + 4096.0 : First.Time - 4096.0;
            PendingExtension = SubmitHistoryWork(weak_from_this(),
                [Seed = std::move(Seed), Target, Forward]() mutable {
                    // Complete the bounded physical window in the worker; render cadence
                    // must not limit history progress to one integration block per frame.
                    Seed->Extend(Target, Forward);
                    return std::move(Seed);
                });
        }

        template<class F> void VisitBlocks(double Begin, double End, F&& Visit)
        {
            CollectExtension(false);
            auto It = std::lower_bound(Blocks.begin(), Blocks.end(), Begin,
                [](const auto& Block, double Value) { return Block.End < Value; });
            for (; It != Blocks.end() && It->Begin <= End; ++It) Visit(*It);
        }

        std::vector<std::shared_ptr<const FHistoryData>> ReadBlocks(double Begin, double End, bool Wait = false)
        {
            CollectExtension(false);
            std::vector<std::shared_ptr<const FHistoryData>> Result;
            auto It = std::lower_bound(Blocks.begin(), Blocks.end(), Begin,
                [](const auto& Block, double Value) { return Block.End < Value; });
            for (; It != Blocks.end() && It->Begin <= End; ++It)
            {
                RequestRead(*It, Wait);
                if (It->Data) Result.push_back(It->Data);
            }
            return Result;
        }

        std::size_t PackedSegmentCount() const
        {
            std::size_t Count = 0;
            for (const auto& Block : Blocks) Count += Block.CompressedCount;
            return Count;
        }

        double FirstSegmentEnd() const { return Blocks.front().Data->Segments.front().End; }
        double LastSegmentBegin() const { return Blocks.back().Data->Segments.back().Begin; }

        double AvailableTime(double Time, bool& Ready)
        {
            Request(Time, Time);
            Ready = Time >= First.Time && (Time >= MergerEnd
                || ((Time <= Last.Time || std::isfinite(MergerEnd)) && bool(BlockAt(Time).Data)));
            if (Ready)
            {
                if (Time < MergerEnd && !PendingRead.valid())
                {
                    auto It = std::lower_bound(Blocks.begin(), Blocks.end(), Time,
                        [](const auto& Block, double Value) { return Block.End < Value; });
                    if (It != Blocks.end())
                    {
                        // 连续查询进入块边缘时预读相邻历史，不等跨界后再停止相机推进。
                        double Margin = 0.25 * (It->End - It->Begin);
                        if (Time - It->Begin < Margin && It != Blocks.begin())
                        {
                            auto Previous = std::prev(It);
                            if (!Previous->Data) RequestRead(*Previous, false);
                        }
                        if (It->End - Time < Margin && std::next(It) != Blocks.end())
                        {
                            auto Next = std::next(It);
                            if (!Next->Data) RequestRead(*Next, false);
                        }
                    }
                }
                return Time;
            }
            double Nearest = First.Time, Distance = std::numeric_limits<double>::infinity();
            for (const auto* Block : HotBlocks)
            {
                if (!Block->Data) continue;
                double Candidate = std::clamp(Time, Block->Begin, Block->End);
                if (Candidate == Block->Begin && Block != &Blocks.front())
                    Candidate = std::nextafter(Candidate, Block->End);
                if (std::abs(Candidate - Time) < Distance)
                {
                    Nearest = Candidate;
                    Distance = std::abs(Candidate - Time);
                }
            }
            return Nearest;
        }

        const FSegment& SegmentAt(double Time)
        {
            auto& Block = BlockAt(Time);
            RequestRead(Block, true);
            const auto& Segments = Block.Data->Segments;
            auto It = std::lower_bound(Segments.begin(), Segments.end(), Time,
                [](const auto& Segment, double Value) { return Segment.End < Value; });
            return It == Segments.end() ? Segments.back() : *It;
        }

        std::pair<FVec, FVec> EvaluateCenter(double Time)
        {
            if (PlanarSymmetry) return {};
            Ensure(Time, Time);
            if (Time >= MergerEnd) return {MergerCenter + KickVelocity * (Time - MergerEnd), KickVelocity};
            const auto& Segment = SegmentAt(Time);
            double Dt = Segment.End - Segment.Begin, U = (Time - Segment.Begin) / Dt;
            const auto& C = Segment.Coefficients;
            FVec Position{}, Velocity{};
            double* X[] = {&Position.x, &Position.y, &Position.z};
            double* V[] = {&Velocity.x, &Velocity.y, &Velocity.z};
            for (unsigned I = 0; I < 3; ++I)
            {
                double Value = C[5][9 + I], Rate = 5.0 * Value;
                for (int K = 4; K >= 0; --K)
                {
                    Value = Value * U + C[K][9 + I];
                    if (K > 0) Rate = Rate * U + K * C[K][9 + I];
                }
                *X[I] = Value;
                *V[I] = Rate / Dt;
            }
            return {Position, Velocity};
        }

        FJet Evaluate(double Time)
        {
            Ensure(Time, Time);
            if (Time >= MergerEnd)
            {
                auto J = RemnantJet;
                for (int I = 0; I < 3; ++I)
                    J.Position[I] = J.Velocity[I] = J.Acceleration[I] = 0.0;
                for (int I = 9; I < 12; ++I)
                    J.Position[I] += (Time - MergerEnd) * J.Velocity[I];
                J.Position[12] = 1.0;
                return J;
            }
            return SegmentAt(Time).Evaluate(Time);
        }
    };

    using FKey = std::array<double, 20>;
    struct FKeyHash
    {
        std::size_t operator()(const FKey& Key) const
        {
            std::size_t Hash = 0;
            for (double Value : Key)
                Hash ^= std::hash<double>{}(Value) + std::size_t(0x9e3779b97f4a7c15ull)
                    + (Hash << 6) + (Hash >> 2);
            return Hash;
        }
    };
    struct FCacheEntry
    {
        std::weak_ptr<FTrajectory> Trajectory;
        unsigned Id = 0;
        std::shared_future<std::shared_ptr<FTrajectory>> Pending;
    };
    struct FModelRegistry
    {
        std::unordered_map<FKey, FCacheEntry, FKeyHash> Entries;
        std::size_t SweepBucket = 0;
        std::uint64_t TrimmedPublication = ~std::uint64_t(0);
        std::size_t HotBudget = 256 * 1024 * 1024;
        std::size_t LastHotBytes = 0;

        void SweepExpired()
        {
            // New models retire a bounded part of the lookup metadata. Physical
            // owners and in-flight readers alone determine trajectory lifetime.
            for (unsigned I = 0; I < 16; ++I)
            {
                if (SweepBucket >= Entries.bucket_count()) SweepBucket = 0;
                auto Bucket = SweepBucket++;
                for (auto It = Entries.begin(Bucket); It != Entries.end(Bucket);)
                {
                    auto Current = It++;
                    if (Current->second.Trajectory.expired() && !Current->second.Pending.valid())
                        Entries.erase(Current->first);
                }
            }
        }
    };
    inline FModelRegistry& Cache()
    {
        static FModelRegistry Registry;
        return Registry;
    }
    inline std::mutex &CacheMutex()
    {
        static std::mutex V;
        return V;
    }
    // Call on the trajectory owner thread, between completed read batches. The
    // registry only supplies weak identities; checkpoints and readers stay owned
    // by their trajectories. No scan is needed without a newly published block.
    inline void TrimHistoryCache()
    {
        auto Publication = HistoryPublication.load(std::memory_order_acquire);
        auto& Registry = Cache();
        if (Registry.TrimmedPublication == Publication) return;
        std::vector<std::weak_ptr<FTrajectory>> Completed;
        {
            std::lock_guard Lock(HistoryCompletionMutex);
            Completed.swap(CompletedHistories);
        }
        for (const auto& Owner : Completed)
            if (auto Model = Owner.lock()) Model->CollectExtension(false);
        std::vector<std::shared_ptr<FTrajectory>> Models;
        {
            std::lock_guard Lock(CacheMutex());
            Models.reserve(Registry.Entries.size());
            for (const auto& [Key, Entry] : Registry.Entries)
                if (auto Model = Entry.Trajectory.lock()) Models.push_back(std::move(Model));
        }
        std::size_t Bytes = 0;
        for (const auto& Model : Models) Bytes += Model->HotBytes;
        if (Bytes > Registry.HotBudget)
        {
            std::sort(Models.begin(), Models.end(), [](const auto& A, const auto& B) {
                return A->LastAccess < B->LastAccess;
            });
            for (const auto& Model : Models)
            {
                if (Bytes <= Registry.HotBudget) break;
                auto Before = Model->HotBytes;
                auto Excess = Bytes - Registry.HotBudget;
                Model->TrimHistory(nullptr, Excess < Before ? Before - Excess : 0);
                Bytes -= Before - Model->HotBytes;
            }
        }
        Registry.LastHotBytes = Bytes;
        Registry.TrimmedPublication = Publication;
    }

    inline std::pair<unsigned, std::shared_ptr<FTrajectory>> Get(double Fraction, FVec S1, FVec S2, double Charge,
                                                                 double Radius, double Energy, double Angular,
                                                                 bool Automatic = false)
    {
        FKey Key{Fraction,
                 S1.x,
                 S1.y,
                 S1.z,
                 S2.x,
                 S2.y,
                 S2.z,
                 Charge,
                 Radius,
                 Automatic ? 0.0 : Energy,
                 Automatic ? 0.0 : Angular,
                 Automatic ? 1.0 : 0.0};
        if (std::any_of(Key.begin(), Key.end(), [](double Value) { return !std::isfinite(Value); }))
            throw std::invalid_argument("Non-finite trajectory model key");
        std::shared_future<std::shared_ptr<FTrajectory>> Pending;
        std::shared_ptr<std::promise<std::shared_ptr<FTrajectory>>> Publish;
        unsigned Id = 0;
        {
            std::lock_guard Lock(CacheMutex());
            auto& Registry = Cache();
            auto& Entries = Registry.Entries;
            if (auto It = Entries.find(Key); It != Entries.end())
            {
                if (auto Value = It->second.Trajectory.lock()) return {It->second.Id, std::move(Value)};
                Id = It->second.Id;
                Pending = It->second.Pending;
            }
            if (!Pending.valid())
            {
                Registry.SweepExpired();
                static unsigned NextId = 1;
                Id = NextId++;
                Publish = std::make_shared<std::promise<std::shared_ptr<FTrajectory>>>();
                Pending = Publish->get_future().share();
                Entries.insert_or_assign(Key, FCacheEntry{{}, Id, Pending});
            }
        }
        // 相同模型共享构建任务；数值初始化和等待都不占用全局查找锁。
        if (!Publish) return {Id, Pending.get()};
        try
        {
            FEobOrbit Model;
            Model.PrimaryFraction = Fraction;
            Model.SymmetricMassRatio = Fraction * (1.0 - Fraction);
            Model.FirstSpin = S1;
            Model.SecondSpin = S2;
            Model.ChargeProduct = Charge;
            if (!(Radius > 3.0))
                throw std::invalid_argument("Initial binary separation must exceed 3M");
            auto Initial = Automatic ? Model.Datum(Radius, 0.0, Model.CircularAngular(Radius))
                                     : Model.Initial(Radius, Energy, Angular);
            auto Value = std::make_shared<FTrajectory>(Model, Initial);
            {
                std::lock_guard Lock(CacheMutex());
                auto& Entry = Cache().Entries.at(Key);
                Value->Registered = true;
                Entry.Trajectory = Value;
                Entry.Pending = {};
                HistoryPublication.fetch_add(1, std::memory_order_relaxed);
            }
            Publish->set_value(Value);
            return {Id, Value};
        }
        catch (...)
        {
            Publish->set_exception(std::current_exception());
            std::lock_guard Lock(CacheMutex());
            Cache().Entries.erase(Key);
            throw;
        }
    }
} // namespace Npgs::World::Binary::Conic

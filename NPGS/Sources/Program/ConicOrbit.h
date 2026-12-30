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
#include <numeric>
#include <mutex>
#include <tuple>
#include <unordered_map>
#include <type_traits>
#include "Engine/Core/Runtime/Threads/ThreadPool.h"

// Object trajectory: G=c=M=1; canonical momenta per reduced mass.
// EOB with 5PN-level A, NLO spin squared and a noncircular GW reaction.
// EOB state and integrator steps stay canonical. The C2 trajectory cache uses outgoing KS time.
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
        bool LimitCaptureApocenter = true, QuasiCircular = false;
        FVec FirstSpin{}, SecondSpin{}; // S_i / M^2, in the object's inertial axes.
        FVec InitialNormal{0, 1, 0}, InitialRadial{-1, 0, 0};

        double Contact = 3.0, CircularWeight = 0.0, CircularResponse = 0.0;
        double OpticalPhase = 0.0, StrongPhase = 0.0;
        double Contraction = 0.0, CounterWeight = 0.0;

        // Use the launch state once. All subsequent history blocks use the same event
        // and the same outgoing map, including blocks regenerated from cold storage.
        void SetContact(const FState& State, double E)
        {
            const double X = PrimaryFraction, Y = 1.0 - X;
            const auto A = FirstSpin / X, B = SecondSpin / Y;
            const double A2 = Dot(A, A) / (X * X), B2 = Dot(B, B) / (Y * Y);
            // This lower bound on max(chi_i^2 + Q_i^2) uses only the shared charge
            // product. Fade the extrapolated fit without modifying either spin.
            const double Bound = std::max({A2, B2, 0.5 * (A2 + B2) + std::abs(ChargeProduct)});
            const double Excess = std::max(0.0, Bound - 1.0);
            const double Response = 1.0 / (1.0 + 32.0 * Excess * Excess * Excess);

            auto N = InitialNormal / Length(InitialNormal);
            double Encounter = 3.0;
            CircularWeight = 1.0;
            if (!QuasiCircular)
            {
                Encounter = 3.0 - Response * (3.0 - EncounterRadius(State, A + B, E));

                // The same circular state can be specified by E,L. In Kepler units
                // p_r and the radial force give its two eccentricity components.
                auto Position = Read(State, 0), P = Read(State, 3);
                double R = Length(Position), Angular = Dot(Cross(Position, P), N);
                double Pr = Dot(Position, P) / R;
                CircularWeight = 0.0;
                if (Angular != 0.0 && R * Pr * Pr < 0.0625)
                {
                    // Near electrostatic balance, even a radial launch can
                    // have tiny acceleration. Measure the residual relative to
                    // the two supporting terms. Scale -> 1 - q1 q2 on a weak-
                    // field circular orbit and stays exactly one without charge.
                    auto [Radial, Tangential] = RadialTerms(R, Angular);
                    double Balance = R * R * (Radial + Tangential);
                    double Scale = 1.0;
                    if (ChargeProduct > 0.0)
                    {
                        double Support = 0.5 * R * R * (std::abs(Radial) + std::abs(Tangential));
                        Scale = Support / (Support + ChargeProduct);
                    }
                    double Norm = Scale * Scale;
                    double Error = R * Pr * Pr * Scale + Balance * Balance;
                    if (16.0 * Error < Norm)
                    {
                        double Window = 1.0 - 16.0 * Error / Norm;
                        CircularWeight = Window * Window * Window;
                    }
                    if (Angular < 0.0) N = N * (-1.0);
                }
            }

            // Low-order interpolation to the first common apparent horizon in the
            // SXS clock comparison. This is an EOB coordinate radius, not a horizon.
            const double K = 4.0 * SymmetricMassRatio;
            const double Projected = Dot(FirstSpin + SecondSpin, N) / (1.0 - 2.0 * SymmetricMassRatio);
            const double Spin = Projected / (1.0 + Excess * Excess * Excess);
            const double Correction = 0.32 + Spin * (0.71 * std::sqrt(K) + Spin * (0.225 - 0.18 * Spin));

            // At large mass ratio allow an extreme prograde inspiral to continue
            // inside the quasi-stable branch. The reverse shift keeps the plunge
            // outside the turn of the outgoing azimuth for retrograde orbits.
            const double S2 = Spin * Spin, S4 = S2 * S2, S8 = S4 * S4;
            const double U = Spin > 0.0 ? S8 * S8 : S8;
            const double Shift = (Spin > 0.0 ? 1.0 : -0.37) * (2.0 * U) / (1.0 + U * U);
            const double Depth = 0.37 + K * Correction + (1.0 - K) * (1.0 - K) * Shift;
            Contact = std::lerp(Encounter, 3.0 - Response * Depth, CircularWeight);

            // Finite-mass readout for superposed fields. The amplitude is set
            // by the intrinsic binary parameters, independent of the observer.
            CircularResponse = CircularWeight * Response;
            const double Transport = CircularResponse * (1.2 * K) / (K + 0.2);
            const double Weight = 1.0 + Spin;
            OpticalPhase = Transport * Weight * Weight * Weight / (1.0 + 4.0 * S4);
            StrongPhase = Transport * (1.0 - K) * 0.1 * (1.0 - Spin);
            Contraction = CircularResponse * 0.135 * K * K * K / (1.0 + S2);

            // A delayed transfer of the anti-aligned spins can leave the
            // near field with too little orbital angular momentum. Retain
            // the inertia radius longer, with a cubic onset at zero spin.
            double Anti = std::max(0.0, -Spin);
            CounterWeight = 0.21 * CircularResponse * K * K * K * Anti * Anti * Anti;
        }

        // A grazing trajectory can turn inside r=3. Resolve the turning point
        // before declaring capture, using the signed angular momentum at launch.
        double EncounterRadius(const FState& State, FVec Spin, double E) const
        {
            const auto L = Cross(Read(State, 0), Read(State, 3));
            const double L2 = Dot(L, L);
            const double Nu = SymmetricMassRatio;
            const double Gamma = 1.0 + E * (1.0 + 0.5 * Nu * E);
            const double K = Gamma * (1.0 + Nu * E);

            // Keep the spin projection in the fit's domain for naked sources.
            // For z >= 0, 1 + 4 z^3/27 - z = (2 z - 3)^2 (z + 3)/27.
            const double Z = std::max(0.0, Dot(Spin, Spin) - 1.0) * L2 / (K * K);
            const double Support = Dot(Spin, L) / std::sqrt(L2 + K * K * (1.0 + (4.0 / 27.0) * Z * Z * Z));
            const double Depth = (1.0 + Support) * (0.7 - (0.35 - Nu) * (1.0 - Support));

            // At zero angular momentum there is no centrifugal turning point.
            // The extremal prograde test-particle threshold is L/gamma=2.
            const double B2 = L2 / (4.0 * K * K);
            if (B2 >= 1.0) return 3.0 - Depth;
            return 3.0 - Depth * B2 * (3.0 + B2 * (B2 - 3.0));
        }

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

        static double LogValue(double X) { return std::log(X); }
        static FDual LogValue(FDual X) { return {std::log(X.Value), X.Derivative / X.Value}; }
        static double ExpMinusOne(double X) { return std::expm1(X); }
        static FDual ExpMinusOne(FDual X)
        {
            double Y = std::expm1(X.Value);
            return {Y, (Y + 1.0) * X.Derivative};
        }
        static double CubeRoot(double X)
        {
            // [3/3] Pade at x=1, composed once with the cubic Halley formula.
            // Its initial relative error e is bounded by 7.27e-6 on [1/2,2].
            // For z=1+e the combined formula has error e^3*(z+1)/(2*z^3+1).
            if (X < 0.5 || X > 2.0)
                return std::cbrt(X);
            double A = 2.0 + X * (30.0 + X * (42.0 + 7.0 * X));
            double B = 7.0 + X * (42.0 + X * (30.0 + 2.0 * X));
            double Y = A / B, C = Y * Y * Y;
            return Y * (C + 2.0 * X) / (2.0 * C + X);
        }
        static FDual CubeRoot(FDual X)
        {
            double Y = CubeRoot(X.Value);
            return {Y, X.Derivative / (3.0 * Y * Y)};
        }

        static double PowerFiveThirds(double X)
        {
            double Y = CubeRoot(X);
            return X * Y * Y;
        }
        static FDual PowerFiveThirds(FDual X)
        {
            double Y = CubeRoot(X.Value);
            return {X.Value * Y * Y, (5.0 / 3.0) * Y * Y * X.Derivative};
        }

        // Logarithmic 5PN-level A, Pade [1/5]. The coefficients also depend on ln w.
        // Use the effective a6 from Balmelli & Damour (2015), section II B.
        template <typename T> std::array<T, 2> OrbitalA(T W) const
        {
            constexpr double Pi = 3.14159265358979323846;
            constexpr double EulerGamma = 0.57721566490153286, Ln2 = 0.693147180559945309;
            constexpr double A4 = 94.0 / 3.0 - 41.0 * Pi * Pi / 32.0;
            constexpr double A50 = 2275.0 * Pi * Pi / 512.0 - 4237.0 / 60.0 +
                                   128.0 * EulerGamma / 5.0 + 256.0 * Ln2 / 5.0;
            constexpr double A51 = 41.0 * Pi * Pi / 32.0 - 221.0 / 6.0;
            double Nu = SymmetricMassRatio;
            double A5Log = 64.0 / 5.0, A6Log = -7004.0 / 105.0 - 144.0 * Nu / 5.0;
            double A6Cal = 81.38 + Nu * (-1330.6 + 3097.3 * Nu);
            T Log = LogValue(W);
            T A5 = A50 + A51 * Nu + A5Log * Log, A6 = A6Cal + A6Log * Log;
            T InvD1 = 1.0 / (32.0 - Nu * (24.0 + 4.0 * A4 + A5));
            T D1 = Nu * (16.0 + 4.0 * A4 + 2.0 * A5 + A6 - 4.0 * Nu) * InvD1;
            T D3 = 4.0 * D1 - 2.0 * Nu;
            T D4 = (8.0 - 2.0 * Nu) * D1 - Nu * (4.0 + A4);
            T D5 = (16.0 - Nu * (8.0 + A4)) * D1 - Nu * (8.0 + 2.0 * A4 + A5);
            T Den = 1.0 + W * (D1 + W * (2.0 * D1 + W * (D3 + W * (D4 + W * D5))));
            T InvDen = 1.0 / Den;
            T A = (1.0 + (D1 - 2.0) * W) * InvDen;

            T D1Log = Nu * (2.0 * A5Log + A6Log + A5Log * D1) * InvD1;
            T D4Log = (8.0 - 2.0 * Nu) * D1Log;
            T D5Log = (16.0 - Nu * (8.0 + A4)) * D1Log - Nu * A5Log;
            T Slope = D1 + D1Log + W * (4.0 * D1 + 2.0 * D1Log + W * (3.0 * D3 + 4.0 * D1Log +
                      W * (4.0 * D4 + D4Log + W * (5.0 * D5 + D5Log))));
            return {A, (D1 - 2.0 + D1Log - A * Slope) * InvDen};
        }

        template <typename T> struct FEobDerivative
        {
            T Au{}, B{}, Bu{};
            T GS{}, GT{}, GuS{}, GuT{};
            FVector<T> Kerr{}, Star{};

            T Energy{}, Real{}, Effective{};
            FVector<T> Velocity{}, Force{}, SpinRate1{}, SpinRate2{};
        };

        struct FQuadratic
        {
            double AA, AB, BB;

            template <typename T> T Evaluate(T A2, T ABProduct, T B2) const
            {
                return AA * A2 + AB * ABProduct + BB * B2;
            }
        };

        // H(x,p,S) = H(u, n, pr, L, S). Keep p canonical even when using p_r* inside H.
        // Balmelli & Damour 2015, (2.5), (2.70)-(2.81), (3.2), with a 5PN-level A.
        template <bool Differentiate, typename T>
        FEobDerivative<T> Dynamics(T U, FVector<T> N, FVector<T> X, FVector<T> P,
                                   FVector<T> L, T Pr, FVector<T> S1, FVector<T> S2) const
        {
            const double Nu = SymmetricMassRatio, Nu2 = Nu * Nu;
            const double M1 = PrimaryFraction, M2 = 1.0 - M1;
            const double I1 = 1.0 / M1, I2 = 1.0 / M2;
            const FQuadratic QA{3.0 * Nu * M1 - 0.5 * Nu2, 2.0 * Nu - Nu2, 3.0 * Nu * M2 - 0.5 * Nu2};
            const FQuadratic QN{2.0 * Nu * M1 + 2.5 * Nu2, 3.0 * Nu - 7.0 * Nu2, 2.0 * Nu * M2 + 2.5 * Nu2};
            const FQuadratic QB{9.0 * Nu * M1 - 3.75 * Nu2, 6.0 * Nu + 4.5 * Nu2, 9.0 * Nu * M2 - 3.75 * Nu2};

            auto Chi1 = S1 * T(I1 * I1), Chi2 = S2 * T(I2 * I2);
            auto Spin = S1 + S2, Star = (Chi1 + Chi2) * T(Nu), Kerr = Spin + Star;
            T C11 = Dot(Chi1, Chi1), C12 = Dot(Chi1, Chi2), C22 = Dot(Chi2, Chi2);
            T N1 = Dot(N, Chi1), N2 = Dot(N, Chi2);
            T Aq = QA.Evaluate(C11, C12, C22), Bq = QB.Evaluate(C11, C12, C22);
            T An = QN.Evaluate(N1 * N1, N1 * N2, N2 * N2);
            T Bn = QB.Evaluate(N1 * N1, N1 * N2, N2 * N2);

            T U2 = U * U, U3 = U2 * U, U4 = U2 * U2;
            T A2 = Dot(Kerr, Kerr), Axis = Dot(N, Kerr), Z = U2 * Axis * Axis;
            T E = 1.0 + 2.0 * U, G = 1.0 + E * A2 * U2; // G = rc^2 / r^2
            T Delta = 1.0 - 2.0 * U + A2 * U2;
            T M = 1.0 / (G + Delta * Z);
            T InverseG = 1.0 / Root(G), W = U * InverseG, W2 = W * W, W4 = W2 * W2;

            const double Q4 = 2.0 * Nu * (4.0 - 3.0 * Nu);
            auto [Aorb, dAorbW] = OrbitalA(W);
            T InvD = 1.0 + Nu * W2 * (6.0 + 2.0 * (26.0 - 3.0 * Nu) * W);
            T InvE = 1.0 / E, Factor = Aorb * InvE, Base = Factor * (1.0 + 2.0 * W);
            T Equator = Base + Factor * W4 * Aq;
            T Polar = 1.0 + Z - An * U4;
            T A = Equator * Polar * G * M;

            // Split the kinetic part into pr^2 and L^2/r^2. No polar or zero-L divisions.
            T Bare = 1.0 / (1.0 + Z), Bp = 1.0 / (1.0 + Z + Bn * U3);
            T Radial = Base * InvD * (G + Bq * U3) - 1.0;
            T B = Bp + Bare * Radial;
            T Angular = -Bare * U2 * M * (E + Z);
            T Projection = Dot(L, Kerr), L2 = Dot(L, L);
            T Kinetic = Bp * L2 + Angular * Projection * Projection;
            T Y = A * B * Pr * Pr;
            // At high radial momentum a bare p_r*^4 term would dominate even Y.
            // The positive rational continuation Q (1+Q)/(1+Q+Q²) = Q + O(Q³)
            // leaves the known PN orders unchanged. Keep its derivatives in the force.
            T Q = Q4 * W2 * Y * Y;
            T InvQ = 1.0 / (1.0 + Q + Q * Q);
            T Terms = 1.0 + U2 * Kinetic + Q * (1.0 + Q) * InvQ;
            T Orbital = Root(Y + A * Terms);

            // Inverse NNLO gyro factors, Damour & Nagar 2014, (39)-(56).
            // Resum c02*y + c04*y^2 as [1/1] since c04 < 0 would give a pole at high pr.
            const double S10 = 5.0 * Nu / 16.0, S20 = 51.0 * Nu / 8.0 + 41.0 * Nu2 / 256.0;
            const double S02 = 27.0 * Nu / 16.0, S12 = 12.0 * Nu - 49.0 * Nu2 / 128.0;
            const double SRatio = (5.0 - 169.0 * Nu / 16.0) / 27.0;
            const double T10 = 0.75 + 0.5 * Nu, T20 = 27.0 / 16.0 + 29.0 * Nu / 4.0 + 3.0 * Nu2 / 8.0;
            const double T02 = 1.25 + 1.5 * Nu, T12 = 4.0 + 11.0 * Nu - 7.0 * Nu2 / 8.0;
            const double T04 = 5.0 / 48.0 + 25.0 * Nu / 12.0 + 3.0 * Nu2 / 8.0;

            // Symmetric part of the TEOBResumS c3 fit (2018), with the inverse denominator
            // expanded to quadratic order. The smooth projection tends to zero as L -> 0
            // and reduces to the signed aligned component on a Newtonian circular orbit.
            T RatioL = L2 * U;
            T InvRatio = 1.0 / (1.0 + RatioL), ScaleL = 2.0 * Root(U) * InvRatio;
            T Aligned = Projection * ScaleL;
            constexpr double N1Fit = -1.174839, N2Fit = 0.354064, DFit = 0.151961;
            T Numerator = 1.0 + Aligned * (N1Fit + Aligned * N2Fit);
            T DenInv = 1.0 + DFit * Aligned * (1.0 + DFit * Aligned);
            T S30 = Nu * 43.371638 * Numerator * DenInv;
            T S30Prime = Nu * 43.371638 * ((N1Fit + 2.0 * N2Fit * Aligned) * DenInv +
                          Numerator * DFit * (1.0 + 2.0 * DFit * Aligned));
            T T30 = S30 + 135.0 / 32.0;
            constexpr double T40 = 2835.0 / 256.0;

            T Resum = 1.0 / (1.0 + SRatio * Y);
            T IS = 1.0 / (1.0 + W * (S10 + W * (S20 + S30 * W)) + Y * (S02 * Resum + S12 * W));
            T IT = 1.0 / (1.0 + W * (T10 + W * (T20 + W * (T30 + W * T40))) + Y * (T02 + T12 * W + T04 * Y));
            T GS = 2.0 * U3 * M * IS, GT = 1.5 * W2 * W * IT;
            T LS = Dot(L, Spin), LT = Dot(L, Star);
            T Effective = Orbital + GS * LS + GT * LT;
            T Real = Root(1.0 + 2.0 * Nu * (Effective - 1.0));

            FEobDerivative<T> Result;
            Result.Effective = Effective;
            Result.Real = Real;
            if constexpr (!Differentiate)
            {
                Result.Energy = 2.0 * (Effective - 1.0) / (Real + 1.0) + ChargeProduct * U;
                return Result;
            }

            // Reverse the scalar chain once. Each dX is the partial derivative of the reduced H.
            T Inverse = 1.0 / Real, H = 0.5 * Inverse / Orbital;
            T dS = -GS * LS * IS * Inverse, dT = -GT * LT * IT * Inverse;
            T Response = (1.0 + 2.0 * Q) * InvQ * InvQ;
            T dY = H * (1.0 + 2.0 * A * Q4 * W2 * Y * Response) +
                   dS * (S02 * Resum * Resum + S12 * W) + dT * (T02 + T12 * W + 2.0 * T04 * Y);
            T dPr = 2.0 * A * B * Pr * dY;
            T dA = H * Terms + dY * B * Pr * Pr, dB = dY * A * Pr * Pr;
            T dKinetic = H * A * U2;
            T dAngular = dKinetic * Projection * Projection;
            T dBare = dB * Radial - dAngular * U2 * M * (E + Z);
            T dBpDen = -(dB + dKinetic * L2) * Bp * Bp;
            T dRadial = dB * Bare, dPolar = dA * Equator * G * M;
            T dEquator = dA * Polar * G * M;
            T dBase = dEquator + dRadial * InvD * (G + Bq * U3);
            T dInvD = dRadial * Base * (G + Bq * U3);
            T dFactor = dBase * (1.0 + 2.0 * W) + dEquator * W4 * Aq;
            T dAq = dEquator * Factor * W4, dAn = -dPolar * U4;
            T dBq = dRadial * Base * InvD * U3, dBn = dBpDen * U3;

            T dInvDW = Nu * W * (12.0 + 6.0 * (26.0 - 3.0 * Nu) * W);

            // Local circular proxy at the same radius. Freeze spins and the higher-order c3 fit.
            // At fixed spin let H0=sqrt(A (1+B L^2))+G L, B=1/rc^2. Substituting
            // b=L/sqrt(A (1+B L^2)) into dH0/du=0 leaves A B' b^2 + 2G' b + A'/A = 0.
            T InvG = InverseG * InverseG, Wu = (1.0 - A2 * U3) * InverseG * InvG;
            T Au = (dAorbW * (1.0 + 2.0 * W + W4 * Aq) + Aorb * (2.0 + 4.0 * W * W2 * Aq)) * Wu;
            Result.Au = (Au - 2.0 * Equator) * InvE;
            Result.B = W2;
            Result.Bu = 2.0 * W * Wu;
            T ScalarS = 1.0 / (1.0 + W * (S10 + W * (S20 + W * S30)));
            T ScalarT = 1.0 / (1.0 + W * (T10 + W * (T20 + W * (T30 + W * T40))));
            T CouplingS = 2.0 * U * W2 * ScalarS;
            T CouplingT = 1.5 * W * W2 * ScalarT;
            T DuS = 2.0 * (W2 + U * Result.Bu) * ScalarS -
                    CouplingS * ScalarS * Wu * (S10 + W * (2.0 * S20 + W * 3.0 * S30));
            T DuT = 4.5 * W2 * Wu * ScalarT - CouplingT * ScalarT * Wu *
                    (T10 + W * (2.0 * T20 + W * (3.0 * T30 + W * 4.0 * T40)));
            Result.Kerr = Kerr;
            Result.Star = Star;
            Result.GS = CouplingS;
            Result.GT = CouplingT - CouplingS;
            Result.GuS = DuS;
            Result.GuT = DuT - DuS;

            T dW = dS * (S10 + W * (2.0 * S20 + 3.0 * S30 * W) + S12 * Y) +
                   dT * (T10 + W * (2.0 * T20 + W * (3.0 * T30 + W * 4.0 * T40)) + T12 * Y) +
                   4.5 * W2 * IT * LT * Inverse + 2.0 * H * A * Q4 * W * Y * Y * Response +
                   2.0 * Factor * (dBase + 2.0 * dEquator * Aq * W * W2) +
                   dFactor * dAorbW * InvE + dInvD * dInvDW;
            T dM = 2.0 * U3 * IS * LS * Inverse + dA * Equator * Polar * G -
                   dAngular * Bare * U2 * (E + Z);
            T dMDen = -dM * M * M;
            T dG = dMDen + dA * Equator * Polar * M + dRadial * Base * InvD - 0.5 * dW * W * InvG;
            T dE = -dFactor * Factor * InvE - dAngular * Bare * U2 * M + dG * A2 * U2;
            T dDelta = dMDen * Z, dA2 = U2 * (dG * E + dDelta);
            T dZ = dMDen * Delta + dPolar + dBpDen - dBare * Bare * Bare - dAngular * Bare * U2 * M;
            T dU = ChargeProduct + 2.0 * (dE - dDelta) + 2.0 * U * (A2 * (dG * E + dDelta) +
                   dZ * Axis * Axis + H * A * Kinetic - dAngular * Bare * M * (E + Z)) + dW * InverseG +
                   U2 * (6.0 * M * IS * LS * Inverse + 3.0 * (dBpDen * Bn + dRadial * Base * InvD * Bq)) -
                   4.0 * U3 * dPolar * An;

            T dN1 = dAn * (2.0 * QN.AA * N1 + QN.AB * N2) + dBn * (2.0 * QB.AA * N1 + QB.AB * N2);
            T dN2 = dAn * (2.0 * QN.BB * N2 + QN.AB * N1) + dBn * (2.0 * QB.BB * N2 + QB.AB * N1);
            T dAxis = 2.0 * dZ * Axis * U2, dProjection = 2.0 * dKinetic * Angular * Projection;

            T dAligned = (dS + dT) * W * W2 * S30Prime;
            T dRatioL = -Aligned * dAligned * InvRatio;
            dU = dU - 0.5 * (1.0 - RatioL) * dRatioL / U;
            dProjection = dProjection + ScaleL * dAligned;

            auto dL = L * (2.0 * (dKinetic * Bp + U * dRatioL)) + Kerr * dProjection +
                      (Spin * GS + Star * GT) * Inverse;
            auto dN = Kerr * dAxis + Chi1 * dN1 + Chi2 * dN2;
            Result.Velocity = N * dPr + Cross(dL, X);
            Result.Force = N * (U2 * dU + U * Dot(N, dN)) - (dN + (P - N * Pr) * dPr) * U + Cross(dL, P);

            // Self-parallel terms vanish in the spin brackets. S_i/M^2 carries an extra factor nu.
            T dCross = dAq * QA.AB + dBq * QB.AB;
            auto dKerr = Kerr * (2.0 * dA2) + N * dAxis + L * dProjection;
            auto Omega1 = L * ((GS + GT * (M2 * I1)) * Inverse) + dKerr * T(I1) +
                          (N * dN1 + Chi2 * dCross) * T(I1 * I1);
            auto Omega2 = L * ((GS + GT * (M1 * I2)) * Inverse) + dKerr * T(I2) +
                          (N * dN2 + Chi1 * dCross) * T(I2 * I2);
            Result.SpinRate1 = Cross(Omega1, S1) * T(Nu);
            Result.SpinRate2 = Cross(Omega2, S2) * T(Nu);
            return Result;
        }

        // Dominant (2,+/-2) pair, x = |Omega|^(2/3). Spin projections appear
        // multiplied by Omega. The analytic radial limit requires no orbital axis.
        template <typename T>
        T WaveFactor(T X, T Omega, T Axis, T Star, T Real, T Effective) const
        {
            constexpr double Pi = 3.14159265358979323846;
            constexpr double EulerLog4 = 1.96351002602142348;
            const double Nu = SymmetricMassRatio, Nu2 = Nu * Nu;
            const double C2 = 55.0 * Nu / 84.0 - 43.0 / 42.0;
            const double C4 = 19583.0 * Nu2 / 42336.0 - 33025.0 * Nu / 21168.0 - 20555.0 / 10584.0;
            const double C6 = 10620745.0 * Nu2 * Nu / 39118464.0 - 6292061.0 * Nu2 / 3259872.0 +
                              41.0 * Pi * Pi * Nu / 192.0 - 48993925.0 * Nu / 9779616.0 + 1556919113.0 / 122245200.0;
            T EulerLog = EulerLog4 + 0.5 * LogValue(X);
            T C8 = 9202.0 * EulerLog / 2205.0 - 387216563023.0 / 160190110080.0;
            T C10 = 439877.0 * EulerLog / 55566.0 - 16094530514677.0 / 533967033600.0;
            T Orbital = 1.0 + X * (C2 + X * (C4 + X * (C6 - 428.0 * EulerLog / 105.0 + X * (C8 + X * C10))));
            // Omega.Kerr = Omega.(chi_s + delta*chi_a); Omega.Star = 2*nu*Omega.chi_s.
            T Odd = (Star - 2.0 * Axis) / 3.0 +
                    X * ((100.0 / 63.0 + 209.0 * Nu / 252.0) * Star - (34.0 / 21.0 + 19.0 * Nu / 42.0) * Axis);
            T Rho = Orbital + Odd + 0.5 * Axis * Axis / X;
            T K = 2.0 * Real * Omega, K2 = K * K, Y = (4.0 * Pi) * K;
            T Tail = Y * (1.0 + 4.0 * K2) * (1.0 + K2) / (-ExpMinusOne(-Y));
            T Amplitude = Effective * Rho * Rho;
            return Amplitude * Amplitude * Tail;
        }

        // Instantaneous mass-quadrupole losses in a gauge with zero Schott energy.
        // The radial and tangential cross terms cancel in v.F; the tangential term
        // always removes angular momentum along the instantaneous rotation axis.
        template <typename T>
        FVector<T> Dissipation(T U, FVector<T> N, FVector<T> Velocity, T Dr, T R, T L2,
                                const FEobDerivative<T>& Flow, T Radiation) const
        {
            auto Rotation = Cross(N, Velocity) * U;
            auto Tangent = Velocity - N * Dr;
            T Omega2 = Dot(Rotation, Rotation);
            T U2 = U * U, Vt2 = Dot(Tangent, Tangent);
            T Eccentric, Quasi = 0.0;

            if (Scalar(Omega2) > 0.0)
            {
                T Omega = Root(Omega2);
                T Axis = Dot(Rotation, Flow.Kerr), Star = Dot(Rotation, Flow.Star);
                T InverseOmega = 1.0 / Omega;
                T Shift = (Axis * Flow.GS + Star * Flow.GT) * InverseOmega;
                T Slope = (Axis * Flow.GuS + Star * Flow.GuT) * InverseOmega;
                T Discriminant = Slope * Slope - Flow.Bu * Flow.Au;
                if (Scalar(Discriminant) > 0.0 && Scalar(Flow.Bu) > 0.0)
                {
                    T Circular = (Shift + Flow.B * (Root(Discriminant) - Slope) / Flow.Bu) / Flow.Real;
                    T C = Circular * Circular * R * R * R;
                    T P = Vt2 * R, Q = Dr * Dr * R;
                    T E = (P - C) * (P - C) + P * Q;

                    // e^2 = E/C^2 is the Kepler eccentricity squared, using Omega_c.
                    // The eccentric share e^4 / (u + e^4) preserves the Newtonian limit.
                    // Cancel powers of C algebraically before taking the cube root.
                    T Blend = 1.0 / (U * C * C * C * C + E * E);
                    Eccentric = E * E * Blend;
                    T X = U * CubeRoot(Omega2 * R * R * R);
                    T Vphi4 = U * Blend * Vt2 * Vt2 * PowerFiveThirds(C);
                    T F22 = WaveFactor(X, Omega, Axis, Star, Flow.Real, Flow.Effective);

                    // The 1PN difference of the summed flux and (2,+/-2) alone.
                    double Nu = SymmetricMassRatio;
                    T Multipoles = 1.0 + (155.0 / 112.0) * (1.0 - 4.0 * Nu) * X;
                    // Interpolate the finite-mass residual between the two circular limits.
                    T NonCircular = (1.0 - 2.0 * Nu) * C + 2.0 * Nu * P;
                    Quasi = Vphi4 * F22 * Multipoles * NonCircular;
                }
                else
                {
                    // No real increasing circular branch. Retain only the eccentric quadrupole.
                    Eccentric = 1.0;
                }
            }
            else
            {
                Eccentric = 1.0 / (1.0 + U);
            }

            T Radial = Dr * (U2 - 9.0 * Eccentric * U * Vt2);
            T Angular = 12.0 * (Quasi + Eccentric * (U2 + 0.75 * U * Dr * Dr));

            // A hyperbolic orbit can have zero radial speed and nearly circular
            // instantaneous frequency at periapsis. Its excess energy distinguishes
            // that turn from a bound inspiral. The cubic weight joins through C2.
            if (Scalar(Flow.Effective) > 1.0)
            {
                T Excess = (Flow.Effective - 1.0) * (Flow.Effective + 1.0);
                T Z = Excess * L2;
                T Z3 = Z * Z * Z;
                T Weight = Z3 / (U2 * U + Z3);

                // Rational finite-energy corrections to the leading quadrupole.
                // The mixed terms cancel in v.F, so the work stays nonpositive.
                T Power = 1.0 / (1.0 + 2.0 * Excess);
                T Mixed = 9.0 * U / (1.0 + 4.0 * Excess);
                T RadialLoss = Power * Dr * (U2 - Mixed * Vt2);
                T AngularLoss = Power * (12.0 * U2 + Mixed * Dr * Dr);
                Radial = Radial + Weight * (RadialLoss - Radial);
                Angular = Angular + Weight * (AngularLoss - Angular);
            }
            return -(N * Radial + Tangent * Angular) * ((8.0 / 15.0) * Radiation * SymmetricMassRatio * U2);
        }

        template <typename T> T Hamiltonian(const std::array<T, 21> &State, bool ApplyCapture = true) const
        {
            auto X = Read(State, 0), P = Read(State, 3), S1 = Read(State, 6), S2 = Read(State, 9);
            T R = Length(X), Pr = Dot(X, P) / R;
            auto N = X / R, L = Cross(X, P);
            T H = Dynamics<false>(1.0 / R, N, X, P, L, Pr, S1, S2).Energy;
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
            T R = Length(X), U = 1.0 / R, R2 = R * R, R4 = R2 * R2;
            auto N = X * U, L = Cross(X, P);
            T Pr = Dot(N, P);
            auto Pt = P - N * Pr;
            auto Flow = Dynamics<true>(U, N, X, P, L, Pr, S1, S2);
            auto Velocity = Flow.Velocity, Force = Flow.Force;
            auto SpinRate1 = Flow.SpinRate1, SpinRate2 = Flow.SpinRate2;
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
            T Dr = Dot(N, Velocity), V2 = Dot(Velocity, Velocity);
            auto Reaction = Dissipation(U, N, Velocity, Dr, R, Dot(L, L), Flow, Radiation);
            T Flux = -Dot(Velocity, Reaction);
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
            Result[12] = Flux;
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
        std::array<double, 2> RadialTerms(double Radius, double Angular) const
        {
            auto S = Datum(Radius, 0, Angular), D = Rate(S, true, true);
            auto N = Read(S, 0) / Radius, P = Read(S, 3), V = Read(D, 0);
            return {Dot(N, Read(D, 3)), Dot(P, V - N * Dot(N, V)) / Radius};
        }
        double RadialForce(double Radius, double Angular) const
        {
            auto [Radial, Tangential] = RadialTerms(Radius, Angular);
            return Radial + Tangential;
        }

        // Angular support and radial kinetic energy both start quadratically
        // in momentum. Interpolate p^2 and keep a bracket for spin corrections.
        template <class Residual>
        static double InitialMomentum(Residual Evaluate, double Start, double Upper,
                                      double SearchEnd = std::numeric_limits<double>::infinity())
        {
            if (Start == 0.0) return 0.0;
            double Lower = 0.0, End = Evaluate(Upper);
            while (End < 0.0 && Upper < SearchEnd)
            {
                Upper *= 2.0;
                End = Evaluate(Upper);
            }
            if (!(End >= 0.0) || !std::isfinite(End))
                throw std::invalid_argument("Cannot bracket the initial binary momentum");
            if (End == 0.0) return Upper;

            // Illinois weights prevent a convex residual from pinning one endpoint.
            int Side = 0;
            while (std::nextafter(Lower, Upper) < Upper)
            {
                double Fraction = -Start / (End - Start);
                double P = std::sqrt(std::lerp(Lower * Lower, Upper * Upper, Fraction));
                if (P <= Lower) P = std::nextafter(Lower, Upper);
                if (P >= Upper) P = std::nextafter(Upper, Lower);
                double Value = Evaluate(P);
                if (!std::isfinite(Value))
                    throw std::invalid_argument("Non-finite initial binary momentum residual");
                if (Value == 0.0) return P;
                if (Value < 0.0)
                {
                    Lower = P;
                    Start = Value;
                    if (Side < 0) End *= 0.5;
                    Side = -1;
                }
                else
                {
                    Upper = P;
                    End = Value;
                    if (Side > 0) Start *= 0.5;
                    Side = 1;
                }
            }
            return std::midpoint(Lower, Upper);
        }

        double CircularAngular(double Radius) const
        {
            auto Force = [&](double Angular) { return RadialForce(Radius, Angular); };
            double Start = Force(0.0);
            if (!(Start < 0.0))
                throw std::invalid_argument("No attractive circular initial datum");
            return InitialMomentum(Force, Start, 2.0 * std::sqrt(Radius), 1.e6 * Radius);
        }

        FState Initial(double Radius, double E, double Angular, bool Inward = true) const
        {
            if (!(Radius > 3.0))
                throw std::invalid_argument("Initial binary separation must exceed 3M");
            auto Residual = [&](double P) { return Energy(Datum(Radius, P, Angular)) - E; };
            double Rest = Residual(0.0);
            if (Rest > 0.0)
                throw std::invalid_argument("Initial radial momentum is not real");
            double P = InitialMomentum(Residual, Rest, 1.0);
            return Datum(Radius, Inward ? -P : P, Angular);
        }
    };

    struct FSample
    {
        double Time = 0.0; // Outgoing T. State still holds the EOB canonical data.
        FState State{};
    };
    inline FSample Sample(const FEobOrbit &, double Time, const FState &State)
    {
        return {Time, State};
    }
    struct FAdvance
    {
        FState Value{}, Error{}, Lower{}, EndRate{};
    };

    // Adaptive steps belong to the CPU object trajectory. No ray shader rejection is introduced.
    inline FAdvance Advance(const FEobOrbit &Orbit, const FState &State, double Step, const FState &StartRate)
    {
        // Dormand-Prince 8(5,3). Sparse rows use the Hairer-Norsett-Wanner
        // coefficients (DOP853), generated from SciPy's numerical tables.
        std::array<FState, 13> K;
        K[0] = StartRate;
        FState Stage;

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.05260015195876773 * K[0][C]);
        K[1] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.0197250569845379 * K[0][C]
                                        + 0.059175170953613701 * K[1][C]);
        K[2] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.029587585476806851 * K[0][C]
                                        + 0.088762756430420545 * K[2][C]);
        K[3] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.24136513415926669 * K[0][C]
                                        - 0.88454947932828609 * K[2][C]
                                        + 0.92483400326179199 * K[3][C]);
        K[4] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.037037037037037035 * K[0][C]
                                        + 0.17082860872947386 * K[3][C]
                                        + 0.12546768756682242 * K[4][C]);
        K[5] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.037109375 * K[0][C]
                                        + 0.17025221101954405 * K[3][C]
                                        + 0.060216538980455959 * K[4][C]
                                        - 0.017578125 * K[5][C]);
        K[6] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.037092000118504789 * K[0][C]
                                        + 0.17038392571223998 * K[3][C]
                                        + 0.10726203044637328 * K[4][C]
                                        - 0.015319437748624402 * K[5][C]
                                        + 0.0082737891638140233 * K[6][C]);
        K[7] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.62411095871607569 * K[0][C]
                                        - 3.3608926294469414 * K[3][C]
                                        - 0.86821934684172597 * K[4][C]
                                        + 27.59209969944671 * K[5][C]
                                        + 20.154067550477894 * K[6][C]
                                        - 43.489884181069961 * K[7][C]);
        K[8] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.47766253643826434 * K[0][C]
                                        - 2.4881146199716677 * K[3][C]
                                        - 0.59029082683684297 * K[4][C]
                                        + 21.230051448181193 * K[5][C]
                                        + 15.279233632882423 * K[6][C]
                                        - 33.288210968984863 * K[7][C]
                                        - 0.020331201708508627 * K[8][C]);
        K[9] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (-0.9371424300859873 * K[0][C]
                                        + 5.1863724288440638 * K[3][C]
                                        + 1.0914373489967295 * K[4][C]
                                        - 8.1497870107469268 * K[5][C]
                                        - 18.520065659996959 * K[6][C]
                                        + 22.739487099350505 * K[7][C]
                                        + 2.4936055526796523 * K[8][C]
                                        - 3.0467644718982196 * K[9][C]);
        K[10] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (2.273310147516538 * K[0][C]
                                        - 10.534495466737249 * K[3][C]
                                        - 2.0008720582248625 * K[4][C]
                                        - 17.958931863118799 * K[5][C]
                                        + 27.94888452941996 * K[6][C]
                                        - 2.8589982771350235 * K[7][C]
                                        - 8.8728569335306293 * K[8][C]
                                        + 12.360567175794303 * K[9][C]
                                        + 0.64339274601576357 * K[10][C]);
        K[11] = Orbit.Rate(Stage);

        for (int C = 0; C < 21; ++C)
            Stage[C] = State[C] + Step * (0.054293734116568765 * K[0][C]
                                        + 4.4503128927524092 * K[5][C]
                                        + 1.8915178993145003 * K[6][C]
                                        - 5.8012039600105849 * K[7][C]
                                        + 0.3111643669578199 * K[8][C]
                                        - 0.15216094966251609 * K[9][C]
                                        + 0.20136540080403034 * K[10][C]
                                        + 0.044710615727772587 * K[11][C]);
        K[12] = Orbit.Rate(Stage);

        FAdvance Result;
        Result.Value = Stage;
        Result.EndRate = K[12];
        for (int C = 0; C < 21; ++C)
        {
            Result.Error[C] = Step * (0.01312004499419488 * K[0][C]
                               - 1.2251564463762044 * K[5][C]
                               - 0.4957589496572502 * K[6][C]
                               + 1.6643771824549864 * K[7][C]
                               - 0.35032884874997366 * K[8][C]
                               + 0.33417911871301748 * K[9][C]
                               + 0.08192320648511571 * K[10][C]
                               - 0.022355307863886294 * K[11][C]);
            Result.Lower[C] = Step * (-0.18980075407240762 * K[0][C]
                               + 4.4503128927524092 * K[5][C]
                               + 1.8915178993145003 * K[6][C]
                               - 5.8012039600105849 * K[7][C]
                               - 0.42268232132379191 * K[8][C]
                               - 0.15216094966251609 * K[9][C]
                               + 0.20136540080403034 * K[10][C]
                               + 0.022651792198360821 * K[11][C]);
        }
        return Result;
    }

    inline FAdvance Advance(const FEobOrbit &Orbit, const FState &State, double Step)
    {
        return Advance(Orbit, State, Step, Orbit.Rate(State));
    }

    // Locate an inward crossing on an accepted forward step.
    // A near-grazing encounter can have both endpoints outside that sphere.
    inline bool LocateContact(const FEobOrbit& Orbit, const FState& State, const FState& Rate,
                              double& Step, FAdvance& Next, double Radius)
    {
        const double Radius2 = Radius * Radius;
        auto X0 = Read(State, 0), X1 = Read(Next.Value, 0);
        double Start = Dot(X0, X0) - Radius2, End = Dot(X1, X1) - Radius2;
        if (End > 0.0)
        {
            double D0 = 2.0 * Dot(X0, Read(Rate, 0));
            double D1 = 2.0 * Dot(X1, Read(Next.EndRate, 0));
            if (D0 >= 0.0 || D1 <= 0.0) return false;

            // The derivative of the cubic Hermite interpolant of r^2 has
            // exactly one interior zero. Evaluate its positive-slope root
            // without cancellation, then check the actual trajectory there.
            double A = 3.0 * (End - Start) / Step - D0 - D1;
            double P = A - D0, Q = D1 - D0 - 2.0 * P;
            double Root = std::sqrt(A * A - D0 * D1);
            double Time = Step * (P >= 0.0 ? -D0 / (P + Root) : (Root - P) / Q);
            double Left = 0.0, Right = Step;
            for (;;)
            {
                auto Turn = Advance(Orbit, State, Time, Rate);
                auto X = Read(Turn.Value, 0);
                End = Dot(X, X) - Radius2;
                if (End <= 0.0)
                {
                    Step = Time;
                    Next = Turn;
                    break;
                }

                // Near a simple minimum r^2 is convex. Refine only when
                // the tangent at Time still reaches the event radius inside the bracket.
                double D = 2.0 * Dot(X, Read(Turn.EndRate, 0));
                if (End > std::abs(D) * (Right - Left)) return false;
                if (D > 0.0)
                {
                    Right = Time;
                    D1 = D;
                }
                else
                {
                    Left = Time;
                    D0 = D;
                }
                Time = std::lerp(Left, Right, -D0 / (D1 - D0));
                if (!(Time > Left && Time < Right)) return false;
            }
        }

        // A bracketed secant start followed by Newton using d(r^2)/dt = 2 x.v.
        if (End == 0.0) return true;
        double Left = 0.0, Right = Step;
        Step *= Start / (Start - End);
        for (;;)
        {
            Next = Advance(Orbit, State, Step, Rate);
            auto X = Read(Next.Value, 0), V = Read(Next.EndRate, 0);
            double Gap = Dot(X, X) - Radius2;
            if (std::abs(Gap) <= 64.0 * std::numeric_limits<double>::epsilon()) return true;
            (Gap > 0.0 ? Left : Right) = Step;
            double Derivative = 2.0 * Dot(X, V);
            double Update = Derivative < 0.0 ? Step - Gap / Derivative : Left;
            if (!(Update > Left && Update < Right)) Update = std::midpoint(Left, Right);
            if (Update == Step) return true;
            Step = Update;
        }
    }

    // Relative xyz, S1/M^2 xyz, S2/M^2 xyz, center xyz, merger phase, accumulated angle.
    struct FJet
    {
        std::array<double, 14> Position{}, Velocity{}, Acceleration{};
    };
    struct FCanonicalJet : FJet
    {
        FVec Momentum, Force, ForceDerivative;
    };
    inline FCanonicalJet Jet(const FEobOrbit &Model, const FSample &Value, const FState &Rate)
    {
        std::array<FDual, 21> Tangent;
        for (int I = 0; I < 21; ++I)
            Tangent[I] = {Value.State[I], Rate[I]};
        auto Second = Model.Rate(Tangent);
        FCanonicalJet J;
        J.Momentum = Read(Value.State, 3);
        J.Force = Read(Rate, 3);
        J.ForceDerivative = {Second[3].Derivative, Second[4].Derivative, Second[5].Derivative};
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

    inline FCanonicalJet Jet(const FEobOrbit &Model, const FSample &Value)
    {
        return Jet(Model, Value, Model.Rate(Value.State));
    }

    // Value and first two derivatives with respect to the EOB evolution time.
    struct FSecond
    {
        double X, V, A;
        FSecond(double X = 0, double V = 0, double A = 0) : X(X), V(V), A(A) {}
    };

    inline FSecond operator+(FSecond a, FSecond b)
    {
        return {a.X + b.X, a.V + b.V, a.A + b.A};
    }
    inline FSecond operator-(FSecond a, FSecond b)
    {
        return {a.X - b.X, a.V - b.V, a.A - b.A};
    }
    inline FSecond operator*(FSecond a, FSecond b)
    {
        return {a.X * b.X, a.V * b.X + a.X * b.V, a.A * b.X + 2 * a.V * b.V + a.X * b.A};
    }
    inline FSecond operator/(FSecond a, FSecond b)
    {
        double x = a.X / b.X, v = (a.V - x * b.V) / b.X;
        return {x, v, (a.A - x * b.A - 2 * v * b.V) / b.X};
    }
    inline FSecond Compose(FSecond a, double f, double df, double ddf)
    {
        return {f, a.V * df, a.A * df + a.V * a.V * ddf};
    }
    inline FSecond PathRoot(FSecond a)
    {
        double r = std::sqrt(a.X);
        return Compose(a, r, 0.5 / r, -0.25 / (a.X * r));
    }
    inline FSecond PathLog(FSecond a)
    {
        return Compose(a, std::log(a.X), 1 / a.X, -1 / (a.X * a.X));
    }

    // atanh(sqrt(z))/sqrt(z) is analytic through z=0. For a²>1 the same real
    // integral uses atan(sqrt(-z))/sqrt(-z). Both branches obey 2z f' = 1/(1-z) - f.
    inline FSecond OutgoingTwistRatio(FSecond z)
    {
        double magnitude = std::abs(z.X);
        if (magnitude < 0.002)
            return 1 + z * (1. / 3 + z * (1. / 5 + z * (1. / 7 + z * (1. / 9 + z * (1. / 11 + z / 13)))));
        double r = std::sqrt(magnitude);
        double f = (z.X > 0 ? std::atanh(r) : std::atan(r)) / r;
        double d = (1 / (1 - z.X) - f) / (2 * z.X);
        return Compose(z, f, d, (1 / ((1 - z.X) * (1 - z.X)) - 3 * d) / (2 * z.X));
    }

    using FPath = FVector<FSecond>;
    inline FPath ReadPath(const FJet &j, int i)
    {
        auto component = [&](int k) { return FSecond(j.Position[k], j.Velocity[k], j.Acceleration[k]); };
        return {component(i), component(i + 1), component(i + 2)};
    }

    inline void WritePath(FJet &j, int i, const FPath &x)
    {
        for (auto v : {x.x, x.y, x.z})
        {
            j.Position[i] = v.X;
            j.Velocity[i] = v.V;
            j.Acceleration[i] = v.A;
            ++i;
        }
    }

    struct FMapped
    {
        FJet Data;
        double Delay = 0;
    };

    // y=R+(b²/6R)+O(R^-3) ensures the unit spherical part is conformal to KS.
    // H'(R)=sqrt(D)/A-y'.  Compute the primitive and its derivatives separately:
    // this avoids subtracting two nearly equal O(R) quantities in the far zone.
    inline FSecond OutgoingMonopole(FSecond r, double eta, FSecond &y)
    {
        double R = r.X, b2 = 6 * eta, b = std::sqrt(b2);
        double s = std::sqrt(R * R + b2);
        double k = 2 - eta / 2, h = std::sqrt(k * k + b2), w = R + s;
        double u = b / R, d = u * u;
        double Y = b == 0 ? R : b / std::asinh(u);
        double residual = d < 1e-5 ? b2 / R * (1. / 3 + d * (-7. / 90 + d * (289. / 7560))) : s - Y;
        double H = residual + 2 * std::log(w / 2) + 4 / h * std::log1p(-2 * h / (w - k + h));
        double Dy = Y * Y / (s * R);
        double DDy = Dy * (2 * Dy / Y - R / (s * s) - 1 / R);
        y = Compose(r, Y, Dy, DDy);
        double Tortoise = (R + 2 + 4 / (R - k)) / s;
        double DH = Tortoise - Dy;
        double DDH = (1 - 4 / ((R - k) * (R - k))) / s - Tortoise * R / (s * s) - DDy;
        return Compose(r, H, DH, DDH);
    }

    // The full time shift is log(Delta) - 2 J + f. Isolate the finite-mass
    // residual before extrapolating it. Continuing its two logarithms separately
    // would introduce two different Schwarzschild poles on the spinning branch.
    inline FSecond InnerResidual(FSecond R, double Eta, FSecond& Y)
    {
        // F(u) through second order at u=1/3, matching T, dT and d²T.
        FSecond Y0;
        FSecond F = OutgoingMonopole(FSecond(3.0, -9.0, 54.0), Eta, Y0);
        F = F - 2.0 * PathLog(Y0 - 2.0);
        FSecond Du = 1.0 / R - 1.0 / 3.0;
        double B = std::sqrt(6.0 * Eta);
        double S = std::hypot(R.X, B);
        double Radius = B == 0 ? R.X : B / std::asinh(B / R.X);
        double Dy = Radius * Radius / (S * R.X);
        Y = Compose(R, Radius, Dy, Dy * (2 * Dy / Radius - R.X / (S * S) - 1 / R.X));
        return F.X + Du * (F.V + 0.5 * F.A * Du);
    }

    // The effective orbit uses spheroidal r. Transform its transverse plane by
    // (r - i |a|) exp(i |a| J) without normalizing a or dividing by its norm.
    inline FPath OutgoingSpheroidal(FPath n, FPath a, FSecond r, FSecond J, FSecond a2)
    {
        FSecond p = a2 * J * J;
        FSecond sinc =
            1 - p * (1. / 6 -
                     p * (1. / 120 -
                          p * (1. / 5040 - p * (1. / 362880 -
                                                p * (1. / 39916800 - p * (1. / 6227020800 - p / 1307674368000.))))));
        FSecond cosc =
            0.5 - p * (1. / 24 - p * (1. / 720 - p * (1. / 40320 -
                                                      p * (1. / 3628800 - p * (1. / 479001600 - p / 87178291200.)))));
        auto u = Cross(a, n);
        FSecond first = r * J * sinc - (1 - p * cosc);
        FSecond second = r * J * J * cosc - J * sinc;
        return n * r + u * first + Cross(a, u) * second;
    }

    // Finite-mass readout for a superposition of two outgoing Kerr-Schild fields.
    // The Hamiltonian, canonical momenta and wave flux retain the EOB clock.
    inline FMapped PushForward(const FEobOrbit &model, FCanonicalJet j)
    {
        FPath x = ReadPath(j, 0);
        FPath p{{j.Momentum.x, j.Force.x, j.ForceDerivative.x},
                {j.Momentum.y, j.Force.y, j.ForceDerivative.y},
                {j.Momentum.z, j.Force.z, j.ForceDerivative.z}};
        FSecond r = PathRoot(Dot(x, x)), y;
        double eta = model.SymmetricMassRatio;
        FSecond H = r.X >= 3.0 ? OutgoingMonopole(r, eta, y) : InnerResidual(r, eta, y);

        // The test-mass limit follows the primary. For comparable masses the
        // near-merger rotation uses the total current dipole, including eta L.
        double ratio = (1 - model.PrimaryFraction) / model.PrimaryFraction;
        auto s1 = ReadPath(j, 3), s2 = ReadPath(j, 6);
        auto L = Cross(x, p);
        auto leading = s1 * FSecond(1 + 0.75 * ratio) + s2 * FSecond(1 + 0.75 / ratio);
        auto total = s1 + s2 + L * FSecond(eta);
        auto a = (leading + (total - leading) * FSecond(4 * eta)) / FSecond(model.InitialMass);
        FSecond a2 = Dot(a, a);
        FSecond u = y - 1;
        FSecond J = OutgoingTwistRatio((1 - a2) / (u * u)) / u;
        FSecond Delta = y * (y - 2) + a2;
        H = H + PathLog(r.X >= 3.0 ? Delta / ((y - 2) * (y - 2)) : Delta) - 2 * J;
        auto output = OutgoingSpheroidal(x / r, a, y, J, a2);

        // Circular inertia radius sqrt(L / Omega) through 3PN, plus the leading
        // spin contribution. The smooth projection is regular for radial infall.
        auto spin = s1 / FSecond(model.PrimaryFraction) + s2 / FSecond(1 - model.PrimaryFraction);
        FSecond denominator = y + Dot(L, L);
        FSecond alignment = Dot(spin, L) * (2 * PathRoot(y) / denominator);
        FSecond spinShift = 2 * Dot(leading, L) / denominator;
        // r H_real^(1/2) (A + u A'/2)^(-1/4), A = 1 - 2u + 2 eta u^3 + ...
        double third = (405 - eta * (79 + eta * (23 + 7 * eta))) / 128;
        FSecond shift = (3 - eta) / 4 + ((45 - 3 * eta * eta) / 32 + third / y) / y - spinShift;

        // Interpolate the finite-mass correction with the counterrotating spin
        // weight. A Cayley rotation transports the azimuth on the outgoing slice.
        double energy = 1 / (model.InitialMass * model.InitialMass);
        FSecond weight = eta * energy * energy * (1 - alignment) * (1 - alignment);
        output = output * (1 + weight * shift / y);
        FPath b = L * (4 * eta * weight / (y * y));
        auto delta = Cross(b, output);
        output = output + (delta + Cross(b, delta) * FSecond(0.5)) / (1 + 0.25 * Dot(b, b));

        if (model.CircularWeight > 0.0)
        {
            // The last few orbits subtend a growing angle during the strong-field
            // light travel time. Use a source-only phase lag around the changing
            // normal, with no camera or pixel-dependent inputs.
            FSecond R2 = Dot(output, output);
            FSecond Lag = model.OpticalPhase / (1.0 + R2 * R2 / 81.0);
            FSecond U = model.Contact / r;
            FSecond U2 = U * U;
            FSecond U4 = U2 * U2;
            FSecond Counter = model.CounterWeight * U4 / (1.0 + 0.5 * U4);
            FSecond Angle = model.StrongPhase * U4 - Lag;

            // tan(angle / 2) in homogeneous form. Even a half-turn needs no pole.
            FSecond Z = 0.5 * Angle, Z2 = Z * Z;
            FSecond Sin = Z * (945.0 + Z2 * (Z2 - 105.0));
            FSecond Cos = 945.0 + Z2 * (15.0 * Z2 - 420.0);
            auto Axis = L / PathRoot(Dot(L, L) + eta * eta);
            FSecond W = 2.0 * Sin / (Sin * Sin * Dot(Axis, Axis) + Cos * Cos);
            auto T = Cross(Axis, output);
            output = output + (T * Cos + Cross(Axis, T) * Sin) * W;
            output = output * (1.0 - model.Contraction * U4 + Counter);
        }

        WritePath(j, 0, output);
        // T=t-H+H(initial). Center and spin derivatives use the same clock.
        const double q = 1 - H.V;
        if (!(q > 0) || !std::isfinite(q))
            throw std::domain_error("Nonmonotone outgoing clock");
        for (size_t i = 0; i < j.Position.size(); ++i)
        {
            j.Velocity[i] /= q;
            j.Acceleration[i] = (j.Acceleration[i] + j.Velocity[i] * H.A) / (q * q);
        }
        return {j, H.X};
    }

    // Half of the absolute (2,2) peak frequency from SEOBNRv5, Eq. (C29).
    // Only a frequency scale for the contact curve, not the coordinate angular rate.
    inline double PeakHalfFrequency(double Eta, double Spin)
    {
        double B = 0.066927 - 0.241948 * Eta;
        double C = 0.087152 + Eta * (-0.518014 + 0.971409 * Eta);
        double D = 0.091339 + Eta * (-0.250965 + Eta * (1.697343 - 3.751456 * Eta));
        double E = 0.268541 + Eta * (0.317096 + Eta * (-0.285392 + Eta * (3.349305 - 5.893523 * Eta)));
        return 0.5 * (E + Spin * (D + Spin * (C + Spin * (B + Spin * 0.015259))));
    }

    struct FContactPhase
    {
        double Omega, Alpha, Target, Width;

        FContactPhase(double Omega, double Alpha, double RadialRate, double Frequency, double Spin)
            : Omega(Omega), Alpha(Alpha), Width(4.0)
        {
            // The sign is carried by the incoming tangent. Radial motion alone
            // cannot seed a rotation in either direction.
            double Norm = std::sqrt(Omega * Omega + 0.25 * RadialRate * RadialRate);
            double Tangential = Norm > 0.0 ? Omega / Norm : 0.0;
            Target = 0.5 * (Omega + Frequency * Tangential);

            // The peak fit is calibrated for black holes. Outside that domain,
            // fade its correction back to the incoming angular rate. Cubic
            // onset preserves two derivatives at either extremal spin.
            if (std::abs(Spin) > 1.0)
            {
                double Excess = Spin * Spin - 1.0;
                double Weight = 1.0 / (1.0 + Excess * Excess * Excess);
                Target = std::lerp(Omega, Target, Weight);
            }

            // W = (Omega + Alpha t + Target (t / Width)^2) / (1 + (t / Width)^2).
            // Choose Width so the numerator has negative discriminant for Omega > 0.
            if (Omega * Target > 0.0)
                Width /= std::sqrt(1.0 + 0.5 * Width * Width * Alpha * Alpha / (Omega * Target));
        }

        FSecond Evaluate(double T) const
        {
            double Y = T / Width, B = 1.0 / (1.0 + Y * Y);
            double Angle = Target * T + (Omega - Target) * Width * std::atan(Y)
                         + 0.5 * Width * Width * Alpha * std::log1p(Y * Y);
            double W = Target + (Omega - Target + Alpha * T) * B;
            double DW = (Alpha - 2.0 * Y * (W - Target) / Width) * B;
            return {Angle, W, DW};
        }
    };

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

    // On each original interval the difference of the two quintics is itself
    // a quintic. Check its Bernstein control points, including the quartic
    // derivative, rather than accepting a fit at a few sampled times.
    inline bool FitsWorldline(const FSegment& Fit, const FSegment& Segment, bool Planar)
    {
        const double H = Segment.End - Segment.Begin;
        const auto Right = Segment.Evaluate(Segment.End);
        const auto LeftFit = Fit.Evaluate(Segment.Begin);
        const auto RightFit = Fit.Evaluate(Segment.End);

        auto Fits = [&](int K) {
            const double Tolerance = K < 3 || K >= 9 ? 2e-6 : 2e-8;
            const double RateTolerance = 0.1 * H * Tolerance;
            const double X0 = Segment.Coefficients[0][K] - LeftFit.Position[K];
            const double X1 = Right.Position[K] - RightFit.Position[K];
            const double V0 = Segment.Coefficients[1][K] - H * LeftFit.Velocity[K];
            const double V1 = H * (Right.Velocity[K] - RightFit.Velocity[K]);
            if (std::abs(X0) > Tolerance || std::abs(X1) > Tolerance ||
                std::abs(V0) > RateTolerance || std::abs(V1) > RateTolerance)
                return false;

            const double A0 = 2.0 * Segment.Coefficients[2][K] - H * H * LeftFit.Acceleration[K];
            const double A1 = H * H * (Right.Acceleration[K] - RightFit.Acceleration[K]);
            const double P = X0 + 0.4 * V0 + 0.05 * A0;
            const double Q = X1 - 0.4 * V1 + 0.05 * A1;
            return std::abs(X0 + 0.2 * V0) <= Tolerance && std::abs(P) <= Tolerance
                && std::abs(X1 - 0.2 * V1) <= Tolerance && std::abs(Q) <= Tolerance
                && std::abs(V0 + 0.25 * A0) <= RateTolerance
                && std::abs(V1 - 0.25 * A1) <= RateTolerance
                && std::abs(5.0 * (Q - P)) <= RateTolerance;
        };

        // AppendWorldline uploads only x,z for the symmetric planar layout,
        // and xyz, both spins and the center for the general layout.
        if (Planar) return Fits(0) && Fits(2);
        for (int K = 0; K < 12; ++K)
            if (!Fits(K)) return false;
        return true;
    }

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

        // The scalar remnant fits use the spins at r=3. Keep this single sample
        // independent of the end of numerical evolution and the block cache.
        struct FSpinFrame
        {
            FVec First, Second, Normal;
        };
        FSpinFrame Reference{};

        FJet RemnantJet;
        // The spin continuation is also needed when the last history block is cold.
        std::unique_ptr<const FSegment> MergerContinuation;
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
            this->Model.SetContact(Initial, InitialEnergy);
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

        FSpinFrame SpinFrame(const FState& State) const
        {
            const double X = Model.PrimaryFraction, Y = 1.0 - X;
            auto L = Cross(Read(State, 0), Read(State, 3));
            return {Read(State, 6) / (X * X), Read(State, 9) / (Y * Y), L / Length(L)};
        }

        // Recoil in units of c. Use the canonical separation and tangent at the
        // end of the numerical orbit. The in-plane terms are odd under exchange;
        // the normal terms need an in-plane spin and vanish for aligned binaries.
        FVec CircularRecoil(const FState& State) const
        {
            double X = Model.PrimaryFraction, Y = 1.0 - X;
            auto First = Read(State, 6), Second = Read(State, 9);
            auto Separation = Read(State, 0), L = Cross(Separation, Read(State, 3));
            auto Radial = Separation / Length(Separation), Normal = L / Length(L);
            auto Tangent = Cross(Normal, Radial);

            auto Spin = First + Second, Difference = First / X - Second / Y;
            double D = X - Y, B = D * D;
            double A = Dot(Spin, Normal), Z = Dot(Difference, Normal);

            // Low-order SXS v3 fits at this epoch. The mass difference and spin
            // difference contribute independently to both in-plane components.
            double Vr = D * (-0.0038833 - 0.0480369 * B + A * (0.0523874 + 0.0658435 * A - 0.0994141 * B))
                      + Z * (-0.0149531 + 0.0801996 * B - A * (0.0236489 + 0.0131317 * A + 0.0449514 * B));
            double Vt = D * (-0.0311721 + 0.0261554 * B + A * (0.0401556 + 0.0209128 * A - 0.0570400 * B))
                      + Z * ( 0.0191029 - 0.0357460 * B - A * (0.0249617 + 0.0177812 * A - 0.0739244 * B));

            double Vn = Dot(Difference, Radial) * (-0.0091689 - 0.3136252 * B + A * (0.0854713 + 0.5382172 * A))
                      + Dot(Difference, Tangent) * (-0.2001469 + 0.4022207 * B - A * (0.2674411 + 0.4202370 * A))
                      + D * (0.0138174 * Dot(Spin, Radial) - 0.1163315 * Dot(Spin, Tangent));
            double Nu = Model.SymmetricMassRatio;
            return (Radial * Vr + Tangent * Vt + Normal * Vn) * (Nu * Nu);
        }

        void ContinueCenter(const FState& State, const FJet& Physical, const FJet& Entry,
                            double Duration, FJet& End) const
        {
            if (PlanarSymmetry) return;

            double Weight = Model.CircularResponse;
            FVec Kick = Weight > 0.0 ? CircularRecoil(State) : FVec{};
            double Velocity[] = {Kick.x, Kick.y, Kick.z};
            for (int I = 9; I < 12; ++I)
            {
                // Keep the PN impulse for encounters. For a calibrated endpoint
                // use the integral of the cubic Hermite velocity, which minimizes
                // the integrated squared jerk when the final position is free.
                double V = Physical.Velocity[I] + 8.0 * Physical.Acceleration[I];
                double X = Physical.Position[I] + Duration * Physical.Velocity[I]
                         + (8.0 * Duration - 128.0 / 3.0) * Physical.Acceleration[I];
                double Shift = 0.5 * (Entry.Velocity[I] + Velocity[I - 9])
                             + Duration * Entry.Acceleration[I] / 12.0;
                End.Velocity[I] = std::lerp(V, Velocity[I - 9], Weight);
                End.Position[I] = std::lerp(X, Entry.Position[I] + Duration * Shift, Weight);
            }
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
            // Reuse the EOB rate for both the output derivatives and the next CPU step.
            FState Rate = Model.Rate(Current.State);
            FMapped Previous = PushForward(Model, Jet(Model, Current, Rate));
            std::vector<FSegment> Added;
            unsigned Attempts = 0;
            while (Sign * (Target - Current.Time) > 0.0 && Attempts < MaximumAttempts)
            {
                ++Attempts;
                // Target is a requested coverage limit, not an integration event.
                // The last accepted EOB step may straddle the requested outgoing time.
                if (!(std::abs(Step) > 8.0 * std::numeric_limits<double>::epsilon() * std::abs(Current.Time)))
                    throw std::runtime_error("Conic trajectory time step underflow");
                FAdvance Next = Advance(Model, Current.State, Step, Rate);
                double Error = 0.0;
                // Compare each geometric vector as a whole. Rotating the scene cannot
                // introduce a smaller step just because one component passes through zero.
                auto GroupError = [&](const FState& Delta) {
                    auto VectorError = [&](int I) {
                        auto Difference = Read(Delta, I);
                        auto Start = Read(Current.State, I);
                        auto End = Read(Next.Value, I);
                        return Dot(Difference, Difference) / (1.e-4 + std::max(Dot(Start, Start), Dot(End, End)));
                    };
                    auto ScalarError = [&](int I) {
                        double X = Current.State[I], Y = Next.Value[I], D = Delta[I];
                        return D * D / (1.e-4 + std::max(X * X, Y * Y));
                    };
                    return VectorError(0) + VectorError(3) + VectorError(6) + VectorError(9)
                         + VectorError(14) + VectorError(17) + ScalarError(12) + ScalarError(13) + ScalarError(20);
                };
                double E5 = GroupError(Next.Error), E3 = GroupError(Next.Lower);
                constexpr double RelativeError = 2e-12;
                Error = E5 == 0.0 ? 0.0 : E5 / (RelativeError * std::sqrt(E5 + 0.01 * E3));
                if (!std::isfinite(Error))
                    Error = std::numeric_limits<double>::infinity();
                if (Error <= 1.0)
                {
                    bool Plunge = Forward && LocateContact(Model, Current.State, Rate, Step, Next, Model.Contact);
                    if (Forward && Model.CircularWeight > 0.0)
                    {
                        auto X = Read(Current.State, 0), Y = Read(Next.Value, 0);
                        if (Dot(X, X) > 9.0 && Dot(Y, Y) <= 9.0)
                        {
                            // This is an observation only. Keep the accepted step intact.
                            auto AtReference = Next;
                            double Interval = Step;
                            LocateContact(Model, Current.State, Rate, Interval, AtReference, 3.0);
                            Reference = SpinFrame(AtReference.Value);
                        }
                    }
                    FSample End = Sample(Model, Current.Time, Next.Value);
                    const auto Physical = Jet(Model, End, Next.EndRate);
                    FMapped Mapped = PushForward(Model, Physical);
                    double Interval = Step - (Mapped.Delay - Previous.Delay);
                    End.Time = Current.Time + Interval;
                    if (!(Sign * (End.Time - Current.Time) > 0.0))
                        throw std::domain_error("Nonmonotone outgoing interval");
                    if (Forward)
                        Added.emplace_back(Current.Time, End.Time, Previous.Data, Mapped.Data);
                    else
                        Added.emplace_back(End.Time, Current.Time, Mapped.Data, Previous.Data);
                    Rate = Next.EndRate;
                    Previous = Mapped;
                    Current = End;
                    if (Plunge)
                    {
                        MergerStart = Current.Time;
                        double Nu = Model.SymmetricMassRatio;
                        auto Spin = Read(Current.State, 6) + Read(Current.State, 9);
                        auto Path = ReadPath(Previous.Data, 0);
                        auto Entry = PathRoot(Dot(Path, Path));
                        // Continue for a few light-crossing times. Limit the scaled
                        // slope and curvature together so the radius can close gently.
                        double BaseTime = 12.0 + 3.5 * Entry.X + 8.00 * (1.0 - 4.0 * Nu * Model.CircularWeight);
                        double Slope = BaseTime * Entry.V / Entry.X;
                        double BendRate = BaseTime * BaseTime * Entry.A / Entry.X;
                        double Slope2 = Slope * Slope;
                        double Duration = BaseTime / std::sqrt(std::sqrt(1.0 +
                            Slope2 * Slope2 / 16.0 + BendRate * BendRate / 16.0));
                        MergerEnd = MergerStart + Duration;
                        FJet A = Previous.Data, B = A;
                        auto X = Read(Current.State, 0), Momentum = Read(Current.State, 3);
                        FinalEnergy = InitialEnergy - Current.State[13];
                        FinalAngular = Cross(X, Momentum) * Model.SymmetricMassRatio + Read(Current.State, 6) +
                                       Read(Current.State, 9);
                        for (int I = 0; I < 14; ++I)
                            B.Velocity[I] = B.Acceleration[I] = 0.0;
                        for (int I = 0; I < 3; ++I)
                            B.Position[I] = 0.0;
                        ContinueCenter(Current.State, Physical, A, Duration, B);
                        B.Position[12] = 1.0;
                        B.Position[13] = A.Position[13] + Duration * A.Velocity[13];
                        MergerContinuation = std::make_unique<FSegment>(MergerStart, MergerEnd, A, B);
                        const auto& Values = *MergerContinuation;
                        FVec V{A.Velocity[0], A.Velocity[1], A.Velocity[2]};
                        FVec Acc{A.Acceleration[0], A.Acceleration[1], A.Acceleration[2]};
                        // Angular momentum above remains canonical. The joined curve
                        // below must instead use the mapped Cartesian position.
                        X = {A.Position[0], A.Position[1], A.Position[2]};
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
                        // Match r, dr, d²r at entry. The (1-u)^4 factor also
                        // removes the terminal jerk at the single-centre limit.
                        const double S = Dr * Duration;
                        const double B1 = 4.0 * Radius + S;
                        const double B2 = 10.0 * Radius + 4.0 * S + 0.5 * DDr * Duration * Duration;
                        double Projection = Dot(Normal, Spin) / (1.0 - 2.0 * Nu);
                        double Frequency = PeakHalfFrequency(Nu, Projection);
                        FContactPhase Phase(Omega, Alpha, Dr / Radius, Frequency, Projection);
                        auto Cartesian = [&](double Time) {
                            FJet J = Values.Evaluate(Time);
                            double T = Time - MergerStart, E = std::exp(-T / 8.0);
                            FSecond U(T / Duration, 1.0 / Duration);
                            FSecond H2 = (1.0 - U) * (1.0 - U);
                            FSecond R = H2 * H2 * (Radius + U * (B1 + U * (1.0 + U) * B2));
                            auto [Angle, W, DW] = Phase.Evaluate(T);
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
                            auto Position = Unit * R.X;
                            auto Velocity = Unit * R.V + DUnit * R.X;
                            auto Acceleration =
                                Unit * R.A + DUnit * (2.0 * R.V) + DDUnit * R.X;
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
                            double Begin = std::lerp(MergerStart, MergerEnd, I / 64.0);
                            double End = std::lerp(MergerStart, MergerEnd, (I + 1) / 64.0);
                            Added.emplace_back(Begin, End, Cartesian(Begin), Cartesian(End));
                        }
                        MergerCenter = {B.Position[9], B.Position[10], B.Position[11]};
                        KickVelocity = {B.Velocity[9], B.Velocity[10], B.Velocity[11]};
                        break;
                    }
                }
                double Factor = Error > 0.0 ? 0.9 * std::pow(Error, -0.125) : 5.0;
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
            if (Forward && std::isfinite(MergerEnd)) RemnantJet = Data->Segments.back().Evaluate(MergerEnd);
            return Data;
        }

        void Compress(FHistoryData& Data) const
        {
            const auto& Segments = Data.Segments;
            auto& Compressed = Data.Compressed;

            // Grow each span geometrically, then refine its last interval.
            // A failed fit only bounds the search. Accepted spans are checked
            // against every original polynomial, including both end intervals.
            auto Append = [&](std::size_t Begin, std::size_t End) {
                while (Begin < End)
                {
                    const auto& First = Segments[Begin];
                    FSegment Best = First;
                    const auto A = First.Evaluate(First.Begin);
                    std::size_t Accepted = Begin + 1;
                    std::size_t Upper = End + 1;
                    while (Accepted + 1 < Upper)
                    {
                        std::size_t Next = Upper > End ? std::min(End, Accepted + (Accepted - Begin))
                                                       : std::midpoint(Accepted, Upper);
                        const auto& Last = Segments[Next - 1];
                        FSegment Fit(First.Begin, Last.End, A, Last.Evaluate(Last.End));
                        std::size_t I = Begin;
                        while (I < Next && FitsWorldline(Fit, Segments[I], PlanarSymmetry))
                            ++I;
                        if (I == Next)
                        {
                            Best = Fit;
                            Accepted = Next;
                        }
                        else
                            Upper = Next;
                    }
                    Compressed.emplace_back(Best, Model.PrimaryFraction);
                    Begin = Accepted;
                }
            };

            // Preserve the C2 contact boundary as an exact knot.
            auto Plunge = std::lower_bound(Segments.begin(), Segments.end(), MergerStart,
                [](const FSegment& Segment, double Time) { return Segment.Begin < Time; });
            auto Middle = std::size_t(Plunge - Segments.begin());
            Append(0, Middle);
            Append(Middle, Segments.size());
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
                Reference = Added->Reference;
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
                    MergerContinuation = std::move(Added->MergerContinuation);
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
            Seed->Reference = Reference;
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
            Model.QuasiCircular = Automatic;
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

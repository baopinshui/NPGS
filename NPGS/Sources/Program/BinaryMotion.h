#pragma once

#include "WorldScene.h"
#include "WorldBinaryData.h"
#include <glm/glm.hpp>
#include "ConicOrbit.h"
#include "TiltedRemnant.h"

namespace Npgs::World::Binary
{
using namespace glm;
struct FBinaryMotion
{
    std::shared_ptr<Conic::FTrajectory> ConicTrajectory;
    unsigned ConicId = 0;
    bool WaitForHistory = true, HistoryReady = true;
    bool ObservationMapped = false;
    glm::dvec3 ObservationOrigin{0.0}, ObservationCenter{0.0};

#define float double
#define vec3 glm::dvec3
#define vec4 glm::dvec4
#include "../Engine/Shaders/BlackHole/BinaryMotion.h"
#undef vec4
#undef vec3
#undef float

    explicit FBinaryMotion(double Separation, double Mass = 0.5,
                           glm::dvec3 FirstSpin = glm::dvec3(0, 0.15, 0),
                           glm::dvec3 SecondSpin = glm::dvec3(0, 0.15, 0), double SecondMass = -1.0,
                           double FirstCharge = 0.0, double SecondCharge = 0.0, FConicSettings ConicSettings = {},
                           FConicHistory History = {})
    {
        if (SecondMass < 0.0) SecondMass = Mass;
        InitBinarySystem(Mass, SecondMass, FirstSpin / Mass, SecondSpin / SecondMass,
                         FirstCharge, SecondCharge, glm::dvec3(0, 1, 0), Separation);
        if (Mass > 0.0 && SecondMass > 0.0)
        {
            SYS.tc = std::numeric_limits<double>::infinity();
            if (History.Trajectory)
            {
                ConicId = History.Id;
                ConicTrajectory = std::move(History.Trajectory);
                RefreshConicRemnant();
                return;
            }
            auto S1 = FirstSpin * (Mass / (SYS.m * SYS.m));
            auto S2 = SecondSpin * (SecondMass / (SYS.m * SYS.m));
            auto Cached = Conic::Get(Mass / SYS.m, {S1.x,S1.y,S1.z}, {S2.x,S2.y,S2.z},
                FirstCharge * SecondCharge, Separation / SYS.m, ConicSettings.Energy,
                ConicSettings.AngularMomentum, !ConicSettings.Enabled);
            ConicId = Cached.first;
            ConicTrajectory = Cached.second;
            RefreshConicRemnant();
        }
    }
    FConicHistory History() const { return {ConicId, ConicTrajectory}; }

    void RefreshConicRemnant()
    {
        // A history publishes its final state once. Each joint owns its own
        // charge-dependent readout even if it shares a trajectory with another.
        if (std::isfinite(SYS.tc))
            return;
        SYS.tc = ConicTrajectory->MergerEnd * SYS.m;
        if (std::isfinite(SYS.tc))
        {
            auto HasHorizon = [](const BlackHoleBase& Body) {
                return glm::dot(Body.a_star_up, Body.a_star_up) + Body.Q_star * Body.Q_star <= 1.0;
            };
            const bool BothBlackHoles = HasHorizon(SYS.bh1) && HasHorizon(SYS.bh2);
            const auto& Orbit = ConicTrajectory->Model;
            const double Weight = BothBlackHoles ? Orbit.CircularWeight : 0.0;
            const double Em = 1.0 + SYS.eta * ConicTrajectory->FinalEnergy;
            auto J = ConicTrajectory->FinalAngular;
            double Mass = Em;
            if (Weight > 0.0)
            {
                // Retain the scalar calibration at r=3, then transport the spin
                // direction to the end of the numerical precession history.
                auto Predict = [&](const Conic::FTrajectory::FSpinFrame& Frame) {
                    return Conic::FitTiltedRemnant(Orbit.PrimaryFraction, Frame.First, Frame.Second,
                                                   Frame.Normal, SYS.bh1.Q_star, SYS.bh2.Q_star);
                };
                const auto& History = *ConicTrajectory;
                auto End = Predict(History.SpinFrame(History.Last.State));
                auto Fit = Orbit.Contact < 3.0 ? Predict(History.Reference) : End;
                double Axis = Conic::Length(End.Spin);
                if (Axis > 0.0)
                    Fit.Spin = End.Spin * (Conic::Length(Fit.Spin) / Axis);

                // Interpolate mass and angular momentum in the same initial units.
                Mass = std::lerp(Em, Fit.MassFraction, Weight);
                J = J * (1.0 - Weight) + Fit.Spin * (Weight * Fit.MassFraction * Fit.MassFraction);
            }
            SYS.M_fin = SYS.m * Mass;
            SYS.a_fin_up = glm::dvec3(J.x, J.y, J.z) / (Mass * Mass);

            SYS.Q_fin_star = (SYS.bh1.Q_star * SYS.bh1.M + SYS.bh2.Q_star * SYS.bh2.M) / SYS.M_fin;
            auto Center = ConicTrajectory->MergerCenter;
            auto Kick = ConicTrajectory->KickVelocity;
            SYS.MergerCenter = SYS.m * glm::dvec3(Center.x,Center.y,Center.z);
            SYS.v_kick_up = glm::dvec3(Kick.x,Kick.y,Kick.z);

            // Keep the remnant bound only for two Kerr-Newman black holes, including extremality.
            if (BothBlackHoles)
            {
                double Limit = std::sqrt(std::max(0.0, 0.998 * 0.998 - SYS.Q_fin_star * SYS.Q_fin_star));
                double Magnitude = glm::length(SYS.a_fin_up);
                if (Magnitude > Limit) SYS.a_fin_up *= Limit / Magnitude;
            }
        }
    }

    // Time is relative to the physical orbit epoch; Scale converts its length unit to the render unit.
    void PrepareReferenceClock(TWorldBinaryData<float>& Clock, double Time, double Scale = 1.0) const
    {
        double TimeScale = 1.0 / (SYS.m * Scale);
        Clock.WorldlineTimeScale = glm::vec2(float(TimeScale), float(TimeScale - double(float(TimeScale))));
        Clock.WorldlineTimeOffset = glm::vec2(0.0f);
        Clock.OrbitalCoefficients = glm::vec2(0.0f);
        Clock.MotionTimeOffset = Clock.MotionBegin = Clock.MotionEnd = Clock.MinimumLag = 0.0f;
        Clock.MergerTime = float((SYS.tc - Time) * Scale);
        Clock.ClockPrepared = 1.0f;
        Clock.RemnantMass = float(SYS.M_fin * Scale);
        Clock.MergerCenter = glm::vec4(SYS.MergerCenter * Scale, 0.0);
        Clock.KickVelocity = glm::vec4(SYS.v_kick_up, 0.0);
        Clock.FinalSpin = glm::vec4(SYS.a_fin_up, 0.0);
        Clock.TotalMass = float(SYS.m * Scale);
        Clock.SymmetricMassRatio = float(SYS.eta);
        Clock.MassDifference = float(SYS.delta_m);
        Clock.EffectiveSpin = float(SYS.chi_eff);
        Clock.EffectiveGravity = float(SYS.G_eff);
        Clock.IscoRadius = Clock.PrecessionRate = Clock.InitialTimeRoot = 0.0f;
        if (ConicTrajectory)
        {
            double NormalizedTime = Time / SYS.m;
            Clock.ConicParameters.z = Clock.ConicParameters.z == 1.0f ? 1.0f : 2.0f;
            Clock.ConicParameters.w = float(ConicId);
            Clock.OrbitalCoefficients.y = ConicTrajectory->PlanarSymmetry ? 5.0f : 19.0f;
            Clock.ConicRange.z = float((ConicTrajectory->MergerStart - NormalizedTime) * SYS.m * Scale);
            Clock.MergerTime = float((ConicTrajectory->MergerEnd - NormalizedTime) * SYS.m * Scale);
        }
    }

#include "RingParameters.inl"

    Kinematics ConicKinematics(double Time)
    {
        double NormalizedTime = Time / SYS.m;
        if (!WaitForHistory)
        {
            bool Ready;
            NormalizedTime = ConicTrajectory->AvailableTime(NormalizedTime, Ready);
            HistoryReady = HistoryReady && Ready;
            Time = NormalizedTime * SYS.m;
        }
        auto Jet = ConicTrajectory->Evaluate(NormalizedTime);
        RefreshConicRemnant();
        auto Center = SYS.m * glm::dvec3(Jet.Position[9],Jet.Position[10],Jet.Position[11]);
        auto Velocity = glm::dvec3(Jet.Velocity[9],Jet.Velocity[10],Jet.Velocity[11]);
        auto Position = SYS.m * glm::dvec3(Jet.Position[0],Jet.Position[1],Jet.Position[2]);
        auto Rate = glm::dvec3(Jet.Velocity[0],Jet.Velocity[1],Jet.Velocity[2]);
        ConicPointCenter = Center;
        ConicPointVelocity = Velocity;
        Kinematics Result;
        Result.X1_up = Center + (SYS.bh2.M / SYS.m) * Position;
        Result.X2_up = Center - (SYS.bh1.M / SYS.m) * Position;
        Result.V1_up = Velocity + (SYS.bh2.M / SYS.m) * Rate;
        Result.V2_up = Velocity - (SYS.bh1.M / SYS.m) * Rate;
        Result.IsRemnant = NormalizedTime >= ConicTrajectory->MergerEnd;
        if (Result.IsRemnant)
        {
            Result.a1_up = Result.a2_up = SYS.M_fin * SYS.a_fin_up;
            Result.M1 = Result.M2 = 0.5 * SYS.M_fin;
            Result.Q1 = Result.Q2 = SYS.Q_fin_star * SYS.M_fin * std::numbers::sqrt2_v<double> * 0.5;
            Result.InteractionMass = glm::dvec2(SYS.M_fin);
        }
        else if (NormalizedTime > ConicTrajectory->MergerStart)
        {
            auto P = RingParameters(Jet, NormalizedTime).Position;
            Result.a1_up = SYS.m * glm::dvec3(P[0], P[1], P[2]);
            Result.a2_up = SYS.m * glm::dvec3(P[4], P[5], P[6]);
            Result.M1 = SYS.m * P[3];
            Result.M2 = SYS.m * P[7];
            Result.Q1 = SYS.m * P[8];
            Result.Q2 = SYS.m * P[9];
            Result.InteractionMass = SYS.m * glm::dvec2(P[10], P[11]);
        }
        else
        {
            Result.a1_up = glm::dvec3(Jet.Position[3], Jet.Position[4], Jet.Position[5]) * (SYS.m * SYS.m / SYS.bh1.M);
            Result.a2_up = glm::dvec3(Jet.Position[6], Jet.Position[7], Jet.Position[8]) * (SYS.m * SYS.m / SYS.bh2.M);
            Result.M1 = SYS.bh1.M;
            Result.M2 = SYS.bh2.M;
            Result.Q1 = SYS.bh1.Q_star * SYS.bh1.M;
            Result.Q2 = SYS.bh2.Q_star * SYS.bh2.M;
            Result.InteractionMass = glm::dvec2(Result.M1, Result.M2);
        }
        Result.EarliestSourceTime = Result.LatestSourceTime = Time;
        return Result;
    }

};

inline FBinaryMotion SceneMotion(const FTestSceneParameters& P)
{
    return FBinaryMotion(P.InitialSeparationRs, P.PrimaryMass,
        glm::dvec3(0, P.PrimaryMass * P.PrimarySpin, 0),
        glm::dvec3(0, P.SecondaryMass * P.SecondarySpin, 0), P.SecondaryMass,
        P.PrimaryCharge, P.SecondaryCharge, P.Conic);
}
}

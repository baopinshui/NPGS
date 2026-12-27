#pragma once

#include "KeplerOrbit.h"
#include <vector>
#include <glm/gtc/matrix_inverse.hpp>

namespace Npgs::World
{
enum class EGuideCategory : std::uint32_t { Orbit, Grid, Boundary };

struct FGuideSettings
{
    bool Orbits = true;
    bool Occluded = true;
    float Width = 1.25f;
    float Opacity = 0.65f;
    std::uint32_t EnabledCategories = 0xffffffffu;
};

// 相对相机的世界轴坐标；透明度不带物理光量，不参与曝光或历史累积。
struct alignas(16) FGuideSegment
{
    glm::vec4 Start{0.0f}, End{0.0f}; // xyz=场景长度单位，w=透明度。
    glm::vec4 ColorWidth{0.0f};
    EGuideCategory Category = EGuideCategory::Orbit;
    std::uint32_t Through = 0;
    std::int32_t Priority = 0; // 同深度辅助线中，较高优先级最后合成。
    std::uint32_t Padding = 0;
};
static_assert(sizeof(FGuideSegment) == 64);

inline glm::dvec3 GuideOrbitPosition(const FKeplerOrbit& Orbit, double E)
{
    double HalfSine = std::sin(0.5 * E);
    return Orbit.SemiMajorAxis * ((1.0 - Orbit.Eccentricity) - 2.0 * HalfSine * HalfSine)
        + Orbit.SemiMinorAxis * std::sin(E);
}

struct FGuideView
{
    glm::dmat4 InverseFrame{1.0};
    glm::dvec2 Resolution{1920.0, 1080.0};
    double Tangent = 1.0;
    int CausalSign = -1;

    glm::dvec3 Project(const glm::dvec3& Relative) const
    {
        auto Local = InverseFrame * glm::dvec4(-Relative, glm::length(Relative));
        double Scale = CausalSign < 0 ? Local.x : Local.w;
        if (Scale == 0.0) return {0.0, 0.0, -1.0};
        glm::dvec3 D(-Local.y, -Local.z, CausalSign < 0 ? -Local.w : -Local.x);
        // 齐次投影只依赖除数的符号；不先放大中间量再在屏幕比值中消掉。
        D *= Scale < 0.0 ? -1.0 : 1.0;
        if (!(D.z < 0.0)) return {0.0, 0.0, -1.0};
        glm::dvec2 Screen;
        if (CausalSign < 0) Screen = -glm::dvec2(D) / (D.z * Tangent);
        else
        {
            double R = glm::length(glm::dvec2(D));
            Screen = R > 0.0 ? glm::dvec2(D) * std::asinh(R / -D.z)
                / (R * std::asinh(Tangent)) : glm::dvec2(0.0);
        }
        return {Screen.x * 0.5 * Resolution.y, Screen.y * 0.5 * Resolution.y, 1.0};
    }

    bool Outside(const glm::dvec3& Center, double Radius) const
    {
        auto Rows = glm::transpose(InverseFrame);
        auto Event = glm::dvec4(-Center, glm::length(Center));
        auto Scale = CausalSign < 0 ? Rows[0] : Rows[3];
        auto Front = CausalSign < 0 ? Rows[3] : Rows[0];
        glm::dvec4 Horizontal, Vertical;
        if (CausalSign < 0)
        {
            Horizontal = Tangent * (Resolution.x / Resolution.y) * Front;
            Vertical = Tangent * Front;
        }
        else
        {
            // 双曲投影的屏幕矩形包含于角半径对应的圆锥中；采用外接方锥保守剔除。
            double Extent = std::asinh(Tangent) * std::hypot(Resolution.x / Resolution.y, 1.0);
            double Decay = std::exp(-Extent);
            double InverseSlope = 2.0 * Decay / -std::expm1(-2.0 * Extent);
            Rows[1] *= InverseSlope;
            Rows[2] *= InverseSlope;
            Horizontal = Vertical = Front;
        }
        const glm::dvec4 Planes[]{Scale, Front, Horizontal - Rows[1], Horizontal + Rows[1],
            Vertical - Rows[2], Vertical + Rows[2]};
        bool PositiveOutside = false, NegativeOutside = false;
        for (const auto& Plane : Planes)
        {
            double Value = glm::dot(Plane, Event);
            double Margin = Radius * (glm::length(glm::dvec3(Plane)) + std::abs(Plane.w));
            PositiveOutside = PositiveOutside || Value < -Margin;
            NegativeOutside = NegativeOutside || Value > Margin;
        }
        // 投影除数可以取两种符号。两个同号可见锥都不相交，整段才不可见。
        return PositiveOutside && NegativeOutside;
    }
};

struct FGuideArcCache
{
    FGuideView View;
    glm::dvec3 Focus{0.0};
    std::vector<glm::dvec2> Arcs;
    std::vector<std::array<glm::dvec3, 2>> Positions;
    bool Valid = false;

    void Update(const FKeplerOrbit& Orbit, const glm::dvec3& NewFocus, const FGuideView& NewView)
    {
        double A = glm::length(Orbit.SemiMajorAxis);
        double Gap = std::max(0.0, glm::length(NewFocus) - Orbit.Bound());
        double MotionPixels = glm::length(NewFocus - Focus) * NewView.Resolution.y
            / (2.0 * NewView.Tangent * std::max(Gap, A * 1e-12));
        if (Valid && NewView.InverseFrame == View.InverseFrame && NewView.Resolution == View.Resolution
            && NewView.Tangent == View.Tangent && NewView.CausalSign == View.CausalSign && MotionPixels < 0.05) return;
        View = NewView;
        Focus = NewFocus;
        Valid = true;
        Arcs.clear();
        Positions.clear();
        auto Position = [&](double E) { return Focus + GuideOrbitPosition(Orbit, E); };
        auto Split = [&](auto&& Self, double Begin, double End, int Level) -> void {
            double Middle = 0.5 * (Begin + End);
            auto Center = Position(Middle);
            double Radius = 2.0 * A * std::sin(0.25 * (End - Begin));
            if (View.Outside(Center, Radius)) return;
            auto P = View.Project(Position(Begin)), Q = View.Project(Position(End));
            auto M = View.Project(Center);
            double Error = std::numeric_limits<double>::infinity();
            if (P.z > 0.0 && Q.z > 0.0 && M.z > 0.0)
            {
                Error = glm::length(glm::dvec2(M) - 0.5 * glm::dvec2(P + Q));
                for (double T : {0.25, 0.75})
                {
                    auto S = View.Project(Position(std::lerp(Begin, End, T)));
                    Error = S.z > 0.0 ? std::max(Error,
                        glm::length(glm::dvec2(S) - glm::mix(glm::dvec2(P), glm::dvec2(Q), T)))
                        : std::numeric_limits<double>::infinity();
                }
            }
            if (Error <= 0.18 || Level == 24)
            {
                Arcs.emplace_back(Begin, End);
                Positions.push_back({GuideOrbitPosition(Orbit, Begin), GuideOrbitPosition(Orbit, End)});
                return;
            }
            Self(Self, Begin, Middle, Level + 1);
            Self(Self, Middle, End, Level + 1);
        };
        for (int I = 0; I < 8; ++I) Split(Split, I * OrbitTau / 8.0, (I + 1) * OrbitTau / 8.0, 0);
    }
};
}

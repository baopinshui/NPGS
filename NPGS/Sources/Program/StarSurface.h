#pragma once

#include "BlackbodyRadiance.h"
#include <glm/glm.hpp>
#include <glm/gtc/quaternion.hpp>
#include <array>
#include <vector>
#include <algorithm>
#include <cstdint>

namespace Npgs::World
{
constexpr unsigned StarBlackbodySamples = 4096;
constexpr double StarTau = 6.28318530717958647692;

// 与 Materials/StarSurfaceData.glsl 的 std430 布局一致。时钟保存积分值，编辑不重算历史。
struct alignas(16) FStarSurfaceGpu
{
    glm::vec4 Thermal{};       // 安静光球、本影、半影温度及米粒对比度。
    glm::vec4 Grain{};         // 半径 km、米粒直径 km、寿命 s、稳定种子。
    glm::vec4 Spots{};         // 黑子角半径、寿命 s、活动纬度及纬度散布（度）。
    glm::vec4 Activity{};      // 黑子组数、差异自转、平均覆盖率、活动相位。
    glm::vec4 Limb1{}, Limb2{};
    glm::vec4 Orientation{};   // local -> world 四元数 xyzw。
    glm::vec4 Normalization{1.0f};
    glm::vec4 QuietMean{};
    double Epoch = 0.0, Rotation = 0.0, Granulation = 0.0, Groups = 0.0;
    double Omega = 0.0, Shear = 0.0, GranRate = 0.0, GroupRate = 0.0;
    std::array<float, 20> SpotLongitude{};
};
static_assert(sizeof(FStarSurfaceGpu) == 288);

struct FStarSurfaceTable
{
    std::vector<FStarSurfaceGpu> Entries;
    std::vector<std::uint32_t> Changes;
};

inline const std::array<glm::vec4, StarBlackbodySamples>& StarBlackbodyTable()
{
    static const auto Table = [] {
        std::array<glm::vec4, StarBlackbodySamples> Result;
        for (unsigned I = 0; I < Result.size(); ++I)
        {
            double T = 100.0 * std::exp(std::log(1e6) * I / (Result.size() - 1));
            auto Value = Radiometry::BlackbodyRadiance(T);
            Result[I] = glm::vec4(glm::log(glm::max(Value, glm::dvec3(1e-38))), 0.0);
        }
        return Result;
    }();
    return Table;
}

inline glm::vec3 StarBlackbody(double Temperature)
{
    double X = std::clamp(std::log(Temperature / 100.0) / std::log(1e6), 0.0, 1.0)
        * (StarBlackbodySamples - 1);
    auto I = std::min(unsigned(X), StarBlackbodySamples - 2);
    const auto& Table = StarBlackbodyTable();
    return glm::exp(glm::mix(glm::vec3(Table[I]), glm::vec3(Table[I + 1]), float(X - I)));
}

// 固定细胞场的等概率温度样本；同一分布用于解析远景和近景过滤。
inline glm::vec3 StarQuietRadiance(double Temperature)
{
    static const auto Table = [] {
        constexpr std::array<double, 64> Signal{-0.90554467, -0.864494507, -0.839084879, -0.81454203, -0.794552609, -0.776562752, -0.759716485, -0.741945064, -0.725690357, -0.708314228, -0.691715684, -0.672602628, -0.655266216, -0.634264925, -0.613453805, -0.589413575, -0.563027667, -0.534110046, -0.499926427, -0.465088713, -0.429071574, -0.39489142, -0.355488196, -0.314087423, -0.26847167, -0.225656483, -0.178193719, -0.134710568, -0.0905891711, -0.0444620012, -0.00123919098, 0.0477736477, 0.0986206045, 0.147519576, 0.197852359, 0.245937376, 0.289439475, 0.334886083, 0.381362469, 0.426222417, 0.467178879, 0.50780477, 0.545502155, 0.581289676, 0.617210991, 0.650611843, 0.686953208, 0.719190295, 0.748925706, 0.77632474, 0.804047966, 0.834450763, 0.861228122, 0.887143306, 0.915540691, 0.94384186, 0.972825496, 1.00309659, 1.03367805, 1.06680287, 1.09919472, 1.14371463, 1.20325377, 1.29301869};
        std::array<glm::vec3, StarBlackbodySamples> Values;
        for (unsigned I = 0; I < Values.size(); ++I)
        {
            double T = 100.0 * std::exp(std::log(1e6) * I / (Values.size() - 1));
            double Convective = 1.0 - glm::smoothstep(6200.0, 7000.0, T);
            double Contrast = Convective * (0.34 + 0.06 * glm::smoothstep(0.65, 1.2, T / 5772.0));
            glm::dvec3 Mean(0.0);
            for (double X : Signal)
                Mean += glm::dvec3(StarBlackbody(T * std::pow((1.0 + Contrast * X) / (1.0 + Contrast * 0.0975978922856), 0.25)));
            Values[I] = glm::log(glm::max(glm::vec3(Mean / 64.0), glm::vec3(1e-38f)));
        }
        return Values;
    }();
    double X = std::clamp(std::log(Temperature / 100.0) / std::log(1e6), 0.0, 1.0) * (StarBlackbodySamples - 1);
    auto I = std::min(unsigned(X), StarBlackbodySamples - 2);
    return glm::exp(glm::mix(Table[I], Table[I + 1], float(X - I)));
}

inline glm::vec3 StarHash(glm::ivec3 Cell)
{
    glm::uvec3 V(Cell);
    V = V * 1664525u + 1013904223u;
    V.x += V.y * V.z; V.y += V.z * V.x; V.z += V.x * V.y;
    V ^= V >> 16u;
    V.x += V.y * V.z; V.y += V.z * V.x; V.z += V.x * V.y;
    return glm::vec3(V >> 8u) * (1.0f / 16777216.0f);
}

inline double StarLatitude(const FStarSurfaceGpu& P, int Group, double Clock)
{
    auto H0 = StarHash({Group, int(P.Grain.w), 901});
    auto H = StarHash({Group + 127, int(P.Grain.w), int(std::floor(Clock + H0.x))});
    double Latitude = std::clamp(double(P.Spots.z + P.Spots.w * (2.0f * H.y - 1.0f)), 0.0, 80.0);
    return glm::radians(H.z < 0.5f ? -Latitude : Latitude);
}

inline double StarLatitudeSinSquared(double Latitude)
{
    double X = Latitude * Latitude;
    double S = Latitude * (1.0 + X * (-1.0 / 6.0 + X * (1.0 / 120.0
        + X * (-1.0 / 5040.0 + X * (1.0 / 362880.0 + X * (-1.0 / 39916800.0
        + X * (1.0 / 6227020800.0 + X * (-1.0 / 1307674368000.0))))))));
    return S * S;
}

inline void SetStarSurfaceAxis(FStarSurfaceGpu& Surface, const glm::vec3& Axis)
{
    glm::vec3 Up = glm::normalize(Axis);
    glm::vec3 Reference = std::abs(Up.x) < 0.9f ? glm::vec3(1, 0, 0) : glm::vec3(0, 0, 1);
    glm::vec3 Right = glm::normalize(Reference - glm::dot(Reference, Up) * Up);
    auto Q = glm::quat_cast(glm::mat3(Right, Up, glm::cross(Right, Up)));
    Surface.Orientation = glm::vec4(Q.x, Q.y, Q.z, Q.w);
}

inline FStarSurfaceGpu MakeStarSurface(double Temperature, double MassSolar, double RadiusSolar,
                                     double PeriodSeconds, float FeH, std::uint32_t Id)
{
    FStarSurfaceGpu P;
    auto Smooth = [](double A, double B, double X) {
        double T = std::clamp((X - A) / (B - A), 0.0, 1.0);
        return T * T * (3.0 - 2.0 * T);
    };
    const double Gravity = MassSolar / (RadiusSolar * RadiusSolar);
    const double LogG = 4.44 + std::log10(Gravity);
    const double Tr = Temperature / 5772.0;
    const double Days = PeriodSeconds / 86400.0;
    auto Random = StarHash({int(Id), 731, 419});
    const double Cycle = Random.x;
    const double Convective = 1.0 - Smooth(6200.0, 7000.0, Temperature);
    const double Turnover = std::clamp(12.5 * std::exp(1.35 * std::clamp((5772.0 - Temperature) / 1700.0, -1.0, 1.6)), 2.0, 85.0);
    const double Activity = Convective * (0.12 + 0.88 * std::pow(std::sin(0.5 * StarTau * Cycle), 2))
        * std::pow(0.13 / std::max(Days / Turnover, 0.13), 0.90);
    const double Fill = Convective < 1e-3 ? 0.0 : 1.5e-4 + 0.060 * Activity * Activity;
    int Count = Fill < 2e-4 ? 0 : std::min(18, int(std::floor(2.0 + 36.0 * std::sqrt(Fill))));
    double Radius = Count ? std::clamp(std::sqrt(Fill / (0.72 * Count)), glm::radians(0.35), glm::radians(7.5)) : glm::radians(0.35);
    double Lifetime = std::clamp((3.0 + 75.0 * Radius / glm::radians(7.5)) * 86400.0, 0.8 * 86400.0, 120.0 * 86400.0);
    // 模型范围只限制纹理标度，不改写生成器的半径、温度或自转周期。
    P.Thermal = glm::vec4(Temperature, std::max(0.55 * Temperature, Temperature - 2000.0 - 400.0 * std::sqrt(Activity)),
        std::max(0.72 * Temperature, Temperature - 900.0 - 250.0 * std::sqrt(Activity)),
        Convective * (0.34 + 0.06 * Smooth(0.65, 1.2, Tr)));
    P.Grain = glm::vec4(695700.0 * RadiusSolar,
        std::clamp(1000.0 * std::pow(Tr, 1.05) / std::max(Gravity, 0.08), 70.0, 20000.0),
        std::clamp(1200.0 * std::pow(Tr, 0.55) / std::max(Gravity, 0.08), 120.0, 24000.0), Id & 0xffffffu);
    P.Spots = glm::vec4(Radius, Lifetime, 32.0 - 22.0 * Cycle + 8.0 * std::sqrt(Activity), 6.0 + 10.0 * std::sqrt(Activity));
    double Differential = std::clamp(0.12 * std::pow(25.4 / Days, 0.70), 0.03, 0.34);
    P.Activity = glm::vec4(Count, Differential, Fill, Cycle);
    float T = float(std::clamp((Temperature - 5772.0) / 2200.0, -1.0, 1.4));
    float G = float(std::clamp(LogG - 4.44, -1.4, 1.1)), M = std::clamp(FeH, -1.0f, 0.8f);
    P.Limb1 = glm::vec4(glm::clamp(glm::vec3(.43f,.52f,.62f) + glm::vec3(-.09f,-.10f,-.11f) * T
        + glm::vec3(.03f,.02f,.01f) * G + .01f * M, glm::vec3(.15f), glm::vec3(.85f)), 0.0f);
    P.Limb2 = glm::vec4(glm::clamp(glm::vec3(.22f,.20f,.16f) + glm::vec3(-.03f,-.03f,-.02f) * T
        + glm::vec3(.01f,.01f,0.0f) * G + glm::vec3(0.0f,.005f,.005f) * M, glm::vec3(.02f), glm::vec3(.40f)), 0.0f);
    double A = StarTau * Random.y, Z = 2.0 * Random.z - 1.0;
    glm::dvec3 Axis(std::sqrt(1.0 - Z * Z) * std::sin(A), Z, std::sqrt(1.0 - Z * Z) * std::cos(A));
    auto Q = glm::normalize(glm::dquat(1.0 + Axis.y, Axis.z, 0.0, -Axis.x));
    P.Orientation = glm::vec4(Q.x, Q.y, Q.z, Q.w);
    P.Omega = StarTau / PeriodSeconds;
    P.Shear = P.Omega * Differential;
    P.GranRate = 1.0 / P.Grain.z;
    P.GroupRate = 1.0 / Lifetime;
    P.QuietMean = glm::vec4(StarQuietRadiance(Temperature), 0.0f);
    // 黑子双斑面积、平均包络及半影/本影比例的统计平均；保留瞬时活动光变。
    double Coverage = Count * Radius * Radius * 0.2550348157267376;
    auto Mean = (1.0f - float(Coverage)) * glm::vec3(P.QuietMean)
        + float(Coverage) * (0.8379336743f * StarBlackbody(P.Thermal.z) + 0.1620663257f * StarBlackbody(P.Thermal.y));
    P.Normalization = glm::vec4(StarBlackbody(Temperature) / glm::max(Mean, glm::vec3(1e-38f)), 0.0f);
    return P;
}

// 改变发光强度/颜色时保留温度纹理及活动时钟，零发光也可再次恢复。
inline void SetStarSurfaceRadiance(FStarSurfaceGpu& Surface, glm::vec3 Radiance)
{
    double Coverage = double(Surface.Activity.x) * Surface.Spots.x * Surface.Spots.x * 0.2550348157267376;
    auto Mean = (1.0f - float(Coverage)) * glm::vec3(Surface.QuietMean)
        + float(Coverage) * (0.8379336743f * StarBlackbody(Surface.Thermal.z)
            + 0.1620663257f * StarBlackbody(Surface.Thermal.y));
    Surface.Normalization = glm::vec4(Radiance / glm::max(Mean, glm::vec3(1e-38f)), 0.0f);
}

inline void ContinueStarSurface(FStarSurfaceGpu& Next, const FStarSurfaceGpu& Old, double Seconds)
{
    const double Dt = Seconds - Old.Epoch;
    Next.Epoch = Seconds;
    Next.Rotation = std::remainder(Old.Rotation + Dt * Old.Omega, StarTau);
    Next.Granulation = Old.Granulation + Dt * Old.GranRate;
    Next.Groups = Old.Groups + Dt * Old.GroupRate;
    for (int I = 0; I < 18; ++I)
    {
        double Latitude = StarLatitude(Old, I, Next.Groups);
        double Rate = Old.Omega - Old.Shear * StarLatitudeSinSquared(Latitude);
        Next.SpotLongitude[I] = float(std::remainder(Old.SpotLongitude[I] + Dt * Rate, StarTau));
    }
}
}

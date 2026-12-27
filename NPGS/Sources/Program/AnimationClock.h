#pragma once

#include <cstdint>
#include <cmath>
#include <glm/glm.hpp>

namespace Npgs::World
{
// 显示动画局部历元；观测延迟只参与读出，不改变世界时刻或轨道。
struct FAnimationClock
{
    double ObservationDelay = 0.0;
    float Start = 0.0f;
    std::uint32_t Seed = 0;
    double Epoch = 0.0, PreviousSeconds = 0.0;
    std::uint64_t LastFrame = 0;
    std::uint32_t Generation = 0;

    bool Update(double Delay, std::uint32_t ObjectSeed)
    {
        bool Changed = Delay != ObservationDelay || Seed != ObjectSeed;
        ObservationDelay = Delay;
        Seed = ObjectSeed;
        auto Hash = Seed + 0x9e3779b9u;
        Hash = (Hash ^ (Hash >> 16)) * 0x7feb352du;
        Hash = (Hash ^ (Hash >> 15)) * 0x846ca68bu;
        Hash ^= Hash >> 16;
        if (Generation == 0) Start = 32.0f + 96.0f * float(Hash >> 8) / 16777216.0f;
        return Changed;
    }

    bool UpdateResolved(double Seconds, double Delay, double Rate, std::uint32_t ObjectSeed,
        std::uint64_t Frame)
    {
        if (LastFrame == Frame && Generation != 0) return false;
        Update(Delay, ObjectSeed);
        double ObservedSeconds = Seconds - Delay;
        double Elapsed = (ObservedSeconds - Epoch) * Rate + Start;
        bool Reset = Generation == 0 || LastFrame + 1 != Frame
            || (std::abs(Elapsed) > 8192.0 && std::abs((ObservedSeconds - PreviousSeconds) * Rate) >= 1.0);
        if (Reset)
        {
            auto Hash = ObjectSeed + (++Generation) * 0x9e3779b9u;
            Hash = (Hash ^ (Hash >> 16)) * 0x7feb352du;
            Hash = (Hash ^ (Hash >> 15)) * 0x846ca68bu;
            Hash ^= Hash >> 16;
            Start = 32.0f + 96.0f * float(Hash >> 8) / 16777216.0f;
            Epoch = ObservedSeconds;
        }
        PreviousSeconds = ObservedSeconds;
        LastFrame = Frame;
        return Reset;
    }

    glm::vec4 Pack(double Delay) const
    {
        double Reference = Epoch + Delay;
        float High = float(Reference);
        return {High, float(Reference - double(High)), Start, 1.0f};
    }

    glm::vec4 Pack() const
    {
        return Pack(ObservationDelay);
    }

    static glm::vec4 Initial(std::uint32_t Seed)
    {
        FAnimationClock Clock;
        Clock.Update(0.0, Seed);
        return Clock.Pack();
    }
};
}

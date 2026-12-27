#pragma once

#include "WorldCoordinates.h"
#include <glm/geometric.hpp>

namespace Npgs::World
{
enum class EObservationMode : std::uint32_t { Universal, Receiver };

// 接收事件由应用明确提供；镜头、选取、可见性及资源驻留不参与信息时间选择。
struct FObservationContext
{
    EObservationMode Mode = EObservationMode::Universal;
    FInstant Time;
    std::uint32_t Receiver = 0;
    FPosition ReceptionPosition;
    bool ReceptionReady = true;
    bool operator==(const FObservationContext&) const = default;
};

// 系统基准的派生读出；就绪性随结果传递，不能由另一个查询的全局状态推断。
struct FSystemObservation
{
    std::uint32_t System = 0;
    FInstant Time;
    bool Ready = true;
};

FDuration ObservationLightTime(const FPosition& Source, const FPosition& Receiver);

// |reference + offset| - |reference|，在 offset 很小时保留局部尺度。
inline double ObservationDistanceDifference(glm::dvec3 Reference, glm::dvec3 Offset)
{
    double Distance = glm::length(Reference);
    if (Distance == 0.0) return glm::length(Offset);
    auto Direction = Reference / Distance;
    auto Relative = Offset / Distance;
    return (2.0 * glm::dot(Direction, Offset) + glm::dot(Relative, Offset))
        / (glm::length(Direction + Relative) + 1.0);
}
}

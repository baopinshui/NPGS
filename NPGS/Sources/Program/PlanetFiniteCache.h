#pragma once
#include "PlanetDropletTable.h"
#include "PlanetFinitePhase.h"
#include <optional>
#include <set>

namespace Npgs::World
{
// The renderer owns these derived responses. Physical models remain in the
// catalog; eviction changes neither their identity nor their optical data.
class FPlanetFiniteCache
{
public:
    struct FSlot
    {
        std::optional<FPlanetDropletKey> Key;
        std::vector<glm::vec4> Values;
        std::uint64_t Used = 0, Version = 0;
    };
    std::vector<FSlot> Slots;

    std::map<std::uint32_t, std::uint32_t> Prepare(const FPlanetDropletTable& Table,
        const std::set<std::uint32_t>& Models)
    {
        std::map<std::uint32_t, std::uint32_t> Result;
        if (Models.empty()) return Result;
        auto Clock = ++_Clock;
        Slots.resize(std::max(Slots.size(), std::max(std::size_t(4), Models.size())));
        // Pin every existing response before choosing a victim. No object in
        // this frame can retain a reference to an entry evicted by a later one.
        for (auto Model : Models)
            for (std::uint32_t I = 0; I < Slots.size(); ++I)
                if (Slots[I].Key == Table.Keys[Model])
                {
                    Slots[I].Used = Clock;
                    Result.emplace(Model, I);
                    break;
                }
        for (auto Model : Models)
        {
            if (Result.contains(Model)) continue;
            auto It = std::min_element(Slots.begin(), Slots.end(),
                [](const auto& A, const auto& B) { return A.Used < B.Used; });
            const auto* Optical = Table.Values.data() + Model * PlanetDropletStride;
            auto Data = MakePlanetFinitePhase(std::span(Optical + 3, PlanetDropletAngles),
                glm::dvec3(Optical[2]), std::get<1>(Table.Keys[Model]));
            std::vector<glm::vec4> Values;
            Values.reserve(PlanetFiniteRecordStride);
            Values.emplace_back(Data.AngleScale, Data.RadiusScale, 0.0, 0.0);
            Values.insert(Values.end(), Data.Values.begin(), Data.Values.end());
            It->Values = std::move(Values);
            It->Key = Table.Keys[Model];
            It->Used = Clock;
            It->Version = ++_Version;
            Result.emplace(Model, std::uint32_t(It - Slots.begin()));
        }
        return Result;
    }

private:
    std::uint64_t _Clock = 0, _Version = 0;
};
}

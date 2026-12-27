// Derived references reuse the catalog's existing member ownership and refit events.
std::uint32_t FStellarCatalog::SystemPhotometryReference(const FCatalogStar& Star) const
{
    if (!Star.System) return 0;
    auto It = _SystemPhotometrySlots.find(_Systems[Star.System - 1].Id);
    return It == _SystemPhotometrySlots.end() ? 0 : It->second + 1;
}

void FStellarCatalog::RefreshSystemPhotometryReferences(std::span<const std::uint32_t> Sources)
{
    std::vector<std::uint32_t> Systems;
    for (auto Source : Sources)
        if (_Stars[Source].System) Systems.push_back(_Stars[Source].System - 1);
    std::sort(Systems.begin(), Systems.end());
    Systems.erase(std::unique(Systems.begin(), Systems.end()), Systems.end());
    for (auto Index : Systems)
    {
        auto Id = _Systems[Index].Id;
        bool HasPlanet = false, HasCompact = false;
        for (auto Member : _SystemMembers[Index])
        {
            const auto& Star = _Stars[_IdToIndex.at(Member)];
            HasPlanet |= Star.Appearance == EStellarAppearance::Planet;
            HasCompact |= HasCompactSpacetime(Star.Appearance);
        }
        if (!HasPlanet) continue;
        auto [It, Added] = _SystemPhotometrySlots.try_emplace(Id, std::uint32_t(_SystemPhotometryIds.size()));
        if (Added)
        {
            _SystemPhotometryIds.push_back(Id);
            _SystemPhotometryCompact.push_back(false);
        }
        _SystemPhotometryCompact[It->second] = HasCompact;
    }
}

bool FStellarCatalog::CanMergeSystemPhotometry(const FCatalogStar& Star) const
{
    auto Reference = SystemPhotometryReference(Star);
    return Reference && !_SystemPhotometryCompact[Reference - 1];
}

void FStellarCatalog::PrepareSystemPhotometryFrame(const FPosition& Camera, double UnitMeters)
{
    _Frame.SystemPhotometries.resize(_SystemPhotometryIds.size());
    _Frame.SystemPhotometryModels.resize(_SystemPhotometryIds.size());
    for (std::size_t I = 0; I < _SystemPhotometryIds.size(); ++I)
    {
        auto Id = _SystemPhotometryIds[I];
        auto Binding = ResolveObservedSystem(Id);
        auto Model = SystemPhotometry(Id, Binding.Time);
        _Frame.SystemPhotometries[I] = PackSystemPhotometry(*Model, Camera, UnitMeters);
        if (!Binding.Ready || !Model->Ready) _Frame.SystemPhotometries[I].Identity.z |= 8u;
        // Pending results belong only to this frame; consumers must not fall back
        // to the previous ready cache entry at another event.
        _Frame.SystemPhotometryModels[I] = std::move(Model);
    }
}

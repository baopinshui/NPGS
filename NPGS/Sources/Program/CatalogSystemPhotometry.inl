// Included inside Npgs::World. Physical objects and orbits remain catalog-owned.
std::shared_ptr<const FCatalogSystemPhotometry> FStellarCatalog::SystemPhotometry(
    std::uint32_t Id, double Seconds)
{
    return SystemPhotometry(Id, _Observation.Time + FDuration::FromDouble(Seconds - _LocalSeconds));
}

std::shared_ptr<const FCatalogSystemPhotometry> FStellarCatalog::SystemPhotometry(
    std::uint32_t Id, FInstant Event)
{
    const auto* System = FindSystem(Id);
    if (!System) return {};
    auto Previous = _SystemPhotometry.find(System->Id);
    if (Previous != _SystemPhotometry.end() && !Previous->second->Moving) return Previous->second;
    if (Previous != _SystemPhotometry.end() && Previous->second->Event == Event) return Previous->second;

    auto Result = std::make_shared<FCatalogSystemPhotometry>();
    Result->SystemId = System->Id;
    Result->RepresentativeId = System->Members[0];
    Result->Version = ++_SystemPhotometryVersion;
    Result->Center = System->Center;
    Result->Event = Event;
    auto SystemIndex = std::uint32_t(System - _Systems.data());
    Result->RadiusMeters = SystemRadiometryRadius(SystemIndex);
    struct FMember
    {
        const FCatalogStar* Star;
        FCatalogState State;
        glm::dvec3 SurfaceEmission;
    };
    std::vector<FMember> Members;
    std::vector<std::size_t> Lights;
    Members.reserve(_SystemMembers[SystemIndex].size());
    for (auto MemberId : _SystemMembers[SystemIndex])
    {
        const auto& Star = _Stars[_IdToIndex.at(MemberId)];
        Result->Moving |= Star.Motion != 0u;
        Result->ContainsCompact |= HasCompactSpacetime(Star.Appearance);
        // Strong-field emission retains its existing directional material path.
        if (HasCompactSpacetime(Star.Appearance)) continue;
        auto Emission = glm::dvec3(Star.Radiance);
        if (auto It = _PlanetIndices.find(Star.Id); It != _PlanetIndices.end())
        {
            const auto& Planet = _Frame.Planets->Entries[It->second];
            auto Airglow = PlanetAirglowFarMean(_Frame.Planets->Emission[It->second].Airglow, Star.RadiusMeters);
            Emission += Airglow;
            Result->AdditionalVisualIntensity += VisualY(Airglow)
                * (Pi * Star.RadiusMeters * Star.RadiusMeters)
                * std::max(1.0, 1.0 - double(Star.Oblateness));
            if (Planet.Shape.w > 0.0f)
            {
                auto Thermal = glm::dvec3(Planet.Climate.ThermalEmission);
                Emission += Thermal;
                Result->AdditionalVisualIntensity += VisualY(Thermal)
                    * (Pi * Star.RadiusMeters * Star.RadiusMeters)
                    * std::max(1.0, 1.0 - double(Star.Oblateness));
            }
        }
        bool Emits = glm::any(glm::greaterThan(Emission, glm::dvec3(0.0)));
        if (Emits)
        {
            Lights.push_back(Members.size());
            Result->LightIds.push_back(Star.Id);
        }
        auto State = EvaluateAvailable(Star.Id, Event);
        Result->Ready = Result->Ready && State.Ready;
        Members.push_back({&Star, State, Emission});
        if (!Emits) continue;
        double Area = Pi * Star.RadiusMeters * Star.RadiusMeters;
        if (Star.Oblateness == 0.0f) Result->Emission.AddConstant(Emission * Area);
        else
        {
            Result->SampledMaterial = true;
            Result->Emission.AddProjected([&](glm::dvec3 Outgoing) {
                return Emission * (Area * CatalogProjectedRatio(Star, Outgoing));
            });
        }
    }
    Result->Members = std::uint32_t(_SystemMembers[SystemIndex].size());
    for (const auto& Receiver : Members)
    {
        auto It = _PlanetIndices.find(Receiver.Star->Id);
        if (It == _PlanetIndices.end()) continue;
        const auto& Planet = _Frame.Planets->Entries[It->second];
        double AreaScale = Receiver.Star->RadiusMeters * Receiver.Star->RadiusMeters;
        bool LambertSphere = !(Planet.Shape.z > 0.0f) && !(Planet.Ocean.x > 0.0f)
            && Planet.Shape.w > 0.0f && double(Planet.Shape.y) + Planet.Geometry.y == 1.0;
        for (auto LightIndex : Lights)
        {
            const auto& Light = Members[LightIndex];
            if (Light.Star == Receiver.Star) continue;
            // Internal flight time is physical at Event. Observation selects Event
            // before this query; receiver changes cannot invalidate a physical packet.
            auto SourceState = EvaluateRetardedState(Light.Star->Id, Event,
                Receiver.State.Position, Receiver.State.Position, 0.0, 0.0);
            Result->Ready = Result->Ready && SourceState.Ready;
            auto Relative = SourceState.Position.RelativeTo(Receiver.State.Position);
            double Distance = glm::length(Relative);
            if (!(Distance > 0.0)) continue;
            auto Incoming = Relative / Distance;
            double SolidAngle = Pi * std::pow(Light.Star->RadiusMeters / Distance, 2)
                * CatalogProjectedRatio(*Light.Star, -Incoming);
            auto Energy = Light.SurfaceEmission * SolidAngle;
            ++Result->LightPairs;
            if (LambertSphere)
                Result->Reflection.AddLambert(Incoming,
                    Energy * glm::dvec3(Planet.Ground) * (AreaScale * 2.0 / 3.0));
            else
            {
                Result->SampledMaterial = true;
                Result->Reflection.AddProjected([&](glm::dvec3 Outgoing) {
                    return AreaScale * PlanetFarLight(Planet, Outgoing, Incoming, Energy);
                });
            }
        }
    }
    // Addition theorem bounds each represented SH band in every direction.
    // This controls residency only; it is never added to rendered radiance.
    for (unsigned L = 0; L <= FDirectionalPhotometry::Degree; ++L)
    {
        glm::dvec3 Norm(0.0);
        for (unsigned I = L * L; I < (L + 1) * (L + 1); ++I)
            for (unsigned Channel = 0; Channel < 3; ++Channel)
                Norm[Channel] = std::hypot(Norm[Channel], Result->Reflection.Coefficients[I][Channel]);
        Result->AdditionalVisualIntensity += std::sqrt((2.0 * L + 1.0) / (4.0 * Pi)) * VisualY(Norm);
    }
    if (Result->Ready) _SystemPhotometry[System->Id] = Result;
    return Result;
}

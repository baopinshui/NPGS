// Included inside Npgs::World by StellarCatalog.cpp.
double FStellarCatalog::SystemRadiometryRadius(std::uint32_t SystemIndex)
{
    _SystemRadiometryRadii.resize(_Systems.size(), -1.0);
    auto& Radius = _SystemRadiometryRadii.at(SystemIndex);
    if (Radius >= 0.0) return Radius;
    Radius = 0.0;
    const auto& Center = _Systems[SystemIndex].Center;
    for (auto Id : _SystemMembers[SystemIndex])
    {
        const auto* Member = &_Stars[_IdToIndex.at(Id)];
        Radius = std::max(Radius, glm::length(Member->Position.RelativeTo(Center))
            + Member->OrbitBound + SourceBound(*Member));
    }
    return Radius;
}

std::vector<std::uint32_t> FStellarCatalog::SelectPlanetRadiometry(const FPosition& Camera,
    double PixelWidth, std::size_t* Visited) const
{
    std::vector<std::uint32_t> Result;
    if (Visited) *Visited = 0;
    for (std::uint32_t Index = 0; Index < _Topology.size();)
    {
        if (Visited) ++*Visited;
        const auto& Node = _Topology[Index];
        const auto& Bounds = _Bounds[Index];
        auto Offset = Camera.RelativeTo(Bounds.Origin);
        auto Gap = glm::max(glm::max(Bounds.Minimum - Offset, Offset - Bounds.Maximum), glm::dvec3(0.0));
        double Reach = Bounds.MaximumPlanetRadiometryRadius;
        if (!(Reach > 0.0) || Reach < 0.05 * PixelWidth * glm::length(Gap))
        {
            Index = Node.End;
            continue;
        }
        ++Index;
        if (Node.Star < 0) continue;
        const auto& Star = _Stars[Node.Star];
        if (Star.Appearance != EStellarAppearance::Planet) continue;
        if (CanMergeSystemPhotometry(Star))
        {
            auto SystemIndex = Star.System - 1;
            double Radius = _SystemRadiometryRadii.at(SystemIndex);
            double Distance = glm::length(_Systems[SystemIndex].Center.RelativeTo(Camera));
            if (Radius < 0.05 * PixelWidth * std::max(0.0, Distance - Radius)) continue;
        }
        if (auto It = _PlanetIndices.find(Star.Id); It != _PlanetIndices.end())
            Result.push_back(It->second);
    }
    return Result;
}

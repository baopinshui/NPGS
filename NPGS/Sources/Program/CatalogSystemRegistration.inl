// Included inside Npgs::World, alongside the existing system adapters.
std::uint32_t FStellarCatalog::RegisterSystem(FCatalogSystem System,
    std::span<const std::uint32_t> Members)
{
    if (!System.Id || Find(System.Id) || _SystemIds.contains(System.Id) || Members.empty())
        throw std::invalid_argument("Invalid or duplicate catalog system identity");
    std::unordered_set<std::uint32_t> Unique;
    for (auto Id : Members)
        if (!Id || Id == System.Id || _SystemIds.contains(Id) || !Unique.insert(Id).second)
            throw std::invalid_argument("Invalid or duplicate catalog system member");
    if (!Unique.contains(System.Members[0])
        || (System.Members[1] && !Unique.contains(System.Members[1])))
        throw std::invalid_argument("Catalog system primary is not a member");

    auto Index = std::uint32_t(_Systems.size());
    System.PlanetsGenerated = true; // Explicit members are supplied, not awaiting generation.
    _Systems.push_back(System);
    _OrbitSystemsSourceCount = 0;
    _SystemIds.emplace(System.Id, Index);
    _SystemMembers.emplace_back(Members.begin(), Members.end());
    _AddedSystemIds.push_back(System.Id);
    ReserveObjectId(System.Id);
    return Index;
}

void FStellarCatalog::AddSystem(FCatalogSystem System, std::span<const std::uint32_t> Members)
{
    std::unordered_set<std::uint32_t> Supplied(Members.begin(), Members.end());
    std::vector<std::uint32_t> Sources;
    for (auto Id : Members)
    {
        const auto* Star = Find(Id);
        if (!Star || Star->System)
            throw std::invalid_argument("Catalog system member is missing or already owned");
        if (Star->ParentId && Star->ParentId != System.Id && !Supplied.contains(Star->ParentId))
            throw std::invalid_argument("Catalog system omits an orbital parent");
        Sources.push_back(std::uint32_t(Star - _Stars.data()));
    }
    auto Index = RegisterSystem(System, Members);
    for (auto Source : Sources) _Stars[Source].System = Index + 1;
    RefitSources(Sources);
}

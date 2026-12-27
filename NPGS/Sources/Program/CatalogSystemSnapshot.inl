// Included in FSceneSnapshotAccess; shares its ordinary fixed-point codec.
static Json ExplicitSystems(const World::FStellarCatalog& Catalog)
{
    Json Result = Json::array();
    for (auto Id : Catalog._AddedSystemIds)
    {
        if (Catalog.JointOrbit(Id)) continue;
        const auto& System = *Catalog.FindSystem(Id);
        Result.push_back({{"Id", Id}, {"Center", Encode(System.Center)},
            {"Normal", Encode(System.Normal)}, {"Primaries", Encode(System.Members)},
            {"Members", Encode(Catalog.Members(Id))}});
    }
    return Result;
}

static void RestoreExplicitSystems(World::FStellarCatalog& Catalog, const Json& Systems)
{
    for (const auto& Item : Systems)
    {
        World::FCatalogSystem System;
        System.Id = Item.at("Id").get<std::uint32_t>();
        System.Center = Decode<World::FPosition>(Item.at("Center"));
        System.Normal = Decode<glm::vec2>(Item.at("Normal"));
        System.Members = Decode<std::array<std::uint32_t, 2>>(Item.at("Primaries"));
        Catalog.AddSystem(System, Decode<std::vector<std::uint32_t>>(Item.at("Members")));
    }
}

static void RestoreLegacyParentSystems(World::FStellarCatalog& Catalog,
    std::span<const std::uint32_t> Added)
{
    // Old snapshots omitted system records for explicitly supplied parent trees.
    // Only recorded parent links are used; spatial proximity is not membership.
    std::unordered_set<std::uint32_t> Supplied(Added.begin(), Added.end());
    std::unordered_map<std::uint32_t, std::vector<std::uint32_t>> Groups;
    for (auto Id : Added)
    {
        auto* Star = Catalog.Find(Id);
        if (!Star || Star->System) continue;
        auto Root = Id;
        std::unordered_set<std::uint32_t> Path;
        bool Complete = true;
        for (;;)
        {
            if (!Path.insert(Root).second) throw std::runtime_error("Cyclic snapshot parent hierarchy");
            const auto* Parent = Catalog.Find(Root);
            if (!Parent || Parent->System || !Supplied.contains(Root)) { Complete = false; break; }
            if (!Parent->ParentId) break;
            Root = Parent->ParentId;
        }
        if (Complete) Groups[Root].push_back(Id);
    }
    std::vector<std::uint32_t> Roots;
    for (const auto& [Root, Members] : Groups)
        if (Members.size() > 1) Roots.push_back(Root);
    std::sort(Roots.begin(), Roots.end());
    for (auto Root : Roots)
    {
        World::FCatalogSystem System;
        System.Id = Catalog.AllocateObjectIds(1)[0];
        System.Center = Catalog.Find(Root)->Position;
        System.Members[0] = Root;
        Catalog.AddSystem(System, Groups.at(Root));
    }
}

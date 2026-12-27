// Included inside Npgs::World by StellarCatalog.cpp.
const FBodyPersistentData* FStellarCatalog::BodyPersistentData(std::uint32_t Id) const
{
    if (!Find(Id)) return nullptr;
    static const FBodyPersistentData Default;
    auto It = _PersistentData.Bodies.find(Id);
    return It == _PersistentData.Bodies.end() ? &Default : &It->second;
}

const FSystemPersistentData* FStellarCatalog::SystemPersistentData(std::uint32_t Id) const
{
    // FindSystem 同时支持成员查找；此接口只接受系统本身的稳定 ID。
    auto It = _SystemIds.find(Id);
    if (It == _SystemIds.end()) return nullptr;
    static const FSystemPersistentData Default;
    auto Value = _PersistentData.Systems.find(Id);
    return Value == _PersistentData.Systems.end() ? &Default : &Value->second;
}

bool FStellarCatalog::SetBodyPersistentData(std::uint32_t Id, FBodyPersistentData Value)
{
    if (!Find(Id)) return false;
    ValidatePersistentData(Value);
    _PersistentData.Bodies.insert_or_assign(Id, std::move(Value));
    return true;
}

bool FStellarCatalog::SetSystemPersistentData(std::uint32_t Id, FSystemPersistentData Value)
{
    if (!_SystemIds.contains(Id)) return false;
    ValidatePersistentData(Value);
    _PersistentData.Systems.insert_or_assign(Id, std::move(Value));
    return true;
}

void FStellarCatalog::RestorePersistentData(FCatalogPersistentData Value)
{
    // 完整验证后一次发布，错误存档不能留下半恢复的账本。
    for (const auto& [Id, Data] : Value.Bodies)
    {
        if (!Find(Id)) throw std::invalid_argument("Persistent body ID is absent from catalog");
        ValidatePersistentData(Data);
    }
    for (const auto& [Id, Data] : Value.Systems)
    {
        if (!_SystemIds.contains(Id)) throw std::invalid_argument("Persistent system ID is absent from catalog");
        ValidatePersistentData(Data);
    }
    _PersistentData = std::move(Value);
}

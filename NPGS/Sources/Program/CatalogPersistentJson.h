#pragma once

#include <algorithm>
#include <limits>
#include <string>
#include <nlohmann/json.hpp>
#include "CatalogPersistentData.h"

namespace Npgs::World::PersistentJson
{
using Json = nlohmann::ordered_json;

inline FAssetMass ReadMass(const Json& Value)
{
    const auto& Text = Value.get_ref<const std::string&>();
    if (Text.empty() || Text.size() > 39 || (Text.size() > 1 && Text.front() == '0'))
        throw std::invalid_argument("Invalid asset mass encoding");
    FAssetMass Result = 0;
    for (char Digit : Text)
    {
        if (Digit < '0' || Digit > '9') throw std::invalid_argument("Invalid asset mass digit");
        Result *= 10;
        Result += Digit - '0';
    }
    return Result;
}

template<class T> inline T ReadUnsigned(const Json& Value)
{
    if ((!Value.is_number_unsigned() && !Value.is_number_integer())
        || (Value.is_number_integer() && !Value.is_number_unsigned() && Value.get<std::int64_t>() < 0))
        throw std::invalid_argument("Invalid unsigned persistent value");
    auto Wide = Value.get<std::uint64_t>();
    if (Wide > std::numeric_limits<T>::max()) throw std::out_of_range("Persistent integer overflow");
    return static_cast<T>(Wide);
}

inline Json Encode(const FAssetInventory& Value)
{
    Json Stocks = Json::array();
    for (const auto& Stock : Value.Resources)
        Stocks.push_back({{"ResourceId", Stock.ResourceId}, {"StockKg", Stock.StockKg.str()},
            {"ReservedKg", Stock.ReservedKg.str()}});
    return {{"ControllerId", Value.ControllerId}, {"Resources", std::move(Stocks)},
        {"InfrastructureMassKg", Value.InfrastructureMassKg.str()},
        {"StoredEnergyJoules", Value.StoredEnergyJoules}, {"PowerCapacityWatts", Value.PowerCapacityWatts},
        {"ProcessingCapacityKgPerSecond", Value.ProcessingCapacityKgPerSecond}};
}

inline FAssetInventory DecodeAssets(const Json& Value)
{
    FAssetInventory Result;
    Result.ControllerId = ReadUnsigned<std::uint64_t>(Value.at("ControllerId"));
    const auto& Stocks = Value.at("Resources");
    if (!Stocks.is_array()) throw std::invalid_argument("Resources must be an array");
    Result.Resources.reserve(Stocks.size());
    for (const auto& Stock : Stocks)
        Result.Resources.push_back({ReadUnsigned<std::uint32_t>(Stock.at("ResourceId")),
            ReadMass(Stock.at("StockKg")), ReadMass(Stock.at("ReservedKg"))});
    Result.InfrastructureMassKg = ReadMass(Value.at("InfrastructureMassKg"));
    Result.StoredEnergyJoules = Value.at("StoredEnergyJoules").get<double>();
    Result.PowerCapacityWatts = Value.at("PowerCapacityWatts").get<double>();
    Result.ProcessingCapacityKgPerSecond = Value.at("ProcessingCapacityKgPerSecond").get<double>();
    ValidatePersistentData(Result);
    return Result;
}

inline Json Encode(const FBodyPersistentData& Value)
{
    ValidatePersistentData(Value);
    return {{"Assets", Encode(Value.Assets)}};
}

inline Json Encode(const FSystemPersistentData& Value)
{
    ValidatePersistentData(Value);
    const auto& Cloud = Value.DysonCloud;
    return {{"StrategicallyActive", Value.StrategicallyActive}, {"Assets", Encode(Value.Assets)},
        {"DysonCloud", {{"MassKg", Cloud.MassKg.str()}, {"InnerRadiusMeters", Cloud.InnerRadiusMeters},
            {"OuterRadiusMeters", Cloud.OuterRadiusMeters}, {"CoveringFraction", Cloud.CoveringFraction},
            {"ConversionEfficiency", Cloud.ConversionEfficiency}}}};
}

inline FSystemPersistentData DecodeSystem(const Json& Value)
{
    FSystemPersistentData Result;
    Result.StrategicallyActive = Value.at("StrategicallyActive").get<bool>();
    Result.Assets = DecodeAssets(Value.at("Assets"));
    const auto& Cloud = Value.at("DysonCloud");
    Result.DysonCloud = {ReadMass(Cloud.at("MassKg")), Cloud.at("InnerRadiusMeters").get<double>(),
        Cloud.at("OuterRadiusMeters").get<double>(), Cloud.at("CoveringFraction").get<double>(),
        Cloud.at("ConversionEfficiency").get<double>()};
    ValidatePersistentData(Result);
    return Result;
}

template<class T> inline Json EncodeTable(const std::unordered_map<std::uint32_t, T>& Table)
{
    std::vector<std::uint32_t> Ids;
    Ids.reserve(Table.size());
    for (const auto& [Id, Value] : Table) Ids.push_back(Id);
    std::sort(Ids.begin(), Ids.end());
    Json Result = Json::array();
    for (auto Id : Ids) Result.push_back({{"Id", Id}, {"Value", Encode(Table.at(Id))}});
    return Result;
}

inline Json Encode(const FCatalogPersistentData& Value)
{
    return {{"Schema", 1}, {"InformationStepSeconds", InformationStepSeconds},
        {"Bodies", EncodeTable(Value.Bodies)}, {"Systems", EncodeTable(Value.Systems)}};
}

template<class T, class F> inline void DecodeTable(const Json& Values,
    std::unordered_map<std::uint32_t, T>& Result, F DecodeValue)
{
    if (!Values.is_array()) throw std::invalid_argument("Persistent table must be an array");
    Result.reserve(Values.size());
    for (const auto& Entry : Values)
    {
        auto Id = ReadUnsigned<std::uint32_t>(Entry.at("Id"));
        if (!Id || !Result.emplace(Id, DecodeValue(Entry.at("Value"))).second)
            throw std::invalid_argument("Zero or duplicate persistent object ID");
    }
}

inline FCatalogPersistentData Decode(const Json& Value)
{
    if (ReadUnsigned<std::uint32_t>(Value.at("Schema")) != 1
        || ReadUnsigned<std::uint64_t>(Value.at("InformationStepSeconds")) != InformationStepSeconds)
        throw std::invalid_argument("Incompatible persistent data schema or information step");
    FCatalogPersistentData Result;
    DecodeTable(Value.at("Bodies"), Result.Bodies,
        [](const Json& Body) { return FBodyPersistentData{DecodeAssets(Body.at("Assets"))}; });
    DecodeTable(Value.at("Systems"), Result.Systems, DecodeSystem);
    return Result;
}
}

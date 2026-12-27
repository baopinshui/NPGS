#pragma once

#include <cmath>
#include <cstdint>
#include <stdexcept>
#include <unordered_map>
#include <vector>
#include <boost/multiprecision/cpp_int.hpp>

namespace Npgs::World
{
// 信息计算和历史提交的固定步长；不作为渲染帧或局部物理积分步长。
inline constexpr std::int64_t InformationStepSeconds = 30LL * 24 * 3600;

// 质量账本以整千克记账；过程不足 1 kg 的余量由未来的过程组件单独持有。
// checked 禁止经济数量溢出/下溢后静默回绕；线格式不依赖 Boost 对象布局。
using FAssetMass = boost::multiprecision::checked_uint128_t;

struct FResourceStock
{
    std::uint32_t ResourceId = 0; // 稳定的资源定义 ID，0 无效。
    FAssetMass StockKg = 0;
    FAssetMass ReservedKg = 0;   // StockKg 的子集；可用量为两者之差。
    bool operator==(const FResourceStock&) const = default;
};

struct FAssetInventory
{
    std::uint64_t ControllerId = 0; // 决策主体 ID；0 表示未分配，不等同于星体 ID。
    std::vector<FResourceStock> Resources; // 按 ResourceId 严格递增。
    FAssetMass InfrastructureMassKg = 0;  // 已安装的普通设施，不含库存和戴森云。
    double StoredEnergyJoules = 0.0;
    double PowerCapacityWatts = 0.0;
    double ProcessingCapacityKgPerSecond = 0.0;
    bool operator==(const FAssetInventory&) const = default;
};

struct FDysonCloudState
{
    FAssetMass MassKg = 0;
    double InnerRadiusMeters = 0.0;
    double OuterRadiusMeters = 0.0;
    double CoveringFraction = 0.0;
    double ConversionEfficiency = 0.0;
    bool operator==(const FDysonCloudState&) const = default;
};

struct FBodyPersistentData
{
    FAssetInventory Assets;
    bool operator==(const FBodyPersistentData&) const = default;
};

struct FSystemPersistentData
{
    bool StrategicallyActive = false; // 可操作地图的显式成员资格，独立于可见性和驻留。
    FAssetInventory Assets;           // 系统直属资产，不重复汇总成员天体的资产。
    FDysonCloudState DysonCloud;
    bool operator==(const FSystemPersistentData&) const = default;
};

struct FCatalogPersistentData
{
    // 目录拥有组件；键均为目录的稳定 ID，不是 vector 下标。
    // 已登记但不在这些表中的对象语义上拥有默认值，不额外分配内存。
    std::unordered_map<std::uint32_t, FBodyPersistentData> Bodies;
    std::unordered_map<std::uint32_t, FSystemPersistentData> Systems;
    bool operator==(const FCatalogPersistentData&) const = default;
};

inline void ValidateAssetScalar(double Value)
{
    if (!std::isfinite(Value) || Value < 0.0)
        throw std::invalid_argument("Asset quantity must be finite and nonnegative");
}

inline void ValidatePersistentData(const FAssetInventory& Value)
{
    std::uint32_t Previous = 0;
    for (const auto& Stock : Value.Resources)
    {
        if (Stock.ResourceId <= Previous || Stock.ReservedKg > Stock.StockKg)
            throw std::invalid_argument("Invalid resource order or reservation");
        Previous = Stock.ResourceId;
    }
    ValidateAssetScalar(Value.StoredEnergyJoules);
    ValidateAssetScalar(Value.PowerCapacityWatts);
    ValidateAssetScalar(Value.ProcessingCapacityKgPerSecond);
}

inline void ValidatePersistentData(const FBodyPersistentData& Value)
{
    ValidatePersistentData(Value.Assets);
}

inline void ValidatePersistentData(const FSystemPersistentData& Value)
{
    ValidatePersistentData(Value.Assets);
    const auto& Cloud = Value.DysonCloud;
    ValidateAssetScalar(Cloud.InnerRadiusMeters);
    ValidateAssetScalar(Cloud.OuterRadiusMeters);
    ValidateAssetScalar(Cloud.CoveringFraction);
    ValidateAssetScalar(Cloud.ConversionEfficiency);
    if (Cloud.InnerRadiusMeters > Cloud.OuterRadiusMeters
        || Cloud.CoveringFraction > 1.0 || Cloud.ConversionEfficiency > 1.0)
        throw std::invalid_argument("Invalid Dyson cloud extent or efficiency");
}
}

#pragma once

#include <algorithm>
#include <cstdint>
#include <limits>
#include <vector>

namespace Npgs::World
{
// 逻辑页保持磁盘身份；紧凑槽只在当前 GPU 帧内有效，不能存入对象句柄。
class FCatalogResidency
{
public:
    static constexpr std::uint32_t Missing = std::numeric_limits<std::uint32_t>::max();
    static constexpr std::uint32_t SourcesPerPage = 256;
    static constexpr std::uint32_t SlotsPerPage = SourcesPerPage + 1;

    template<class F>
    void Update(std::size_t PageCount, F&& IsResident)
    {
        for (std::uint32_t Slot = 0; Slot < _Owners.size();)
        {
            auto Page = _Owners[Slot];
            if (Page < PageCount && IsResident(Page))
            {
                ++Slot;
                continue;
            }
            _Slots[Page] = Missing;
            auto Last = _Owners.back();
            _Owners[Slot] = Last;
            _Versions[Slot] = 0; // 换入的页必须重传，即使其内容版本没有改变。
            _Slots[Last] = Slot;
            _Owners.pop_back();
            _Versions.pop_back();
            if (Last == Page) _Slots[Page] = Missing;
        }
        _Slots.resize(PageCount, Missing);
        for (std::uint32_t Page = 0; Page < PageCount; ++Page)
        {
            if (!IsResident(Page) || _Slots[Page] != Missing) continue;
            _Slots[Page] = static_cast<std::uint32_t>(_Owners.size());
            _Owners.push_back(Page);
            _Versions.push_back(0);
        }
    }

    std::uint32_t Slot(std::uint32_t Page) const { return _Slots[Page]; }
    const std::vector<std::uint32_t>& Owners() const { return _Owners; }
    std::vector<std::uint32_t>& Versions() { return _Versions; }
    void Invalidate() { std::fill(_Versions.begin(), _Versions.end(), 0); }
    void Clear() { _Owners.clear(); _Slots.clear(); _Versions.clear(); }

private:
    std::vector<std::uint32_t> _Owners, _Slots, _Versions;
};
}

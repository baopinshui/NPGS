#pragma once

#include "StellarSystems.h"
#include <algorithm>
#include <map>
#include <unordered_map>
#include <unordered_set>

namespace Npgs::World
{
// 每个已完成 fence 的渲染帧槽独立拥有地址；物理块仍归目录所有。
class FWorldlineResidency
{
public:
    explicit FWorldlineResidency(std::size_t BudgetBytes = 64 * 1024 * 1024)
        : _BudgetWords(std::max<std::size_t>(1, BudgetBytes / sizeof(glm::vec4))) {}

    struct FEntry
    {
        std::shared_ptr<const FCatalogWorldlineBlock> Block;
        std::size_t Offset = 0;
        std::uint64_t Used = 0;
        bool Uploaded = false;
        std::vector<std::size_t> Children;
    };

    void Clear() { _Entries.clear(); _Free.clear(); _Words = _LiveWords = _Serial = 0; }

    void Prepare(const FCatalogWorldlineBlocks& Roots)
    {
        ++_Serial;
        _AddressesChanged = false;
        std::unordered_set<const FCatalogWorldlineBlock*> Required;
        for (const auto& Root : Roots) if (Root)
        {
            Required.insert(Root.get());
            for (const auto& Child : Root->Children) Required.insert(Child.get());
        }
        std::vector<const FCatalogWorldlineBlock*> Cold;
        for (auto& [Key, Entry] : _Entries)
        {
            if (Required.contains(Key)) Entry.Used = _Serial;
            else Cold.push_back(Key);
        }
        std::sort(Cold.begin(), Cold.end(), [&](auto A, auto B) { return _Entries.at(A).Used < _Entries.at(B).Used; });
        std::size_t Missing = 0;
        for (auto Key : Required) if (!_Entries.contains(Key)) Missing += Key->Coefficients.size();
        // 预算只回收不再被本帧引用的块，不能删除有效光路所需的区间来换帧率。
        for (auto Key : Cold)
        {
            const auto& Entry = _Entries.at(Key);
            if (_LiveWords + Missing <= _BudgetWords && _Serial - Entry.Used <= 120) break;
            Release(Entry.Offset, Entry.Block->Coefficients.size());
            _Entries.erase(Key);
        }
        // 仅在明显碎片化时把尾部块迁入前方空洞；一次最多迁移约 1 MiB 或一个更大的块。
        if (_Words > 2 * std::max(_LiveWords + Missing, _BudgetWords))
        {
            std::vector<const FCatalogWorldlineBlock*> Tail;
            for (const auto& [Key, Entry] : _Entries) Tail.push_back(Key);
            std::sort(Tail.begin(), Tail.end(), [&](auto A, auto B) { return _Entries.at(A).Offset > _Entries.at(B).Offset; });
            std::size_t Moved = 0;
            constexpr std::size_t MoveBudget = 1024 * 1024 / sizeof(glm::vec4);
            for (auto Key : Tail)
            {
                auto& Entry = _Entries.at(Key);
                auto Count = Entry.Block->Coefficients.size();
                if (Moved && Moved + Count > MoveBudget) continue;
                auto Hole = std::find_if(_Free.begin(), _Free.end(), [&](const auto& Space) {
                    return Space.first < Entry.Offset && Space.second >= Count;
                });
                if (Hole == _Free.end()) continue;
                auto Previous = Entry.Offset;
                Entry.Offset = Allocate(Count);
                Release(Previous, Count);
                Entry.Uploaded = false;
                _AddressesChanged = true;
                Moved += Count;
                if (Moved >= MoveBudget) break;
            }
        }
        auto Acquire = [&](const auto& Block) {
            if (_Entries.contains(Block.get())) return;
            auto Offset = Allocate(Block->Coefficients.size());
            _Entries.emplace(Block.get(), FEntry{Block, Offset, _Serial});
        };
        for (const auto& Root : Roots) if (Root)
        {
            Acquire(Root);
            for (const auto& Child : Root->Children) Acquire(Child);
        }
        for (const auto& Root : Roots) if (Root)
        {
            auto& Entry = _Entries.at(Root.get());
            std::vector<std::size_t> Children;
            for (const auto& Child : Root->Children) Children.push_back(At(Child).Offset);
            if (Children != Entry.Children)
            {
                Entry.Children = std::move(Children);
                Entry.Uploaded = false;
            }
        }
    }

    const FEntry& At(const std::shared_ptr<const FCatalogWorldlineBlock>& Block) const { return _Entries.at(Block.get()); }
    auto& Entries() { return _Entries; }
    std::size_t Words() const { return _Words; }
    std::size_t LiveWords() const { return _LiveWords; }
    bool AddressesChanged() const { return _AddressesChanged; }

private:
    std::size_t Allocate(std::size_t Count)
    {
        for (auto It = _Free.begin(); It != _Free.end(); ++It)
        {
            if (It->second < Count) continue;
            auto Offset = It->first, Remaining = It->second - Count;
            _Free.erase(It);
            if (Remaining) _Free.emplace(Offset + Count, Remaining);
            _LiveWords += Count;
            return Offset;
        }
        auto Offset = _Words;
        _Words += Count;
        _LiveWords += Count;
        return Offset;
    }

    void Release(std::size_t Offset, std::size_t Count)
    {
        _LiveWords -= Count;
        auto Next = _Free.lower_bound(Offset);
        if (Next != _Free.begin())
        {
            auto Previous = std::prev(Next);
            if (Previous->first + Previous->second == Offset)
            {
                Offset = Previous->first;
                Count += Previous->second;
                _Free.erase(Previous);
            }
        }
        if (Next != _Free.end() && Offset + Count == Next->first)
        {
            Count += Next->second;
            _Free.erase(Next);
        }
        if (Offset + Count == _Words) _Words = Offset;
        else _Free.emplace(Offset, Count);
    }

    std::unordered_map<const FCatalogWorldlineBlock*, FEntry> _Entries;
    std::map<std::size_t, std::size_t> _Free;
    std::size_t _Words = 0, _LiveWords = 0;
    std::uint64_t _Serial = 0;
    bool _AddressesChanged = false;
    std::size_t _BudgetWords;
};
}

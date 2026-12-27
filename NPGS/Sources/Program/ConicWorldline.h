#pragma once

#include "ConicOrbit.h"
#include <glm/glm.hpp>
#include <glm/gtc/type_ptr.hpp>
#include <vector>

namespace Npgs::World::Binary::Conic
{
struct FWorldlineRange
{
    unsigned Offset = 0, Count = 0, Stride = 0;
    float EndLow = 0.0f;
};

// 与 GPU 的补偿乘加和求差保持同一端点表示，用于发布可表示的覆盖区间。
inline float WorldlineTimeDifference(double Reference, float Time, double Scale, double Target)
{
    float ReferenceHigh = float(Reference), TargetHigh = float(Target);
    float ScaleHigh = float(Scale), ScaleLow = float(Scale - double(ScaleHigh));
    float TimeHigh = Time * ScaleHigh;
    float TimeLow = std::fma(Time, ScaleHigh, -TimeHigh) + Time * ScaleLow;
    float High = ReferenceHigh - TargetHigh;
    float B = High - ReferenceHigh;
    float Low = (ReferenceHigh - (High - B)) - (TargetHigh + B);
    Low += float(Reference - double(ReferenceHigh)) - float(Target - double(TargetHigh));
    float Sum = High + TimeHigh;
    B = Sum - High;
    Low += (High - (Sum - B)) + (TimeHigh - B) + TimeLow;
    return Sum + Low;
}

// 只转换已有压缩轨道，不持有物理状态。参考时刻采用轨道时间，TimeScale 转为调用方时间单位。
template<class TSegments>
inline FWorldlineRange AppendWorldline(const TSegments& Segments, bool Planar,
    double Reference, double TimeScale, std::vector<glm::vec4>& Worldlines)
{
    FWorldlineRange Range{unsigned(Worldlines.size()), unsigned(Segments.size()), Planar ? 5u : 19u};
    double LastEnd = (Segments.back().End - Reference) * TimeScale;
    Range.EndLow = float(LastEnd - double(float(LastEnd)));
    for (const auto& Segment : Segments)
    {
        double Begin = (Segment.Begin - Reference) * TimeScale;
        Worldlines.emplace_back(float(Begin), float(1.0 / ((Segment.End - Segment.Begin) * TimeScale)),
            float((Segment.End - Reference) * TimeScale), float(Begin - double(float(Begin))));
        if (Planar)
        {
            for (unsigned I = 0; I < 6; I += 2)
            {
                const auto& A = Segment.Coefficients[I];
                const auto& B = Segment.Coefficients[I + 1];
                Worldlines.emplace_back(float(A[0]), float(A[2]), float(B[0]), float(B[2]));
            }
            Worldlines.emplace_back(0.0f);
        }
        else for (const auto& C : Segment.Coefficients)
        {
            Worldlines.emplace_back(float(C[0]),float(C[1]),float(C[2]),float(C[3]));
            Worldlines.emplace_back(float(C[4]),float(C[5]),float(C[6]),float(C[7]));
            Worldlines.emplace_back(float(C[8]),float(C[9]),float(C[10]),float(C[11]));
        }
    }
    // A direct table brackets the exact polynomial segment; it does not resample the orbit.
    // Small blocks need at most two comparisons. Larger blocks use O(segment count)
    // brackets across their full interval, independent of orbital period or history age.
    unsigned BinCount = Segments.size() > 4 && Segments.size() < 65536
        ? 2u * unsigned(Segments.size()) : 0u;
    double BeginBin = Segments.front().Begin;
    double BinWidth = (Segments.back().End - BeginBin) / std::max(1u, BinCount);
    double Padding = BinWidth / 8.0;
    double BeginRelative = (BeginBin - Reference) * TimeScale;
    Worldlines.emplace_back(float(BeginRelative), float(BeginRelative - double(float(BeginRelative))),
        float(1.0 / (BinWidth * TimeScale)), float(BinCount));
    unsigned First = 0, Last = 0;
    for (unsigned Bin = 0; Bin < BinCount; Bin += 4)
    {
        glm::vec4 Entries(0.0f);
        for (unsigned J = 0; J < 4 && Bin + J < BinCount; ++J)
        {
            double Begin = BeginBin + (Bin + J) * BinWidth;
            while (First + 1 < Segments.size() && Segments[First].End < Begin - Padding) ++First;
            Last = std::max(Last, First);
            while (Last + 1 < Segments.size() && Segments[Last].End < Begin + BinWidth + Padding) ++Last;
            Entries[J] = glm::uintBitsToFloat(First | (Last << 16));
        }
        Worldlines.push_back(Entries);
    }
    return Range;
}
}

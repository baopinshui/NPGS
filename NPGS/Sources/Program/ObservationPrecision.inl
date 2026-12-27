// Included by StellarCatalog.cpp outside its namespace.
#include <boost/multiprecision/cpp_int.hpp>
#include <cstring>

namespace Npgs::World
{
// 先在整数域求距离与 c 的比值，再转回 Q40；不经过巨大的 double 光行时。
FDuration ObservationLightTime(const FPosition& Source, const FPosition& Receiver)
{
    using namespace boost::multiprecision;
    auto Integer = [](FCoordinate Coordinate) {
        auto Bytes = Coordinate.Encode();
        std::array<std::uint64_t, 2> Words;
        std::memcpy(Words.data(), Bytes.data(), Bytes.size());
        int256_t Result = (int256_t(Words[1]) << 64) + Words[0];
        if (Words[1] >> 63) Result -= int256_t(1) << 128;
        return Result;
    };
    uint512_t Squared = 0;
    const FCoordinate A[]{Source.X, Source.Y, Source.Z};
    const FCoordinate B[]{Receiver.X, Receiver.Y, Receiver.Z};
    for (int I = 0; I < 3; ++I)
    {
        auto Difference = Integer(A[I]) - Integer(B[I]);
        uint512_t Magnitude(Difference < 0 ? -Difference : Difference);
        Squared += Magnitude * Magnitude;
    }
    // 坐标 Q32 到时间 Q40 多八位，平方根前扩大 2^16。
    uint512_t Ticks = sqrt(Squared << 16) / 299792458;
    return FDuration::FromWords(static_cast<std::uint64_t>(Ticks & ((uint512_t(1) << 64) - 1)),
        static_cast<std::uint64_t>(Ticks >> 64));
}

}

#pragma once

#include <array>
#include <bit>
#include <cmath>
#include <compare>
#include <cstdint>
#include <stdexcept>
#include <glm/vec3.hpp>
#include <glm/vec4.hpp>

namespace Npgs::World
{
// 二补码定点数；存储与运算不依赖编译器的 __int128 或 long double。
// 浮点输入向零截断，误差小于一个最低位；不能恢复输入 double 已丢失的位。
template<unsigned FractionBits>
class TFixed128
{
    static_assert(FractionBits > 0 && FractionBits < 64);
public:
    static TFixed128 FromWords(std::uint64_t Low, std::uint64_t High)
    {
        TFixed128 Value;
        Value._Low = Low;
        Value._High = High;
        return Value;
    }

    static TFixed128 FromInteger(std::int64_t Value)
    {
        auto Bits = std::bit_cast<std::uint64_t>(Value);
        return FromWords(Bits << FractionBits,
            (Bits >> (64 - FractionBits)) | (Value < 0 ? (~std::uint64_t(0) << FractionBits) : 0));
    }

    static TFixed128 FromDouble(double Value)
    {
        if (!std::isfinite(Value)) throw std::invalid_argument("Non-finite fixed-point input");
        if (Value == 0.0) return {};
        bool Negative = Value < 0.0;
        int Exponent;
        double Mantissa = std::frexp(std::abs(Value), &Exponent);
        if (Exponent + int(FractionBits) > 127)
        {
            if (Negative && Value == -std::ldexp(1.0, 127 - FractionBits))
                return FromWords(0, std::uint64_t(1) << 63);
            throw std::overflow_error("Fixed-point input outside signed 128-bit range");
        }
        std::uint64_t Significand = std::uint64_t(std::ldexp(Mantissa, 53));
        int Shift = Exponent + int(FractionBits) - 53;
        TFixed128 Result;
        if (Shift <= -64) return Result;
        if (Shift < 0) Result._Low = Significand >> -Shift;
        else if (Shift == 0) Result._Low = Significand;
        else if (Shift < 64)
        {
            Result._Low = Significand << Shift;
            Result._High = Significand >> (64 - Shift);
        }
        else Result._High = Significand << (Shift - 64);
        return Negative ? -Result : Result;
    }

    double ToDouble() const
    {
        // 先取无符号绝对值，避免负数高低字抵消而丢掉厘米/皮秒。
        bool Negative = (_High >> 63) != 0;
        auto Magnitude = Negative ? Complement() : *this;
        constexpr double HighScale = double(std::uint64_t(1) << (64 - FractionBits));
        constexpr double LowScale = 1.0 / double(std::uint64_t(1) << FractionBits);
        double Value = double(Magnitude._High) * HighScale + double(Magnitude._Low) * LowScale;
        return Negative ? -Value : Value;
    }

    TFixed128 operator+(const TFixed128& Other) const
    {
        auto Low = _Low + Other._Low;
        auto High = _High + Other._High + (Low < _Low);
        if (((~(_High ^ Other._High) & (_High ^ High)) >> 63) != 0)
            throw std::overflow_error("Fixed-point addition overflow");
        return FromWords(Low, High);
    }

    TFixed128 operator-(const TFixed128& Other) const
    {
        auto Low = _Low - Other._Low;
        auto High = _High - Other._High - (_Low < Other._Low);
        if ((((_High ^ Other._High) & (_High ^ High)) >> 63) != 0)
            throw std::overflow_error("Fixed-point subtraction overflow");
        return FromWords(Low, High);
    }

    TFixed128 operator-() const
    {
        if (_High == (std::uint64_t(1) << 63) && _Low == 0)
            throw std::overflow_error("Fixed-point negation overflow");
        return Complement();
    }

    TFixed128& operator+=(const TFixed128& Other) { return *this = *this + Other; }
    TFixed128 ScaledBy(std::uint64_t Factor) const
    {
        TFixed128 Result, Term = *this;
        while (Factor != 0)
        {
            if (Factor & 1) Result += Term;
            Factor >>= 1;
            if (Factor != 0) Term += Term;
        }
        return Result;
    }
    bool operator==(const TFixed128&) const = default;
    std::strong_ordering operator<=>(const TFixed128& Other) const
    {
        auto HighOrder = std::bit_cast<std::int64_t>(_High) <=> std::bit_cast<std::int64_t>(Other._High);
        return HighOrder != 0 ? HighOrder : _Low <=> Other._Low;
    }

    // 固定小端线格式。调用方单独写版本和单位，不直接保存 C++ 对象布局。
    std::array<std::uint8_t, 16> Encode() const
    {
        std::array<std::uint8_t, 16> Bytes{};
        for (unsigned I = 0; I < 8; ++I)
        {
            Bytes[I] = std::uint8_t(_Low >> (8 * I));
            Bytes[I + 8] = std::uint8_t(_High >> (8 * I));
        }
        return Bytes;
    }

    static TFixed128 Decode(const std::array<std::uint8_t, 16>& Bytes)
    {
        std::uint64_t Low = 0, High = 0;
        for (unsigned I = 0; I < 8; ++I)
        {
            Low |= std::uint64_t(Bytes[I]) << (8 * I);
            High |= std::uint64_t(Bytes[I + 8]) << (8 * I);
        }
        return FromWords(Low, High);
    }

private:
    TFixed128 Complement() const { return FromWords(~_Low + 1, ~_High + (_Low == 0)); }
    std::uint64_t _Low = 0;
    std::uint64_t _High = 0;
};

using FCoordinate = TFixed128<32>; // m，2^-32 m。
using FDuration = TFixed128<40>;   // s，2^-40 s。

struct FPosition
{
    FCoordinate X, Y, Z;

    FPosition Offset(const glm::dvec3& Meters) const
    {
        return {X + FCoordinate::FromDouble(Meters.x), Y + FCoordinate::FromDouble(Meters.y),
                Z + FCoordinate::FromDouble(Meters.z)};
    }
    glm::dvec3 RelativeTo(const FPosition& Origin) const
    {
        return {(X - Origin.X).ToDouble(), (Y - Origin.Y).ToDouble(), (Z - Origin.Z).ToDouble()};
    }
    std::array<glm::uvec4, 3> Words() const
    {
        std::array<glm::uvec4, 3> Result{};
        const FCoordinate Coordinates[]{X, Y, Z};
        for (unsigned Axis = 0; Axis < 3; ++Axis)
        {
            auto Bytes = Coordinates[Axis].Encode();
            for (unsigned Word = 0; Word < 4; ++Word)
                for (unsigned Byte = 0; Byte < 4; ++Byte)
                    Result[Axis][Word] |= std::uint32_t(Bytes[4 * Word + Byte]) << (8 * Byte);
        }
        return Result;
    }
    static FPosition FromWords(const std::array<glm::uvec4, 3>& Words)
    {
        std::array<FCoordinate, 3> Coordinates;
        for (unsigned Axis = 0; Axis < 3; ++Axis)
            Coordinates[Axis] = FCoordinate::FromWords(std::uint64_t(Words[Axis].x)
                | (std::uint64_t(Words[Axis].y) << 32), std::uint64_t(Words[Axis].z)
                | (std::uint64_t(Words[Axis].w) << 32));
        return {Coordinates[0], Coordinates[1], Coordinates[2]};
    }
    bool operator==(const FPosition&) const = default;
};

// 先分开定点整数秒和小数秒再模周期，保留巨大年代中的局部周期相位。
inline double DurationRemainder(FDuration Duration, double PeriodSeconds)
{
    auto Words = Duration.Encode();
    bool Negative = (Words[15] & 0x80) != 0;
    if (Negative) Duration = -Duration;
    Words = Duration.Encode();
    double Remainder = 0.0;
    for (int I = 15; I >= 5; --I)
        Remainder = std::fmod(Remainder * 256.0 + Words[I], PeriodSeconds);
    double Fraction = 0.0;
    for (int I = 0; I < 5; ++I) Fraction += std::ldexp(double(Words[I]), 8 * I - 40);
    return (Negative ? -1.0 : 1.0) * std::remainder(Remainder + Fraction, PeriodSeconds);
}

struct FInstant
{
    FDuration SinceEpoch;
    FInstant operator+(const FDuration& Duration) const { return {SinceEpoch + Duration}; }
    FDuration operator-(const FInstant& Other) const { return SinceEpoch - Other.SinceEpoch; }
    auto operator<=>(const FInstant&) const = default;
};

constexpr std::int64_t JulianYearSeconds = 31557600;
constexpr std::int64_t LightYearMeters = 9460730472580800;
static_assert(sizeof(FPosition) == 48 && sizeof(FInstant) == 16);
}

#version 450
#pragma shader_stage(compute)

layout(local_size_x = 256) in;
layout(set = 0, binding = 0) uniform sampler2DArray SourceSpectrum;
layout(rg32f, set = 0, binding = 1) uniform writeonly image2DArray DestinationSpectrum;

layout(push_constant) uniform Parameters
{
    ivec2 Size;
    int Transform;
    int LayerCount;
    ivec4 Support;
};

layout(constant_id = 0) const uint MaximumLength = 4096u;
// 0/1: complex kernel transforms; 2/3: real forward rows/columns; 4/5: real inverse columns/rows.
layout(constant_id = 1) const int TransformMode = -1;
layout(constant_id = 2) const uint TransformLength = 0u;
shared vec2 Row[MaximumLength + MaximumLength / 32u];
#define ROW(i) Row[(i) + ((i) >> 5u)]
shared vec2 Twiddle[MaximumLength / 2u];

vec2 ComplexMultiply(vec2 A, vec2 B)
{
    return vec2(A.x * B.x - A.y * B.y, A.x * B.y + A.y * B.x);
}

bool InsideSpatialSupport(uint index, uint length, int first, int count)
{
    int signedIndex = index < length / 2u ? int(index) : int(index) - int(length);
    return signedIndex >= first && signedIndex < first + count;
}

void main()
{
    uint Lane = gl_LocalInvocationID.x;
    uint RowIndex = gl_WorkGroupID.x;
    uint Layer = gl_WorkGroupID.y;
    int Mode = TransformMode < 0 ? Transform : TransformMode;
    bool RealForward = Mode == 2;
    bool RealInverse = Mode == 5;
    bool Backward = Mode == 1 || Mode >= 4;
    uint FullLength = TransformLength == 0u ? uint(Size.x) : TransformLength;
    uint Length = RealForward || RealInverse ? FullLength / 2u : FullLength;
    uint Rows = Mode == 3 || Mode == 4 ? FullLength / 2u + 1u : uint(Size.y);
    if (RowIndex >= Rows || Layer >= uint(LayerCount))
    {
        return;
    }

    if ((RealForward || RealInverse) && Support.w > 0)
        RowIndex = uint(int(RowIndex) + Support.y) & (FullLength - 1u);
    uint Bits = uint(findMSB(Length));
    for (uint x = Lane; x < Length; x += 256u)
    {
        uint Reversed = bitfieldReverse(x) >> (32u - Bits);
        vec2 value;
        if (RealForward)
        {
            uint even = 2u * x, odd = even + 1u;
            value.x = Support.z == 0 || InsideSpatialSupport(even, FullLength, Support.x, Support.z)
                ? texelFetch(SourceSpectrum, ivec3(even, RowIndex, Layer), 0).r : 0.0;
            value.y = Support.z == 0 || InsideSpatialSupport(odd, FullLength, Support.x, Support.z)
                ? texelFetch(SourceSpectrum, ivec3(odd, RowIndex, Layer), 0).r : 0.0;
        }
        else if (Mode == 3 && Support.w > 0 && !InsideSpatialSupport(x, FullLength, Support.y, Support.w))
            value = vec2(0.0);
        else if (RealInverse)
        {
            vec2 a = texelFetch(SourceSpectrum, ivec3(RowIndex, x, Layer), 0).rg;
            vec2 b = texelFetch(SourceSpectrum, ivec3(RowIndex,Length - x,Layer), 0).rg * vec2(1, -1);
            float angle = 6.28318530718 * float(x) / float(FullLength);
            value = 0.5 * (a + b + ComplexMultiply(vec2(-sin(angle), cos(angle)), a - b));
        }
        else
            value = texelFetch(SourceSpectrum, Mode == 4 ? ivec3(RowIndex, x, Layer)
                : ivec3(x, RowIndex, Layer), 0).rg;
        ROW(Reversed) = value;
    }
    float Sign = Backward ? 1.0 : -1.0;
    for (uint i = Lane; i < Length / 2u; i += 256u)
    {
        float angle = Sign * 6.28318530718 * float(i) / float(Length);
        Twiddle[i] = vec2(cos(angle), sin(angle));
    }
    barrier();

    // 融合相邻两层 radix-2；四个蝶形值留在寄存器，只在两层之后同步。
    for (uint Span = 4u; Span <= Length; Span <<= 2u)
    {
        uint Quarter = Span >> 2u;
        uint Stride = Length / Span;
        for (uint Pair = Lane; Pair < Length / 4u; Pair += 256u)
        {
            uint Within = Pair % Quarter;
            uint First = (Pair / Quarter) * Span + Within;
            vec2 w = Twiddle[Within * Stride];
            vec2 w2 = Twiddle[Within * Stride * 2u];
            vec2 a = ROW(First);
            vec2 b = ComplexMultiply(ROW(First + Quarter), w2);
            vec2 c = ROW(First + 2u * Quarter);
            vec2 d = ComplexMultiply(ROW(First + 3u * Quarter), w2);
            vec2 even = a + b;
            vec2 odd = a - b;
            vec2 upper = ComplexMultiply(c + d, w);
            vec2 lower = ComplexMultiply(c - d, vec2(-Sign * w.y, Sign * w.x));
            ROW(First) = even + upper;
            ROW(First + Quarter) = odd + lower;
            ROW(First + 2u * Quarter) = even - upper;
            ROW(First + 3u * Quarter) = odd - lower;
        }
        barrier();
    }
    if ((Bits & 1u) != 0u)
    {
        for (uint Pair = Lane; Pair < Length / 2u; Pair += 256u)
        {
            vec2 even = ROW(Pair);
            vec2 odd = ComplexMultiply(ROW(Pair + Length / 2u), Twiddle[Pair]);
            ROW(Pair) = even + odd;
            ROW(Pair + Length / 2u) = even - odd;
        }
        barrier();
    }

    float Scale = Backward ? 1.0 / float(Length) : 1.0;
    if (RealForward)
    {
        for (uint x = Lane; x <= Length; x += 256u)
        {
            vec2 a = ROW(x % Length);
            vec2 b = ROW((Length - x) % Length) * vec2(1, -1);
            vec2 value;
            if (x == 0u) value = vec2(a.x + a.y, 0.0);
            else if (x == Length) value = vec2(a.x - a.y, 0.0);
            else
            {
                float angle = -6.28318530718 * float(x) / float(FullLength);
                vec2 difference = a - b;
                value = 0.5 * (a + b + ComplexMultiply(vec2(cos(angle), sin(angle)),
                    vec2(difference.y, -difference.x)));
            }
            imageStore(DestinationSpectrum, ivec3(RowIndex, x, Layer), vec4(value, 0, 0));
        }
    }
    else for (uint x = Lane; x < Length; x += 256u)
    {
        vec2 value = ROW(x) * Scale;
        if (RealInverse)
        {
            uint even = 2u * x, odd = even + 1u;
            if (Support.z == 0 || InsideSpatialSupport(even, FullLength, Support.x, Support.z))
                imageStore(DestinationSpectrum, ivec3(even, RowIndex, Layer), vec4(value.x, 0, 0, 0));
            if (Support.z == 0 || InsideSpatialSupport(odd, FullLength, Support.x, Support.z))
                imageStore(DestinationSpectrum, ivec3(odd, RowIndex, Layer), vec4(value.y, 0, 0, 0));
        }
        else if (Mode != 4 || Support.w == 0 || InsideSpatialSupport(x, FullLength, Support.y, Support.w))
            imageStore(DestinationSpectrum, Mode == 4 ? ivec3(x, RowIndex, Layer)
            : ivec3(RowIndex, x, Layer), vec4(value, 0, 0));
    }
}

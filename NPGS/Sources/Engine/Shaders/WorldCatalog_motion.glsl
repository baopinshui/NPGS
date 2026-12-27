#ifndef NPGS_CATALOG_MOTION
#define NPGS_CATALOG_MOTION

#include "Common/ScaledVector.glsl"
#include "Common/Observation.glsl"
#include "Common/MotionRequests.glsl"
#include "Common/ConicData.glsl"
#include "WorldCatalog_joint_motion.glsl"

struct CatalogMotion
{
    vec4 Major;
    vec4 Minor;
    uvec4 Position[3];
    vec4 Timing;
    vec4 Anomaly;
    uint Parent;
    uint Kind;
    vec2 Padding;
    vec3 SystemOffset;
    uint Observation;
    float Mean;
    int PeriodExponent;
    uvec2 Reserved;
};

layout(std430, set = 0, binding = 17) readonly buffer CatalogMotionBuffer
{
    CatalogMotion CatalogMotions[];
};

layout(std430, set = 0, binding = 31) readonly buffer CatalogJointMotionBuffer
{
    CatalogJointMotion CatalogJointMotions[];
};

struct CatalogObservation
{
    uvec4 LightTime;
    uint System, Stamp;
    vec2 Delay;
};
layout(std430, set = 0, binding = 34) readonly buffer CatalogObservationBuffer
{
    CatalogObservation CatalogObservations[];
};

bool CatalogMotionCovered = true;

bool CatalogObservationReady(uint slot)
{
    if (CatalogMotions[0].Timing.w == 0.0 || slot == 0u) return true;
    uint stamp = CatalogObservations[slot].Stamp;
    uint expected = (stamp & 1u) != 0u ? floatBitsToUint(CatalogMotions[0].Padding.x)
        : CatalogMotions[0].Reserved.x;
    if (stamp != 0u && stamp == expected) return true;
    CatalogMotionCovered = false;
    RequestObservation(slot);
    return false;
}

void CatalogTouch(CatalogStar star)
{
#ifndef NPGS_MOTION_REQUESTS_READ_ONLY
    if (CatalogMotions[0].Timing.z == 0.0) return;
    if (CatalogMotions[0].Timing.w != 0.0 && star.Observation != 0u) TouchObservation(star.Observation);
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
        TouchMotionTime(floatBitsToUint(CatalogMotions[star.Motion].Padding.x), 0.0);
#endif
}

vec2 CatalogObservationDelay(CatalogStar star)
{
    if (CatalogMotions[0].Timing.w != 0.0 && star.Observation != 0u)
        return CatalogObservations[star.Observation].Delay;
    return vec2(0.0);
}


int CatalogJointStage(uint slot, float fade)
{
    CatalogJointMotion joint = CatalogJointMotions[slot];
    if (!(joint.UnitScale > 0.0))
    {
        CatalogMotionCovered = false;
        RequestMotionTime(slot, 0.0);
        return 2;
    }
    return BinaryRepresentation(-joint.MergerTime / joint.UnitScale,
        joint.FrameSeparation, joint.Binary.TotalMass, fade);
}

// 远景和近景共用本帧残骸表示；成员的轨道求值仍读取完整事件时间。
CatalogStar CatalogRepresentCompact(CatalogStar star)
{
    if (star.Motion == 0u || CatalogMotions[star.Motion].Kind != 1u) return star;
    CatalogMotion motion = CatalogMotions[star.Motion];
    uint slot = floatBitsToUint(motion.Padding.x);
    if (CatalogJointStage(slot, WorldFadeRadiusRs()) != 4) return star;
    if (motion.Padding.y < 0.0)
    {
        star.PositionRadius.w = star.Properties.z = 0.0;
        return star;
    }
    CatalogJointMotion joint = CatalogJointMotions[slot];
    star.PositionRadius.w = star.Properties.z = 2.0 * joint.Binary.RemnantMass;
    vec3 spin = joint.Binary.FinalSpin.xyz;
    vec4 q = joint.Orientation;
    spin += 2.0 * cross(q.xyz, cross(q.xyz, spin) + q.w * spin);
    float magnitude = length(spin);
    star.SpinAxis.xyz = magnitude > 0.0 ? spin / magnitude : vec3(0.0, 1.0, 0.0);
    star.Properties.y = magnitude;
    return star;
}

// Q32 二补码相减先于浮点转换；源的位置精度不依赖目录页或天空锚点。
vec2 CatalogFixedDifference(uvec4 source, uvec4 observer)
{
    uvec4 difference;
    uint carry = 0u;
    [[dont_unroll]] for (int i = 0; i < 4; ++i)
    {
        uint first, second;
        uint value = usubBorrow(source[i], observer[i], first);
        difference[i] = usubBorrow(value, carry, second);
        carry = first | second;
    }
    // 异号坐标的差可占满 128 位幅值，不能用差值符号位判定正负。
    bool negative = ((source.w ^ observer.w) & 0x80000000u) != 0u
        ? (source.w & 0x80000000u) != 0u : (difference.w & 0x80000000u) != 0u;
    if (negative)
    {
        difference = ~difference;
        for (int i = 0; i < 4; ++i) { difference[i] += 1u; if (difference[i] != 0u) break; }
    }
    precise float high = 0.0, low = 0.0;
    for (int i = 3; i >= 0; --i)
    {
        // 拆成 16 位数后各项精确可表示，不能先将整个 uint32 舍入。
        for (int part = 1; part >= 0; --part)
        {
            float value = ldexp(float((difference[i] >> uint(16 * part)) & 65535u), 32 * i + 16 * part - 32);
            precise float sum = high + value;
            precise float b = sum - high;
            low += (high - (sum - b)) + (value - b);
            high = sum;
        }
    }
    return (negative ? -1.0 : 1.0) * vec2(high, low);
}

void CatalogRelativePosition(uvec4 words[3], out vec3 high, out vec3 low)
{
    CatalogMotion frame = CatalogMotions[0];
    vec2 x = CatalogFixedDifference(words[0], frame.Position[0]);
    vec2 y = CatalogFixedDifference(words[1], frame.Position[1]);
    vec2 z = CatalogFixedDifference(words[2], frame.Position[2]);
    high = vec3(x.x, y.x, z.x);
    low = vec3(x.y, y.y, z.y);
}

// 小角度使用多项式，避免硬件 sin 的绝对误差吞掉近心点与微小时间增量。
float CatalogSin(float x)
{
    if (abs(x) >= 0.5) return sin(x);
    float y = x * x;
    return x * (1.0 + y * (-1.0 / 6.0 + y * (1.0 / 120.0
        + y * (-1.0 / 5040.0 + y / 362880.0))));
}

float CatalogKeplerMean(float e, float oneMinusE)
{
    if (abs(e) >= 0.25) return e - (1.0 - oneMinusE) * CatalogSin(e);
    float x = e * e;
    return oneMinusE * e + (1.0 - oneMinusE) * e * x
        * (1.0 / 6.0 + x * (-1.0 / 120.0 + x * (1.0 / 5040.0 - x / 362880.0)));
}

void CatalogKeplerState(vec4 major, vec4 minor, float mean, out vec3 position, out vec3 velocity)
{
    float m = mod(mean + 3.141592653589793, 6.283185307179586) - 3.141592653589793;
    // 保留很小的初相位，避免先加 pi 再减 pi 将近心点附近归零。
    if (abs(mean) <= 3.141592653589793) m = mean;
    float q = major.w, eccentricity = 1.0 - q;
    float a = abs(m);
    float e = a + eccentricity * CatalogSin(a);
    if (eccentricity > 0.8 && a < 0.5 && a > 0.0)
    {
        float p = 2.0 * q / eccentricity;
        e = 2.0 * sqrt(p) * sinh(asinh(3.0 * a / (eccentricity * p * sqrt(p))) / 3.0);
    }
    for (int i = 0; i < 5 && a > 0.0; ++i)
    {
        float h = CatalogSin(0.5 * e);
        float d = q + 2.0 * eccentricity * h * h;
        float f = CatalogKeplerMean(e, q) - a;
        e -= f / (d - 0.5 * f * eccentricity * CatalogSin(e) / d);
    }
    e *= sign(m);
    float h = CatalogSin(0.5 * e), s = CatalogSin(e), c = 1.0 - 2.0 * h * h;
    position = major.xyz * (q - 2.0 * h * h) + minor.xyz * s;
    velocity = minor.w / (q + 2.0 * eccentricity * h * h) * (-major.xyz * s + minor.xyz * c);
}


// 近参考事件直接解增量 Kepler 方程；相位和大轨道坐标均不作相减。
void CatalogKeplerDelta(vec4 major, vec4 minor, float mean0, vec2 anomaly0, float dt,
    out vec3 position, out vec3 velocity)
{
    float q = major.w, e = 1.0 - q;
    float s0 = anomaly0.x, c0 = anomaly0.y;
    float d0 = q + e * (c0 > 0.0 ? s0 * s0 / (1.0 + c0) : 1.0 - c0);
    float dm = minor.w * dt;
    float delta;
    if (abs(dm) < 0.01 * d0 * sqrt(d0))
    {
        delta = dm / d0;
        for (int i = 0; i < 3; ++i)
        {
            float x = delta * delta;
            float minusSin = delta * x * (1.0 / 6.0 - x / 120.0);
            float oneMinusCos = 2.0 * pow(CatalogSin(0.5 * delta), 2.0);
            float f = d0 * delta + e * (c0 * minusSin + s0 * oneMinusCos) - dm;
            float d = d0 + e * (c0 * oneMinusCos + s0 * CatalogSin(delta));
            delta -= f / d;
        }
    }
    else
    {
        vec3 absolutePosition;
        CatalogKeplerState(major, minor, mean0 + dm, absolutePosition, velocity);
        float oneMinusC0 = c0 > 0.0 ? s0 * s0 / (1.0 + c0) : 1.0 - c0;
        position = absolutePosition - (major.xyz * (q - oneMinusC0) + minor.xyz * s0);
        return;
    }
    float sd = CatalogSin(delta), cm1 = -2.0 * pow(CatalogSin(0.5 * delta), 2.0);
    float ds = s0 * cm1 + c0 * sd;
    float dc = c0 * cm1 - s0 * sd;
    position = major.xyz * dc + minor.xyz * ds;
    float d = d0 - e * dc;
    velocity = minor.w / d * (-major.xyz * (s0 + ds) + minor.xyz * (c0 + dc));
}

bool CatalogAddReference(uint link, inout vec3 high, inout vec3 low)
{
    while (link != 0u)
    {
        CatalogMotion motion = CatalogMotions[link];
        // The CPU composes the hierarchy in Q32; only the shared frame origin depends on the camera.
        if (motion.Timing.w != 0.0)
        {
            CatalogRelativePosition(motion.Position, high, low);
            return true;
        }
        link = motion.Parent;
    }
    return false;
}

uint64_t CatalogPhaseFold(uint64_t remainder, uint word, uint bits, uint64_t period, double inverse)
{
    // 53位周期、至多32位商：FP64只估商，低64位整数乘减恢复精确余数。
    // 商误差小于1；余数落在(-period,2*period)，一次双向校正即足够。
    double numerator = double(remainder) * double(uint64_t(1) << bits) + double(word);
    uint quotient = uint(min(numerator * inverse, 4294967295.0LF));
    int64_t residual = int64_t((remainder << bits) + uint64_t(word) - period * uint64_t(quotient));
    if (residual < int64_t(0)) residual += int64_t(period);
    if (residual >= int64_t(period)) residual -= int64_t(period);
    return uint64_t(residual);
}

uint64_t CatalogPhaseRemainder(uvec4 words, int shift, uvec2 divisor)
{
    uint64_t period = (uint64_t(divisor.y) << 32u) | uint64_t(divisor.x);
    if (shift <= -128) return uint64_t(0);
    if (shift < 0)
    {
        uint offset = uint(-shift), whole = offset >> 5u, part = offset & 31u;
        uvec4 shifted = uvec4(0u);
        for (uint i = 0u; i + whole < 4u; ++i)
        {
            shifted[i] = words[i + whole] >> part;
            if (part != 0u && i + whole + 1u < 4u)
                shifted[i] |= words[i + whole + 1u] << (32u - part);
        }
        words = shifted;
    }
    double inverse = 1.0LF / double(period);
    uint64_t remainder = uint64_t(0);
    for (int i = 3; i >= 0; --i)
        remainder = CatalogPhaseFold(remainder, words[i], 32u, period, inverse);
    for (int pending = shift; pending > 0; pending -= 32)
        remainder = CatalogPhaseFold(remainder, 0u, uint(min(pending, 32)), period, inverse);
    return remainder;
}

float CatalogBinaryPhase(uvec4 words, int exponent, uvec2 period, int periodExponent)
{
    uint64_t value = CatalogPhaseRemainder(words, exponent - periodExponent, period);
    uvec2 remainder = uvec2(uint(value), uint(value >> 32u));
    return 6.283185307179586 * ((float(remainder.y) * 4294967296.0 + float(remainder.x))
        / (float(period.y) * 4294967296.0 + float(period.x)));
}

float CatalogLazyMean(CatalogMotion motion, float time)
{
    uvec4 clock = floatBitsToUint(CatalogMotions[0].Anomaly);
    if (CatalogMotions[0].Timing.w != 0.0)
    {
        // 当前接收时刻减精确 Q40 光行时；先整型相减，保留巨大历元中的局部相位。
        uvec4 delay = CatalogObservations[motion.Observation].LightTime;
        uint borrow = 0u;
        for (int i = 0; i < 4; ++i)
        {
            uint first, second;
            uint value = usubBorrow(clock[i], delay[i], first);
            clock[i] = usubBorrow(value, borrow, second);
            borrow = first | second;
        }
    }
    bool negative = (clock.w & 0x80000000u) != 0u;
    if (negative)
    {
        clock = ~clock;
        for (int i = 0; i < 4; ++i) { clock[i] += 1u; if (clock[i] != 0u) break; }
    }
    float phase = CatalogBinaryPhase(clock, -40, floatBitsToUint(motion.Padding),
        motion.PeriodExponent);
    uint bits = floatBitsToUint(abs(time));
    uint mantissa = bits & 0x007fffffu;
    int exponent = int(bits >> 23u);
    if (exponent != 0) mantissa |= 0x00800000u;
    float delta = CatalogBinaryPhase(uvec4(mantissa, 0u, 0u, 0u),
        max(exponent, 1) - 150, floatBitsToUint(motion.Anomaly.xy), floatBitsToInt(motion.Anomaly.z));
    return motion.Mean + (negative ? -phase : phase) + (time < 0.0 ? -delta : delta);
}

bool CatalogOrbitState(uint link, float time, out vec3 position, out vec3 velocity)
{
    position = velocity = vec3(0.0);
    while (link != 0u)
    {
        CatalogMotion motion = CatalogMotions[link];
        if (!CatalogObservationReady(motion.Observation))
        {
            CatalogMotionCovered = false;
            return false;
        }
        if (motion.Kind == 1u)
        {
            vec3 offset, speed;
#ifndef NPGS_MOTION_REQUESTS_READ_ONLY
            if (CatalogMotions[0].Timing.z != 0.0)
                TouchMotionTime(floatBitsToUint(motion.Padding.x), time);
#endif
            bool covered = CatalogJointState(CatalogJointMotions[floatBitsToUint(motion.Padding.x)],
                motion.Padding.y, time, offset, speed);
            if (!covered)
            {
                CatalogMotionCovered = false;
                RequestMotionTime(floatBitsToUint(motion.Padding.x), time);
                if (!(CatalogJointMotions[floatBitsToUint(motion.Padding.x)].UnitScale > 0.0) || isnan(time) || isinf(time))
                {
                    CatalogMotionCovered = false;
                    return false;
                }
            }
            position += offset;
            velocity += speed;
        }
        else if (motion.Timing.w != 0.0)
        {
            float delta = (time - motion.Timing.x) - motion.Anomaly.z;
            delta -= round(delta / motion.Timing.y) * motion.Timing.y;
            vec3 offset, speed;
            CatalogKeplerDelta(motion.Major, motion.Minor, motion.Mean, motion.Anomaly.xy,
                delta, offset, speed);
            position += offset;
            velocity += speed;
        }
        else
        {
            vec3 offset, speed;
            CatalogKeplerState(motion.Major, motion.Minor, CatalogLazyMean(motion, time), offset, speed);
            position += offset;
            velocity += speed;
        }
        link = motion.Parent;
    }
    return true;
}

bool CatalogRenderOrbitState(CatalogStar star, float time, out vec3 position, out vec3 velocity)
{
    if (star.Motion != 0u && CatalogMotions[star.Motion].Kind == 1u)
    {
        uint slot = floatBitsToUint(CatalogMotions[star.Motion].Padding.x);
        if (CatalogJointStage(slot, WorldFadeRadiusRs()) == 4)
        {
            CatalogJointMotion joint = CatalogJointMotions[slot];
            velocity = joint.KickVelocity.xyz;
            position = joint.LengthScale * joint.MergerCenter.xyz + (time - joint.MergerTime) * velocity;
            vec4 q = joint.Orientation;
            position += 2.0 * cross(q.xyz, cross(q.xyz, position) + q.w * position);
            velocity += 2.0 * cross(q.xyz, cross(q.xyz, velocity) + q.w * velocity);
            return true;
        }
    }
    return CatalogOrbitState(star.Motion, time, position, velocity);
}

float CatalogDistanceDifference(vec3 reference, vec3 offset)
{
    float distance = WorldLength(reference);
    if (distance == 0.0) return WorldLength(offset);
    vec3 direction = reference / distance;
    return (2.0 * dot(direction, offset) + dot(offset / distance, offset))
        / (WorldLength(direction + offset / distance) + 1.0);
}

// The caller has selected the physical representation once.
CatalogStar CatalogResolveObserved(CatalogStar star, vec3 origin, float time)
{
    if (star.Motion == 0u)
    {
        star.EventTime = star.Observation != 0u && WorldObservationSystem != 0u
            && CatalogObservations[star.Observation].System == WorldObservationSystem
            ? time - WorldLength(star.PositionRadius.xyz - origin) : 0.0;
        return star;
    }
    CatalogMotion motion = CatalogMotions[star.Motion];
    vec3 root = star.PositionRadius.xyz - origin;
    vec3 referenceOffset = motion.SystemOffset;
    if (WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        referenceOffset = vec3(0.0);
        if (motion.Kind == 1u)
        {
            uint slot = floatBitsToUint(motion.Padding.x);
            CatalogJointMotion joint = CatalogJointMotions[slot];
            if (CatalogJointStage(slot, WorldFadeRadiusRs()) == 0)
            {
                int member = motion.Padding.y > 0.0 ? 0 : 1;
                referenceOffset = joint.ObservationMembers[member].xyz + joint.ObservationMembersLow[member].xyz;
            }
            else referenceOffset = joint.ObservationCenter.xyz + joint.ObservationCenterLow.xyz;
        }
    }
    vec3 center = root + referenceOffset;
    bool continuation = WorldObservationSystem != 0u && CatalogObservations[motion.Observation].System == WorldObservationSystem;
    // 已准备的独立 Kepler 单洞以自身本帧位置补偿；直达点源的时间根恰为零。
    // 同系统续传仍使用光线事件时间，不能走此解析出口。
    if (!continuation && motion.Kind == 0u && motion.Timing.w != 0.0
        && WorldHasCompactSpacetime(int(star.Properties.x)))
    {
        star.EventTime = 0.0;
        return star;
    }
    float localTime = continuation ? time - WorldLength(center) : 0.0;
    [[dont_unroll]] for (int i = 0; i <= 4; ++i)
    {
        vec3 offset, velocity;
        bool covered = CatalogRenderOrbitState(star, localTime, offset, velocity);
        if (i == 4)
        {
            star.EventTime = localTime;
            star.PositionRadius.xyz += offset;
            break;
        }
        if (!covered) return star;
        vec3 relative = root + offset;
        float distance = WorldLength(relative);
        float residual = continuation ? localTime - time + distance
            : localTime + CatalogDistanceDifference(center, offset - referenceOffset);
        float derivative = 1.0 + (distance > 0.0 ? dot(relative / distance, velocity) : 0.0);
        localTime -= residual / derivative;
    }
    return star;
}

CatalogStar CatalogObserved(CatalogStar star, vec3 origin, float time)
{
    CatalogTouch(star);
    CatalogObservationReady(star.Observation);
    star = CatalogRepresentCompact(star);
    if (star.Motion != 0u && CatalogMotions[star.Motion].Timing.w == 0.0) return star;
    return CatalogResolveObserved(star, origin, time);
}

#endif

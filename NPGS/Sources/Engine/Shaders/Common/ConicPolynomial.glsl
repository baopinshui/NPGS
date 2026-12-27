#ifndef NPGS_CONIC_POLYNOMIAL
#define NPGS_CONIC_POLYNOMIAL

#extension GL_EXT_control_flow_attributes : require

// 调用方声明只读 ConicData；区间时间与查询时间使用同一参考事件和单位。
struct ConicJet
{
    vec3 Position, Velocity;
    vec3 Spin1, Spin2;
    vec3 Center, CenterVelocity;
};

vec2 ConicScaledTime(float time, vec2 scale)
{
    precise float high = time * scale.x;
    precise float low = fma(time, scale.x, -high) + time * scale.y;
    return vec2(high, low);
}

// Error-free addition of two FP32 components. Normalize the epoch
// difference before adding the local query, so a later high-part
// cancellation cannot erase which side of a boundary the low part names.
vec2 ConicTimeSum(float a, float b)
{
    precise float sum = a + b;
    precise float part = sum - a;
    precise float residual = (a - (sum - part)) + (b - part);
    return vec2(sum, residual);
}

vec2 ConicEpochOffset(vec2 reference, vec2 target)
{
    vec2 high = ConicTimeSum(reference.x, -target.x);
    vec2 low = ConicTimeSum(reference.y, -target.y);
    vec2 main = ConicTimeSum(high.x, low.x);
    precise float residual = (high.y + low.y) + main.y;
    return ConicTimeSum(main.x, residual);
}

float ConicTimeDifference(vec2 reference, vec2 time, vec2 target)
{
    vec2 offset = ConicEpochOffset(reference, target);
    vec2 result = ConicTimeSum(offset.x, time.x);
    precise float remainder = (offset.y + time.y) + result.y;
    return result.x + remainder;
}

float ConicEndOffset(vec4 range, int stride, int base, vec2 reference, vec2 time)
{
    int last = floatBitsToInt(range.x) + stride * (int(range.y) - 1);
    float low = base < last ? ConicData[base + stride].w : range.w;
    return -ConicTimeDifference(reference, time, vec2(ConicData[base].z, low));
}

int FindConicSegment(vec4 range, int stride, vec2 reference, vec2 time)
{
    int first = floatBitsToInt(range.x);
    int lower = 0, upper = int(range.y) - 1;
    int header = first + stride * (upper + 1);
    vec4 directory = ConicData[header];
    float coordinate = ConicTimeDifference(reference, time, directory.xy) * directory.z;
    if (coordinate >= 0.0 && coordinate < directory.w)
    {
        int bin = int(coordinate);
        uint bracket = floatBitsToUint(ConicData[header + 1 + bin / 4][bin % 4]);
        lower = int(bracket & 65535u);
        upper = int(bracket >> 16u);
    }
    while (lower < upper)
    {
        int middle = (lower + upper) / 2;
        if (ConicEndOffset(range, stride, first + stride * middle, reference, time) < 0.0) lower = middle + 1;
        else upper = middle;
    }
    return first + stride * lower;
}

ConicJet EvaluateConicPolynomial(vec4 range, int stride, vec2 reference, vec2 time)
{
    ConicJet result;
    int base = FindConicSegment(range, stride, reference, time);
    vec4 interval = ConicData[base];
    float u = ConicTimeDifference(reference, time, interval.xw) * interval.y;
    if (stride == 5)
    {
        // Exact reflection and exchange symmetry: fixed spins, no recoil, planar orbital motion.
        vec4 pair0 = ConicData[base + 1], pair1 = ConicData[base + 2], pair2 = ConicData[base + 3];
        vec2 c0 = pair0.xy, c1 = pair0.zw, c2 = pair1.xy, c3 = pair1.zw, c4 = pair2.xy, c5 = pair2.zw;
        vec2 x = c0 + u * (c1 + u * (c2 + u * (c3 + u * (c4 + u * c5))));
        vec2 v = (c1 + u * (2.0*c2 + u * (3.0*c3 + u * (4.0*c4 + u * 5.0*c5)))) * interval.y;
        result.Position = vec3(x.x, 0.0, x.y);
        result.Velocity = vec3(v.x, 0.0, v.y);
        result.Spin1 = result.Spin2 = vec3(0.0);
        result.Center = result.CenterVelocity = vec3(0.0);
    }
    else
    {
        // Three vec4 values hold one coefficient of the four physical three-vectors.
        vec4 a = vec4(0.0), b = vec4(0.0), c = vec4(0.0);
        vec3 dx = vec3(0.0), dc = vec3(0.0);
        [[dont_unroll]] for (int k = 5; k >= 0; --k)
        {
            vec4 ca = ConicData[base + 1 + 3*k];
            vec4 cb = ConicData[base + 2 + 3*k];
            vec4 cc = ConicData[base + 3 + 3*k];
            a = a*u + ca; b = b*u + cb; c = c*u + cc;
            if (k > 0) { dx = dx*u + float(k)*ca.xyz; dc = dc*u + float(k)*cc.yzw; }
        }
        result.Position = a.xyz; result.Velocity = dx*interval.y;
        result.Spin1 = vec3(a.w,b.xy); result.Spin2 = vec3(b.zw,c.x);
        result.Center = c.yzw; result.CenterVelocity = dc*interval.y;
    }
    return result;
}

// 根目录只保存稳定块的区间与地址；空洞明确报告缺失，不跨空洞外推。
// Invocation-local locator, valid only for the immutable directory address.
bool ConicCacheValid = false;
int ConicCachedDirectory = 0;
int ConicCachedEntry = 0;

ConicJet EvaluateConicWorldline(vec4 directory, vec2 reference, vec2 time, out bool covered)
{
    int first = floatBitsToInt(directory.x), count = int(directory.y);
    if (count == 0)
    {
        covered = false;
        return ConicJet(vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0), vec3(0.0));
    }
    int entry = ConicCachedEntry;
    bool cached = ConicCacheValid && ConicCachedDirectory == first;
    if (cached)
    {
        vec4 bounds = ConicData[entry];
        float fromBegin = ConicTimeDifference(reference, time, bounds.xy);
        cached = (fromBegin > 0.0 || (entry == first && fromBegin == 0.0))
            && ConicTimeDifference(reference, time, bounds.zw) <= 0.0;
    }
    if (!cached)
    {
        int lower = 0, upper = count - 1;
        while (lower < upper)
        {
            int middle = (lower + upper) / 2;
            vec4 bounds = ConicData[first + 3 * middle];
            if (ConicTimeDifference(reference, time, bounds.zw) > 0.0) lower = middle + 1;
            else upper = middle;
        }
        entry = first + 3 * lower;
        ConicCacheValid = true;
        ConicCachedDirectory = first;
        ConicCachedEntry = entry;
    }
    vec4 bounds = ConicData[entry];
    float fromBegin = ConicTimeDifference(reference, time, bounds.xy);
    float fromEnd = ConicTimeDifference(reference, time, bounds.zw);
    covered = fromBegin >= 0.0 && fromEnd <= 0.0;
    if (!covered)
    {
        reference = fromBegin < 0.0 ? bounds.xy : bounds.zw;
        time = vec2(0.0);
    }
    vec4 block = ConicData[entry + 1];
    vec2 epoch = ConicData[entry + 2].xy;
    reference = ConicEpochOffset(reference, epoch);
    vec4 range = vec4(uintBitsToFloat(uint(first) + floatBitsToUint(block.x)), block.y, 0.0, block.w);
    return EvaluateConicPolynomial(range, int(block.z), reference, time);
}

#endif

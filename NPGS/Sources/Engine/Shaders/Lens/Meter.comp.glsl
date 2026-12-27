#version 450
#pragma shader_stage(compute)
#define NPGS_MOTION_REQUESTS_READ_ONLY
#include "../Common/MotionRequests.glsl"
layout(local_size_x = 256) in;
layout(set = 0, binding = 0) uniform sampler2D SceneRadiance;
layout(std430, set = 0, binding = 1) buffer MeterBuffer { vec4 Meter; };
layout(std430, set = 0, binding = 2) buffer HistogramBuffer { vec4 MeterPadding; uint Histogram[256]; };
#define NPGS_METER_PASS
#include "CameraSettings.glsl"
shared uint LocalHistogram[256];

void BuildHistogram(uint index)
{
    LocalHistogram[index] = 0u;
    barrier();
    ivec2 size = textureSize(SceneRadiance, 0);
    uint pixels = uint(size.x * size.y);
    for (uint offset = 0u; offset < 1024u; offset += 256u)
    {
        uint linear = gl_WorkGroupID.x * 1024u + index + offset;
        if (linear >= pixels) continue;
        ivec2 pixel = ivec2(linear % uint(size.x), linear / uint(size.x));
        vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
        float weight = MeteringMode == 2 ? exp(-12.0 * dot(uv - 0.5, uv - 0.5)) : 1.0;
        if (MeteringMode == 3)
        {
            vec2 distance = abs(uv - vec2(MeterCenterX, MeterCenterY));
            vec2 radius = MeterRadius * vec2(float(size.y) / float(size.x), 1.0);
            if (any(greaterThan(distance, radius))) continue;
        }
        uint count = uint(max(1.0, round(16.0 * weight)));
        vec3 color = max(texelFetch(SceneRadiance, pixel, 0).rgb, vec3(0.0));
        float luminance = dot(min(color, vec3(1e35)), vec3(0.2126, 0.7152, 0.0722));
        // 零号格保留黑背景面积；平均测光使用同一亮度下限，不随背景星点出现而改变统计面积。
        if (!(luminance > 1e-20) || isnan(luminance) || isinf(luminance))
        {
            atomicAdd(LocalHistogram[0], count);
            continue;
        }
        float bin = clamp((log2(luminance) + 96.0) * (254.0 / 192.0) + 1.0, 1.0, 255.0);
        uint lower = uint(bin);
        uint upperCount = uint(round(fract(bin) * float(count)));
        // 在相邻格之间分配，曝光不会随亮度跨过 log 格边界跳动。
        atomicAdd(LocalHistogram[lower], count - upperCount);
        if (upperCount != 0u) atomicAdd(LocalHistogram[lower + 1u], upperCount);
    }
    barrier();
    if (LocalHistogram[index] != 0u) atomicAdd(Histogram[index], LocalHistogram[index]);
}

float BinLog(int bin)
{
    return -96.0 + float(bin - 1) * (192.0 / 254.0);
}

void main()
{
    uint index = gl_LocalInvocationID.x;
    if (MeterPass == 0)
    {
        BuildHistogram(index);
        return;
    }
    if (index != 0u) return;
    float mode = float(MeteringMode + 4 * HdrMode + 16 * HdrBeforeLens);
    if (MeteringMode == 0 && (HdrMode != 2 || (SensorEnabled != 0 && SensorMode == 0)))
    {
        Meter = vec4(ExposureEV, 0.0, 1.0, mode);
        return;
    }
    float total = 0.0;
    for (int bin = 1; bin < 256; ++bin) total += float(Histogram[bin]);
    float area = total + float(Histogram[0]);
    float low = area * 0.05, high = area * 0.98;
    // 亮区以全画面加权面积衡量；保留全部顶端光量，远景小盘不能当作异常亮点剔除。
    float brightHigh = area;
    float brightLow = max(float(Histogram[0]), area - area * 0.002);
    float prefix = float(Histogram[0]);
    float count = max(0.0, min(prefix, high) - low);
    float sum = count * log2(1e-20); // 与 BuildHistogram 的黑背景判据连续。
    float brightSum = 0.0, brightReference = -96.0;
    for (int bin = 1; bin < 256; ++bin)
    {
        float next = prefix + float(Histogram[bin]);
        float included = max(0.0, min(next, high) - max(prefix, low));
        float logarithm = BinLog(bin);
        sum += included * logarithm;
        count += included;
        float brightCount = max(0.0, min(next, brightHigh) - max(prefix, brightLow));
        if (brightCount > 0.0)
        {
            // 相对当前最高格累加，避免 SI 亮度平方或直接求和溢出。
            brightSum = brightSum * exp2(brightReference - logarithm) + brightCount;
            brightReference = logarithm;
        }
        prefix = next;
    }
    float transmission = log2(max(PupilTransmission, 1e-20));
    float meanLog = sum / max(count, 1.0) + transmission;
    if (total == 0.0) meanLog = log2(0.18) - 20.0;
    float meteredLog = meanLog;
    if (MeteringMode != 0 && brightSum > 0.0)
    {
        float brightLog = brightReference + log2(brightSum / max(area * 0.002, 1.0)) + transmission;
        // 亮区平均曝光后以 4 为白点参考，仍允许点源和极小高光过曝。
        meteredLog = max(meteredLog, brightLog + log2(0.18 / 4.0));
    }
    float target = MeteringMode == 0 ? ExposureEV
        : clamp(log2(0.18) - meteredLog + ExposureCompensation, -64.0, 64.0);
    bool reset = Meter.z == 0.0 || Meter.w != mode;
    if (total == 0.0 && !reset && MeteringMode != 0) target = Meter.x;
    float tau = target < Meter.x ? AdaptBright : AdaptDark;
    float blend = 1.0 - exp(-clamp(DeltaSeconds, 0.0, 0.25) / max(tau, 0.001));
    float exposure = MeteringMode == 0 || reset ? target : mix(Meter.x, target, blend);
    float globalLog = reset ? meanLog : mix(Meter.y, meanLog, blend);
    Meter = vec4(exposure, globalLog, 1.0, mode);
}

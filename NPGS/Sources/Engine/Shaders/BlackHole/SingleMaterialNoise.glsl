// 128³双通道格点值；先变换局部坐标，硬件插值保留三次/五次平滑。
layout(set = 1, binding = 11) uniform sampler3D iNoiseLut;
vec2 NoiseLut(vec3 cell, vec3 weight)
{
    return textureLod(iNoiseLut, (mod(cell, 128.0) + weight + 0.5) / 128.0, 0.0).rg;
}

float det3(vec3 a, vec3 b, vec3 c)
{
    return dot(a, cross(b, c));
}

float RandomStep(vec2 Input, float Seed)
{
    return fract(sin(dot(Input + fract(11.4514 * sin(Seed)), vec2(12.9898, 78.233))) * 43758.5453);
}

float CubicInterpolate(float x)
{
    return 3.0 * pow(x, 2.0) - 2.0 * pow(x, 3.0);
}

float PerlinNoise(vec3 position)
{
    vec3 cell = floor(position), u = fract(position);
    return 2.0 * NoiseLut(cell, u * u * (3.0 - 2.0 * u)).x - 1.0;
}

float SoftSaturate(float x)
{
    return 1.0 - 1.0 / (max(x, 0.0) + 1.0);
}

float PerlinNoise1D(float position)
{
    float u = fract(position);
    return 2.0 * NoiseLut(vec3(floor(position), 19.0, 47.0), vec3(u * u * (3.0 - 2.0 * u), 0.0, 0.0)).x - 1.0;
}

#ifdef NPGS_BH_SEPARATED_MEDIA
// 盘噪声频带至少覆盖一层。两个端点仅取部分权重，中间各层的权重恒为一。
float GenerateAccretionDiskNoise(vec3 position, float start, float end, float contrast)
{
    float lo = floor(start);
    float hi = ceil(end) - 1.0;
    float a = PerlinNoise(pow(3.0, lo) * position);
    float b = PerlinNoise(pow(3.0, hi) * position);
    float first = 1.0 + 0.1 * a * (lo + 1.0 - start);
    float last = 1.0 + 0.1 * b * (hi > lo ? (end - hi) : 0.0);
    float value = 10.0 * first;
    for (float i = lo + 1.0; i < hi; i += 1.0)
        value *= 1.0 + 0.1 * PerlinNoise(pow(3.0, i) * position);
    return log(1.0 + pow(0.1 * (value * last), contrast));
}
#else
float GenerateAccretionDiskNoise(vec3 Position, float NoiseStartLevel, float NoiseEndLevel, float ContrastLevel)
{
    float NoiseAccumulator = 10.0;
    float start = NoiseStartLevel;
    float end = NoiseEndLevel;
    int iStart = int(floor(start));
    int iEnd = int(ceil(end));

    int maxIterations = iEnd - iStart;
    for (int delta = 0; delta < maxIterations; delta++)
    {
        int i = iStart + delta;
        float iFloat = float(i);
        float w = max(0.0, min(end, iFloat + 1.0) - max(start, iFloat));
        if (w <= 0.0) continue;

        float NoiseFrequency = pow(3.0, iFloat);
        vec3 ScaledPosition = NoiseFrequency * Position;
        float noise = PerlinNoise(ScaledPosition);
        NoiseAccumulator *= (1.0 + 0.1 * noise * w);
    }
    return log(1.0 + pow(0.1 * NoiseAccumulator, ContrastLevel));
}
#endif

float Vec2ToTheta(vec2 v1, vec2 v2)
{
    float VecDot   = dot(v1, v2);
    float VecCross = v1.x * v2.y - v1.y * v2.x;
    float Angle    = asin(0.999999 * VecCross / (length(v1) * length(v2)));
    float Dx = step(0.0, VecDot);
    float Cx = step(0.0, VecCross);
    return mix(mix(-kPi - Angle, kPi - Angle, Cx), Angle, Dx);
}

float Shape(float x, float Alpha, float Beta)
{
    float k = pow(Alpha + Beta, Alpha + Beta) / (pow(Alpha, Alpha) * pow(Beta, Beta));
    return k * pow(x, Alpha) * pow(1.0 - x, Beta);
}

float PerlinNoiseCell(vec3 cell, vec3 u, float nextX)
{
    vec3 w = u * u * (3.0 - 2.0 * u);
    // 环向缝合可连接不相邻的格点，不能直接跨纹理边界插值。
    float left = NoiseLut(cell, vec3(0.0, w.yz)).x;
    float right = NoiseLut(vec3(nextX, cell.yz), vec3(0.0, w.yz)).x;
    return 2.0 * mix(left, right, w.x) - 1.0;
}

float InnerCloudNoise(vec2 PlanarPos, float Radius, float Height, float TimePhase)
{
    float Turns = fract((-atan(PlanarPos.y, PlanarPos.x) + (4.0 / 3.0) * TimePhase) / (2.0 * kPi));
    float NoiseAccumulator = 10.0;
    for (int i = 0; i < 6; i++)
    {
        float Frequency = pow(3.0, float(i));
        // 基频为每弧度 2.25 格；整圈格数逐层取整，细层不累积取整误差。
        float Period = floor(2.0 * kPi * 2.25 * Frequency + 0.5);
        vec3 Position = vec3(Turns * Period, Radius * Frequency, Height * Frequency);
        vec3 PosInt = floor(Position);
        if (PosInt.x >= Period)
            PosInt.x = 0.0;
        float NextX = PosInt.x + 1.0;
        if (NextX >= Period)
            NextX = 0.0;
        float Noise = PerlinNoiseCell(PosInt, fract(Position), NextX);
        NoiseAccumulator *= 1.0 + 0.1 * Noise;
    }
    return log(1.0 + pow(0.1 * NoiseAccumulator, 80.0));
}

float Vec2ToThetaUnit(float lengthV1, vec2 v1, vec2 v2)
{
    float VecDot = dot(v1, v2);
    float VecCross = v1.x * v2.y - v1.y * v2.x;
    float Angle = asin(0.999999 * VecCross / lengthV1);
    float Dx = step(0.0, VecDot);
    float Cx = step(0.0, VecCross);
    return mix(mix(-kPi - Angle, kPi - Angle, Cx), Angle, Dx);
}

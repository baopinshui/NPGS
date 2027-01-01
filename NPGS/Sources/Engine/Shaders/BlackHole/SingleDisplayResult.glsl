// 旧 prepass/composite 的显示缓存；编码状态不作为物体传播接口。
struct SingleTraceResult
{
    vec3 EscapeDir;
    float FreqShift;
    float Status;
    vec4 AccumColor;
    float CurrentSign;
    vec4 ExitEvent;
    vec4 ExitCovector;
    bool ExitOutgoing;
    int Failure;
};

vec3 SingleMomentumDiagnostic(vec4 covector, vec4 tangent, float energy)
{
    float error = abs(dot(covector, tangent)) / max(dot(covector, covector), 1e-20);
    return vec3(error < 1e-4 ? 1.0 : 0.0, energy < 0.0 ? 1.0 : 0.0, min(1.0, abs(energy)));
}

SingleTraceResult MakeSingleTraceResult(BlackHoleRay ray)
{
    SingleTraceResult result;
    result.EscapeDir = vec3(0.0);
    result.FreqShift = 0.0;
    result.Status = 0.0;
    result.AccumColor = ray.AccumColor;
    result.CurrentSign = ray.Side;
    result.ExitEvent = ray.Event;
    result.ExitCovector = ray.Covector;
    result.ExitOutgoing = ray.Outgoing;
    result.Failure = 0;
    return result;
}

// 输入沿途累计的辐射和 Stokes 分量 (Q,U)，返回偏振显示颜色。消光仍由材质计算。
vec4 SinglePolarizedColor(vec4 color, vec2 stokes)
{
    int mode = RayPolarization();
    if (mode == 0) return color;

    float intensity = length(stokes);
    if (mode == 1)
    {
        // 线偏振的方位角以 π 为周期。无偏振分量时没有确定的方位角。
        if (intensity == 0.0) return vec4(0.0, 0.0, 0.0, color.a);
        float angle = 0.5 * atan(stokes.y, stokes.x);
        float hue = (angle + 0.5 * kPi) / kPi;
        vec3 wave = abs(fract(hue + vec3(3.0, 2.0, 1.0) / 3.0) * 6.0 - 3.0);
        color.rgb = intensity * clamp(wave - 1.0, 0.0, 1.0);
    }
    else if (mode == 2)
    {
        // 马吕斯定律。偏振片只改变原图亮度，非偏振光透过一半。
        vec2 axis = vec2(cos(2.0 * iPolarizationAngle), sin(2.0 * iPolarizationAngle));
        float projection = intensity == 0.0 ? 0.0 : dot(stokes, axis) / intensity;
        color.rgb *= clamp(0.5 + 0.5 * projection, 0.0, 1.0);
    }
    return color;
}

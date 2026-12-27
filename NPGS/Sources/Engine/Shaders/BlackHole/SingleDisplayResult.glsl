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

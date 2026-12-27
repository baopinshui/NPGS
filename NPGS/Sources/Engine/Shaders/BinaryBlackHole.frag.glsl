#version 450
#pragma shader_stage(fragment)

#include "Common/CoordConverter.glsl"
#include "BlackHole_background_shift.glsl"
#include "Common/Radiometry.h"

// 双 KN 解析近似，迁移自 baopinsui / fc3Xz8。
// 坐标为 (x,y,z,t)，符号为 (+++-)，G=c=1；质量、位置和时间使用同一长度单位。
// 只处理正 r 侧和天空；双体轨道、推迟场与时间导数沿用原作的唯象近似。

// =============================================================================
// SECTION 1: 输入输出与参数
// =============================================================================

layout(location = 0) out vec4 FragColor;

layout(std140, set = 0, binding = 0) uniform GameArgs
{
    vec2 iResolution;
    float iFovRadians;
    float iTime;
    float iGameTime;
    float iTimeDelta;
    float iTimeRate;
};

layout(std140, set = 0, binding = 1) uniform BinaryBlackHoleArgs
{
    mat4 iInverseCamRot; // 镜头局部方向到系统笛卡尔轴；镜头沿局部 -Z。
    vec4 iCameraPosition; // xyz 为系统系位置，w 为系统坐标时间。
    vec4 iCameraVelocity; // 普通模式的坐标三速 dx/dt。
    vec4 iCameraU;
    vec4 iCameraX;
    vec4 iCameraY;
    vec4 iCameraZ; // 四维接口同样使用局部 -Z 视锥，不采用原作 Forward 正轴。
    vec4 iSpin1; // xyz 为 a/M 的无量纲自旋向量。
    vec4 iSpin2;
    vec4 iOrbitNormal;
    float iMass1; // 任意一个质量为零时退化为原点处静止单 KN；另一个必须为正。
    float iMass2;
    float iCharge1; // Q/M，保留电荷符号供双体轨道使用。
    float iCharge2;
    float iInitialSeparation; // 初始两体间距；原作为 8*(M1+M2)。
    float iQuality;
    float iBackShiftMax;
    float iBackgroundBrightmut;
    int iObserverMode; // 0:静态；2:坐标三速；-1:外部正交类时四维标架。
    int iMaxSteps; // 基础步数上限，随 quality*(1+0.3*quality) 增长。
    int iDebug; // 0:天空；1:终止分类；2:步数。
    int iBackgroundIndex; // 本阶段仅采样本宇宙背景，取值 0..2。
};

layout(set = 1, binding = 1) uniform samplerCube iBackground0;
layout(set = 1, binding = 3) uniform samplerCube iBackground1;
layout(set = 1, binding = 5) uniform samplerCube iBackground2;

const int TRACE_SKY = 1;
const int TRACE_CAPTURED = 0;
const int TRACE_EXHAUSTED = -1;
const int TRACE_INVALID_METRIC = -2;
const int TRACE_INVALID_CAMERA = -3;
const int TRACE_NUMERICAL = -4;

// =============================================================================
// SECTION 2: 双体运动学
// =============================================================================

#include "BlackHole/BinaryMotion.h"

// =============================================================================
// SECTION 3: 度规与解析空间导数
// =============================================================================

#include "BlackHole/Geometry.glsl"

// =============================================================================
// SECTION 4: 相机标架与初始光线
// =============================================================================

bool NormalizeCameraAxis(inout vec4 axis, BinaryGeometry geometry)
{
    float norm = dot(axis, LowerIndexBinary(axis, geometry));
    if (!(norm > 0.0) || !IsFinite(axis))
    {
        return false;
    }
    axis *= inversesqrt(norm);
    return IsFinite(axis);
}

bool BuildCartesianFrame(vec4 velocity, BinaryGeometry geometry, out CameraFrame frame)
{
    float norm = dot(velocity, LowerIndexBinary(velocity, geometry));
    if (!(norm < 0.0) || !IsFinite(velocity))
    {
        return false;
    }
    frame.U = velocity * inversesqrt(-norm);
    vec4 velocityDown = LowerIndexBinary(frame.U, geometry);

    // 先固定系统笛卡尔 x、y、z，按此顺序正交化；镜头旋转在局部方向上应用。
    frame.X = vec4(1.0, 0.0, 0.0, 0.0);
    frame.X += dot(frame.X, velocityDown) * frame.U;
    if (!NormalizeCameraAxis(frame.X, geometry))
    {
        return false;
    }
    vec4 xDown = LowerIndexBinary(frame.X, geometry);

    frame.Y = vec4(0.0, 1.0, 0.0, 0.0);
    frame.Y += dot(frame.Y, velocityDown) * frame.U;
    frame.Y -= dot(frame.Y, xDown) * frame.X;
    if (!NormalizeCameraAxis(frame.Y, geometry))
    {
        return false;
    }
    vec4 yDown = LowerIndexBinary(frame.Y, geometry);

    frame.Z = vec4(0.0, 0.0, 1.0, 0.0);
    frame.Z += dot(frame.Z, velocityDown) * frame.U;
    frame.Z -= dot(frame.Z, xDown) * frame.X;
    frame.Z -= dot(frame.Z, yDown) * frame.Y;
    return NormalizeCameraAxis(frame.Z, geometry);
}

bool InitialMomentum(vec3 localDirection, BinaryGeometry geometry, out vec4 momentum)
{
    CameraFrame frame;
    if (iObserverMode == -1)
    {
        frame.U = iCameraU;
        frame.X = iCameraX;
        frame.Y = iCameraY;
        frame.Z = iCameraZ;
    }
    else
    {
        if (iObserverMode != 0 && iObserverMode != 2)
        {
            return false;
        }
        vec3 velocity = iObserverMode == 2 ? iCameraVelocity.xyz : vec3(0.0);
        if (!BuildCartesianFrame(vec4(velocity, 1.0), geometry, frame))
        {
            return false;
        }
    }

    vec3 direction = normalize(mat3(iInverseCamRot) * localDirection);
    vec4 tangent = frame.U - direction.x * frame.X - direction.y * frame.Y - direction.z * frame.Z;
    momentum = LowerIndexBinary(tangent, geometry);
    float cameraEnergy = -dot(momentum, frame.U);
    float nullResidual = abs(dot(momentum, tangent)) / max(dot(momentum, momentum), 1e-20);
    if (!(cameraEnergy > 0.0) || nullResidual > 1e-4 || !IsFinite(momentum))
    {
        return false;
    }
    momentum /= cameraEnergy;
    return true;
}

// =============================================================================
// SECTION 5: 光路与上一步误差反馈
// =============================================================================

#include "BlackHole/HamiltonRK4.glsl"

// =============================================================================
// SECTION 6: 追踪与天空输出
// =============================================================================



vec3 BinaryCenter(float time)
{
    if (SYS.bh1.M == 0.0 || SYS.bh2.M == 0.0)
    {
        return vec3(0.0);
    }
    return SYS.v_kick_up * max(time - SYS.tc, 0.0);
}





#include "BlackHole/Ray.glsl"
#include "BlackHole/Boundary.glsl"

void ComputeBinaryGeometry(vec4 event, vec2 fade, out BinaryGeometry geometry)
{
    ComputeGeometry(event, fade, geometry);
}

#define ComputeGeometry ComputeBinaryGeometry
#define StepGeodesicAdaptive StepBinaryGeodesicAdaptive
#include "BlackHole/HamiltonStep.glsl"
#undef StepGeodesicAdaptive
#undef ComputeGeometry

BlackHoleBoundary BinaryBoundary(vec4 event, Kinematics motion)
{
    vec3 center = BinaryCenter(event.w);
    float first = length(motion.X1_up - center) + 1002.0 * motion.M1;
    float second = length(motion.X2_up - center) + 1002.0 * motion.M2;
    return BlackHoleBoundary(event.xyz - center, 1.5 * max(first, second));
}

#include "BlackHole/Binary.glsl"

void SetSkyResult(vec4 momentum, float observerEnergy, inout TraceResult result)
{
    float energy = -momentum.w;
    if (!(energy > 0.0) || !(dot(momentum.xyz, momentum.xyz) > 0.0) || !IsFinite(momentum))
    {
        result.Status = TRACE_NUMERICAL;
        return;
    }
    result.EscapeDir = normalize(-momentum.xyz);
    float shiftLimit = max(iBackShiftMax, 1.0);
    result.FreqShift = clamp(observerEnergy / energy, 1.0 / shiftLimit, shiftLimit);
    result.Status = TRACE_SKY;
}

// 物体图内的事件、协变四动量与同尺度接收能量；入口不归一化动量。
TraceResult TraceBlackHoleRay(RayState state, float observerEnergy)
{
    TraceResult result;
    result.EscapeDir = vec3(0.0);
    result.FreqShift = 0.0;
    result.Status = TRACE_INVALID_CAMERA;
    result.Steps = 0;
    if (!(iMass1 >= 0.0 && iMass2 >= 0.0 && iMass1 + iMass2 > 0.0) || !(iQuality > 0.0) || iMaxSteps <= 0)
    {
        return result;
    }

    InitBinarySystem(iMass1, iMass2, iSpin1.xyz, iSpin2.xyz,
                     iCharge1, iCharge2, iOrbitNormal.xyz, iInitialSeparation);
    BinaryGeometry geometry;
    ComputeGeometry(state.X, vec2(1.0), geometry);
    ComputeGeometry(state.X, GeometryFade(geometry), geometry);
    // 静止单洞的外部为空平直区，可解析跳到 500 Rs；保留远处相机测得的能量。
    // 运动双洞仍逐步追踪，不把当前时刻的包围球当作固定世界管。
    if ((iMass1 == 0.0 || iMass2 == 0.0) && length(state.X.xyz) > 1002.0 * SYS.m)
    {
        vec3 direction = normalize(-state.P.xyz);
        float radius = 1000.0 * SYS.m;
        float projected = dot(state.X.xyz, direction);
        float discriminant = projected * projected - dot(state.X.xyz, state.X.xyz) + radius * radius;
        if (projected >= 0.0 || discriminant <= 0.0)
        {
            SetSkyResult(state.P, observerEnergy, result);
            return result;
        }
        float entry = -projected - sqrt(discriminant);
        state.X += vec4(entry * direction, -entry);
        ComputeGeometry(state.X, vec2(1.0), geometry);
        ComputeGeometry(state.X, GeometryFade(geometry), geometry);
    }

    BlackHoleRay ray = MakeBlackHoleRay(state.X, state.P, observerEnergy, 1.0, true);
    ray.Materials = false;
    int limit = int(float(iMaxSteps) * iQuality * (1.0 + 0.3 * iQuality));
    BlackHoleResult traced = TraceBinaryBlackHole(ray, limit);
    result.Status = traced.End;
    result.Steps = BinaryStepCount;
    if (traced.End == BH_EXITED) SetSkyResult(traced.Covector, observerEnergy, result);
    return result;
}

// 独立演示相机适配层，保留已有相机模式与初态检查。
TraceResult TraceRay(vec3 localDirection)
{
    TraceResult result;
    result.EscapeDir = vec3(0.0);
    result.FreqShift = 0.0;
    result.Status = TRACE_INVALID_CAMERA;
    result.Steps = 0;
    if (!(iMass1 >= 0.0 && iMass2 >= 0.0 && iMass1 + iMass2 > 0.0) || !(iQuality > 0.0) || iMaxSteps <= 0)
    {
        return result;
    }

    InitBinarySystem(iMass1, iMass2, iSpin1.xyz, iSpin2.xyz,
                     iCharge1, iCharge2, iOrbitNormal.xyz, iInitialSeparation);
    RayState state;
    state.X = iCameraPosition;
    BinaryGeometry geometry;
    ComputeGeometry(state.X, vec2(1.0), geometry);
    ComputeGeometry(state.X, GeometryFade(geometry), geometry);
    if (!InitialMomentum(localDirection, geometry, state.P))
    {
        return result;
    }

    return TraceBlackHoleRay(state, 1.0);
}

vec3 WavelengthToRgb(float wavelength)
{
    vec3 color = vec3(0.0);
    if (wavelength <= 380.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 380.0 && wavelength < 440.0)
    {
        color.r = -(wavelength - 440.0) / (440.0 - 380.0);
        color.g = 0.0;
        color.b = 1.0;
    }
    else if (wavelength >= 440.0 && wavelength < 490.0)
    {
        color.r = 0.0;
        color.g = (wavelength - 440.0) / (490.0 - 440.0);
        color.b = 1.0;
    }
    else if (wavelength >= 490.0 && wavelength < 510.0)
    {
        color.r = 0.0;
        color.g = 1.0;
        color.b = -(wavelength - 510.0) / (510.0 - 490.0);
    }
    else if (wavelength >= 510.0 && wavelength < 580.0)
    {
        color.r = (wavelength - 510.0) / (580.0 - 510.0);
        color.g = 1.0;
        color.b = 0.0;
    }
    else if (wavelength >= 580.0 && wavelength < 645.0)
    {
        color.r = 1.0;
        color.g = -(wavelength - 645.0) / (645.0 - 580.0);
        color.b = 0.0;
    }
    else if (wavelength >= 645.0 && wavelength <= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    else if (wavelength >= 750.0)
    {
        color.r = 1.0;
        color.g = 0.0;
        color.b = 0.0;
    }
    float factor = 0.3;
    if (wavelength >= 380.0 && wavelength < 420.0)
        factor = 0.3 + 0.7 * (wavelength - 380.0) / (420.0 - 380.0);
    else if (wavelength >= 420.0 && wavelength < 645.0)
        factor = 1.0;
    else if (wavelength >= 645.0 && wavelength <= 750.0)
        factor = 0.3 + 0.7 * (750.0 - wavelength) / (750.0 - 645.0);
    return color * factor / pow(color.r * color.r + 2.25 * color.g * color.g + 0.36 * color.b * color.b, 0.5) *
           (0.1 * (color.r + color.g + color.b) + 0.9);
}

vec4 SampleBackground(vec3 direction, float shift)
{
    vec4 background;
    if (iBackgroundIndex == 1)
    {
        background = textureLod(iBackground1, direction, min(1.0, textureQueryLod(iBackground1, direction).x));
    }
    else if (iBackgroundIndex == 2)
    {
        background = textureLod(iBackground2, direction, min(1.0, textureQueryLod(iBackground2, direction).x));
    }
    else
    {
        background = textureLod(iBackground0, direction, min(1.0, textureQueryLod(iBackground0, direction).x));
    }

    vec3 color = BackgroundShift(background.rgb, shift);
    return vec4(kSkyRadianceScale * iBackgroundBrightmut * color * pow(shift, 4.0), background.a);
}

vec3 TraceDiagnostic(int status)
{
    // 异常类型仍由 status 记录，屏幕上的诊断色暂时关闭。
    if (status < 0) return vec3(0.0);
    if (status == TRACE_EXHAUSTED)
    {
        return vec3(1.0, 0.5, 0.0);
    }
    if (status == TRACE_INVALID_METRIC)
    {
        return vec3(1.0, 0.0, 1.0);
    }
    if (status == TRACE_INVALID_CAMERA)
    {
        return vec3(0.0, 1.0, 1.0);
    }
    if (status == TRACE_NUMERICAL)
    {
        return vec3(1.0, 0.0, 0.0);
    }
    return status == TRACE_SKY ? vec3(0.1, 0.5, 1.0) : vec3(0.0);
}

void main()
{
    vec2 uv = gl_FragCoord.xy / iResolution;
    vec3 direction = FragUvToDir(uv, tan(0.5 * iFovRadians), iResolution);
    TraceResult result = TraceRay(direction);
    vec3 color = vec3(0.0);
    if (result.Status == TRACE_SKY)
    {
        color = SampleBackground(result.EscapeDir, result.FreqShift).rgb;
    }
    bool binaryMetricFailure = result.Status == TRACE_INVALID_METRIC && iMass1 > 0.0 && iMass2 > 0.0;
    if (iDebug == 1 || (result.Status < 0 && !binaryMetricFailure))
    {
        color = TraceDiagnostic(result.Status);
    }
    else if (iDebug == 2)
    {
        color = vec3(float(result.Steps) / max(float(iMaxSteps), 1.0));
    }
    // 与当前本地黑洞一致，输出辐射颜色；不额外应用 Shadertoy gamma 或历史混合。
    FragColor = vec4(color, 1.0);
}
